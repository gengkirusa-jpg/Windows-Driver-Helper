@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0WindowsDriverHelper.ps1"
if errorlevel 1 pause
