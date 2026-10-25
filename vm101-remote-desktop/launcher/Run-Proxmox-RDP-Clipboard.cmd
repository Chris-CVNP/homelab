@echo off
setlocal
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0Proxmox-RDP-Clipboard.ps1"
if errorlevel 1 echo.
if errorlevel 1 echo The clipboard launcher stopped with an error. Read the message above.
if errorlevel 1 pause
endlocal
