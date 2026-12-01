# How we built the system, step by step

This document explains **every step** used to build the Balaka Water Access & Borehole Monitoring System, in the order we did them. Read it so you can explain any part in the question session: the problem, the spatial methods, the database design and the code.

---

## Step 1. Define the spatial problem

**Question:** Which communities in Balaka District do not have a working water point close enough, which boreholes are overloaded, and which broken boreholes should be repaired first?

**Standard used:** the Malawi rural water supply guideline: every household within **500 m** of a water point, with at most **250 people per borehole**.

**Why it is a spatial problem:** the answer depends on *where* water points and people are, and on the *distance* between them. It is a **locational analysis**: supply points (boreholes) against demand points (settlements).

## Step 2. Choose the technology

| Layer | Tool | Why |
|---|---|---|
| Database | **PostgreSQL 16 + PostGIS 3.4** | Stores geometry and runs spatial SQL (buffers, distance, Voronoi). The analysis is live and repeatable. |
| Data loading | **GDAL `ogr2ogr`** (comes with QGIS) | Converts shapefiles, GeoPackages and CSV into PostGIS tables |
| Backend | **Python Flask** + `psycopg2` | Small and easy to read. It only validates input and calls SQL functions. |
| Frontend | **HTML + JavaScript + Leaflet 1.9.4** | Free web map library. Draws GeoJSON returned by the API. |

**Design rule:** *all spatial analysis lives in the database* (`database/04_analysis_functions.sql`). Python and JavaScript never calculate geometry.

## Step 3. Find the data

We needed four things: water points, settlements, population and boundaries.

1. **Water points.** We checked three open sources:
   - **Water Point Data Exchange (WPdx)** on HDX: only **1** point inside Balaka.
   - **OpenStreetMap** (HOT export on HDX): only **4** water points inside Balaka.
   - **openwashdata "waterpointstatus"**, the *Water Point Functionality and Service Monitoring, Malawi 2023* survey by Trócaire (CC BY 4.0): **159** boreholes inside Balaka and 8 just outside, with status, number of users, distance, tariff and committee details. **We chose this one.**
2. **Settlements:** **GRID3 Settlement Extents v3.0** (HDX). Every settlement is mapped from satellite-detected buildings and comes with a building count.
3. **Population:** **NSO 2023 projection** (HDX "Subnational Population Statistics"). Balaka District = **504,349** people.
4. **Boundaries:** **HDX Malawi Subnational Administrative Boundaries**: district (adm2, pcode MW312) and 12 Traditional Authorities (adm3).
5. **Names:** **OpenStreetMap populated places**, used only to give boreholes and settlements a nearby place name.

## Step 4. Cut the national data down to Balaka (`database/prepare_data.sh`)

The raw files cover all of Malawi. The script:
1. Extracts the Balaka boundary and its 12 TAs from the admin shapefiles (`ogr2ogr -sql "... WHERE adm2_pcode='MW312'"`).
2. Reads the district extent and adds about **5.5 km** on every side (the "window").
3. Keeps the survey water points inside that window. Points just outside the border are kept on purpose, because people near the border walk to them. Leaving them out would wrongly show those people as unserved (the **edge effect**).
4. Converts each GRID3 settlement polygon to one point inside it (`ST_PointOnSurface`) and keeps the ones inside Balaka.
5. Extracts the OSM place names and the NSO Balaka population row.

Output: small files in `database/data/` (water_points_source.csv, settlements_source.geojson, boundary.geojson, tas.geojson, places_source.geojson, nso_population_2023_balaka.csv). These files are in the repository, so this step does not need to be repeated.

## Step 5. Design the database (`database/01_schema.sql`)

Six tables:

| Table | Holds | Key columns |
|---|---|---|
| `boundary` | Balaka district polygon | `geom MultiPolygon` |
| `tas` | 12 Traditional Authorities | `name`, `pcode` (unique), `geom` |
| `water_points` | Every water point and its **current** status | `code` (BLK-0001), `status`, `users`, `ta`, `in_district`, `last_inspected`, `geom Point` |
| `inspections` | **History** of visits: one row per visit | `water_point_id` → `water_points`, `inspected_on`, `status`, `notes`, `inspector` |
| `villages` | 5,684 settlements (demand) | `population`, `buildings`, `ta`, `geom Point` |
| `reports` | Community reports | `report_type`, `description`, `status` (open/resolved), `water_point_id`, `geom` |

