# AlienFX-AA16250.ps1
# AA16250 (Alienware 16 Area-51) 灯控封装层：按区域名调用同目录 alienrgb-cli.exe (v10.2.1, low-level USB)
# 只发灯光颜色指令（setone=设备,灯号,R,G,B），不涉及风扇转速 / ACPI / AWCC 设置。
#
# 命令行用法：
#   .\AlienFX-AA16250.ps1 -Zone head -Color red
#   .\AlienFX-AA16250.ps1 -Zone wasd,qwer -Color 255,200,0
#   .\AlienFX-AA16250.ps1 -Zone all -Off
#   .\AlienFX-AA16250.ps1 -Zone head -Color red -DryRun
#   .\AlienFX-AA16250.ps1 -ListZones
# 其它脚本用法： . "$PSScriptRoot\AlienFX-AA16250.ps1" -AsLibrary   然后调用 Set-AA16250Zone / Set-AA16250Scene / Invoke-AA16250Lights

[CmdletBinding()]
param(
    [string[]]$Zone,
    [string]$Color,
    [Alias("R")][int]$RedIn = -1, [Alias("G")][int]$GreenIn = -1, [Alias("B")][int]$BlueIn = -1,
    [switch]$Off,
    [switch]$DryRun,
    [switch]$ListZones,
    [switch]$AsLibrary,
    [string]$LogFile
)

$script:AA16250Dir = $PSScriptRoot
if (-not $script:AA16250Dir) { $script:AA16250Dir = (Get-Location).Path }
$script:AA16250Cli = Join-Path $script:AA16250Dir 'alienrgb-cli.exe'
$script:AA16250ZonesFile = Join-Path $script:AA16250Dir 'aa16250_zones.json'
$script:AA16250Log = $LogFile

$script:AA16250Colors = @{
    red = @(255,0,0); green = @(0,255,0); blue = @(0,0,255); white = @(255,255,255); black = @(0,0,0); off = @(0,0,0)
    gold = @(255,180,0); purple = @(160,0,255); cyan = @(0,220,255); orange = @(255,110,0); iceblue = @(120,200,255)
    amber = @(255,170,0); emerald = @(0,200,80); yellow = @(255,230,0); pink = @(255,60,160)
}

function Get-AA16250Zones {
    if (-not $script:AA16250ZoneData) {
        $script:AA16250ZoneData = Get-Content -Raw -Encoding UTF8 $script:AA16250ZonesFile | ConvertFrom-Json
    }
    return $script:AA16250ZoneData
}

function Resolve-AA16250Color {
    param([string]$Color, [Alias("R")][int]$RedIn = -1, [Alias("G")][int]$GreenIn = -1, [Alias("B")][int]$BlueIn = -1, [switch]$Off)
    if ($Off) { return ,@(0,0,0) }
    if ($RedIn -ge 0 -and $GreenIn -ge 0 -and $BlueIn -ge 0) { return ,@([int]$RedIn, [int]$GreenIn, [int]$BlueIn) }
    if (-not $Color) { throw '请指定 -Color（颜色名或 R,G,B）或 -R -G -B 或 -Off' }
    $c = $Color.Trim().ToLower()
    if ($script:AA16250Colors.ContainsKey($c)) { $v = $script:AA16250Colors[$c]; return ,@([int]$v[0],[int]$v[1],[int]$v[2]) }
    if ($c -match '^#?([0-9a-f]{6})$') {
        $h = $Matches[1]
        return ,@([Convert]::ToInt32($h.Substring(0,2),16), [Convert]::ToInt32($h.Substring(2,2),16), [Convert]::ToInt32($h.Substring(4,2),16))
    }
    $p = @($c -split '[,\s]+' | Where-Object { $_ -ne '' })
    if ($p.Count -eq 3) { return ,@([int]$p[0], [int]$p[1], [int]$p[2]) }
    throw "无法识别颜色：$Color"
}

