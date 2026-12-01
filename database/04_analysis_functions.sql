-- =============================================================================
-- 04_analysis_functions.sql  -  ALL spatial analysis lives here, in PostGIS
--
-- The backend only calls these functions; it does no geometry itself.
-- Distances are straight-line (Euclidean) in metres, measured in
-- UTM zone 36S (EPSG:32736).
--
-- Standard used: Malawi rural water supply guideline - every household within
-- 500 m of a water point, and at most 250 people per borehole.
--
-- "statuses" says which water points count as WORKING. Default: Functional
-- and Needs repair (a pump that needs repair still gives water today).
-- Pass ARRAY['Functional'] for the pessimistic view.
--
--   Method                                  Function
--   --------------------------------------  ----------------------------------
--   Study area (point-in-polygon count)     monitored_tas, study_villages
--   Proximity / nearest neighbour           nearest_water_point, village_access
--   Buffer analysis                         wp_buffers, service_area
--   Point-in-polygon / spatial join         access_stats, ta_stats
--   Underserved areas (spatial difference)  underserved_villages
--   Thiessen (Voronoi) service zones        service_zones   (load vs 250 people)
--   Repair priority (unique catchment)      repair_priority
--   Maximal covering: new borehole sites    suggestion_impact, best_new_sites
-- =============================================================================

-- Helpers --------------------------------------------------------------------
CREATE OR REPLACE FUNCTION status_ok(s text, statuses text[])
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
    SELECT s = ANY(coalesce(statuses, ARRAY['Functional','Needs repair']))
$$;

CREATE OR REPLACE FUNCTION utm(g geometry) RETURNS geometry
LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$ SELECT ST_Transform(g, 32736) $$;


-- 0. STUDY AREA --------------------------------------------------------------
--    The 2023 survey only visited some TAs. Analysing TAs with no data would
--    wrongly show everyone there as "unserved". A TA counts as MONITORED when
--    at least 10 water points have been recorded inside it (point-in-polygon
--    count). This is dynamic: add water points to a new TA in the app and it
--    joins the analysis automatically.
CREATE OR REPLACE FUNCTION monitored_tas(min_points integer DEFAULT 10)
RETURNS TABLE (ta text, water_points bigint) LANGUAGE sql STABLE AS $$
    SELECT t.name, count(w.id)
    FROM tas t JOIN water_points w ON ST_Intersects(t.geom, w.geom)
    GROUP BY t.name
    HAVING count(w.id) >= min_points;
$$;

CREATE OR REPLACE VIEW study_villages AS
    SELECT v.* FROM villages v WHERE v.ta IN (SELECT ta FROM monitored_tas());

CREATE OR REPLACE FUNCTION study_area() RETURNS geometry LANGUAGE sql STABLE AS $$
    SELECT ST_Multi(ST_Union(geom)) FROM tas WHERE name IN (SELECT ta FROM monitored_tas());
$$;


-- 1. PROXIMITY: nearest water point(s) to any clicked point ------------------
--    <-> is PostGIS's index-assisted nearest-neighbour (KNN) operator.
CREATE OR REPLACE FUNCTION nearest_water_point(
    p_lat double precision, p_lng double precision,
    statuses text[] DEFAULT NULL, k integer DEFAULT 1)
RETURNS TABLE (rank bigint, water_point_id integer, code text, name text, status text,
               users integer, ta text, distance_m double precision,
               walk_minutes double precision, lat double precision, lng double precision)
LANGUAGE sql STABLE AS $$
    WITH p AS (SELECT utm(ST_SetSRID(ST_MakePoint(p_lng, p_lat), 4326)) AS g),
    near AS (
        SELECT w.*, ST_Distance(utm(w.geom), p.g) AS d
        FROM water_points w, p
        WHERE status_ok(w.status, statuses)
        ORDER BY utm(w.geom) <-> p.g
        LIMIT k
    )
    SELECT row_number() OVER (ORDER BY d), id, near.code, near.name, near.status, near.users, near.ta,
           round(d::numeric, 0)::double precision,
           round((d / 4000.0 * 60)::numeric, 0)::double precision,   -- walking at 4 km/h carrying water
           ST_Y(geom), ST_X(geom)
    FROM near ORDER BY d;
