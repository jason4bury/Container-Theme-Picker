@echo off
rem Container Theme Picker - double-click to start it.
rem Each time, this makes (or refreshes) the Container Theme Picker shortcut in this folder and in the Start menu,
rem then starts Container Theme Picker from it. After the first run you can use the shortcut, the Start menu or
rem a pinned taskbar button instead: they start Container Theme Picker without a console window.
rem The execution-policy bypass applies to Container Theme Picker's own run only; no Windows settings are changed.
rem If Container Theme Picker doesn't open, run   "Container Theme Picker.cmd" debug   to start it in this window and see any errors.
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if /i "%~1"=="debug" (
    "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Container-Theme-Picker.ps1"
    pause
    exit /b
)
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0New-ContainerThemePickerShortcut.ps1" -Launch
if errorlevel 1 pause
