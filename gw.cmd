@echo off
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0gw.ps1" %*
exit /b %ERRORLEVEL%