$$;


-- 2. BUFFER: circle of radius distance_m around every working water point ---
CREATE OR REPLACE FUNCTION wp_buffers(distance_m double precision, statuses text[] DEFAULT NULL)
RETURNS TABLE (water_point_id integer, code text, status text, geom geometry)
LANGUAGE sql STABLE AS $$
    SELECT w.id, w.code, w.status,
           ST_Transform(ST_Buffer(utm(w.geom), distance_m, 16), 4326)
    FROM water_points w
    WHERE status_ok(w.status, statuses);
$$;

-- 2b. BUFFER + DISSOLVE: one merged "served area" polygon ------------------
CREATE OR REPLACE FUNCTION service_area(distance_m double precision, statuses text[] DEFAULT NULL)
RETURNS geometry LANGUAGE sql STABLE AS $$
    SELECT ST_Transform(ST_Union(ST_Buffer(utm(w.geom), distance_m, 16)), 4326)
    FROM water_points w
    WHERE status_ok(w.status, statuses);
$$;


-- 3. PROXIMITY for every settlement in the study area ----------------------
CREATE OR REPLACE FUNCTION village_access(distance_m double precision, statuses text[] DEFAULT NULL)
RETURNS TABLE (village_id integer, name text, place_type text, ta text, population integer,
               nearest_wp_id integer, nearest_wp text, nearest_status text,
               distance_m_to_nearest double precision, served boolean, geom geometry)
LANGUAGE sql STABLE AS $$
    SELECT v.id, v.name, v.place_type, v.ta, v.population,
           n.id, n.code || ' ' || n.name, n.status, round(n.d::numeric, 0)::double precision,
           coalesce(n.d <= distance_m, false),
           v.geom
    FROM study_villages v
    LEFT JOIN LATERAL (
        SELECT w.id, w.code, w.name, w.status, ST_Distance(utm(w.geom), utm(v.geom)) AS d
        FROM water_points w
        WHERE status_ok(w.status, statuses)
        ORDER BY utm(w.geom) <-> utm(v.geom)
        LIMIT 1
    ) n ON true;
$$;


-- 4. UNDERSERVED SETTLEMENTS (spatial difference) ---------------------------
--    Settlements with NO working water point within distance_m
--    = all study settlements MINUS those inside the service buffers.
CREATE OR REPLACE FUNCTION underserved_villages(distance_m double precision, statuses text[] DEFAULT NULL)
RETURNS TABLE (village_id integer, name text, place_type text, ta text, population integer,
               nearest_wp text, nearest_status text, distance_m_to_nearest double precision,
               geom geometry)
LANGUAGE sql STABLE AS $$
    SELECT a.village_id, a.name, a.place_type, a.ta, a.population,
           a.nearest_wp, a.nearest_status, a.distance_m_to_nearest, a.geom
    FROM village_access(distance_m, statuses) a
    WHERE NOT EXISTS (
        SELECT 1 FROM water_points w
        WHERE status_ok(w.status, statuses)
          AND ST_DWithin(utm(w.geom), utm(a.geom), distance_m)
    )
    ORDER BY a.population DESC;
$$;


