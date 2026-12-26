# AlienFX-Studio.ps1
# A51 (Alienware 16 Area-51 AA16250) 自定义灯效控制台：本地网页 + 多模式引擎 + 多游戏接口 + 本地触发
# 只监听 http://127.0.0.1:18751/ ；只用 alienrgb-cli.exe 发颜色指令，不涉及风扇 / ACPI / AWCC。
# 单线程主循环：HTTP 请求与后台模式轮流执行，所有 alienrgb-cli 调用天然串行，不会互相冲突。
#
# 用法：
#   .\AlienFX-Studio.ps1                 启动服务
#   .\AlienFX-Studio.ps1 -NoBrowser      启动但不打开浏览器
#   .\AlienFX-Studio.ps1 -MaxMinutes 60  最多运行 60 分钟后自动退出（测试用）；默认 0 = 不限时，不会自动退出
#   停止：POST /api/shutdown，或在本目录放一个 studio_stop.flag 文件

[CmdletBinding()]
param(
    [int]$Port = 18751,
    [switch]$NoBrowser,
    [double]$MaxMinutes = 0,
    [ValidateSet('', 'a51', 'aa18250', 'g16_7630')][string]$ProfileOverride = '',
    [switch]$DetectOnly
)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
if (-not $here) { $here = (Get-Location).Path }
. (Join-Path $here 'AlienFX-AA16250.ps1') -AsLibrary

$ConfigFile  = Join-Path $here 'custom_config.json'
$BackupFile  = Join-Path $here 'custom_config.backup.json'
$UiFile      = Join-Path $here 'studio_ui.html'
$StopFlag    = Join-Path $here 'studio_stop.flag'
$LogFile     = Join-Path $here 'studio.log'
$PidFile     = Join-Path $here 'studio.pid'

function Write-StudioLog([string]$msg) {
    $line = "{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $msg
    try { Add-Content -Encoding UTF8 -Path $LogFile -Value $line } catch {}
    Write-Host $line
}

# ---------------- 区域 ----------------
$ZoneData = Get-AA16250Zones
$ZoneNames = @($ZoneData.zones.PSObject.Properties.Name) + @('all', 'keyboard', 'chassis')
$ZoneLights = @{}
foreach ($zn in $ZoneNames) { $ZoneLights[$zn] = (Resolve-AA16250ZoneLights -Zone @($zn))   # ArrayList，不能用 @() 包，否则存进哈希表会变成单元素
}
$AllLights = $ZoneLights['all']

# ---------------- 机型自动识别（A51 16寸 / A51 18寸 AA18250 / Dell G16 7630） ----------------
# 内部帧与区域表统一用设备 1 表示键盘、设备 0 表示机身 AW-ELC。
# 真正下发时由 AlienFX-AA16250.ps1 的 Invoke-AA16250Lights 映射到识别到的设备号。
$script:HwProfile = [ordered]@{ profile = 'a51'; label = 'Alienware 16 Area-51'; kbd_dev = 1; chassis_dev = 0; has_chassis = $true; has_touchpad = $true; detected = $false; status = '' }

function Get-HardwareDeviceList([string]$statusText) {
    $devs = @()
    foreach ($line in ([string]$statusText -split "`r?`n")) {
        if ($line -match '^\s*Device #(\d+)\s*-\s*(.+?),\s*VID#(\d+),\s*PID#(\d+)') {
            $devs += [pscustomobject]@{ Index = [int]$Matches[1]; Name = $Matches[2].Trim(); Vid = [int]$Matches[3]; Pid = [int]$Matches[4] }
        }
    }
    return ,@($devs)
}

# 外接外星人外设：本软件不控制它们，任何自动写灯路径都不发给它们（不是在 Windows 里禁用设备）
function Test-ExternalPeripheral($d) {
    if ($null -eq $d) { return $false }
    if ([int]$d.Vid -eq 1266 -and [int]$d.Pid -eq 6192) { return $true }    # Alienware 510K
    if ([int]$d.Vid -eq 1121 -and [int]$d.Pid -eq 20160) { return $true }   # Alienware 610M
    if ([int]$d.Vid -eq 6268 -and [int]$d.Pid -eq 4128) { return $true }    # 外星人显示器的 USB HID（VID 187C / PID 1020，2026-12-23 插入时实测）
    if ([string]$d.Name -match '510K|610M') { return $true }
    return $false
}

# 机型自动识别：内置键盘与机身只认下面列出的 VID/PID，不按设备名称猜测（外接 USB 键盘名称里也常有 Keyboard）。
# 找不到时返回 -1，绝不退回写死的 0/1。
#   内置键盘：A51 0D62:2BBC（3426:11196）、AA18250 0D62:6ABC（3426:27324）、G16 7630 0D62:CCBC（3426:52412）
#   机身 AW-ELC：187C:0551（6268:1361）
function Resolve-HardwareProfile([string]$statusText) {
    $devs = @(Get-HardwareDeviceList $statusText | ForEach-Object { $_ })
    $usable = @($devs | Where-Object { -not (Test-ExternalPeripheral $_) })
    $aa18 = @($usable | Where-Object { $_.Vid -eq 3426 -and $_.Pid -eq 27324 })
    $g16 = @($usable | Where-Object { $_.Vid -eq 3426 -and $_.Pid -eq 52412 })
    $a51 = @($usable | Where-Object { $_.Vid -eq 3426 -and $_.Pid -eq 11196 })
    $chassis = @($usable | Where-Object { $_.Vid -eq 6268 -and $_.Pid -eq 1361 })
    $cDev = if ($chassis.Count -gt 0) { [int]$chassis[0].Index } else { -1 }
    $txt = ([string]$statusText).Trim()
    if ($aa18.Count -gt 0) {
        return [ordered]@{ profile = 'aa18250'; label = 'Alienware 18 Area-51 (AA18250)'; kbd_dev = [int]$aa18[0].Index; chassis_dev = $cDev; has_chassis = $true; has_touchpad = $true; detected = $true; status = $txt }
    }
    if ($g16.Count -gt 0 -and $chassis.Count -eq 0) {
        return [ordered]@{ profile = 'g16_7630'; label = 'Dell G16 7630 (单键机械)'; kbd_dev = [int]$g16[0].Index; chassis_dev = -1; has_chassis = $false; has_touchpad = $false; detected = $true; status = $txt }
    }
    $kbdDev = if ($a51.Count -gt 0) { [int]$a51[0].Index } else { -1 }
    return [ordered]@{ profile = 'a51'; label = 'Alienware 16 Area-51'; kbd_dev = $kbdDev; chassis_dev = $cDev; has_chassis = $true; has_touchpad = $true; detected = ($kbdDev -ge 0 -or $cDev -ge 0); status = $txt }
}

# 设备表读取结果是否可信：必须正常退出、并带有 alienrgb-cli 的设备统计行；统计数量要和解析出的设备行数一致。
# 报错、超时、空输出、无法解析都算读取失败。
function Test-HardwareStatusText([string]$statusText) {
    $t = [string]$statusText
    $m = [regex]::Match($t, '(\d+)\s+low-level devices found')
    if (-not $m.Success) { return $false }
    $declared = [int]$m.Groups[1].Value
    $lines = @($t -split "\r?\n" | Where-Object { $_ -match '^\s*Device #\d+\s*-' })
    $parsed = @(Get-HardwareDeviceList $t | ForEach-Object { $_ })
    if ($lines.Count -ne $parsed.Count) { return $false }   # 有设备行但格式解析不了
    if ($declared -ne $parsed.Count) { return $false }
    return $true
}

$script:DeviceReadTimeoutMs = 8000
$script:DeviceReadOk = $false
$script:DeviceReadError = ''

# 读取 alienrgb-cli status。返回 @{ Ok; Text; Error }。超过 DeviceReadTimeoutMs 视为超时并结束该次读取进程。
function Read-HardwareStatus {
    $res = @{ Ok = $false; Text = ''; Error = '' }
    $cli = [string]$script:AA16250Cli
    if (-not $cli -or -not (Test-Path -LiteralPath $cli)) { $res.Error = '找不到灯控程序 alienrgb-cli'; return $res }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        if ($cli -match '\.ps1$') {
            # 仅测试用的模拟灯控脚本
            $psi.FileName = Join-Path $PSHOME 'powershell.exe'
            $psi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $cli + '" status'
        } else {
            $psi.FileName = $cli
            $psi.Arguments = 'status'
        }
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        try { $psi.StandardOutputEncoding = [Console]::OutputEncoding; $psi.StandardErrorEncoding = [Console]::OutputEncoding } catch {}
        $p = [System.Diagnostics.Process]::Start($psi)
        $outTask = $p.StandardOutput.ReadToEndAsync()
        $errTask = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit([int]$script:DeviceReadTimeoutMs)) {
            try { $p.Kill() } catch {}
            try { [void]$p.WaitForExit(2000) } catch {}
            $res.Error = '读取设备列表超时'
            return $res
        }
        $p.WaitForExit()
        $text = [string]$outTask.Result + [string]$errTask.Result
        $res.Text = $text
        if ($p.ExitCode -ne 0) { $res.Error = "读取设备列表失败（灯控程序退出码 $($p.ExitCode)）"; return $res }
        if (-not $text.Trim()) { $res.Error = '读取设备列表失败（没有输出）'; return $res }
        if (-not (Test-HardwareStatusText $text)) { $res.Error = '读取设备列表失败（输出无法解析）'; return $res }
        $res.Ok = $true
        return $res
    } catch {
        $res.Error = "读取设备列表失败（$($_.Exception.Message)）"
        return $res
    }
}

function Get-HardwareStatusText {
    $r = Read-HardwareStatus
    if ($r.Ok) { return [string]$r.Text }
    return ''
}

# G16 7630 机械单键版实测键位（2026-12-22 真机点灯）：
#   空格无灯（105/107/110）；A51 的 JP1/JP2/JP3/UK1/底排竖线（33/54/59/73/82）在 G16 上不存在；
#   Backspace 34/35、Caps 60/61、左 Shift 80/81、左 Win 102/103 为双灯珠；109 = WinLock；114 = Page Up。
$G16KeyIds = @(0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,34,35,40,42,43,44,45,46,47,48,49,50,51,52,53,55,60,61,62,63,64,65,66,67,68,69,70,71,72,74,80,81,83,84,85,86,87,88,89,90,91,92,94,100,101,102,103,104,109,111,112,114,133,134,135)
$G16TwinMap = @{ 34 = 35; 35 = 34; 60 = 61; 61 = 60; 80 = 81; 81 = 80; 102 = 103; 103 = 102 }
$G16MissingIds = @(33, 54, 59, 73, 82, 105, 107, 110)
$G16DeathRows = @(
    @(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15),
    @(20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 34, 35, 19),
    @(40, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 55, 16),
    @(60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 74, 18),
    @(80, 81, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 94, 114, 17),
    @(100, 101, 102, 103, 104, 111, 112, 109, 133, 134, 135)
)

# Alienware 18 Area-51 (AA18250) 开源社区映射表（T-Troll/alienfx-tools #588，键盘 0x0D62:0x6ABC 共 103 键 + AW-ELC 0x187C:0x0551 共 44 颗机身灯）
$AA18KeyTable = @{ 0 = 'Esc'; 1 = 'F1'; 2 = 'F2'; 3 = 'F3'; 4 = 'F4'; 5 = 'F5'; 6 = 'F6'; 7 = 'F7'; 8 = 'F8'; 9 = 'F9'; 10 = 'F10'; 11 = 'F11'; 12 = 'F12'; 13 = 'Home'; 14 = 'End'; 15 = 'Delete'; 16 = 'Mute'; 17 = 'Vol Up'; 18 = 'Vol Down'; 19 = 'Power'; 20 = '`'; 21 = '1'; 22 = '2'; 23 = '3'; 24 = '4'; 25 = '5'; 26 = '6'; 27 = '7'; 28 = '8'; 29 = '9'; 30 = '0'; 31 = '-'; 32 = '='; 34 = 'Backspace'; 36 = 'Num Lock'; 37 = 'Num /'; 38 = 'Num *'; 39 = 'Num -'; 40 = 'Tab'; 42 = 'Q'; 43 = 'W'; 44 = 'E'; 45 = 'R'; 46 = 'T'; 47 = 'Y'; 48 = 'U'; 49 = 'I'; 50 = 'O'; 51 = 'P'; 52 = '['; 53 = ']'; 55 = '\'; 56 = 'Num 7'; 57 = 'Num 8'; 58 = 'Num 9'; 60 = 'Caps Lock'; 62 = 'A'; 63 = 'S'; 64 = 'D'; 65 = 'F'; 66 = 'G'; 67 = 'H'; 68 = 'J'; 69 = 'K'; 70 = 'L'; 71 = ';'; 72 = ''''; 74 = 'Enter'; 76 = 'Num 4'; 77 = 'Num 5'; 78 = 'Num 6'; 79 = 'Num +'; 80 = 'Shift'; 83 = 'Z'; 84 = 'X'; 85 = 'C'; 86 = 'V'; 87 = 'B'; 88 = 'N'; 89 = 'M'; 90 = ','; 91 = '.'; 92 = '/'; 94 = 'Left Shift'; 96 = 'Num 1'; 97 = 'Num 2'; 98 = 'Num 3'; 99 = 'Num Enter'; 100 = 'Ctrl'; 101 = 'FN'; 102 = 'Left Windows'; 104 = 'Alt'; 106 = 'Space'; 109 = 'Right Windows'; 111 = 'Right Alt'; 112 = 'Copilot'; 114 = 'Up'; 116 = 'Num 0'; 118 = 'Num Del'; 119 = 'Num Enter'; 133 = 'Left'; 134 = 'Down'; 135 = 'Right' }
$AA18KeyIds = @(0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,34,36,37,38,39,40,42,43,44,45,46,47,48,49,50,51,52,53,55,56,57,58,60,62,63,64,65,66,67,68,69,70,71,72,74,76,77,78,79,80,83,84,85,86,87,88,89,90,91,92,94,96,97,98,99,100,101,102,104,106,109,111,112,114,116,118,119,133,134,135)
$AA18DeathRows = @(
    @(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19),
    @(20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 34, 36, 37, 38, 39),
    @(40, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 55, 56, 57, 58, 79),
    @(60, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 74, 76, 77, 78),
    @(80, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 94, 114, 96, 97, 98, 99),
    @(100, 101, 102, 104, 106, 109, 111, 112, 133, 134, 135, 116, 118, 119)
)
function New-ZoneLightList([int]$dev, [int[]]$ids) {
    $al = New-Object System.Collections.ArrayList
    foreach ($id in $ids) { [void]$al.Add(@($dev, [int]$id)) }
    return ,$al
}

$script:StartupRead = Read-HardwareStatus
$script:HwProfile = Resolve-HardwareProfile $(if ($script:StartupRead.Ok) { [string]$script:StartupRead.Text } else { '' })
if ($ProfileOverride -in @('a51', 'aa18250', 'g16_7630')) {
    if ($ProfileOverride -eq 'g16_7630') { $script:HwProfile = [ordered]@{ profile = 'g16_7630'; label = 'Dell G16 7630 (单键机械)'; kbd_dev = 0; chassis_dev = -1; has_chassis = $false; has_touchpad = $false; detected = $false; status = 'override' } }
    elseif ($ProfileOverride -eq 'aa18250') { $script:HwProfile = [ordered]@{ profile = 'aa18250'; label = 'Alienware 18 Area-51 (AA18250)'; kbd_dev = 1; chassis_dev = 0; has_chassis = $true; has_touchpad = $true; detected = $false; status = 'override' } }
    else { $script:HwProfile = [ordered]@{ profile = 'a51'; label = 'Alienware 16 Area-51'; kbd_dev = 1; chassis_dev = 0; has_chassis = $true; has_touchpad = $true; detected = $false; status = 'override' } }
}
$script:DeviceProfileId = [string]$script:HwProfile.profile
$script:KbdDev = [int]$script:HwProfile.kbd_dev
$script:ChassisDev = [int]$script:HwProfile.chassis_dev
$script:HasChassis = [bool]$script:HwProfile.has_chassis
$script:HasTouchpad = [bool]$script:HwProfile.has_touchpad
$script:AA16250KbdDev = $script:KbdDev
$script:AA16250ChassisDev = [int]$script:ChassisDev   # 机身缺失时为 -1，下发时跳过机身灯，不退回 0
$script:DeviceBindLocked = ($ProfileOverride -in @('a51', 'aa18250', 'g16_7630'))   # 测试用强制机型：不按实时设备表重新绑定
$script:DeviceCheckClock = [Diagnostics.Stopwatch]::StartNew()
$script:DeviceCheckIntervalMs = 1000
$script:DeviceChecks = 0
$script:DeviceRebinds = 0
$script:DeviceMissingNoted = ''
$script:DeviceReadOk = [bool]$script:StartupRead.Ok -or $script:DeviceBindLocked
$script:DeviceReadError = if ($script:DeviceBindLocked) { '' } else { [string]$script:StartupRead.Error }
if (-not $script:DeviceBindLocked -and -not $script:StartupRead.Ok) {
    $script:KbdDev = -1; $script:ChassisDev = -1
    $script:AA16250KbdDev = -1; $script:AA16250ChassisDev = -1
    $script:HwProfile.kbd_dev = -1; $script:HwProfile.chassis_dev = -1
}

# 运行中重新绑定设备号：外接 510K / 610M / 显示器 USB 线插拔会让 alienrgb-cli 的设备编号重排。
# 写灯前调用；最多每 DeviceCheckIntervalMs 毫秒读一次 status，不会每帧都跑。返回 $true 表示编号有变化。
function Update-DeviceBinding([switch]$Force) {
    if ($script:DeviceBindLocked) { return $false }
    if (-not $Force -and $script:DeviceCheckClock.ElapsedMilliseconds -lt $script:DeviceCheckIntervalMs) { return $false }
    $script:DeviceCheckClock.Restart()
    $rd = Read-HardwareStatus
    if (-not $rd.Ok) {
        # 读取失败：绑定立即失效，绝不沿用旧编号；之后读取成功会自动重新绑定
        $script:DeviceReadOk = $false
        $script:DeviceReadError = [string]$rd.Error
        $oldK = [int]$script:KbdDev; $oldC = [int]$script:ChassisDev
        if ($oldK -ne -1 -or $oldC -ne -1) {
            $script:KbdDev = -1; $script:ChassisDev = -1
            $script:AA16250KbdDev = -1; $script:AA16250ChassisDev = -1
            $script:HwProfile.kbd_dev = -1; $script:HwProfile.chassis_dev = -1
            $script:AA16250KbdGlobalCleared = $false
            $script:Sent = @{}
            Write-StudioLog ("$($rd.Error)：暂停写灯（键盘 #$oldK、机身 #$oldC 的绑定已失效）")
            return $true
        }
        return $false
    }
    $txt = [string]$rd.Text
    if (-not $script:DeviceReadOk) { Write-StudioLog '设备列表读取恢复正常，重新绑定设备' }
    $script:DeviceReadOk = $true
    $script:DeviceReadError = ''
    $script:DeviceChecks++
    $hw = Resolve-HardwareProfile $txt
    $newK = [int]$hw.kbd_dev
    if ([string]$hw.profile -ne [string]$script:DeviceProfileId) { $newK = -1 }   # 内置键盘型号对不上当前机型：不写键盘
    $newC = if ($script:DeviceProfileId -eq 'g16_7630') { -1 } else { [int]$hw.chassis_dev }
    $oldK = [int]$script:KbdDev; $oldC = [int]$script:ChassisDev
    if ($newK -eq $oldK -and $newC -eq $oldC) { return $false }
    $script:KbdDev = $newK
    $script:ChassisDev = $newC
    $script:AA16250KbdDev = $newK
    $script:AA16250ChassisDev = $newC
    $script:HwProfile.kbd_dev = $newK
    $script:HwProfile.chassis_dev = $newC
    $script:AA16250KbdGlobalCleared = $false
    $script:Sent = @{}
    $script:DeviceRebinds++
    Write-StudioLog ("设备编号变化：键盘 #{0} -> #{1}，机身 #{2} -> #{3}（-1 表示未找到，暂停对该设备写灯）" -f $oldK, $newK, $oldC, $newC)
    return $true
}
if ($script:DeviceProfileId -eq 'g16_7630') {
    $script:AA16250KeyboardOnly = $true
    $script:AA16250TwinMap = $G16TwinMap
    $script:AA16250DropIds = @($G16MissingIds)
} elseif ($script:DeviceProfileId -eq 'aa18250') {
    # 18 寸 AA18250 机身灯位与 16 寸不同：尾灯 0..30 (31颗)、外星人头 32、风扇 33..34、触控板 35..44 (10颗)，合计 44 颗 AW-ELC 灯；电源键在键盘侧 #19
    $ZoneLights['rear_bar'] = New-ZoneLightList 0 @(0..30)
    $ZoneLights['head'] = New-ZoneLightList 0 @(32)
    $ZoneLights['fans'] = New-ZoneLightList 0 @(33, 34)
    $ZoneLights['touchpad'] = New-ZoneLightList 0 @(35..44)
    $ZoneLights['power'] = New-ZoneLightList 1 @(19)
    $ZoneLights['chassis_all'] = New-ZoneLightList 0 (@(0..30) + @(32, 33, 34) + @(35..44))
    $ZoneLights['chassis'] = $ZoneLights['chassis_all']
    $ZoneLights['keyboard_all'] = New-ZoneLightList 1 $AA18KeyIds
    $ZoneLights['keyboard'] = $ZoneLights['keyboard_all']
    $ZoneLights['esc'] = New-ZoneLightList 1 @(0)
    $ZoneLights['wasd'] = New-ZoneLightList 1 @(43, 62, 63, 64)
    $ZoneLights['qwer'] = New-ZoneLightList 1 @(42, 43, 44, 45)
    $ZoneLights['number_row'] = New-ZoneLightList 1 @(21..30)
    $ZoneLights['f_row'] = New-ZoneLightList 1 @(1..12)
    $aa18All = New-Object System.Collections.ArrayList
    foreach ($l in $ZoneLights['chassis_all']) { [void]$aa18All.Add($l) }
    foreach ($l in $ZoneLights['keyboard_all']) { [void]$aa18All.Add($l) }
    $ZoneLights['all'] = $aa18All
    $AllLights = $ZoneLights['all']
}

function Get-KbdSetOne([int]$id, [string]$rgbText) {
    # 生成键盘单灯指令（含 G16 双灯珠镜像），返回字符串数组
    $out = @("$($script:KbdDev),$id,$rgbText")
    if ($script:DeviceProfileId -eq 'g16_7630' -and $G16TwinMap.ContainsKey($id)) { $out += "$($script:KbdDev),$($G16TwinMap[$id]),$rgbText" }
    return @($out | ForEach-Object { "setone=$_" })
}
$NumberRow = $ZoneLights['number_row']
$RearBar   = $ZoneLights['rear_bar']

function Test-ZoneName([string]$z) { return ($ZoneNames -contains $z.ToLower()) }

# ---------------- 帧（软件记录的当前灯色） ----------------
function New-Frame { $h = @{}; foreach ($l in $AllLights) { $h["$($l[0]):$($l[1])"] = @(0,0,0) }; return $h }
$script:Frame = New-Frame
$script:Sent  = @{}   # 最近一次成功下发的颜色

function ConvertTo-Rgb([string]$hex) {
    if ($null -eq $hex) { throw '颜色为空' }
    $c = ([string]$hex).Trim().TrimStart('#')
    if ($c -match '^[0-9a-fA-F]{3}$') { $c = "$($c[0])$($c[0])$($c[1])$($c[1])$($c[2])$($c[2])" }
    if ($c -notmatch '^[0-9a-fA-F]{6}$') { throw "颜色格式不对：$hex（应为 #RRGGBB）" }
    return ,@([Convert]::ToInt32($c.Substring(0,2),16), [Convert]::ToInt32($c.Substring(2,2),16), [Convert]::ToInt32($c.Substring(4,2),16))
}
function ConvertTo-Hex($rgb) { return ('#{0:X2}{1:X2}{2:X2}' -f [int]$rgb[0], [int]$rgb[1], [int]$rgb[2]) }
function Copy-Rgb($rgb) { return ,@([int]$rgb[0], [int]$rgb[1], [int]$rgb[2]) }
function Scale-Rgb($rgb, [double]$k) {
    $k = [math]::Max(0.0, [math]::Min(1.0, $k))
    return ,@([int][math]::Round($rgb[0]*$k), [int][math]::Round($rgb[1]*$k), [int][math]::Round($rgb[2]*$k))
}
function Copy-Frame($f) { $h = @{}; foreach ($k in $f.Keys) { $h[$k] = $f[$k] }; return $h }
function Set-FrameZone($f, [string]$zone, $rgb) {
    $z = $zone.ToLower()
    if (-not $ZoneLights.ContainsKey($z)) { throw "未知区域：$zone" }
    foreach ($l in $ZoneLights[$z]) { $f["$($l[0]):$($l[1])"] = $rgb }
}
function Set-FrameLight($f, $l, $rgb) { $f["$($l[0]):$($l[1])"] = $rgb }
function Get-FrameZoneHex($f, [string]$zone) {
    $arr = $ZoneLights[$zone.ToLower()]
    if ($null -eq $arr -or $arr.Count -eq 0) { return '#000000' }
    $l = $arr[0]
    return ConvertTo-Hex $f["$($l[0]):$($l[1])"]
}

# ---------------- 灯控（串行下发，只发有变化的灯） ----------------
$script:Cli = [ordered]@{ calls = 0; fails = 0; lastExit = $null; lastMs = $null; lastLights = 0; lastAt = $null; lastError = $null }
$script:DryRun = $false

function Register-LightResult($r) {
    $script:Cli.calls++
    $script:Cli.lastExit = $r.ExitCode
    $script:Cli.lastMs = $r.Ms
    $script:Cli.lastLights = $r.Count
    $script:Cli.lastAt = (Get-Date -Format 'HH:mm:ss')
    if ($r.ExitCode -ne 0) {
        # CLI 可能只完成了部分指令，下一帧必须重发。
        $script:Sent = @{}
        $script:Cli.fails++
        $script:Cli.lastFailureExit = $r.ExitCode
        $script:Cli.lastError = $r.Output
        Write-StudioLog "灯控失败 exit=$($r.ExitCode) $($r.Output)"
    }
}

# 本次请求里的写灯结果：没找到设备 / 设备列表读取失败 / 部分设备缺失，统一在回复时改成 ok=false 并说明原因
$script:WriteReport = @{ requested = 0; written = 0; unbound = 0; failed = $false; reasons = (New-Object System.Collections.ArrayList) }
function Reset-WriteReport { $script:WriteReport = @{ requested = 0; written = 0; unbound = 0; failed = $false; reasons = (New-Object System.Collections.ArrayList) } }
function Add-WriteReason([string]$why) { if ($why -and -not $script:WriteReport.reasons.Contains($why)) { [void]$script:WriteReport.reasons.Add($why) } }
# 启动后台灯效时，如果当前没有任何可写的目标设备，也如实报告（即使这一拍还没到写灯时间）
function Test-TargetsAvailable {
    [void](Update-DeviceBinding)
    $kMissing = [int]$script:KbdDev -lt 0
    $cMissing = $script:Mode -ne 'shortcuts' -and $script:HasChassis -and [int]$script:AA16250ChassisDev -lt 0
    if (-not $script:DeviceReadOk -or ($kMissing -and (-not $script:HasChassis -or $cMissing))) { Register-WriteOutcome 0 0 1 }
    elseif ($kMissing -or $cMissing) { Register-WriteOutcome 0 0 1 }
}
function Get-UnboundReason {
    if (-not $script:DeviceReadOk) { return $(if ($script:DeviceReadError) { [string]$script:DeviceReadError } else { '读取设备列表失败' }) + '，为避免写错设备，本次没有写灯' }
    $k = [int]$script:KbdDev -lt 0
    $c = $script:HasChassis -and [int]$script:ChassisDev -lt 0
    if ($k -and $c) { return '没有找到内置键盘和机身灯控制器，本次没有写灯' }
    if ($k) { return '没有找到内置键盘，键盘灯没有写入' }
    if ($c) { return '没有找到机身灯控制器，机身灯没有写入' }
    return '目标设备未找到，本次没有写灯'
}
function Register-WriteOutcome([int]$requested, [int]$written, [int]$unbound) {
    $script:WriteReport.requested += $requested
    $script:WriteReport.written += $written
    $script:WriteReport.unbound += $unbound
    if ($unbound -gt 0) { $script:WriteReport.failed = $true; Add-WriteReason (Get-UnboundReason) }
}

# 只给已识别的 16 寸内置键盘发送临时颜色。按 AlienRGB_SDK 的 V5 SetMultiColor 格式，
# 把 15 个灯位放入一个 64 字节报文，整帧只有一个结束和一个提交。
function New-GameKeyReports($items) {
    $reports = New-Object System.Collections.ArrayList
    [void]$reports.Add((New-RainbowReport @(0xCC,0x94)))
    [void]$reports.Add((New-RainbowReport @(0xCC,0x93)))
    $seen = @{}
    $offset = 64
    foreach ($it in $items) {
        $id = [int]$it[1]
        if ($it.Count -ne 5 -or $it[0] -ne 1 -or $id -notin $KbdIds -or $seen.ContainsKey($id)) { throw '键盘灯位无效' }
        $seen[$id] = $true
        if ($offset -eq 64) {
            $packet = New-RainbowReport @(0xCC,0x8C,0x02)
            [void]$reports.Add($packet)
            $offset = 4
        }
        $packet[$offset] = [byte]($id + 1)
        for ($i=1; $i -le 3; $i++) { $packet[$offset+$i] = [byte]$it[$i+1] }
        $offset += 4
    }
    if (!$seen.Count) { throw '没有键盘灯位' }
    [void]$reports.Add((New-RainbowReport @(0xCC,0x8C,0x13)))
    [void]$reports.Add((New-RainbowReport @(0xCC,0x8B,1,255)))
    Test-RainbowKeyboardReports $reports
    return ,$reports
}

function Invoke-GameLights($items, $play, [bool]$clear) {
    $keys = New-Object System.Collections.ArrayList
    $other = New-Object System.Collections.ArrayList
    foreach ($it in $items) {
        if ($it[0] -eq 1) { [void]$keys.Add($it) } else { [void]$other.Add($it) }
    }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    if ($keys.Count -and !$play.fallback -and $script:DeviceProfileId -eq 'a51' -and
        !$script:DryRun -and !$script:DeviceBindLocked -and $script:KbdDev -ge 0 -and
        $script:AA16250Cli -like '*.exe' -and !$script:RainbowOn['keyboard']) {
        try {
            # 只在本次短动画内复用已经核实的接口。编号变化后必须重新匹配。
            if (!$play.device -or $play.device.Index -ne $script:KbdDev) {
                $play.device = Resolve-RainbowKeyboard
            }
            $dev = $play.device
            if (!$dev.Supported -or !$dev.Path -or $dev.Index -ne $script:KbdDev) { throw '键盘接口未匹配' }
            $packets = New-GameKeyReports $keys
            if (!$script:AA16250KbdGlobalCleared -or ($clear -and !$play.started)) {
                if (!(Get-RainbowTestHid)) {
                    $null = & $script:AA16250Cli ("setglobal={0},0,1" -f $dev.Index) 2>&1
                    if ($LASTEXITCODE -ne 0) { throw '未能切换到静态灯色' }
                }
                $script:AA16250KbdGlobalCleared = $true
            }
            foreach ($packet in $packets) {
                if (!(Send-RainbowReport $dev.Path $packet)) { throw '整帧发送失败' }
            }
            if (!$play.started) { Write-StudioLog ("[游戏] 键盘整帧提交：{0} 灯，{1} 个颜色包，1 次提交" -f $keys.Count, ($packets.Count-4)) }
            $play.started = $true
        } catch {
            $play.fallback = $true
            Write-StudioLog "[游戏] 键盘回退至兼容写入：$_"
            if (Update-DeviceBinding -Force) { throw '设备变更，本次灯效中止' }
        }
        if (!$play.fallback) {
            if ($other.Count) {
                $r = Invoke-AA16250Lights -Items $other -Tag 'game-body'
                $r.Count += $keys.Count
                $r.Ms = $watch.ElapsedMilliseconds
                return $r
            }
            return [pscustomobject]@{ ExitCode=0; Count=$keys.Count; Ms=$watch.ElapsedMilliseconds; Output='' }
        }
    }
    if ($keys.Count -and $play.first) { Write-StudioLog "[游戏] 键盘兼容写入：$($script:DeviceProfileId)" }
    # 兼容路径让各行交错到达，不再先写完整第一行再写第二行。
    $ordered = New-Object System.Collections.ArrayList
    foreach ($it in ($keys | Sort-Object { ([int]$_[1] * 37) % 137 })) { [void]$ordered.Add($it) }
    foreach ($it in $other) { [void]$ordered.Add($it) }
    return Invoke-AA16250Lights -Items $ordered -DryRun:$script:DryRun -ForceClearKbdGlobal:$clear -Tag 'game'
}

function Send-Frame($f, [switch]$Force, [switch]$AllKeyboard, [switch]$KeyboardOnly, $GamePlay = $null) {
    if (Update-DeviceBinding) { $Force = $true }   # 编号变了：整帧重发到新编号
    $items = New-Object System.Collections.ArrayList
    foreach ($l in $AllLights) {
        if ($KeyboardOnly -and [int]$l[0] -ne 1) { continue }
        $k = "$($l[0]):$($l[1])"
        if ($GamePlay -and !$GamePlay.targets.ContainsKey($k)) { continue }
        $c = $f[$k]
        $s = $script:Sent[$k]
        if ($Force -or ($GamePlay -and $GamePlay.first) -or $null -eq $s -or $s[0] -ne $c[0] -or $s[1] -ne $c[1] -or $s[2] -ne $c[2]) {
            [void]$items.Add(@($l[0], $l[1], $c[0], $c[1], $c[2]))
        }
    }
    if ($script:RainbowStarted -and $items.Count -gt 0) {
        # 正在播放彩虹的分区：颜色没有变的灯不重写，免得只改键盘时盖掉机身彩虹、只改触摸板时结束键盘彩虹
        $keepItems = New-Object System.Collections.ArrayList
        foreach ($it in $items) {
            $drop = $false
            if ([int]$it[0] -eq 1 -and $script:RainbowOn['keyboard'] -and -not $KeyboardOnly) {
                $prevK = $script:Frame["1:$([int]$it[1])"]
                if ($null -ne $prevK -and [int]$prevK[0] -eq [int]$it[2] -and [int]$prevK[1] -eq [int]$it[3] -and [int]$prevK[2] -eq [int]$it[4]) { $drop = $true }
            }
            if ([int]$it[0] -eq 0 -and @($script:RainbowChassisZones | Where-Object { $script:RainbowOn[$_] }).Count -gt 0) {
                # 有机身分区在播放彩虹时，颜色没变的机身灯一律不重写
                $prev = $script:Frame["0:$([int]$it[1])"]
                if ($null -ne $prev -and [int]$prev[0] -eq [int]$it[2] -and [int]$prev[1] -eq [int]$it[3] -and [int]$prev[2] -eq [int]$it[4]) { $drop = $true }
            }
            if (-not $drop) { [void]$keepItems.Add($it) }
        }
        $items = $keepItems
    }
    if ($AllKeyboard -and -not $Force) {
        # 键盘只要有任意键变化（或保底重刷），就把全部键盘键成套下发；不额外清全局灯，避免闪烁
        $kbdChanged = $script:ForceKbdRefresh -eq $true
        if (-not $kbdChanged) { foreach ($it in $items) { if ([int]$it[0] -eq 1) { $kbdChanged = $true; break } } }
        if ($kbdChanged) {
            $have = @{}
            foreach ($it in $items) { $have["$($it[0]):$($it[1])"] = $true }
            foreach ($l in $KbdLights) {
                $k = "$($l[0]):$($l[1])"
                if (-not $have.ContainsKey($k)) { $c = $f[$k]; [void]$items.Add(@($l[0], $l[1], $c[0], $c[1], $c[2])) }
            }
        }
    }
    if ($items.Count -eq 0) {
        if ($Force) {
            # 强制整帧下发却没有任何可写目标：检查目标设备是否缺失
            $wantK = $false; $wantC = $false
            foreach ($l in $AllLights) { if ([int]$l[0] -eq 1) { $wantK = $true } elseif ([int]$l[0] -eq 0) { $wantC = $true } }
            $unb = 0
            if ($wantK -and [int]$script:KbdDev -lt 0) { $unb++ }
            if ($wantC -and -not $script:AA16250KeyboardOnly -and [int]$script:AA16250ChassisDev -lt 0) { $unb++ }
            if ($unb -gt 0) { Register-WriteOutcome 0 0 $unb }
        }
        return [pscustomobject]@{ ExitCode = 0; Count = 0; Ms = 0; Skipped = $true }
    }
    $unbound = 0; $requested = 0
    foreach ($it in $items) {
        if ($script:AA16250KeyboardOnly -and [int]$it[0] -ne 1) { continue }
        $requested++
        if ([int]$it[0] -eq 1 -and [int]$script:KbdDev -lt 0) { $unbound++ }
        elseif ([int]$it[0] -eq 0 -and [int]$script:AA16250ChassisDev -lt 0) { $unbound++ }
    }
    $cliItems = $items
    $rbw = $null
    if ($script:RainbowStarted -and $items.Count -gt 0) {
        # YMCC 启动过分区彩虹：只结束这次写到的分区；键盘被清掉时整套重发键盘，机身分区由彩虹上传写成静态颜色
        $rbw = Clear-RainbowBeforeWrite $items $f
        if ($rbw.KeyboardCleared) {
            $have = @{}
            foreach ($it in $items) { $have["$($it[0]):$($it[1])"] = $true }
            foreach ($l in $KbdLights) {
                $k = "$($l[0]):$($l[1])"
                if (-not $have.ContainsKey($k)) { $c = $f[$k]; [void]$items.Add(@($l[0], $l[1], $c[0], $c[1], $c[2])) }
            }
        }
        if ($rbw.ChassisHandled) {
            if (-not $rbw.ChassisOk) {
                $script:WriteReport.failed = $true
                Add-WriteReason '机身分区的彩虹波动没有结束，本次机身灯没有写入'
                return [pscustomobject]@{ ExitCode = 1; Count = 0; Ms = 0; Skipped = $false }
            }
            $cliItems = New-Object System.Collections.ArrayList
            foreach ($it in $items) {
                if ([int]$it[0] -eq 0 -and ($rbw.SkipChassisLeds -contains [int]$it[1])) { continue }
                [void]$cliItems.Add($it)
            }
        }
    }
    try {
        $clearGlobal = ($Force -or $script:ModeDirty) -and -not ($AllKeyboard -and -not $Force)
        if ($KeyboardOnly -and $rbw.KeyboardCleared) { $clearGlobal = $false }
        if ($GamePlay) {
            $r = Invoke-GameLights $cliItems $GamePlay $clearGlobal
        } else {
            $r = Invoke-AA16250Lights -Items $cliItems -DryRun:$script:DryRun -ForceClearKbdGlobal:$clearGlobal -Tag 'studio'
        }
    } catch {
        $r = @{ ExitCode = -1; Count = $items.Count; Ms = 0; Output = "$_" }
    }
    Register-LightResult $r
    if ($r.ExitCode -eq 0) { Register-WriteOutcome $requested ([int]$r.Count) $unbound }
    else { $script:WriteReport.failed = $true; Add-WriteReason "灯控失败（退出码 $($r.ExitCode)），请检查设备连接和灯控程序" }
    if ($r.ExitCode -eq 0) {
        $script:Frame = $f
        foreach ($it in $items) { $script:Sent["$($it[0]):$($it[1])"] = @($it[2], $it[3], $it[4]) }
    }
    return [pscustomobject]@{ ExitCode = $r.ExitCode; Count = $r.Count; Ms = $r.Ms; Skipped = $false }
}

# 一次性效果
$script:FxQueue = New-Object System.Collections.Queue
$script:LastEvent = $null
$script:EventLog = New-Object System.Collections.ArrayList

function Add-EventLog([string]$text) {
    $e = [ordered]@{ time = (Get-Date -Format 'HH:mm:ss'); text = $text }
    [void]$script:EventLog.Add($e)
    while ($script:EventLog.Count -gt 40) { $script:EventLog.RemoveAt(0) }
    $script:LastEvent = $e
}

# 游戏页和真实对局共用事件节奏。分区、主色和时长取自用户规则。
$GameRhythms = @{}
foreach ($group in @(
    @{name='强光衰减'; events='flashbang bomb_exploded'},
    @{name='心跳警报'; events='low_hp low_mana'},
    @{name='急促警报'; events='bomb_planted respawn_soon hit'},
    @{name='连击递强'; events='killstreak multikill first_blood ace ult_unlock'},
    @{name='点亮回落'; events='kill assist turret dragon herald horde baron roshan inhib'},
    @{name='渐亮确认'; events='bomb_defused respawn round_win victory day level_up'},
    @{name='渐暗退场'; events='round_loss defeat night dead'}
)) { foreach ($eventKey in $group.events.Split(' ')) { $GameRhythms[$eventKey]=$group.name } }

function Get-GameSteps([string]$style, [int]$n, [int]$hold) {
    if (!$n) { return @{ level=1; ms=0 } }
    if ($style -eq '强光衰减') {
        # 一次冲击，随后只降低亮度。旧版三闪改为三段余辉，避免黑白反复跳变。
        for ($i=0; $i -lt $n; $i++) {
            @{ level=[math]::Pow(0.36,$i); ms=$hold }
        }
        return
    }
    for ($i=0; $i -lt $n; $i++) {
        $gap = 0.42
        switch ($style) {
            '心跳警报' {
                if ($i % 2 -eq 0) { @{level=1; ms=$hold*0.44}; $gap=0.32 }
                else { @{level=0.72; ms=$hold*0.86}; $gap=1.2 }
            }
            '急促警报' { @{level=1; ms=$hold*0.48}; $gap=0.62 }
            '连击递强' { @{level=(0.32+0.68*($i+1)/$n); ms=$hold}; $gap=0.5 }
            '点亮回落' { @{level=1; ms=$hold*0.48}; @{level=0.28; ms=$hold*0.52} }
            '渐亮确认' { @{level=0.26; ms=$hold*0.3}; @{level=1; ms=$hold*0.7} }
            '渐暗退场' { @{level=1; ms=$hold*0.32}; @{level=0.42; ms=$hold*0.35}; @{level=0.1; ms=$hold*0.33} }
            default { @{level=1; ms=$hold} }
        }
        if ($i+1 -lt $n) { @{level=0; ms=$hold*$gap} }
    }
}

function Invoke-GameEffect($fx, $before, $codes, $n, $hold) {
    $play = @{ targets=@{}; fallback=$false; started=$false }
    foreach ($z in $fx.zones) {
        foreach ($l in $ZoneLights[$z]) {
            if ($script:AA16250KeyboardOnly -and $l[0] -ne 1) { continue }
            $play.targets["$($l[0]):$($l[1])"]=$true
        }
    }
    foreach ($l in $ZoneLights['power']) { $play.targets.Remove("$($l[0]):$($l[1])") }
    if (!$play.targets.Count) {
        $script:WriteReport.failed = $true
        Add-WriteReason '当前机型没有可用的游戏灯区，请选择键盘灯区'
        [void]$codes.Add(1)
        return
    }
    $style = $GameRhythms[$fx.eventId]
    $first = $true
    try {
        foreach ($step in (Get-GameSteps $style $n $hold)) {
            $frameNow = Copy-Frame $before
            $rgb = Scale-Rgb $fx.rgb $step.level
            foreach ($k in $play.targets.Keys) { $frameNow[$k]=$rgb }
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $play.first = $first
            $r = Send-Frame $frameNow -GamePlay $play
            $first = $false
            [void]$codes.Add($r.ExitCode)
            if ($r.ExitCode -ne 0) { break }
            # 发送耗时计入持续时长，避免每一拍再叠加进程启动时间。
            $rest = [int]$step.ms - $clock.ElapsedMilliseconds
            if ($step.ms -gt 0) { $rest = [math]::Max([long]$rest, [long]([math]::Min(45.0, [double]$step.ms))) }
            if ($rest -gt 0) { Start-Sleep -Milliseconds $rest }
        }
    } finally {
        if ($n -gt 0) {
            $play.first = $false
            $r = Send-Frame $before -GamePlay $play
            [void]$codes.Add($r.ExitCode)
        }
    }
}

function New-RuleFx([string]$label, $rule, [string]$source, [string]$eventId = '') {
    $zones = @($rule.zones | ForEach-Object { [string]$_ })
    if ($zones.Count -eq 0) { $zones = @('all') }
    return @{ eventId = $eventId; label = $label; zones = $zones; rgb = (ConvertTo-Rgb ([string]$rule.color)); flashes = [int]$rule.flashes; holdMs = [int]$rule.holdMs; source = $source }
}

function Invoke-Fx($fx) {
    # 同步播放一个效果：返回下发统计
    if ($script:DeathRun) { throw '阵亡动画播放中，请稍后再试' }
    $before = Copy-Frame $script:Frame
    $codes = New-Object System.Collections.ArrayList
    if (!$fx.eventId) {
        $lit = Copy-Frame $before
        foreach ($z in $fx.zones) { Set-FrameZone $lit $z $fx.rgb }
        $dark = Copy-Frame $before
        foreach ($z in $fx.zones) { Set-FrameZone $dark $z @(0,0,0) }
    }
    $hold = [math]::Max(0, [math]::Min(5000, [int]$fx.holdMs))
    $n = [math]::Max(0, [math]::Min(10, [int]$fx.flashes))
    if ($fx.eventId) {
        Invoke-GameEffect $fx $before $codes $n $hold
    } elseif ($n -le 0) {
        $r = Send-Frame $lit; [void]$codes.Add($r.ExitCode)
    } else {
        for ($i = 0; $i -lt $n; $i++) {
            $r = Send-Frame $lit; [void]$codes.Add($r.ExitCode)
            if ($hold -gt 0) { Start-Sleep -Milliseconds $hold }
            if ($i -lt $n - 1) {
                $r = Send-Frame $dark; [void]$codes.Add($r.ExitCode)
                if ($hold -gt 0) { Start-Sleep -Milliseconds ([int]($hold / 2)) }
            }
        }
        # 回到效果前的画面；若后台模式在跑，下一帧会自行覆盖
        $r = Send-Frame $before; [void]$codes.Add($r.ExitCode)
    }
    $script:ModeDirty = $true
    $bad = @($codes | Where-Object { $_ -ne 0 }).Count
    $res = [ordered]@{ label = $fx.label; source = $fx.source; zones = $fx.zones; color = (ConvertTo-Hex $fx.rgb); flashes = $n; cliCalls = $codes.Count; exitCodes = @($codes); allExitZero = ($bad -eq 0) }
    Add-EventLog ("{0}（{1}）灯控 {2} 次，退出码 {3}" -f $fx.label, $fx.source, $codes.Count, (($codes | Select-Object -Unique) -join ','))
    Write-StudioLog ("[效果] {0} 来源={1} 区域={2} 颜色={3} 闪={4} 调用={5} 退出码={6}" -f $fx.label, $fx.source, ($fx.zones -join '+'), (ConvertTo-Hex $fx.rgb), $n, $codes.Count, ($codes -join ','))
    return $res
}

# ---------------- 配置 ----------------
function Read-JsonFile([string]$path) { return (Get-Content -Raw -Encoding UTF8 $path | ConvertFrom-Json) }
function Write-JsonFile([string]$path, $obj) {
    $json = $obj | ConvertTo-Json -Depth 20
    [IO.File]::WriteAllText($path, $json, (New-Object Text.UTF8Encoding($false)))
}
function Get-Prop($o, [string]$name) {
    if ($null -eq $o) { return $null }
    if ($o -is [System.Collections.IDictionary]) { if ($o.Contains($name)) { return $o[$name] } else { return $null } }
    $p = $o.PSObject.Properties[$name]
    if ($p) { return $p.Value } else { return $null }
}
function Get-PropNames($o) {
    if ($null -eq $o) { return @() }
    if ($o -is [System.Collections.IDictionary]) { return @($o.Keys) }
    return @($o.PSObject.Properties | ForEach-Object { $_.Name })
}

function Test-Rule($rule, [string]$where, $errors) {
    if ($null -eq $rule) { [void]$errors.Add("$where 为空"); return }
    foreach ($z in @($rule.zones)) { if (-not $z -or -not (Test-ZoneName ([string]$z))) { [void]$errors.Add("$where 区域无效：$z") } }
    try { [void](ConvertTo-Rgb ([string]$rule.color)) } catch { [void]$errors.Add("$where 颜色无效：$($rule.color)") }
    $f = $rule.flashes; $h = $rule.holdMs
    if ($null -eq $f -or "$f" -notmatch '^\d+$' -or [int]$f -lt 0 -or [int]$f -gt 10) { [void]$errors.Add("$where flashes 应为 0-10 的整数") }
    if ($null -eq $h -or "$h" -notmatch '^\d+$' -or [int]$h -lt 0 -or [int]$h -gt 5000) { [void]$errors.Add("$where holdMs 应为 0-5000 的整数") }
}
function Test-ZoneMap($map, [string]$where, $errors) {
    $names = Get-PropNames $map
    if ($names.Count -eq 0) { [void]$errors.Add("$where 没有任何区域颜色") }
    foreach ($z in $names) {
        if (-not (Test-ZoneName $z)) { [void]$errors.Add("$where 区域无效：$z") }
        try { [void](ConvertTo-Rgb ([string](Get-Prop $map $z))) } catch { [void]$errors.Add("$where $z 颜色无效") }
    }
}
function Test-Config($cfg) {
    $errors = New-Object System.Collections.ArrayList
    if ($null -eq $cfg) { [void]$errors.Add('配置为空'); return ,$errors }
    foreach ($pn in (Get-PropNames $cfg.presets)) { Test-ZoneMap (Get-Prop $cfg.presets.$pn 'zones') "预设[$pn]" $errors }
    foreach ($g in @('cs2','dota2','lol')) {
        $rules = Get-Prop $cfg.game_rules $g
        foreach ($en in (Get-PropNames $rules)) { Test-Rule (Get-Prop $rules $en) "规则[$g.$en]" $errors }
    }
    foreach ($wn in (Get-PropNames $cfg.webhooks)) { Test-Rule (Get-Prop $cfg.webhooks $wn) "触发[$wn]" $errors }
    foreach ($ap in @($cfg.app_profiles)) {
        if ($null -eq $ap) { continue }
        if (-not $ap.process) { [void]$errors.Add('程序映射缺少 process') }
        if (-not $ap.preset -or -not ((Get-PropNames $cfg.presets) -contains [string]$ap.preset)) { [void]$errors.Add("程序映射[$($ap.process)] 指向不存在的预设：$($ap.preset)") }
    }
    $bands = @($cfg.gpu_thresholds.bands)
    if ($bands.Count -eq 0) { [void]$errors.Add('gpu_thresholds.bands 为空') }
    foreach ($b in $bands) {
        if ($null -eq $b) { continue }
        try { [void](ConvertTo-Rgb ([string]$b.color)) } catch { [void]$errors.Add("温度区间颜色无效：$($b.color)") }
        if ("$($b.max_temp)" -notmatch '^\d+(\.\d+)?$') { [void]$errors.Add("温度区间上限无效：$($b.max_temp)") }
    }
    if ($cfg.gpu_thresholds.bar_metric -and @('gpu','cpu') -notcontains [string]$cfg.gpu_thresholds.bar_metric) { [void]$errors.Add('bar_metric 只能是 gpu 或 cpu') }
    if ($cfg.gpu_thresholds.bar_color) { try { [void](ConvertTo-Rgb ([string]$cfg.gpu_thresholds.bar_color)) } catch { [void]$errors.Add('bar_color 颜色无效') } }
    $ss = Get-Prop $cfg 'skill_slots'
    if ($null -ne $ss) { Test-SkillSlots $ss $errors }
    $kps = Get-Prop $cfg 'keyboard_presets'
    if ($null -ne $kps) { foreach ($kn in (Get-PropNames $kps)) { $km = Get-Prop (Get-Prop $kps $kn) 'keys'; if ($null -ne $km) { Test-KeyMap $km "键盘预设[$kn]" $errors } } }
    return ,$errors
}

if (-not (Test-Path $ConfigFile)) {
    # 首次运行（例如 G16 测试包）没有配置文件时，写入一份干净默认配置
    $defaultCfg = @'
{
  "version": 1,
  "active_preset": null,
  "presets": {
    "外星人青": {
      "builtin": true,
      "zones": {
        "chassis_all": "#00D8FF",
        "keyboard_all": "#00A8CC",
        "head": "#00FFFF",
        "wasd": "#FFFFFF"
      }
    },
    "暗黑赛博": {
      "builtin": true,
      "zones": {
        "chassis_all": "#7A00FF",
        "keyboard_all": "#FF00A8",
        "head": "#00FFF0",
        "rear_bar": "#B000FF"
      }
    },
    "熔岩红": {
      "builtin": true,
      "zones": {
        "chassis_all": "#FF2A00",
        "keyboard_all": "#FF5500",
        "head": "#FF0000",
        "rear_bar": "#FF7A00"
      }
    },
    "低调办公白": {
      "builtin": true,
      "zones": {
        "chassis_all": "#303030",
        "keyboard_all": "#606060",
        "head": "#808080"
      }
    }
  },
  "game_rules": {
    "cs2": {
      "flashbang": {
        "label": "被闪光弹",
        "zones": [
          "all"
        ],
        "color": "#ffffff",
        "flashes": 3,
        "holdMs": 120
      },
      "bomb_planted": {
        "label": "炸弹已安放",
        "zones": [
          "head",
          "rear_bar",
          "esc"
        ],
        "color": "#ff3000",
        "flashes": 2,
        "holdMs": 400
      },
      "bomb_exploded": {
        "label": "炸弹爆炸",
        "zones": [
          "all"
        ],
        "color": "#ff6a00",
        "flashes": 3,
        "holdMs": 200
      },
      "bomb_defused": {
        "label": "炸弹拆除",
        "zones": [
          "all"
        ],
        "color": "#00c8ff",
        "flashes": 2,
        "holdMs": 300
      },
      "low_hp": {
        "label": "残血",
        "zones": [
          "head",
          "rear_bar",
          "wasd"
        ],
        "color": "#ff0000",
        "flashes": 2,
        "holdMs": 250
      },
      "kill": {
        "label": "击杀",
        "zones": [
          "head",
          "keyboard_all"
        ],
        "color": "#ffd700",
        "flashes": 1,
        "holdMs": 500
      },
      "round_win": {
        "label": "回合胜利",
        "zones": [
          "all"
        ],
        "color": "#00e060",
        "flashes": 2,
        "holdMs": 400
      },
      "round_loss": {
        "label": "回合失败",
        "zones": [
          "all"
        ],
        "color": "#600000",
        "flashes": 1,
        "holdMs": 800
      }
    },
    "dota2": {
      "low_hp": {
        "label": "残血",
        "zones": [
          "head",
          "rear_bar",
          "qwer"
        ],
        "color": "#ff0000",
        "flashes": 2,
        "holdMs": 250
      },
      "dead": {
        "label": "阵亡",
        "zones": [
          "all"
        ],
        "color": "#500000",
        "flashes": 1,
        "holdMs": 1000
      },
      "respawn": {
        "label": "复活",
        "zones": [
          "all"
        ],
        "color": "#00e060",
        "flashes": 1,
        "holdMs": 600
      },
      "killstreak": {
        "label": "连杀",
        "zones": [
          "head",
          "rear_bar",
          "keyboard_all"
        ],
        "color": "#ff8c00",
        "flashes": 3,
        "holdMs": 200
      },
      "roshan": {
        "label": "肉山状态变化",
        "zones": [
          "head",
          "rear_bar",
          "touchpad"
        ],
        "color": "#b000ff",
        "flashes": 2,
        "holdMs": 400
      },
      "night": {
        "label": "入夜",
        "zones": [
          "chassis_all",
          "keyboard_all"
        ],
        "color": "#102060",
        "flashes": 1,
        "holdMs": 800
      },
      "day": {
        "label": "天亮",
        "zones": [
          "chassis_all",
          "keyboard_all"
        ],
        "color": "#ffd890",
        "flashes": 1,
        "holdMs": 800
      }
    },
    "lol": {
      "hit": {
        "label": "受击掉血",
        "zones": [
          "chassis_all",
          "keyboard_all"
        ],
        "color": "#ff0000",
        "flashes": 2,
        "holdMs": 200
      },
      "low_hp": {
        "label": "残血告警",
        "zones": [
          "head",
          "rear_bar",
          "wasd"
        ],
        "color": "#ff0000",
        "flashes": 2,
        "holdMs": 250
      },
      "kill": {
        "label": "击杀",
        "zones": [
          "head",
          "rear_bar",
          "keyboard_all"
        ],
        "color": "#ffb400",
        "flashes": 2,
        "holdMs": 250
      },
      "multikill": {
        "label": "多杀",
        "zones": [
          "head",
          "rear_bar",
          "touchpad",
          "keyboard_all"
        ],
        "color": "#a000ff",
        "flashes": 3,
        "holdMs": 200
      },
      "turret": {
        "label": "推塔",
        "zones": [
          "head",
          "rear_bar",
          "qwer"
        ],
        "color": "#00dcff",
        "flashes": 1,
        "holdMs": 800
      },
      "dragon": {
        "label": "小龙",
        "zones": [
          "rear_bar",
          "fans",
          "touchpad"
        ],
        "color": "#ff6e00",
        "flashes": 1,
        "holdMs": 800
      },
      "baron": {
        "label": "大龙",
        "zones": [
          "head",
          "rear_bar",
          "fans",
          "touchpad"
        ],
        "color": "#dc00a0",
        "flashes": 2,
        "holdMs": 400
      },
      "ace": {
        "label": "团灭",
        "zones": [
          "all"
        ],
        "color": "#ffe696",
        "flashes": 3,
        "holdMs": 200
      }
    }
  },
  "app_profiles": [
    {
      "process": "JianyingPro",
      "note": "剪映",
      "preset": "暗黑赛博"
    },
    {
      "process": "steam",
      "note": "Steam",
      "preset": "外星人青"
    },
    {
      "process": "cs2",
      "note": "CS2",
      "preset": "熔岩红"
    },
    {
      "process": "dota2",
      "note": "Dota 2",
      "preset": "暗黑赛博"
    },
    {
      "process": "League of Legends",
      "note": "英雄联盟",
      "preset": "外星人青"
    },
    {
      "process": "msedge",
      "note": "Edge 浏览器",
      "preset": "低调办公白"
    }
  ],
  "gpu_thresholds": {
    "bands": [
      {
        "color": "#78c8ff",
        "name": "冰蓝",
        "max_temp": 50
      },
      {
        "color": "#00c850",
        "name": "翠绿",
        "max_temp": 65
      },
      {
        "color": "#ffaa00",
        "name": "琥珀黄",
        "max_temp": 75
      },
      {
        "color": "#ff0000",
        "name": "警报红",
        "max_temp": 999
      }
    ],
    "number_row_bar": true,
    "bar_metric": "gpu",
    "bar_color": "#FFFFFF"
  },
  "webhooks": {
    "order_new": {
      "label": "新订单 · 金色庆祝闪 3 次",
      "color": "#ffd700",
      "flashes": 3,
      "holdMs": 250,
      "zones": [
        "all"
      ]
    },
    "live_alert": {
      "label": "直播提醒 · 霓虹警报",
      "color": "#ff00c8",
      "flashes": 4,
      "holdMs": 150,
      "zones": [
        "head",
        "rear_bar",
        "touchpad"
      ]
    },
    "stealth": {
      "label": "低调暗白",
      "color": "#202020",
      "flashes": 1,
      "holdMs": 250,
      "zones": [
        "all"
      ]
    }
  },
  "settings": {
    "low_hp_percent": 30,
    "lol_hit_drop_percent": 5,
    "lol_endpoint": "https://127.0.0.1:2999/liveclientdata/allgamedata"
  },
  "keyboard_presets": {
    "黑神话：悟空 · 键位指引": {
      "keys": {
        "0": "#DCE8FF",
        "1": "#000000",
        "2": "#000000",
        "3": "#000000",
        "4": "#000000",
        "5": "#000000",
        "6": "#000000",
        "7": "#000000",
        "8": "#000000",
        "9": "#000000",
        "10": "#000000",
        "11": "#000000",
        "12": "#000000",
        "13": "#000000",
        "14": "#000000",
        "15": "#000000",
        "20": "#000000",
        "21": "#FFD000",
        "22": "#FFD000",
        "23": "#FFD000",
        "24": "#FFD000",
        "25": "#000000",
        "26": "#000000",
        "27": "#000000",
        "28": "#000000",
        "29": "#000000",
        "30": "#000000",
        "31": "#000000",
        "32": "#000000",
        "33": "#000000",
        "35": "#000000",
        "19": "#000000",
        "40": "#000000",
        "42": "#00E660",
        "43": "#00E5FF",
        "44": "#DCE8FF",
        "45": "#00E660",
        "46": "#FF4500",
        "47": "#000000",
        "48": "#000000",
        "49": "#000000",
        "50": "#000000",
        "51": "#DCE8FF",
        "52": "#000000",
        "53": "#000000",
        "54": "#000000",
        "55": "#000000",
        "16": "#000000",
        "59": "#000000",
        "61": "#000000",
        "62": "#00E5FF",
        "63": "#00E5FF",
        "64": "#00E5FF",
        "65": "#FF4500",
        "66": "#000000",
        "67": "#000000",
        "68": "#000000",
        "69": "#000000",
        "70": "#000000",
        "71": "#000000",
        "72": "#000000",
        "73": "#000000",
        "74": "#000000",
        "18": "#000000",
        "81": "#00E5FF",
        "82": "#000000",
        "83": "#B040FF",
        "84": "#B040FF",
        "85": "#B040FF",
        "86": "#B040FF",
        "87": "#DCE8FF",
        "88": "#000000",
        "89": "#000000",
        "90": "#000000",
        "91": "#000000",
        "92": "#000000",
        "94": "#000000",
        "114": "#000000",
        "17": "#000000",
        "100": "#00E5FF",
        "101": "#000000",
        "103": "#000000",
        "104": "#000000",
        "105": "#00E5FF",
        "107": "#00E5FF",
        "110": "#00E5FF",
        "111": "#000000",
        "112": "#000000",
        "109": "#000000",
        "133": "#000000",
        "134": "#000000",
        "135": "#000000"
      },
      "savedAt": "2026-12-22 13:43"
    },
    "黑神话：悟空 · 柔光底色版": {
      "keys": {
        "10": "#122838",
        "63": "#00E5FF",
        "30": "#122838",
        "20": "#122838",
        "49": "#122838",
        "62": "#00E5FF",
        "22": "#FFD000",
        "13": "#122838",
        "47": "#122838",
        "73": "#122838",
        "91": "#122838",
        "3": "#122838",
        "8": "#122838",
        "12": "#122838",
        "65": "#FF4500",
        "40": "#122838",
        "104": "#122838",
        "14": "#122838",
        "101": "#122838",
        "26": "#122838",
        "17": "#122838",
        "28": "#122838",
        "4": "#122838",
        "50": "#122838",
        "45": "#00E660",
        "61": "#122838",
        "83": "#B040FF",
        "85": "#B040FF",
        "105": "#00E5FF",
        "82": "#122838",
        "23": "#FFD000",
        "51": "#DCE8FF",
        "114": "#122838",
        "109": "#122838",
        "55": "#122838",
        "103": "#122838",
        "71": "#122838",
        "59": "#122838",
        "86": "#B040FF",
        "69": "#122838",
        "54": "#122838",
        "66": "#122838",
        "43": "#00E5FF",
        "87": "#DCE8FF",
        "111": "#122838",
        "35": "#122838",
        "5": "#122838",
        "6": "#122838",
        "53": "#122838",
        "44": "#DCE8FF",
        "72": "#122838",
        "11": "#122838",
        "70": "#122838",
        "134": "#122838",
        "68": "#122838",
        "1": "#122838",
        "92": "#122838",
        "2": "#122838",
        "33": "#122838",
        "88": "#122838",
        "67": "#122838",
        "27": "#122838",
        "16": "#122838",
        "64": "#00E5FF",
        "24": "#FFD000",
        "19": "#122838",
        "29": "#122838",
        "133": "#122838",
        "94": "#122838",
        "9": "#122838",
        "74": "#122838",
        "7": "#122838",
        "52": "#122838",
        "81": "#00E5FF",
        "107": "#00E5FF",
        "48": "#122838",
        "90": "#122838",
        "21": "#FFD000",
        "46": "#FF4500",
        "0": "#DCE8FF",
        "135": "#122838",
        "110": "#00E5FF",
        "112": "#122838",
        "84": "#B040FF",
        "32": "#122838",
        "89": "#122838",
        "31": "#122838",
        "15": "#122838",
        "25": "#122838",
        "18": "#122838",
        "42": "#00E660",
        "100": "#00E5FF"
      },
      "savedAt": "2026-12-22 14:17"
    }
  },
  "skill_slots": [
    {
      "id": "skill_1",
      "label": "技能 1",
      "key_name": "1",
      "light_id": 21,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_2",
      "label": "技能 2",
      "key_name": "2",
      "light_id": 22,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_3",
      "label": "技能 3",
      "key_name": "3",
      "light_id": 23,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_4",
      "label": "技能 4",
      "key_name": "4",
      "light_id": 24,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_5",
      "label": "技能 5",
      "key_name": "5",
      "light_id": 25,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_6",
      "label": "技能 6",
      "key_name": "6",
      "light_id": 26,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_Q",
      "label": "技能 Q",
      "key_name": "Q",
      "light_id": 42,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_E",
      "label": "技能 E",
      "key_name": "E",
      "light_id": 44,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_R",
      "label": "技能 R",
      "key_name": "R",
      "light_id": 45,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    },
    {
      "id": "skill_F",
      "label": "技能 F",
      "key_name": "F",
      "light_id": 65,
      "x": 0,
      "y": 0,
      "base_rgb": [
        0,
        0,
        0
      ],
      "ready_color": "#00E5FF",
      "cd_color": "#220505",
      "flash_color": "#FFFFFF",
      "threshold": 0.62,
      "enabled": false
    }
  ],
  "hp_bar": {
    "enabled": false,
    "x1": 0,
    "y1": 0,
    "x2": 0,
    "y2": 0,
    "full_rgb": [
      219,
      218,
      214
    ],
    "healthy_color": "#00A838",
    "mid_color": "#5C2A08",
    "low_color": "#A80E1C",
    "low_threshold": 30,
    "mid_threshold": 60,
    "sync_rear": true,
    "death_white": true
  },
  "wow_beacon": {
    "keys": [
      {
        "key_name": "1",
        "light_id": 21
      },
      {
        "key_name": "2",
        "light_id": 22
      },
      {
        "key_name": "3",
        "light_id": 23
      },
      {
        "key_name": "4",
        "light_id": 24
      },
      {
        "key_name": "5",
        "light_id": 25
      },
      {
        "key_name": "6",
        "light_id": 26
      },
      {
        "key_name": "Q",
        "light_id": 42
      },
      {
        "key_name": "E",
        "light_id": 44
      },
      {
        "key_name": "R",
        "light_id": 45
      },
      {
        "key_name": "F",
        "light_id": 65
      },
      {
        "key_name": "C",
        "light_id": 85
      },
      {
        "key_name": "V",
        "light_id": 86
      }
    ],
    "ready_color": "#00E5FF",
    "cd_color": "#220505",
    "proc_color": "#FFE600",
    "proc_flash_color": "#FFFFFF",
    "oom_color": "#B400FF",
    "empty_color": "#000000",
    "low_hp_percent": 35,
    "low_hp_color": "#FF1030",
    "low_hp_zones": [
      "rear_bar",
      "fans"
    ],
    "base_color": "#101418",
    "base_zones": [
      "keyboard_all"
    ]
  }
}
'@
    [IO.File]::WriteAllText($ConfigFile, $defaultCfg, (New-Object Text.UTF8Encoding($false)))
    Write-StudioLog '[配置] 未找到 custom_config.json，已生成默认配置'
}
$script:Config = Read-JsonFile $ConfigFile

function Save-Config($cfg) {
    if (Test-Path $ConfigFile) { Copy-Item $ConfigFile $BackupFile -Force }
    Write-JsonFile $ConfigFile $cfg
    $script:Config = $cfg
}

function Get-PresetMap([string]$name) {
    $p = Get-Prop $script:Config.presets $name
    if ($null -eq $p) { return $null }
    return (Get-Prop $p 'zones')
}
function Get-GameRule([string]$game, [string]$ev) {
    $rules = Get-Prop $script:Config.game_rules $game
    return (Get-Prop $rules $ev)
}
function Apply-ZoneMap($map, $frame) {
    # 先涂大区域，再涂小区域，保证小区域覆盖大区域
    $names = @(Get-PropNames $map)
    $order = @('all','chassis','chassis_all','keyboard','keyboard_all')
    $sorted = @($names | Where-Object { $order -contains $_.ToLower() }) + @($names | Where-Object { $order -notcontains $_.ToLower() })
    foreach ($z in $sorted) { Set-FrameZone $frame $z (ConvertTo-Rgb ([string](Get-Prop $map $z))) }
}

# ---------------- 硬件读数 ----------------
$smi = Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'
$script:Gpu = [ordered]@{ name = $null; temp = $null; util = $null; power = $null; at = $null; error = $null; sampledAt = [datetime]::MinValue }
function Update-Gpu {
    if (((Get-Date) - $script:Gpu.sampledAt).TotalSeconds -lt 1.5) { return }
    $script:Gpu.sampledAt = Get-Date
    try {
        $out = (& $smi --query-gpu=name,temperature.gpu,utilization.gpu,power.draw --format=csv,noheader,nounits 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) { throw "nvidia-smi exit=$LASTEXITCODE $out" }
        $p = @(($out -split "\r?\n")[0] -split ',' | ForEach-Object { $_.Trim() })
        $script:Gpu.name = $p[0]; $script:Gpu.temp = [double]$p[1]; $script:Gpu.util = [double]($p[2] -replace '[^\d\.]','')
        $script:Gpu.power = $(if ($p[3] -match '^[0-9.]+$') { [double]$p[3] } else { $null })
        $script:Gpu.at = Get-Date -Format 'HH:mm:ss'; $script:Gpu.error = $null
    } catch { $script:Gpu.error = "$_" }
}
$script:Sys = [ordered]@{ cpu = $null; ram = $null; sampledAt = [datetime]::MinValue }
function Update-Sys {
    if (((Get-Date) - $script:Sys.sampledAt).TotalSeconds -lt 2) { return }
    $script:Sys.sampledAt = Get-Date
    try {
        $script:Sys.cpu = [math]::Round([double](Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'").PercentProcessorTime, 1)
        $os = Get-CimInstance Win32_OperatingSystem
        $script:Sys.ram = [math]::Round(100.0 * ($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / $os.TotalVisibleMemorySize, 1)
    } catch {}
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
if (-not ('StudioNative' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class StudioNative {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
}
"@
}
$script:Fg = [ordered]@{ process = $null; title = $null; pid = $null }
function Update-Foreground {
    try {
        $h = [StudioNative]::GetForegroundWindow()
        if ($h -eq [IntPtr]::Zero) { $script:Fg.process = $null; return }
        $procId = [uint32]0
        [void][StudioNative]::GetWindowThreadProcessId($h, [ref]$procId)
        $p = Get-Process -Id $procId -ErrorAction Stop
        $script:Fg.process = $p.ProcessName; $script:Fg.pid = [int]$procId; $script:Fg.title = $p.MainWindowTitle
    } catch { $script:Fg.process = $null }
}

# 屏幕取色：缩小后按左 / 中 / 右三等分求平均色
$script:Ambi = [ordered]@{ left = $null; center = $null; right = $null; overall = $null; at = $null; captureMs = $null; error = $null; frames = 0 }
function Get-ScreenColors {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $full = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($full)
    try {
        $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
        $w = 96; $h = [int](96 * $b.Height / $b.Width)
        $small = New-Object System.Drawing.Bitmap $full, $w, $h
        try {
            $sum = @(@(0,0,0), @(0,0,0), @(0,0,0)); $cnt = @(0,0,0)
            for ($y = 0; $y -lt $h; $y += 2) {
                for ($x = 0; $x -lt $w; $x += 2) {
                    $c = $small.GetPixel($x, $y)
                    $idx = [math]::Min(2, [int][math]::Floor(3 * $x / $w))
                    $sum[$idx][0] += $c.R; $sum[$idx][1] += $c.G; $sum[$idx][2] += $c.B; $cnt[$idx]++
                }
            }
            $res = @()
            for ($i = 0; $i -lt 3; $i++) { $n = [math]::Max(1, $cnt[$i]); $res += ,@( [int]($sum[$i][0]/$n), [int]($sum[$i][1]/$n), [int]($sum[$i][2]/$n) ) }
            $all = @( [int](($res[0][0]+$res[1][0]+$res[2][0])/3), [int](($res[0][1]+$res[1][1]+$res[2][1])/3), [int](($res[0][2]+$res[1][2]+$res[2][2])/3) )
            $sw.Stop()
            $script:Ambi.left = ConvertTo-Hex $res[0]; $script:Ambi.center = ConvertTo-Hex $res[1]; $script:Ambi.right = ConvertTo-Hex $res[2]
            $script:Ambi.overall = ConvertTo-Hex $all; $script:Ambi.at = Get-Date -Format 'HH:mm:ss'; $script:Ambi.captureMs = $sw.ElapsedMilliseconds
            $script:Ambi.error = $null; $script:Ambi.frames++
            return @{ left = $res[0]; center = $res[1]; right = $res[2]; all = $all }
        } finally { $small.Dispose() }
    } finally { $g.Dispose(); $full.Dispose() }
}
function Boost-Color($rgb) {
    # 屏幕平均色往往偏暗，拉亮到最大分量至少 140，保留色相
    $m = [math]::Max($rgb[0], [math]::Max($rgb[1], $rgb[2]))
    if ($m -le 0) { return ,@(0,0,0) }
    if ($m -ge 140) { return (Copy-Rgb $rgb) }
    $k = 140.0 / $m
    return ,@( [int][math]::Min(255, $rgb[0]*$k), [int][math]::Min(255, $rgb[1]*$k), [int][math]::Min(255, $rgb[2]*$k) )
}

function Get-TempBandColor([double]$t) {
    $bands = @($script:Config.gpu_thresholds.bands | Sort-Object { [double]$_.max_temp })
    foreach ($b in $bands) { if ($t -lt [double]$b.max_temp) { return @{ color = (ConvertTo-Rgb ([string]$b.color)); name = [string]$b.name } } }
    $last = $bands[-1]
    return @{ color = (ConvertTo-Rgb ([string]$last.color)); name = [string]$last.name }
}

function ConvertFrom-Hsv([double]$h, [double]$s, [double]$v) {
    $h = ($h % 360 + 360) % 360
    $c = $v * $s; $x = $c * (1 - [math]::Abs((($h / 60) % 2) - 1)); $m = $v - $c
    $rr = 0; $gg = 0; $bb = 0
    switch ([int][math]::Floor($h / 60)) {
        0 { $rr=$c; $gg=$x; $bb=0 } 1 { $rr=$x; $gg=$c; $bb=0 } 2 { $rr=0; $gg=$c; $bb=$x }
        3 { $rr=0; $gg=$x; $bb=$c } 4 { $rr=$x; $gg=0; $bb=$c } default { $rr=$c; $gg=0; $bb=$x }
    }
    return ,@( [int](($rr+$m)*255), [int](($gg+$m)*255), [int](($bb+$m)*255) )
}

# ---------------- 模式引擎 ----------------
$script:Mode = 'idle'
$script:ModeOpts = @{}
$script:ModeState = @{}
$script:ModeStarted = $null
$script:ModeTicks = 0
$script:ModeDirty = $true
$script:ModeInfo = [ordered]@{}
$ModeIntervalMs = @{ shortcuts = 60; idle = 1000; hardware_bar = 1500; ambilight = 300; anim_scanner = 0; anim_wave = 0; timer = 200; app_auto = 1000; lol_live = 500; skill_watcher = 150; wow_beacon = 120; custom_keys = 1000 }
$ValidModes = @('idle','shortcuts','hardware_bar','ambilight','anim_scanner','anim_wave','timer','app_auto','lol_live','skill_watcher','wow_beacon','custom_keys')

function Start-Mode([string]$mode, $opts) {
    if ($ValidModes -notcontains $mode) { throw "未知模式：$mode（可用：$($ValidModes -join ', ')）" }
    if ($script:DeathRun) { Stop-DeathCurtain -Restore }
    $script:FxQueue.Clear()
    $prev = $script:Mode
    if ($prev -ne $mode) { $script:PrevMode = $prev }
    if ($mode -eq 'skill_watcher' -and $prev -eq 'custom_keys') {
        # 记下进入联动前键盘上的单键配色，联动中保存技能位重新铺底图时也用它
        $curKeys = Get-KeyboardKeyMap
        if (Test-KeyColorsLit $curKeys) { $script:LastKeyColors = $curKeys }
    }
    $script:Mode = $mode
    $script:ModeOpts = @{}
    foreach ($n in (Get-PropNames $opts)) { $script:ModeOpts[$n] = Get-Prop $opts $n }
    $script:ModeState = @{}
    $script:ModeStarted = Get-Date
    $script:ModeTicks = 0
    $script:ModeDirty = $true
    $script:ModeInfo = [ordered]@{}
    $script:NextTick = [datetime]::MinValue
    if ($mode -eq 'lol_live') { Reset-LolState }
    if ($mode -eq 'timer') {
        $sec = 60
        if ($script:ModeOpts.ContainsKey('seconds') -and $script:ModeOpts['seconds']) { $sec = [double]$script:ModeOpts['seconds'] }
        elseif ($script:ModeOpts.ContainsKey('minutes') -and $script:ModeOpts['minutes']) { $sec = [double]$script:ModeOpts['minutes'] * 60 }
        if ($sec -lt 1) { $sec = 1 }; if ($sec -gt 86400) { $sec = 86400 }
        $script:ModeState.seconds = $sec
        $script:ModeState.end = (Get-Date).AddSeconds($sec)
        $script:ModeState.finished = $false
    }
    Write-StudioLog "[模式] $prev -> $mode"
}

function Step-HardwareBar {
    Update-Gpu; Update-Sys
    if ($null -eq $script:Gpu.temp) { return }
    $band = Get-TempBandColor ([double]$script:Gpu.temp)
    $f = New-Frame
    Set-FrameZone $f 'chassis_all' $band.color
    Set-FrameZone $f 'keyboard_all' (Scale-Rgb $band.color 0.25)
    $gt = $script:Config.gpu_thresholds
    $showBar = ($null -eq $gt.number_row_bar) -or [bool]$gt.number_row_bar
    $metric = if ($gt.bar_metric) { [string]$gt.bar_metric } else { 'gpu' }
    if ($script:ModeOpts.ContainsKey('metric') -and $script:ModeOpts['metric']) { $metric = [string]$script:ModeOpts['metric'] }
    $val = if ($metric -eq 'cpu') { $script:Sys.cpu } else { $script:Gpu.util }
    $lit = 0
    if ($showBar) {
        $barColor = if ($gt.bar_color) { ConvertTo-Rgb ([string]$gt.bar_color) } else { @(255,255,255) }
        if ($null -ne $val -and [double]$val -gt 0) { $lit = [int][math]::Ceiling([double]$val / 10.0) }
        if ($lit -gt 10) { $lit = 10 }
        for ($i = 0; $i -lt $NumberRow.Count; $i++) {
            if ($i -lt $lit) { Set-FrameLight $f $NumberRow[$i] $barColor } else { Set-FrameLight $f $NumberRow[$i] (Scale-Rgb $barColor 0.06) }
        }
    }
    $script:ModeInfo = [ordered]@{ gpuTemp = $script:Gpu.temp; gpuUtil = $script:Gpu.util; gpuPower = $script:Gpu.power; cpu = $script:Sys.cpu; band = $band.name; bandColor = (ConvertTo-Hex $band.color); barMetric = $metric; barValue = $val; barLitKeys = $lit; barShown = $showBar }
    [void](Send-Frame $f)
}

function Step-Ambilight {
    try { $c = Get-ScreenColors } catch { $script:Ambi.error = "$_"; Write-StudioLog "屏幕取色失败：$_"; return }
    $left = Boost-Color $c.left; $center = Boost-Color $c.center; $right = Boost-Color $c.right; $all = Boost-Color $c.all
    $f = New-Frame
    $n = $RearBar.Count
    for ($i = 0; $i -lt $n; $i++) {
        $seg = [math]::Min(2, [int][math]::Floor(3 * $i / $n))
        $col = @($left, $center, $right)[$seg]
        Set-FrameLight $f $RearBar[$i] $col
    }
    Set-FrameZone $f 'head' $center
    Set-FrameZone $f 'touchpad' $all
    Set-FrameZone $f 'power' $all
    Set-FrameZone $f 'fans' $center
    # 键盘：左侧按键跟屏幕左侧，右侧按键跟屏幕右侧，其余跟中间
    foreach ($l in $ZoneLights['keyboard_all']) {
        $id = $l[1]
        if (@(42,43,62,63,83,84,40,61,81,21,22,23,24,25) -contains $id) { Set-FrameLight $f $l $left }
        elseif (@(49,50,51,52,53,68,69,70,71,72,89,90,91,92,26,27,28,29,30) -contains $id) { Set-FrameLight $f $l $right }
        else { Set-FrameLight $f $l $center }
    }
    $script:ModeInfo = [ordered]@{ screenLeft = $script:Ambi.left; screenCenter = $script:Ambi.center; screenRight = $script:Ambi.right; screenOverall = $script:Ambi.overall; captureMs = $script:Ambi.captureMs; frames = $script:Ambi.frames; error = $script:Ambi.error }
    [void](Send-Frame $f)
}

function Step-Scanner {
    $t = ((Get-Date) - $script:ModeStarted).TotalSeconds
    $n = $RearBar.Count
    $period = 2.4
    $ph = ($t % $period) / $period
    $pos = if ($ph -lt 0.5) { $ph * 2 * ($n - 1) } else { (2 - $ph * 2) * ($n - 1) }
    $color = if ($script:ModeOpts.ContainsKey('color') -and $script:ModeOpts['color']) { ConvertTo-Rgb ([string]$script:ModeOpts['color']) } else { @(255,20,20) }
    if ($script:ModeDirty) { $f = New-Frame } else { $f = Copy-Frame $script:Frame }
    for ($i = 0; $i -lt $n; $i++) {
        $d = [math]::Abs($i - $pos)
        $k = [math]::Exp(-($d * $d) / 5.5)
        Set-FrameLight $f $RearBar[$i] (Scale-Rgb $color (0.04 + 0.96 * $k))
    }
    $pulse = 0.35 + 0.65 * (0.5 + 0.5 * [math]::Sin($t * 2 * [math]::PI / $period))
    Set-FrameZone $f 'head' (Scale-Rgb $color $pulse)
    $script:ModeInfo = [ordered]@{ position = [math]::Round($pos, 1); headBrightness = [math]::Round($pulse, 2); color = (ConvertTo-Hex $color) }
    [void](Send-Frame $f)
}

function Step-Wave {
    $t = ((Get-Date) - $script:ModeStarted).TotalSeconds
    $f = New-Frame
    $speed = 40
    Set-FrameZone $f 'head' (ConvertFrom-Hsv ($t * $speed) 1 1)
    Set-FrameZone $f 'power' (ConvertFrom-Hsv ($t * $speed + 30) 1 1)
    Set-FrameZone $f 'fans' (ConvertFrom-Hsv ($t * $speed + 60) 1 1)
    $n = $RearBar.Count
    for ($i = 0; $i -lt $n; $i++) { Set-FrameLight $f $RearBar[$i] (ConvertFrom-Hsv ($t * $speed + $i * 12) 1 1) }
    $tp = $ZoneLights['touchpad']
    for ($i = 0; $i -lt $tp.Count; $i++) { Set-FrameLight $f $tp[$i] (ConvertFrom-Hsv ($t * $speed + 180 + $i * 20) 1 1) }
    $kb = $ZoneLights['keyboard_all']
    for ($i = 0; $i -lt $kb.Count; $i++) { Set-FrameLight $f $kb[$i] (ConvertFrom-Hsv ($t * $speed + 90 + ($kb[$i][1] % 20) * 14) 0.9 0.9) }
    $script:ModeInfo = [ordered]@{ hue = [int](($t * $speed) % 360) }
    [void](Send-Frame $f)
}

function Step-Timer {
    $st = $script:ModeState
    $remain = ($st.end - (Get-Date)).TotalSeconds
    if ($remain -lt 0) { $remain = 0 }
    if (-not $st.finished) {
        $lit = [int][math]::Ceiling(10.0 * $remain / $st.seconds)
        if ($lit -gt 10) { $lit = 10 }
        $key = "t$lit"
        if ($script:ModeDirty -or $st.lastKey -ne $key) {
            $f = New-Frame
            $col = if ($remain / $st.seconds -lt 0.2) { @(255,60,0) } else { @(0,200,255) }
            Set-FrameZone $f 'head' $col
            Set-FrameZone $f 'rear_bar' (Scale-Rgb $col 0.5)
            for ($i = 0; $i -lt $NumberRow.Count; $i++) { if ($i -lt $lit) { Set-FrameLight $f $NumberRow[$i] $col } }
            if ((Send-Frame $f).ExitCode -eq 0) { $st.lastKey = $key }
        }
        $script:ModeInfo = [ordered]@{ totalSeconds = $st.seconds; remainingSeconds = [math]::Round($remain, 1); litKeys = $lit; finished = $false }
        if ($remain -le 0) {
            $st.finished = $true
            $fx = @{ label = "倒计时结束（$($st.seconds) 秒）"; zones = @('all'); rgb = @(255,200,0); flashes = 4; holdMs = 150; source = 'timer' }
            [void](Invoke-Fx $fx)
            $f = New-Frame; Set-FrameZone $f 'head' @(255,200,0); [void](Send-Frame $f)
            $script:ModeInfo = [ordered]@{ totalSeconds = $st.seconds; remainingSeconds = 0; litKeys = 0; finished = $true }
        }
    }
}

function Step-AppAuto {
    Update-Foreground
    $fg = $script:Fg.process
    $match = $null
    if ($fg) {
        foreach ($ap in @($script:Config.app_profiles)) {
            if ($null -eq $ap -or -not $ap.process) { continue }
            $want = ([string]$ap.process) -replace '\.exe$', ''
            if ($fg -ieq $want) { $match = $ap; break }
        }
    }
    $preset = if ($match) { [string]$match.preset } else { $null }
    $key = "$fg|$preset"
    if ($script:ModeDirty -or $script:ModeState.lastKey -ne $key) {
        if ($preset) {
            $map = Get-PresetMap $preset
            if ($map) {
                $f = New-Frame; Apply-ZoneMap $map $f
                if ((Send-Frame $f).ExitCode -ne 0) { $script:ModeState.lastKey = $null; return }
                $script:ActivePreset = $preset
                Add-EventLog "前台程序 $fg -> 预设 $preset"
            }
        }
        $script:ModeState.lastKey = $key
    }
    $script:ModeInfo = [ordered]@{ foreground = $fg; foregroundTitle = $script:Fg.title; matchedPreset = $preset; appliedPreset = $script:ActivePreset }
}

# ---- 英雄联盟 ----
# 官方 Live Client Data API（https://127.0.0.1:2999/liveclientdata/allgamedata）字段核对（2026-12-22，本机游戏程序字符串表 + 实机返回）：
#   activePlayer: summonerName / riotId / riotIdGameName / riotIdTagLine / currentGold / level / abilities.R.abilityLevel
#   activePlayer.championStats: currentHealth / maxHealth / resourceValue / resourceMax / resourceType
#   allPlayers[]: summonerName / riotId / riotIdGameName / riotIdTagLine / isDead / respawnTimer / team
#   events.Events[]: GameStart, MinionsSpawning, ChampionKill(KillerName/VictimName/Assisters), Multikill(KillerName/KillStreak),
#     DragonKill, HordeKill, HeraldKill, BaronKill(KillerName/Stolen), FirstBlood(Recipient), Ace(Acer/AcingTeam),
#     TurretKilled, FirstBrick, InhibKilled, InhibRespawningSoon, InhibRespawned, GameEnd(Result = Win / Lose / Neither)
# 新增规则只在内存里补默认值，不改写 custom_config.json；用户已保存的规则优先。
$LolDefaultRules = [ordered]@{
    assist        = [ordered]@{ label = '助攻';         zones = @('keyboard_all', 'rear_bar');            color = '#40C0FF'; flashes = 1; holdMs = 350 }
    first_blood   = [ordered]@{ label = '一血';         zones = @('keyboard_all', 'head');               color = '#FF3C00'; flashes = 3; holdMs = 200 }
    herald        = [ordered]@{ label = '峡谷先锋';     zones = @('rear_bar', 'head', 'touchpad');       color = '#B040FF'; flashes = 1; holdMs = 800 }
    horde         = [ordered]@{ label = '虚空巢虫';     zones = @('rear_bar', 'fans');                   color = '#C060FF'; flashes = 1; holdMs = 600 }
    inhib         = [ordered]@{ label = '破水晶';       zones = @('keyboard_all', 'rear_bar', 'head');   color = '#00FFC8'; flashes = 2; holdMs = 300 }
    death         = [ordered]@{ label = '阵亡白幕';     zones = @('all');                                color = '#464E5C'; flashes = 0; holdMs = 0 }
    respawn_soon  = [ordered]@{ label = '复活倒计时';   zones = @('head', 'rear_bar', 'f_row');          color = '#FFFFFF'; flashes = 1; holdMs = 150 }
    respawn       = [ordered]@{ label = '复活';         zones = @('all');                                color = '#00E060'; flashes = 1; holdMs = 500 }
    level_up      = [ordered]@{ label = '升级';         zones = @('keyboard_all', 'head');               color = '#FFF4C0'; flashes = 1; holdMs = 300 }
    ult_unlock    = [ordered]@{ label = '大招解锁';     zones = @('qwer', 'head', 'rear_bar');           color = '#FFD700'; flashes = 3; holdMs = 180 }
    low_mana      = [ordered]@{ label = '低蓝提醒';     zones = @('f_row', 'number_row');                color = '#3050FF'; flashes = 2; holdMs = 200 }
    victory       = [ordered]@{ label = '胜利';         zones = @('all');                                color = '#FFD700'; flashes = 3; holdMs = 300 }
    defeat        = [ordered]@{ label = '失败';         zones = @('all');                                color = '#402020'; flashes = 1; holdMs = 1200 }
}
function Add-LolDefaults {
    $cfg = $script:Config
    if ($null -eq $cfg) { return }
    if ($null -eq (Get-Prop $cfg 'game_rules')) { $cfg | Add-Member -NotePropertyName game_rules -NotePropertyValue ([pscustomobject]@{}) -Force }
    $rules = Get-Prop $cfg.game_rules 'lol'
    if ($null -eq $rules) { $rules = [pscustomobject]@{}; $cfg.game_rules | Add-Member -NotePropertyName lol -NotePropertyValue $rules -Force }
    foreach ($k in $LolDefaultRules.Keys) {
        if ($null -eq (Get-Prop $rules $k)) { $rules | Add-Member -NotePropertyName $k -NotePropertyValue ([pscustomobject]$LolDefaultRules[$k]) -Force }
    }
    if ($null -eq (Get-Prop $cfg 'settings')) { $cfg | Add-Member -NotePropertyName settings -NotePropertyValue ([pscustomobject]@{}) -Force }
    if ($null -eq (Get-Prop $cfg.settings 'lol_gold_remind')) { $cfg.settings | Add-Member -NotePropertyName lol_gold_remind -NotePropertyValue 1300 -Force }
    if ($null -eq (Get-Prop $cfg.settings 'lol_low_mana_percent')) { $cfg.settings | Add-Member -NotePropertyName lol_low_mana_percent -NotePropertyValue 20 -Force }
}
Add-LolDefaults

$script:Lol = @{}
function Reset-LolState {
    $script:Lol = @{
        prevHp = $null; seen = (New-Object 'System.Collections.Generic.HashSet[int]'); first = $true; connected = $false; polls = 0; errors = 0; lastError = $null
        lowActive = $false; lowManaActive = $false; dead = $false; respawnSoonDone = $false; prevLevel = $null; prevR = $null; tick = 0; deathCount = 0
        lastEvent = $null; lastBaseKey = ''
    }
}
Reset-LolState

if (-not ('AA16250LoopbackCert' -as [type])) {
    Add-Type -TypeDefinition @"
using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
public static class AA16250LoopbackCert {
    public static void Enable() {
        ServicePointManager.ServerCertificateValidationCallback = delegate(object sender, X509Certificate cert, X509Chain chain, SslPolicyErrors errors) {
            HttpWebRequest req = sender as HttpWebRequest;
            if (req != null) { string h = req.RequestUri.Host; if (h == "127.0.0.1" || h == "localhost" || h == "::1") return true; }
            return errors == SslPolicyErrors.None;
        };
    }
}
"@
}
[AA16250LoopbackCert]::Enable()
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Invoke-LolEvent([string]$ev, [string]$detail) {
    $rule = Get-GameRule 'lol' $ev
    if ($null -eq $rule) { return }
    $label = if ($rule.label) { "英雄联盟 · $($rule.label)" } else { "英雄联盟 · $ev" }
    if ($detail) { $label += " $detail" }
    $script:Lol.lastEvent = [ordered]@{ name = $ev; label = $label; at = (Get-Date -Format 'HH:mm:ss') }
    if ($ev -eq 'death') {
        # 阵亡：直接播放本软件现有的死亡白幕（全机冷灰白 -> 逐行熄灭 -> 全黑），期间到达的其它事件照常排队
        Add-EventLog "$label（死亡白幕）"
        Write-StudioLog "[LoL] $label -> 播放死亡白幕"
        $script:Lol.deathCount++
        Start-DeathCurtain 'lol_live'
        $script:Lol.lastBaseKey = ''
        return
    }
    $script:FxQueue.Enqueue((New-RuleFx $label $rule 'lol_live' $ev))
}

# 本人的全部可用名字（事件里的 KillerName / Assisters / Recipient 可能是 summonerName、riotId 或 riotIdGameName）
function Get-LolNames($ap, $me) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($v in @($ap.summonerName, $ap.riotId, $ap.riotIdGameName)) { if ($v) { [void]$set.Add(([string]$v).Trim()) } }
    if ($me) {
        foreach ($p in @('summonerName', 'riotId', 'riotIdGameName')) {
            foreach ($v in @($me.$p)) { if ($v) { [void]$set.Add(([string]$v).Trim()) } }
        }
        if ($me.riotIdGameName -and $me.riotIdTagLine) { [void]$set.Add(("{0}#{1}" -f $me.riotIdGameName, $me.riotIdTagLine)) }
    }
    return ,$set
}
function Test-LolName($set, $name) {
    if ($null -eq $name) { return $false }
    $n = ([string]$name).Trim()
    if (-not $n) { return $false }
    return $set.Contains($n)
}
function Find-LolSelf($players, $ap) {
    $cands = @()
    foreach ($v in @($ap.summonerName, $ap.riotId)) { if ($v) { $cands += ([string]$v).Trim() } }
    foreach ($p in $players) { foreach ($c in $cands) { if ($p.summonerName -and ([string]$p.summonerName).Trim() -ieq $c) { return $p } } }
    $cands = @()
    foreach ($v in @($ap.riotIdGameName)) { if ($v) { $cands += ([string]$v).Trim() } }
    if ($ap.riotId -and ([string]$ap.riotId).IndexOf('#') -ge 0) { $cands += ([string]$ap.riotId).Split('#')[0].Trim() }
    foreach ($p in $players) { foreach ($c in $cands) { if ($p.riotIdGameName -and ([string]$p.riotIdGameName).Trim() -ieq $c) { return $p } } }
    return $null
}

function Get-LolSetting([string]$name, [double]$fallback) {
    $v = To-Num (Get-Prop $script:Config.settings $name)
    if ($null -eq $v) { return $fallback }
    return [double]$v
}

# 把一排灯按比例点亮：$lights 为帧内灯位列表，pct 0..100，$on 为亮色，$off 为底色
function Set-LolBar($f, $lights, [double]$pct, $on, $off) {
    $n = @($lights).Count
    if ($n -eq 0) { return }
    $pct = [math]::Max(0.0, [math]::Min(100.0, $pct))
    $lit = [int][math]::Ceiling($n * $pct / 100.0 - 0.0001)
    if ($pct -gt 0 -and $lit -lt 1) { $lit = 1 }
    for ($i = 0; $i -lt $n; $i++) {
        $f["$($lights[$i][0]):$($lights[$i][1])"] = $(if ($i -lt $lit) { $on } else { $off })
    }
}
function Get-LolHpColor([double]$pct) {
    if ($pct -ge 60) { return ,@(0, 200, 60) }
    if ($pct -ge 30) { return ,@(230, 180, 0) }
    return ,@(230, 20, 20)
}
function Get-LolManaColor([string]$type, [bool]$low, [int]$tick) {
    if ($low -and ($tick % 2 -eq 1)) { return ,@(20, 20, 60) }
    switch (([string]$type).ToUpper()) {
        'MANA'    { return ,@(0, 90, 255) }
        'ENERGY'  { return ,@(255, 220, 0) }
        'FURY'    { return ,@(255, 60, 0) }
        'RAGE'    { return ,@(255, 60, 0) }
        'FEROCITY' { return ,@(255, 90, 0) }
        'SHIELD'  { return ,@(220, 220, 220) }
        default   { return ,@(170, 60, 255) }
    }
}
function Set-LolKey($f, [string]$key, $rgb) {
    $ids = @(Get-ShortcutKeyIds $key | ForEach-Object { $_ })
    foreach ($id in $ids) { $k = "1:$([int]$id)"; if ($f.Keys -contains $k) { $f[$k] = $rgb } }
}

# 实时底灯：F1-F6 血量条、F7-F12 蓝量/能量条；有后灯条的机型后灯条左半血量、右半蓝量；够钱时 P 键闪金
function Update-LolBase($s) {
    if ($script:DeathRun) { return }
    $f = New-Frame
    $off = @(14, 14, 18)
    $fRow = @($ZoneLights['f_row'])
    $half = [int][math]::Floor($fRow.Count / 2)
    $hpLights = @($fRow | Select-Object -First $half)
    $mpLights = @($fRow | Select-Object -Skip $half)
    $rear = @()
    if ($script:HasChassis) { $rear = @($ZoneLights['rear_bar']) }
    $rearHalf = [int][math]::Floor($rear.Count / 2)
    if ($s.dead) {
        # 阵亡期间保持全黑默哀；复活倒计时最后 3 秒由 respawn_soon 轻闪提示
    } else {
        foreach ($l in $KbdLights) { $f["$($l[0]):$($l[1])"] = @(4, 4, 6) }
        $hpCol = Get-LolHpColor $s.hpPct
        if ($s.hasMana) {
            Set-LolBar $f $hpLights $s.hpPct $hpCol $off
            Set-LolBar $f $mpLights $s.manaPct (Get-LolManaColor $s.resourceType $s.lowMana $s.tick) $off
            if ($rear.Count -gt 0) {
                Set-LolBar $f @($rear | Select-Object -First $rearHalf) $s.hpPct $hpCol $off
                Set-LolBar $f @($rear | Select-Object -Skip $rearHalf) $s.manaPct (Get-LolManaColor $s.resourceType $s.lowMana $s.tick) $off
            }
        } else {
            Set-LolBar $f $fRow $s.hpPct $hpCol $off
            if ($rear.Count -gt 0) { Set-LolBar $f $rear $s.hpPct $hpCol $off }
        }
        if ($s.goldRemind) {
            $gold = if ($s.tick % 2 -eq 0) { @(255, 190, 0) } else { @(70, 50, 0) }
            Set-LolKey $f 'P' $gold
        }
    }
    $key = ($f.Values | ForEach-Object { "$($_[0]),$($_[1]),$($_[2])" }) -join ';'
    if ($script:ModeDirty -or $key -ne $script:Lol.lastBaseKey) {
        if ((Send-Frame $f).ExitCode -eq 0) { $script:Lol.lastBaseKey = $key }
        else { $script:Lol.lastBaseKey = '' }
    }
}

function Step-LolLive {
    $ep = [string]$script:Config.settings.lol_endpoint
    if ($script:ModeOpts.ContainsKey('endpoint') -and $script:ModeOpts['endpoint']) { $ep = [string]$script:ModeOpts['endpoint'] }
    $u = [Uri]$ep
    if (@('127.0.0.1','localhost','::1') -notcontains $u.Host) { $script:ModeInfo = [ordered]@{ error = '只允许连接本机 127.0.0.1 的对局接口' }; return }
    $script:Lol.polls++
    try {
        $data = Invoke-RestMethod -Uri $ep -TimeoutSec 2
        if (-not $script:Lol.connected) { Write-StudioLog '[LoL] 已连接对局接口'; Add-EventLog '英雄联盟：已连接对局接口' }
        $script:Lol.connected = $true; $script:Lol.lastError = $null
    } catch {
        if ($script:Lol.connected) { Write-StudioLog '[LoL] 对局接口断开'; Add-EventLog '英雄联盟：对局接口断开（对局结束？）'; Reset-LolState }
        $script:Lol.errors++; $script:Lol.lastError = '未连接到对局（游戏未开局或未安装）'
        $script:ModeInfo = [ordered]@{ connected = $false; endpoint = $ep; polls = $script:Lol.polls; note = $script:Lol.lastError }
        return
    }
    $script:Lol.tick++
    $first = [bool]$script:Lol.first
    $ap = $data.activePlayer
    $players = @(); if ($data.allPlayers) { $players = @($data.allPlayers) }
    $meP = Find-LolSelf $players $ap
    $names = Get-LolNames $ap $meP
    $me = [string]$ap.riotIdGameName
    if (-not $me) { $me = [string]$ap.summonerName }
    if (-not $me -and $meP) { $me = [string]$meP.summonerName }

    $cs = $ap.championStats
    $hp = [double](To-Num $cs.currentHealth); $maxHp = [double](To-Num $cs.maxHealth)
    if ($null -eq (To-Num $cs.currentHealth)) { $hp = 0.0 }
    $pct = if ($maxHp -gt 0) { 100.0 * $hp / $maxHp } else { 100.0 }
    $resMax = To-Num $cs.resourceMax; $resVal = To-Num $cs.resourceValue
    $hasMana = ($null -ne $resMax -and $resMax -gt 0)
    $manaPct = if ($hasMana -and $null -ne $resVal) { 100.0 * $resVal / $resMax } else { $null }
    $resType = [string]$cs.resourceType
    $gold = To-Num $ap.currentGold
    $level = To-Num $ap.level
    $rLvl = $null
    if ($ap.abilities -and $ap.abilities.R) { $rLvl = To-Num $ap.abilities.R.abilityLevel }

    $lowPct = Get-LolSetting 'low_hp_percent' 30
    $hitPct = Get-LolSetting 'lol_hit_drop_percent' 5
    $goldNeed = Get-LolSetting 'lol_gold_remind' 1300
    $lowManaPct = Get-LolSetting 'lol_low_mana_percent' 20

    # 阵亡判定：allPlayers 里本人 isDead，或本人血量 <= 0
    $deadByList = $false
    $respawn = $null
    if ($meP) {
        $deadByList = [bool]$meP.isDead
        $respawn = To-Num $meP.respawnTimer
    }
    $dead = $deadByList -or ($maxHp -gt 0 -and $hp -le 0)

    $events = @(); if ($data.events -and $data.events.Events) { $events = @($data.events.Events) }
    $newEvents = @()
    foreach ($e in $events) { if ($script:Lol.seen.Add([int]$e.EventID) -and -not $first) { $newEvents += $e } }

    # 受击掉血（阵亡那一下交给死亡白幕）
    if (-not $first -and $null -ne $script:Lol.prevHp -and $maxHp -gt 0 -and -not $dead) {
        if (100.0 * ($script:Lol.prevHp - $hp) / $maxHp -ge $hitPct) { Invoke-LolEvent 'hit' ("血量 {0:N0}->{1:N0}" -f $script:Lol.prevHp, $hp) }
    }

    # 阵亡沿 false -> true
    if (-not $first -and $dead -and -not $script:Lol.dead) {
        $script:Lol.respawnSoonDone = $false
        Invoke-LolEvent 'death' ''
    }
    # 复活沿 true -> false
    if (-not $first -and -not $dead -and $script:Lol.dead) {
        if ($script:DeathRun.source -eq 'lol_live') { Stop-DeathCurtain }
        Invoke-LolEvent 'respawn' ''
    }
    if (-not $dead) { $script:Lol.respawnSoonDone = $false }
    $script:Lol.dead = $dead

    # 复活倒计时最后 3 秒（每次阵亡只提示一次）
    if ($dead -and $null -ne $respawn -and $respawn -gt 0 -and $respawn -le 3 -and -not $script:Lol.respawnSoonDone) {
        $script:Lol.respawnSoonDone = $true
        Invoke-LolEvent 'respawn_soon' ("{0:N1} 秒" -f $respawn)
    }

    # 升级 / 大招解锁
    if (-not $first -and $null -ne $level -and $null -ne $script:Lol.prevLevel -and $level -gt $script:Lol.prevLevel) {
        Invoke-LolEvent 'level_up' ("{0} 级" -f $level)
    }
    $ultByLevel = $false
    if (-not $first -and $null -ne $level -and $null -ne $script:Lol.prevLevel -and $level -gt $script:Lol.prevLevel) {
        foreach ($m in @(6, 11, 16)) { if ($script:Lol.prevLevel -lt $m -and $level -ge $m) { $ultByLevel = $true } }
    }
    $ultByR = (-not $first -and $null -ne $rLvl -and $null -ne $script:Lol.prevR -and $rLvl -gt $script:Lol.prevR)
    if ($ultByLevel -or $ultByR) { Invoke-LolEvent 'ult_unlock' $(if ($null -ne $rLvl) { "大招 {0} 级" -f $rLvl } else { '' }) }

    # 对局事件
    $map = @{ TurretKilled = 'turret'; DragonKill = 'dragon'; BaronKill = 'baron'; Ace = 'ace'; HeraldKill = 'herald'; HordeKill = 'horde'; InhibKilled = 'inhib' }
    foreach ($e in $newEvents) {
        $name = [string]$e.EventName
        switch ($name) {
            'ChampionKill' {
                if (Test-LolName $names $e.KillerName) { Invoke-LolEvent 'kill' '' }
                elseif (@($e.Assisters | Where-Object { Test-LolName $names $_ }).Count -gt 0) { Invoke-LolEvent 'assist' '' }
            }
            'Multikill' {
                if (-not $e.KillerName -or (Test-LolName $names $e.KillerName)) { Invoke-LolEvent 'multikill' $(if ($e.KillStreak) { "{0} 杀" -f $e.KillStreak } else { '' }) }
            }
            'FirstBlood' {
                if (-not $e.Recipient -or (Test-LolName $names $e.Recipient)) { Invoke-LolEvent 'first_blood' '' }
            }
            'GameEnd' {
                $res = [string]$e.Result
                if ($res -ieq 'Win') { Invoke-LolEvent 'victory' '' }
                elseif ($res -ieq 'Lose') { Invoke-LolEvent 'defeat' '' }
            }
            default {
                if ($map.Keys -contains $name) { Invoke-LolEvent $map[$name] '' }
            }
        }
    }

    # 残血 / 低蓝（进入沿触发一次）
    $low = ($hp -gt 0 -and $pct -lt $lowPct -and -not $dead)
    if ($low -and -not $script:Lol.lowActive -and -not $first) { Invoke-LolEvent 'low_hp' ("{0:N0}%" -f $pct) }
    $script:Lol.lowActive = $low
    $lowMana = ($hasMana -and $null -ne $manaPct -and $manaPct -lt $lowManaPct -and -not $dead)
    if ($lowMana -and -not $script:Lol.lowManaActive -and -not $first) { Invoke-LolEvent 'low_mana' ("{0:N0}%" -f $manaPct) }
    $script:Lol.lowManaActive = $lowMana

    $goldRemind = ($null -ne $gold -and $gold -ge $goldNeed -and -not $dead)

    $script:Lol.prevHp = $hp
    if ($null -ne $level) { $script:Lol.prevLevel = $level }
    if ($null -ne $rLvl) { $script:Lol.prevR = $rLvl }
    $script:Lol.first = $false

    Update-LolBase @{
        dead = $dead; hpPct = $pct; hasMana = $hasMana; manaPct = $(if ($null -ne $manaPct) { $manaPct } else { 0.0 })
        resourceType = $resType; lowMana = $lowMana; goldRemind = $goldRemind; tick = [int]$script:Lol['tick']
    }

    $script:ModeInfo = [ordered]@{
        connected = $true; endpoint = $ep; polls = $script:Lol.polls; player = $me
        level = $level; rLevel = $rLvl
        hpPercent = [math]::Round($pct, 1)
        manaPercent = $(if ($null -ne $manaPct) { [math]::Round($manaPct, 1) } else { $null })
        resourceType = $resType
        gold = $(if ($null -ne $gold) { [math]::Floor($gold) } else { $null })
        goldRemind = $goldRemind; goldThreshold = $goldNeed
        isDead = $dead
        respawnTimer = $(if ($null -ne $respawn) { [math]::Round($respawn, 1) } else { $null })
        lowMana = $lowMana
        deathCount = $script:Lol.deathCount
        lastEvent = $script:Lol.lastEvent
        matchedSelf = ($null -ne $meP)
    }
}

$script:NextTick = [datetime]::MinValue
function Step-Mode {
    if ($script:Mode -eq 'idle') { return }
    # 动画独占灯光，仍然采集对局和血条，及时响应复活。
    if ($script:DeathRun -and $script:Mode -notin @('lol_live','skill_watcher')) { return }
    if ((Get-Date) -lt $script:NextTick) { return }
    $script:ModeTicks++
    try {
        switch ($script:Mode) {
            'hardware_bar' { Step-HardwareBar }
            'ambilight'    { Step-Ambilight }
            'anim_scanner' { Step-Scanner }
            'anim_wave'    { Step-Wave }
            'timer'        { Step-Timer }
            'app_auto'     { Step-AppAuto }
            'lol_live'     { Step-LolLive }
            'skill_watcher' { Step-SkillWatcher }
            'wow_beacon'   { Step-WowBeacon }
            'custom_keys'  { Step-CustomKeys }
            'shortcuts'    { Step-Shortcuts }
        }
    } catch { Write-StudioLog "[模式 $($script:Mode)] 出错：$_"; $script:ModeInfo.error = "$_" }
    $script:ModeDirty = $false
    $iv = [int]$ModeIntervalMs[$script:Mode]
    $script:NextTick = (Get-Date).AddMilliseconds($iv)
}

# ---------------- 游戏状态推送（Valve GSI） ----------------
$script:Gsi = @{
    cs2 = @{ count = 0; lastAt = $null; prev = $null; lastEvents = @() }
    dota2 = @{ count = 0; lastAt = $null; prev = $null; lastEvents = @() }
}
function To-Num($v) { if ($null -eq $v) { return $null }; $d = 0.0; if ([double]::TryParse("$v", [ref]$d)) { return $d } return $null }

function Get-Cs2Events($d, $prev) {
    $ev = @()
    $pl = Get-Prop $d 'player'
    $st = Get-Prop $pl 'state'
    $ms = Get-Prop $pl 'match_stats'
    $round = Get-Prop $d 'round'
    $team = [string](Get-Prop $pl 'team')
    $cur = @{
        health = To-Num (Get-Prop $st 'health'); flashed = To-Num (Get-Prop $st 'flashed'); kills = To-Num (Get-Prop $ms 'kills')
        bomb = [string](Get-Prop $round 'bomb'); phase = [string](Get-Prop $round 'phase'); win = [string](Get-Prop $round 'win_team'); team = $team
    }
    if ($null -ne $prev) {
        if ($null -ne $cur.flashed -and $cur.flashed -ge 100 -and ($null -eq $prev.flashed -or $prev.flashed -lt 100)) { $ev += 'flashbang' }
        if ($cur.bomb -eq 'planted' -and $prev.bomb -ne 'planted') { $ev += 'bomb_planted' }
        if ($cur.bomb -eq 'exploded' -and $prev.bomb -ne 'exploded') { $ev += 'bomb_exploded' }
        if ($cur.bomb -eq 'defused' -and $prev.bomb -ne 'defused') { $ev += 'bomb_defused' }
        $low = [double]$script:Config.settings.low_hp_percent; if (-not $low) { $low = 30 }
        if ($null -ne $cur.health -and $null -ne $prev.health -and $cur.health -gt 0 -and $cur.health -le $low -and $prev.health -gt $low) { $ev += 'low_hp' }
        if ($null -ne $cur.kills -and $null -ne $prev.kills -and $cur.kills -gt $prev.kills) { $ev += 'kill' }
        if ($cur.phase -eq 'over' -and $prev.phase -ne 'over' -and $cur.win) {
            if ($team -and $cur.win -eq $team) { $ev += 'round_win' } else { $ev += 'round_loss' }
        }
    }
    return @{ events = $ev; state = $cur }
}

function Get-Dota2Events($d, $prev) {
    $ev = @()
    $hero = Get-Prop $d 'hero'; $player = Get-Prop $d 'player'; $map = Get-Prop $d 'map'
    $aliveRaw = Get-Prop $hero 'alive'
    $dayRaw = Get-Prop $map 'daytime'
    $cur = @{
        hp = To-Num (Get-Prop $hero 'health_percent'); alive = $(if ($null -eq $aliveRaw) { $null } else { [bool]$aliveRaw })
        streak = To-Num (Get-Prop $player 'kill_streak'); daytime = $(if ($null -eq $dayRaw) { $null } else { [bool]$dayRaw })
        roshan = [string](Get-Prop $map 'roshan_state')
    }
    if ($null -ne $prev) {
        $low = [double]$script:Config.settings.low_hp_percent; if (-not $low) { $low = 30 }
        if ($null -ne $cur.hp -and $null -ne $prev.hp -and $cur.hp -gt 0 -and $cur.hp -le $low -and $prev.hp -gt $low -and $cur.alive -ne $false) { $ev += 'low_hp' }
        if ($null -ne $cur.alive -and $null -ne $prev.alive) {
            if (-not $cur.alive -and $prev.alive) { $ev += 'dead' }
            if ($cur.alive -and -not $prev.alive) { $ev += 'respawn' }
        }
        if ($null -ne $cur.streak -and $null -ne $prev.streak -and $cur.streak -gt $prev.streak -and $cur.streak -ge 3) { $ev += 'killstreak' }
        if ($cur.roshan -and $prev.roshan -and $cur.roshan -ne $prev.roshan) { $ev += 'roshan' }
        if ($null -ne $cur.daytime -and $null -ne $prev.daytime -and $cur.daytime -ne $prev.daytime) { if ($cur.daytime) { $ev += 'day' } else { $ev += 'night' } }
    }
    return @{ events = $ev; state = $cur }
}

function Receive-Gsi([string]$game, $d) {
    $g = $script:Gsi[$game]
    $g.count++; $g.lastAt = Get-Date -Format 'HH:mm:ss'
    if ($game -eq 'cs2') { $r = Get-Cs2Events $d $g.prev } else { $r = Get-Dota2Events $d $g.prev }
    $g.prev = $r.state
    $played = @()
    foreach ($ev in $r.events) {
        $rule = Get-GameRule $game $ev
        if ($null -eq $rule) { continue }
        $label = "$(if ($game -eq 'cs2') { 'CS2' } else { 'Dota 2' }) · $(if ($rule.label) { $rule.label } else { $ev })"
        $fx = New-RuleFx $label $rule "gsi/$game" $ev
        if ($script:DeathRun) { $script:FxQueue.Enqueue($fx) }
        else { $played += ,(Invoke-Fx $fx) }
    }
    $g.lastEvents = @($r.events)
    return [ordered]@{ ok = $true; game = $game; received = $g.count; events = @($r.events); played = $played; state = $r.state }
}


# ================= 技能冷却联动 / 魔兽信标 / 单键自定义 / 多机型配置 =================
# 屏幕取点与像素采样只读取屏幕画面，不读取游戏内存、不模拟按键；灯色全部经 AlienFX-AA16250.ps1 下发。

# 高 DPI 缩放（本机 150%）下让取点坐标与截屏像素一一对应
if (-not ('StudioDpi' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class StudioDpi {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
}
"@
}
try { if (-not [StudioDpi]::SetProcessDpiAwarenessContext([IntPtr](-4))) { [void][StudioDpi]::SetProcessDPIAware() } } catch { try { [void][StudioDpi]::SetProcessDPIAware() } catch {} }

$ProfilesDir = Join-Path $here 'profiles'
$KbdLights = $ZoneLights['keyboard_all']
$KbdIds = @($KbdLights | ForEach-Object { [int]$_[1] })
$KbdNames = @{}
if ($script:DeviceProfileId -eq 'aa18250') {
    foreach ($k in $AA18KeyTable.Keys) { $KbdNames[[int]$k] = [string]$AA18KeyTable[$k] }
} else {
    foreach ($l in $ZoneData.zones.keyboard_all.lights) { $KbdNames[[int]$l.id] = [string]$l.name }
}

function Get-DefaultSkillSlots {
    $defs = @(
        @('skill_1','1',21), @('skill_2','2',22), @('skill_3','3',23), @('skill_4','4',24), @('skill_5','5',25),
        @('skill_6','6',26), @('skill_Q','Q',42), @('skill_E','E',44), @('skill_R','R',45), @('skill_F','F',65)
    )
    $out = @()
    foreach ($d in $defs) {
        $out += [pscustomobject][ordered]@{
            id = $d[0]; label = "技能 $($d[1])"; key_name = $d[1]; light_id = [int]$d[2]; x = 0; y = 0
            base_rgb = @(0,0,0); ready_color = '#00E5FF'; cd_color = '#220505'; flash_color = '#FFFFFF'; threshold = 0.62; enabled = $false
        }
    }
    return $out
}
function Get-DefaultWowBeacon {
    $keys = @(
        @('1',21), @('2',22), @('3',23), @('4',24), @('5',25), @('6',26),
        @('Q',42), @('E',44), @('R',45), @('F',65), @('C',85), @('V',86)
    )
    $arr = @()
    foreach ($k in $keys) { $arr += [pscustomobject][ordered]@{ key_name = $k[0]; light_id = [int]$k[1] } }
    return [pscustomobject][ordered]@{
        keys = $arr
        ready_color = '#00E5FF'; cd_color = '#220505'; proc_color = '#FFE600'; proc_flash_color = '#FFFFFF'
        oom_color = '#B400FF'; empty_color = '#000000'
        low_hp_percent = 35; low_hp_color = '#FF1030'; low_hp_zones = @('rear_bar','fans')
        base_color = '#101418'; base_zones = @('keyboard_all')
    }
}
function Get-SkillSlots {
    $s = Get-Prop $script:Config 'skill_slots'
    if ($null -eq $s -or @($s).Count -eq 0) { $s = Get-DefaultSkillSlots }
    $flat = New-Object System.Collections.ArrayList
    foreach ($x in @($s)) { if ($x -is [array]) { foreach ($y in $x) { [void]$flat.Add($y) } } elseif ($null -ne $x) { [void]$flat.Add($x) } }
    return $flat.ToArray()
}
function Get-WowCfg {
    $w = Get-Prop $script:Config 'wow_beacon'
    $d = Get-DefaultWowBeacon
    if ($null -eq $w) { return $d }
    foreach ($n in (Get-PropNames $d)) { if ($null -eq (Get-Prop $w $n)) { $w | Add-Member -NotePropertyName $n -NotePropertyValue (Get-Prop $d $n) -Force } }
    return $w
}

function Test-SkillSlots($slots, $errors) {
    $i = 0
    foreach ($s in @($slots)) {
        $i++
        if ($null -eq $s) { continue }
        $where = "技能位[$i]"
        $lid = Get-Prop $s 'light_id'
        if ($null -eq $lid -or "$lid" -notmatch '^\d+$' -or ($KbdIds -notcontains [int]$lid)) { [void]$errors.Add("$where 灯号无效：$lid") }
        foreach ($cn in @('ready_color','cd_color','flash_color')) {
            $v = Get-Prop $s $cn
            if ($null -ne $v) { try { [void](ConvertTo-Rgb ([string]$v)) } catch { [void]$errors.Add("$where $cn 颜色无效：$v") } }
        }
        $th = Get-Prop $s 'threshold'
        if ($null -ne $th) { $t = To-Num $th; if ($null -eq $t -or $t -le 0.05 -or $t -gt 1.5) { [void]$errors.Add("$where threshold 应在 0.05-1.5 之间") } }
    }
}
function Test-KeyMap($map, [string]$where, $errors) {
    $a51Compat = @(33, 35, 54, 59, 61, 73, 81, 82, 103, 105, 107, 110)
    foreach ($k in (Get-PropNames $map)) {
        $kid = if ("$k" -match '^\d+$') { [int]$k } else { -1 }
        $valid = ($kid -ge 0) -and (($KbdIds -contains $kid) -or ($script:DeviceProfileId -eq 'aa18250' -and ($a51Compat -contains $kid)))
        if (-not $valid) { [void]$errors.Add("$where 键盘灯号无效：$k") }
        try { [void](ConvertTo-Rgb ([string](Get-Prop $map $k))) } catch { [void]$errors.Add("$where 灯号 $k 颜色无效") }
    }
}

# ---------------- 屏幕像素采样 ----------------
function Get-Luma($rgb) { return (0.299 * $rgb[0] + 0.587 * $rgb[1] + 0.114 * $rgb[2]) }
function Get-Sat($rgb) {
    $mx = [math]::Max($rgb[0], [math]::Max($rgb[1], $rgb[2])); $mn = [math]::Min($rgb[0], [math]::Min($rgb[1], $rgb[2]))
    if ($mx -le 0) { return 0.0 }
    return (($mx - $mn) / $mx)
}
function Get-ScreenBitmap([int]$x, [int]$y, [int]$w, [int]$h) {
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { $g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size $w, $h)) } finally { $g.Dispose() }
    return $bmp
}
# 取以 (x,y) 为中心的小方块平均色；位图坐标原点对应屏幕 (ox,oy)
function Get-PatchAvg($bmp, [int]$ox, [int]$oy, [int]$x, [int]$y, [int]$half) {
    $sr = 0; $sg = 0; $sb = 0; $n = 0
    for ($yy = $y - $half; $yy -le $y + $half; $yy++) {
        for ($xx = $x - $half; $xx -le $x + $half; $xx++) {
            $px = $xx - $ox; $py = $yy - $oy
            if ($px -lt 0 -or $py -lt 0 -or $px -ge $bmp.Width -or $py -ge $bmp.Height) { continue }
            $c = $bmp.GetPixel($px, $py)
            $sr += $c.R; $sg += $c.G; $sb += $c.B; $n++
        }
    }
    if ($n -eq 0) { return ,@(0,0,0) }
    return ,@([int][math]::Round($sr / $n), [int][math]::Round($sg / $n), [int][math]::Round($sb / $n))
}
# 图标亮环采样：half=12 的 25x25 区域按步长 2 取 13x13=169 点，取显著度 score=luma+sat*120 最高的前 20% 求平均
function Get-IconRingFromSamples($samples) {
    $n = @($samples).Count
    if ($n -eq 0) { return ,@(0,0,0) }
    $sorted = @($samples | Sort-Object -Property @{ Expression = { $_[3] }; Descending = $true })
    $top = [int][math]::Ceiling($n * 0.2)
    if ($top -lt 1) { $top = 1 }
    $sr = 0.0; $sg = 0.0; $sb = 0.0
    for ($i = 0; $i -lt $top; $i++) { $sr += $sorted[$i][0]; $sg += $sorted[$i][1]; $sb += $sorted[$i][2] }
    return ,@([int][math]::Round($sr / $top), [int][math]::Round($sg / $top), [int][math]::Round($sb / $top))
}
function Get-IconScore([int]$r, [int]$g, [int]$b) {
    $luma = 0.299 * $r + 0.587 * $g + 0.114 * $b
    $mx = [math]::Max($r, [math]::Max($g, $b)); $mn = [math]::Min($r, [math]::Min($g, $b))
    $sat = if ($mx -le 0) { 0.0 } else { ($mx - $mn) / $mx }
    return ($luma + $sat * 120)
}
# 位图坐标原点对应屏幕 (ox,oy)
function Get-IconRing($bmp, [int]$ox, [int]$oy, [int]$x, [int]$y) {
    $samples = New-Object System.Collections.ArrayList
    for ($dy = -12; $dy -le 12; $dy += 2) {
        for ($dx = -12; $dx -le 12; $dx += 2) {
            $px = $x + $dx - $ox; $py = $y + $dy - $oy
            if ($px -lt 0 -or $py -lt 0 -or $px -ge $bmp.Width -or $py -ge $bmp.Height) { continue }
            $c = $bmp.GetPixel($px, $py)
            [void]$samples.Add(@([int]$c.R, [int]$c.G, [int]$c.B, (Get-IconScore $c.R $c.G $c.B)))
        }
    }
    return (Get-IconRingFromSamples $samples)
}
function Get-ScreenIconRing([int]$x, [int]$y) {
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $x0 = [math]::Max($vs.Left, $x - 12); $y0 = [math]::Max($vs.Top, $y - 12)
    $x1 = [math]::Min($vs.Right - 1, $x + 12); $y1 = [math]::Min($vs.Bottom - 1, $y + 12)
    if ($x1 -lt $x0 -or $y1 -lt $y0) { return ,@(0,0,0) }
    $bmp = Get-ScreenBitmap $x0 $y0 ($x1 - $x0 + 1) ($y1 - $y0 + 1)
    try { return (Get-IconRing $bmp $x0 $y0 $x $y) } finally { $bmp.Dispose() }
}

function Get-ScreenPatch([int]$x, [int]$y, [int]$half = 2) {
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $x0 = [math]::Max($vs.Left, $x - $half); $y0 = [math]::Max($vs.Top, $y - $half)
    $x1 = [math]::Min($vs.Right - 1, $x + $half); $y1 = [math]::Min($vs.Bottom - 1, $y + $half)
    if ($x1 -lt $x0 -or $y1 -lt $y0) { return ,@(0,0,0) }
    $bmp = Get-ScreenBitmap $x0 $y0 ($x1 - $x0 + 1) ($y1 - $y0 + 1)
    try { return (Get-PatchAvg $bmp $x0 $y0 $x $y $half) } finally { $bmp.Dispose() }
}

function Invoke-PickPoint($body) {
    $delay = 3000
    $d = Get-Prop $body 'delay_ms'
    if ($null -ne $d -and "$d" -match '^-?\d+$') { $delay = [int]$d }
    $delay = [math]::Max(100, [math]::Min(10000, $delay))
    Start-Sleep -Milliseconds $delay
    $p = [System.Windows.Forms.Cursor]::Position
    $rgb = Get-ScreenIconRing ([int]$p.X) ([int]$p.Y)
    $res = [ordered]@{ ok = $true; x = [int]$p.X; y = [int]$p.Y; rgb = @($rgb[0], $rgb[1], $rgb[2]); hex = (ConvertTo-Hex $rgb); luma = [math]::Round((Get-Luma $rgb), 1); delay_ms = $delay }
    $slotId = [string](Get-Prop $body 'slot_id')
    if ($slotId) {
        $slots = Get-SkillSlots
        $hit = $false
        foreach ($s in $slots) {
            if ([string]$s.id -eq $slotId) {
                $s.x = [int]$p.X; $s.y = [int]$p.Y; $s.base_rgb = @([int]$rgb[0], [int]$rgb[1], [int]$rgb[2])
                $hit = $true
            }
        }
        if (-not $hit) { throw "没有这个技能位：$slotId" }
        $script:Config | Add-Member -NotePropertyName 'skill_slots' -NotePropertyValue @($slots) -Force
        Save-Config $script:Config
        $res.slot_id = $slotId; $res.saved = $true
        Write-StudioLog "[取点] $slotId -> ($($p.X),$($p.Y)) rgb=$($rgb -join ',')"
    }
    return $res
}

# 当前帧里每个键盘灯的颜色
function Get-KeyboardKeyMap {
    $m = [ordered]@{}
    foreach ($l in $KbdLights) { $k = "$($l[0]):$($l[1])"; $m["$($l[1])"] = ConvertTo-Hex $script:Frame[$k] }
    return $m
}

function Get-SkillSlotsResponse {
    $live = [ordered]@{}
    if ($script:SkillLive) { foreach ($k in $script:SkillLive.Keys) { $live[$k] = $script:SkillLive[$k] } }
    return [ordered]@{
        ok = $true
        skill_slots = [object[]]@(Get-SkillSlots)
        live = $live
        mode = $script:Mode
        wow_beacon = (Get-WowCfg)
        wow_live = $script:WowLive
        keyboard_keys = @(foreach ($l in $KbdLights) { [ordered]@{ id = [int]$l[1]; name = $KbdNames[[int]$l[1]] } })
        keyboard_presets = $(if (Get-Prop $script:Config 'keyboard_presets') { Get-Prop $script:Config 'keyboard_presets' } else { [pscustomobject]@{} })
        key_colors = (Get-KeyboardKeyMap)
        hp_bar = (Get-HpBarCfg)
    }
}

function Save-SkillSlots($body) {
    $slots = $body
    if ($null -ne (Get-Prop $body 'skill_slots')) { $slots = Get-Prop $body 'skill_slots' }
    if ($null -eq $slots) { throw '需要 skill_slots 数组' }
    $errs = New-Object System.Collections.ArrayList
    Test-SkillSlots $slots $errs
    if ($errs.Count -gt 0) { throw ($errs -join '；') }
    $clean = @()
    foreach ($s in @($slots)) {
        $base = Get-Prop $s 'base_rgb'
        $b = @(0,0,0)
        if ($base -is [array] -and $base.Count -ge 3) { $b = @([int]$base[0], [int]$base[1], [int]$base[2]) }
        $th = To-Num (Get-Prop $s 'threshold'); if ($null -eq $th) { $th = 0.62 }
        $clean += [pscustomobject][ordered]@{
            id = [string](Get-Prop $s 'id'); label = [string](Get-Prop $s 'label'); key_name = [string](Get-Prop $s 'key_name')
            light_id = [int](Get-Prop $s 'light_id'); x = [int](To-Num (Get-Prop $s 'x')); y = [int](To-Num (Get-Prop $s 'y'))
            base_rgb = $b
            ready_color = $(if (Get-Prop $s 'ready_color') { [string](Get-Prop $s 'ready_color') } else { '#00E5FF' })
            cd_color = $(if (Get-Prop $s 'cd_color') { [string](Get-Prop $s 'cd_color') } else { '#220505' })
            flash_color = $(if (Get-Prop $s 'flash_color') { [string](Get-Prop $s 'flash_color') } else { '#FFFFFF' })
            threshold = [math]::Round($th, 3); enabled = [bool](Get-Prop $s 'enabled')
        }
    }
    $script:Config | Add-Member -NotePropertyName 'skill_slots' -NotePropertyValue $clean -Force
    $hpIn = Get-Prop $body 'hp_bar'
    if ($null -ne $hpIn) {
        $hpErrs = New-Object System.Collections.ArrayList
        Test-HpBar $hpIn $hpErrs
        if ($hpErrs.Count -gt 0) { throw ($hpErrs -join '；') }
        $script:Config | Add-Member -NotePropertyName 'hp_bar' -NotePropertyValue (ConvertTo-HpBar $hpIn) -Force
    }
    $wow = Get-Prop $body 'wow_beacon'
    if ($null -ne $wow) {
        $keys = Get-Prop $wow 'keys'
        if ($null -ne $keys) {
            foreach ($k in @($keys)) {
                $lid = Get-Prop $k 'light_id'
                if ($null -eq $lid -or ($KbdIds -notcontains [int]$lid)) { throw "魔兽信标键位灯号无效：$lid" }
            }
        }
        foreach ($cn in @('ready_color','cd_color','proc_color','proc_flash_color','oom_color','empty_color','low_hp_color','base_color')) {
            $v = Get-Prop $wow $cn
            if ($null -ne $v) { [void](ConvertTo-Rgb ([string]$v)) }
        }
        $script:Config | Add-Member -NotePropertyName 'wow_beacon' -NotePropertyValue $wow -Force
    }
    Save-Config $script:Config
    Write-StudioLog "[技能位] 已保存 $(@($clean).Count) 个技能位"
    if ($script:Mode -eq 'skill_watcher' -or $script:Mode -eq 'wow_beacon') { $script:ModeState = @{}; $script:ModeDirty = $true }
    $r = Get-SkillSlotsResponse
    $r.saved = $true
    return $r
}

# ---------------- 爆闪演示（不开游戏也能拍） ----------------
function Invoke-SkillDemo($body) {
    $slots = @(Get-SkillSlots)
    $targets = @()
    if ([bool](Get-Prop $body 'all')) { $targets = $slots }
    else {
        $sid = [string](Get-Prop $body 'slot_id')
        if (-not $sid) { throw '需要 slot_id 或 all:true' }
        $targets = @($slots | Where-Object { [string]$_.id -eq $sid -or [string]$_.key_name -eq $sid })
        if ($targets.Count -eq 0) { throw "没有这个技能位：$sid" }
    }
    if ($script:Mode -ne 'idle' -or $script:DeathRun) { Start-Mode 'idle' $null }
    $before = Copy-Frame $script:Frame
    $codes = New-Object System.Collections.ArrayList
    $setKeys = {
        param($f, $field)
        foreach ($t in $targets) { $f["1:$([int]$t.light_id)"] = ConvertTo-Rgb ([string](Get-Prop $t $field)) }
    }
    $dimMs = 600; $flashMs = 130
    $f = Copy-Frame $before; & $setKeys $f 'cd_color'; $r = Send-Frame $f -Force; [void]$codes.Add($r.ExitCode)
    Start-Sleep -Milliseconds $dimMs
    for ($i = 0; $i -lt 3; $i++) {
        $f = Copy-Frame $script:Frame; & $setKeys $f 'flash_color'; $r = Send-Frame $f; [void]$codes.Add($r.ExitCode)
        Start-Sleep -Milliseconds $flashMs
        $f = Copy-Frame $script:Frame; & $setKeys $f 'ready_color'; $r = Send-Frame $f; [void]$codes.Add($r.ExitCode)
        Start-Sleep -Milliseconds $flashMs
    }
    $f = Copy-Frame $script:Frame; & $setKeys $f 'ready_color'; $r = Send-Frame $f; [void]$codes.Add($r.ExitCode)
    $bad = @($codes | Where-Object { $_ -ne 0 }).Count
    $names = @($targets | ForEach-Object { [string]$_.key_name })
    $label = "技能转好爆闪演示 · 键 " + ($names -join ' ')
    Add-EventLog ("$label 灯控 $($codes.Count) 次，退出码 " + (($codes | Select-Object -Unique) -join ','))
    Write-StudioLog "[演示] $label 调用=$($codes.Count) 退出码=$($codes -join ',')"
    return [ordered]@{ ok = ($bad -eq 0); label = $label; keys = $names; light_ids = @($targets | ForEach-Object { [int]$_.light_id }); cliCalls = $codes.Count; exitCodes = @($codes); allExitZero = ($bad -eq 0) }
}

# 技能联动底图：沿用用户刚配好的键盘单键配色；底色键可随血条变化
$script:PrevMode = $null
$script:LastKeyColors = $null
$script:LastKeyPreset = $null

function Get-DefaultHpBar {
    return [pscustomobject][ordered]@{
        enabled = $false; x1 = 0; y1 = 0; x2 = 0; y2 = 0
        full_rgb = @(220,220,220)
        healthy_color = '#00A838'; mid_color = '#5C2A08'; low_color = '#A80E1C'
        low_threshold = 30; mid_threshold = 60; sync_rear = $true
        death_white = $true
    }
}
function Get-HpBarCfg {
    $h = Get-Prop $script:Config 'hp_bar'
    $d = Get-DefaultHpBar
    if ($null -eq $h) { return $d }
    foreach ($n in (Get-PropNames $d)) { if ($null -eq (Get-Prop $h $n)) { $h | Add-Member -NotePropertyName $n -NotePropertyValue (Get-Prop $d $n) -Force } }
    return $h
}
function Test-HpBar($h, $errors) {
    if ($null -eq $h) { return }
    foreach ($cn in @('healthy_color','mid_color','low_color')) {
        $v = Get-Prop $h $cn
        if ($null -ne $v) { try { [void](ConvertTo-Rgb ([string]$v)) } catch { [void]$errors.Add("血条联动 $cn 颜色无效：$v") } }
    }
    foreach ($tn in @('low_threshold','mid_threshold')) {
        $v = To-Num (Get-Prop $h $tn)
        if ($null -ne (Get-Prop $h $tn) -and ($null -eq $v -or $v -lt 1 -or $v -gt 99)) { [void]$errors.Add("血条联动 $tn 应在 1-99 之间") }
    }
}
function ConvertTo-HpBar($h) {
    $d = Get-DefaultHpBar
    $o = [ordered]@{}
    $o.enabled = [bool](Get-Prop $h 'enabled')
    foreach ($n in @('x1','y1','x2','y2')) { $v = To-Num (Get-Prop $h $n); $o[$n] = $(if ($null -eq $v) { 0 } else { [int][math]::Round($v) }) }
    $fr = Get-Prop $h 'full_rgb'
    $o.full_rgb = $(if ($fr -is [array] -and $fr.Count -ge 3) { @([int]$fr[0], [int]$fr[1], [int]$fr[2]) } else { @(220,220,220) })
    foreach ($cn in @('healthy_color','mid_color','low_color')) { $v = Get-Prop $h $cn; $o[$cn] = $(if ($v) { (ConvertTo-Hex (ConvertTo-Rgb ([string]$v))) } else { [string](Get-Prop $d $cn) }) }
    $lt = To-Num (Get-Prop $h 'low_threshold'); if ($null -eq $lt) { $lt = 30 }
    $mt = To-Num (Get-Prop $h 'mid_threshold'); if ($null -eq $mt) { $mt = 60 }
    $o.low_threshold = [math]::Round([math]::Max(1, [math]::Min(99, $lt)), 1)
    $o.mid_threshold = [math]::Round([math]::Max($o.low_threshold, [math]::Min(99, $mt)), 1)
    $sr = Get-Prop $h 'sync_rear'
    $o.sync_rear = $(if ($null -eq $sr) { $true } else { [bool]$sr })
    $dw = Get-Prop $h 'death_white'
    $o.death_white = $(if ($null -eq $dw) { $true } else { [bool]$dw })
    return [pscustomobject]$o
}
function Normalize-HpBar($h) { return (ConvertTo-HpBar $h) }

function Test-KeyColorsLit($map) {
    if ($null -eq $map) { return $false }
    foreach ($k in (Get-PropNames $map)) {
        try { $c = ConvertTo-Rgb ([string](Get-Prop $map $k)) } catch { continue }
        if (($c[0] + $c[1] + $c[2]) -gt 0) { return $true }
    }
    return $false
}
function Get-SkillBaseKeyboard {
    if (Test-KeyColorsLit $script:LastKeyColors) { return @{ source = ('上一次键盘配色' + $(if ($script:LastKeyPreset) { "（预设 $($script:LastKeyPreset)）" } else { '' })); colors = $script:LastKeyColors } }
    $kp = Get-Prop $script:Config 'keyboard_presets'
    $soft = '黑神话：悟空 · 柔光底色版'
    $p = Get-Prop $kp $soft
    if ($null -ne $p -and (Test-KeyColorsLit (Get-Prop $p 'keys'))) { return @{ source = "键盘预设 $soft"; colors = (Get-Prop $p 'keys') } }
    return @{ source = '柔光深冰蓝 #122838'; colors = $null }
}
# 把底图分成「指引高亮键」（保持原色）与「底色键」（可随血量变色）
function Set-SkillBaseFrame($f, $st) {
    $b = Get-SkillBaseKeyboard
    $baseIds = New-Object System.Collections.ArrayList
    if ($null -eq $b.colors) {
        Set-FrameZone $f 'keyboard_all' @(18,40,56)
        foreach ($id in $KbdIds) { [void]$baseIds.Add([int]$id) }
    } else {
        $cols = @{}
        foreach ($k in (Get-PropNames $b.colors)) {
            if ($KbdIds -notcontains [int]$k) { continue }
            try { $cols[[int]$k] = ConvertTo-Rgb ([string](Get-Prop $b.colors $k)) } catch {}
        }
        # 底色 = 出现次数最多的颜色
        $counts = @{}
        foreach ($id in $cols.Keys) { $h = ConvertTo-Hex $cols[$id]; $counts[$h] = 1 + [int]$counts[$h] }
        $bgHex = $null; $bgN = -1
        foreach ($h in $counts.Keys) { if ($counts[$h] -gt $bgN) { $bgN = $counts[$h]; $bgHex = $h } }
        $bgLum = if ($bgHex) { Get-Luma (ConvertTo-Rgb $bgHex) } else { 0 }
        foreach ($id in $KbdIds) {
            $id = [int]$id
            if (-not $cols.ContainsKey($id)) { $f["1:$id"] = @(18,40,56); [void]$baseIds.Add($id); continue }
            $c = $cols[$id]
            $f["1:$id"] = $c
            $hex = ConvertTo-Hex $c
            $isBase = ($hex -eq $bgHex) -or ($hex -eq '#000000') -or ($hex -eq '#122838') -or ((Get-Luma $c) -le ($bgLum + 12) -and (Get-Luma $c) -lt 70)
            if ($isBase) { [void]$baseIds.Add($id) }
        }
    }
    $skillIds = @(Get-SkillSlots | ForEach-Object { [int]$_.light_id })
    $st.baseIds = @($baseIds | Where-Object { $skillIds -notcontains [int]$_ })
    $st.baseSource = $b.source
    return $b.source
}

# 沿血条 (x1,y1)->(x2,y2) 采 20 个点，只截取这一小条区域，纯内存读像素
function Get-HpBarReading($hp) {
    $x1 = [int]$hp.x1; $y1 = [int]$hp.y1; $x2 = [int]$hp.x2; $y2 = [int]$hp.y2
    $dist = [math]::Sqrt([math]::Pow($x2 - $x1, 2) + [math]::Pow($y2 - $y1, 2))
    if ($dist -lt 20) { return $null }
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $pad = 3
    $bx0 = [math]::Max($vs.Left, [math]::Min($x1, $x2) - $pad); $by0 = [math]::Max($vs.Top, [math]::Min($y1, $y2) - $pad)
    $bx1 = [math]::Min($vs.Right - 1, [math]::Max($x1, $x2) + $pad); $by1 = [math]::Min($vs.Bottom - 1, [math]::Max($y1, $y2) + $pad)
    if ($bx1 -lt $bx0 -or $by1 -lt $by0) { return $null }
    $full = @(220,220,220)
    if ($hp.full_rgb -is [array] -and $hp.full_rgb.Count -ge 3) { $full = @([int]$hp.full_rgb[0], [int]$hp.full_rgb[1], [int]$hp.full_rgb[2]) }
    $lf = [math]::Max((Get-Luma $full), 40)
    $bmp = Get-ScreenBitmap $bx0 $by0 ($bx1 - $bx0 + 1) ($by1 - $by0 + 1)
    $filled = @()
    try {
        $n = 20
        for ($i = 0; $i -lt $n; $i++) {
            $t = ($i + 0.5) / $n
            $px = [int][math]::Round($x1 + ($x2 - $x1) * $t)
            $py = [int][math]::Round($y1 + ($y2 - $y1) * $t)
            $c = Get-PatchAvg $bmp $bx0 $by0 $px $py 1
            $filled += (((Get-Luma $c) / $lf) -ge 0.55)
        }
    } finally { $bmp.Dispose() }
    $total = @($filled | Where-Object { $_ }).Count
    $run = 0
    foreach ($v in $filled) { if ($v) { $run++ } else { break } }
    # 血条从左往右连续有血时按连续段算；否则退回总占比
    $pct = if ($run -ge ($total - 1)) { $run / 20.0 * 100 } else { $total / 20.0 * 100 }
    return [math]::Round($pct, 1)
}
function Mix-Rgb($a, $b, [double]$t) {
    $t = [math]::Max(0.0, [math]::Min(1.0, $t))
    return ,@([int][math]::Round($a[0] + ($b[0] - $a[0]) * $t), [int][math]::Round($a[1] + ($b[1] - $a[1]) * $t), [int][math]::Round($a[2] + ($b[2] - $a[2]) * $t))
}

# 血条状态机：区分「真实阵亡」与「脱战 / 菜单导致的血条隐藏」
function Get-HpNormalColor($hp, [double]$pct, $now) {
    $lowT = To-Num $hp.low_threshold; if ($null -eq $lowT) { $lowT = 30 }
    $midT = To-Num $hp.mid_threshold; if ($null -eq $midT) { $midT = 60 }
    $healthy = ConvertTo-Rgb ([string]$hp.healthy_color)
    $mid = ConvertTo-Rgb ([string]$hp.mid_color)
    $low = ConvertTo-Rgb ([string]$hp.low_color)
    if ($pct -ge $midT) { return @{ col = $healthy; state = 'healthy'; rear = $false } }
    if ($pct -ge $lowT) {
        $t = if ($midT -gt $lowT) { ($midT - $pct) / ($midT - $lowT) } else { 1.0 }
        return @{ col = (Mix-Rgb $healthy $mid $t); state = 'mid'; rear = $false }
    }
    $phase = ($now - $script:ModeStarted).TotalSeconds
    $k = 0.775 + 0.225 * [math]::Sin($phase * 2 * [math]::PI / 1.6)
    return @{ col = (Scale-Rgb $low $k); state = 'low'; rear = [bool]$hp.sync_rear }
}
function Update-HpDeathState($st, $hp, [double]$rawPct, $now) {
    $healthy = ConvertTo-Rgb ([string]$hp.healthy_color)
    if (-not $st.ContainsKey('deadActive')) { $st.deadActive = $false }
    if (-not $st.ContainsKey('zeroSince')) { $st.zeroSince = $null }
    if (-not $st.ContainsKey('lastLowHpAt')) { $st.lastLowHpAt = $null }
    if (-not $st.ContainsKey('lastNonZeroPct')) { $st.lastNonZeroPct = $null }
    if (-not $st.ContainsKey('lastNormalCol') -or $null -eq $st.lastNormalCol) { $st.lastNormalCol = $healthy }
    $deathOn = $true
    $dw = Get-Prop $hp 'death_white'
    if ($null -ne $dw) { $deathOn = [bool]$dw }

    if ($rawPct -gt 5) {
        $st.deadActive = $false
        $st.zeroSince = $null
        $st.lastNonZeroPct = $rawPct
        if ($rawPct -le 40) { $st.lastLowHpAt = $now }
        $n = Get-HpNormalColor $hp $rawPct $now
        $st.lastNormalCol = $n.col
        return @{ state = $n.state; col = $n.col; rear = $n.rear; dead = $false }
    }
    if ($rawPct -gt 2) {
        # 2 < rawPct <= 5：极残血，非零
        $st.deadActive = $false
        $st.zeroSince = $null
        $st.lastNonZeroPct = $rawPct
        $st.lastLowHpAt = $now
        $n = Get-HpNormalColor $hp $rawPct $now
        $st.lastNormalCol = $n.col
        return @{ state = 'low'; col = $n.col; rear = $n.rear; dead = $false }
    }
    # rawPct <= 2：血条为空或被隐藏
    if ($null -eq $st.zeroSince) { $st.zeroSince = $now }
    $zeroFor = ($now - $st.zeroSince).TotalSeconds
    $lowRecent = ($null -ne $st.lastLowHpAt) -and ((($now - $st.lastLowHpAt).TotalSeconds) -le 8)
    $isDead = $deathOn -and $lowRecent -and (($zeroFor -ge 1.2) -or [bool]$st.deadActive)
    if ($isDead) {
        $st.deadActive = $true
        $phase = ($now - $st.zeroSince).TotalSeconds
        $k = 0.65 + 0.35 * [math]::Sin($phase * 2 * [math]::PI / 3.6)
        $k = [math]::Max(0.3, [math]::Min(1.0, $k))
        return @{ state = 'dead'; col = (Scale-Rgb @(235,242,255) $k); rear = $false; dead = $true }
    }
    if ($deathOn -and $lowRecent -and -not $st.deadActive -and $zeroFor -lt 1.2) {
        # 低血后刚归零，等待 1.2 秒确认：先保持上次正常颜色，不立刻拉红
        return @{ state = 'pending'; col = $st.lastNormalCol; rear = $false; dead = $false }
    }
    $st.deadActive = $false
    return @{ state = 'hidden'; col = $st.lastNormalCol; rear = $false; dead = $false }
}

# 阵亡动画：setzone 全机分组一次调用把全机瞬间刷成低亮冷灰白 -> 定格 1.1 秒 -> 键盘 6 行从上到下逐行熄灭 -> 机身灯区熄灭 -> 全黑默哀
$DeathRows = @(
    @(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15),
    @(20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 35, 19),
    @(40, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 16),
    @(59, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 18),
    @(81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 94, 114, 17),
    @(100, 101, 103, 104, 105, 107, 110, 111, 112, 109, 133, 134, 135)
)
$DeathWhiteRgb = @(70, 78, 92)
# 键盘 6 行对应的 alienfx 分组编号（HKCU\SOFTWARE\Alienfx_SDK\Group126977..126982，即 setzone 61441..61446，名称 DeathRow1..6）；分组缺失时退回逐键 setone
$DeathRowZones = @(61441, 61442, 61443, 61444, 61445, 61446)
$DeathRowZonesReady = $true
try {
    for ($zi = 0; $zi -lt 6; $zi++) {
        $zp = 'HKCU:\SOFTWARE\Alienfx_SDK\Group' + (0x1F001 + $zi)
        $ll = if (Test-Path $zp) { (Get-ItemProperty -Path $zp -Name 'LightList' -ErrorAction SilentlyContinue).LightList } else { $null }
        if ($null -eq $ll -or $ll.Length -ne 4 * $DeathRows[$zi].Count) { $DeathRowZonesReady = $false }
    }
} catch { $DeathRowZonesReady = $false }
# 全机分组：HKCUSOFTWAREAlienfx_SDKGroup126983（DeathAll，键盘 92 键 + 机身 41 灯，跨设备），对应 setzone=61447
# setall 依赖设备的灯位映射表，本机映射表的键名 SDK 读不到（status 显示 0 lights），所以 setall 实际什么都没点亮
$DeathAllZone = 61447
$DeathAllZoneReady = $false
try {
    $zp = 'HKCU:\SOFTWARE\Alienfx_SDK\Group126983'
    $ll = if (Test-Path $zp) { (Get-ItemProperty -Path $zp -Name 'LightList' -ErrorAction SilentlyContinue).LightList } else { $null }
    $DeathAllZoneReady = ($null -ne $ll -and $ll.Length -eq 4 * 133)
} catch { $DeathAllZoneReady = $false }
if ($script:DeviceProfileId -eq 'g16_7630') {
    # G16 只有键盘 Device #0：不用 A51 的注册表分组（DeathRow/DeathAll 里写的是 A51 设备号），改用 G16 行表 + 一次调用批量 setone
    $DeathRows = $G16DeathRows
    $DeathRowZonesReady = $false
    $DeathAllZoneReady = $false
} elseif ($script:DeviceProfileId -eq 'aa18250') {
    # 18 寸 AA18250：使用含小键盘的 6 排行表 + 18 寸机身灯位，不动 16 寸 A51 的注册表分组
    $DeathRows = $AA18DeathRows
    $DeathRowZonesReady = $false
    $DeathAllZoneReady = $false
}
function Get-DeathKbdCmds($ids, [string]$rgbText) {
    $a = @()
    if ([int]$script:KbdDev -lt 0) { return ,@() }   # 内置键盘未找到：不生成键盘指令
    foreach ($id in $ids) { $a += (Get-KbdSetOne ([int]$id) $rgbText) }
    return ,@($a | Select-Object -Unique)
}
# 主循环每次只提交到期的一拍。动画期间 Frame 保留原底图，Sent 失效，避免部分写入被当作整帧。
$script:DeathRun = $null
$script:DeathLastPlay = $null

function Invoke-DeathCli([string[]]$cliArgs, [int]$lightCount) {
    $rbSkip = @()
    if ($script:RainbowStarted) { $rbSkip = @(Clear-RainbowBeforeCli $cliArgs) }
    if ($rbSkip.Count -gt 0) { $cliArgs = @($cliArgs | Where-Object { $rbSkip -notcontains [string]$_ }); if ($cliArgs.Count -eq 0) { return 0 } }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $code = 0
    $output = ''
    if (-not $script:DryRun) {
        try {
            $output = (& $script:AA16250Cli @cliArgs 2>&1 | Out-String).Trim()
            $code = $LASTEXITCODE
        } catch { $code = -1; $output = "$_" }
    }
    Register-LightResult @{ ExitCode = $code; Count = $lightCount; Ms = $sw.ElapsedMilliseconds; Output = $output }
    return $code
}

function Start-DeathCurtain([string]$source, $ctx = $null) {
    if ($script:DeathRun) {
        if ($source -eq 'preview') { throw '阵亡动画正在播放' }
        Stop-DeathCurtain
    }
    [void](Update-DeviceBinding -Force)
    $white = $DeathWhiteRgb -join ','
    $all = @()
    $steps = @()
    for ($i = 0; $i -lt $DeathRows.Count; $i++) {
        $row = $DeathRows[$i]
        $all += Get-DeathKbdCmds $row $white
        $cmd = Get-DeathKbdCmds $row '0,0,0'
        $zone = if ($DeathRowZonesReady) { "setzone=$($DeathRowZones[$i]),0,0,0" }
        $steps += @{ name = "第$($i+1) 行灭"; cmd = $cmd; zone = $zone; delay = 220 }
    }
    if ($script:HasChassis) {
        foreach ($group in @(@('touchpad'), @('fans','rear_bar'), @('head','power'))) {
            $cmd = @()
            foreach ($zn in $group) {
                foreach ($l in $ZoneLights[$zn]) {
                    if ([int]$l[0] -ne 0) { continue }
                    if ([int]$script:AA16250ChassisDev -lt 0) { continue }   # 机身未找到：不生成机身指令
                    $prefix = "setone=$($script:AA16250ChassisDev),$($l[1])"
                    $all += "$prefix,$white"
                    $cmd += "$prefix,0,0,0"
                }
            }
            if ($cmd.Count) { $steps += @{ name = ($group -join '+'); cmd = $cmd; delay = 220 } }
        }
    }
    $zone = if ($DeathAllZoneReady) { "setzone=$DeathAllZone,$white" }
    $first = @{ name = '低亮冷灰白'; cmd = $all; zone = $zone; delay = 1100 }
    $script:DeathRun = @{
        source = $source; ctx = $ctx; clock = [Diagnostics.Stopwatch]::StartNew()
        kbd = [int]$script:KbdDev; chassis = [int]$script:AA16250ChassisDev
        steps = @($first) + $steps; index = 0; due = 0; log = @()
    }
    $script:Sent = @{}
}

function Complete-DeathCurtain([switch]$Cancelled, [switch]$Restore, [string]$Failure) {
    $run = $script:DeathRun
    if (-not $run) { return }
    $script:DeathRun = $null
    $play = [ordered]@{
        at = (Get-Date -Format 'HH:mm:ss'); totalMs = $run.clock.ElapsedMilliseconds
        source = $run.source; steps = $run.log; cancelled = [bool]$Cancelled
    }
    $restored = $null
    if ($Restore) {
        $restored = (Send-Frame $script:Frame -Force).ExitCode
        if ($restored -ne 0) { $Failure += " 恢复灯效失败（退出码 $restored）" }
    } elseif (-not $Cancelled) {
        # 实战收尾即使中途失败，也尝试用普通灯控路径整机熄灭。
        $result = Send-Frame (New-Frame) -Force
        if ($result.ExitCode -ne 0) { $Failure += " 熄灯失败（退出码 $($result.ExitCode)）" }
    }
    if ($run.source -ne 'preview') { $script:ModeDirty = $true }
    $devMissing = (-not $script:DeviceReadOk) -or [int]$script:KbdDev -lt 0 -or ($script:HasChassis -and [int]$script:AA16250ChassisDev -lt 0)
    if (-not $Cancelled -and ($run.skipped -or $devMissing)) {
        $why = Get-UnboundReason
        if ($run.skipped -or [int]$script:KbdDev -lt 0) { $Failure = ([string]$Failure + ' ' + $why).Trim() }
        else { $Failure = ([string]$Failure + ' 只写入了部分灯光：' + $why).Trim() }
    }
    $play.ok = (-not $Cancelled -and -not $Failure)
    $play.error = $Failure
    $script:DeathLastPlay = $play
    Write-StudioLog "[阵亡动画] $($run.source) 完成=$($play.ok) 耗时=$($play.totalMs)ms $Failure"
    if ($run.ctx) {
        # 保持原有接口语义，试播结束并恢复后才回复；浏览器提前关闭不能中断主循环。
        try {
            Send-Json $run.ctx @{ ok = $play.ok; cancelled = [bool]$Cancelled; error = $Failure; play = $play; restoredExit = $restored }
        } catch { Write-StudioLog "试播响应已断开：$_" }
    }
}

function Stop-DeathCurtain([switch]$Restore) {
    Complete-DeathCurtain -Cancelled -Restore:$Restore -Failure '阵亡动画已中断'
}

# 阵亡动画的指令在开始时就按当时的设备号生成；之后编号若变化，按角色（键盘 / 机身）换到新编号，目标缺失则丢弃该条
function Convert-DeathCmdList($cmds, [int]$fromK, [int]$fromC) {
    $nowK = [int]$script:KbdDev; $nowC = [int]$script:AA16250ChassisDev
    $out = @()
    foreach ($c in @($cmds)) {
        if ([string]$c -match '^setone=(-?\d+),(.*)$') {
            $d = [int]$Matches[1]; $rest = $Matches[2]
            if ($fromK -ge 0 -and $d -eq $fromK) {
                if ($nowK -lt 0) { continue }
                $out += "setone=$nowK,$rest"
            } elseif ($fromC -ge 0 -and $d -eq $fromC) {
                if ($nowC -lt 0) { continue }
                $out += "setone=$nowC,$rest"
            }
            continue
        }
        $out += $c
    }
    return ,@($out)
}

function Step-DeathCurtain {
    $run = $script:DeathRun
    if (-not $run -or $run.clock.ElapsedMilliseconds -lt $run.due) { return }
    $preview = $run.source -eq 'preview'
    if ($run.index -eq $run.steps.Count) {
        Complete-DeathCurtain -Restore:$preview
        return
    }
    $step = $run.steps[$run.index]
    [void](Update-DeviceBinding)
    $stepCmd = @(Convert-DeathCmdList $step.cmd ([int]$run.kbd) ([int]$run.chassis))
    $code = 0
    # setzone 按注册表分组整组写灯，不经过设备编号映射；设备列表读取失败或目标设备缺失时不能用
    $zoneOk = [bool]$step.zone -and $script:DeviceReadOk -and [int]$script:KbdDev -ge 0 -and ((-not $script:HasChassis) -or [int]$script:AA16250ChassisDev -ge 0)
    if ($zoneOk -and $stepCmd.Count -eq 0) { $zoneOk = $false }
    if ($zoneOk) { $code = Invoke-DeathCli @($step.zone) $stepCmd.Count }
    if ((-not $zoneOk -or $code -ne 0) -and $stepCmd.Count -gt 0) {
        $code = Invoke-DeathCli ([string[]]$stepCmd) $stepCmd.Count
    } elseif (-not $zoneOk -and $stepCmd.Count -eq 0) {
        Register-WriteOutcome 0 0 1
        $run.log += "$($step.name) 跳过：目标设备未确认 t=$($run.clock.ElapsedMilliseconds)ms"
        $run.skipped = $true
    }
    $run.log += "$($step.name) exit=$code t=$($run.clock.ElapsedMilliseconds)ms"
    if ($code -ne 0) {
        Complete-DeathCurtain -Restore:$preview -Failure "阵亡动画失败（$($step.name)，退出码 $code）"
        return
    }
    $run.index++
    $run.due = $run.clock.ElapsedMilliseconds + $step.delay
    if ($preview -and $run.index -eq $run.steps.Count) { $run.due += 2000 }
}

# ---------------- skill_watcher：动作条取点 ----------------
$script:SkillLive = @{}
$FlashStepMs = 110

function Get-SlotRatio($cur, $base) {
    $lb = Get-Luma $base; $lc = Get-Luma $cur
    if ($lb -lt 12) {
        # 基准色本身很暗（未取点或深色图标）：退化为按当前亮度判断
        return [math]::Min(1.5, $lc / 90.0)
    }
    $lr = $lc / $lb
    $sb = Get-Sat $base; $sc = Get-Sat $cur
    if ($sb -ge 0.25) {
        # 冷却时图标通常变灰：饱和度明显下降也视为冷却
        $sr = $sc / $sb
        return [math]::Min($lr, 0.5 + 0.5 * $sr) * $(if ($sr -lt 0.45) { 0.6 } else { 1.0 })
    }
    return $lr
}

function Step-SkillWatcher {
    $slots = @(Get-SkillSlots | Where-Object { [bool]$_.enabled })
    $now = Get-Date
    $st = $script:ModeState
    if (-not $st.ContainsKey('slots')) { $st.slots = @{} }
    if ($script:ModeDirty -or -not $st.ContainsKey('baseFrame')) {
        $bf = New-Frame
        if ($st.ContainsKey('baseColors') -and $null -ne $st.baseColors) {
            foreach ($k in $st.baseColors.Keys) { $bf[$k] = $st.baseColors[$k] }
        } else {
            $baseSrc = Set-SkillBaseFrame $bf $st
            $bc = @{}
            foreach ($l in $AllLights) { $k = "$($l[0]):$($l[1])"; $bc[$k] = $bf[$k] }
            $st.baseColors = $bc
            Write-StudioLog "[技能联动] 键盘底图：$baseSrc"
        }
        $st.baseFrame = $bf
        $st.slots = @{}
    }
    # 每帧从底图重新合成：底色键 -> 血条颜色，最后写技能键
    $f = Copy-Frame $st.baseFrame
    $st.frame = $f
    $captureMs = $null; $err = $null
    if ($slots.Count -gt 0) {
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
            $half = 12
            $xs = @($slots | ForEach-Object { [int]$_.x }); $ys = @($slots | ForEach-Object { [int]$_.y })
            $x0 = [math]::Max($vs.Left, ($xs | Measure-Object -Minimum).Minimum - $half)
            $y0 = [math]::Max($vs.Top, ($ys | Measure-Object -Minimum).Minimum - $half)
            $x1 = [math]::Min($vs.Right - 1, ($xs | Measure-Object -Maximum).Maximum + $half)
            $y1 = [math]::Min($vs.Bottom - 1, ($ys | Measure-Object -Maximum).Maximum + $half)
            $bmp = $null
            if ($x1 -ge $x0 -and $y1 -ge $y0) { $bmp = Get-ScreenBitmap $x0 $y0 ($x1 - $x0 + 1) ($y1 - $y0 + 1) }
            try {
                foreach ($s in $slots) {
                    $id = [string]$s.id
                    if (-not $st.slots.ContainsKey($id)) { $st.slots[$id] = @{ state = 'unknown'; flashStart = $null } }
                    $ss = $st.slots[$id]
                    $cur = if ($bmp) { Get-IconRing $bmp $x0 $y0 ([int]$s.x) ([int]$s.y) } else { @(0,0,0) }
                    $base = @(0,0,0)
                    if ($s.base_rgb -is [array] -and $s.base_rgb.Count -ge 3) { $base = @([int]$s.base_rgb[0], [int]$s.base_rgb[1], [int]$s.base_rgb[2]) }
                    $ratio = Get-SlotRatio $cur $base
                    $th = To-Num $s.threshold; if ($null -eq $th) { $th = 0.62 }
                    $newState = if ($ratio -lt $th) { 'cooldown' } else { 'ready' }
                    if ($newState -eq 'ready' -and $ss.state -eq 'cooldown') {
                        $ss.flashStart = $now
                        Add-EventLog "技能 $($s.key_name) 转好，键位爆闪"
                    }
                    if ($newState -eq 'cooldown') { $ss.flashStart = $null }
                    $ss.state = $newState
                    $color = $null; $flashing = $false
                    if ($newState -eq 'cooldown') { $color = ConvertTo-Rgb ([string]$s.cd_color) }
                    elseif ($null -ne $ss.flashStart) {
                        $step = [int][math]::Floor((($now - $ss.flashStart).TotalMilliseconds) / $FlashStepMs)
                        if ($step -ge 6) { $ss.flashStart = $null; $color = ConvertTo-Rgb ([string]$s.ready_color) }
                        else { $flashing = $true; $color = if ($step % 2 -eq 0) { ConvertTo-Rgb ([string]$s.flash_color) } else { ConvertTo-Rgb ([string]$s.ready_color) } }
                    }
                    else { $color = ConvertTo-Rgb ([string]$s.ready_color) }
                    $f["1:$([int]$s.light_id)"] = $color
                    $script:SkillLive[$id] = [ordered]@{ state = $newState; flashing = $flashing; ratio = [math]::Round($ratio, 3); rgb = @($cur[0], $cur[1], $cur[2]); hex = (ConvertTo-Hex $cur); at = $now.ToString('HH:mm:ss'); out = $color }
                }
            } finally { if ($bmp) { $bmp.Dispose() } }
            $sw.Stop(); $captureMs = $sw.ElapsedMilliseconds
        } catch { $err = "$_" }
    }
    # 血条联动：只改底色键；区分真实阵亡与脱战隐藏血条
    $hp = Get-HpBarCfg
    $hpInfo = [ordered]@{ enabled = [bool]$hp.enabled; pct = $null; state = 'off'; hex = $null; deathWhite = $true }
    $dwCfg = Get-Prop $hp 'death_white'; if ($null -ne $dwCfg) { $hpInfo.deathWhite = [bool]$dwCfg }
    $deadNow = $false
    if ([bool]$hp.enabled) {
        try {
            $rawPct = Get-HpBarReading $hp
            if ($null -eq $rawPct) { $hpInfo.state = 'unset' }
            else {
                $res = Update-HpDeathState $st $hp ([double]$rawPct) $now
                $col = $res.col
                if ($res.dead) {
                    $deadNow = $true
                    if (-not $st.deathPlayed) {
                        Start-DeathCurtain 'skill_watcher'
                        $st.deathPlayed = $true
                    }
                    # 播完后保持全黑默哀
                    foreach ($l in $AllLights) { $f["$($l[0]):$($l[1])"] = @(0,0,0) }
                    $col = @(0,0,0)
                } else {
                    if ($st.deathPlayed) {
                        # 血量恢复：清掉已发送记录，强制整机重刷回正常画面
                        if ($script:DeathRun.source -eq 'skill_watcher') { Stop-DeathCurtain }
                        $st.deathPlayed = $false
                        $script:Sent = @{}
                    }
                    foreach ($id in @($st.baseIds)) { $f["1:$([int]$id)"] = $col }
                    if ($res.rear) {
                        Set-FrameZone $f 'rear_bar' $col
                        Set-FrameZone $f 'fans' $col
                    }
                }
                $hpInfo.pct = [math]::Round([double]$rawPct, 1); $hpInfo.state = $res.state; $hpInfo.hex = (ConvertTo-Hex $col)
            }
        } catch { $hpInfo.state = 'error'; $hpInfo.error = "$_" }
    }
    # 技能键最后写入，优先级最高；阵亡素白祭奠时不覆盖
    if (-not $deadNow) {
        foreach ($s in $slots) {
            $lv = $script:SkillLive[[string]$s.id]
            if ($null -ne $lv -and $null -ne $lv.out) { $f["1:$([int]$s.light_id)"] = $lv.out }
        }
    }
    $refreshDue = (-not $st.ContainsKey('lastFullKbd')) -or (((Get-Date) - $st.lastFullKbd).TotalSeconds -ge 4)
    $script:ForceKbdRefresh = [bool]($refreshDue -and -not $script:ModeDirty)
    if ($script:DeathRun) { $r = @{ Skipped = $true; Count = 0; ExitCode = $null } }
    else { $r = Send-Frame $f -Force:$script:ModeDirty -AllKeyboard }
    $script:ForceKbdRefresh = $false
    if (-not $r.Skipped -and $r.ExitCode -eq 0 -and ($refreshDue -or $script:ModeDirty -or $r.Count -ge $KbdLights.Count)) { $st.lastFullKbd = Get-Date }
    $script:ModeInfo = [ordered]@{ enabledSlots = $slots.Count; captureMs = $captureMs; lastExit = $r.ExitCode; lightsSent = $r.Count; error = $err; slots = $script:SkillLive; baseSource = $st.baseSource; baseKeys = @($st.baseIds).Count; hp = $hpInfo }
    if ($slots.Count -eq 0) { $script:ModeInfo.note = '没有启用的技能位：请在「技能冷却联动」里取点并勾选启用' }
}

# ---------------- wow_beacon：魔兽插件像素信标 ----------------
$script:WowLive = [ordered]@{ detected = $false }
$WowMagic = @(12, 234, 189)

function Get-WowSwatchClass($c) {
    $palette = [ordered]@{
        ready = @(0,255,0); cooldown = @(0,140,255); proc = @(255,220,0); oom = @(180,0,255); empty = @(20,20,20)
    }
    $best = 'unknown'; $bestD = 1e9
    foreach ($k in $palette.Keys) {
        $p = $palette[$k]
        $d = [math]::Sqrt([math]::Pow($c[0]-$p[0],2) + [math]::Pow($c[1]-$p[1],2) + [math]::Pow($c[2]-$p[2],2))
        if ($d -lt $bestD) { $bestD = $d; $best = $k }
    }
    if ($bestD -gt 110) { return 'unknown' }
    return $best
}

function Step-WowBeacon {
    $cfg = Get-WowCfg
    $now = Get-Date
    $st = $script:ModeState
    $sw = [Diagnostics.Stopwatch]::StartNew()
    # 14 个色块：第 i 个中心在 (2 + 6i, 2)，最后一个在 x=80，所以截取 84x5
    $bmp = Get-ScreenBitmap 0 0 84 5
    try {
        $swatches = @()
        for ($i = 0; $i -lt 14; $i++) {
            $cx = 2 + 6 * $i
            $c = $bmp.GetPixel($cx, 2)
            $swatches += ,@( [int]$c.R, [int]$c.G, [int]$c.B )
        }
    } finally { $bmp.Dispose() }
    $sw.Stop()
    $m = $swatches[0]
    $detected = ([math]::Abs($m[0] - $WowMagic[0]) -le 20) -and ([math]::Abs($m[1] - $WowMagic[1]) -le 20) -and ([math]::Abs($m[2] - $WowMagic[2]) -le 20)
    if (-not $detected) {
        if ($st.detected) { Add-EventLog '魔兽信标：信号消失（游戏退出或插件未加载）'; Write-StudioLog '[魔兽信标] 信号消失' }
        $st.detected = $false
        $script:WowLive = [ordered]@{ detected = $false; sync = (ConvertTo-Hex $m); at = $now.ToString('HH:mm:ss') }
        $script:ModeInfo = [ordered]@{ detected = $false; sync = (ConvertTo-Hex $m); captureMs = $sw.ElapsedMilliseconds; note = '未检测到魔兽信标：请确认已安装 YouMiFX 插件并进入游戏' }
        return   # 不下发任何灯控
    }
    if (-not $st.detected) { Add-EventLog '魔兽信标：已检测到'; Write-StudioLog '[魔兽信标] 已检测到' }
    $firstSeen = -not $st.detected
    $st.detected = $true
    if ($firstSeen -or -not $st.ContainsKey('frame')) {
        $f = New-Frame
        $baseZones = @($cfg.base_zones | ForEach-Object { [string]$_ } | Where-Object { $_ -and (Test-ZoneName $_) })
        if ($baseZones.Count -eq 0) { $baseZones = @('keyboard_all') }
        foreach ($z in $baseZones) { Set-FrameZone $f $z (ConvertTo-Rgb ([string]$cfg.base_color)) }
        $st.frame = $f
    }
    $f = $st.frame
    $v = $swatches[1]
    $hp = $v[0] / 255.0; $power = $v[1] / 255.0; $combat = $v[2] -ge 128
    $lowPct = To-Num $cfg.low_hp_percent; if ($null -eq $lowPct) { $lowPct = 35 }
    $lowHp = ($combat -and $hp -gt 0 -and ($hp * 100.0) -lt $lowPct)
    $lowZones = @($cfg.low_hp_zones | ForEach-Object { [string]$_ } | Where-Object { $_ -and (Test-ZoneName $_) })
    if ($lowZones.Count -eq 0) { $lowZones = @('rear_bar','fans') }
    if ($lowHp) {
        $t = ($now - $script:ModeStarted).TotalSeconds
        $pulse = 0.25 + 0.75 * (0.5 + 0.5 * [math]::Sin($t * 2 * [math]::PI / 1.1))
        $lc = Scale-Rgb (ConvertTo-Rgb ([string]$cfg.low_hp_color)) $pulse
        foreach ($z in $lowZones) { Set-FrameZone $f $z $lc }
        if (-not $st.lowHp) { Add-EventLog ("魔兽信标：残血 {0:N0}%" -f ($hp * 100)) }
    } elseif ($st.lowHp -or $firstSeen) {
        foreach ($z in $lowZones) { Set-FrameZone $f $z @(0,0,0) }
    }
    $st.lowHp = $lowHp
    $keys = @($cfg.keys)
    $states = @()
    $blink = ([int][math]::Floor(((Get-Date) - $script:StartedAt).TotalMilliseconds / 120) % 2) -eq 0
    for ($i = 0; $i -lt 12; $i++) {
        if ($i -ge $keys.Count) { break }
        $k = $keys[$i]
        $lid = [int](Get-Prop $k 'light_id')
        $cls = Get-WowSwatchClass $swatches[$i + 2]
        $col = $null
        switch ($cls) {
            'ready'    { $col = ConvertTo-Rgb ([string]$cfg.ready_color) }
            'cooldown' { $col = ConvertTo-Rgb ([string]$cfg.cd_color) }
            'proc'     { $col = if ($blink) { ConvertTo-Rgb ([string]$cfg.proc_flash_color) } else { ConvertTo-Rgb ([string]$cfg.proc_color) } }
            'oom'      { $col = ConvertTo-Rgb ([string]$cfg.oom_color) }
            'empty'    { $col = ConvertTo-Rgb ([string]$cfg.empty_color) }
            default    { $col = ConvertTo-Rgb ([string]$cfg.empty_color) }
        }
        $f["1:$lid"] = $col
        $states += [ordered]@{ slot = $i + 1; key = [string](Get-Prop $k 'key_name'); state = $cls; swatch = (ConvertTo-Hex $swatches[$i + 2]) }
    }
    $r = Send-Frame $f -Force:$firstSeen
    $script:WowLive = [ordered]@{ detected = $true; hpPercent = [math]::Round($hp * 100, 0); powerPercent = [math]::Round($power * 100, 0); combat = $combat; lowHp = $lowHp; slots = $states; at = $now.ToString('HH:mm:ss') }
    $script:ModeInfo = [ordered]@{ detected = $true; hpPercent = $script:WowLive.hpPercent; powerPercent = $script:WowLive.powerPercent; combat = $combat; lowHp = $lowHp; captureMs = $sw.ElapsedMilliseconds; lastExit = $r.ExitCode; lightsSent = $r.Count; slots = $states }
}

# ---------------- custom_keys：单键自定义键盘 ----------------
$script:HoldFrame = $null
$script:HoldFg = $null
function Step-CustomKeys {
    if (-not $script:ModeDirty -and $null -ne $script:HoldFrame) {
        # 不再每秒强制重刷全部 133 颗灯：那会让键盘一直闪。只在前台程序变化时重新接管一次。
        $fg = [string]$script:Fg.process
        if ($script:HoldFg -ne $fg -or $script:Sent.Count -eq 0) {
            $r = Send-Frame (Copy-Frame $script:HoldFrame) -Force
            if ($r.ExitCode -eq 0) { $script:HoldFg = $fg }
        }
        return
    }
    $f = New-Frame
    $base = $script:ModeOpts['base']
    if ($base) { Set-FrameZone $f 'keyboard_all' (ConvertTo-Rgb ([string]$base)) }
    $keys = $script:ModeOpts['keys']
    if ($null -eq $keys) {
        $name = [string]$script:ModeOpts['preset']
        $kp = Get-Prop $script:Config 'keyboard_presets'
        $p = Get-Prop $kp $name
        if ($null -eq $p) { throw "没有这个键盘预设：$name" }
        $keys = Get-Prop $p 'keys'
        $chassis = Get-Prop $p 'chassis'
        if ($chassis) { Apply-ZoneMap $chassis $f }
    }
    $aa18Remap = @{ 35 = 34; 61 = 60; 81 = 80; 103 = 102; 105 = 106; 107 = 106; 110 = 106 }
    foreach ($k in (Get-PropNames $keys)) {
        $tid = [int]$k
        if ($script:DeviceProfileId -eq 'aa18250' -and $aa18Remap.ContainsKey($tid)) { $tid = [int]$aa18Remap[$tid] }
        if ($KbdIds -contains $tid) { $f["1:$tid"] = ConvertTo-Rgb ([string](Get-Prop $keys $k)) }
    }
    $r = Send-Frame $f -Force
    $script:HoldFrame = Copy-Frame $f
    $script:ModeInfo = [ordered]@{ keys = @(Get-PropNames $keys).Count; lastExit = $r.ExitCode; preset = $script:ModeOpts['preset']; holding = ($r.ExitCode -eq 0) }
}

function Invoke-Keys($body) {
    $out = [ordered]@{ ok = $true }
    $kp = Get-Prop $script:Config 'keyboard_presets'
    if ($null -eq $kp) { $kp = [pscustomobject]@{}; $script:Config | Add-Member -NotePropertyName 'keyboard_presets' -NotePropertyValue $kp -Force }
    $del = [string](Get-Prop $body 'deletePreset')
    if ($del) {
        if (-not (Get-Prop $kp $del)) { throw "没有这个键盘预设：$del" }
        $kp.PSObject.Properties.Remove($del)
        Save-Config $script:Config
        $out.deleted = $del
    }
    $keys = Get-Prop $body 'keys'
    $preset = [string](Get-Prop $body 'preset')
    $chassis = $null
    if ($preset) {
        $p = Get-Prop $kp $preset
        if ($null -eq $p) { throw "没有这个键盘预设：$preset" }
        $keys = Get-Prop $p 'keys'
        $chassis = Get-Prop $p 'chassis'
    }
    if ($null -ne $keys) {
        $errs = New-Object System.Collections.ArrayList
        Test-KeyMap $keys '键盘单键' $errs
        if ($null -ne $chassis) { Test-ZoneMap $chassis '键盘预设机身' $errs }
        if ($errs.Count -gt 0) { throw ($errs -join '；') }
    }
    $save = [string](Get-Prop $body 'savePreset')
    if ($save) {
        if ($null -eq $keys) { $keys = [pscustomobject](Get-KeyboardKeyMap) }
        $obj = [ordered]@{ keys = $keys; savedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm') }
        $ch = Get-Prop $body 'chassis'
        if ($null -ne $ch) { $obj.chassis = $ch } elseif ($null -ne $chassis) { $obj.chassis = $chassis }
        $kp | Add-Member -NotePropertyName $save -NotePropertyValue ([pscustomobject]$obj) -Force
        Save-Config $script:Config
        $out.saved = $save
        Add-EventLog "保存自定义键盘预设 $save"
    }
    $apply = Get-Prop $body 'apply'
    if ($null -ne $keys -and -not ($apply -eq $false)) {
        $base = Get-Prop $body 'base'
        if ($preset -or $base -or [bool](Get-Prop $body 'reset')) { $f = New-Frame } else { $f = Copy-Frame $script:Frame }
        if ($base) { Set-FrameZone $f 'keyboard_all' (ConvertTo-Rgb ([string]$base)) }
        if ($chassis) { Apply-ZoneMap $chassis $f }
        foreach ($k in (Get-PropNames $keys)) { $f["1:$([int]$k)"] = ConvertTo-Rgb ([string](Get-Prop $keys $k)) }
        if ($script:DeathRun) { Stop-DeathCurtain }
        $r = Send-Frame $f -Force
        $out.exitCode = $r.ExitCode; $out.lights = $r.Count; $out.ms = $r.Ms
        if ($r.ExitCode -ne 0) { $out.ok = $false; return $out }
        if ($script:Mode -ne 'custom_keys') { Start-Mode 'custom_keys' $null }
        $script:HoldFrame = Copy-Frame $f
        $script:ModeDirty = $false
        $script:LastKeyColors = Get-KeyboardKeyMap
        $script:LastKeyPreset = $(if ($preset) { $preset } else { $null })
        $script:ActivePreset = $null
        Add-EventLog ("单键涂色 " + $(if ($preset) { "键盘预设 $preset" } else { "$(@(Get-PropNames $keys).Count) 个键" }) + " exit=$($r.ExitCode)")
    }
    $out.keyboard_presets = $kp
    $out.key_colors = Get-KeyboardKeyMap
    return $out
}

# ---------------- 多机型配置 ----------------
function Get-HardwareInfo {
    $twin = [ordered]@{}
    if ($script:DeviceProfileId -eq 'g16_7630') { foreach ($k in ($G16TwinMap.Keys | Sort-Object)) { $twin["$k"] = [int]$G16TwinMap[$k] } }
    return [ordered]@{
        device_profile = $script:DeviceProfileId
        device_label = [string]$script:HwProfile.label
        kbd_dev = $script:KbdDev
        chassis_dev = $script:ChassisDev
        has_chassis = $script:HasChassis
        has_touchpad = $script:HasTouchpad
        has_numpad = ($script:DeviceProfileId -eq 'aa18250')
        detected = [bool]$script:HwProfile.detected
        key_count = @($KbdLights).Count
        led_count = @($AllLights).Count
        keyboard_leds = $(if ($script:DeviceProfileId -eq 'g16_7630') { $G16KeyIds.Count } else { @($KbdLights).Count })
        chassis_leds = $(if ($script:HasChassis) { @($ZoneLights['chassis_all']).Count } else { 0 })
        rear_bar_leds = $(if ($script:HasChassis) { @($ZoneLights['rear_bar']).Count } else { 0 })
        no_light_ids = $(if ($script:DeviceProfileId -eq 'g16_7630') { @(105, 107, 110) } else { @() })
        absent_ids = $(if ($script:DeviceProfileId -eq 'g16_7630') { @($G16MissingIds) } else { @() })
        twin_leds = $twin
        key_names = $(if ($script:DeviceProfileId -eq 'g16_7630') { [ordered]@{ '109' = 'WinLock'; '114' = 'Page Up' } } elseif ($script:DeviceProfileId -eq 'aa18250') { [ordered]@{ '106' = 'Space'; '112' = 'Copilot'; '114' = 'Up' } } else { [ordered]@{} })
    }
}
function Get-DeviceProfile {
    $list = @()
    if (Test-Path $ProfilesDir) {
        foreach ($pf in (Get-ChildItem -Path $ProfilesDir -Filter '*.json' -File | Sort-Object Name)) {
            try {
                $p = Read-JsonFile $pf.FullName
                $dm = Get-Prop $p 'device_match'
                $list += [ordered]@{
                    id = [IO.Path]::GetFileNameWithoutExtension($pf.Name); file = "profiles/$($pf.Name)"
                    name = $(if ($dm -and (Get-Prop $dm 'name')) { [string]$dm.name } else { [string](Get-Prop $p 'model') })
                    device_match = $dm
                    keyboard_leds = $(if ($p.zones -and $p.zones.keyboard_all) { @($p.zones.keyboard_all.lights).Count } else { $null })
                    chassis_leds = $(if ($p.zones -and $p.zones.chassis_all) { @($p.zones.chassis_all.lights).Count } else { $null })
                    status = $(if (Get-Prop $p 'status') { [string](Get-Prop $p 'status') } else { 'ready' })
                }
            } catch { $list += [ordered]@{ id = [IO.Path]::GetFileNameWithoutExtension($pf.Name); file = "profiles/$($pf.Name)"; error = "$_" } }
        }
    }
    $activeId = $(if ($script:DeviceProfileId -eq 'g16_7630') { 'g16_7630' } elseif ($script:DeviceProfileId -eq 'aa18250') { 'aa18250' } else { 'aa16250' })
    $active = @($list | Where-Object { $_.id -eq $activeId }) | Select-Object -First 1
    if (-not $active) {
        $active = [ordered]@{ id = $activeId; name = [string]$ZoneData.model; device_match = $null; keyboard_leds = @($KbdLights).Count; chassis_leds = @($ZoneLights['chassis_all']).Count; status = 'ready' }
    }
    if ($script:DeviceProfileId -eq 'g16_7630') {
        $active = [ordered]@{ id = 'g16_7630'; name = [string]$script:HwProfile.label; device_match = [ordered]@{ vid = 3426; pid = 52412 }; keyboard_leds = $G16KeyIds.Count; chassis_leds = 0; status = 'ready' }
    } elseif ($script:DeviceProfileId -eq 'aa18250') {
        $active = [ordered]@{ id = 'aa18250'; name = [string]$script:HwProfile.label; device_match = [ordered]@{ vid = 3426; pid = 27324; chassis_vid = 6268; chassis_pid = 1361 }; keyboard_leds = $AA18KeyIds.Count; chassis_leds = @($ZoneLights['chassis_all']).Count; status = 'ready' }
    }
    $hw = Get-HardwareInfo
    $devs = @()
    foreach ($dn in (Get-PropNames $ZoneData.devices)) {
        $d = Get-Prop $ZoneData.devices $dn
        $devs += [ordered]@{ device = [int]$dn; name = [string]$d.name; vid_pid = [string]$d.vid_pid; api = [string]$d.api }
    }
    return [ordered]@{ ok = $true; active = $active; activeId = $activeId; devices = $devs; profiles = $list; zonesFile = 'aa16250_zones.json'
        device_profile = $hw.device_profile; device_label = $hw.device_label; kbd_dev = $hw.kbd_dev; has_chassis = $hw.has_chassis; has_touchpad = $hw.has_touchpad; key_count = $hw.key_count; hardware = $hw }

}


# ---------------- 常用软件快捷键灯效 ----------------
# 数据文件 shortcut_profiles.json：每个软件的单按键快捷键（默认显示）与组合键（按住 Ctrl / Shift / Alt 时显示）。
# 快捷键用键名书写，运行时按当前识别机型换算成灯号。
# 修饰键状态只用 GetAsyncKeyState 读取（只读、不安装键盘钩子、不拦截按键）。
# 优先级：快捷键是独立模式 shortcuts。切换到任何其它模式、单键涂色、熄灯都会离开它；
#         血条联动与 4 秒保活只在 skill_watcher 模式里运行，不会与快捷键模式同时运行；
#         阵亡试播临时覆盖后会恢复试播前的画面，并把 ModeDirty 置位，快捷键模式下一拍会重新铺一遍。
$ShortcutFile = Join-Path $here 'shortcut_profiles.json'
$script:ShortcutDoc = $null
$script:ShortcutError = $null
$script:ShortcutApp = $null

try {
    Add-Type -Namespace YoumiStudio -Name ModKeyReader -MemberDefinition @'
[DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
public static int Read()
{
    int m = 0;
    if ((GetAsyncKeyState(0x11) & 0x8000) != 0 || (GetAsyncKeyState(0xA2) & 0x8000) != 0 || (GetAsyncKeyState(0xA3) & 0x8000) != 0) m |= 1;
    if ((GetAsyncKeyState(0x10) & 0x8000) != 0 || (GetAsyncKeyState(0xA0) & 0x8000) != 0 || (GetAsyncKeyState(0xA1) & 0x8000) != 0) m |= 2;
    if ((GetAsyncKeyState(0x12) & 0x8000) != 0 || (GetAsyncKeyState(0xA4) & 0x8000) != 0 || (GetAsyncKeyState(0xA5) & 0x8000) != 0) m |= 4;
    return m;
}
'@ -ErrorAction Stop
    $script:ModKeyReaderOk = $true
} catch { $script:ModKeyReaderOk = $false; Write-StudioLog "修饰键读取初始化失败：$_" }

function Get-ModifierMask {
    if (-not $script:ModKeyReaderOk) { return 0 }
    try { return [int][YoumiStudio.ModKeyReader]::Read() } catch { return 0 }
}
function Get-ModifierName([int]$mask) {
    $p = @()
    if ($mask -band 1) { $p += 'ctrl' }
    if ($mask -band 2) { $p += 'shift' }
    if ($mask -band 4) { $p += 'alt' }
    return ($p -join '+')
}
function ConvertTo-ModifierMask($mods) {
    $m = 0
    foreach ($x in @($mods)) {
        switch (([string]$x).Trim().ToLower()) {
            'ctrl'  { $m = $m -bor 1 }
            'control' { $m = $m -bor 1 }
            'shift' { $m = $m -bor 2 }
            'alt'   { $m = $m -bor 4 }
        }
    }
    return $m
}

# 键名 -> 当前机型键盘灯号（内部帧统一用设备 1；G16 双灯珠由下发层自动镜像）
function Get-ShortcutKeyIds([string]$key, [string]$profile = '') {
    if (-not $profile) { $profile = [string]$script:DeviceProfileId }
    $k = ([string]$key).Trim()
    $alias = @{
        ' ' = 'Space'; 'Spacebar' = 'Space'; '空格' = 'Space'; 'Return' = 'Enter'; 'Del' = 'Delete'; 'Escape' = 'Esc'
        '←' = 'Left'; '→' = 'Right'; '↑' = 'Up'; '↓' = 'Down'; 'Left Arrow' = 'Left'; 'Right Arrow' = 'Right'; 'Up Arrow' = 'Up'; 'Down Arrow' = 'Down'
        'PgUp' = 'PageUp'; 'Page Up' = 'PageUp'; 'PgDn' = 'PageDown'; 'Page Down' = 'PageDown'
        '~' = '`'; 'Plus' = '='; '+' = '='; 'Minus' = '-'; 'Backslash' = '\'; 'Slash' = '/'; 'Comma' = ','; 'Period' = '.'; 'Semicolon' = ';'; 'Quote' = "'"
    }
    if ($alias.ContainsKey($k)) { $k = $alias[$k] }
    if ($k.Length -eq 1) { $k = $k.ToUpper() }
    elseif ($k.Length -gt 1) {
        $canon = @('Space','Enter','Delete','Backspace','Esc','Tab','Home','End','Left','Right','Up','Down','PageUp','PageDown','CapsLock','Shift','Ctrl','Alt','Win') + @(1..12 | ForEach-Object { "F$_" })
        $hit = @($canon | Where-Object { $_ -ieq $k })
        if ($hit.Count -gt 0) { $k = [string]$hit[0] } else { $k = $k.Substring(0,1).ToUpper() + $k.Substring(1).ToLower() }
    }
    $common = @{
        'Esc' = @(0); 'F1' = @(1); 'F2' = @(2); 'F3' = @(3); 'F4' = @(4); 'F5' = @(5); 'F6' = @(6); 'F7' = @(7); 'F8' = @(8); 'F9' = @(9); 'F10' = @(10); 'F11' = @(11); 'F12' = @(12)
        'Home' = @(13); 'End' = @(14); 'Delete' = @(15)
        '`' = @(20); '1' = @(21); '2' = @(22); '3' = @(23); '4' = @(24); '5' = @(25); '6' = @(26); '7' = @(27); '8' = @(28); '9' = @(29); '0' = @(30); '-' = @(31); '=' = @(32)
        'Tab' = @(40); 'Q' = @(42); 'W' = @(43); 'E' = @(44); 'R' = @(45); 'T' = @(46); 'Y' = @(47); 'U' = @(48); 'I' = @(49); 'O' = @(50); 'P' = @(51); '[' = @(52); ']' = @(53); '\' = @(55)
        'A' = @(62); 'S' = @(63); 'D' = @(64); 'F' = @(65); 'G' = @(66); 'H' = @(67); 'J' = @(68); 'K' = @(69); 'L' = @(70); ';' = @(71); "'" = @(72); 'Enter' = @(74)
        'Z' = @(83); 'X' = @(84); 'C' = @(85); 'V' = @(86); 'B' = @(87); 'N' = @(88); 'M' = @(89); ',' = @(90); '.' = @(91); '/' = @(92)
        'Left' = @(133); 'Right' = @(135)
    }
    $ids = @()
    if ($profile -eq 'aa18250') {
        # 18 寸 AA18250 开源表：Backspace 34、Caps 60、Shift 80（右）/94（左）、Ctrl 100、Win 102、Alt 104、Space 106、114 = Up
        $t = @{ 'Backspace' = @(34); 'CapsLock' = @(60); 'Shift' = @(94, 80); 'Ctrl' = @(100); 'Alt' = @(104, 111); 'Win' = @(102, 109); 'Space' = @(106); 'Up' = @(114); 'Down' = @(134) }
        if ($t.ContainsKey($k)) { $ids = $t[$k] } elseif ($common.ContainsKey($k)) { $ids = $common[$k] }
    } elseif ($profile -eq 'g16_7630') {
        # G16 7630 真机实测：Backspace 34/35、Caps 60/61、左 Shift 80/81、左 Win 102/103 双灯珠；空格无灯；114 = Page Up；109 = WinLock
        $t = @{ 'Backspace' = @(35); 'CapsLock' = @(61); 'Shift' = @(81, 94); 'Ctrl' = @(100, 112); 'Alt' = @(104, 111); 'Win' = @(103); 'Space' = @(); 'PageUp' = @(114); 'Down' = @(134) }
        if ($t.ContainsKey($k)) { $ids = $t[$k] } elseif ($common.ContainsKey($k)) { $ids = $common[$k] }
    } else {
        # 16 寸 AA16250：Backspace 35、Caps 61、Shift 81/94、Ctrl 100/112、Win 103/109、Alt 104/111、空格 105/107/110、114 = Page Up、134 = Page Down
        $t = @{ 'Backspace' = @(35); 'CapsLock' = @(61); 'Shift' = @(81, 94); 'Ctrl' = @(100, 112); 'Alt' = @(104, 111); 'Win' = @(103, 109); 'Space' = @(105, 107, 110); 'PageUp' = @(114); 'PageDown' = @(134); 'Up' = @(114); 'Down' = @(134) }
        if ($t.ContainsKey($k)) { $ids = $t[$k] } elseif ($common.ContainsKey($k)) { $ids = $common[$k] }
    }
    $valid = @($KbdIds)
    if ($profile -eq 'g16_7630') { $valid = @($G16KeyIds) }
    return ,@($ids | ForEach-Object { [int]$_ } | Where-Object { $valid -contains $_ } | Select-Object -Unique)
}
function Get-ShortcutModifierIds([int]$mask, [string]$profile = '') {
    $out = @()
    if ($mask -band 1) { $out += Get-ShortcutKeyIds 'Ctrl' $profile }
    if ($mask -band 2) { $out += Get-ShortcutKeyIds 'Shift' $profile }
    if ($mask -band 4) { $out += Get-ShortcutKeyIds 'Alt' $profile }
    return ,@($out | Select-Object -Unique)
}

function Read-ShortcutDoc {
    $script:ShortcutError = $null
    if (-not (Test-Path $ShortcutFile)) { $script:ShortcutDoc = $null; $script:ShortcutError = 'shortcut_profiles.json 不存在'; return }
    try {
        $doc = Read-JsonFile $ShortcutFile
        $errs = Test-ShortcutDoc $doc
        if ($errs.Count -gt 0) { $script:ShortcutDoc = $null; $script:ShortcutError = ($errs -join '；'); return }
        $script:ShortcutDoc = $doc
        $script:ShortcutIndex = @{}
        $script:ShortcutColors = @{}
        foreach ($ap in $doc.apps) { $script:ShortcutIndex[[string]$ap.id]=$ap }
        foreach ($g in $doc.groups) { if ($g.id) { $script:ShortcutColors[[string]$g.id]=[string]$g.color } }
    } catch { $script:ShortcutDoc = $null; $script:ShortcutError = "shortcut_profiles.json 读取失败：$_" }
}
function Test-ShortcutDoc($doc) {
    $errs = New-Object System.Collections.ArrayList
    $apps = @(Get-Prop $doc 'apps')
    if ($apps.Count -eq 0 -or $null -eq $apps[0]) { [void]$errs.Add('没有 apps 列表'); return ,$errs }
    $seen = @{}
    foreach ($ap in $apps) {
        $id = [string](Get-Prop $ap 'id')
        if (-not $id) { [void]$errs.Add('有软件缺少 id'); continue }
        if ($seen.ContainsKey($id)) { [void]$errs.Add("软件 id 重复：$id") }
        $seen[$id] = $true
        foreach ($fld in @('single', 'combos')) {
            foreach ($it in @(Get-Prop $ap $fld)) {
                if ($null -eq $it) { continue }
                if (-not [string](Get-Prop $it 'key')) { [void]$errs.Add("$id 的 $fld 有条目缺少 key") }
                if ($fld -eq 'combos' -and (ConvertTo-ModifierMask (Get-Prop $it 'mods')) -eq 0) { [void]$errs.Add("$id 的组合键 $([string](Get-Prop $it 'key')) 没有写 ctrl/shift/alt") }
            }
        }
    }
    foreach ($cn in @('base_color', 'combo_fallback_color')) {
        $v = Get-Prop $doc $cn
        if ($v) { try { [void](ConvertTo-Rgb ([string]$v)) } catch { [void]$errs.Add("$cn 颜色无效") } }
    }
    return ,$errs
}
function Get-ShortcutApp([string]$id) {
    if ($null -eq $script:ShortcutDoc) { return $null }
    if ($script:ShortcutIndex) { return $script:ShortcutIndex[$id] }
    foreach ($ap in @(Get-Prop $script:ShortcutDoc 'apps')) { if ([string](Get-Prop $ap 'id') -eq $id) { return $ap } }
    return $null
}
function Get-ShortcutGroupColor([string]$gid) {
    if ($script:ShortcutColors -and $script:ShortcutColors.ContainsKey($gid)) { return $script:ShortcutColors[$gid] }
    foreach ($g in @(Get-Prop $script:ShortcutDoc 'groups')) { if ([string](Get-Prop $g 'id') -eq $gid) { return [string](Get-Prop $g 'color') } }
    return '#FFFFFF'
}
function Get-ShortcutModifierColor([int]$mask) {
    $mc = Get-Prop $script:ShortcutDoc 'modifier_colors'
    $n = Get-ModifierName $mask
    $v = Get-Prop $mc $n
    if ($v) { return [string]$v }
    return '#FFFFFF'
}

# 生成某个软件在某个修饰键状态下的键盘灯号配色（不发灯）
function Build-ShortcutLayout($app, [int]$mask, [string]$profile = '') {
    if (-not $profile) { $profile = [string]$script:DeviceProfileId }
    $keys = [ordered]@{}
    $legend = New-Object System.Collections.ArrayList
    $missing = New-Object System.Collections.ArrayList
    # 游戏中按住冲刺或蹲伏时保留基础层，真实组合键优先。
    $keep = $mask -ne 0 -and (Get-Prop $app 'keepSingle') -eq $true
    if ($mask -eq 0 -or $keep) {
        $overrides = @{}
        if ($keep) {
            foreach ($it in $app.combos) {
                if ((ConvertTo-ModifierMask $it.mods) -eq $mask) { $overrides[[string]$it.key]=$true }
            }
        }
        foreach ($it in @(Get-Prop $app 'single')) {
            if ($keep -and $overrides.ContainsKey([string]$it.key)) { continue }
            if ($null -eq $it) { continue }
            $key = [string](Get-Prop $it 'key')
            $col = Get-ShortcutGroupColor ([string](Get-Prop $it 'group'))
            $ids = Get-ShortcutKeyIds $key $profile
            foreach ($i in $ids) { $keys["$i"] = $col }
            $disp = [string](Get-Prop $it 'display'); if (-not $disp) { $disp = $key }
            [void]$legend.Add([ordered]@{ key = $key; display = $disp; label = [string](Get-Prop $it 'label'); color = $col; group = [string](Get-Prop $it 'group'); ids = @($ids); lit = ($ids.Count -gt 0) })
            if ($ids.Count -eq 0) { [void]$missing.Add($disp) }
        }
        $layer = 'single'
    }
    if ($mask -ne 0) {
        foreach ($it in @(Get-Prop $app 'combos')) {
            if ($null -eq $it) { continue }
            if ((ConvertTo-ModifierMask (Get-Prop $it 'mods')) -ne $mask) { continue }
            $key = [string](Get-Prop $it 'key')
            $col = Get-ShortcutGroupColor ([string](Get-Prop $it 'group'))
            $ids = Get-ShortcutKeyIds $key $profile
            foreach ($i in $ids) { $keys["$i"] = $col }
            $modsTxt = ((Get-ModifierName $mask) -split '\+' | ForEach-Object { $_.Substring(0,1).ToUpper() + $_.Substring(1) }) -join ' + '
            $disp = [string](Get-Prop $it 'display'); if (-not $disp) { $disp = "$modsTxt + $key" }
            [void]$legend.Add([ordered]@{ key = $key; display = $disp; label = [string](Get-Prop $it 'label'); color = $col; group = [string](Get-Prop $it 'group'); ids = @($ids); lit = ($ids.Count -gt 0) })
            if ($ids.Count -eq 0) { [void]$missing.Add($disp) }
        }
        $mcol = Get-ShortcutModifierColor $mask
        $mids = Get-ShortcutModifierIds $mask $profile
        foreach ($i in $mids) { $keys["$i"] = $mcol }
        $mtxt = ((Get-ModifierName $mask) -split '\+' | ForEach-Object { $_.Substring(0,1).ToUpper() + $_.Substring(1) }) -join ' + '
        if ($keep) {
            for ($ix=$legend.Count-1; $ix -ge 0; $ix--) {
                if ($legend[$ix].key -in @('Ctrl','Shift','Alt') -and ((ConvertTo-ModifierMask $legend[$ix].key) -band $mask)) {
                    $mtxt += ' · ' + $legend[$ix].label
                    $legend.RemoveAt($ix)
                }
            }
        }
        $legend.Insert(0, [ordered]@{ key = $mtxt; display = $mtxt; label = '当前按住的修饰键'; color = $mcol; group = 'modifier'; ids = @($mids); lit = ($mids.Count -gt 0) })
        $layer = Get-ModifierName $mask
    }
    return [ordered]@{ layer = $layer; mask = $mask; keys = $keys; legend = @($legend); missing = @($missing) }
}

function Step-Shortcuts {
    $app = Get-ShortcutApp ([string]$script:ShortcutApp)
    if ($null -eq $app) { return }
    $mask = Get-ModifierMask
    $st = $script:ModeState
    # 仅在用户切换、修饰键变化或检测到键盘重新绑定时下发。空闲时不循环抢写。
    $rebound = $st.ContainsKey('kbd') -and $st.kbd -ne $script:KbdDev
    if (-not $script:ModeDirty -and -not $rebound -and $st.ContainsKey('mask') -and [int]$st.mask -eq $mask) { return }
    $lay = Build-ShortcutLayout $app $mask
    $baseHex = [string](Get-Prop $script:ShortcutDoc 'base_color'); if (-not $baseHex) { $baseHex = '#0B1420' }
    # 从当前帧保留机身。切换图层时一次补齐键盘，避免其它软件改过的颜色残留。
    $f = Copy-Frame $script:Frame
    Set-FrameZone $f 'keyboard_all' (ConvertTo-Rgb $baseHex)
    foreach ($k in $lay.keys.Keys) { $f["1:$([int]$k)"] = ConvertTo-Rgb ([string]$lay.keys[$k]) }
    $forceKeyboard = $script:ModeDirty -or $rebound
    if ($forceKeyboard) { [void](Update-DeviceBinding -Force) }
    $r = Send-Frame $f -KeyboardOnly -AllKeyboard -Force:$forceKeyboard
    # 即使设备拒绝写入也不每 60 毫秒重试，用户可重新选择当前预设。
    $st.mask = $mask
    $st.kbd = $script:KbdDev
    $script:ModeInfo = [ordered]@{ app = [string]$script:ShortcutApp; appName = [string](Get-Prop $app 'name'); layer = $lay.layer; modifiers = (Get-ModifierName $mask); modifierReader = [bool]$script:ModKeyReaderOk; litKeys = $lay.keys.Count; lastExit = $r.ExitCode }
}

function Get-ShortcutsResponse {
    if ($null -eq $script:ShortcutDoc -and -not $script:ShortcutError) { Read-ShortcutDoc }
    $apps = @()
    if ($null -ne $script:ShortcutDoc) {
        foreach ($ap in @(Get-Prop $script:ShortcutDoc 'apps')) {
            $apps += [ordered]@{
                id = [string](Get-Prop $ap 'id'); name = [string](Get-Prop $ap 'name'); variant = [string](Get-Prop $ap 'variant')
                category = [string](Get-Prop $ap 'category'); keepSingle = [bool](Get-Prop $ap 'keepSingle')
                source = [string](Get-Prop $ap 'source'); note = [string](Get-Prop $ap 'note')
                singleCount = @(Get-Prop $ap 'single' | Where-Object { $_ }).Count; comboCount = @(Get-Prop $ap 'combos' | Where-Object { $_ }).Count
            }
        }
    }
    $active = ($script:Mode -eq 'shortcuts')
    $mask = if ($active) { Get-ModifierMask } else { 0 }
    $cur = $null
    $app = Get-ShortcutApp ([string]$script:ShortcutApp)
    if ($null -ne $app) { $cur = Build-ShortcutLayout $app $mask }
    # 各修饰键组合下的图例，供页面预先展示
    $layers = [ordered]@{}
    if ($null -ne $app) {
        foreach ($m in @(0, 1, 2, 4, 3, 5, 6, 7)) { $L = Build-ShortcutLayout $app $m; $layers[$(if ($m -eq 0) { 'single' } else { Get-ModifierName $m })] = [ordered]@{ legend = $L.legend; missing = $L.missing; keys = $L.keys } }
    }
    return [ordered]@{
        ok = ($null -ne $script:ShortcutDoc); error = $script:ShortcutError; file = 'shortcut_profiles.json'
        apps = $apps; groups = $(if ($script:ShortcutDoc) { @(Get-Prop $script:ShortcutDoc 'groups') } else { @() })
        modifierColors = $(if ($script:ShortcutDoc) { Get-Prop $script:ShortcutDoc 'modifier_colors' } else { $null })
        active = $active; currentApp = $script:ShortcutApp; mask = $mask; modifiers = (Get-ModifierName $mask); modifierReader = [bool]$script:ModKeyReaderOk
        current = $cur; layers = $layers; mode = $script:Mode
        device_profile = $script:DeviceProfileId
    }
}
function Invoke-Shortcuts($body) {
    $action = ([string](Get-Prop $body 'action')).ToLower()
    if ($action -eq 'apply') {
        if ($null -eq $script:ShortcutDoc) { Read-ShortcutDoc }
        $id = [string](Get-Prop $body 'id')
        $app = Get-ShortcutApp $id
        if ($null -eq $app) { throw "没有这个软件快捷键：$id $(if ($script:ShortcutError) { "（$($script:ShortcutError)）" } else { '' })" }
        $script:ShortcutApp = $id
        Start-Mode 'shortcuts' $null
        Step-Shortcuts
        $script:ModeDirty = $false
        $script:ActivePreset = $null
        Add-EventLog "快捷键灯效：$([string](Get-Prop $app 'name'))"
    } elseif ($action -eq 'import') {
        $doc = Get-Prop $body 'data'
        if ($null -eq $doc) { throw '导入内容为空' }
        if ($doc -is [string]) { $doc = $doc | ConvertFrom-Json }
        $errs = Test-ShortcutDoc $doc
        if ($errs.Count -gt 0) { throw ('导入的快捷键文件有问题：' + ($errs -join '；')) }
        if (Test-Path $ShortcutFile) { Copy-Item $ShortcutFile ($ShortcutFile + '.bak') -Force }
        [IO.File]::WriteAllText($ShortcutFile, ($doc | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding($false)))
        Read-ShortcutDoc
        if ($script:ShortcutApp -and -not (Get-ShortcutApp $script:ShortcutApp)) { $script:ShortcutApp = $null; if ($script:Mode -eq 'shortcuts') { Start-Mode 'idle' $null } }
        Add-EventLog '导入快捷键文件 shortcut_profiles.json'
    } elseif ($action -eq 'reload') {
        Read-ShortcutDoc
    } elseif ($action -eq 'stop') {
        if ($script:Mode -eq 'shortcuts') { Start-Mode 'idle' $null }
    } else { throw "未知操作：$action" }
    return Get-ShortcutsResponse
}

# ---------------- HTTP ----------------
function Send-Response($ctx, [int]$code, [string]$body, [string]$type = 'application/json; charset=utf-8') {
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    $ctx.Response.StatusCode = $code
    $ctx.Response.ContentType = $type
    $ctx.Response.Headers['Cache-Control'] = 'no-store'
    $ctx.Response.ContentLength64 = $bytes.Length
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.OutputStream.Close()
}
function Send-Json($ctx, $obj, [int]$code = 200) { Send-Response $ctx $code ($obj | ConvertTo-Json -Depth 20 -Compress) }
# 一个请求可能下发多次，最后一次恢复成功也不能掩盖前面的失败。
function Send-LightResponse($ctx, $data, [int]$failsBefore) {
    if ($script:Cli.fails -gt $failsBefore) {
        $data.ok = $false
        $data.error = "灯控失败（退出码 $($script:Cli.lastFailureExit)），请检查设备连接和灯控程序"
    }
    $wr = $script:WriteReport
    if ($wr.failed -and $wr.unbound -gt 0) {
        $why = (@($wr.reasons) -join '；')
        if ($wr.written -gt 0) { $why = "只写入了部分灯光（$($wr.written) 颗），其余没有写入：" + $why; $data.partial = $true }
        $data.ok = $false
        if (-not $data.error) { $data.error = $why } elseif (([string]$data.error).IndexOf($why) -lt 0) { $data.error = ([string]$data.error) + '；' + $why }
        $data.lightsWritten = [int]$wr.written
    }
    Send-Json $ctx $data
}
# 限制实际收到的字节数（包括分块传输）。慢客户端只占一个待处理位置，不阻塞灯效和控制请求。
$BodyLimit = 2MB
$PendingBodies = New-Object System.Collections.ArrayList

function Reject-Body($ctx, [int]$status, [string]$message) {
    try {
        $ctx.Response.KeepAlive = $false
        Send-Json $ctx @{ ok = $false; error = $message } $status
    } catch { try { $ctx.Response.Abort() } catch {} }
}

function Start-Request($ctx) {
    $req = $ctx.Request
    if (-not $req.HasEntityBody) { Handle-Request $ctx ''; return }
    if ($req.ContentLength64 -gt $BodyLimit) { Reject-Body $ctx 413 '请求内容超过 2 MiB'; return }
    if ($PendingBodies.Count -ge 8) { Reject-Body $ctx 503 '正在接收的请求过多'; return }
    [void]$PendingBodies.Add(@{
        ctx = $ctx; clock = [Diagnostics.Stopwatch]::StartNew(); task = $null
        chunk = [byte[]]::new(16384); data = [IO.MemoryStream]::new()
    })
}

function Read-RequestChunk($item) {
    $ctx = $item.ctx
    $req = $ctx.Request
    if ($item.clock.ElapsedMilliseconds -ge 5000) {
        Reject-Body $ctx 408 '读取请求超时'
        return $true
    }
    # 每轮最多读取 8 块。返回 false 时保留请求，下一轮继续。
    for ($i = 0; $i -lt 8; $i++) {
        if ($null -eq $item.task) {
            $item.task = $req.InputStream.ReadAsync($item.chunk, 0, $item.chunk.Length)
        }
        if (-not $item.task.IsCompleted) { return $false }
        $n = $item.task.GetAwaiter().GetResult()
        $item.task = $null
        if ($item.data.Length + $n -gt $BodyLimit) {
            Reject-Body $ctx 413 '请求内容超过 2 MiB'
            return $true
        }
        $item.data.Write($item.chunk, 0, $n)
        if ($n -gt 0 -and $item.data.Length -ne $req.ContentLength64) { continue }
        if ($req.ContentLength64 -ge 0 -and $item.data.Length -ne $req.ContentLength64) {
            Reject-Body $ctx 400 '请求内容不完整'
        } else {
            $txt = [Text.Encoding]::UTF8.GetString($item.data.GetBuffer(), 0, [int]$item.data.Length)
            Handle-Request $ctx $txt
        }
        return $true
    }
    return $false
}

function Step-RequestBodies {
    foreach ($item in $PendingBodies.ToArray()) {
        if ($script:ShutdownRequested) { break }
        try {
            if (-not (Read-RequestChunk $item)) { continue }
        } catch { Reject-Body $item.ctx 400 '读取请求失败' }
        $item.data.Dispose()
        $PendingBodies.Remove($item)
    }
}

function ConvertFrom-Body([string]$txt) {
    if (-not $txt.Trim()) { return $null }
    return ($txt.TrimStart([char]0xfeff) | ConvertFrom-Json)
}

$script:ActivePreset = [string]$script:Config.active_preset
$script:ShutdownRequested = $false
$script:StartedAt = Get-Date
$script:Requests = 0

# ---------------- 显卡型号识别（顶栏与适配工具显示真实显卡） ----------------
$script:GpuModel = $null
function Format-GpuDisplayName([string]$name) {
    $n = ([string]$name).Trim()
    if (-not $n) { return 'GPU' }
    $n = $n -replace '^(NVIDIA\s+)?GeForce\s+', ''
    $n = $n -replace '^NVIDIA\s+', ''
    $n = $n -replace '^AMD\s+', ''
    $n = $n -replace '^Radeon(\s*\(TM\))?\s+', ''
    $n = $n -replace '^Intel(\s*\(R\))?\s+', ''
    $n = $n -replace '\s*\(TM\)|\s*\(R\)', ''
    $n = $n -replace '\s+Graphics$', ''
    $n = $n -replace '\s+GPU$', ''
    $n = ($n -replace '\s+', ' ').Trim()
    if (-not $n) { return 'GPU' }
    return $n
}
function Get-GpuModelName {
    # 显卡型号开机后不会变，只识别一次并缓存，避免每次轮询都启动进程
    if ($null -ne $script:GpuModel) { return $script:GpuModel }
    $full = ''
    $source = ''
    try {
        $smiExe = $null
        if ($smi -and (Test-Path $smi)) { $smiExe = $smi }
        else { $cmd = Get-Command 'nvidia-smi' -ErrorAction SilentlyContinue; if ($cmd) { $smiExe = $cmd.Source } }
        if ($smiExe) {
            $out = (& $smiExe --query-gpu=name --format=csv,noheader 2>&1 | Out-String).Trim()
            if ($LASTEXITCODE -eq 0 -and $out) {
                $first = @($out -split "\r?\n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -notmatch '^(N/A|\[)' })
                if ($first.Count -gt 0) { $full = $first[0]; $source = 'nvidia-smi' }
            }
        }
    } catch {}
    if (-not $full) {
        try {
            $vcs = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop | Where-Object { $_.Name })
            $real = @($vcs | Where-Object { $_.Name -notmatch 'Basic Display|Basic Render|Remote|Virtual|Parsec|Indirect|Mirror' })
            if ($real.Count -eq 0) { $real = $vcs }
            $pick = @($real | Where-Object { $_.Name -match 'NVIDIA|GeForce|RTX|GTX|Quadro' })
            if ($pick.Count -eq 0) { $pick = @($real | Where-Object { $_.Name -match 'Radeon\s+(RX|Pro)|RX\s*\d' }) }
            if ($pick.Count -eq 0) { $pick = @($real | Where-Object { $_.Name -match 'Arc' -and $_.Name -notmatch 'Arc\s*\(TM\)\s*Graphics$|Arc Graphics$' }) }
            if ($pick.Count -eq 0) { $pick = $real }
            if ($pick.Count -gt 0) { $full = ([string]$pick[0].Name).Trim(); $source = 'Win32_VideoController' }
        } catch {}
    }
    $script:GpuModel = [ordered]@{ full = $full; name = (Format-GpuDisplayName $full); source = $source }
    return $script:GpuModel
}
$script:PcInfo = $null
function Get-PcInfo {
    if ($null -ne $script:PcInfo) { return $script:PcInfo }
    $man = ''; $model = ''
    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop | Select-Object -First 1
        if ($cs) { $man = ([string]$cs.Manufacturer).Trim(); $model = ([string]$cs.Model).Trim() }
    } catch {}
    $script:PcInfo = [ordered]@{ manufacturer = $man; model = $model }
    return $script:PcInfo
}

# ---------------- 机型适配测试工具（逐颗点灯探测） ----------------
# 只接受本机页面调用（同 /api/voice 的 Host / Origin 检查），参数只允许整数和 #RRGGBB，直接按设备号调用 alienrgb-cli.exe。
$script:ProbeStatusText = $null
$script:ProbeLit = [ordered]@{}

$script:ProbeStatusOk = $false
function Get-ProbeStatusText([bool]$refresh) {
    if ($refresh -or $null -eq $script:ProbeStatusText) {
        $rd = Read-HardwareStatus
        $script:ProbeStatusOk = [bool]$rd.Ok
        $script:ProbeStatusText = if ($rd.Ok) { [string]$rd.Text } else { '' }
    }
    return $script:ProbeStatusText
}

function ConvertFrom-ProbeDeviceList([string]$text) {
    $list = New-Object System.Collections.ArrayList
    foreach ($line in ([string]$text -split "\r?\n")) {
        if ($line -match '^\s*Device #(\d+)\s*-\s*(.+?),\s*VID#(\d+),\s*PID#(\d+)(?:,\s*([^,\r\n]+))?(?:,\s*(\d+)\s*lights)?') {
            $vid = [int]$Matches[3]; $pid_ = [int]$Matches[4]
            $lights = $null; if ($Matches[6]) { $lights = [int]$Matches[6] }
            [void]$list.Add([ordered]@{
                index = [int]$Matches[1]; name = $Matches[2].Trim()
                vid = $vid; pid = $pid_
                vidHex = ('0x{0:X4}' -f $vid); pidHex = ('0x{0:X4}' -f $pid_)
                api = $(if ($Matches[5]) { $Matches[5].Trim() } else { '' })
                lights = $lights
                raw = $line.Trim()
            })
        }
    }
    return $list.ToArray()
}

function Get-ProbeInfo([bool]$refresh) {
    $txt = Get-ProbeStatusText $refresh
    $gm = Get-GpuModelName
    $pc = Get-PcInfo
    return [ordered]@{
        ok = $true
        pcManufacturer = $pc.manufacturer
        pcModel = $pc.model
        gpuName = $gm.name
        gpuFullName = $gm.full
        profileKey = [string]$script:DeviceProfileId
        profileName = [string]$script:HwProfile.label
        profileDetected = [bool]$script:HwProfile.detected
        hasChassis = [bool]$script:HasChassis
        hasTouchpad = [bool]$script:HasTouchpad
        kbdDev = [int]$script:KbdDev
        chassisDev = [int]$script:ChassisDev
        devices = @(ConvertFrom-ProbeDeviceList $txt)
        raw = ([string]$txt).Trim()
        mode = $script:Mode
        lit = @($script:ProbeLit.Keys)
    }
}

function ConvertTo-ProbeInt($v, [int]$min, [int]$max) {
    # 只接受 JSON 整数（或纯数字字符串），拒绝小数、布尔、数组
    if ($null -eq $v -or $v -is [bool] -or $v -is [System.Array] -or $v -is [System.Management.Automation.PSCustomObject]) { return $null }
    $n = 0L
    if ($v -is [string]) {
        if ($v -notmatch '^\s*\d{1,4}\s*$') { return $null }
        $n = [long]$v.Trim()
    } elseif ($v -is [int] -or $v -is [long] -or $v -is [int16] -or $v -is [byte]) {
        $n = [long]$v
    } elseif ($v -is [double] -or $v -is [decimal] -or $v -is [single]) {
        $d = [double]$v
        if ([double]::IsNaN($d) -or [math]::Floor($d) -ne $d -or $d -lt 0 -or $d -gt 100000) { return $null }
        $n = [long]$d
    } else { return $null }
    if ($n -lt $min -or $n -gt $max) { return $null }
    return [int]$n
}

function Invoke-ProbeCli([string[]]$cliArgs) {
    $rbSkip = @()
    if ($script:RainbowStarted) { $rbSkip = @(Clear-RainbowBeforeCli $cliArgs) }
    if ($rbSkip.Count -gt 0) { $cliArgs = @($cliArgs | Where-Object { $rbSkip -notcontains [string]$_ }); if ($cliArgs.Count -eq 0) { $script:Sent = @{}; return [pscustomobject]@{ ExitCode = 0; Output = '' } } }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $code = -1; $output = ''
    try {
        if (-not (Test-Path $script:AA16250Cli)) { throw "找不到 $($script:AA16250Cli)" }
        $output = (& $script:AA16250Cli @cliArgs 2>&1 | Out-String).Trim()
        $code = $LASTEXITCODE
    } catch { $output = "$_"; $code = -1 }
    $sw.Stop()
    Register-LightResult ([pscustomobject]@{ ExitCode = $code; Count = $cliArgs.Count; Ms = $sw.ElapsedMilliseconds; Output = $output })
    # 直接改写了硬件，内部帧缓存失效，下次正常下发要全量重发
    $script:Sent = @{}
    return [pscustomobject]@{ ExitCode = $code; Output = $output }
}

function Read-ProbeBody($ctx, [string]$bodyText) {
    $ct = [string]$ctx.Request.ContentType
    if ($ct.IndexOf('application/json', [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        Send-Json $ctx @{ ok = $false; error = 'Content-Type 必须是 application/json' } 415; return $null
    }
    if (-not $bodyText.Trim()) { return [pscustomobject]@{} }
    $body = $null
    try { $body = ConvertFrom-Body $bodyText } catch { Send-Json $ctx @{ ok = $false; error = '请求内容不是有效的 JSON' } 400; return $null }
    if ($null -eq $body) { return [pscustomobject]@{} }
    if ($body -is [string] -or $body -is [System.Array] -or $body -is [ValueType]) {
        Send-Json $ctx @{ ok = $false; error = '请求内容应为 JSON 对象' } 400; return $null
    }
    return $body
}

function Stop-ProbeConflicts {
    # 暂停后台灯效与一次性效果，避免动画和逐颗点灯互相覆盖
    if ($script:DeathRun) { Stop-DeathCurtain }
    if ($script:Mode -ne 'idle') { Start-Mode 'idle' $null } else { $script:FxQueue.Clear() }
}

function Get-ProbeLitPlan([string]$exceptKey) {
    # 之前探测点亮的灯珠按 VID/PID（不按会变的设备编号）重新找到当前编号。
    # 返回 @{ Ok; Items = @(@{ key; cmd }) ; Missing = @(key) }；Ok=$false 表示设备列表读取失败，此时不能确定编号，不生成指令。
    $plan = @{ Ok = $true; Items = (New-Object System.Collections.ArrayList); Missing = (New-Object System.Collections.ArrayList); Error = '' }
    if ($script:ProbeLit.Count -eq 0) { return $plan }
    [void](Get-ProbeStatusText $true)
    $devs = @(Get-HardwareDeviceList (Get-ProbeStatusText $false) | ForEach-Object { $_ })
    if (-not $script:ProbeStatusOk -and -not ($script:DeviceBindLocked -and $devs.Count -eq 0)) {
        $plan.Ok = $false; $plan.Error = '读取设备列表失败，无法确认适配工具点亮的灯珠在哪个设备上，未熄灭这些灯珠'
        return $plan
    }
    foreach ($k in @($script:ProbeLit.Keys)) {
        if ($exceptKey -and $k -eq $exceptKey) { continue }
        $e = $script:ProbeLit[$k]
        $target = -1
        if ($devs.Count -gt 0 -and $null -ne $e.vid) {
            $m = @($devs | Where-Object { [int]$_.Vid -eq [int]$e.vid -and [int]$_.Pid -eq [int]$e.pid })
            if ($m.Count -gt 0 -and -not (Test-ExternalPeripheral $m[0])) { $target = [int]$m[0].Index }
        } elseif ($devs.Count -eq 0 -and $script:DeviceBindLocked) {
            $target = [int]$e.index
        }
        if ($target -ge 0) { [void]$plan.Items.Add(@{ key = $k; cmd = "setone=$target,$([int]$e.light),0,0,0" }) }
        else { [void]$plan.Missing.Add($k) }
    }
    return $plan
}

function Get-ProbeLitClearCmds([string]$exceptKey) {
    $cmds = New-Object System.Collections.ArrayList
    $plan = Get-ProbeLitPlan $exceptKey
    foreach ($it in $plan.Items) { [void]$cmds.Add([string]$it.cmd) }
    return ,$cmds
}

# 熄灭适配工具点亮过的灯珠；只有确认熄灭成功的才销账，失败或找不到的保留记录并报告。
# 返回 @{ Ok; Cleared; Remaining; Error }
function Clear-ProbeLitLights([string]$exceptKey) {
    $out = @{ Ok = $true; Cleared = 0; Remaining = 0; Error = '' }
    if ($script:ProbeLit.Count -eq 0) { return $out }
    $plan = Get-ProbeLitPlan $exceptKey
    if (-not $plan.Ok) {
        $out.Ok = $false; $out.Error = [string]$plan.Error; $out.Remaining = $script:ProbeLit.Count
        $script:WriteReport.failed = $true; Add-WriteReason $out.Error
        return $out
    }
    foreach ($it in $plan.Items) {
        $r = Invoke-ProbeCli ([string[]]@([string]$it.cmd))
        if ($r.ExitCode -eq 0) { $script:ProbeLit.Remove([string]$it.key); $out.Cleared++ }
        else {
            $out.Ok = $false
            $out.Error = "适配工具点亮的灯珠熄灭失败（退出码 $($r.ExitCode)）"
        }
    }
    # 设备当前不在列表里（已拔掉）的记录保留，重新插上后下次熄灭时再清
    $out.Remaining = @($script:ProbeLit.Keys | Where-Object { -not ($exceptKey -and $_ -eq $exceptKey) }).Count
    if ($plan.Missing.Count -gt 0) {
        $out.Ok = $false
        $msg = "有 $($plan.Missing.Count) 颗适配工具点亮的灯珠所在设备当前不在设备列表里，未能熄灭"
        if ($out.Error) { $out.Error += '；' + $msg } else { $out.Error = $msg }
    }
    if (-not $out.Ok) { $script:WriteReport.failed = $true; Add-WriteReason $out.Error }
    return $out
}

function Invoke-ProbeLight($ctx, [string]$bodyText) {
    $body = Read-ProbeBody $ctx $bodyText
    if ($null -eq $body) { return }
    $names = @(Get-PropNames $body)
    $dev = ConvertTo-ProbeInt (Get-Prop $body 'dev') 0 15
    if ($null -eq $dev) { Send-Json $ctx @{ ok = $false; error = 'dev 必须是 0 到 15 的整数' } 400; return }
    $light = ConvertTo-ProbeInt (Get-Prop $body 'light') 0 255
    if ($null -eq $light) { Send-Json $ctx @{ ok = $false; error = 'light 必须是 0 到 255 的整数' } 400; return }
    $color = '#00FFFF'
    if ($names -contains 'color' -and $null -ne (Get-Prop $body 'color')) {
        $c = Get-Prop $body 'color'
        if ($c -isnot [string] -or $c -notmatch '^#[0-9A-Fa-f]{6}$') { Send-Json $ctx @{ ok = $false; error = 'color 必须是 #RRGGBB 格式' } 400; return }
        $color = $c.ToUpperInvariant()
    }
    $clear = $true
    if ($names -contains 'clearOthers' -and $null -ne (Get-Prop $body 'clearOthers')) {
        $co = Get-Prop $body 'clearOthers'
        if ($co -isnot [bool]) { Send-Json $ctx @{ ok = $false; error = 'clearOthers 必须是 true 或 false' } 400; return }
        $clear = [bool]$co
    }
    Stop-ProbeConflicts
    # 按当前设备表确认这个编号现在是哪台设备：外接 510K / 610M / 显示器不写，编号不存在也不写
    [void](Get-ProbeStatusText $true)
    [void](Update-DeviceBinding -Force)
    $probeDevs = @(Get-HardwareDeviceList (Get-ProbeStatusText $false) | ForEach-Object { $_ })
    $probeKey = "idx:${dev}:${light}"
    $probeVid = $null; $probePid = $null
    if ($probeDevs.Count -gt 0) {
        $hit = @($probeDevs | Where-Object { [int]$_.Index -eq [int]$dev })
        if ($hit.Count -eq 0) { Send-Json $ctx @{ ok = $false; error = "当前设备表里没有设备 #$dev，请刷新设备列表" } 400; return }
        if (Test-ExternalPeripheral $hit[0]) { Send-Json $ctx @{ ok = $false; error = "设备 #$dev 是外接外设（$($hit[0].Name)），本软件不对外接外设写灯" } 400; return }
        $probeVid = [int]$hit[0].Vid; $probePid = [int]$hit[0].Pid
        $probeKey = "${probeVid}:${probePid}:${light}"
    } elseif (-not $script:DeviceBindLocked) {
        Send-Json $ctx @{ ok = $false; error = '读不到设备列表，未写灯' } 503; return
    }
    $rgb = ConvertTo-Rgb $color
    $cliArgs = New-Object System.Collections.ArrayList
    if ($clear) {
        # 先熄灭本软件已知的全部灯，再熄灭之前探测点亮过的灯珠（含未知机型上本软件不认识的编号）
        $script:Frame = New-Frame
        [void](Send-Frame (New-Frame) -Force)
        $pc = Clear-ProbeLitLights $probeKey
        if (-not $pc.Ok) {
            Send-Json $ctx @{ ok = $false; error = "未能熄灭之前点亮的灯珠，本次没有点亮：$($pc.Error)"; dev = $dev; light = $light } 500
            return
        }
        $script:ActivePreset = $null
    }
    if ($clear -and [int]$dev -eq [int]$script:KbdDev) {
        # 键盘若处于硬件自带灯效，先切回逐键控制，单颗灯才会亮出来
        [void]$cliArgs.Insert(0, ('setglobal={0},0,1' -f [int]$dev))
    }
    [void]$cliArgs.Add("setone=$dev,$light,$([int]$rgb[0]),$([int]$rgb[1]),$([int]$rgb[2])")
    $r = Invoke-ProbeCli ([string[]]$cliArgs.ToArray())
    if ($r.ExitCode -eq 0) {
        if ([int]$rgb[0] -eq 0 -and [int]$rgb[1] -eq 0 -and [int]$rgb[2] -eq 0) { $script:ProbeLit.Remove($probeKey) }
        else { $script:ProbeLit[$probeKey] = @{ vid = $probeVid; pid = $probePid; light = [int]$light; index = [int]$dev } }
    }
    Add-EventLog ("适配探测：设备 #{0} 灯珠 {1} {2}" -f $dev, $light, $color)
    $res = [ordered]@{ ok = ($r.ExitCode -eq 0); dev = $dev; light = $light; color = $color; clearOthers = $clear; exitCode = $r.ExitCode; mode = $script:Mode }
    if ($r.ExitCode -ne 0) { $res.error = "灯控失败（退出码 $($r.ExitCode)），请检查设备连接和灯控程序" }
    Send-Json $ctx $res $(if ($r.ExitCode -eq 0) { 200 } else { 500 })
}

function Invoke-ProbeOff($ctx) {
    Stop-ProbeConflicts
    [void](Update-DeviceBinding -Force)
    $r = Send-Frame (New-Frame) -Force
    $code = [int]$r.ExitCode
    $pc = Clear-ProbeLitLights $null
    $script:Frame = New-Frame
    $errs = New-Object System.Collections.ArrayList
    if ($code -ne 0) { [void]$errs.Add("灯控失败（退出码 $code），请检查设备连接和灯控程序") }
    if ($script:WriteReport.unbound -gt 0) { [void]$errs.Add((@($script:WriteReport.reasons) -join '；')) }
    if (-not $pc.Ok -and $errs -notcontains $pc.Error) { [void]$errs.Add([string]$pc.Error) }
    $okAll = ($code -eq 0) -and $pc.Ok -and -not ($script:WriteReport.failed -and $script:WriteReport.unbound -gt 0)
    if ($okAll) { $script:ActivePreset = $null; Add-EventLog '适配探测：全部熄灭' }
    $res = [ordered]@{ ok = $okAll; mode = 'idle'; exitCode = $code; probeRemaining = [int]$pc.Remaining }
    if (-not $okAll) { $res.error = ($errs -join '；') }
    Send-Json $ctx $res $(if ($okAll) { 200 } else { 500 })
}

function Get-Status {
    [void](Update-DeviceBinding)
    try { return (Get-StatusCore) } catch { Write-StudioLog ("status trace: " + $_.ScriptStackTrace + " @ " + $_.InvocationInfo.Line.Trim()); throw }
}
function Get-StatusCore {
    if (-not $script:DeathRun -and $script:Mode -notin @('anim_scanner','anim_wave','skill_watcher','wow_beacon')) { Update-Gpu; Update-Sys }
    Update-Foreground
    return [ordered]@{
        ok = $true
        version = '1.1'
        app = 'YMCC'
        shortcutsKeyboardOnly = $true
        gameRhythms = $GameRhythms
        uptimeSeconds = [int]((Get-Date) - $script:StartedAt).TotalSeconds
        mode = $script:Mode
        modeTicks = $script:ModeTicks
        deathActive = [bool]$script:DeathRun
        deathLastPlay = $script:DeathLastPlay
        modeInfo = $script:ModeInfo
        activePreset = $script:ActivePreset
        gpuName = (Get-GpuModelName).name
        gpuFullName = (Get-GpuModelName).full
        pcManufacturer = (Get-PcInfo).manufacturer
        pcModel = (Get-PcInfo).model
        gpu = [ordered]@{ name = $script:Gpu.name; temp = $script:Gpu.temp; util = $script:Gpu.util; power = $script:Gpu.power; at = $script:Gpu.at; error = $script:Gpu.error }
        cpu = $script:Sys.cpu
        ram = $script:Sys.ram
        foreground = $script:Fg.process
        foregroundTitle = $script:Fg.title
        ambilight = $script:Ambi
        lastEvent = $script:LastEvent
        events = @($script:EventLog | Select-Object -Last 12)
        cli = $script:Cli
        gsi = [ordered]@{
            cs2 = [ordered]@{ count = $script:Gsi.cs2.count; lastAt = $script:Gsi.cs2.lastAt; lastEvents = @($script:Gsi.cs2.lastEvents) }
            dota2 = [ordered]@{ count = $script:Gsi.dota2.count; lastAt = $script:Gsi.dota2.lastAt; lastEvents = @($script:Gsi.dota2.lastEvents) }
        }
        frame = [ordered]@{
            head = (Get-FrameZoneHex $script:Frame 'head'); rear_bar = (Get-FrameZoneHex $script:Frame 'rear_bar'); touchpad = (Get-FrameZoneHex $script:Frame 'touchpad')
            power = (Get-FrameZoneHex $script:Frame 'power'); fans = (Get-FrameZoneHex $script:Frame 'fans')
            esc = (Get-FrameZoneHex $script:Frame 'esc'); qwer = (Get-FrameZoneHex $script:Frame 'qwer'); f_row = (Get-FrameZoneHex $script:Frame 'f_row')
            wasd = (Get-FrameZoneHex $script:Frame 'wasd'); keyboard_all = (Get-FrameZoneHex $script:Frame 'keyboard_all')
            kb_rest = (ConvertTo-Hex $script:Frame['1:46'])
            number_row = @(foreach ($l in $NumberRow) { ConvertTo-Hex $script:Frame["$($l[0]):$($l[1])"] })
            keys = (Get-KeyboardKeyMap)
        }
        skill = [ordered]@{ enabledSlots = @(Get-SkillSlots | Where-Object { [bool]$_.enabled }).Count; live = $script:SkillLive; wow = $script:WowLive }
        deviceProfile = $(try { (Get-DeviceProfile).active.name } catch { $null })
        device_profile = $script:DeviceProfileId
        device_label = [string]$script:HwProfile.label
        kbd_dev = $script:KbdDev
        has_chassis = $script:HasChassis
        has_touchpad = $script:HasTouchpad
        key_count = @($KbdLights).Count
        hardware = (Get-HardwareInfo)
        rainbow = (Get-RainbowState)
        requests = $script:Requests
        pid = $PID
    }
}

function Get-ZonesInfo {
    $list = @()
    foreach ($zn in $ZoneNames) {
        $list += [ordered]@{ name = $zn; leds = @($ZoneLights[$zn]).Count }
    }
    return [ordered]@{ model = $ZoneData.model; verified_visually = $ZoneData.verified_visually; total = @($AllLights).Count; zones = $list }
}

function Invoke-Simulate($body) {
    $game = [string](Get-Prop $body 'game')
    $ev = [string](Get-Prop $body 'event')
    $name = [string](Get-Prop $body 'name')
    if ($game -eq 'webhook' -or (-not $game -and $name)) {
        if (-not $name) { $name = $ev }
        $w = Get-Prop $script:Config.webhooks $name
        if ($null -eq $w) { throw "没有这个触发：$name" }
        return (Invoke-Fx (New-RuleFx "触发 · $(if ($w.label) { $w.label } else { $name })" $w 'simulate'))
    }
    if (@('cs2','dota2','lol') -notcontains $game) { throw "game 应为 cs2 / dota2 / lol / webhook" }
    $rule = Get-GameRule $game $ev
    if ($null -eq $rule) { throw "没有这条规则：$game.$ev" }
    $preview = Get-Prop $body 'preview'
    if ($null -ne $preview) {
        $errors = New-Object System.Collections.ArrayList
        Test-Rule $preview '模拟' $errors
        if ($errors.Count) { throw ($errors -join '；') }
        $rule = @{label=$rule.label; color=$preview.color; zones=@($preview.zones); flashes=$preview.flashes; holdMs=$preview.holdMs}
    }
    $gn = @{ cs2 = 'CS2'; dota2 = 'Dota 2'; lol = '英雄联盟' }[$game]
    return (Invoke-Fx (New-RuleFx "$gn · $(if ($rule.label) { $rule.label } else { $ev })（模拟）" $rule 'simulate' $ev))
}

function Invoke-Trigger($body) {
    $name = [string](Get-Prop $body 'name')
    if ($name) {
        $w = Get-Prop $script:Config.webhooks $name
        if ($null -eq $w) { throw "没有这个触发：$name" }
        return (Invoke-Fx (New-RuleFx "触发 · $(if ($w.label) { $w.label } else { $name })" $w 'trigger'))
    }
    $zonesMap = Get-Prop $body 'zones'
    if ($null -eq $zonesMap) { throw '需要 name 或 zones' }
    $zones = @(); $color = $null
    if ($zonesMap -is [string] -or $zonesMap -is [array]) { $zones = @($zonesMap | ForEach-Object { [string]$_ }); $color = [string](Get-Prop $body 'color') }
    else {
        $zones = @(Get-PropNames $zonesMap)
        if ($zones.Count -gt 0) { $color = [string](Get-Prop $zonesMap $zones[0]) }
    }
    if (-not $color) { $color = '#FFFFFF' }
    $flashes = Get-Prop $body 'flashes'; if ($null -eq $flashes) { $flashes = 1 }
    $hold = Get-Prop $body 'holdMs'; if ($null -eq $hold) { $hold = 300 }
    $rule = [pscustomobject]@{ zones = $zones; color = $color; flashes = $flashes; holdMs = $hold }
    $errs = New-Object System.Collections.ArrayList
    Test-Rule $rule '自定义触发' $errs
    if ($errs.Count -gt 0) { throw ($errs -join '；') }
    return (Invoke-Fx (New-RuleFx '自定义触发' $rule 'trigger'))
}

function Invoke-Paint($body) {
    $out = [ordered]@{ ok = $true }
    $del = [string](Get-Prop $body 'deletePreset')
    if ($del) {
        if (-not (Get-Prop $script:Config.presets $del)) { throw "没有这个预设：$del" }
        $script:Config.presets.PSObject.Properties.Remove($del)
        if ($script:ActivePreset -eq $del) { $script:ActivePreset = $null }
        Save-Config $script:Config
        $out.deleted = $del
    }
    $zones = Get-Prop $body 'zones'
    $preset = [string](Get-Prop $body 'preset')
    $save = [string](Get-Prop $body 'savePreset')
    $map = $null
    if ($preset) {
        $map = Get-PresetMap $preset
        if ($null -eq $map) { throw "没有这个预设：$preset" }
    } elseif ($null -ne $zones) { $map = $zones }
    if ($save) {
        $src = $map
        if ($null -eq $src) { throw '保存预设需要 zones 或 preset' }
        $errs = New-Object System.Collections.ArrayList
        Test-ZoneMap $src "预设[$save]" $errs
        if ($errs.Count -gt 0) { throw ($errs -join '；') }
        $obj = [pscustomobject]@{ builtin = $false; zones = $src }
        if (Get-Prop $script:Config.presets $save) { $script:Config.presets.$save = $obj } else { $script:Config.presets | Add-Member -NotePropertyName $save -NotePropertyValue $obj }
        Save-Config $script:Config
        $out.saved = $save
    }
    $apply = Get-Prop $body 'apply'
    if ($null -ne $map -and -not ($apply -eq $false)) {
        $errs = New-Object System.Collections.ArrayList
        Test-ZoneMap $map '涂色' $errs
        if ($errs.Count -gt 0) { throw ($errs -join '；') }
        $base = Get-Prop $body 'base'
        $f = if ($base) { $x = New-Frame; Set-FrameZone $x 'all' (ConvertTo-Rgb ([string]$base)); $x } elseif ($preset) { New-Frame } else { Copy-Frame $script:Frame }
        Apply-ZoneMap $map $f
        if ($script:DeathRun) { Stop-DeathCurtain }
        if ($script:Mode -ne 'idle') { Start-Mode 'idle' $null }
        $r = Send-Frame $f -Force:([bool](Get-Prop $body 'force'))
        if ($r.ExitCode -eq 0) {
            if ($preset) { $script:ActivePreset = $preset }
            elseif (-not $save) { $script:ActivePreset = $null }
        }
        $out.exitCode = $r.ExitCode; $out.lights = $r.Count; $out.ms = $r.Ms
        Add-EventLog ("涂色 " + $(if ($preset) { "预设 $preset" } else { (@(Get-PropNames $map) -join ',') }) + " exit=$($r.ExitCode)")
    }
    $out.activePreset = $script:ActivePreset
    $out.presets = @(Get-PropNames $script:Config.presets)
    return $out
}

function Save-ConfigChecked($body, $ctx) {
    $errs = Test-Config $body
    if ($errs.Count -gt 0) { Send-Json $ctx @{ ok = $false; errors = @($errs) } 400; return }
    foreach ($keep in @('skill_slots','wow_beacon','keyboard_presets','hp_bar')) {
        if ($null -eq (Get-Prop $body $keep) -and $null -ne (Get-Prop $script:Config $keep)) { $body | Add-Member -NotePropertyName $keep -NotePropertyValue (Get-Prop $script:Config $keep) -Force }
    }
    Save-Config $body
    Write-StudioLog '[配置] 已保存 custom_config.json（旧版备份为 custom_config.backup.json）'
    Send-Json $ctx @{ ok = $true; backup = (Split-Path $BackupFile -Leaf) }
}

# ---------------- 本地语音口令 / 外部助手指令接口 ----------------
# 只接受预先列出的口令，匹配结果只会调用本文件内已有的灯效函数；
# 不拼接、不执行任何系统命令，也不能退出程序、保存配置、导入快捷键或取屏幕坐标。
$VoiceMaxLength = 200
$VoiceStripChars = @(' ', "`t", "`r", "`n", [string][char]0x3000, [string][char]0x00A0, '。', '！', '？', '，', '、', '.', ',', '!', '?', ';', '；', ':', '：', '"', "'", '“', '”', '‘', '’', '「', '」')
$VoicePrefixes = @('请帮我', '麻烦帮我', '麻烦你', '请你', '帮我', '帮忙', '麻烦', '请', '给我', '我想要', '我想', '我要',
    '把灯光', '把灯效', '把键盘灯', '把键盘', '把灯', '灯光', '灯效', '键盘灯',
    '切换到', '切换成', '切换为', '切换', '切到', '切成', '调到', '调成', '调为', '换成', '换到', '换为', '换个', '变成', '改成', '改为',
    '打开', '开启', '启用', '启动', '进入', '使用', '显示', '来个', '来一个', 'please', 'switchto', 'changeto', 'turnon', 'setto', 'set')
$VoiceSuffixes = @('谢谢', '好吗', '可以吗', '一下', '吧', '模式', '灯效', '灯光', '的灯', 'please')
$VoiceRules = @(
    @{ id = 'status'; kind = 'status'; label = '查看当前状态'; phrases = @('状态', '当前状态', '现在状态', '当前什么状态', '什么状态', '当前灯效', '当前模式', '现在什么模式', 'status', 'currentstatus') }
    @{ id = 'off'; kind = 'off'; label = '全部熄灭'; phrases = @('关灯', '熄灯', '关闭灯效', '关闭灯光', '关掉灯', '关掉灯光', '全部熄灭', '灯光关掉', '灯关掉', '关掉', 'lightsoff', 'turnoffthelights', 'turnofflights', 'off') }
    @{ id = 'jianying_pr'; kind = 'shortcut'; label = '剪映专业版 · Premiere Pro 预设'; phrases = @('剪映pr', '剪映premiere', '剪映pr预设', '剪映premiere预设', 'jianyingpr') }
    @{ id = 'jianying_fcpx'; kind = 'shortcut'; label = '剪映专业版'; phrases = @('剪映', '剪映专业版', '剪映快捷键', '剪映fcpx', 'jianying', 'capcut') }
    @{ id = 'premiere'; kind = 'shortcut'; label = 'Premiere'; phrases = @('premiere', 'premierepro', 'pr快捷键', 'pr灯效', 'pr') }
    @{ id = 'photoshop'; kind = 'shortcut'; label = 'Photoshop'; phrases = @('photoshop', 'ps快捷键', 'ps灯效', 'ps') }
    @{ id = 'excel'; kind = 'shortcut'; label = 'Excel'; phrases = @('excel', '表格', '表格快捷键', 'excel快捷键') }
    @{ id = 'browser'; kind = 'shortcut'; label = '浏览器（Chrome / Edge）'; phrases = @('浏览器', '浏览器快捷键', 'chrome', 'edge') }
    @{ id = 'lol_wasd'; kind = 'shortcut'; label = '英雄联盟 · 2026 WASD'; phrases = @('英雄联盟wasd', 'lolwasd', '新版英雄联盟', 'wasd', '英雄联盟2026', '2026英雄联盟') }
    @{ id = 'lol_classic'; kind = 'shortcut'; label = '英雄联盟 · 经典 QWER'; phrases = @('英雄联盟快捷键', 'lol快捷键', 'qwer', '经典英雄联盟', 'lolclassic') }
    @{ id = 'lol_live'; kind = 'mode'; mode = 'lol_live'; label = '英雄联盟联动'; phrases = @('英雄联盟联动', 'lol联动', '英雄联盟实况', '游戏联动', '英雄联盟模式', '英雄联盟', 'lol', 'leagueoflegends', 'lollive') }
    @{ id = 'app_auto'; kind = 'mode'; mode = 'app_auto'; label = '跟随前台软件'; phrases = @('跟随前台', '自动切换', '跟随软件', '自动跟随', '跟随前台软件', 'appauto') }
    @{ id = 'ambilight'; kind = 'mode'; mode = 'ambilight'; label = '屏幕取色氛围灯'; phrases = @('屏幕取色', '氛围灯', '环境光', '屏幕同步', 'ambilight') }
    @{ id = 'anim_scanner'; kind = 'mode'; mode = 'anim_scanner'; label = '扫描灯效'; phrases = @('扫描', '雷达', '激光扫描', '扫描灯效', 'scanner') }
    @{ id = 'anim_wave'; kind = 'mode'; mode = 'anim_wave'; label = '彩虹波浪'; phrases = @('彩虹', '波浪', '彩虹波浪', '流光', 'wave', 'rainbow') }
    @{ id = 'hardware_bar'; kind = 'mode'; mode = 'hardware_bar'; label = '硬件监控条'; phrases = @('硬件监控', '性能条', '温度条', '负载条', 'hardware') }
    @{ id = 'idle'; kind = 'mode'; mode = 'idle'; label = '停止后台模式'; phrases = @('停止模式', '待机', '停止动画', '暂停模式', 'idle', 'stopmode') }
    @{ id = 'color_alien_blue'; kind = 'color'; hex = '#00D4FF'; label = '外星蓝'; phrases = @('外星蓝', '冰蓝', '青蓝', '冰蓝色', 'alienblue', 'iceblue') }
    @{ id = 'color_blue'; kind = 'color'; hex = '#0066FF'; label = '蓝色'; phrases = @('蓝色', '深蓝', 'blue') }
    @{ id = 'color_white'; kind = 'color'; hex = '#FFFFFF'; label = '纯白'; phrases = @('纯白', '白色', '照明', 'white') }
    @{ id = 'color_warm_white'; kind = 'color'; hex = '#FFE4B5'; label = '暖白'; phrases = @('暖白', '暖光', '暖白色', 'warmwhite') }
    @{ id = 'color_red'; kind = 'color'; hex = '#FF1A1A'; label = '红色'; phrases = @('红色', '战斗红', 'red') }
    @{ id = 'color_green'; kind = 'color'; hex = '#00FF66'; label = '绿色'; phrases = @('绿色', '翡翠绿', 'green') }
    @{ id = 'color_purple'; kind = 'color'; hex = '#9933FF'; label = '紫色'; phrases = @('紫色', '暗紫', 'purple') }
    @{ id = 'color_pink'; kind = 'color'; hex = '#FF2E93'; label = '粉色'; phrases = @('粉色', '赛博粉', 'pink') }
    @{ id = 'color_orange'; kind = 'color'; hex = '#FF6A00'; label = '橙色'; phrases = @('橙色', '琥珀橙', 'orange') }
    @{ id = 'color_yellow'; kind = 'color'; hex = '#FFD000'; label = '黄色'; phrases = @('黄色', '金色', 'yellow', 'gold') }
)
$VoiceExamples = @('切到剪映', '剪映PR', '开启英雄联盟联动', '帮我换成冰蓝色', '彩虹波浪', '当前什么状态', '关灯')

function Test-VoiceLocalRequest($req) {
    # Host 只允许本机地址，防止外部域名解析到 127.0.0.1 后借用浏览器访问（DNS 重绑定）
    $h = ([string]$req.Headers['Host']).Trim().ToLowerInvariant()
    $hosts = @("127.0.0.1:$Port", "localhost:$Port")
    $hosts += @('127.0.0.1', 'localhost')   # 端口省略时的写法
    if ($hosts -notcontains $h) { return '只接受来自本机 127.0.0.1 或 localhost 的请求' }
    # 带 Origin 的浏览器请求只允许本页面自己发出；本机脚本和命令行工具通常不带 Origin
    $o = ([string]$req.Headers['Origin']).Trim()
    if ($o) {
        $okOrigin = $false
        foreach ($x in @("http://127.0.0.1:$Port", "http://localhost:$Port")) { if ($o.Equals($x, [StringComparison]::OrdinalIgnoreCase)) { $okOrigin = $true } }
        if (-not $okOrigin) { return '不允许其他网页调用本地指令接口' }
    }
    return $null
}

function ConvertTo-VoiceKey([string]$s) {
    if ($null -eq $s) { return '' }
    $t = $s.ToLowerInvariant()
    foreach ($c in $VoiceStripChars) { $t = $t.Replace([string]$c, '') }
    return $t
}

function Get-VoiceShortcutApps {
    if ($null -eq $script:ShortcutDoc) { Read-ShortcutDoc }
    $apps = @()
    if ($null -ne $script:ShortcutDoc) { $apps = @(Get-Prop $script:ShortcutDoc 'apps' | Where-Object { $_ }) }
    return ,$apps
}

function Get-VoiceRules {
    # 固定口令表 + shortcut_profiles.json 里当前软件的 id / 名称（导入自定义软件后也能按名称呼叫）
    $rules = New-Object System.Collections.ArrayList
    foreach ($r in $VoiceRules) { [void]$rules.Add($r) }
    foreach ($ap in (Get-VoiceShortcutApps)) {
        $id = [string](Get-Prop $ap 'id')
        if (-not $id) { continue }
        $known = $false
        foreach ($r in $VoiceRules) { if ($r.kind -eq 'shortcut' -and $r.id -eq $id) { $known = $true } }
        if ($known) { continue }
        $name = [string](Get-Prop $ap 'name'); if (-not $name) { $name = $id }
        $ph = @(@((ConvertTo-VoiceKey $id), (ConvertTo-VoiceKey $name)) | Where-Object { $_ -and $_.Length -ge 2 } | Select-Object -Unique)
        if ($ph.Count -eq 0) { continue }
        [void]$rules.Add(@{ id = $id; kind = 'shortcut'; label = $name; phrases = $ph })
    }
    return ,$rules
}

function Test-VoiceNegation([string]$text) {
    # 否定说法不执行任何灯效，避免「不要关灯」被当成「关灯」
    if ($null -eq $text) { return $false }
    $raw = $text.ToLowerInvariant()
    $key = ConvertTo-VoiceKey $text
    foreach ($w in @('不要', '不用', '不想', '不关', '不开', '不换', '不切', '不需要', '取消', '别')) {
        if ($key.Contains($w)) { return $true }
    }
    if ($raw -match "(^|[^a-z])(don't|don’t|dont|do\s+not|not|never)([^a-z]|$)") { return $true }
    return $false
}

function Find-VoiceRule([string]$text) {
    $rules = Get-VoiceRules
    $key = ConvertTo-VoiceKey $text
    if (-not $key) { return $null }
    if (Test-VoiceNegation $text) { return $null }
    # 候选：原样，以及去掉礼貌用语、动词前缀和语气后缀之后的形式
    $cands = New-Object System.Collections.ArrayList
    [void]$cands.Add($key)
    $core = $key
    for ($round = 0; $round -lt 8; $round++) {
        $changed = $false
        foreach ($p in $VoicePrefixes) {
            if ($core.Length -gt $p.Length -and $core.StartsWith($p, [StringComparison]::Ordinal)) { $core = $core.Substring($p.Length); $changed = $true; break }
        }
        foreach ($s in $VoiceSuffixes) {
            if ($core.Length -gt $s.Length -and $core.EndsWith($s, [StringComparison]::Ordinal)) { $core = $core.Substring(0, $core.Length - $s.Length); $changed = $true; break }
        }
        if (-not $changed) { break }
    }
    if ($core -ne $key) { [void]$cands.Add($core) }
    foreach ($cand in $cands) {
        foreach ($r in $rules) {
            foreach ($ph in $r.phrases) {
                if ($cand.Equals((ConvertTo-VoiceKey $ph), [StringComparison]::Ordinal)) { return $r }
            }
        }
    }
    # 仍然没有完全一致时，只接受包含关系；短口令（pr / ps / lol / off 等，少于 3 个字符）必须完全一致。
    # 同样长度却指向不同动作时视为有歧义，不执行。
    foreach ($cand in $cands) {
        $best = $null; $bestLen = 0; $tie = $false
        foreach ($r in $rules) {
            foreach ($ph in $r.phrases) {
                $k = ConvertTo-VoiceKey $ph
                if ($k.Length -lt 3) { continue }
                if ($cand.Contains($k)) {
                    if ($k.Length -gt $bestLen) { $best = $r; $bestLen = $k.Length; $tie = $false }
                    elseif ($k.Length -eq $bestLen -and $null -ne $best -and $best.id -ne $r.id) { $tie = $true }
                }
            }
        }
        if ($null -ne $best -and -not $tie) { return $best }
    }
    return $null
}

function Get-VoiceCatalog {
    $commands = @(foreach ($r in (Get-VoiceRules)) {
        $item = [ordered]@{ id = $r.id; kind = $r.kind; label = $r.label; phrases = @($r.phrases) }
        if ($r.kind -eq 'shortcut') {
            $app = Get-ShortcutApp $r.id
            $item.available = ($null -ne $app)
            if ($null -ne $app -and (Get-Prop $app 'name')) { $item.label = [string](Get-Prop $app 'name') }
        }
        if ($r.kind -eq 'mode') { $item.mode = $r.mode }
        if ($r.kind -eq 'color') { $item.color = $r.hex }
        $item
    })
    $apps = @(foreach ($ap in (Get-VoiceShortcutApps)) { [ordered]@{ id = [string](Get-Prop $ap 'id'); name = [string](Get-Prop $ap 'name') } })
    return [ordered]@{
        ok = $true
        name = '本地语音与外部助手控制接口'
        usage = [ordered]@{
            list = 'GET /api/voice'
            command = 'POST /api/voice'
            contentType = 'application/json'
            body = [ordered]@{ text = '切到剪映' }
            fallbackField = 'command（没有 text 时使用）'
            maxLength = $VoiceMaxLength
        }
        examples = $VoiceExamples
        commands = $commands
        shortcutApps = $apps
        security = @(
            "只监听本机 127.0.0.1:$Port，局域网和外部网络无法访问",
            'Host 必须是本机地址，否则返回 403',
            '带 Origin 的请求只接受本页面自身来源，否则返回 403',
            'POST 必须使用 Content-Type: application/json，否则返回 415',
            "口令必须是 1 到 $VoiceMaxLength 个字符的文字，否则返回 400",
            '只执行上表列出的灯效口令，不执行任何系统命令，也不能退出程序、保存配置或导入文件'
        )
        powershell = "Invoke-RestMethod -Method Post -Uri http://127.0.0.1:$Port/api/voice -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes('{""text"":""切到剪映""}'))"
        curl = "curl -X POST http://127.0.0.1:$Port/api/voice -H ""Content-Type: application/json"" --data-binary ""{""text"":""切到剪映""}"""
    }
}

function Invoke-VoiceCommand($ctx, [string]$bodyText, [int]$failsBefore) {
    $ct = [string]$ctx.Request.ContentType
    if ($ct.IndexOf('application/json', [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        Send-Json $ctx @{ ok = $false; error = 'Content-Type 必须是 application/json' } 415; return
    }
    $body = $null
    try { $body = ConvertFrom-Body $bodyText } catch { Send-Json $ctx @{ ok = $false; error = '请求内容不是有效的 JSON' } 400; return }
    if ($null -eq $body -or $body -is [string] -or $body -is [System.Array] -or $body -is [ValueType]) {
        Send-Json $ctx @{ ok = $false; error = '请求内容应为 JSON 对象，例如 {"text":"切到剪映"}' } 400; return
    }
    $names = @(Get-PropNames $body)
    $raw = $null
    if ($names -contains 'text') { $raw = Get-Prop $body 'text' } elseif ($names -contains 'command') { $raw = Get-Prop $body 'command' }
    if ($raw -isnot [string]) { Send-Json $ctx @{ ok = $false; error = '缺少文字口令 text' } 400; return }
    $text = $raw.Trim()
    if (-not $text) { Send-Json $ctx @{ ok = $false; error = '口令为空' } 400; return }
    if ($text.Length -gt $VoiceMaxLength) { Send-Json $ctx @{ ok = $false; error = "口令过长，最多 $VoiceMaxLength 个字符" } 400; return }

    if (Test-VoiceNegation $text) {
        Send-Json $ctx ([ordered]@{ ok = $false; error = "检测到否定词，已忽略该口令：$text"; text = $text; negated = $true; hint = '可先 GET /api/voice 查看支持的口令清单'; examples = $VoiceExamples }) 400
        return
    }
    $rule = Find-VoiceRule $text
    if ($null -eq $rule -or ($rule.kind -eq 'shortcut' -and $null -eq (Get-ShortcutApp $rule.id))) {
        $msg = if ($null -eq $rule) { "未识别的口令：$text" } else { "未识别的口令：$text（快捷键文件里没有 $($rule.id)）" }
        Send-Json $ctx ([ordered]@{ ok = $false; error = $msg; text = $text; hint = '可先 GET /api/voice 查看支持的口令清单'; examples = $VoiceExamples }) 400
        return
    }
    $out = [ordered]@{ ok = $true; matched = $rule.id; label = $rule.label; text = $text }
    switch ($rule.kind) {
        'status' {
            $out.status = Get-Status
        }
        'off' {
            if ($script:DeathRun) { Stop-DeathCurtain }
            Start-Mode 'idle' $null
            if ($script:RainbowStarted) {
                # 全部熄灭：结束所有正在播放的分区彩虹，再整机写成黑色
                $rbOff = [ordered]@{}
                foreach ($n in $script:RainbowZoneOrder) { $rbOff[$n] = $false }
                $null = Stop-RainbowZonesForOff $rbOff
            }
            $r = Send-Frame (New-Frame) -Force
            $pc = Clear-ProbeLitLights $null
            $okOff = ($r.ExitCode -eq 0) -and $pc.Ok
            if ($okOff) { $script:ActivePreset = $null; Add-EventLog '全部熄灭（语音口令）' }
            else { Add-EventLog "熄灯失败 exit=$($r.ExitCode) $($pc.Error)" }
            $out.ok = $okOff; $out.mode = 'idle'; $out.exitCode = $r.ExitCode; $out.lights = $r.Count
            if (-not $pc.Ok) { $out.error = [string]$pc.Error }
        }
        'shortcut' {
            $app = Get-ShortcutApp $rule.id
            $out.label = [string](Get-Prop $app 'name')
            $res = Invoke-Shortcuts @{ action = 'apply'; id = $rule.id }
            $out.mode = $script:Mode; $out.currentApp = $res.currentApp
        }
        'mode' {
            Start-Mode $rule.mode $null
            if ($rule.mode -ne 'idle') { Step-Mode; Test-TargetsAvailable }
            if ($rule.mode -eq 'idle') { Add-EventLog '停止后台模式（语音口令）' }
            $out.mode = $script:Mode; $out.modeInfo = $script:ModeInfo
        }
        'color' {
            $res = Invoke-Paint @{ zones = @{ all = $rule.hex } }
            $out.color = $rule.hex; $out.mode = $script:Mode; $out.exitCode = $res.exitCode; $out.lights = $res.lights
        }
    }
    Add-EventLog "语音口令：$($out.label)"
    Send-LightResponse $ctx $out $failsBefore
}

# ---------------- 彩虹波动（原版）：按分区播放，一次性发送 ----------------
# 按 AWCC 自己的写法，让 A51 内置键盘（0D62:2BBC）和机身灯控制器（AW-ELC 187C:0551）运行原版「彩虹波动」。
# 五个分区各自开关：键盘、触摸板（31-40）、后边灯条（0-26）、外星人头 logo（28）、风扇灯（29/30）。速度三档共用。
# 机身报文的编码与 2026-12-25 在 A51 上实测过的 YMCC-RainbowWave-Zones.ps1 完全一致：
#   触摸板是唯一打开的机身分区时用动画 22「Rainbow Wave Touchpad」；其它情况用动画 16「Rainbow Wave」，只保留打开分区的灯。
#   2026-12-25 12:14 只发触摸板：触摸板正常流动，后边灯条、logo、风扇灯保持原来的蓝色（没列出的分区保持原样）。
#   2026-12-25 12:55 触摸板 + 后边灯条 + logo + 风扇灯：用户确认「可以了以假乱真」。
# 因此机身每次只上传：要改的分区 + 仍在播放彩虹的机身分区（按原样重新写入，会从头开始）。没列出的分区不动。
# 电源键灯 27 永远不包含。不发保存类命令（键盘 cc 84、cc 73；机身 03 21 子命令 02）。
$script:RainbowZoneOrder = @('keyboard', 'touchpad', 'rear', 'alienhead', 'fans')
$script:RainbowChassisZones = @('touchpad', 'rear', 'alienhead', 'fans')
$script:RainbowZoneLabels = @{ keyboard = '键盘'; touchpad = '触摸板'; rear = '后边灯条'; alienhead = '外星人头 logo'; fans = '风扇灯' }
$script:RainbowZoneLights = @{
    touchpad = @(31,32,33,34,35,36,37,38,39,40); rear = @(0..26); alienhead = @(28); fans = @(29,30)
}
$script:RainbowOn = [ordered]@{ keyboard = $false; touchpad = $false; rear = $false; alienhead = $false; fans = $false }
$script:RainbowStarted = $false      # 任一分区正在播放 YMCC 发出的彩虹波动时为 $true
$script:RainbowSpeed = $null         # 正在播放的分区所用的速度
$script:RainbowSpeedChoice = 'medium' # 页面最近选择的速度
$script:RainbowSentAt = $null
$script:RainbowSpeedBytes = [ordered]@{
    fast   = @{ Byte3 = 0x02; Byte16 = 0x02; Label = '快'; Cycle = 1000 }
    medium = @{ Byte3 = 0x05; Byte16 = 0x05; Label = '中'; Cycle = 3000 }
    slow   = @{ Byte3 = 0x09; Byte16 = 0x06; Label = '慢'; Cycle = 5000 }
}
$script:RainbowDefaultSpeed = 'medium'
$script:RainbowModeNames = @{ shortcuts = '快捷键'; hardware_bar = '硬件灯条'; ambilight = '屏幕氛围灯'; anim_scanner = '后部流光扫描'; anim_wave = '极光波浪'; timer = '自定义倒计时'; app_auto = '程序自动切灯'; lol_live = '英雄联盟对局'; skill_watcher = '技能冷却联动'; wow_beacon = '技能冷却联动'; custom_keys = '单键自定义' }

function ConvertTo-RainbowHex([byte[]]$b) { return (($b | ForEach-Object { $_.ToString('x2') }) -join ' ') }

function New-RainbowReport([byte[]]$head) {
    $b = New-Object byte[] 64
    [Array]::Copy($head, $b, $head.Length)
    return ,$b
}

function Get-RainbowReports([string]$speed) {
    $s = $script:RainbowSpeedBytes[$speed]
    $eff = New-Object byte[] 17
    $eff[0] = 0xCC; $eff[1] = 0x80; $eff[2] = 0x03
    $eff[3] = [byte]$s.Byte3
    $eff[4] = 0x00; $eff[5] = 0x00
    $eff[6] = 0x01   # 方向：AWCC 原版，从右往左
    $eff[7] = 0x01; $eff[8] = 0x01
    $eff[9] = 0x01   # 彩虹波动
    $eff[10] = 0xFF; $eff[11] = 0x00; $eff[12] = 0x00
    $eff[13] = 0xFF; $eff[14] = 0x00; $eff[15] = 0x00
    $eff[16] = [byte]$s.Byte16
    return ,@(
        (New-RainbowReport ([byte[]](0xCC, 0x94))),
        (New-RainbowReport ([byte[]](0xCC, 0x93))),
        (New-RainbowReport $eff),
        (New-RainbowReport ([byte[]](0xCC, 0x8B, 0x01, 0xFF)))
    )
}

# ---------- 机身动画数据（元数据 0x1303_Upsell，与 YMCC-RainbowWave-Zones.ps1 相同） ----------
$script:RainbowAnim16 = @(
    @{ Leds = @(0,1,2,31,30);    Colors = @('F01000','D03000','B05000','90A000','30D000','00F010','00D050','009090','3030F0','5000D0','900050','A01008') },
    @{ Leds = @(3,4,32);         Colors = @('D03000','B05000','90A000','30D000','00F010','00D050','009090','3030F0','5000D0','900050','A01008','F01000') },
    @{ Leds = @(5,6,33);         Colors = @('B05000','90A000','30D000','00F010','00D050','009090','3030F0','5000D0','900050','A01008','F01000','D03000') },
    @{ Leds = @(7,8);            Colors = @('90A000','30D000','00F010','00D050','009090','3030F0','5000D0','900050','A01008','F01000','D03000','B05000') },
    @{ Leds = @(9,10,34);        Colors = @('30D000','00F010','00D050','009090','3030F0','5000D0','900050','A01008','F01000','D03000','B05000','90A000') },
    @{ Leds = @(11,12,35);       Colors = @('00F010','00D050','009090','3030F0','5000D0','900050','A01008','F01000','D03000','B05000','90A000','30D000') },
    @{ Leds = @(13,14,15,36,28); Colors = @('00D050','009090','3030F0','5000D0','900050','A01008','F01000','D03000','B05000','90A000','30D000','00F010') },
    @{ Leds = @(16,17,37);       Colors = @('009090','3030F0','5000D0','900050','A01008','F01000','D03000','B05000','90A000','30D000','00F010','00D050') },
    @{ Leds = @(18,19);          Colors = @('3030F0','5000D0','900050','A01008','F01000','D03000','B05000','90A000','30D000','00F010','00D050','009090') },
    @{ Leds = @(20,21,38);       Colors = @('5000D0','900050','A01008','F01000','D03000','B05000','90A000','30D000','00F010','00D050','009090','3030F0') },
    @{ Leds = @(22,23,39);       Colors = @('900050','A01008','F01000','D03000','B05000','90A000','30D000','00F010','00D050','009090','3030F0','5000D0') },
    @{ Leds = @(24,25,26,40,29); Colors = @('A01008','F01000','D03000','B05000','90A000','30D000','00F010','00D050','009090','3030F0','5000D0','900050') }
)
$script:RainbowAnim22 = @(
    @{ Leds = @(31); Colors = @('F01000','D03000','B05000','30D000','00F010','00D050','009090','5000D0','900050','A01008') },
    @{ Leds = @(32); Colors = @('D03000','B05000','30D000','00F010','00D050','009090','5000D0','900050','A01008','F01000') },
    @{ Leds = @(33); Colors = @('B05000','30D000','00F010','00D050','009090','5000D0','900050','A01008','F01000','D03000') },
    @{ Leds = @(34); Colors = @('30D000','00F010','00D050','009090','5000D0','900050','A01008','F01000','D03000','B05000') },
    @{ Leds = @(35); Colors = @('00F010','00D050','009090','5000D0','900050','A01008','F01000','D03000','B05000','30D000') },
    @{ Leds = @(36); Colors = @('00D050','009090','5000D0','900050','A01008','F01000','D03000','B05000','30D000','00F010') },
    @{ Leds = @(37); Colors = @('009090','5000D0','900050','A01008','F01000','D03000','B05000','30D000','00F010','00D050') },
    @{ Leds = @(38); Colors = @('5000D0','900050','A01008','F01000','D03000','B05000','30D000','00F010','00D050','009090') },
    @{ Leds = @(39); Colors = @('900050','A01008','F01000','D03000','B05000','30D000','00F010','00D050','009090','5000D0') },
    @{ Leds = @(40); Colors = @('A01008','F01000','D03000','B05000','30D000','00F010','00D050','009090','5000D0','900050') }
)

function New-RainbowElcReport { $b = New-Object byte[] 34; $b[1] = 0x03; return ,$b }

# 生成机身一次上传的报文。
#   $RainbowZones：要播放彩虹的机身分区（决定动画 22 还是 16，以及保留哪些灯）
#   $Speed：彩虹速度
#   $Static：静态分组列表，每项 @{ Leds = @(灯号); Rgb = @(r,g,b) }，用于把关掉或被改色的分区写成静态颜色
# 返回 @{ Upload = 报文列表（不含结束并播放）; Play = 结束并播放; Anim; FrameMs }
function Get-RainbowChassisReports([string[]]$RainbowZones, [string]$Speed, $Static) {
    $rz = @($script:RainbowChassisZones | Where-Object { $RainbowZones -contains $_ })
    $upload = New-Object System.Collections.Generic.List[byte[]]
    $animUsed = ''
    $frameMs = 0
    $groupsUsed = @()
    if ($rz.Count -gt 0) {
        $allowed = New-Object System.Collections.Generic.List[int]
        foreach ($z in $rz) { foreach ($l in $script:RainbowZoneLights[$z]) { $allowed.Add([int]$l) } }
        if ($rz.Count -eq 1 -and $rz[0] -eq 'touchpad') {
            $animUsed = '22 Rainbow Wave Touchpad'
            $src = $script:RainbowAnim22
        } else {
            $animUsed = '16 Rainbow Wave'
            $src = $script:RainbowAnim16
        }
        $cycle = [int]$script:RainbowSpeedBytes[$Speed].Cycle
        $baseMs = 285 * @($src[0].Colors).Count
        $frameMs = [int][Math]::Truncate(285.0 * $cycle / $baseMs)
        foreach ($s in $src) {
            $keep = @(@($s.Leds) | Where-Object { $allowed.Contains([int]$_) })
            if ($keep.Count -eq 0) { continue }
            $groupsUsed += ,@{ Leds = $keep; Colors = @($s.Colors) }
        }
    }
    $b = New-RainbowElcReport; $b[2] = 0x21; $b[3] = 0x00; $b[4] = 0x01; $b[5] = 0xFF; $b[6] = 0xFF; $upload.Add($b)
    foreach ($g in $groupsUsed) {
        $leds = @($g.Leds)
        if ($leds.Count -gt 28) { throw '一组灯超过 28 个，需要分包，本程序不处理' }
        $b = New-RainbowElcReport; $b[2] = 0x23; $b[3] = 0x01; $b[4] = 0x00; $b[5] = [byte]$leds.Count
        for ($k = 0; $k -lt $leds.Count; $k++) { $b[6 + $k] = [byte]$leds[$k] }
        $upload.Add($b)
        $cols = @($g.Colors)
        for ($k = 0; $k -lt $cols.Count; $k += 3) {
            $b = New-RainbowElcReport; $b[2] = 0x24
            for ($j = 0; $j -lt 3 -and ($k + $j) -lt $cols.Count; $j++) {
                $p = 3 + 8 * $j
                $c = $cols[$k + $j]
                $b[$p] = 0x02
                $b[$p + 1] = [byte](($frameMs -shr 8) -band 0xFF)
                $b[$p + 2] = [byte]($frameMs -band 0xFF)
                $b[$p + 3] = 0x00; $b[$p + 4] = 0x0A
                $b[$p + 5] = [Convert]::ToByte($c.Substring(0, 2), 16)
                $b[$p + 6] = [Convert]::ToByte($c.Substring(2, 2), 16)
                $b[$p + 7] = [Convert]::ToByte($c.Substring(4, 2), 16)
            }
            $upload.Add($b)
        }
    }
    foreach ($g in @($Static)) {
        if ($null -eq $g) { continue }
        $leds = @(@($g.Leds) | Where-Object { [int]$_ -ne 27 })
        if ($leds.Count -eq 0) { continue }
        if ($leds.Count -gt 28) { throw '一组灯超过 28 个，需要分包，本程序不处理' }
        $b = New-RainbowElcReport; $b[2] = 0x23; $b[3] = 0x01; $b[4] = 0x00; $b[5] = [byte]$leds.Count
        for ($k = 0; $k -lt $leds.Count; $k++) { $b[6 + $k] = [byte]$leds[$k] }
        $upload.Add($b)
        # 静态颜色记录：模式 00，时长 07 d0（2000 ms），速度 fa，然后 R G B
        $b = New-RainbowElcReport; $b[2] = 0x24
        $b[3] = 0x00; $b[4] = 0x07; $b[5] = 0xD0; $b[6] = 0x00; $b[7] = 0xFA
        $b[8] = [byte][int]$g.Rgb[0]; $b[9] = [byte][int]$g.Rgb[1]; $b[10] = [byte][int]$g.Rgb[2]
        $upload.Add($b)
    }
    $play = New-RainbowElcReport; $play[2] = 0x21; $play[3] = 0x00; $play[4] = 0x03; $play[5] = 0xFF; $play[6] = 0xFF
    return @{ Upload = $upload; Play = $play; Anim = $animUsed; FrameMs = $frameMs }
}

# 发送前自检：长度、保存命令、电源键动画命令、电源键 27、不该写入的灯
function Test-RainbowChassisReports($reports, [int[]]$allowedLeds) {
    foreach ($r in @($reports)) {
        if ($r.Length -ne 34) { throw '机身报文长度不是 34' }
        if ($r[2] -eq 0x21 -and $r[4] -eq 0x02) { throw '拒绝保存类命令' }
        if ($r[2] -eq 0x22) { throw '拒绝电源键动画命令' }
        if ($r[2] -eq 0x23) {
            if ($r[4] -ne 0x00) { throw '选灯报文页号不是 0' }
            $n = [int]$r[5]
            for ($k = 0; $k -lt $n; $k++) {
                $led = [int]$r[6 + $k]
                if ($led -eq 27) { throw '报文里出现电源键灯 27，停止' }
                if ($allowedLeds -notcontains $led) { throw "报文里出现不该写入的灯 $led，停止" }
            }
        }
    }
}
function Test-RainbowKeyboardReports($reports) {
    foreach ($r in @($reports)) {
        if ($r.Length -ne 64) { throw '键盘报文长度不是 64' }
        if ($r[0] -ne 0xCC -or $r[1] -in 0x84, 0x73) { throw '拒绝发送保存类命令' }
    }
}

# 测试用：同目录放 rainbow_test_hid.json 时，不打开任何真实 HID 设备，只把报文记到 rainbow_test_hid.log。正常使用时没有这个文件。
function Get-RainbowTestHid {
    $p = Join-Path $here 'rainbow_test_hid.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    try { return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return [pscustomobject]@{ devices = @(); error = "$_" } }
}

function Initialize-RainbowHid {
    if ('YmccRainbowHid' -as [type]) { return }
    $src = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class YmccRainbowHid {
  [StructLayout(LayoutKind.Sequential)] public struct SP_DEVICE_INTERFACE_DATA { public int cbSize; public Guid InterfaceClassGuid; public int Flags; public IntPtr Reserved; }
  [StructLayout(LayoutKind.Sequential)] public struct HIDD_ATTRIBUTES { public int Size; public ushort VendorID; public ushort ProductID; public ushort VersionNumber; }
  [StructLayout(LayoutKind.Sequential)] public struct HIDP_CAPS { public ushort Usage; public ushort UsagePage; public ushort InputReportByteLength; public ushort OutputReportByteLength; public ushort FeatureReportByteLength;
    [MarshalAs(UnmanagedType.ByValArray, SizeConst=17)] public ushort[] Reserved;
    public ushort NumberLinkCollectionNodes; public ushort NumberInputButtonCaps; public ushort NumberInputValueCaps; public ushort NumberInputDataIndices;
    public ushort NumberOutputButtonCaps; public ushort NumberOutputValueCaps; public ushort NumberOutputDataIndices;
    public ushort NumberFeatureButtonCaps; public ushort NumberFeatureValueCaps; public ushort NumberFeatureDataIndices; }
  [DllImport("hid.dll")] static extern void HidD_GetHidGuid(out Guid g);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode)] static extern IntPtr SetupDiGetClassDevs(ref Guid g, IntPtr e, IntPtr w, int f);
  [DllImport("setupapi.dll")] static extern bool SetupDiEnumDeviceInterfaces(IntPtr s, IntPtr d, ref Guid g, int i, ref SP_DEVICE_INTERFACE_DATA a);
  [DllImport("setupapi.dll", CharSet=CharSet.Unicode)] static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr s, ref SP_DEVICE_INTERFACE_DATA a, IntPtr detail, int size, out int req, IntPtr d);
  [DllImport("setupapi.dll")] static extern bool SetupDiDestroyDeviceInfoList(IntPtr s);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr CreateFile(string n, uint acc, uint share, IntPtr sec, uint disp, uint flags, IntPtr t);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("hid.dll")] static extern bool HidD_GetAttributes(IntPtr h, ref HIDD_ATTRIBUTES a);
  [DllImport("hid.dll")] static extern bool HidD_GetPreparsedData(IntPtr h, out IntPtr p);
  [DllImport("hid.dll")] static extern bool HidD_FreePreparsedData(IntPtr p);
  [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr p, ref HIDP_CAPS c);
  [DllImport("hid.dll")] static extern bool HidD_SetFeature(IntPtr h, byte[] b, int len);
  [DllImport("hid.dll")] static extern bool HidD_SetOutputReport(IntPtr h, byte[] b, int len);

  public class Dev { public string Path; public ushort Vid, Pid, Usage, FeatureLen, OutputLen; }

  public static List<Dev> Enumerate() {
    var list = new List<Dev>();
    Guid g; HidD_GetHidGuid(out g);
    IntPtr set = SetupDiGetClassDevs(ref g, IntPtr.Zero, IntPtr.Zero, 0x12);
    var ifd = new SP_DEVICE_INTERFACE_DATA(); ifd.cbSize = Marshal.SizeOf(ifd);
    for (int i = 0; SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref g, i, ref ifd); i++) {
      int req; SetupDiGetDeviceInterfaceDetail(set, ref ifd, IntPtr.Zero, 0, out req, IntPtr.Zero);
      IntPtr det = Marshal.AllocHGlobal(req); Marshal.WriteInt32(det, IntPtr.Size == 8 ? 8 : 6);
      if (SetupDiGetDeviceInterfaceDetail(set, ref ifd, det, req, out req, IntPtr.Zero)) {
        string path = Marshal.PtrToStringUni(new IntPtr(det.ToInt64() + 4));
        IntPtr h = CreateFile(path, 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h.ToInt64() != -1) {
          var at = new HIDD_ATTRIBUTES(); at.Size = Marshal.SizeOf(at);
          IntPtr pp;
          if (HidD_GetAttributes(h, ref at) && HidD_GetPreparsedData(h, out pp)) {
            var caps = new HIDP_CAPS(); HidP_GetCaps(pp, ref caps); HidD_FreePreparsedData(pp);
            list.Add(new Dev { Path = path, Vid = at.VendorID, Pid = at.ProductID, Usage = caps.Usage, FeatureLen = caps.FeatureReportByteLength, OutputLen = caps.OutputReportByteLength });
          }
          CloseHandle(h);
        }
      }
      Marshal.FreeHGlobal(det);
    }
    SetupDiDestroyDeviceInfoList(set);
    return list;
  }

  public static bool SendFeature(string path, byte[] b) {
    IntPtr h = CreateFile(path, 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.ToInt64() == -1) return false;
    bool ok = HidD_SetFeature(h, b, b.Length); CloseHandle(h); return ok;
  }
  public static bool SendOutput(string path, byte[] b) {
    IntPtr h = CreateFile(path, 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.ToInt64() == -1) return false;
    bool ok = HidD_SetOutputReport(h, b, b.Length); CloseHandle(h); return ok;
  }
}
'@
    Add-Type -TypeDefinition $src -Language CSharp
}

function Get-RainbowHidList {
    $fake = Get-RainbowTestHid
    if ($null -ne $fake) {
        $hid = @()
        foreach ($d in @($fake.devices)) {
            if ($null -eq $d) { continue }
            $hid += [pscustomobject]@{ Path = 'test'; Vid = [int]$d.vid; Pid = [int]$d.pid; Usage = [int]$d.usage; FeatureLen = [int]$d.featureLen; OutputLen = [int]$d.outputLen }
        }
        return ,$hid
    }
    Initialize-RainbowHid
    return ,@([YmccRainbowHid]::Enumerate() | ForEach-Object { $_ })
}

# 每次发送前一刻重新确认设备：alienrgb-cli status 里按 VID/PID 找到唯一的 A51 内置键盘 0D62:2BBC，
# 并且 HID 接口里有唯一一个 VID 0D62、PID 2BBC、Usage 0xCC、Feature 64 字节、没有 output report 的接口。
# 返回 @{ Supported; Index; Path; Reason }。不使用缓存或写死的编号。
function Resolve-RainbowKeyboard {
    $res = @{ Supported = $false; Index = -1; Path = ''; Reason = '' }
    $rd = Read-HardwareStatus
    if (-not $rd.Ok) { $res.Reason = $(if ($rd.Error) { [string]$rd.Error } else { '读取设备列表失败' }) + '，没有发送'; return $res }
    $devs = @(Get-HardwareDeviceList ([string]$rd.Text) | ForEach-Object { $_ })
    $kb = @($devs | Where-Object { [int]$_.Vid -eq 3426 -and [int]$_.Pid -eq 11196 })
    if ($kb.Count -eq 0) { $res.Reason = '没有找到 A51 内置键盘（0D62:2BBC），键盘的彩虹波动（原版）目前只支持这款键盘，没有发送'; return $res }
    if ($kb.Count -gt 1) { $res.Reason = "找到 $($kb.Count) 个 A51 内置键盘，无法确定目标，没有发送"; return $res }
    $hid = @()
    try { $hid = @(Get-RainbowHidList | ForEach-Object { $_ }) } catch { $res.Reason = "读取键盘接口失败（$($_.Exception.Message)），没有发送"; return $res }
    $if = @($hid | Where-Object { [int]$_.Vid -eq 0x0D62 -and [int]$_.Pid -eq 0x2BBC -and [int]$_.Usage -eq 0xCC -and [int]$_.FeatureLen -eq 64 -and [int]$_.OutputLen -eq 0 })
    if ($if.Count -ne 1) { $res.Reason = "找到 $($if.Count) 个符合条件的键盘接口，没有发送"; return $res }
    $res.Supported = $true
    $res.Index = [int]$kb[0].Index
    $res.Path = [string]$if[0].Path
    return $res
}

# 机身：设备表里按 VID/PID 找到唯一的 AW-ELC 187C:0551，且当前机型是 A51（18 寸 AA18250 的机身灯号不同，不支持）；
# HID 接口里有唯一一个 VID 187C、PID 0551、output report 34 字节的接口。
function Resolve-RainbowChassis {
    $res = @{ Supported = $false; Index = -1; Path = ''; Reason = '' }
    if ($script:DeviceProfileId -ne 'a51') { $res.Reason = '机身分区的彩虹波动目前只支持 Alienware 16 Area-51，没有发送'; return $res }
    $rd = Read-HardwareStatus
    if (-not $rd.Ok) { $res.Reason = $(if ($rd.Error) { [string]$rd.Error } else { '读取设备列表失败' }) + '，没有发送'; return $res }
    $devs = @(Get-HardwareDeviceList ([string]$rd.Text) | ForEach-Object { $_ })
    if (@($devs | Where-Object { [int]$_.Vid -eq 3426 -and [int]$_.Pid -eq 27324 }).Count -gt 0) { $res.Reason = '机身分区的彩虹波动目前只支持 Alienware 16 Area-51，没有发送'; return $res }
    $ch = @($devs | Where-Object { [int]$_.Vid -eq 6268 -and [int]$_.Pid -eq 1361 })
    if ($ch.Count -eq 0) { $res.Reason = '没有找到机身灯控制器（187C:0551），没有发送'; return $res }
    if ($ch.Count -gt 1) { $res.Reason = "找到 $($ch.Count) 个机身灯控制器，无法确定目标，没有发送"; return $res }
    $hid = @()
    try { $hid = @(Get-RainbowHidList | ForEach-Object { $_ }) } catch { $res.Reason = "读取机身接口失败（$($_.Exception.Message)），没有发送"; return $res }
    $if = @($hid | Where-Object { [int]$_.Vid -eq 0x187C -and [int]$_.Pid -eq 0x0551 -and [int]$_.OutputLen -eq 34 })
    if ($if.Count -ne 1) { $res.Reason = "找到 $($if.Count) 个符合条件的机身接口，没有发送"; return $res }
    $res.Supported = $true
    $res.Index = [int]$ch[0].Index
    $res.Path = [string]$if[0].Path
    return $res
}

# 界面是否显示各个分区：按启动时读到的设备表判断（只读）。真正发送前仍会重新确认。
$script:RainbowLastStatusText = if ($script:StartupRead -and $script:StartupRead.Ok) { [string]$script:StartupRead.Text } else { '' }
function Test-RainbowKeyboardListed {
    $t = [string]$script:RainbowLastStatusText
    if (-not $t) { return $false }
    $kb = @(Get-HardwareDeviceList $t | ForEach-Object { $_ } | Where-Object { [int]$_.Vid -eq 3426 -and [int]$_.Pid -eq 11196 })
    return ($kb.Count -eq 1)
}
function Test-RainbowChassisListed {
    $t = [string]$script:RainbowLastStatusText
    if (-not $t) { return $false }
    if ($script:DeviceProfileId -ne 'a51') { return $false }
    $devs = @(Get-HardwareDeviceList $t | ForEach-Object { $_ })
    if (@($devs | Where-Object { [int]$_.Vid -eq 3426 -and [int]$_.Pid -eq 27324 }).Count -gt 0) { return $false }
    $ch = @($devs | Where-Object { [int]$_.Vid -eq 6268 -and [int]$_.Pid -eq 1361 })
    return ($ch.Count -eq 1)
}
function Get-RainbowAvailable {
    $k = Test-RainbowKeyboardListed
    $c = Test-RainbowChassisListed
    return [ordered]@{ keyboard = $k; touchpad = $c; rear = $c; alienhead = $c; fans = $c }
}

$script:RainbowTestSeq = 0
function Send-RainbowReport([string]$path, [byte[]]$report) {
    $fake = Get-RainbowTestHid
    if ($null -ne $fake) {
        $ok = -not [bool]$fake.fail
        if ($null -ne $fake.failAt -and [int]$fake.failAt -eq $script:RainbowTestSeq) { $ok = $false }
        $script:RainbowTestSeq++
        Add-Content -LiteralPath (Join-Path $here 'rainbow_test_hid.log') -Encoding ASCII -Value ("feature " + (ConvertTo-RainbowHex $report) + " -> " + $ok)
        return $ok
    }
    return [YmccRainbowHid]::SendFeature($path, $report)
}
function Send-RainbowOutput([string]$path, [byte[]]$report) {
    $fake = Get-RainbowTestHid
    if ($null -ne $fake) {
        $ok = -not [bool]$fake.fail
        if ($null -ne $fake.failChassis) { $ok = -not [bool]$fake.failChassis }
        if ($null -ne $fake.failAt -and [int]$fake.failAt -eq $script:RainbowTestSeq) { $ok = $false }
        $script:RainbowTestSeq++
        Add-Content -LiteralPath (Join-Path $here 'rainbow_test_hid.log') -Encoding ASCII -Value ("output " + (ConvertTo-RainbowHex $report) + " -> " + $ok)
        return $ok
    }
    return [YmccRainbowHid]::SendOutput($path, $report)
}

# 停掉 YMCC 里所有会持续写灯的循环：后台模式（动画、快捷键、技能联动、单键自定义等）、一次性效果、阵亡动画。不写灯。
function Stop-RainbowConflicts([switch]$ChassisOnly) {
    $stopped = New-Object System.Collections.ArrayList
    if ($script:DeathRun) { Stop-DeathCurtain; [void]$stopped.Add('阵亡动画') }
    $m = [string]$script:Mode
    $stopMode = $m -ne 'idle' -and -not ($ChassisOnly -and $m -eq 'shortcuts')
    if ($stopMode) {
        $n = [string]$script:RainbowModeNames[$m]; if (-not $n) { $n = $m }
        [void]$stopped.Add($n)
    }
    if ($script:FxQueue.Count -gt 0) { [void]$stopped.Add('一次性效果') }
    if ($stopMode) { Start-Mode 'idle' $null } else { $script:FxQueue.Clear() }
    return ,@($stopped.ToArray())
}

function Get-RainbowOnList { return @($script:RainbowZoneOrder | Where-Object { $script:RainbowOn[$_] }) }
function Update-RainbowStarted { $script:RainbowStarted = (@(Get-RainbowOnList).Count -gt 0) }

function Get-RainbowState {
    $z = [ordered]@{}
    foreach ($n in $script:RainbowZoneOrder) { $z[$n] = [bool]$script:RainbowOn[$n] }
    $av = Get-RainbowAvailable
    return [ordered]@{
        supported = ([bool]$av.keyboard -or [bool]$av.touchpad)
        active = [bool]$script:RainbowStarted
        speed = $script:RainbowSpeed
        speedChoice = $script:RainbowSpeedChoice
        defaultSpeed = $script:RainbowDefaultSpeed
        sentAt = $script:RainbowSentAt
        zones = $z
        available = $av
    }
}

# 某个分区关掉时恢复的静态颜色：YMCC 最近一次成功写下的颜色；YMCC 没写过时用 YMCC 启动时的默认颜色（黑色 0,0,0）。
function Get-RainbowRestoreColor([int]$dev, [int]$lid) {
    $k = "${dev}:$lid"
    $s = $script:Sent[$k]
    if ($null -ne $s) { return ,@([int]$s[0], [int]$s[1], [int]$s[2]) }
    return ,@(0, 0, 0)
}

# 把若干机身分区的灯按颜色分组：相同颜色的灯放一组。$colorOf 接收灯号，返回 @(r,g,b)
function Get-RainbowStaticGroups([string[]]$zones, [scriptblock]$colorOf) {
    $groups = New-Object System.Collections.ArrayList
    foreach ($z in $zones) {
        $byColor = [ordered]@{}
        foreach ($lid in $script:RainbowZoneLights[$z]) {
            $c = & $colorOf ([int]$lid)
            $key = '{0},{1},{2}' -f [int]$c[0], [int]$c[1], [int]$c[2]
            if (-not $byColor.Contains($key)) { $byColor[$key] = New-Object System.Collections.ArrayList }
            [void]$byColor[$key].Add([int]$lid)
        }
        foreach ($key in $byColor.Keys) {
            $rgb = @($key -split ',' | ForEach-Object { [int]$_ })
            [void]$groups.Add(@{ Leds = @($byColor[$key].ToArray()); Rgb = $rgb; Zone = $z })
        }
    }
    return ,@($groups.ToArray())
}

# 发送一次彩虹操作。$plan：
#   ChassisUpload  是否上传机身
#   ChassisRainbow 上传里播放彩虹的机身分区
#   ChassisStatic  上传里写成静态颜色的分组
#   ChassisSpeed   机身彩虹速度
#   Keyboard       'start'（发键盘彩虹）/ 'restore'（清掉键盘彩虹并写回静态颜色）/ ''
#   KeyboardSpeed
#   SyncOrder      $true 时按「机身上传 -> 键盘 -> 机身结束并播放」；否则先键盘后机身
# 遇到第一个失败就停止。返回 @{ Ok; Sent; Error; KeyboardSent; ChassisSent }
function Invoke-RainbowPlan($plan) {
    $out = @{ Ok = $false; Sent = $false; Error = ''; KeyboardSent = 0; ChassisSent = 0 }
    $script:RainbowTestSeq = 0
    $needK = [bool]$plan.Keyboard
    $needC = [bool]$plan.ChassisUpload
    $kPath = ''; $cPath = ''; $kIndex = -1
    if ($needK) {
        $dk = Resolve-RainbowKeyboard
        if (-not $dk.Supported) { $out.Error = $dk.Reason; return $out }
        $kPath = [string]$dk.Path; $kIndex = [int]$dk.Index
    }
    if ($needC) {
        $dc = Resolve-RainbowChassis
        if (-not $dc.Supported) { $out.Error = $dc.Reason; return $out }
        $cPath = [string]$dc.Path
    }
    $kbdSeq = @()
    $restoreItems = New-Object System.Collections.ArrayList
    if ($plan.Keyboard -eq 'start') { $kbdSeq = Get-RainbowReports ([string]$plan.KeyboardSpeed) }
    if ($plan.Keyboard -eq 'restore') {
        foreach ($l in $KbdLights) {
            $c = Get-RainbowRestoreColor 1 ([int]$l[1])
            [void]$restoreItems.Add(@(1, [int]$l[1], [int]$c[0], [int]$c[1], [int]$c[2]))
        }
    }
    $cUpload = @(); $cPlay = $null
    try {
        if ($needC) {
            $cr = Get-RainbowChassisReports ([string[]]@($plan.ChassisRainbow)) ([string]$plan.ChassisSpeed) $plan.ChassisStatic
            $cUpload = @($cr.Upload.ToArray()); $cPlay = $cr.Play
            $allowed = New-Object System.Collections.ArrayList
            foreach ($z in @($plan.ChassisRainbow)) { if ($z) { foreach ($l in $script:RainbowZoneLights[$z]) { [void]$allowed.Add([int]$l) } } }
            foreach ($g in @($plan.ChassisStatic)) { if ($null -ne $g) { foreach ($l in $g.Leds) { [void]$allowed.Add([int]$l) } } }
            Test-RainbowChassisReports (@($cUpload) + @(,$cPlay)) ([int[]]@($allowed.ToArray()))
        }
        if ($kbdSeq.Count) { Test-RainbowKeyboardReports $kbdSeq }
    } catch { $out.Error = "报文自检未通过（$($_.Exception.Message)），没有发送"; return $out }

    $failed = $false
    $playDone = $false
    $syncOrder = [bool]$plan.SyncOrder
    $phase = 0
    # 阶段：同步顺序为 机身上传 -> 键盘 -> 机身结束并播放；否则 键盘 -> 机身上传 -> 机身结束并播放
    while ($phase -lt 3 -and -not $failed) {
        if ($syncOrder) { $step = @('cup', 'k', 'cplay')[$phase] } else { $step = @('k', 'cup', 'cplay')[$phase] }
        $phase++
        if ($step -eq 'k' -and $needK) {
            if ($plan.Keyboard -eq 'start') {
                foreach ($r in $kbdSeq) {
                    $ok = $false
                    try { $ok = [bool](Send-RainbowReport $kPath $r) } catch { $ok = $false }
                    if (-not $ok) { $out.Error = '键盘没有确认收到彩虹波动，已停止'; $failed = $true; break }
                    $out.KeyboardSent++
                    if ($r[1] -eq 0x93) { Start-Sleep -Milliseconds 20 }
                }
            } elseif ($plan.Keyboard -eq 'restore') {
                $code = -1
                try {
                    $null = (& $script:AA16250Cli @("setglobal=$kIndex,0,1") 2>&1 | Out-String)
                    $code = $LASTEXITCODE
                } catch { $code = -1 }
                $script:Cli.calls++
                if ($code -ne 0) { $script:Cli.fails++; $out.Error = '键盘没有确认结束彩虹波动，已停止'; $failed = $true }
                else {
                    $script:AA16250KbdGlobalCleared = $true
                    if ($restoreItems.Count -gt 0) {
                        $rr = Invoke-AA16250Lights -Items $restoreItems -DryRun:$script:DryRun -Tag 'rainbow-restore'
                        if ([int]$rr.ExitCode -ne 0) { $out.Error = '键盘静态颜色没有写回，已停止'; $failed = $true }
                    }
                    if (-not $failed) { $out.KeyboardSent++ }
                }
            }
        }
        if ($step -eq 'cup' -and $needC) {
            foreach ($r in $cUpload) {
                $ok = $false
                try { $ok = [bool](Send-RainbowOutput $cPath $r) } catch { $ok = $false }
                if (-not $ok) { $out.Error = '机身没有确认收到彩虹波动，已停止'; $failed = $true; break }
                $out.ChassisSent++
                Start-Sleep -Milliseconds 10
            }
        }
        if ($step -eq 'cplay' -and $needC) {
            $ok = $false
            try { $ok = [bool](Send-RainbowOutput $cPath $cPlay) } catch { $ok = $false }
            if (-not $ok) { $out.Error = '机身没有确认开始播放，已停止'; $failed = $true }
            else { $out.ChassisSent++; $playDone = $true }
        }
    }
    if ($failed) {
        if ($needC -and $out.ChassisSent -gt 0 -and -not $playDone) { $out.Error += '。机身可能停在上传中的状态，可在 AWCC 里重新应用主题恢复' }
        $out.Sent = ($out.KeyboardSent + $out.ChassisSent) -gt 0
        return $out
    }
    $out.Ok = $true
    $out.Sent = ($needK -or $needC)
    if ($needC) {
        foreach ($g in @($plan.ChassisStatic)) {
            if ($null -eq $g) { continue }
            foreach ($l in $g.Leds) { $script:Sent["0:$([int]$l)"] = @([int]$g.Rgb[0], [int]$g.Rgb[1], [int]$g.Rgb[2]) }
        }
    }
    if ($plan.Keyboard -eq 'restore') {
        foreach ($it in $restoreItems) { $script:Sent["1:$($it[1])"] = @($it[2], $it[3], $it[4]) }
    }
    if ($plan.Keyboard -eq 'start') { $script:AA16250KbdGlobalCleared = $false; foreach ($key in @($script:Sent.Keys)) { if ($key -like '1:*') { $script:Sent.Remove($key) } } }
    return $out
}

function Read-RainbowSpeed($body) {
    $res = @{ Ok = $true; Speed = [string]$script:RainbowSpeedChoice; Given = $false }
    $sv = Get-Prop $body 'speed'
    if ($null -eq $sv -or "$sv" -eq '') { return $res }
    if ($sv -isnot [string]) { $res.Ok = $false; return $res }
    $s = ([string]$sv).Trim().ToLowerInvariant()
    $cn = @{ '快' = 'fast'; '中' = 'medium'; '慢' = 'slow' }
    if ($cn.ContainsKey($s)) { $s = $cn[$s] }
    if (-not $script:RainbowSpeedBytes.Contains($s)) { $res.Ok = $false; return $res }
    $res.Speed = $s
    $res.Given = $true
    return $res
}

function Invoke-RainbowWave($ctx, [string]$bodyText) {
    $ct = [string]$ctx.Request.ContentType
    if ($ct -and $ct.IndexOf('application/json', [StringComparison]::OrdinalIgnoreCase) -lt 0) { Send-Json $ctx @{ ok = $false; error = 'Content-Type 必须是 application/json' } 415; return }
    $body = $null
    if ($bodyText -and $bodyText.Trim()) {
        try { $body = ConvertFrom-Body $bodyText } catch { Send-Json $ctx @{ ok = $false; error = '请求内容不是有效的 JSON' } 400; return }
    }
    $sp = Read-RainbowSpeed $body
    if (-not $sp.Ok) { Send-Json $ctx @{ ok = $false; error = 'speed 只能是 fast、medium 或 slow'; sent = $false } 400; return }
    $speed = [string]$sp.Speed
    $speedGiven = [bool]$sp.Given

    $zonesObj = Get-Prop $body 'zones'
    $syncV = Get-Prop $body 'sync'
    if ($null -ne $syncV -and $syncV -isnot [bool]) { Send-Json $ctx @{ ok = $false; error = 'sync 只能是 true 或 false'; sent = $false } 400; return }
    $isSync = ($syncV -is [bool] -and $syncV)

    $desired = [ordered]@{}
    foreach ($n in $script:RainbowZoneOrder) { $desired[$n] = [bool]$script:RainbowOn[$n] }
    $zoneRequest = $false
    $legacy = $false
    if ($null -ne $zonesObj) {
        if ($zonesObj -is [System.Array] -or $zonesObj -is [string] -or $zonesObj -is [bool] -or $zonesObj -is [ValueType]) { Send-Json $ctx @{ ok = $false; error = 'zones 必须是对象，例如 {"touchpad": true}'; sent = $false } 400; return }
        foreach ($name in @(Get-PropNames $zonesObj)) {
            if ($script:RainbowZoneOrder -notcontains $name) { Send-Json $ctx @{ ok = $false; error = "未知分区：$name"; sent = $false } 400; return }
            $v = Get-Prop $zonesObj $name
            if ($v -isnot [bool]) { Send-Json $ctx @{ ok = $false; error = "分区 $name 只能是 true 或 false"; sent = $false } 400; return }
            $desired[$name] = [bool]$v
        }
        $zoneRequest = $true
    } elseif (-not $isSync) {
        # 旧写法：只给速度，等同于（重新）开始键盘
        $desired['keyboard'] = $true
        $legacy = $true
    }

    $av = Get-RainbowAvailable
    if ($legacy -and -not $av.keyboard) {
        $dk = Resolve-RainbowKeyboard
        $why = if ($dk.Reason) { [string]$dk.Reason } else { '没有找到 A51 内置键盘（0D62:2BBC），没有发送' }
        Send-Json $ctx ([ordered]@{ ok = $false; sent = $false; supported = $false; error = $why; rainbow = (Get-RainbowState) }) 409
        return
    }
    foreach ($n in $script:RainbowZoneOrder) {
        if ($zoneRequest -and $desired[$n] -ne [bool]$script:RainbowOn[$n] -and -not $av[$n]) {
            Send-Json $ctx ([ordered]@{ ok = $false; sent = $false; supported = $false; error = "这台电脑没有可用的$($script:RainbowZoneLabels[$n])，没有发送"; rainbow = (Get-RainbowState) }) 409
            return
        }
    }

    $turnedOn = @($script:RainbowZoneOrder | Where-Object { $desired[$_] -and -not $script:RainbowOn[$_] })
    $turnedOff = @($script:RainbowZoneOrder | Where-Object { -not $desired[$_] -and $script:RainbowOn[$_] })
    $onAfter = @($script:RainbowZoneOrder | Where-Object { $desired[$_] })
    $speedChanged = $speedGiven -and $script:RainbowSpeed -and ($speed -ne [string]$script:RainbowSpeed) -and ($onAfter.Count -gt 0)

    if ($isSync -and $onAfter.Count -eq 0) {
        Send-Json $ctx ([ordered]@{ ok = $false; sent = $false; error = '没有打开任何分区，无法同步'; rainbow = (Get-RainbowState) }) 409
        return
    }
    if ($legacy -and $turnedOn.Count -eq 0) { $turnedOn = @('keyboard') }   # 旧写法重复应用键盘：重新发送键盘
    if ($turnedOn.Count -eq 0 -and $turnedOff.Count -eq 0 -and -not $isSync -and -not $speedChanged) {
        if ($speedGiven) { $script:RainbowSpeedChoice = $speed }
        Send-Json $ctx ([ordered]@{ ok = $true; sent = $false; message = '分区没有变化，没有发送'; rainbow = (Get-RainbowState) }) 200
        return
    }

    $restartAll = [bool]($isSync -or $speedChanged)
    $kbdStart = $false
    if ($desired['keyboard'] -and ($restartAll -or ($turnedOn -contains 'keyboard'))) { $kbdStart = $true }
    $kbdRestore = ($turnedOff -contains 'keyboard')
    $chassisOnAfter = @($script:RainbowChassisZones | Where-Object { $desired[$_] })
    $chassisOff = @($turnedOff | Where-Object { $_ -ne 'keyboard' })
    $chassisTurnedOn = @($turnedOn | Where-Object { $_ -ne 'keyboard' })
    $chassisChanged = ($chassisOff.Count + $chassisTurnedOn.Count) -gt 0
    $chassisUpload = $false
    $chassisRainbow = @()
    if ($chassisOnAfter.Count -gt 0 -and ($chassisChanged -or $restartAll)) { $chassisUpload = $true; $chassisRainbow = $chassisOnAfter }
    elseif ($chassisOff.Count -gt 0) { $chassisUpload = $true; $chassisRainbow = @() }

    # 先确认设备；不支持时什么都不发，也不停当前模式
    $pre = $null
    if ($kbdStart -or $kbdRestore) { $pre = Resolve-RainbowKeyboard }
    if (($null -eq $pre -or $pre.Supported) -and $chassisUpload) { $pre = Resolve-RainbowChassis }
    if ($null -ne $pre -and -not $pre.Supported) {
        Send-Json $ctx ([ordered]@{ ok = $false; sent = $false; supported = $false; error = $pre.Reason; rainbow = (Get-RainbowState) }) 409
        return
    }
    $stopped = @()
    if ($turnedOn.Count -gt 0 -or $restartAll) {
        $stopped = Stop-RainbowConflicts -ChassisOnly:(-not $desired['keyboard'] -and -not $kbdRestore)
    }

    $static = @()
    if ($chassisOff.Count -gt 0) {
        $static = Get-RainbowStaticGroups ([string[]]$chassisOff) { param($lid) Get-RainbowRestoreColor 0 $lid }
    }
    $plan = @{
        ChassisUpload = $chassisUpload
        ChassisRainbow = [string[]]$chassisRainbow
        ChassisStatic = $static
        ChassisSpeed = $speed
        Keyboard = $(if ($kbdStart) { 'start' } elseif ($kbdRestore) { 'restore' } else { '' })
        KeyboardSpeed = $speed
        SyncOrder = $restartAll
    }
    $res = Invoke-RainbowPlan $plan
    $label = [string]$script:RainbowSpeedBytes[$speed].Label
    if ($res.Ok) {
        foreach ($n in $script:RainbowZoneOrder) { $script:RainbowOn[$n] = [bool]$desired[$n] }
        Update-RainbowStarted
        $script:RainbowSpeedChoice = $speed
        if ($script:RainbowStarted) {
            if ($restartAll -or $turnedOn.Count -gt 0 -or -not $script:RainbowSpeed) { $script:RainbowSpeed = $speed }
        } else { $script:RainbowSpeed = $null }
        $script:RainbowSentAt = Get-Date -Format 'HH:mm:ss'
        $parts = New-Object System.Collections.ArrayList
        if ($isSync) { [void]$parts.Add('已同步重新开始：' + ((@($onAfter | ForEach-Object { $script:RainbowZoneLabels[$_] })) -join '、')) }
        else {
            $started = @($onAfter | Where-Object { $restartAll -or ($turnedOn -contains $_) })
            if ($started.Count -gt 0) { [void]$parts.Add('已开始：' + ((@($started | ForEach-Object { $script:RainbowZoneLabels[$_] })) -join '、')) }
            if ($turnedOff.Count -gt 0) { [void]$parts.Add('已关闭并恢复颜色：' + ((@($turnedOff | ForEach-Object { $script:RainbowZoneLabels[$_] })) -join '、')) }
        }
        $msg = ($parts -join '；') + "（$label）"
    } else {
        $msg = '发送失败：' + $res.Error
    }
    if (@($stopped).Count -gt 0) { $msg += '；已先停止 YMCC 的' + (@($stopped) -join '、') }
    Write-StudioLog ("[彩虹波动] 速度=$speed 打开=" + (@(Get-RainbowOnList) -join ',') + " 键盘发送=$($res.KeyboardSent) 机身发送=$($res.ChassisSent) 结果=$($res.Ok) 停止=" + (@($stopped) -join ','))
    Add-EventLog $msg
    $code = if ($res.Ok) { 200 } else { 500 }
    Send-Json $ctx ([ordered]@{ ok = [bool]$res.Ok; sent = [bool]$res.Sent; supported = $true; speed = $speed; speedLabel = $label; message = $msg; stopped = @($stopped); keyboardSent = $res.KeyboardSent; chassisSent = $res.ChassisSent; error = $(if ($res.Ok) { $null } else { $msg }); rainbow = (Get-RainbowState) }) $code
}

# 之后的写灯：只结束被写到的分区的彩虹。
#   键盘：写到键盘时，先对键盘发一次 setglobal=<键盘>,0,1，再整套重发键盘。机身不发报文。
#   机身：写到某个正在播放彩虹的机身分区时，上传「被写到的机身分区（静态，用这次要写的颜色）+ 其它仍在播放的机身分区（彩虹原样重写）」，
#         这次写灯里这些机身分区的条目不再经 alienrgb-cli 发送。键盘不发报文。
# $items：内部帧条目 @(设备 0 机身 / 1 键盘, 灯号, r, g, b)。$frame：这次要显示的整帧。
# 返回 @{ KeyboardCleared; ChassisHandled; ChassisOk; SkipChassisLeds }
function Clear-RainbowBeforeWrite($items, $frame) {
    $out = @{ KeyboardCleared = $false; ChassisHandled = $false; ChassisOk = $true; SkipChassisLeds = @() }
    if (-not $script:RainbowStarted) { return $out }
    $kbdTouched = $false
    $touched = @{}
    foreach ($it in @($items)) {
        if ($null -eq $it) { continue }
        if ([int]$it[0] -eq 1) { $kbdTouched = $true; continue }
        if ([int]$it[0] -ne 0) { continue }
        $lid = [int]$it[1]
        $prevC = $script:Frame["0:$lid"]
        $changed = ($null -eq $prevC) -or [int]$prevC[0] -ne [int]$it[2] -or [int]$prevC[1] -ne [int]$it[3] -or [int]$prevC[2] -ne [int]$it[4]
        if (-not $changed) { continue }
        foreach ($z in $script:RainbowChassisZones) { if ($script:RainbowZoneLights[$z] -contains $lid) { $touched[$z] = $true } }
    }
    if ($script:RainbowOn['keyboard'] -and $kbdTouched) {
        $rd = Read-HardwareStatus
        if ($rd.Ok) {
            $kb = @(Get-HardwareDeviceList ([string]$rd.Text) | ForEach-Object { $_ } | Where-Object { [int]$_.Vid -eq 3426 -and [int]$_.Pid -eq 11196 })
            if ($kb.Count -eq 1) {
                $k = [int]$kb[0].Index
                $code = -1
                try {
                    $null = (& $script:AA16250Cli @("setglobal=$k,0,1") 2>&1 | Out-String)
                    $code = $LASTEXITCODE
                } catch { $code = -1 }
                $script:Cli.calls++
                if ($code -eq 0) {
                    $script:RainbowOn['keyboard'] = $false
                    Update-RainbowStarted
                    $script:AA16250KbdGlobalCleared = $true
                    foreach ($key in @($script:Sent.Keys)) { if ($key -like '1:*') { $script:Sent.Remove($key) } }
                    $out.KeyboardCleared = $true
                    Write-StudioLog "[彩虹波动] 已清除键盘硬件灯效 setglobal=$k,0,1"
                } else {
                    $script:Cli.fails++
                    Write-StudioLog "[彩虹波动] 清除键盘硬件灯效失败 exit=$code"
                }
            }
        }
    }
    $hit = @($script:RainbowChassisZones | Where-Object { $touched[$_] -and $script:RainbowOn[$_] })
    if ($hit.Count -gt 0) {
        $keep = @($script:RainbowChassisZones | Where-Object { $script:RainbowOn[$_] -and -not $touched[$_] })
        $staticZones = @($script:RainbowChassisZones | Where-Object { $touched[$_] })
        $fr = $frame
        $static = Get-RainbowStaticGroups ([string[]]$staticZones) { param($lid) $c = $fr["0:$lid"]; if ($null -eq $c) { return ,@(0,0,0) }; return ,@([int]$c[0], [int]$c[1], [int]$c[2]) }.GetNewClosure()
        $sp = [string]$script:RainbowSpeed
        if (-not $sp) { $sp = [string]$script:RainbowSpeedChoice }
        $plan = @{ ChassisUpload = $true; ChassisRainbow = [string[]]$keep; ChassisStatic = $static; ChassisSpeed = $sp; Keyboard = ''; KeyboardSpeed = $sp; SyncOrder = $false }
        $res = Invoke-RainbowPlan $plan
        $out.ChassisHandled = $true
        $out.ChassisOk = [bool]$res.Ok
        if ($res.Ok) {
            $skip = New-Object System.Collections.ArrayList
            foreach ($z in $staticZones) { foreach ($l in $script:RainbowZoneLights[$z]) { [void]$skip.Add([int]$l) } }
            $out.SkipChassisLeds = @($skip.ToArray())
            foreach ($z in $hit) { $script:RainbowOn[$z] = $false }
            Update-RainbowStarted
            Write-StudioLog ("[彩虹波动] 机身写灯结束分区：" + ($hit -join ',') + "；继续播放：" + ($keep -join ','))
        } else {
            Write-StudioLog ("[彩虹波动] 机身分区结束失败：" + $res.Error)
        }
    }
    return $out
}

# 阵亡动画、适配探测等直接调用 alienrgb-cli 的写灯：按命令判断写到了哪些分区，只结束这些分区的彩虹。
# 返回机身条目中已由彩虹上传写成静态颜色、调用方不必再发的命令（原样字符串）。
function Clear-RainbowBeforeCli([string[]]$cliArgs) {
    if (-not $script:RainbowStarted) { return ,@() }
    $items = New-Object System.Collections.ArrayList
    $kIdx = [int]$script:AA16250KbdDev
    $cIdx = [int]$script:AA16250ChassisDev
    $frame = Copy-Frame $script:Frame
    foreach ($a in @($cliArgs)) {
        $s = [string]$a
        if ($s -match '^setone=(\d+),(\d+),(\d+),(\d+),(\d+)') {
            $d = [int]$Matches[1]; $l = [int]$Matches[2]
            $rgb = @([int]$Matches[3], [int]$Matches[4], [int]$Matches[5])
            if ($kIdx -ge 0 -and $d -eq $kIdx) { [void]$items.Add(@(1, $l, $rgb[0], $rgb[1], $rgb[2])); $frame["1:$l"] = $rgb }
            elseif ($cIdx -ge 0 -and $d -eq $cIdx) { [void]$items.Add(@(0, $l, $rgb[0], $rgb[1], $rgb[2])); $frame["0:$l"] = $rgb }
        } elseif ($s -match '^setglobal=(\d+)') {
            $d = [int]$Matches[1]
            if ($kIdx -ge 0 -and $d -eq $kIdx) { [void]$items.Add(@(1, 0, 0, 0, 0)) }
            elseif ($cIdx -ge 0 -and $d -eq $cIdx) { foreach ($z in $script:RainbowChassisZones) { foreach ($l in $script:RainbowZoneLights[$z]) { [void]$items.Add(@(0, [int]$l, 0, 0, 0)); $frame["0:$l"] = @(0, 0, 0) } } }
        } elseif ($s -match '^setzone=(\d+)') {
            $zn = [int]$Matches[1]
            [void]$items.Add(@(1, 0, 0, 0, 0))
            if (-not ($zn -ge 61441 -and $zn -le 61446)) { foreach ($z in $script:RainbowChassisZones) { foreach ($l in $script:RainbowZoneLights[$z]) { [void]$items.Add(@(0, [int]$l, 0, 0, 0)) } } }
        } elseif ($s -match '^setall') {
            [void]$items.Add(@(1, 0, 0, 0, 0)); foreach ($z in $script:RainbowChassisZones) { foreach ($l in $script:RainbowZoneLights[$z]) { [void]$items.Add(@(0, [int]$l, 0, 0, 0)) } }
        }
    }
    if ($items.Count -eq 0) { return ,@() }
    $r = Clear-RainbowBeforeWrite $items $frame
    if ($r.ChassisHandled -and $r.ChassisOk) {
        $skip = @()
        foreach ($a in @($cliArgs)) {
            $s = [string]$a
            if ($s -match '^setone=(\d+),(\d+),' -and $cIdx -ge 0 -and [int]$Matches[1] -eq $cIdx -and ($r.SkipChassisLeds -contains [int]$Matches[2])) { $skip += $s }
        }
        return ,@($skip)
    }
    return ,@()
}

# 全部熄灭前：结束所有正在播放的分区彩虹（键盘清掉硬件灯效并写回静态颜色；机身把正在播放的分区写成静态颜色）。之后由调用方整机写成黑色。
function Stop-RainbowZonesForOff($unused) {
    if (-not $script:RainbowStarted) { return }
    $chassisOff = @($script:RainbowChassisZones | Where-Object { $script:RainbowOn[$_] })
    $static = @()
    if ($chassisOff.Count -gt 0) { $static = Get-RainbowStaticGroups ([string[]]$chassisOff) { param($lid) Get-RainbowRestoreColor 0 $lid } }
    $sp = [string]$script:RainbowSpeedChoice
    $plan = @{
        ChassisUpload = ($chassisOff.Count -gt 0)
        ChassisRainbow = [string[]]@()
        ChassisStatic = $static
        ChassisSpeed = $sp
        Keyboard = $(if ($script:RainbowOn['keyboard']) { 'restore' } else { '' })
        KeyboardSpeed = $sp
        SyncOrder = $false
    }
    $res = Invoke-RainbowPlan $plan
    if ($res.Ok) {
        foreach ($n in $script:RainbowZoneOrder) { $script:RainbowOn[$n] = $false }
        Update-RainbowStarted
        $script:RainbowSpeed = $null
    }
    Write-StudioLog ("[彩虹波动] 全部熄灭前结束分区彩虹 结果=" + $res.Ok)
}

function Handle-Request($ctx, [string]$bodyText) {
    $req = $ctx.Request
    $path = $req.Url.AbsolutePath.TrimEnd('/')
    if ($path -eq '') { $path = '/' }
    $method = $req.HttpMethod.ToUpper()
    $failsBefore = $script:Cli.fails
    Reset-WriteReport
    $script:Requests++
    try {
        if ($method -eq 'GET' -and $path -eq '/') {
            if (-not (Test-Path $UiFile)) { Send-Response $ctx 404 'studio_ui.html 不存在' 'text/plain; charset=utf-8'; return }
            Send-Response $ctx 200 ([IO.File]::ReadAllText($UiFile, [Text.Encoding]::UTF8)) 'text/html; charset=utf-8'; return
        }
        if ($path -eq '/api/voice') {
            $deny = Test-VoiceLocalRequest $req
            if ($deny) { Send-Json $ctx @{ ok = $false; error = $deny } 403; return }
            if ($method -eq 'GET') { Send-Json $ctx (Get-VoiceCatalog); return }
            if ($method -eq 'POST') { Invoke-VoiceCommand $ctx $bodyText $failsBefore; return }
            Send-Json $ctx @{ ok = $false; error = '本地指令接口只支持 GET 和 POST' } 405; return
        }
        if ($path -eq '/api/probe' -or $path.StartsWith('/api/probe/')) {
            $deny = Test-VoiceLocalRequest $req
            if ($deny) { Send-Json $ctx @{ ok = $false; error = $deny } 403; return }
            if ($path -eq '/api/probe/info') {
                if ($method -ne 'GET') { Send-Json $ctx @{ ok = $false; error = '适配接口 info 只支持 GET' } 405; return }
                $rf = [string]$req.QueryString['refresh']
                [void](Update-DeviceBinding -Force)
                Send-Json $ctx (Get-ProbeInfo ($rf -eq '1' -or $rf -eq 'true')); return
            }
            if ($path -eq '/api/probe/light' -or $path -eq '/api/probe/off') {
                if ($method -ne 'POST') { Send-Json $ctx @{ ok = $false; error = '适配接口只支持 POST' } 405; return }
                if ($path -eq '/api/probe/light') { Invoke-ProbeLight $ctx $bodyText; return }
                $ct = [string]$req.ContentType
                if ($ct -and $ct.IndexOf('application/json', [StringComparison]::OrdinalIgnoreCase) -lt 0) { Send-Json $ctx @{ ok = $false; error = 'Content-Type 必须是 application/json' } 415; return }
                Invoke-ProbeOff $ctx; return
            }
            Send-Json $ctx @{ ok = $false; error = "没有这个接口：$method $path" } 404; return
        }
        if ($method -eq 'GET' -and $path -eq '/api/status') { Send-Json $ctx (Get-Status); return }
        if ($method -eq 'GET' -and $path -eq '/api/zones') { Send-Json $ctx (Get-ZonesInfo); return }
        if ($method -eq 'GET' -and $path -eq '/api/config') { Send-Json $ctx $script:Config; return }
        if ($method -eq 'POST' -and $path -eq '/api/config') {
            $body = ConvertFrom-Body $bodyText
            if ($null -eq $body) { Send-Json $ctx @{ ok = $false; error = '内容为空' } 400; return }
            Save-ConfigChecked $body $ctx; return
        }
        if ($method -eq 'POST' -and $path -eq '/api/paint') { Send-LightResponse $ctx (Invoke-Paint (ConvertFrom-Body $bodyText)) $failsBefore; return }
        if ($method -eq 'POST' -and $path -eq '/api/mode') {
            $body = ConvertFrom-Body $bodyText
            $mode = [string](Get-Prop $body 'mode')
            if ($ValidModes -notcontains $mode) { Send-Json $ctx @{ ok = $false; error = "未知模式：$mode"; modes = $ValidModes } 400; return }
            Start-Mode $mode $body
            if ($mode -ne 'idle') { Step-Mode; Test-TargetsAvailable }
            if ($mode -eq 'idle') { Add-EventLog '停止后台模式' }
            Send-LightResponse $ctx @{ ok = $true; mode = $script:Mode; modeInfo = $script:ModeInfo; cli = $script:Cli } $failsBefore; return
        }
        if ($method -eq 'POST' -and ($path -eq '/api/gsi/cs2' -or $path -eq '/api/gsi/dota2')) {
            $game = if ($path -like '*cs2') { 'cs2' } else { 'dota2' }
            $body = ConvertFrom-Body $bodyText
            if ($null -eq $body) { Send-Json $ctx @{ ok = $false; error = '内容为空' } 400; return }
            Send-LightResponse $ctx (Receive-Gsi $game $body) $failsBefore; return
        }
        if ($method -eq 'POST' -and $path -eq '/api/simulate') { Send-LightResponse $ctx @{ ok = $true; result = (Invoke-Simulate (ConvertFrom-Body $bodyText)) } $failsBefore; return }
        if ($method -eq 'GET' -and $path -eq '/api/trigger') {
            $name = $req.QueryString['name']
            Send-LightResponse $ctx @{ ok = $true; result = (Invoke-Trigger ([pscustomobject]@{ name = $name })) } $failsBefore; return
        }
        if ($method -eq 'POST' -and $path -eq '/api/trigger') { Send-LightResponse $ctx @{ ok = $true; result = (Invoke-Trigger (ConvertFrom-Body $bodyText)) } $failsBefore; return }
        if ($method -eq 'POST' -and $path -eq '/api/off') {
            if ($script:DeathRun) { Stop-DeathCurtain }
            Start-Mode 'idle' $null
            if ($script:RainbowStarted) {
                # 全部熄灭：结束所有正在播放的分区彩虹，再整机写成黑色
                $rbOff = [ordered]@{}
                foreach ($n in $script:RainbowZoneOrder) { $rbOff[$n] = $false }
                $null = Stop-RainbowZonesForOff $rbOff
            }
            $r = Send-Frame (New-Frame) -Force
            $pc = Clear-ProbeLitLights $null
            $okOff = ($r.ExitCode -eq 0) -and $pc.Ok
            if ($okOff) { $script:ActivePreset = $null; Add-EventLog '全部熄灭' }
            else { Add-EventLog "熄灯失败 exit=$($r.ExitCode) $($pc.Error)" }
            $res = [ordered]@{ ok = $okOff; mode = 'idle'; exitCode = $r.ExitCode; lights = $r.Count }
            if (-not $pc.Ok) { $res.error = [string]$pc.Error; $res.probeRemaining = [int]$pc.Remaining }
            Send-LightResponse $ctx $res $failsBefore; return
        }
        if ($method -eq 'GET' -and $path -eq '/api/shortcuts') { Send-Json $ctx (Get-ShortcutsResponse); return }
        if ($method -eq 'POST' -and $path -eq '/api/shortcuts') {
            $body = ConvertFrom-Body $bodyText
            if ($null -eq $body) { Send-Json $ctx @{ ok = $false; error = '内容为空' } 400; return }
            Send-LightResponse $ctx (Invoke-Shortcuts $body) $failsBefore; return
        }
        if ($method -eq 'GET' -and $path -eq '/api/device-profile') { Send-Json $ctx (Get-DeviceProfile); return }
        if ($method -eq 'GET' -and $path -eq '/api/skill-slots') { Send-Json $ctx (Get-SkillSlotsResponse); return }
        if ($method -eq 'POST' -and $path -eq '/api/skill-slots') {
            $body = ConvertFrom-Body $bodyText
            if ($null -eq $body) { Send-Json $ctx @{ ok = $false; error = '内容为空' } 400; return }
            Send-Json $ctx (Save-SkillSlots $body); return
        }
        if ($method -eq 'POST' -and $path -eq '/api/pick-point') { Send-Json $ctx (Invoke-PickPoint (ConvertFrom-Body $bodyText)); return }
        if ($method -eq 'POST' -and $path -eq '/api/death-preview') { Start-DeathCurtain 'preview' $ctx; return }
        if ($method -eq 'POST' -and $path -eq '/api/skill-demo') { Send-LightResponse $ctx (Invoke-SkillDemo (ConvertFrom-Body $bodyText)) $failsBefore; return }
        if ($method -eq 'GET' -and $path -eq '/api/keys') { Send-Json $ctx ([ordered]@{ ok = $true; key_colors = (Get-KeyboardKeyMap); keyboard_presets = (Get-Prop $script:Config 'keyboard_presets'); keyboard_keys = @(foreach ($l in $KbdLights) { [ordered]@{ id = [int]$l[1]; name = $KbdNames[[int]$l[1]] } }) }); return }
        if ($method -eq 'POST' -and $path -eq '/api/keys') { Send-LightResponse $ctx (Invoke-Keys (ConvertFrom-Body $bodyText)) $failsBefore; return }
        if ($path -eq '/api/rainbow-wave') {
            $deny = Test-VoiceLocalRequest $req
            if ($deny) { Send-Json $ctx @{ ok = $false; error = $deny } 403; return }
            if ($method -ne 'POST') { Send-Json $ctx @{ ok = $false; error = '彩虹波动接口只支持 POST' } 405; return }
            Invoke-RainbowWave $ctx $bodyText; return
        }
        if ($method -eq 'POST' -and $path -eq '/api/shutdown') {
            $deny = Test-VoiceLocalRequest $req
            if ($deny) { Send-Json $ctx @{ ok = $false; error = $deny } 403; return }
            Send-Json $ctx @{ ok = $true; message = '正在退出' }
            $script:ShutdownRequested = $true; return
        }
        Send-Json $ctx @{ ok = $false; error = "没有这个接口：$method $path" } 404
    } catch {
        Write-StudioLog "[请求错误] $method $path : $_"
        try { Send-Json $ctx @{ ok = $false; error = "$_" } 400 } catch {}
    }
}

# ---------------- 启动 ----------------
$cfgErrors = Test-Config $script:Config
if ($cfgErrors.Count -gt 0) { Write-StudioLog ("配置文件有问题：" + ($cfgErrors -join '；')) }
Read-ShortcutDoc
if ($script:ShortcutError) { Write-StudioLog "快捷键文件：$($script:ShortcutError)" } else { Write-StudioLog ("快捷键文件：已载入 " + @(Get-Prop $script:ShortcutDoc 'apps').Count + " 个软件") }
if (Test-Path $StopFlag) { Remove-Item $StopFlag -Force }
if ($DetectOnly) {
    Get-HardwareInfo | ConvertTo-Json -Depth 6
    exit 0
}
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
try { $listener.Start() } catch { Write-StudioLog "无法监听 127.0.0.1:$Port ：$_"; exit 3 }
Set-Content -Path $PidFile -Value $PID -Encoding ASCII
Write-StudioLog ("机型识别：{0}（{1}），键盘设备 #{2}，机身灯 {3}，触控板 {4}" -f $script:DeviceProfileId, $script:HwProfile.label, $script:KbdDev, $script:HasChassis, $script:HasTouchpad)
Write-StudioLog "控制台已启动 http://127.0.0.1:$Port/  PID=$PID"
if (-not $NoBrowser) { Start-Process "http://127.0.0.1:$Port/" }

# MaxMinutes <= 0（默认）表示不限时，不再有 12 小时自动退出；测试仍可传 -MaxMinutes 2/3/4
$deadline = $null
if ($MaxMinutes -gt 0) { $deadline = (Get-Date).AddMinutes($MaxMinutes) }
$pending = $listener.BeginGetContext($null, $null)
try {
    while (-not $script:ShutdownRequested) {
        $waitMs = if ($PendingBodies.Count -or $script:DeathRun -or $script:Mode -in @('anim_scanner','anim_wave','skill_watcher','wow_beacon')) { 2 } else { 30 }
        if ($pending.AsyncWaitHandle.WaitOne($waitMs)) {
            $ctx = $listener.EndGetContext($pending)
            Start-Request $ctx
            if (-not $script:ShutdownRequested) { $pending = $listener.BeginGetContext($null, $null) }
        }
        if ($PendingBodies.Count) { Step-RequestBodies }
        if ($script:ShutdownRequested) { break }
        if ($script:DeathRun) { Step-DeathCurtain }
        if (-not $script:DeathRun -and $script:FxQueue.Count -gt 0) {
            try { [void](Invoke-Fx $script:FxQueue.Dequeue()) }
            catch { Write-StudioLog "[游戏] 已跳过失败的事件：$_" }
        } else { Step-Mode }
        if ($null -ne $deadline -and (Get-Date) -gt $deadline) { Write-StudioLog '到达 MaxMinutes，自动退出'; break }
        if (Test-Path $StopFlag) { Write-StudioLog '发现 studio_stop.flag，退出'; break }
    }
} finally {
    if ($script:DeathRun) { Stop-DeathCurtain }
    try { $listener.Stop(); $listener.Close() } catch {}
    # 退出时不再把整机写成黑色：停在 YMCC 最后写下的颜色，交还给 AWCC / Windows 灯光；
    # 只熄灭适配工具点亮过的测试灯珠。YMCC 没有已验证的办法让 AWCC 重新绘制主题。
    try { $script:Mode = 'idle'; $script:FxQueue.Clear() } catch {}
    try {
        $pc = Clear-ProbeLitLights $null
        Write-StudioLog "退出：停止写灯，交还灯光控制$(if (-not $pc.Ok) { '；测试灯珠未熄灭：' + $pc.Error })"
    } catch {}
    if (Test-Path $PidFile) { Remove-Item $PidFile -Force -ErrorAction SilentlyContinue }
    if (Test-Path $StopFlag) { Remove-Item $StopFlag -Force -ErrorAction SilentlyContinue }
    Write-StudioLog "控制台已退出；灯控调用 $($script:Cli.calls) 次，失败 $($script:Cli.fails) 次"
}
