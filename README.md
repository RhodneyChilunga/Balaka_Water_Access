# Balaka Water Access & Borehole Monitoring System

A **database-driven web application** for **Balaka District, Malawi**. It stores and monitors water points (boreholes) and shows **which communities lack access to safe water**.
All spatial analysis runs **inside PostgreSQL/PostGIS**. A small Flask API passes the results to a Leaflet web map.

> GIS group project: database-driven web application solving a spatial problem.

![Screenshot of the web map](docs/screenshots/map_overview.png)

---

## 1. The spatial problem

Access to clean, reliable water is one of Balaka's development priorities. Many boreholes are broken or need repair, and it is hard to see **which communities are too far from a working water point**, **which boreholes are overloaded**, and **which broken boreholes to fix first**.

We measure this against the Malawi rural water supply standard: **every household within 500 m of a water point, and no more than 250 people per borehole**.

This is a **locational analysis** problem. We study the pattern of water points (supply) and settlements (demand) in space to explain who has access and who does not.

## 2. Spatial analysis methods (all in PostGIS)

| Method | What it does in this project | PostGIS function(s) | Our SQL function |
|---|---|---|---|
| **Buffer analysis** | Service circle of *d* m around every working water point, merged into one "served area" | `ST_Buffer`, `ST_Union`, `ST_Transform` | `wp_buffers`, `service_area` |
| **Proximity / nearest neighbour** | Nearest working water point and distance from any clicked point, and from every settlement | `<->` (index-assisted KNN), `ST_Distance` | `nearest_water_point`, `village_access` |
| **Point-in-polygon / spatial join** | Counts people inside vs outside the served area; assigns settlements and water points to their Traditional Authority (TA) | `ST_Intersects` | `access_stats`, `ta_stats`, triggers |
| **Underserved areas (spatial difference)** | Settlements with **no** working water point within *d* m | `NOT EXISTS … ST_DWithin` | `underserved_villages` |
| **Thiessen (Voronoi) polygons** | Service zone of each working borehole; people living in it vs the 250-person standard (overload) | `ST_VoronoiPolygons`, `ST_Intersection` | `service_zones` |
| **Unique catchment (repair priority)** | For each broken borehole: people with no *other* working point within *d* m, ranked | `ST_DWithin`, `NOT EXISTS` | `repair_priority` |
| *Extra:* **Maximal covering location** | Greedy search for the 5 new borehole sites that would serve the most underserved people | `ST_DWithin`, `ST_SnapToGrid` | `best_new_sites`, `suggestion_impact` |

Distances are **straight-line (Euclidean)** in metres, calculated in **UTM zone 36S (EPSG:32736)**. Data is stored in **WGS 84 (EPSG:4326)** for the web map.

## 3. Features

| Feature | What the user can do | Database action |
|---|---|---|
| Map layers | Basemaps (light / OSM / satellite), district and TA boundaries, water points coloured by status, settlements, layer switcher, legend | read |
| Distance slider | 100 m to 3 km (default 500 m) → service area, underserved settlements and summary update live | analysis |
| Working filter | Count "needs repair" boreholes as working, or only fully functional ones | analysis |
| Nearest water | Click anywhere → 3 nearest working water points, distance and walking time | analysis |
| **Add water point** | Click the map and register a new borehole (CREATE) | `INSERT` |
| **Water point details** | Click a point → all attributes and its full inspection history (READ) | `SELECT` |
| **Record inspection** | Save a field visit; a trigger updates the borehole's current status (UPDATE / monitoring) | `INSERT` + trigger |
| **Delete water point** | Remove a point added by mistake (DELETE) | `DELETE` |
| Repair priority | Ranked list of boreholes to repair first | analysis |
| Thiessen service zones | Map layer: zone of each borehole coloured by load vs 250 people | analysis |
| Results by TA | Table of water points, people per working point and underserved people per TA | analysis |
| Best new sites | 5 best locations for new boreholes (maximal covering) | analysis |
| Community reports | Report a broken pump, bad water, or request a new borehole; mark reports resolved | `INSERT` / `UPDATE` |
| Downloads | Water points, repair list, underserved settlements (CSV / GeoJSON) | read |

## 4. Architecture

```
 Browser (Leaflet map, frontend/)
        |  HTTP GET/POST/PUT/PATCH/DELETE, JSON + GeoJSON
        v
 Flask API (backend/app.py)  -- validates input, calls SQL functions, no geometry in Python
        |  SQL (parameterised)
        v
 PostgreSQL 16 + PostGIS 3.4 (database/)  -- tables, triggers, analysis functions
```

### Repository structure

