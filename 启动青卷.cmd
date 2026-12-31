@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
if not exist "%ROOT%xzs-local\Start-Xzs.ps1" (
  echo [qingjuan] Missing file: "%ROOT%xzs-local\Start-Xzs.ps1". Please extract the release package completely.
  pause
  exit /b 1
)
call "%ROOT%xzs-local\Start-Xzs.cmd" %*
exit /b %errorlevel%
