-- =============================================================================
-- 01_schema.sql  -  Balaka Water Access & Borehole Monitoring: database schema
--
-- Storage CRS : WGS 84 (EPSG:4326) for the web map.
-- Distances   : computed in UTM zone 36S (EPSG:32736) so results are in metres.
-- Every table has a primary key; every spatial table has a GIST index on geom.
-- =============================================================================

CREATE EXTENSION IF NOT EXISTS postgis;

-- Raw files are loaded into "staging" first, cleaned, then copied into the
-- final tables in "public". Staging is rebuilt on every load.
DROP SCHEMA IF EXISTS staging CASCADE;
CREATE SCHEMA staging;

DROP TABLE IF EXISTS reports, inspections, villages, water_points, tas, boundary CASCADE;

-- District boundary --------------------------------------------------------
CREATE TABLE boundary (
    id         serial PRIMARY KEY,
    name       text NOT NULL,
    pcode      text NOT NULL,
    area_sqkm  numeric,
    geom       geometry(MultiPolygon, 4326) NOT NULL
);

-- Traditional Authorities (adm3): WHERE are the problems? -------------------
CREATE TABLE tas (
    id         serial PRIMARY KEY,
    name       text NOT NULL,
    pcode      text UNIQUE NOT NULL,
    area_sqkm  numeric,
    geom       geometry(MultiPolygon, 4326) NOT NULL
);

-- Water points (supply) ----------------------------------------------------
-- "status" is the CURRENT status. It is kept up to date automatically by a
-- trigger every time a new inspection is saved (see bottom of this file).
CREATE TABLE water_points (
    id                 serial PRIMARY KEY,
    code               text UNIQUE NOT NULL,          -- e.g. BLK-0001
    name               text NOT NULL,                 -- "Borehole near Ulongwe"
    source_type        text NOT NULL DEFAULT 'Borehole'
                       CHECK (source_type IN ('Borehole','Protected well','Tap / kiosk','Other')),
    status             text NOT NULL DEFAULT 'Unknown'
                       CHECK (status IN ('Functional','Needs repair','Not functional','Unknown')),
    users              integer CHECK (users IS NULL OR users BETWEEN 0 AND 20000),
    max_distance_m     integer,                       -- farthest household (survey answer)
    water_today        boolean,
    seasonal_shortage  boolean,
    quality_issue      text,
    has_tariff         boolean,
    tariff_mwk         integer,
    managed_by         text,
    committee_members  integer,
    committee_women    integer,
    current_issue      text,
    ta                 text,                          -- filled by spatial join with tas
    in_district        boolean NOT NULL DEFAULT true, -- false = just across the border
    last_inspected     date,
    survey_id          text UNIQUE,                   -- id in the 2023 survey (NULL = added in the app)
    source             text NOT NULL,
    created_at         timestamptz NOT NULL DEFAULT now(),
    geom               geometry(Point, 4326) NOT NULL
);

-- Inspection history (monitoring) ------------------------------------------
-- One row per visit. The 2023 survey is loaded as the first ("baseline")
-- inspection of every water point. New visits are added from the web app.
CREATE TABLE inspections (
    id              serial PRIMARY KEY,
    water_point_id  integer NOT NULL REFERENCES water_points(id) ON DELETE CASCADE,
    inspected_on    date,                             -- NULL for the 2023 baseline (no visit date published)
    status          text NOT NULL CHECK (status IN ('Functional','Needs repair','Not functional','Unknown')),
    users           integer CHECK (users IS NULL OR users BETWEEN 0 AND 20000),
    water_today     boolean,
    notes           text CHECK (char_length(notes) <= 1000),
    inspector       text CHECK (char_length(inspector) <= 100),
    created_at      timestamptz NOT NULL DEFAULT now()
);

-- Settlements (demand) -----------------------------------------------------
CREATE TABLE villages (
    id          serial PRIMARY KEY,
    name        text,                        -- nearest OSM place name (GRID3 has no names)
    place_type  text,                        -- Built-up Area, Small Settlement Area, Hamlet
    ta          text,                        -- filled by spatial join with tas
    buildings   integer NOT NULL,            -- GRID3 building count
    population  integer,                     -- estimated, see 03_population.sql
    grid3_code  text,
    source      text NOT NULL,
    geom        geometry(Point, 4326) NOT NULL
);

-- Community reports (broken pump, request for a new borehole, data error) --
CREATE TABLE reports (
    id              serial PRIMARY KEY,
    water_point_id  integer REFERENCES water_points(id) ON DELETE SET NULL,
    report_type     text NOT NULL CHECK (report_type IN ('broken_water_point','new_borehole_request','water_quality','data_error','other')),
    description     text NOT NULL CHECK (char_length(description) BETWEEN 3 AND 1000),
    reporter        text CHECK (char_length(reporter) <= 100),
    status          text NOT NULL DEFAULT 'open' CHECK (status IN ('open','resolved')),
    created_at      timestamptz NOT NULL DEFAULT now(),
    geom            geometry(Point, 4326) NOT NULL
);

-- Indexes ------------------------------------------------------------------
CREATE INDEX boundary_geom_idx      ON boundary     USING gist (geom);
CREATE INDEX tas_geom_idx           ON tas          USING gist (geom);
CREATE INDEX water_points_geom_idx  ON water_points USING gist (geom);
CREATE INDEX villages_geom_idx      ON villages     USING gist (geom);
CREATE INDEX reports_geom_idx       ON reports      USING gist (geom);
-- Indexes on the projected (metre) geometry so ST_DWithin and <-> stay fast
CREATE INDEX water_points_utm_idx   ON water_points USING gist (ST_Transform(geom, 32736));
CREATE INDEX villages_utm_idx       ON villages     USING gist (ST_Transform(geom, 32736));
CREATE INDEX water_points_status_idx ON water_points (status);
CREATE INDEX inspections_wp_idx     ON inspections (water_point_id, inspected_on DESC NULLS LAST);

-- Trigger: a new inspection updates the water point's current status --------
CREATE OR REPLACE FUNCTION apply_inspection() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE water_points
    SET status         = NEW.status,
        users          = coalesce(NEW.users, users),
        water_today    = coalesce(NEW.water_today, water_today),
        last_inspected = coalesce(NEW.inspected_on, last_inspected)
    WHERE id = NEW.water_point_id;
    RETURN NEW;
END;
$$;

CREATE TRIGGER inspections_apply
AFTER INSERT ON inspections
FOR EACH ROW EXECUTE FUNCTION apply_inspection();

-- Trigger: new water points get their TA and in_district flag automatically -
CREATE OR REPLACE FUNCTION locate_water_point() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    NEW.ta := (SELECT t.name FROM tas t WHERE ST_Intersects(t.geom, NEW.geom) LIMIT 1);
    NEW.in_district := EXISTS (SELECT 1 FROM boundary b WHERE ST_Intersects(b.geom, NEW.geom));
    IF NOT NEW.in_district THEN NEW.ta := '(outside Balaka)'; END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER water_points_locate
BEFORE INSERT OR UPDATE OF geom ON water_points
FOR EACH ROW EXECUTE FUNCTION locate_water_point();

-- Performance: these analysis queries are short, but PostgreSQL's planner
-- over-estimates their cost and spends ~1 s JIT-compiling each one. Switch
-- JIT off for this database (takes effect for new connections).
DO $$ BEGIN EXECUTE format('ALTER DATABASE %I SET jit = off', current_database()); END $$;
