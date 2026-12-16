@echo off
chcp 65001 >nul
rem ==========================================================
rem  Remove the KanPian right-click menu entries
rem  (HKCU only, no admin needed)
rem ==========================================================
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-Shell.ps1" -Uninstall
echo.
pause
