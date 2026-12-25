# YMCC-Launcher.ps1
# 「双击启动 YMCC.cmd」调用本脚本：检查是否已在运行、启动本地服务、打开页面，并用中文提示下一步。
# 只访问 http://127.0.0.1:18751/ ，不结束任何不是本脚本启动的进程。
param([Parameter(ValueFromRemainingArguments = $true)][string[]]$StudioArgs)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch {}

$here = $PSScriptRoot
$studio = Join-Path $here 'AlienFX-Studio.ps1'
$port = 18751
$url = "http://127.0.0.1:$port/"

function Say([string]$text, [string]$color = 'Gray') { Write-Host $text -ForegroundColor $color }
function Pause-Window { Write-Host ''; try { [void](Read-Host '按回车键关闭这个窗口') } catch {} }

Say ''
Say '  YMCC 有米控制中心 · 有米电子 · youmidianzi.com' 'Cyan'
Say ''

if (-not (Test-Path -LiteralPath $studio)) {
    Say '  没有找到 YMCC 的程序文件。' 'Yellow'
    Say '  请先把压缩包整个解压出来，再打开解压后的文件夹，双击「双击启动 YMCC」。' 'Yellow'
    Pause-Window
    exit 1
}

function Test-PortOpen {
    $c = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $c.BeginConnect('127.0.0.1', $port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(600)) { return $false }
        $c.EndConnect($iar)
        return $true
    } catch { return $false } finally { $c.Close() }
}

# 返回 'ymcc'（确认是 YMCC）、'other'（端口被别的程序占用）或 'closed'（没有程序在监听）
function Get-PortOwner {
    if (-not (Test-PortOpen)) { return 'closed' }
    try {
        $req = [System.Net.HttpWebRequest]::Create("http://127.0.0.1:$port/api/status")
        $req.Proxy = $null
        $req.Timeout = 3000
        $req.ReadWriteTimeout = 3000
        $resp = $req.GetResponse()
        try {
            $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
            $text = $sr.ReadToEnd()
        } finally { $resp.Close() }
        $j = $text | ConvertFrom-Json
        if ($j -and $j.ok -eq $true -and [string]$j.app -eq 'YMCC') { return 'ymcc' }
        return 'other'
    } catch { return 'other' }
}

function Open-Page([string]$hash = '') { Start-Process ($url + $hash) }

$owner = Get-PortOwner
if ($owner -eq 'ymcc') {
    Say '  YMCC 已经在运行，正在打开页面……' 'Green'
    Open-Page
    Start-Sleep -Milliseconds 1200
    exit 0
}
if ($owner -eq 'other') {
    Say "  端口 $port 被另一个程序占用了，YMCC 无法启动。" 'Yellow'
    Say '  请重新启动电脑后再双击「双击启动 YMCC」。如果仍然这样，请联系有米电子。' 'Yellow'
    Pause-Window
    exit 2
}

Say '  正在启动 YMCC，浏览器稍后会自动打开页面……'
Say '  使用期间请不要关闭这个窗口；要退出时，在页面右上角点「一键退出」，这个窗口会自己关闭。'
Say ''

$argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $studio + '"'))
if ($StudioArgs) { $argList += $StudioArgs }
$code = 0
try {
    $p = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argList -WorkingDirectory $here -NoNewWindow -PassThru -Wait
    $code = $p.ExitCode
} catch {
    Say '  YMCC 没能启动。' 'Yellow'
    Say "  原因：$($_.Exception.Message)" 'Yellow'
    Say '  请再双击一次「双击启动 YMCC」。' 'Yellow'
    Pause-Window
    exit 1
}

if ($code -eq 0) {
    # 正常退出（页面「一键退出」、网页停止或 studio_stop.flag）：窗口直接关闭
    exit 0
}

Say ''
if ($code -eq 3) {
    $owner = Get-PortOwner
    if ($owner -eq 'ymcc') {
        Say '  YMCC 已经在运行，正在打开页面……' 'Green'
        Open-Page
        Start-Sleep -Milliseconds 1200
        exit 0
    }
    Say "  端口 $port 被另一个程序占用了，YMCC 无法启动。" 'Yellow'
    Say '  请重新启动电脑后再双击「双击启动 YMCC」。如果仍然这样，请联系有米电子。' 'Yellow'
} else {
    Say '  YMCC 已停止，或者没能启动。' 'Yellow'
    Say '  请再双击一次「双击启动 YMCC」。如果还是不行，请把 app 文件夹里的 studio.log 发给有米电子。' 'Yellow'
}
Pause-Window
exit $code