# 把区域名展开成 [device, light] 列表（去重）
function Resolve-AA16250ZoneLights {
    param([string[]]$Zone)
    $data = Get-AA16250Zones
    $names = @($data.zones.PSObject.Properties.Name)
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $out = New-Object System.Collections.ArrayList
    foreach ($z in $Zone) {
        foreach ($one in ($z -split '[,\s]+' | Where-Object { $_ })) {
            $key = $one.Trim().ToLower()
            if ($key -eq 'all') { $targets = @('chassis_all','keyboard_all') }
            elseif ($key -eq 'keyboard') { $targets = @('keyboard_all') }
            elseif ($key -eq 'chassis') { $targets = @('chassis_all') }
            else { $targets = @($key) }
            foreach ($t in $targets) {
                if ($names -notcontains $t) { throw "未知区域：$one（可用：" + (($names + @('all','keyboard','chassis')) -join ', ') + '）' }
                $zd = $data.zones.$t
                foreach ($l in $zd.lights) {
                    $k = "$($zd.device):$($l.id)"
                    if ($seen.Add($k)) { [void]$out.Add(@([int]$zd.device, [int]$l.id)) }
                }
            }
        }
    }
    return ,$out
}

# 核心：一次 alienrgb-cli 调用里合并多条 setone，减少进程启动次数
# $Items: 列表，每项 @(device, light, r, g, b)
$script:AA16250KbdGlobalCleared = $false
# 键盘设备号与双灯珠镜像：默认 A51（键盘 = Device #1，无镜像），由 AlienFX-Studio.ps1 启动识别机型后改写
$script:AA16250KbdDev = 1
$script:AA16250ChassisDev = 0
$script:AA16250TwinMap = @{}
$script:AA16250DropIds = @()
$script:AA16250KeyboardOnly = $false   # G16 等只有键盘的机型：丢弃机身灯（原设备 0）条目，避免误发到键盘设备

function Invoke-AA16250Lights {
    param(
        [Parameter(Mandatory=$true)]$Items,
        [switch]$DryRun,
        [switch]$ForceClearKbdGlobal,
        [string]$Tag = ''
    )
    $argsList = New-Object System.Collections.ArrayList
    $hasKbd = $false
    $lightCount = 0
    $kbdDev = [int]$script:AA16250KbdDev
    $chassisDev = [int]$script:AA16250ChassisDev
    $twin = $script:AA16250TwinMap
    $seen = @{}
    foreach ($it in $Items) {
        $dev = [int]$it[0]; $lid = [int]$it[1]
        if ($script:AA16250KeyboardOnly -and $dev -ne 1) { continue }
        if ($dev -eq 1) {
            # 内部帧统一用设备号 1 表示键盘；实际下发时换成识别到的键盘设备号
            if ($script:AA16250DropIds -contains $lid) { continue }
            if ($kbdDev -lt 0) { continue }   # 内置键盘未找到：不写，也不退回写死的编号
            $dev = $kbdDev
            $hasKbd = $true
        } elseif ($dev -eq 0) {
            if ($chassisDev -lt 0) { continue }   # 机身 AW-ELC 未找到：不写
            $dev = $chassisDev
        } else {
            continue   # 内部帧只允许 0（机身）/ 1（键盘），其它设备号一律不透传
        }
        [void]$argsList.Add("setone=$dev,$lid,$([int]$it[2]),$([int]$it[3]),$([int]$it[4])")
        $seen["${dev}:$lid"] = $true
        $lightCount++
    }
    if ($twin -and $twin.Count -gt 0 -and $kbdDev -ge 0) {
        foreach ($it in $Items) {
            if ([int]$it[0] -ne 1) { continue }
            $lid = [int]$it[1]
            if (-not $twin.ContainsKey($lid)) { continue }
            $t = [int]$twin[$lid]
            if ($seen.ContainsKey("${kbdDev}:$t")) { continue }
            [void]$argsList.Add("setone=$kbdDev,$t,$([int]$it[2]),$([int]$it[3]),$([int]$it[4])")
            $seen["${kbdDev}:$t"] = $true
            $lightCount++
        }
    }
    if ($lightCount -eq 0) { return [pscustomobject]@{ ExitCode = 0; Count = 0; Command = ''; Output = ''; DryRun = [bool]$DryRun; Ms = 0 } }
    $needClear = $hasKbd -and ($ForceClearKbdGlobal -or (-not $script:AA16250KbdGlobalCleared))
    if ($needClear -and [int]$script:AA16250KbdDev -lt 0) { $needClear = $false }
    if ($needClear) {
        $argsList.Insert(0, ('setglobal={0},0,1' -f [int]$script:AA16250KbdDev))
    }
    $cmdText = 'alienrgb-cli.exe ' + ($argsList -join ' ')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if ($DryRun) {
        $code = 0; $output = '[DryRun] 未实际调用'
    } else {
        if (-not (Test-Path $script:AA16250Cli)) { throw "找不到 $script:AA16250Cli" }
        $output = (& $script:AA16250Cli @($argsList.ToArray()) 2>&1 | Out-String).Trim()
        $code = $LASTEXITCODE
        if ($needClear -and $code -eq 0) { $script:AA16250KbdGlobalCleared = $true }
    }
    $sw.Stop()
    $res = [pscustomobject]@{ ExitCode = $code; Count = $lightCount; Command = $cmdText; Output = $output; DryRun = [bool]$DryRun; Ms = $sw.ElapsedMilliseconds }
    if ($script:AA16250Log) {
        $line = "{0}`t{1}`tlights={2}`texit={3}`t{4}ms`t{5}" -f (Get-Date -Format 'HH:mm:ss.fff'), $Tag, $res.Count, $code, $res.Ms, $cmdText
        Add-Content -Encoding UTF8 -Path $script:AA16250Log -Value $line
    }
    return $res
}

