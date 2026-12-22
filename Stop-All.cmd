@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
set "XZS_LOCAL=%ROOT%xzs-local"
set "MYSQLADMIN=%XZS_LOCAL%\mysql-8.4.13-winx64\bin\mysqladmin.exe"
set "MYSQL_INI=%XZS_LOCAL%\mysql-root.ini"

echo [home-quiz] 正在停止本项目相关进程...

powershell.exe -NoLogo -NoProfile -Command "$cf = [IO.Path]::GetFullPath($env:XZS_LOCAL + '\cloudflared.exe'); Get-CimInstance Win32_Process | Where-Object { ($_.Name -eq 'cloudflared.exe' -and $_.ExecutablePath -eq $cf) -or ($_.Name -eq 'java.exe' -and $_.CommandLine -like '*xzs-3.9.0.jar*') } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host ('Stopped ' + $_.Name + ' (PID ' + $_.ProcessId + ')') }"

if exist "%MYSQLADMIN%" if exist "%MYSQL_INI%" (
  "%MYSQLADMIN%" --defaults-extra-file="%MYSQL_INI%" --port=3308 ping >nul 2>&1
  if not errorlevel 1 (
    "%MYSQLADMIN%" --defaults-extra-file="%MYSQL_INI%" --port=3308 shutdown
    if not errorlevel 1 (
      echo 已优雅关闭本地 MySQL（端口 3308）
    ) else (
      echo [警告] MySQL 关闭命令返回异常，请检查状态。
    )
  ) else (
    echo 本地 MySQL（端口 3308）未在运行。
  )
)

echo [home-quiz] 停止流程完成。
pause