```
balaka-water-access/
├── README.md
├── setup_windows.bat / start_windows.bat   # one-click setup and start on Windows
├── setup.sh                       # setup on Linux / macOS
├── database/
│   ├── balaka_water.dump          # READY-MADE DATABASE (restored by the setup scripts)
│   ├── prepare_data.sh            # step 0 (optional): cut national datasets down to Balaka
│   ├── load_data.sh               # build the whole database (runs the SQL files below)
│   ├── 01_schema.sql              # tables, keys, spatial indexes, triggers
│   ├── 02_clean_load.sql          # cleaning: NA values, status codes, duplicates, clip, TA join
│   ├── 03_population.sql          # population estimate per settlement
│   ├── 04_analysis_functions.sql  # ALL spatial analysis
│   ├── 05_checks.sql              # data-quality checks
│   ├── demo_queries.sql           # queries to run live in the presentation
│   └── data/                      # small Balaka extracts (GeoJSON + CSV), ready to load
├── backend/
│   ├── app.py                     # Flask API + serves the frontend
│   ├── requirements.txt
│   └── .env.example               # copy to .env; never commit .env
├── frontend/
│   ├── index.html
│   ├── app.js
│   └── style.css
└── docs/
    ├── INSTALL_CLIENT.md          # installing on a Windows laptop, step by step
    ├── BUILD_STEPS.md             # how the system was built, step by step
    ├── PRESENTATION_GUIDE.md      # 6-minute presentation script + likely questions
    ├── API.md                     # endpoint documentation
    ├── slide.pptx / .pdf / .png   # the one presentation slide
    └── screenshots/
```

## 5. Database schema

```mermaid
erDiagram
    boundary {
        int id PK
        text name
        text pcode
        geometry geom "MultiPolygon 4326"
    }
    tas {
        int id PK
        text name
        text pcode UK
        geometry geom "MultiPolygon 4326"
    }
    water_points {
        int id PK
        text code UK "BLK-0001"
        text name
        text source_type
        text status "Functional | Needs repair | Not functional | Unknown"
        int users
        int max_distance_m
        bool water_today
        bool seasonal_shortage
        text quality_issue
        text managed_by
        text ta "set by trigger"
        bool in_district "set by trigger"
        date last_inspected
        text survey_id UK
        geometry geom "Point 4326"
    }
    inspections {
        int id PK
        int water_point_id FK
        date inspected_on
        text status
        int users
        text notes
        text inspector
    }
    villages {
        int id PK
        text name
        text place_type
        text ta
        int buildings
        int population
        geometry geom "Point 4326"
    }
    reports {
        int id PK
        int water_point_id FK
        text report_type
        text description
        text status "open | resolved"
        timestamptz created_at
        geometry geom "Point 4326"
    }
    water_points ||--o{ inspections : "has history"
    water_points ||--o{ reports : "is about"
    tas ||--o{ villages : "contains (spatial join)"
    tas ||--o{ water_points : "contains (spatial join)"
    boundary ||--o{ tas : "contains"
```

- Every table has a primary key, and every spatial table has a **GIST spatial index** on `geom`. Extra GIST indexes on `ST_Transform(geom, 32736)` keep the metre-based queries fast.
- **Trigger `inspections_apply`:** saving an inspection copies its status to `water_points.status`, so the current status is always the latest inspection.
- **Trigger `water_points_locate`:** a new water point gets its TA and the `in_district` flag automatically, by point-in-polygon.

## 6. Setup (run it on your own computer)

The database is shipped **ready-made** as `database/balaka_water.dump` (a PostgreSQL backup, about 0.5 MB), so no GIS data processing is needed to run the app.

### Windows (recommended path for the team)
Full step-by-step guide: **[docs/INSTALL_CLIENT.md](docs/INSTALL_CLIENT.md)**.
1. Install **PostgreSQL 16 or 17**, then **PostGIS** (Stack Builder → Spatial Extensions), then **Python 3.10+** (tick "Add python.exe to PATH").
2. Double-click **`setup_windows.bat`** and type the postgres password. It restores the database, writes `backend\.env` and installs the packages.
3. Double-click **`start_windows.bat`**. The browser opens **http://localhost:5001**.

Run `setup_windows.bat` again at any time to **reset the demo data**.

### Linux / macOS
```bash
PGUSER=postgres ./setup.sh        # asks for the password, restores the database, installs packages
.venv/bin/python backend/app.py   # open http://localhost:5001
```

### Rebuilding the database from the raw data (optional)
The dump is the output of the SQL pipeline in `database/`. To rebuild it (needs GDAL `ogr2ogr` and bash, e.g. Git Bash or the OSGeo4W Shell from QGIS on Windows):
```bash
cp backend/.env.example backend/.env   # put in your PostgreSQL user/password
cd database && ./load_data.sh
```
`load_data.sh` ends by printing data checks. You should see 1 boundary, 12 TAs, 162 water points with 162 baseline inspections, 5,684 settlements, total population 504,349, 0 invalid geometries, and 2 monitored TAs.

To refresh the shipped backup after a rebuild:
`pg_dump -Fc --no-owner --no-privileges --exclude-schema=staging -d balaka_water -f database/balaka_water.dump`

## 7. API (summary)

`distance` is in metres (100–5,000, default 500). `working=Functional` makes only fully functional boreholes count; by default "Needs repair" also counts. Full details: [docs/API.md](docs/API.md).