# 按区域名改色
function Set-AA16250Zone {
    param(
        [Parameter(Mandatory=$true)][string[]]$Zone,
        [string]$Color,
        [Alias("R")][int]$RedIn = -1, [Alias("G")][int]$GreenIn = -1, [Alias("B")][int]$BlueIn = -1,
        [switch]$Off,
        [switch]$DryRun,
        [string]$Tag = ''
    )
    $rgb = Resolve-AA16250Color -Color $Color -RedIn $RedIn -GreenIn $GreenIn -BlueIn $BlueIn -Off:$Off
    $lights = Resolve-AA16250ZoneLights -Zone $Zone
    $items = New-Object System.Collections.ArrayList
    foreach ($l in $lights) { [void]$items.Add(@($l[0], $l[1], $rgb[0], $rgb[1], $rgb[2])) }
    return Invoke-AA16250Lights -Items $items -DryRun:$DryRun -Tag $Tag
}

# 先把 -BaseZones 涂成底色，再把 -Zone 涂成强调色，一次调用完成
function Set-AA16250Scene {
    param(
        [string[]]$BaseZones = @('all'),
        [int[]]$BaseColor = @(0,0,0),
        [string[]]$Zone = @(),
        [int[]]$Color = @(255,255,255),
        [switch]$DryRun,
        [string]$Tag = ''
    )
    $base = Resolve-AA16250ZoneLights -Zone $BaseZones
    $accent = @{}
    if ($Zone -and @($Zone | Where-Object { $_ }).Count -gt 0) {
        foreach ($l in (Resolve-AA16250ZoneLights -Zone $Zone)) { $accent["$($l[0]):$($l[1])"] = $l }
    }
    $items = New-Object System.Collections.ArrayList
    $inBase = @{}
    foreach ($l in $base) {
        $k = "$($l[0]):$($l[1])"
        $inBase[$k] = $true
        if ($accent.ContainsKey($k)) { [void]$items.Add(@($l[0], $l[1], $Color[0], $Color[1], $Color[2])) }
        else { [void]$items.Add(@($l[0], $l[1], $BaseColor[0], $BaseColor[1], $BaseColor[2])) }
    }
    foreach ($k in @($accent.Keys)) {
        if (-not $inBase.ContainsKey($k)) { $l = $accent[$k]; [void]$items.Add(@($l[0], $l[1], $Color[0], $Color[1], $Color[2])) }
    }
    return Invoke-AA16250Lights -Items $items -DryRun:$DryRun -Tag $Tag
}