Design decisions:
- **Primary keys** on every table. **Foreign keys** from inspections and reports to water points (`ON DELETE CASCADE` / `SET NULL`).
- **CHECK constraints**, for example status must be one of 4 values, users 0–20,000, and description 3–1000 characters.
- **GIST spatial indexes** on every `geom`, plus indexes on `ST_Transform(geom, 32736)` so metre-based searches use the index.
- **Two triggers:**
  - `inspections_apply`: when an inspection is inserted, the water point's `status`, `users` and `last_inspected` are updated. This is the "monitoring" part: the current status always equals the latest visit, and the full history is kept.
  - `water_points_locate`: when a water point is inserted or moved, its TA is found by point-in-polygon, and `in_district` is set.
- **CRS:** stored in WGS 84 (EPSG:4326) because web maps use it. Every distance is calculated after `ST_Transform(geom, 32736)` (UTM zone 36S), so results are in **metres**.
- JIT is switched off for the database because it added about 1 second to every analysis query.

## Step 6. Load and clean the data (`database/load_data.sh` + `02_clean_load.sql`)

`load_data.sh` creates the database, runs the schema, loads the raw files into a `staging` schema with `ogr2ogr`, then runs the SQL files in order.

Cleaning done in SQL:
1. **Invalid geometries** in the boundaries are fixed with `ST_MakeValid`.
2. **"NA" text** is converted to NULL, "Yes"/"No" to true/false, and numbers stored as text to integers (helper functions `staging.na`, `staging.yn`, `staging.int`).
3. **Long status labels** are mapped to 4 codes: "Partially functional but in need of repair" becomes **Needs repair**, and so on.
4. **Duplicates** are removed: the same survey id, or two points less than 10 m apart.
5. **Clip:** only points inside Balaka or within 5 km of the border are kept (`ST_DWithin`).
6. Each water point gets a **code** (BLK-0001 … north to south) and a **name** from the nearest OSM place (`<->`).
7. The 2023 survey is saved as the **baseline inspection** of every water point.
8. Each settlement is given its TA by **spatial join** (`ST_Intersects`) and a name from the nearest OSM place.

## Step 7. Estimate population per settlement (`03_population.sql`)

No source gives population per village, so we split the official district total by building count:

```
settlement population = 504,349 × (buildings in settlement ÷ all buildings in Balaka)
```

Rounding uses the largest-remainder method, so the settlements add up to exactly 504,349. (This is a simple **dasymetric** estimate.)

## Step 8. Decide the study area

The survey only visited two TAs: **TA Chanthunya (82 points)** and **STA Phalula (72 points)**. The other TAs have 0 or 1 points. Analysing them would wrongly show *everyone* there as having no water.

So the function `monitored_tas()` counts water points in each TA (point-in-polygon), and **a TA joins the analysis when it has at least 10 water points**. This rule is **dynamic**: when officers add water points in, for example, TA Kalembo through the web app, it joins the analysis automatically. Today the study area is **457 km² with about 70,600 people and 1,531 settlements**.

## Step 9. Write the spatial analysis functions (`04_analysis_functions.sql`)

Each method is a SQL function, so the API can call it with any distance:

| # | Method | Function | How it works |
|---|---|---|---|
| 1 | Nearest neighbour | `nearest_water_point(lat, lng, statuses, k)` | `ORDER BY utm(geom) <-> point LIMIT k`. `<->` uses the GIST index to find the closest points quickly. Walking time assumes 4 km/h (carrying water). |
| 2 | Buffer | `wp_buffers`, `service_area` | `ST_Buffer` of *d* m around each working point in UTM, then `ST_Union` merges the circles into one "served area". |
| 3 | Proximity per settlement | `village_access` | For each settlement: nearest working point (`<->`), distance (`ST_Distance`), and served = distance ≤ *d*. |
| 4 | Spatial difference | `underserved_villages` | Settlements where `NOT EXISTS` a working point `ST_DWithin` *d* m. |
| 5 | Point-in-polygon | `access_stats` | Tests every settlement against the merged service area (`ST_Intersects`) and sums the people. Also counts statuses, people per working point, average distance and % of area covered. |
| 6 | Spatial join by TA | `ta_stats` | Groups the results by TA; non-monitored TAs show "no data". |
| 7 | Thiessen / Voronoi | `service_zones` | `ST_VoronoiPolygons` around working points, clipped to the study area. People whose nearest point is that borehole are summed. Load = people ÷ 250. |
| 8 | Unique catchment | `repair_priority` | For each broken or needs-repair borehole: settlements within *d* m that have **no other** working point within *d* m. Ranked by those people. |
| 9 | What-if | `suggestion_impact` | Underserved people within *d* m of a clicked point. |
| 10 | Maximal covering | `best_new_sites` | Groups underserved people into grid cells, tries candidate sites, picks the one covering the most people, removes them, and repeats 5 times (greedy). |

