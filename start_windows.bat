@echo off
rem Starts the Balaka Water Access app and opens it in the browser.
rem Keep this window open while presenting. Close it to stop the app.
cd /d "%~dp0"
title Balaka Water Access - running on http://localhost:5001
if not exist ".venv\Scripts\python.exe" (
  echo Run setup_windows.bat first.
  pause
  exit /b 1
)
if not exist "backend\.env" (
  echo backend\.env is missing. Run setup_windows.bat first.
  pause
  exit /b 1
)
echo Starting... the browser opens in a few seconds at http://localhost:5001
echo Keep this window open. Close it to stop the app.
start "" cmd /c "timeout /t 4 >nul & start http://localhost:5001"
".venv\Scripts\python.exe" backend\app.py
pause