| Endpoint | Method | Purpose |
|---|---|---|
| `/api/boundary`, `/api/tas`, `/api/villages` | GET | Base layers |
| `/api/water-points?status=&format=csv` | GET | Water points (filter by status, or CSV) |
| `/api/water-points` | POST | Register a new water point |
| `/api/water-points/<id>` | GET | One water point + inspection history |
| `/api/water-points/<id>` | PUT | Edit details |
| `/api/water-points/<id>` | DELETE | Delete |
| `/api/water-points/<id>/inspections` | POST | Record an inspection (trigger updates status) |
| `/api/nearest?lat=&lng=&k=` | GET | Nearest working water point(s) |
| `/api/buffers?distance=` | GET | Merged service area |
| `/api/underserved?distance=&format=` | GET | Underserved settlements (`csv` / `download`) |
| `/api/stats?distance=` | GET | Summary + table by TA |
| `/api/zones` | GET | Thiessen service zones with load |
| `/api/repair-priority?distance=` | GET | Ranked repair list (`format=csv`) |
| `/api/best-sites?distance=&n=` | GET | Best new borehole sites |
| `/api/impact?lat=&lng=&distance=` | GET | People a new borehole at a point would reach |
| `/api/village-access?distance=` | GET | CSV of every settlement with its nearest water point |
| `/api/reports` | GET / POST | List / save community reports |
| `/api/reports/<id>` | PATCH | Mark a report resolved / open |

## 8. Data sources

| Dataset | Source | Used for | Limitations |
|---|---|---|---|
| Water points | *Water Point Functionality and Service Monitoring, Malawi 2023* (Trócaire survey on mWater, published by openwashdata, CC BY 4.0, DOI 10.5281/zenodo.19498016) | 162 boreholes with status, users, distance, tariff, committee | Covers only the boreholes in this survey programme, so only **TA Chanthunya and STA Phalula** have enough points to analyse. Other water sources are not yet in the database. The visit date is not published. |
| Settlements | GRID3 MWI Settlement Extents v3.0 (HDX), built from building footprints | 5,684 demand points with building counts | No names; each settlement polygon is reduced to one point |
| Population | NSO Malawi 2023 projection, Balaka = 504,349 (HDX "Subnational Population Statistics") | District total, split over settlements by building count | Assumes the same number of people per building |
| Admin boundaries | HDX Malawi Subnational Administrative Boundaries (adm2 district, adm3 TAs) | Study area, TA spatial join | – |
| Place names | OpenStreetMap populated places (HOT export via HDX) | Naming boreholes and settlements | Nearest OSM place, not official village names |

We first checked the Water Point Data Exchange (WPdx) and OpenStreetMap, but they have only 1 and 4 water points inside Balaka, so the 2023 survey was the best open source available.

## 9. Main findings (study area: TA Chanthunya + STA Phalula, 457 km², ≈ 70,600 people)

| Walking distance | People within reach | People underserved | Underserved settlements |
|---|---|---|---|
| 250 m | 28.0% | 50,862 | 1,451 of 1,531 |
| **500 m (standard)** | **38.3%** | **43,593** | 1,333 |
| 1 km | 51.8% | 34,025 | 1,114 |

- Only **52%** of the 154 surveyed boreholes are fully functional: 80 functional, 63 need repair, 8 broken, 3 unknown.
- There are **494 people per working borehole**, almost **double the 250-person standard**. If only fully functional boreholes count, it is 883, and access within 500 m falls from 38.3% to **30.8%**.
- The population-weighted average distance to the nearest working borehole is **1.7 km**.
- **54 of 146** Thiessen service zones are overloaded (more than 250 people).
- **Repair priority:** fixing the **8 broken boreholes** would give about 385 people water within 500 m. **33 boreholes that need repair** are the *only* source within 500 m for **3,577 people**, so they should be fixed before they fail. The top three are BLK-0056 near Kankao, BLK-0136 near Kutamba and BLK-0090 near Chitale.
- **5 new boreholes** at the sites found by the maximal covering search would bring **5,369 more people** within 500 m.

## 10. Limitations

1. **Incomplete inventory.** Only the boreholes in the 2023 survey are in the database. Other boreholes, shallow wells and taps exist, so real access is probably better than shown. The system is designed so that officers can add them, and each new TA joins the analysis once it has 10 points.
2. **Straight-line distance** underestimates real walking distance (paths, rivers, hills).
3. **Population per settlement is estimated** from building counts. A large settlement is one point, so its whole population is assigned to one borehole (which inflates some zone loads).
4. **Survey date.** The baseline status is from 2023, and some boreholes may have changed since. That is why inspections can be recorded.

## 11. Team

| Role | Member | Folder |
|---|---|---|
| Data and Database Lead | *RhoneyChilunga* | `database/` |
| Backend and API Lead | *TitusBokosi* | `backend/` |
| Frontend Lead | *RhodneyChilunga* | `frontend/` |
| Documentation and Presentation Lead | *TitusBokosi* | `docs/` |