-- 5. POINT-IN-POLYGON summary for the study area ---------------------------
CREATE OR REPLACE FUNCTION access_stats(distance_m double precision, statuses text[] DEFAULT NULL)
RETURNS json LANGUAGE sql STABLE AS $$
    WITH sa AS MATERIALIZED (SELECT utm(study_area()) AS g),
    c AS MATERIALIZED (SELECT utm(service_area(distance_m, statuses)) AS g),
    v AS MATERIALIZED (
        SELECT v.population, coalesce(ST_Intersects(c.g, utm(v.geom)), false) AS inside
        FROM study_villages v, c
    ),
    acc AS MATERIALIZED (SELECT * FROM village_access(distance_m, statuses)),
    far AS (SELECT name, ta, distance_m_to_nearest FROM acc
            ORDER BY distance_m_to_nearest DESC NULLS FIRST LIMIT 1),
    wp AS MATERIALIZED (SELECT w.* FROM water_points w, sa WHERE ST_Intersects(sa.g, utm(w.geom)))
    SELECT json_build_object(
        'distance_m',               distance_m,
        'working_statuses',         coalesce(statuses, ARRAY['Functional','Needs repair']),
        'study_tas',                (SELECT array_agg(ta ORDER BY ta) FROM monitored_tas()),
        'study_area_sqkm',          (SELECT round((ST_Area(g) / 1e6)::numeric, 0) FROM sa),
        'water_points',             (SELECT count(*) FROM wp),
        'functional',               (SELECT count(*) FROM wp WHERE status = 'Functional'),
        'needs_repair',             (SELECT count(*) FROM wp WHERE status = 'Needs repair'),
        'not_functional',           (SELECT count(*) FROM wp WHERE status = 'Not functional'),
        'unknown',                  (SELECT count(*) FROM wp WHERE status = 'Unknown'),
        'working',                  (SELECT count(*) FROM wp WHERE status_ok(status, statuses)),
        'pct_fully_functional',     (SELECT round(100.0 * count(*) FILTER (WHERE status = 'Functional') / nullif(count(*), 0), 1) FROM wp),
        'reported_users',           (SELECT sum(users) FROM wp),
        'villages_total',           (SELECT count(*) FROM v),
        'villages_served',          (SELECT count(*) FROM v WHERE inside),
        'villages_underserved',     (SELECT count(*) FROM v WHERE NOT inside),
        'population_total',         (SELECT sum(population) FROM v),
        'population_served',        (SELECT coalesce(sum(population), 0) FROM v WHERE inside),
        'population_underserved',   (SELECT coalesce(sum(population), 0) FROM v WHERE NOT inside),
        'pct_population_served',    (SELECT round(100.0 * coalesce(sum(population) FILTER (WHERE inside), 0)
                                                 / nullif(sum(population), 0), 1) FROM v),
        'people_per_working_point', (SELECT round(sum(population)::numeric
                                         / nullif((SELECT count(*) FROM wp WHERE status_ok(status, statuses)), 0), 0) FROM v),
        'pct_area_covered',         (SELECT round((100 * ST_Area(ST_Intersection(c.g, sa.g)) / ST_Area(sa.g))::numeric, 1) FROM c, sa),
        'avg_distance_m_weighted',  (SELECT round((sum(distance_m_to_nearest * population) / nullif(sum(population), 0))::numeric, 0) FROM acc),
        'farthest_village',         (SELECT name FROM far),
        'farthest_village_ta',      (SELECT ta FROM far),
        'farthest_distance_m',      (SELECT distance_m_to_nearest FROM far)
    );
$$;


-- 6. SPATIAL JOIN by Traditional Authority ---------------------------------
--    One row per TA. TAs that are not monitored get NULL access figures.
CREATE OR REPLACE FUNCTION ta_stats(distance_m double precision, statuses text[] DEFAULT NULL)
RETURNS TABLE (ta text, monitored boolean, population bigint, water_points bigint, working bigint,
               people_per_working numeric, underserved_population bigint, pct_underserved numeric)
LANGUAGE sql STABLE AS $$
    WITH acc AS MATERIALIZED (SELECT * FROM village_access(distance_m, statuses)),
    mon AS MATERIALIZED (SELECT ta FROM monitored_tas()),
    -- water_points.ta was filled by a point-in-polygon trigger, so a plain group-by is enough here
    wp AS (SELECT t.name, count(w.id) AS n, count(w.id) FILTER (WHERE status_ok(w.status, statuses)) AS ok
           FROM tas t LEFT JOIN water_points w ON w.ta = t.name GROUP BY t.name),
    pop AS (SELECT ta, sum(population) AS p FROM villages GROUP BY ta)
    SELECT t.name,
           t.name IN (SELECT ta FROM mon),
           coalesce(pop.p, 0)::bigint,
           wp.n, wp.ok,
           CASE WHEN t.name IN (SELECT ta FROM mon) THEN round(pop.p / nullif(wp.ok, 0), 0) END,
           (SELECT sum(a.population) FROM acc a WHERE a.ta = t.name AND NOT a.served)::bigint,
           (SELECT round(100.0 * coalesce(sum(a.population) FILTER (WHERE NOT a.served), 0) / nullif(sum(a.population), 0), 1)
              FROM acc a WHERE a.ta = t.name)
    FROM tas t
    JOIN wp ON wp.name = t.name
    LEFT JOIN pop ON pop.ta = t.name
    ORDER BY 2 DESC, 8 DESC NULLS LAST, 1;
