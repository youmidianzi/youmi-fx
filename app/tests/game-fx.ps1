# Windows PowerShell 5.1 离线测试。只取函数定义，不执行服务入口，不连接设备。
$ErrorActionPreference = 'Stop'
$base = Split-Path $PSScriptRoot
$src = Get-Content -Raw -Encoding UTF8 (Join-Path $base 'AlienFX-Studio.ps1')
$err=$null
$ast = [Management.Automation.Language.Parser]::ParseInput($src,[ref]$null,[ref]$err)
if ($err) { throw ($err | Out-String) }
$names='New-GameKeyReports Invoke-GameLights New-RainbowReport Test-RainbowKeyboardReports Invoke-Fx New-RuleFx Invoke-GameEffect Get-GameSteps Send-Frame Copy-Frame Scale-Rgb ConvertTo-Hex ConvertTo-Rgb Set-FrameZone Get-Prop Test-Rule Get-GameRule Invoke-Simulate Test-ZoneName New-Frame' -split ' '
foreach ($fn in $ast.FindAll({param($a) $a -is [Management.Automation.Language.FunctionDefinitionAst]},$false)) {
    if ($fn.Name -in $names) { . ([scriptblock]::Create($fn.Extent.Text)) }
}
$i=$src.IndexOf('$GameRhythms = @{}')
. ([scriptblock]::Create($src.Substring($i,$src.IndexOf('function Get-GameSteps')-$i)))
function Check($ok,$why){ if (!$ok) { throw $why } }
function Resolve-RainbowKeyboard { return @{Index=3; Supported=$true; Path='mock'} }
function Get-RainbowTestHid { return @{fake=$true} }
function Update-DeviceBinding([switch]$Force) { return $false }
function Write-StudioLog($msg) { if ($msg -like '*回退*') { Write-Output $msg | Out-Host } }
function Add-EventLog {}
function Add-WriteReason {}
$WriteReport=@{}
function Register-LightResult {}
function Register-WriteOutcome {}
function Start-Sleep([int]$Milliseconds) {}
function Send-RainbowReport($path,$b) {
    Check ($path -eq 'mock') 'unexpected device'
    [void]$script:captured.Add($b)
    return !$script:failHid
}
function Invoke-AA16250Lights($Items,[switch]$DryRun,[switch]$ForceClearKbdGlobal,$Tag) {
    foreach ($it in $Items) {
        if ($it[0] -eq 1) { $script:cliKeys++ }
        if ($it[0] -eq 0 -and $it[1] -eq 27) { throw 'power' }
    }
    return [pscustomobject]@{ Count=$Items.Count; ExitCode=0; Ms=0 }
}
$script:captured=New-Object System.Collections.ArrayList
$DeviceProfileId='a51'; $KbdDev=3; $AA16250ChassisDev=0; $AA16250Cli='not-a-real-device.exe'
$RainbowOn=@{keyboard=$false}; $Sent=@{}; $cliKeys=0
$z=(Get-Content -Raw -Encoding UTF8 (Join-Path $base 'aa16250_zones.json')|ConvertFrom-Json).zones
$KbdIds=@($z.keyboard_all.lights.id)
$KbdLights=New-Object System.Collections.ArrayList
foreach ($id in $KbdIds) { [void]$KbdLights.Add(@(1,$id)) }
$AllLights=@($KbdLights)+@(@(0,27),@(0,31))
$ZoneLights=@{all=$AllLights;keyboard_all=$KbdLights;power=, @(0,27);touchpad=, @(0,31)}
$ZoneNames=@($ZoneLights.Keys)
$Frame=New-Frame
foreach ($k in @($Frame.Keys)) { $Frame[$k]=@(7,8,9) }
$rule=@{label='被闪光弹';color='#ffffff';flashes=3;holdMs=120;zones=@('all')}
$Config=@{game_rules=@{cs2=@{flashbang=$rule}}}
$result=Invoke-Simulate @{game='cs2';event='flashbang'}
Check ($result.allExitZero -and $result.cliCalls -eq 4 -and $cliKeys -eq 0) 'burst'
Check ($script:captured.Count -eq 44) "packet count $($script:captured.Count)"
for ($j=0;$j -lt 4;$j++){
    $seq=$script:captured[($j*11)..($j*11+10)]
    Check (($seq[0][1],$seq[1][1],$seq[9][2],$seq[10][1] -join ',') -eq '148,147,19,139') 'commit'
    $found=@()
    foreach ($b in $seq[2..8]){
        Check ($b.Length -eq 64 -and $b[0] -eq 204 -and $b[1] -eq 140 -and $b[2] -eq 2) 'header'
        for ($p=4;$p -lt 64;$p+=4) {
            if (!$b[$p]) {continue}
            $found+=($b[$p]-1)
            Check ($b[$p+1] -eq @(255,92,33,7)[$j]) 'brightness'
        }
    }
    Check (($found -join ',') -eq ($KbdIds -join ',')) 'key coverage'
}
Check (($Frame['1:0'] -join ',') -eq '7,8,9') 'restore'
$script:captured.Clear()
$preview=@{color='#334455';flashes=1;holdMs=0;zones=@('touchpad')}
$r=Invoke-Simulate @{game='cs2';event='flashbang';preview=$preview}
Check (!$script:captured.Count -and $r.color -eq '#334455' -and $rule.color -eq '#ffffff') 'preview'
$r=Invoke-Simulate (@{game='cs2';event='flashbang';preview=$preview}|ConvertTo-Json -Depth 5|ConvertFrom-Json)
Check ($r.color -eq '#334455') 'JSON preview'
$AA16250KeyboardOnly=$true
$r=Invoke-Simulate @{game='cs2';event='flashbang';preview=$preview}
Check (!$r.allExitZero -and $WriteReport.failed) 'no available zones'
$AA16250KeyboardOnly=$false
$preview.flashes=11
$rejected=$false
try { Invoke-Simulate @{game='cs2';event='flashbang';preview=$preview} } catch { $rejected=$true }
Check $rejected 'invalid preview'
$failHid=$true
$r=Invoke-Simulate @{game='cs2';event='flashbang'}
Check ($cliKeys -eq 368 -and $script:captured.Count -eq 1 -and $r.allExitZero) "fallback $cliKeys"
$script:captured.Clear()
foreach ($profile in 'aa18250','g16_7630','a51') {
    $DeviceProfileId=$profile; $DryRun=$profile -eq 'a51'
    $r=Invoke-Simulate @{game='cs2';event='flashbang'}
    Check (!$script:captured.Count -and $r.allExitZero) $profile
}
foreach ($style in $GameRhythms.Values) {
    $steps=@(Get-GameSteps $style 3 120)
    Check ($steps.Count -ge 3) $style
    foreach ($step in $steps){ Check ($step.level -ge 0 -and $step.level -le 1 -and $step.ms -ge 0) 'step' }
}
'PASS 游戏节奏、模拟参数、92 键整帧、亮度衰减、恢复、兼容回退与设备隔离'


