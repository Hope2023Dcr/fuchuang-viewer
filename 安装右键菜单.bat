@echo off
chcp 65001 >nul
rem ==========================================================
rem  Add the KanPian right-click menu entries
rem  (folders + 16 image / video formats, HKCU only, no admin)
rem ==========================================================
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-Shell.ps1"
echo.
pause
