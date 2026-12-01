-- =============================================================================
-- 02_clean_load.sql  -  clean the staging data and fill the final tables
--
-- Cleaning rules:
--   * fix invalid geometries (boundaries)
--   * convert "NA" text to NULL, Yes/No text to true/false, text to numbers
--   * shorten long survey status labels to 4 clear status codes
--   * remove duplicate water points (same survey id or < 10 m apart)
--   * keep only points inside Balaka or within 5 km of the border
-- =============================================================================

-- Helper: survey text -> NULL / boolean / integer -------------------------
CREATE OR REPLACE FUNCTION staging.na(t text) RETURNS text LANGUAGE sql IMMUTABLE AS
$$ SELECT CASE WHEN t IS NULL OR trim(t) IN ('', 'NA', 'N/A', 'Don''t know') THEN NULL ELSE trim(t) END $$;
CREATE OR REPLACE FUNCTION staging.yn(t text) RETURNS boolean LANGUAGE sql IMMUTABLE AS
$$ SELECT CASE staging.na(t) WHEN 'Yes' THEN true WHEN 'No' THEN false END $$;
CREATE OR REPLACE FUNCTION staging.int(t text) RETURNS integer LANGUAGE sql IMMUTABLE AS
$$ SELECT CASE WHEN staging.na(t) ~ '^[0-9]+(\.[0-9]+)?$' THEN round(staging.na(t)::numeric)::int END $$;

-- 1. Boundary and TAs: make geometries valid and force MultiPolygon --------
INSERT INTO boundary (name, pcode, area_sqkm, geom)
SELECT name, pcode, area_sqkm, ST_Multi(ST_CollectionExtract(ST_MakeValid(geom), 3))
FROM staging.boundary;

INSERT INTO tas (name, pcode, area_sqkm, geom)
SELECT name, pcode, area_sqkm, ST_Multi(ST_CollectionExtract(ST_MakeValid(geom), 3))
FROM staging.tas;

-- 2. Water points ----------------------------------------------------------
--    Points within 5 km outside the border are kept: people near the border
--    can walk to them, so ignoring them would exaggerate the problem
--    ("edge effect").
WITH src AS (
    SELECT s.*,
           ST_SetSRID(ST_MakePoint(s.longitude::float, s.latitude::float), 4326) AS g,
           CASE s.functional_status
             WHEN 'Functional'                                   THEN 'Functional'
             WHEN 'Partially functional but in need of repair'   THEN 'Needs repair'
             WHEN 'Not functional'                               THEN 'Not functional'
             ELSE 'Unknown'
           END AS st,
           row_number() OVER (PARTITION BY waterpoint_id ORDER BY waterpoint_id) AS rn
    FROM staging.water_points_csv s
    WHERE staging.na(s.latitude) IS NOT NULL AND staging.na(s.longitude) IS NOT NULL
)
INSERT INTO water_points (code, name, status, users, max_distance_m, water_today, seasonal_shortage,
                          quality_issue, has_tariff, tariff_mwk, managed_by, committee_members,
                          committee_women, current_issue, survey_id, source, geom)
SELECT 'TMP-' || waterpoint_id, 'Borehole', st,
       staging.int(user_population), staging.int(max_distance_metres),
       staging.yn(water_available_today), staging.yn(seasonal_unavailable),
       staging.na(water_quality_issues), staging.yn(has_tariff), staging.int(tariff_amount_mwk),
       staging.na(provider_type), staging.int(committee_member_count), staging.int(committee_women_count),
       nullif(concat_ws('; ', staging.na(current_issue),
                        CASE WHEN staging.na(observed_issues) <> 'No problems' THEN staging.na(observed_issues) END), ''),
       waterpoint_id,
       'Water Point Functionality and Service Monitoring, Malawi 2023 (Trocaire / openwashdata, CC BY 4.0)',
       src.g
FROM src CROSS JOIN boundary b
WHERE rn = 1
  AND ST_DWithin(ST_Transform(src.g, 32736), ST_Transform(b.geom, 32736), 5000);

-- Duplicates by location: two records less than 10 m apart are one borehole.
DELETE FROM water_points a USING water_points b
WHERE a.id > b.id
  AND ST_DWithin(ST_Transform(a.geom, 32736), ST_Transform(b.geom, 32736), 10);

-- Nice codes BLK-0001 ... ordered north to south
UPDATE water_points w SET code = 'BLK-' || lpad(r.n::text, 4, '0')
FROM (SELECT id, row_number() OVER (ORDER BY ST_Y(geom) DESC, ST_X(geom)) AS n FROM water_points) r
WHERE w.id = r.id;

-- Name each borehole after the nearest OSM place
UPDATE water_points w
SET name = w.source_type || ' near ' || coalesce(
      (SELECT trim(p.name) FROM staging.places p
       WHERE p.name IS NOT NULL AND trim(p.name) <> ''
       ORDER BY ST_Transform(p.geom, 32736) <-> ST_Transform(w.geom, 32736) LIMIT 1), w.code);

-- 3. The 2023 survey becomes the first (baseline) inspection of every point.
--    The trigger copies the status back to water_points (no change here).
INSERT INTO inspections (water_point_id, inspected_on, status, users, water_today, notes, inspector)
SELECT id, NULL, status, users, water_today,
       'Baseline: 2023 water point functionality survey (visit date not published)', 'Trocaire survey team'
FROM water_points;

-- 4. Settlements: GRID3 settlement extents inside the district -------------
INSERT INTO villages (name, place_type, buildings, grid3_code, source, geom)
SELECT NULL, s.type, coalesce(s.building_count, 0), s.mgrs_code,
       'GRID3 MWI Settlement Extents v3.0 (via HDX)',
       ST_SetSRID(s.geom, 4326)
FROM staging.settlements s
JOIN boundary b ON ST_Intersects(s.geom, b.geom)     -- point-in-polygon: inside Balaka only
WHERE s.geom IS NOT NULL
  AND coalesce(s.building_count, 0) > 0;

--    GRID3 has no names: use the nearest OSM place ("Ulongwe area" within 3 km)
UPDATE villages v
SET name = coalesce(
      (SELECT CASE WHEN ST_Distance(ST_Transform(p.geom, 32736), ST_Transform(v.geom, 32736)) <= 3000
                   THEN trim(p.name) || ' area'
                   ELSE v.place_type || ' near ' || trim(p.name) END
       FROM staging.places p
       WHERE p.name IS NOT NULL AND trim(p.name) <> ''
       ORDER BY ST_Transform(p.geom, 32736) <-> ST_Transform(v.geom, 32736)
       LIMIT 1),
      v.place_type || ' ' || v.grid3_code);

-- 5. Spatial join: which Traditional Authority is each settlement in? ------
--    (water points got their TA from the trigger in 01_schema.sql)
UPDATE villages v SET ta = t.name FROM tas t WHERE ST_Intersects(v.geom, t.geom);
