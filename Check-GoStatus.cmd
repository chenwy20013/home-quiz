@echo off
chcp 65001 >nul
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Check-GoStatus.ps1" %*
if errorlevel 2 pause
exit /b %errorlevel%
