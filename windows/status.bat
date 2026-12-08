@echo off
setlocal
set "APPDATA_STATUS=%LOCALAPPDATA%\IIITM-AutoLogin\app\status.ps1"
if exist "%~dp0scripts\status.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\status.ps1"
) else if exist "%APPDATA_STATUS%" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%APPDATA_STATUS%"
) else (
    echo IIITM-AutoLogin is not installed yet. Run install.bat first.
    pause
)
