@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
echo [qingjuan] Starting local MySQL and XZS Web (legacy entry Start-Local.cmd)...
call "%ROOT%xzs-local\Start-Xzs.cmd" -NoPause %*
if errorlevel 1 (
  echo [qingjuan] Startup failed. See messages above.
  pause
  exit /b 1
)
echo [qingjuan] Startup finished. Actual URLs are printed above (local student/admin and Pad LAN student URL).
exit /b 0
