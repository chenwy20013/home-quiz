@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
if not exist "%ROOT%xzs-local\Backup-Xzs.ps1" (
  echo [home-quiz] Missing file: "%ROOT%xzs-local\Backup-Xzs.ps1". Please extract the release package completely.
  pause
  exit /b 1
)
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%ROOT%xzs-local\Backup-Xzs.ps1" %*
set "RC=%errorlevel%"
echo.
pause
exit /b %RC%
