@echo off
setlocal
chcp 65001 >nul
title Stardew Valley Save Sync (CLI)
where pwsh >nul 2>nul
if %errorlevel%==0 (
  pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0StardewSaveSync.ps1"
) else (
  powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0StardewSaveSync.ps1"
)
echo.
pause
