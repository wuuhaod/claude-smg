@echo off
rem Windows 包装器：调用同目录 gw.ps1 并透传全部参数。
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0gw.ps1" %*
exit /b %ERRORLEVEL%
