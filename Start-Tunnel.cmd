@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
set "XZS_LOCAL=%ROOT%xzs-local"
set "XZS_LAUNCHER=%ROOT%xzs-local\Start-Xzs.ps1"
set "CLOUDFLARED=%ROOT%xzs-local\cloudflared.exe"

if not exist "%CLOUDFLARED%" (
  echo [home-quiz] Missing %CLOUDFLARED%
  pause
  exit /b 1
)

echo [home-quiz] 1/2 Starting local MySQL and XZS Web...
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%XZS_LAUNCHER%" -NoPause -NoOpenBrowser
if errorlevel 1 (
  echo [home-quiz] Local service startup failed; tunnel startup aborted.
  pause
  exit /b 1
)

for /f "usebackq delims=" %%P in (`powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -Command "$p = Join-Path $env:XZS_LOCAL 'application-local.properties'; $port = 8000; if (Test-Path -LiteralPath $p) { foreach ($l in [IO.File]::ReadAllLines($p)) { if ($l -match '^\s*server\.port\s*=\s*(\d+)\s*$') { $port = $Matches[1] } } }; Write-Output $port"`) do set "WEB_PORT=%%P"
if not defined WEB_PORT set "WEB_PORT=8000"

echo.
echo [home-quiz] 2/2 Starting Cloudflare quick tunnel (press Ctrl+C to stop public access)...
echo [home-quiz] After https://xxxx.trycloudflare.com is generated, share:
echo   Student: https://xxxx.trycloudflare.com/student/index.html
echo   Admin:   https://xxxx.trycloudflare.com/admin/index.html
echo.
set "HTTP_PROXY="
set "HTTPS_PROXY="
set "ALL_PROXY="
"%CLOUDFLARED%" tunnel --url http://127.0.0.1:%WEB_PORT% --protocol http2
pause