$$;


-- 7. THIESSEN (VORONOI) SERVICE ZONES ---------------------------------------
--    Each working water point gets the zone of land that is closer to it than
--    to any other working point (ST_VoronoiPolygons), clipped to the study
--    area. People in settlements inside the zone are the people who would
--    naturally use that borehole. Load = people / 250 (national standard).
--    (A settlement lies in a point's Voronoi zone exactly when that point is
--    its nearest working point, so people are counted with the fast KNN
--    search; the polygons are drawn for the map.)
CREATE OR REPLACE FUNCTION service_zones(statuses text[] DEFAULT NULL)
RETURNS TABLE (water_point_id integer, code text, name text, status text, reported_users integer,
               zone_population bigint, villages bigint, load_ratio numeric, overloaded boolean,
               area_sqkm numeric, geom geometry)
LANGUAGE sql STABLE AS $$
    WITH sa AS MATERIALIZED (SELECT utm(study_area()) AS g),
    pts AS MATERIALIZED (SELECT w.* FROM water_points w WHERE status_ok(w.status, statuses)),
    vor AS MATERIALIZED (
        SELECT (ST_Dump(ST_VoronoiPolygons(ST_Collect(utm(geom)), 0, (SELECT ST_Expand(g, 20000) FROM sa)))).geom AS g
        FROM pts
    ),
    zones AS MATERIALIZED (
        SELECT p.id, ST_Intersection(vor.g, sa.g) AS g
        FROM vor
        JOIN pts p ON ST_Intersects(vor.g, utm(p.geom))
        CROSS JOIN sa
        WHERE ST_Intersects(vor.g, sa.g)
    ),
    pop AS (
        SELECT a.nearest_wp_id AS id, sum(a.population) AS people, count(*) AS nv
        FROM village_access(500, statuses) a GROUP BY a.nearest_wp_id
    )
    SELECT p.id, p.code, p.name, p.status, p.users,
           coalesce(pop.people, 0)::bigint,
           coalesce(pop.nv, 0)::bigint,
           round(coalesce(pop.people, 0) / 250.0, 2),
           coalesce(pop.people, 0) > 250,
           round((ST_Area(z.g) / 1e6)::numeric, 2),
           ST_Transform(z.g, 4326)
    FROM zones z
    JOIN pts p ON p.id = z.id
    LEFT JOIN pop ON pop.id = p.id
    WHERE NOT ST_IsEmpty(z.g);
$$;


-- 8. REPAIR PRIORITY (unique catchment) -------------------------------------
--    Which broken boreholes should the district repair first?
--    * Not functional: people who would GAIN access (within distance_m) if it
--      were fixed, because no other working point is within distance_m.
--    * Needs repair: people who would LOSE access if it broke down, because
--      it is the only working point within distance_m.
--    Ranked by the number of people depending on that one borehole.
CREATE OR REPLACE FUNCTION repair_priority(distance_m double precision DEFAULT 500)
RETURNS TABLE (rank bigint, water_point_id integer, code text, name text, status text, ta text,
               reported_users integer, people_depending bigint, villages_depending bigint,
               reason text, geom geometry)
