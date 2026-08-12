@echo off
setlocal
chcp 65001 >nul
title Stardew Valley Save Sync (GUI)
where pwsh >nul 2>nul
if %errorlevel%==0 (
  start "" pwsh -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0StardewSaveSync-GUI.ps1"
) else (
  start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0StardewSaveSync-GUI.ps1"
)
exit /b
