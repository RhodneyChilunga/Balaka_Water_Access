-- =============================================================================
-- demo_queries.sql  -  queries to show live in the presentation (psql or pgAdmin)
--   psql -d balaka_water -f demo_queries.sql
-- =============================================================================

-- 1. The data: 154 boreholes in the monitored TAs, by status
SELECT status, count(*), sum(users) AS reported_users
FROM water_points WHERE in_district GROUP BY status ORDER BY 2 DESC;

-- 2. PROXIMITY: nearest working borehole to a point near Rivirivi
SELECT * FROM nearest_water_point(-15.03, 34.88, NULL, 3);

-- 3. BUFFER + POINT-IN-POLYGON: who lives within 500 m of a working borehole?
SELECT access_stats(500);

-- 4. Same question if only FULLY functional boreholes count
SELECT access_stats(500, ARRAY['Functional']);

-- 5. SPATIAL JOIN: results per Traditional Authority
SELECT * FROM ta_stats(500);

-- 6. UNDERSERVED settlements (spatial difference), biggest first
SELECT name, ta, population, distance_m_to_nearest FROM underserved_villages(500) LIMIT 10;

-- 7. THIESSEN zones: most overloaded boreholes (national standard = 250 people)
SELECT code, name, status, zone_population, load_ratio
FROM service_zones() ORDER BY load_ratio DESC LIMIT 10;

-- 8. REPAIR PRIORITY: which broken borehole to fix first?
SELECT rank, code, name, status, people_depending, reason FROM repair_priority(500) LIMIT 10;

-- 9. MAXIMAL COVERING: best 5 sites for new boreholes
SELECT pick, name, ta, population_covered FROM best_new_sites(500);

-- 10. MONITORING: record a new inspection -> trigger updates the current status
-- INSERT INTO inspections (water_point_id, inspected_on, status, notes, inspector)
-- VALUES ((SELECT id FROM water_points WHERE code = 'BLK-0056'), current_date, 'Functional', 'Pump rods replaced', 'Demo');
-- SELECT code, status, last_inspected FROM water_points WHERE code = 'BLK-0056';
