@echo off
rem YMCC launcher entry. ASCII only, so it works on any Windows code page. Chinese text is printed by app\YMCC-Launcher.ps1.
setlocal
title YMCC
if not exist "%~dp0app\YMCC-Launcher.ps1" goto notextracted
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0app\YMCC-Launcher.ps1" %*
exit /b %errorlevel%
:notextracted
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$m=-join([char[]](0x8BF7,0x5148,0x628A,0x538B,0x7F29,0x5305,0x6574,0x4E2A,0x89E3,0x538B,0x51FA,0x6765,0xFF0C,0x518D,0x6253,0x5F00,0x89E3,0x538B,0x540E,0x7684,0x6587,0x4EF6,0x5939,0xFF0C,0x53CC,0x51FB,0x91CC,0x9762,0x7684,0x542F,0x52A8,0x6587,0x4EF6,0x3002)); try{[Console]::OutputEncoding=[Text.Encoding]::UTF8}catch{}; Write-Host ''; Write-Host $m; Write-Host ''"
pause
exit /b 1
