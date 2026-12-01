"""
Balaka Water Access & Borehole Monitoring System - backend API (Flask)

The API is a thin layer: it checks the inputs, calls the PostGIS analysis
functions defined in database/04_analysis_functions.sql, and returns GeoJSON
or JSON. No spatial calculation is done in Python.

It also serves the frontend (../frontend), so one command runs everything:

    python app.py      ->  open http://localhost:5001
"""
import csv
import io
import json
import os
from datetime import date
from pathlib import Path

import psycopg2
import psycopg2.extras
import psycopg2.pool
from dotenv import load_dotenv
from flask import Flask, Response, jsonify, request, send_from_directory

BASE_DIR = Path(__file__).resolve().parent
FRONTEND_DIR = BASE_DIR.parent / "frontend"
load_dotenv(BASE_DIR / ".env")

app = Flask(__name__, static_folder=None)

# --- Database connection ----------------------------------------------------
# Uses DATABASE_URL if set, otherwise the standard PG* variables from .env.
# JIT is switched off for every connection: PostgreSQL over-estimates the cost
# of our short analysis queries and spends ~1 s compiling each one.
pool = psycopg2.pool.SimpleConnectionPool(
    1, 10, os.environ.get("DATABASE_URL") or "dbname=" + os.environ.get("PGDATABASE", "balaka_water"),
    options="-c jit=off",
)


def query(sql, params=None, one=False, commit=False):
    """Run SQL and return rows as dictionaries."""
    conn = pool.getconn()
    try:
        with conn.cursor(cursor_factory=psycopg2.extras.RealDictCursor) as cur:
            cur.execute(sql, params)
            rows = cur.fetchall() if cur.description else []
        if commit:
            conn.commit()
        else:
            conn.rollback()  # read-only request: end the transaction
        return (rows[0] if rows else None) if one else rows
    except Exception:
        conn.rollback()
        raise
    finally:
        pool.putconn(conn)


def feature_collection(inner_sql, params=None, precision=6):
    """Wrap any SELECT that has a 'geom' column into a GeoJSON FeatureCollection.
    ST_AsGeoJSON(row) turns every other column into a property."""
    sql = f"""
        SELECT json_build_object(
            'type', 'FeatureCollection',
            'features', coalesce(json_agg(ST_AsGeoJSON(t.*, 'geom', {int(precision)})::json), '[]'::json)
        ) AS fc
        FROM ({inner_sql}) t
    """
    return query(sql, params, one=True)["fc"]


# --- Input validation -------------------------------------------------------
STATUSES = ["Functional", "Needs repair", "Not functional", "Unknown"]
SOURCE_TYPES = ["Borehole", "Protected well", "Tap / kiosk", "Other"]
REPORT_TYPES = ["broken_water_point", "new_borehole_request", "water_quality", "data_error", "other"]
# Box around Balaka plus a margin; points outside are rejected.
LAT_MIN, LAT_MAX, LNG_MIN, LNG_MAX = -15.45, -14.65, 34.70, 35.40


class BadRequest(Exception):
    pass


class NotFound(Exception):
    pass


@app.errorhandler(BadRequest)
def bad_request(err):
    return jsonify(error=str(err)), 400


@app.errorhandler(NotFound)
def not_found(err):
    return jsonify(error=str(err)), 404


@app.errorhandler(psycopg2.Error)
def db_error(err):
    app.logger.exception("Database error")
    return jsonify(error="Database error. Is PostgreSQL running and the data loaded?"), 500


def get_float(name, lo, hi, default=None, source=None):
    source = source if source is not None else request.args
    raw = source.get(name, default)
    if raw is None or raw == "":
        raise BadRequest(f"'{name}' is required")
    try:
        value = float(raw)
    except (TypeError, ValueError):
        raise BadRequest(f"'{name}' must be a number")
    if not (lo <= value <= hi):
        raise BadRequest(f"'{name}' must be between {lo} and {hi}")
    return value


def get_distance():
    # 100 m to 5 km; default 500 m (Malawi rural water supply standard)
    return get_float("distance", 100, 5000, default=500)


def get_statuses():
    """Which water points count as WORKING.
    ?working=Functional            -> ['Functional']
    missing                        -> None (= Functional + Needs repair)"""
    raw = request.args.get("working", "").strip()
    if not raw:
        return None
    statuses = [s.strip() for s in raw.split(",") if s.strip()]
    bad = [s for s in statuses if s not in STATUSES]
    if bad:
        raise BadRequest(f"Unknown status(es): {bad}. Use: {STATUSES}")
    return statuses