# 直接在命令行使用本脚本时，也先读设备表并只认列出的 VID/PID，读取失败或找不到设备就不写灯（作为库被 AlienFX-Studio.ps1 加载时由主程序负责绑定）
function Initialize-AA16250StandaloneBinding {
    $fail = {
        param($why)
        [Console]::Error.WriteLine("$why，未写灯")
        exit 4
    }
    if (-not (Test-Path -LiteralPath $script:AA16250Cli)) { & $fail "找不到 $($script:AA16250Cli)" }
    $text = ''; $code = -1
    try {
        $text = (& $script:AA16250Cli status 2>&1 | Out-String)
        $code = $LASTEXITCODE
    } catch { & $fail "读取设备列表失败（$($_.Exception.Message)）" }
    $m = [regex]::Match([string]$text, '(\d+)\s+low-level devices found')
    if ($code -ne 0 -or -not $m.Success) { & $fail '读取设备列表失败' }
    $devs = @()
    foreach ($line in ([string]$text -split "\r?\n")) {
        if ($line -match '^\s*Device #(\d+)\s*-\s*(.+?),\s*VID#(\d+),\s*PID#(\d+)') {
            $devs += [pscustomobject]@{ Index = [int]$Matches[1]; Vid = [int]$Matches[3]; Pid = [int]$Matches[4] }
        }
    }
    if ([int]$m.Groups[1].Value -ne $devs.Count) { & $fail '读取设备列表失败（输出无法解析）' }
    $devs = @($devs | Where-Object { -not (($_.Vid -eq 1266 -and $_.Pid -eq 6192) -or ($_.Vid -eq 1121 -and $_.Pid -eq 20160) -or ($_.Vid -eq 6268 -and $_.Pid -eq 4128)) })
    $chassis = @($devs | Where-Object { $_.Vid -eq 6268 -and $_.Pid -eq 1361 })
    $a51 = @($devs | Where-Object { $_.Vid -eq 3426 -and $_.Pid -eq 11196 })
    $aa18 = @($devs | Where-Object { $_.Vid -eq 3426 -and $_.Pid -eq 27324 })
    $g16 = @($devs | Where-Object { $_.Vid -eq 3426 -and $_.Pid -eq 52412 })
    $script:AA16250ChassisDev = if ($chassis.Count -gt 0) { [int]$chassis[0].Index } else { -1 }
    if ($a51.Count -gt 0) { $script:AA16250KbdDev = [int]$a51[0].Index }
    elseif ($aa18.Count -gt 0) { $script:AA16250KbdDev = [int]$aa18[0].Index }
    elseif ($g16.Count -gt 0 -and $chassis.Count -eq 0) {
        $script:AA16250KbdDev = [int]$g16[0].Index
        $script:AA16250KeyboardOnly = $true
    } else { $script:AA16250KbdDev = -1 }
    if ($script:AA16250KbdDev -lt 0 -and $script:AA16250ChassisDev -lt 0) { & $fail '没有找到内置键盘和机身灯控制器' }
}

if (-not $AsLibrary) {
    if ($ListZones) {
        $d = Get-AA16250Zones
        foreach ($p in $d.zones.PSObject.Properties) {
            $ids = ($p.Value.lights | ForEach-Object { $_.id }) -join ','
            $nm = ($p.Value.lights | ForEach-Object { $_.name }) -join ', '
            "{0,-13} dev={1} lights=[{2}]  {3}" -f $p.Name, $p.Value.device, $ids, $nm
        }
        'all = chassis_all + keyboard_all'
        exit 0
    }
    if (-not $Zone) {
        '用法: .\AlienFX-AA16250.ps1 -Zone <区域[,区域]> (-Color <颜色名|R,G,B|#RRGGBB> | -R r -G g -B b | -Off) [-DryRun] [-LogFile 路径]'
        '      .\AlienFX-AA16250.ps1 -ListZones'
        exit 1
    }
    if (-not $DryRun) { Initialize-AA16250StandaloneBinding }
    $res = Set-AA16250Zone -Zone $Zone -Color $Color -RedIn $RedIn -GreenIn $GreenIn -BlueIn $BlueIn -Off:$Off -DryRun:$DryRun -Tag 'cli'
    if ($res.DryRun) { $res.Command } else { $res.Output }
    "lights=$($res.Count) exit=$($res.ExitCode) $($res.Ms)ms"
    exit $res.ExitCode
}
