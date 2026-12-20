@echo off
setlocal
cd /d "%~dp0"
set "APP_ROOT=%~dp0"
echo Unblocking downloaded files...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath $env:APP_ROOT -Recurse -File -ErrorAction SilentlyContinue | Unblock-File -ErrorAction SilentlyContinue"
echo Creating desktop shortcut...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\install-shortcuts.ps1" %*
if errorlevel 1 (
    echo.
    echo Failed to create shortcut. See error above.
    pause
    exit /b 1
)
echo.
echo Done! Desktop shortcut "scrcpy-launcher" created.
echo Tip: Run "install-shortcuts.cmd -WithStartup" to also enable tray auto-start on login.
pause
