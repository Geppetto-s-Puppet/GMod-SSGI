@echo off
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\build.ps1" -Force > "%~dp0build_log.txt" 2>&1
type "%~dp0build_log.txt"
pause
