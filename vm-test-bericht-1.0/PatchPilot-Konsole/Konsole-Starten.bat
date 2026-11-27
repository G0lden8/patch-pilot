@echo off
rem Patch Pilot Konsole 0.3.0 - Start per Doppelklick (keine Administratorrechte noetig)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0PatchPilot-Konsole.ps1"