def get_lat_lng(source=None):
    lat = get_float("lat", LAT_MIN, LAT_MAX, source=source)
    lng = get_float("lng", LNG_MIN, LNG_MAX, source=source)
    return lat, lng


def opt_int(body, name, lo, hi):
    raw = body.get(name)
    if raw in (None, ""):
        return None
    try:
        value = int(raw)
    except (TypeError, ValueError):
        raise BadRequest(f"'{name}' must be a whole number")
    if not lo <= value <= hi:
        raise BadRequest(f"'{name}' must be between {lo} and {hi}")
    return value


def opt_bool(body, name):
    raw = body.get(name)
    if raw in (None, ""):
        return None
    if isinstance(raw, bool):
        return raw
    if str(raw).lower() in ("true", "yes", "1"):
        return True
    if str(raw).lower() in ("false", "no", "0"):
        return False
    raise BadRequest(f"'{name}' must be yes or no")


def opt_text(body, name, max_len):
    value = (body.get(name) or "").strip()
    if len(value) > max_len:
        raise BadRequest(f"'{name}' must be at most {max_len} characters")
    return value or None


def json_body():
    body = request.get_json(silent=True)
    if not isinstance(body, dict):
        raise BadRequest("Send the data as JSON")
    return body


def as_csv(rows, filename):
    buf = io.StringIO()
    if rows:
        writer = csv.DictWriter(buf, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)
    return Response(buf.getvalue(), mimetype="text/csv",
                    headers={"Content-Disposition": f"attachment; filename={filename}"})


def as_download(data, filename):
    return Response(json.dumps(data), mimetype="application/geo+json",
                    headers={"Content-Disposition": f"attachment; filename={filename}"})


# --- API: layers ------------------------------------------------------------
@app.get("/api/boundary")
def boundary():
    return jsonify(feature_collection(
        "SELECT id, name, pcode, area_sqkm, ST_SimplifyPreserveTopology(geom, 0.0003) AS geom FROM boundary"))


@app.get("/api/tas")
def tas():
    return jsonify(feature_collection(
        """SELECT id, name, pcode, area_sqkm,
                  name IN (SELECT ta FROM monitored_tas()) AS monitored,
                  ST_SimplifyPreserveTopology(geom, 0.0005) AS geom FROM tas"""))


@app.get("/api/villages")
def villages():
    return jsonify(feature_collection(
        """SELECT id, name, place_type, ta, population,
                  ta IN (SELECT ta FROM monitored_tas()) AS monitored, geom
           FROM villages""", precision=5))


WP_COLUMNS = """w.id, w.code, w.name, w.source_type, w.status, w.users, w.max_distance_m,
                w.water_today, w.seasonal_shortage, w.quality_issue, w.has_tariff, w.tariff_mwk,
                w.managed_by, w.committee_members, w.committee_women, w.current_issue, w.ta,
                w.in_district, to_char(w.last_inspected, 'YYYY-MM-DD') AS last_inspected,
                w.survey_id, w.source,
                (SELECT count(*) FROM inspections i WHERE i.water_point_id = w.id) AS inspections"""


@app.get("/api/water-points")
def water_points():
    status = request.args.get("status", "").strip()
    statuses = [s.strip() for s in status.split(",") if s.strip()] or None
    if statuses and any(s not in STATUSES for s in statuses):
        raise BadRequest(f"'status' must be from {STATUSES}")
    fmt = request.args.get("format", "geojson").lower()
    where = "WHERE (%s::text[] IS NULL OR w.status = ANY(%s::text[]))"
    if fmt == "csv":
        rows = query(f"""SELECT {WP_COLUMNS}, round(ST_Y(w.geom)::numeric, 6) AS lat,
                                round(ST_X(w.geom)::numeric, 6) AS lng
                         FROM water_points w {where} ORDER BY w.code""", [statuses, statuses])
        return as_csv(rows, "balaka_water_points.csv")
    return jsonify(feature_collection(
        f"SELECT {WP_COLUMNS}, w.geom FROM water_points w {where} ORDER BY w.code", [statuses, statuses]))


