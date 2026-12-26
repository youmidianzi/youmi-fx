# 从服务脚本读取纯键位和颜色函数，离线验证三个机型，不调用灯控。
$ErrorActionPreference = 'Stop'
$dir = Split-Path $PSScriptRoot
$ShortcutFile = Join-Path $dir 'shortcut_profiles.json'
$errors = $tokens = $null
$tree = [Management.Automation.Language.Parser]::ParseFile((Join-Path $dir 'AlienFX-Studio.ps1'),[ref]$tokens,[ref]$errors)
if ($errors.Count) { throw $errors[0] }
$names = 'Get-Prop Read-JsonFile Read-ShortcutDoc Test-ShortcutDoc Get-ShortcutApp Get-ShortcutKeyIds Get-ShortcutModifierIds Get-ShortcutGroupColor Get-ShortcutModifierColor Get-ModifierName ConvertTo-ModifierMask Build-ShortcutLayout ConvertTo-Rgb' -split ' '
foreach ($fn in $tree.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $names -contains $n.Name},$true)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
Read-ShortcutDoc
if ($ShortcutError) { throw $ShortcutError }
$src = Get-Content -Raw -Encoding UTF8 (Join-Path $dir 'AlienFX-Studio.ps1')
$G16KeyIds = [int[]]([regex]::Match($src,'G16KeyIds = @\(([0-9,]+)\)').Groups[1].Value.Split(','))
$wide = [int[]]([regex]::Match($src,'AA18KeyIds = @\(([0-9,]+)\)').Groups[1].Value.Split(','))
$normal = (Get-Content -Raw -Encoding UTF8 (Join-Path $dir 'aa16250_zones.json')|ConvertFrom-Json).zones.keyboard_all.lights.id
$count = 0
foreach ($app in $ShortcutDoc.apps) {
    if ((Get-ShortcutApp $app.id).name -ne $app.name) { throw $app.id }
    foreach ($profile in 'a51','aa18250','g16_7630') {
        $KbdIds = if ($profile -eq "aa18250") { $wide } else { $normal }
        foreach ($mask in 0..7) {
            $lay = Build-ShortcutLayout $app $mask $profile
            if ($app.order -gt 8) {
                foreach ($entry in $lay.legend) {
                    if (!$entry.lit -and !($profile -eq 'g16_7630' -and $entry.key -in 'Space','Up')) { throw "$($app.id) $profile $mask $($entry.key)" }
                }
                if ($app.keepSingle -and $mask -eq 2 -and $lay.keys.Count -lt 5) {throw "lost movement $($app.id)"}
            }
            $count++
        }
    }
}
$KbdIds=$normal
$hd=Build-ShortcutLayout (Get-ShortcutApp 'hd') 1 'a51'
if (($hd.legend | Where-Object key -eq 'W').label -ne '指令上' -or !$hd.keys.Contains('65')) {throw '覆盖失败'}
"PASS $count 个预设图层（$($ShortcutDoc.apps.Count) 套 × 3 机型 × 8 层）"
