@echo off
set LINK=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\ROG 外设电量.lnk
if exist "%LINK%" (del "%LINK%" && echo Removed startup shortcut.) else (echo No startup shortcut found.)
pause