@app.get("/api/water-points/<int:wp_id>")
def water_point(wp_id):
    wp = query(f"""SELECT {WP_COLUMNS}, ST_Y(w.geom) AS lat, ST_X(w.geom) AS lng
                   FROM water_points w WHERE w.id = %s""", [wp_id], one=True)
    if not wp:
        raise NotFound("Water point not found")
    history = query("""SELECT id, to_char(inspected_on, 'YYYY-MM-DD') AS inspected_on, status, users,
                              water_today, notes, inspector, to_char(created_at, 'YYYY-MM-DD HH24:MI') AS created_at
                       FROM inspections WHERE water_point_id = %s
                       ORDER BY inspected_on DESC NULLS LAST, id DESC""", [wp_id])
    return jsonify(water_point=wp, inspections=history)


def water_point_fields(body):
    name = opt_text(body, "name", 120)
    source_type = body.get("source_type") or "Borehole"
    if source_type not in SOURCE_TYPES:
        raise BadRequest(f"'source_type' must be one of {SOURCE_TYPES}")
    return {
        "name": name,
        "source_type": source_type,
        "users": opt_int(body, "users", 0, 20000),
        "managed_by": opt_text(body, "managed_by", 120),
        "current_issue": opt_text(body, "current_issue", 500),
    }


@app.post("/api/water-points")
def create_water_point():
    """CREATE: register a new water point (e.g. a newly drilled borehole)."""
    body = json_body()
    lat, lng = get_lat_lng(source=body)
    f = water_point_fields(body)
    status = body.get("status") or "Functional"
    if status not in STATUSES:
        raise BadRequest(f"'status' must be one of {STATUSES}")
    inspector = opt_text(body, "inspector", 100)
    # The code, TA and in_district are filled in by the database.
    row = query(
        """WITH new AS (
               INSERT INTO water_points (code, name, source_type, status, users, managed_by, current_issue,
                                         last_inspected, source, geom)
               VALUES ('BLK-' || lpad((SELECT coalesce(max(substr(code, 5)::int), 0) + 1
                                       FROM water_points WHERE code ~ '^BLK-[0-9]+$')::text, 4, '0'),
                       coalesce(%(name)s, %(source_type)s || ' (new)'), %(source_type)s, %(status)s, %(users)s,
                       %(managed_by)s, %(current_issue)s, current_date,
                       'Added in the web app', ST_SetSRID(ST_MakePoint(%(lng)s, %(lat)s), 4326))
               RETURNING *
           ), first AS (
               INSERT INTO inspections (water_point_id, inspected_on, status, users, notes, inspector)
               SELECT id, current_date, status, users, 'Registered in the web app', %(inspector)s FROM new
           )
           SELECT id, code, name, status, ta, in_district FROM new""",
        dict(f, status=status, lat=lat, lng=lng, inspector=inspector), one=True, commit=True)
    return jsonify(water_point=row), 201


@app.put("/api/water-points/<int:wp_id>")
def update_water_point(wp_id):
    """UPDATE: correct the details of a water point (status changes go through inspections)."""
    body = json_body()
    f = water_point_fields(body)
    move = "lat" in body and "lng" in body
    lat, lng = get_lat_lng(source=body) if move else (None, None)
    row = query(
        """UPDATE water_points SET
               name = coalesce(%(name)s, name), source_type = %(source_type)s,
               users = coalesce(%(users)s, users), managed_by = coalesce(%(managed_by)s, managed_by),
               current_issue = %(current_issue)s,
               geom = CASE WHEN %(move)s THEN ST_SetSRID(ST_MakePoint(%(lng)s, %(lat)s), 4326) ELSE geom END
           WHERE id = %(id)s
           RETURNING id, code, name, status, ta""",
        dict(f, id=wp_id, move=move, lat=lat, lng=lng), one=True, commit=True)
    if not row:
        raise NotFound("Water point not found")
    return jsonify(water_point=row)


@app.delete("/api/water-points/<int:wp_id>")
def delete_water_point(wp_id):
    """DELETE: remove a water point added by mistake (its inspections go too)."""
    row = query("DELETE FROM water_points WHERE id = %s RETURNING id, code", [wp_id], one=True, commit=True)
    if not row:
        raise NotFound("Water point not found")
    return jsonify(deleted=row)


