@echo off
rem Pruefe-NinjaOne-Lesezugang V1.0 - startet die Pruefung per UAC (gleiches Admin-Konto wie Script 2)
copy /y "%~dp0Pruefe-NinjaOne-Lesezugang_V1.0.ps1.txt" "%TEMP%\Pruefe-NinjaOne-Lesezugang.ps1" >nul
powershell.exe -NoProfile -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "%TEMP%\Pruefe-NinjaOne-Lesezugang.ps1"')"
