@echo off
chcp 65001 >nul
setlocal
set "ROOT=%~dp0"
echo [home-quiz] 正在启动本地 MySQL 与学之思 Web 服务...
call "%ROOT%xzs-local\Start-Xzs.cmd"
if errorlevel 1 (
  echo [home-quiz] 启动失败，请检查上方错误信息。
  pause
  exit /b 1
)
echo [home-quiz] 本地服务已就绪：
echo   学生端: http://127.0.0.1:8000/student/index.html
echo   管理端: http://127.0.0.1:8000/admin/index.html
exit /b 0
