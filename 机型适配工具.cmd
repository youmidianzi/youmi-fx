@echo off
rem YMCC (Youmi Command Center) adapter tool - starts the local lighting studio if needed and opens http://127.0.0.1:18751/#adapter
setlocal
cd /d "%~dp0"
title YMCC
if not exist "%~dp0AlienFX-Studio.ps1" (
  echo AlienFX-Studio.ps1 not found. Please extract the whole zip first.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "try { Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:18751/api/status' -TimeoutSec 2 | Out-Null; exit 0 } catch { exit 1 }"
if errorlevel 1 (
  start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0AlienFX-Studio.ps1" -NoBrowser
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$ok = $false; for ($i = 0; $i -lt 60; $i++) { try { Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:18751/api/status' -TimeoutSec 1 | Out-Null; $ok = $true; break } catch { Start-Sleep -Milliseconds 250 } }; if ($ok) { exit 0 } else { exit 1 }"
  if errorlevel 1 (
    echo.
    echo YMCC did not start. See studio.log in this folder.
    pause
    exit /b 1
  )
)
start "" "http://127.0.0.1:18751/#adapter"
endlocal
