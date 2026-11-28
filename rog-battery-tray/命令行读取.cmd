@echo off
cd /d "%~dp0"
chcp 65001 >nul
runtime\python.exe battery_backend.py --text
echo.
pause