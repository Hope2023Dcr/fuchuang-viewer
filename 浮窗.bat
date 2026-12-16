@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion

rem ==========================================================
rem  Fuchuang (KanPian) - floating viewer
rem  images / videos of a folder, window stays on top of
rem  CAD / D5 / 3ds Max
rem
rem  Usage:
rem    1. double click           -> last used folder (asks once)
rem    2. drag a folder onto it  -> view that folder
rem    3. append  /small  /big   -> window size
rem ==========================================================

set "TOOL=%~dp0"
set "TARGET=%~1"
set "SIZE=1180x760"

if /i "%~1"=="/small" set "TARGET=" & set "SIZE=760x520"
if /i "%~2"=="/small" set "SIZE=760x520"
if /i "%~1"=="/big" set "TARGET=" & set "SIZE=1500x950"
if /i "%~2"=="/big" set "SIZE=1500x950"

if "%TARGET%"=="" (
  set "LASTFILE=%LOCALAPPDATA%\KanPian\last-folder.txt"
  if exist "!LASTFILE!" (
    for /f "usebackq delims=" %%A in ("!LASTFILE!") do set "TARGET=%%A"
  )
)

if "%TARGET%"=="" goto :ask
if not exist "!TARGET!" goto :ask
goto :run

:ask
echo.
echo   Fuchuang - which folder do you want to view?
echo   Drag a folder into this window and press Enter, or paste a path.
echo.
set /p "TARGET=  Folder: "
set "TARGET=%TARGET:"=%"
if "%TARGET%"=="" exit /b 1
if not exist "%TARGET%" (
  echo.
  echo   Folder not found: %TARGET%
  echo.
  pause
  exit /b 1
)

:run
set "PS1=%TOOL%start-viewer.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%PS1%" -Folder "!TARGET!" -Size %SIZE%

if errorlevel 1 (
  echo.
  echo   Failed to start. Please screenshot the message above.
  echo.
  pause
)
