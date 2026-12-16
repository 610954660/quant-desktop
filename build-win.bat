@echo off
setlocal
chcp 65001 >nul

set "SCRIPT_DIR=%~dp0"

where pwsh >nul 2>&1
if %ERRORLEVEL% equ 0 (
  pwsh -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%scripts\build-win.ps1" %*
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%scripts\build-win.ps1" %*
)

set "EXIT_CODE=%ERRORLEVEL%"

echo %cmdcmdline% | find /i "/c" >nul
if %ERRORLEVEL% equ 0 (
  echo.
  if %EXIT_CODE% equ 0 (
    echo 构建已完成，按任意键关闭窗口...
  ) else (
    echo 构建失败（退出码 %EXIT_CODE%），按任意键关闭窗口...
  )
  pause >nul
)

exit /b %EXIT_CODE%
