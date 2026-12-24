@echo off
rem YMCC (Youmi Command Center) launcher - starts the local lighting studio and opens http://127.0.0.1:18751/
setlocal
cd /d "%~dp0"
title YMCC
if not exist "%~dp0AlienFX-Studio.ps1" (
  echo AlienFX-Studio.ps1 not found. Please extract the whole zip first.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0AlienFX-Studio.ps1" %*
if errorlevel 1 (
  echo.
  echo YMCC exited with an error. See studio.log in this folder.
  pause
)
endlocal
