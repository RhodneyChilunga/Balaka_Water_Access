@echo off
rem ===========================================================================
rem  setup_windows.bat - one-time setup of the Balaka Water Access app on Windows
rem
rem  Before running it, install (see docs\INSTALL_CLIENT.md):
rem    1. PostgreSQL 16 or 17 (remember the password you give the "postgres" user)
rem    2. PostGIS for that PostgreSQL (Stack Builder, Spatial Extensions)
rem    3. Python 3.10+ (tick "Add python.exe to PATH")
rem
rem  What it does:
rem    - restores the ready-made database (database\balaka_water.dump)
rem    - writes backend\.env with your connection settings
rem    - creates .venv and installs the Python packages
rem
rem  Run it again at any time to RESET the demo data (removes test points,
rem  inspections and reports). The Python step is skipped if already done.
rem ===========================================================================
setlocal
cd /d "%~dp0"
title Balaka Water Access - setup
set "DB=balaka_water"

echo.
echo  ==== Balaka Water Access - setup ====
echo.

rem ---- 1. Find the PostgreSQL programs -------------------------------------
set "PGBIN="
for /d %%D in ("C:\Program Files\PostgreSQL\*") do (
  if exist "%%~D\bin\pg_restore.exe" set "PGBIN=%%~D\bin\"
)
if not defined PGBIN (
  where pg_restore >nul 2>&1
  if errorlevel 1 (
    echo  [ERROR] PostgreSQL was not found in "C:\Program Files\PostgreSQL".
    echo          Install PostgreSQL 16 or 17 first. See docs\INSTALL_CLIENT.md
    goto :fail
  )
)
set "PSQL=%PGBIN%psql.exe"
set "PGRESTORE=%PGBIN%pg_restore.exe"
echo  PostgreSQL programs: %PGBIN%

rem ---- 2. Connection details -----------------------------------------------
set "PGHOST=localhost"
set "PGPORT=5432"
set "PGUSER=postgres"
set "PGPASSWORD="
set /p "PGPASSWORD= Password of the PostgreSQL user postgres (chosen when installing): "
set /p "PGPORT= PostgreSQL port [press Enter for 5432]: "

"%PSQL%" -d postgres -Atc "SELECT 1" >nul 2>&1
if errorlevel 1 (
  echo.
  echo  [ERROR] Could not connect to PostgreSQL. Check the password and that the
  echo          PostgreSQL service is running ^(Windows Services^).
  goto :fail
)

rem ---- 3. Is PostGIS installed? ---------------------------------------------
set "HASGIS=0"
for /f "usebackq delims=" %%A in (`call "%PSQL%" -d postgres -Atc "SELECT count(*) FROM pg_available_extensions WHERE name='postgis'"`) do set "HASGIS=%%A"
if not "%HASGIS%"=="1" (
  echo.
  echo  [ERROR] PostGIS is not installed for this PostgreSQL.
  echo          Open "Application Stack Builder" from the Start menu, choose your
  echo          PostgreSQL, then Spatial Extensions, then PostGIS. Then run this again.
  goto :fail
)

rem ---- 4. Create the database and restore the backup ------------------------
echo.
echo  Creating database %DB% (an old copy is replaced)...
"%PSQL%" -q -d postgres -c "DROP DATABASE IF EXISTS %DB% WITH (FORCE);" || goto :fail
"%PSQL%" -q -d postgres -c "CREATE DATABASE %DB%;" || goto :fail
"%PSQL%" -q -d %DB% -c "CREATE EXTENSION IF NOT EXISTS postgis;" || goto :fail
"%PSQL%" -q -d postgres -c "ALTER DATABASE %DB% SET jit = off;"

echo  Restoring data (takes a few seconds)...
"%PGRESTORE%" --no-owner --no-privileges -d %DB% "database\balaka_water.dump" 2>restore_log.txt

set "NWP=0"
for /f "usebackq delims=" %%A in (`call "%PSQL%" -d %DB% -Atc "SELECT count(*) FROM water_points"`) do set "NWP=%%A"
if not "%NWP%"=="162" (
  echo  [ERROR] The restore did not work. Details are in restore_log.txt
  goto :fail
)
del restore_log.txt >nul 2>&1
echo  Database ready: %NWP% water points.

rem ---- 5. Write backend\.env (delayed expansion keeps special characters) ----
setlocal EnableDelayedExpansion
> "backend\.env" (
  echo # Written by setup_windows.bat. Do not share or commit this file.
  echo PGDATABASE=%DB%
  echo PGHOST=!PGHOST!
  echo PGPORT=!PGPORT!
  echo PGUSER=!PGUSER!
  echo PGPASSWORD="!PGPASSWORD!"
  echo PORT=5001
)
endlocal
echo  Settings saved in backend\.env

rem ---- 6. Python environment -------------------------------------------------
if exist ".venv\Scripts\python.exe" (
  echo  Python environment already exists - skipped.
  goto :done
)
set "PY="
where py >nul 2>&1 && set "PY=py -3"
if not defined PY (
  python -c "import sys" >nul 2>&1 && set "PY=python"
)
if not defined PY (
  echo  [ERROR] Python was not found. Install Python 3.10+ and tick "Add python.exe to PATH".
  goto :fail
)
echo  Creating Python environment and installing packages...
%PY% -m venv .venv || goto :fail
".venv\Scripts\python.exe" -m pip install --quiet --upgrade pip
".venv\Scripts\python.exe" -m pip install --quiet -r backend\requirements.txt || goto :fail

:done
echo.
echo  ==== Setup finished. Double-click start_windows.bat to run the app. ====
echo.
pause
exit /b 0

:fail
echo.
echo  Setup stopped. Fix the problem above and run setup_windows.bat again.
echo.
pause
exit /b 1
