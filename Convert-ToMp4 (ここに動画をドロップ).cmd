@echo off
rem ============================================================
rem  Drag & drop video files or folders onto this file to
rem  convert them to mp4 with near-lossless quality.
rem  (ASCII-only body on purpose: Japanese text here can make
rem   cmd.exe misparse and close instantly.)
rem ============================================================

if not "%~1"=="" goto run

echo.
echo   Drop video file(s) or folder(s) onto this .cmd to convert.
echo.
pause
exit /b

:run
rem  NOTE: pass dropped paths positionally (no -Paths). A named array
rem  parameter would only bind the first item when space-separated.
rem  -Recurse so that dropped folders are scanned including subfolders.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Convert-ToMp4.ps1" -Recurse %*
set "rc=%ERRORLEVEL%"
echo.
echo   ---- finished (exit code %rc%) ----
pause
exit /b %rc%
