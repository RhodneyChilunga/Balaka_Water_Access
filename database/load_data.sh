#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# load_data.sh  -  build the whole PostGIS database from database/data/
#
# Usage:   cd database && ./load_data.sh
# Settings (optional, read from ../backend/.env if it exists):
#   PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE   (default database: balaka_water)
#
# Needs: PostgreSQL + PostGIS, psql, ogr2ogr (GDAL).
# Safe to run again: it drops and rebuilds everything. Inspections, water
# points and reports added in the app are deleted too, so back them up first.
# -----------------------------------------------------------------------------
set -euo pipefail
cd "$(dirname "$0")"

if [ -f ../backend/.env ]; then
  set -a; . ../backend/.env; set +a
fi
export PGDATABASE=${PGDATABASE:-balaka_water}
PSQL="psql -v ON_ERROR_STOP=1 -q"

# OGR connection string built from the same PG* variables
OGR_PG="PG:dbname=$PGDATABASE${PGHOST:+ host=$PGHOST}${PGPORT:+ port=$PGPORT}${PGUSER:+ user=$PGUSER}${PGPASSWORD:+ password=$PGPASSWORD}"

echo "== Database: $PGDATABASE"
if ! psql -d postgres -Atc "SELECT 1 FROM pg_database WHERE datname='$PGDATABASE'" | grep -q 1; then
  echo "   creating database"
  createdb "$PGDATABASE"
fi

echo "== 1. Schema"
$PSQL -f 01_schema.sql

echo "== 2. Raw files -> staging schema"
ogr2ogr -f PostgreSQL "$OGR_PG" data/boundary.geojson -nln staging.boundary \
  -lco GEOMETRY_NAME=geom -nlt PROMOTE_TO_MULTI -t_srs EPSG:4326 -overwrite
ogr2ogr -f PostgreSQL "$OGR_PG" data/tas.geojson -nln staging.tas \
  -lco GEOMETRY_NAME=geom -nlt PROMOTE_TO_MULTI -t_srs EPSG:4326 -overwrite
ogr2ogr -f PostgreSQL "$OGR_PG" data/places_source.geojson -nln staging.places \
  -lco GEOMETRY_NAME=geom -t_srs EPSG:4326 -overwrite
ogr2ogr -f PostgreSQL "$OGR_PG" data/settlements_source.geojson -nln staging.settlements \
  -lco GEOMETRY_NAME=geom -t_srs EPSG:4326 -overwrite
# Survey CSV: every column is loaded as text and converted in 02_clean_load.sql
ogr2ogr -f PostgreSQL "$OGR_PG" data/water_points_source.csv -nln staging.water_points_csv -overwrite
$PSQL -c "CREATE TABLE staging.nso_population (year int, iso3 text, adm0 text, adm0_pcode text, adm1 text, adm1_pcode text,
          adm2 text, adm2_pcode text, female int, male int, total_2023 int);"
$PSQL -c "\copy staging.nso_population FROM 'data/nso_population_2023_balaka.csv' CSV HEADER"

echo "== 3. Clean and load final tables"
$PSQL -f 02_clean_load.sql

echo "== 4. Estimate settlement population"
$PSQL -f 03_population.sql

echo "== 5. Analysis functions"
$PSQL -f 04_analysis_functions.sql

echo "== 6. Checks"
$PSQL -f 05_checks.sql
echo "Done. Start the backend next (see README)."
