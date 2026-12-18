@echo off
rem Windows 包装器：调用同目录 uninstall.ps1 并透传全部参数。
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0uninstall.ps1" %*
exit /b %ERRORLEVEL%
