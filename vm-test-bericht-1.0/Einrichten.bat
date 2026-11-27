@echo off
rem Patch Pilot Bericht 1.0 + Konsole 0.3.0 - Einrichtung per Doppelklick
rem Startet PatchPilot-Bericht\Bericht-Einrichten.ps1. Es fragt per UAC nach Administratorrechten.
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0PatchPilot-Bericht\Bericht-Einrichten.ps1"
