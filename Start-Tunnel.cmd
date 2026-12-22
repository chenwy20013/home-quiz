@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
set "XZS_LAUNCHER=%ROOT%xzs-local\Start-Xzs.ps1"
set "CLOUDFLARED=%ROOT%xzs-local\cloudflared.exe"

if not exist "%CLOUDFLARED%" (
  echo [home-quiz] 未找到 %CLOUDFLARED%
  pause
  exit /b 1
)

echo [home-quiz] 1/2 正在启动本地 MySQL 与学之思 Web 服务...
powershell.exe -NoLogo -NoProfile -Command "$pwsh=Get-Command pwsh.exe -ErrorAction SilentlyContinue; if($pwsh){$exe=$pwsh.Source}else{$exe=Get-AppxPackage -Name 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | ForEach-Object {Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe'} | Where-Object {Test-Path -LiteralPath $_} | Select-Object -First 1}; if(!$exe){Write-Error 'PowerShell 7 not found'; exit 1}; & $exe -NoLogo -NoProfile -File $env:XZS_LAUNCHER; exit $LASTEXITCODE"
if errorlevel 1 (
  echo [home-quiz] 本地服务启动失败，已中止隧道启动。
  pause
  exit /b 1
)

echo.
echo [home-quiz] 2/2 正在直连启动 Cloudflare 临时公网隧道（按 Ctrl+C 可随时关闭外网访问）...
echo [home-quiz] 提示：生成 https://xxxx.trycloudflare.com 后，请分享：
echo   学生端: https://xxxx.trycloudflare.com/student/index.html
echo   管理端: https://xxxx.trycloudflare.com/admin/index.html
echo.
set "HTTP_PROXY="
set "HTTPS_PROXY="
set "ALL_PROXY="
"%CLOUDFLARED%" tunnel --url http://127.0.0.1:8000 --protocol http2
pause
