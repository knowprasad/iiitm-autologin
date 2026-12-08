@echo off
setlocal
set "APPDATA_UNINSTALL=%LOCALAPPDATA%\IIITM-AutoLogin\app\uninstall.ps1"
if exist "%~dp0scripts\uninstall.ps1" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\uninstall.ps1"
) else if exist "%APPDATA_UNINSTALL%" (
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%APPDATA_UNINSTALL%"
) else (
    echo IIITM-AutoLogin does not appear to be installed.
)
echo.
pause
