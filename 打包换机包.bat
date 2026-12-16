@echo off
chcp 65001 >nul
rem ==========================================================
rem  Pack the Fuchuang tool into a portable zip
rem  (includes the bundled ffmpeg so it works on a new PC)
rem ==========================================================
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Pack.ps1"
echo.
pause
