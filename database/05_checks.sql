-- =============================================================================
-- 05_checks.sql  -  data-quality and consistency checks (printed after loading)
-- =============================================================================
\echo '-- Row counts'
SELECT 'boundary' AS tbl, count(*) FROM boundary UNION ALL
SELECT 'tas', count(*) FROM tas UNION ALL
SELECT 'water_points', count(*) FROM water_points UNION ALL
SELECT 'inspections', count(*) FROM inspections UNION ALL
SELECT 'villages', count(*) FROM villages UNION ALL
SELECT 'reports', count(*) FROM reports;

\echo '-- Invalid geometries (all must be 0)'
SELECT 'boundary' AS tbl, count(*) FILTER (WHERE NOT ST_IsValid(geom)) AS invalid FROM boundary UNION ALL
SELECT 'tas', count(*) FILTER (WHERE NOT ST_IsValid(geom)) FROM tas UNION ALL
SELECT 'water_points', count(*) FILTER (WHERE NOT ST_IsValid(geom)) FROM water_points UNION ALL
SELECT 'villages', count(*) FILTER (WHERE NOT ST_IsValid(geom)) FROM villages;

\echo '-- Water points by status and location'
SELECT status, in_district, count(*) FROM water_points GROUP BY 1, 2 ORDER BY 1, 2;

\echo '-- Every water point has a baseline inspection (must be 0)'
SELECT count(*) AS without_inspection FROM water_points w
WHERE NOT EXISTS (SELECT 1 FROM inspections i WHERE i.water_point_id = w.id);

\echo '-- Settlement population adds up to the NSO 2023 district total (504,349)'
SELECT sum(population) AS settlement_total,
       (SELECT total_2023 FROM staging.nso_population) AS nso_total FROM villages;

\echo '-- Settlements without a TA (should be 0)'
SELECT count(*) FROM villages WHERE ta IS NULL;

\echo '-- Monitored TAs (study area)'
SELECT * FROM monitored_tas();
