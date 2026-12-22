@echo off
setlocal
set "XZS_LAUNCHER=%~dp0Start-Xzs.ps1"
powershell.exe -NoLogo -NoProfile -Command "$pwsh=Get-Command pwsh.exe -ErrorAction SilentlyContinue; if($pwsh){$exe=$pwsh.Source}else{$exe=Get-AppxPackage -Name 'OpenAI.CodexPrimaryRuntime*' | Sort-Object Version -Descending | ForEach-Object {Join-Path $_.InstallLocation 'dependencies\native\powershell\pwsh.exe'} | Where-Object {Test-Path -LiteralPath $_} | Select-Object -First 1}; if(!$exe){Write-Error 'PowerShell 7 not found'; exit 1}; & $exe -NoLogo -NoProfile -File $env:XZS_LAUNCHER; exit $LASTEXITCODE"
if errorlevel 1 (
  pause
  exit /b 1
)
start "" "http://127.0.0.1:8000/student"
