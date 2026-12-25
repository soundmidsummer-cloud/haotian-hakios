@echo off
setlocal
pushd "%~dp0"
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0Prepare.ps1" %*
set "rc=%errorlevel%"
popd
pause
exit /b %rc%