@app.post("/api/water-points/<int:wp_id>/inspections")
def add_inspection(wp_id):
    """MONITORING: save a field visit. A database trigger updates the current status."""
    body = json_body()
    status = body.get("status")
    if status not in STATUSES:
        raise BadRequest(f"'status' must be one of {STATUSES}")
    raw_date = body.get("inspected_on") or date.today().isoformat()
    try:
        inspected_on = date.fromisoformat(raw_date)
    except ValueError:
        raise BadRequest("'inspected_on' must be a date like 2026-12-02")
    if inspected_on > date.today():
        raise BadRequest("'inspected_on' cannot be in the future")
    if not query("SELECT 1 FROM water_points WHERE id = %s", [wp_id]):
        raise NotFound("Water point not found")
    row = query(
        """INSERT INTO inspections (water_point_id, inspected_on, status, users, water_today, notes, inspector)
           VALUES (%s, %s, %s, %s, %s, %s, %s)
           RETURNING id, to_char(inspected_on, 'YYYY-MM-DD') AS inspected_on, status, users, notes, inspector""",
        [wp_id, inspected_on, status, opt_int(body, "users", 0, 20000), opt_bool(body, "water_today"),
         opt_text(body, "notes", 1000), opt_text(body, "inspector", 100)], one=True, commit=True)
    wp = query("SELECT id, code, status, to_char(last_inspected, 'YYYY-MM-DD') AS last_inspected FROM water_points WHERE id = %s",
               [wp_id], one=True)
    return jsonify(inspection=row, water_point=wp), 201


# --- API: analysis ----------------------------------------------------------
@app.get("/api/nearest")
def nearest():
    lat, lng = get_lat_lng()
    statuses = get_statuses()
    k = int(get_float("k", 1, 10, default=3))
    rows = query("SELECT * FROM nearest_water_point(%s, %s, %s::text[], %s)", [lat, lng, statuses, k])
    if not rows:
        raise BadRequest("No water point matches the selected statuses")
    return jsonify(point={"lat": lat, "lng": lng}, nearest=rows[0], results=rows)


@app.get("/api/buffers")
def buffers():
    d, statuses = get_distance(), get_statuses()
    return jsonify(feature_collection(
        "SELECT %s AS distance_m, service_area(%s, %s::text[]) AS geom", [d, d, statuses]))


@app.get("/api/underserved")
def underserved():
    d, statuses = get_distance(), get_statuses()
    fmt = request.args.get("format", "geojson").lower()
    if fmt == "csv":
        rows = query("""SELECT village_id, name, place_type, ta, population, nearest_wp, nearest_status,
                               distance_m_to_nearest,
                               round(ST_Y(geom)::numeric, 6) AS lat, round(ST_X(geom)::numeric, 6) AS lng
                        FROM underserved_villages(%s, %s::text[])""", [d, statuses])
        return as_csv(rows, f"underserved_settlements_{int(d)}m.csv")
    data = feature_collection(
        """SELECT village_id, name, ta, population, nearest_wp, nearest_status, distance_m_to_nearest, geom
           FROM underserved_villages(%s, %s::text[])""", [d, statuses], precision=5)
    if fmt == "download":
        return as_download(data, f"underserved_settlements_{int(d)}m.geojson")
    return jsonify(data)


@app.get("/api/village-access")
def village_access():
    d, statuses = get_distance(), get_statuses()
    rows = query("""SELECT village_id, name, place_type, ta, population, nearest_wp, nearest_status,
                           distance_m_to_nearest, served,
                           round(ST_Y(geom)::numeric, 6) AS lat, round(ST_X(geom)::numeric, 6) AS lng
                    FROM village_access(%s, %s::text[]) ORDER BY distance_m_to_nearest DESC""", [d, statuses])
    return as_csv(rows, f"settlement_access_{int(d)}m.csv")


@app.get("/api/stats")
def stats():
    d, statuses = get_distance(), get_statuses()
    summary = query("SELECT access_stats(%s, %s::text[]) AS s", [d, statuses], one=True)["s"]
    by_ta = query("""SELECT ta, monitored, population, water_points, working,
                            people_per_working::float AS people_per_working, underserved_population,
                            pct_underserved::float AS pct_underserved
                     FROM ta_stats(%s, %s::text[])""", [d, statuses])
    return jsonify(summary=summary, by_ta=by_ta)


@app.get("/api/zones")
def zones():
    statuses = get_statuses()
    return jsonify(feature_collection(
        """SELECT water_point_id, code, name, status, reported_users, zone_population, villages,
                  load_ratio::float AS load_ratio, overloaded, area_sqkm::float AS area_sqkm,
                  ST_SimplifyPreserveTopology(geom, 0.0002) AS geom
           FROM service_zones(%s::text[])""", [statuses], precision=5))


