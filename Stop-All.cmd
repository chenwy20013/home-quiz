@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
set "XZS_LOCAL=%ROOT%xzs-local"
set "CLOUDFLARED=%XZS_LOCAL%\cloudflared.exe"

echo [home-quiz] Stopping local services...
if exist "%XZS_LOCAL%\Stop-Xzs.ps1" (
  powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%XZS_LOCAL%\Stop-Xzs.ps1"
) else (
  echo [home-quiz] Missing %XZS_LOCAL%\Stop-Xzs.ps1, skip MySQL/Web stop.
)

rem Stop only this project's cloudflared.exe (only when present and running)
if exist "%CLOUDFLARED%" (
  powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$cf = [IO.Path]::GetFullPath($env:CLOUDFLARED); Get-CimInstance Win32_Process -Filter \"Name='cloudflared.exe'\" | Where-Object { $_.ExecutablePath -eq $cf -or ($_.CommandLine -and $_.CommandLine.ToLower().Contains($cf.ToLower())) } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host ('[home-quiz] Stopped cloudflared.exe (PID ' + $_.ProcessId + ')') }"
)

echo [home-quiz] Stop finished.
pause
exit /b 0