"Working" means **Functional + Needs repair** by default, because a pump that needs repair still gives water today. The user can switch to "Functional only" to see the pessimistic case.

## Step 10. Add data checks (`05_checks.sql`)

Printed at the end of every load: row counts, 0 invalid geometries, every water point has a baseline inspection, settlement population = 504,349, every settlement has a TA, and the list of monitored TAs.

## Step 11. Build the API (`backend/app.py`)

- **Flask** routes for reading layers, analysis, and writing (POST / PUT / PATCH / DELETE). See `docs/API.md`.
- **Validation before the database:** distance 100–5000 m, coordinates inside a box around Balaka, allowed status and type values, text length limits, no future inspection dates. Bad input returns `400` with a clear message.
- **Parameterised SQL** (`%s` placeholders), so SQL injection is not possible.
- **GeoJSON is built inside PostgreSQL** with `ST_AsGeoJSON(row)`, so Python does no geometry work.
- A **connection pool** reuses database connections.
- Settings (database name, user, password) come from `backend/.env`, which is not in Git.
- Flask also serves the frontend files, so one command starts everything.

## Step 12. Build the web map (`frontend/`)

- `index.html`: side panel with 9 cards (settings, summary, map tools, water point details, repair priority, TA table, new sites, reports, downloads) and the map.
- `app.js`:
  - Loads the layers and calls the analysis endpoints whenever the slider or the "working" checkbox changes.
  - Draws water points coloured by status (green / amber / red / grey), the service area, served and underserved settlements, Thiessen zones, suggested sites and reports.
  - Forms send JSON to the API to add water points, record inspections, delete points and save or resolve reports. After each change the analysis re-runs, so the map always matches the database.
- `style.css`: layout, colours, and a phone layout (map on top, panel below).

## Step 13. Test

We tested every endpoint with `curl`:
- correct requests return data, and wrong ones (bad status, future date, point in Lilongwe) return 400 errors;
- adding a point fills its TA automatically;
- an inspection changes the status through the trigger;
- deleting a point removes its inspections.

We checked the numbers in `psql` against the map. We then opened the app in a browser at desktop and phone sizes and took the screenshots in `docs/screenshots/`.

Performance: every analysis request answers in **under 0.2 seconds**.

## Step 14. Results (500 m standard)

- **38.3%** of the ≈ 70,600 people in the study area live within 500 m of a working borehole, and **43,593 people do not**.
- **494 people per working borehole**, almost **2×** the standard.
- Only **52%** of boreholes are fully functional. With functional boreholes only, access drops to **30.8%**.
- **54 of 146** borehole service zones are overloaded.
- **33 boreholes that need repair** are the only source within 500 m for **3,577 people**: repair those first.
- **5 new boreholes** at the suggested sites would serve **5,369** more people within 500 m.

## Step 15. Prepare the presentation

- `docs/slide.pptx` (+ `slide.png`): the one slide (problem + methods).
- `docs/PRESENTATION_GUIDE.md`: the timed 6-minute script, who says what, and likely questions with answers.
- `database/demo_queries.sql`: SQL to show the database live if asked.

## Step 16. Package the database for another computer

Rebuilding the database from raw data needs GDAL and bash, which are awkward on Windows. So the finished database is exported once as a PostgreSQL backup:

```bash
pg_dump -Fc --no-owner --no-privileges --exclude-schema=staging -d balaka_water -f database/balaka_water.dump
```

- `-Fc` is the compact custom format.
- `--no-owner --no-privileges` means it restores under any user name.
- The staging schema (raw import tables) is left out.

The backup holds the tables, data, indexes, triggers and all the analysis functions.

On the client laptop, `setup_windows.bat` (or `setup.sh` on Linux/macOS):
1. checks that PostgreSQL and PostGIS are installed;
2. creates the `balaka_water` database and enables PostGIS;
3. restores the backup with `pg_restore`;
4. checks that 162 water points arrived;
5. writes `backend\.env`;
6. installs the Python packages.

Running it again resets the demo data. See `docs/INSTALL_CLIENT.md`.
