@echo off
setlocal
set "SCRIPT=%~dp0start-magpie.ps1"
if "%~1"=="" (
  rem Double-click: run in this window; Ctrl+C or closing the window stops magpie.
  powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" run
  exit /b %ERRORLEVEL%
)
if /i "%~1"=="run" (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" run %2 %3 %4
  exit /b %ERRORLEVEL%
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
if /i "%~1"=="status" pause