LANGUAGE sql STABLE AS $$
    WITH cand AS (
        SELECT * FROM water_points WHERE status IN ('Needs repair', 'Not functional')
    ),
    dep AS (
        SELECT c.id, coalesce(sum(v.population), 0) AS people, count(v.id) AS nv
        FROM cand c
        LEFT JOIN study_villages v
               ON ST_DWithin(utm(c.geom), utm(v.geom), distance_m)
              AND NOT EXISTS (                       -- no OTHER working point nearby
                    SELECT 1 FROM water_points o
                    WHERE o.id <> c.id
                      AND o.status IN ('Functional', 'Needs repair')
                      AND ST_DWithin(utm(o.geom), utm(v.geom), distance_m))
        GROUP BY c.id
    )
    SELECT row_number() OVER (ORDER BY d.people DESC, c.users DESC NULLS LAST, c.code),
           c.id, c.code, c.name, c.status, c.ta, c.users, d.people::bigint, d.nv,
           CASE WHEN c.status = 'Not functional'
                THEN 'Broken: fixing it gives these people water within ' || distance_m::int || ' m'
                ELSE 'Only working point within ' || distance_m::int || ' m for these people: high risk if it fails' END,
           c.geom
    FROM cand c JOIN dep d ON d.id = c.id
    ORDER BY 1;
$$;


-- 9. WHAT-IF: how many underserved people would a NEW borehole here serve? --
CREATE OR REPLACE FUNCTION suggestion_impact(
    p_lat double precision, p_lng double precision,
    distance_m double precision, statuses text[] DEFAULT NULL)
RETURNS TABLE (villages_gained bigint, population_gained bigint)
LANGUAGE sql STABLE AS $$
    SELECT count(*), coalesce(sum(u.population), 0)
    FROM underserved_villages(distance_m, statuses) u
    WHERE ST_DWithin(utm(u.geom), utm(ST_SetSRID(ST_MakePoint(p_lng, p_lat), 4326)), distance_m);
$$;


-- 10. BEST NEW BOREHOLE SITES (greedy maximal covering location problem) ----
--     demand     = underserved settlements, grouped into 200 m grid cells
--     candidates = centres of 400 m grid cells that contain underserved people
--     Repeat n times: pick the candidate whose circle (radius distance_m)
--     covers the most still-uncovered people, then mark them covered.
CREATE OR REPLACE FUNCTION best_new_sites(
    distance_m double precision, statuses text[] DEFAULT NULL, n integer DEFAULT 5)
RETURNS TABLE (pick integer, name text, ta text,
               villages_covered bigint, population_covered bigint, geom geometry)
LANGUAGE plpgsql VOLATILE SET client_min_messages = warning AS $$
DECLARE
    i integer;
    best record;
    cell double precision := greatest(distance_m / 2.5, 100);
BEGIN
    DROP TABLE IF EXISTS _demand, _cand;

    CREATE TEMP TABLE _demand AS
        SELECT ST_Centroid(ST_Collect(g)) AS g, sum(population) AS pop, count(*) AS nv
        FROM (SELECT utm(u.geom) AS g, u.population
              FROM underserved_villages(distance_m, statuses) u) x
        GROUP BY ST_SnapToGrid(g, cell);
    CREATE INDEX ON _demand USING gist (g);

    CREATE TEMP TABLE _cand AS
        SELECT row_number() OVER () AS id, ST_Centroid(ST_Collect(g)) AS g
        FROM _demand GROUP BY ST_SnapToGrid(g, cell * 2);

    FOR i IN 1..n LOOP
        SELECT c.id, c.g, sum(d.nv) AS nv, sum(d.pop) AS np
        INTO best
        FROM _cand c
        JOIN _demand d ON ST_DWithin(c.g, d.g, distance_m)
        GROUP BY c.id, c.g
        ORDER BY np DESC, c.id
        LIMIT 1;

        EXIT WHEN best IS NULL OR coalesce(best.np, 0) = 0;

        RETURN QUERY
            SELECT i,
                   (SELECT v.name FROM villages v ORDER BY utm(v.geom) <-> best.g LIMIT 1),
                   (SELECT t.name FROM tas t WHERE ST_Intersects(t.geom, ST_Transform(best.g, 4326)) LIMIT 1),
                   best.nv::bigint, best.np::bigint,
                   ST_Transform(best.g, 4326);

        DELETE FROM _demand d WHERE ST_DWithin(d.g, best.g, distance_m);
    END LOOP;

    DROP TABLE IF EXISTS _demand, _cand;
END;
$$;
