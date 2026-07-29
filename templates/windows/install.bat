@echo off
setlocal EnableExtensions

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1"
set "RC=%ERRORLEVEL%"

if not "%RC%"=="0" (
    echo.
    echo Installation failed with exit code %RC%.
    pause
    exit /b %RC%
)

echo.
echo Installation completed. Open a new terminal before running uv.
pause
exit /b 0