@app.get("/api/repair-priority")
def repair_priority():
    d = get_distance()
    rows = query("""SELECT rank, water_point_id, code, name, status, ta, reported_users,
                           people_depending, villages_depending, reason,
                           ST_Y(geom) AS lat, ST_X(geom) AS lng
                    FROM repair_priority(%s)""", [d])
    if request.args.get("format") == "csv":
        return as_csv(rows, f"repair_priority_{int(d)}m.csv")
    return jsonify(distance_m=d, items=rows)


@app.get("/api/best-sites")
def best_sites():
    d, statuses = get_distance(), get_statuses()
    n = int(get_float("n", 1, 10, default=5))
    rows = query("""SELECT pick, name, ta, villages_covered, population_covered,
                           ST_Y(geom) AS lat, ST_X(geom) AS lng
                    FROM best_new_sites(%s, %s::text[], %s)""", [d, statuses, n], commit=True)
    return jsonify(distance_m=d, sites=rows)


@app.get("/api/impact")
def impact():
    lat, lng = get_lat_lng()
    d, statuses = get_distance(), get_statuses()
    row = query("SELECT * FROM suggestion_impact(%s, %s, %s, %s::text[])", [lat, lng, d, statuses], one=True)
    return jsonify(distance_m=d, **row)


# --- API: community reports -------------------------------------------------
@app.get("/api/reports")
def list_reports():
    return jsonify(feature_collection(
        """SELECT r.id, r.report_type, r.description, r.reporter, r.status, r.water_point_id,
                  w.code AS water_point_code, to_char(r.created_at, 'YYYY-MM-DD HH24:MI') AS created_at, r.geom
           FROM reports r LEFT JOIN water_points w ON w.id = r.water_point_id
           ORDER BY r.created_at DESC"""))


@app.post("/api/reports")
def create_report():
    body = json_body()
    lat, lng = get_lat_lng(source=body)
    report_type = body.get("report_type")
    if report_type not in REPORT_TYPES:
        raise BadRequest(f"'report_type' must be one of {REPORT_TYPES}")
    description = (body.get("description") or "").strip()
    if not 3 <= len(description) <= 1000:
        raise BadRequest("'description' must be 3 to 1000 characters")
    reporter = opt_text(body, "reporter", 100)
    wp_id = opt_int(body, "water_point_id", 1, 10**9)
    if wp_id and not query("SELECT 1 FROM water_points WHERE id = %s", [wp_id]):
        raise BadRequest("'water_point_id' does not exist")
    row = query(
        """INSERT INTO reports (water_point_id, report_type, description, reporter, geom)
           VALUES (%s, %s, %s, %s, ST_SetSRID(ST_MakePoint(%s, %s), 4326))
           RETURNING id, report_type, description, reporter, status, water_point_id,
                     to_char(created_at, 'YYYY-MM-DD HH24:MI') AS created_at""",
        [wp_id, report_type, description, reporter, lng, lat], one=True, commit=True)
    return jsonify(report=row), 201


@app.patch("/api/reports/<int:report_id>")
def update_report(report_id):
    body = json_body()
    status = body.get("status")
    if status not in ("open", "resolved"):
        raise BadRequest("'status' must be open or resolved")
    row = query("UPDATE reports SET status = %s WHERE id = %s RETURNING id, status",
                [status, report_id], one=True, commit=True)
    if not row:
        raise NotFound("Report not found")
    return jsonify(report=row)


@app.get("/api/health")
def health():
    row = query("""SELECT (SELECT count(*) FROM water_points) AS water_points,
                          (SELECT count(*) FROM inspections) AS inspections,
                          (SELECT count(*) FROM villages) AS villages,
                          postgis_lib_version() AS postgis""", one=True)
    return jsonify(status="ok", **row)


# --- Frontend ---------------------------------------------------------------
@app.get("/")
def index():
    return send_from_directory(FRONTEND_DIR, "index.html")


@app.get("/<path:path>")
def static_files(path):
    return send_from_directory(FRONTEND_DIR, path)


if __name__ == "__main__":
    port = int(os.environ.get("PORT", 5001))
    app.run(host="0.0.0.0", port=port, debug=os.environ.get("FLASK_DEBUG") == "1")
