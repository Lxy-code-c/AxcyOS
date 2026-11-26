@echo off
chcp 65001 >nul
setlocal
cd /d "%~dp0"

if exist "AxcyOS.exe" goto run
echo   First run: compiling the launcher (one time, a few seconds)...
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0tools\build-exe.ps1"

:run
if exist "AxcyOS.exe" (
  start "" "AxcyOS.exe"
  exit /b 0
)

echo   Compiling failed, starting the window directly instead.
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0src\AxcyOS-Gui.ps1"
exit /b 0
