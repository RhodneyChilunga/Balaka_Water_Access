#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# setup.sh - one-time setup on Linux / macOS (Windows: use setup_windows.bat)
#
# Restores the ready-made database (database/balaka_water.dump), writes
# backend/.env and installs the Python packages. Run it again to RESET the
# demo data. Needs PostgreSQL 16+ with PostGIS, and Python 3.10+.
#
# Connection settings can be given as environment variables, e.g.
#   PGUSER=postgres PGPASSWORD=secret ./setup.sh
# -----------------------------------------------------------------------------
set -euo pipefail
cd "$(dirname "$0")"
DB=${DB:-balaka_water}
export PGHOST=${PGHOST:-localhost} PGPORT=${PGPORT:-5432} PGUSER=${PGUSER:-$USER}
if [ -z "${PGPASSWORD+x}" ]; then
  read -rsp "Password for PostgreSQL user $PGUSER (Enter if none): " PGPASSWORD; echo
fi
export PGPASSWORD

psql -d postgres -Atc "SELECT 1" >/dev/null || { echo "Cannot connect to PostgreSQL as $PGUSER."; exit 1; }
[ "$(psql -d postgres -Atc "SELECT count(*) FROM pg_available_extensions WHERE name='postgis'")" = 1 ] \
  || { echo "PostGIS is not installed (Ubuntu: sudo apt install postgis)."; exit 1; }

echo "Creating database $DB (an old copy is replaced)..."
psql -q -d postgres -c "DROP DATABASE IF EXISTS $DB WITH (FORCE);"
psql -q -d postgres -c "CREATE DATABASE $DB;"
psql -q -d "$DB" -c "CREATE EXTENSION IF NOT EXISTS postgis;"
psql -q -d postgres -c "ALTER DATABASE $DB SET jit = off;"
echo "Restoring data..."
pg_restore --no-owner --no-privileges -d "$DB" database/balaka_water.dump 2>restore_log.txt || true
N=$(psql -d "$DB" -Atc "SELECT count(*) FROM water_points" 2>/dev/null || echo 0)
[ "$N" = 162 ] || { echo "Restore failed, see restore_log.txt"; exit 1; }
rm -f restore_log.txt
echo "Database ready: $N water points."

cat > backend/.env <<ENV
# Written by setup.sh. Do not share or commit this file.
PGDATABASE=$DB
PGHOST=$PGHOST
PGPORT=$PGPORT
PGUSER=$PGUSER
PGPASSWORD="$PGPASSWORD"
PORT=${PORT:-5001}
ENV
echo "Settings saved in backend/.env"

if [ ! -x .venv/bin/python ]; then
  echo "Creating Python environment..."
  python3 -m venv .venv
  .venv/bin/pip install -q -r backend/requirements.txt
fi
echo "Setup finished. Start the app with:  .venv/bin/python backend/app.py   (then open http://localhost:${PORT:-5001})"
