@echo off
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -File "%~dp0LanProxy.ps1" -Mode Restore
if errorlevel 1 (pause & exit /b 1)
timeout /t 5 >nul
