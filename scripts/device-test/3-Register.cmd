@echo off
setlocal
pushd "%~dp0"
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Haotian.ps1" -Mode Boot -Profile Register
set "rc=%errorlevel%"
popd
pause
exit /b %rc%
