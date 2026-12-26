# 离线：只提取指定函数，灯控和设备检查均由本文件模拟。不要启动服务。
$ErrorActionPreference = 'Stop'
$file = Join-Path $PSScriptRoot '..\AlienFX-Studio.ps1'
$tokens = $errors = $null
$tree = [Management.Automation.Language.Parser]::ParseFile($file,[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw $errors[0] }
$wanted = 'Step-Shortcuts','Send-Frame','Copy-Frame','Set-FrameZone','ConvertTo-Rgb','Stop-RainbowConflicts','Invoke-Shortcuts'
foreach ($fn in $tree.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $wanted -contains $n.Name},$true)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Get-ShortcutApp { return @{ name='test' } }
function Get-ShortcutsResponse { return @{} }
function Get-ModifierMask { return $script:held }
function Get-ModifierName { return 'test' }
function Get-Prop($obj,$key) { return $obj[$key] }
function Build-ShortcutLayout($app,$mask) {
    $col = if ($mask) { '#112233' } else { '#445566' }
    return @{ keys=@{ '42'=$col }; layer='test' }
}
function Start-Mode($name) { $script:Mode=$name; $script:ModeState=@{}; $script:ModeDirty=$true }
function Update-DeviceBinding([switch]$Force) { return $false }
function Add-EventLog {}
function Register-LightResult {}
function Register-WriteOutcome {}
function Add-WriteReason {}
function Clear-RainbowBeforeWrite($items,$frame) {
    foreach ($entry in $items) { if ($entry[0] -ne 1) { throw 'chassis touched' } }
    return @{}
}
function Invoke-AA16250Lights($Items,[switch]$DryRun,[switch]$ForceClearKbdGlobal,$Tag) {
    if ($Items.Count -ne $KbdLights.Count) { throw 'partial keyboard' }
    $script:calls++
    $script:globalReset = [bool]$ForceClearKbdGlobal
    return @{ ExitCode=$script:exitValue; Count=$Items.Count; Ms=1 }
}
function Assert-State($condition,$message) { if (-not $condition) { throw $message } }
$ShortcutDoc=@{base_color='#0B1420'}
$KbdDev=1
$KbdLights=@(@(1,42),@(1,43),@(1,62))
$AllLights=$KbdLights + ,@(0,31)
$ZoneLights=@{keyboard_all=$KbdLights}
$Frame=@{'0:31'=@(7,8,9)}
$Sent=@{}
$RainbowStarted=$true
$RainbowOn=@{keyboard=$false;touchpad=$true}
$RainbowChassisZones=@('touchpad')
$FxQueue=New-Object System.Collections.Queue
$RainbowModeNames=@{shortcuts='test'}
$WriteReport=@{}
$calls=0; $exitValue=0; $held=0
[void](Invoke-Shortcuts @{action='apply';id='test'})
Assert-State ($calls -eq 1 -and $globalReset) 'apply'
1..20 | ForEach-Object { Step-Shortcuts }
Assert-State ($calls -eq 1) 'duplicate or idle write'
$Frame['0:31']=@(50,60,70)
$held=1
Step-Shortcuts
Assert-State ($calls -eq 2 -and !$globalReset -and $Frame['1:42'][0] -eq 17 -and $Frame['0:31'][0] -eq 50) 'layer'
$held=0
Step-Shortcuts
Assert-State ($calls -eq 3 -and !$globalReset -and $Frame['1:42'][0] -eq 68) 'release'
$KbdDev=2
Step-Shortcuts
Assert-State ($calls -eq 4 -and $globalReset) 'rebind'
$exitValue=42; $held=2
1..20 | ForEach-Object { Step-Shortcuts }
Assert-State ($calls -eq 5 -and $ModeInfo.lastExit -eq 42) 'failure retry loop'
$exitValue=0
[void](Invoke-Shortcuts @{action='apply';id='test'})
Assert-State ($calls -eq 6 -and $ModeInfo.lastExit -eq 0) 'manual reapply'
$stopped=Stop-RainbowConflicts -ChassisOnly
Assert-State ($Mode -eq 'shortcuts' -and $stopped.Count -eq 0) 'chassis rainbow'
[void](Stop-RainbowConflicts)
Assert-State ($Mode -eq 'idle') 'keyboard rainbow'
Write-Output 'PASS shortcut coexistence'
