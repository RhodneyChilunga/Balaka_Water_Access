# API documentation

Base URL when running locally: `http://localhost:5001/api`

- All responses are JSON. Map layers are GeoJSON `FeatureCollection`s in WGS 84 (EPSG:4326).
- Errors return an HTTP status code and `{"error": "message"}`: 400 for bad input, 404 when not found, 500 for a database error.
- Every query is parameterised (no SQL is built from user text).

## Common parameters

| Parameter | Meaning | Allowed | Default |
|---|---|---|---|
| `distance` | Maximum walking distance in metres | 100–5000 | 500 |
| `working` | Comma list of statuses that count as working | `Functional`, `Needs repair`, `Not functional`, `Unknown` | `Functional,Needs repair` |
| `lat`, `lng` | A location in or near Balaka | lat −15.45 to −14.65, lng 34.70 to 35.40 | – |

## Layers (read)

| Endpoint | Returns |
|---|---|
| `GET /boundary` | Balaka district polygon |
| `GET /tas` | 12 Traditional Authorities; `monitored` = true when the TA has ≥ 10 water points |
| `GET /villages` | 5,684 settlements: `name`, `place_type`, `ta`, `population`, `monitored` |
| `GET /water-points?status=Functional,Needs repair` | Water points with all attributes. Add `&format=csv` for a CSV download. |
| `GET /water-points/<id>` | `{water_point: {...}, inspections: [...]}`: details plus full history, newest first |

## Water point management (create / update / delete)

### `POST /water-points` (register a new water point)
```json
{ "lat": -15.12, "lng": 34.93, "name": "Borehole at Kankao school",
  "source_type": "Borehole", "status": "Functional", "users": 250,
  "managed_by": "Water Point Committee", "inspector": "J. Banda" }
```
- `lat`/`lng` are required. `source_type` is one of `Borehole`, `Protected well`, `Tap / kiosk`, `Other`.
- The database gives it the next code (`BLK-0163` …). A trigger fills `ta` and `in_district`.
- A first inspection is saved at the same time.
- Response `201`: `{"water_point": {"id", "code", "name", "status", "ta", "in_district"}}`

### `PUT /water-points/<id>` (edit details)
Body fields (all optional): `name`, `source_type`, `users`, `managed_by`, `current_issue`, and `lat` + `lng` together to move the point. Status is **not** edited here: it changes through inspections, so the history stays complete.

### `DELETE /water-points/<id>`
Deletes the point and its inspections (`ON DELETE CASCADE`). Reports linked to it keep the report but lose the link (`ON DELETE SET NULL`).

### `POST /water-points/<id>/inspections` (monitoring)
```json
{ "inspected_on": "2026-12-02", "status": "Functional", "users": 300,
  "water_today": true, "notes": "Pump rods replaced", "inspector": "Area mechanic" }
```
- `status` is required.
- `inspected_on` defaults to today and cannot be in the future.
- The trigger `inspections_apply` copies `status`, `users`, `water_today` and the date onto the water point.
- Response `201`: `{"inspection": {...}, "water_point": {"id", "code", "status", "last_inspected"}}`

## Analysis (all computed by PostGIS functions)

| Endpoint | PostGIS function | Returns |
|---|---|---|
| `GET /nearest?lat=&lng=&k=3` | `nearest_water_point` | `nearest` and `results`: code, name, status, users, `distance_m`, `walk_minutes` (4 km/h) |
| `GET /buffers?distance=` | `service_area` | One merged polygon: land within `distance` of a working point |
| `GET /underserved?distance=` | `underserved_villages` | Settlements with no working point within `distance`. `format=csv` or `format=download` (GeoJSON file). |
| `GET /village-access?distance=` | `village_access` | CSV: every study-area settlement with its nearest working point and distance |
| `GET /stats?distance=` | `access_stats`, `ta_stats` | `summary` (counts, % served, people per working point, average distance, farthest settlement…) and `by_ta` |
| `GET /zones` | `service_zones` | Thiessen polygons: `zone_population`, `load_ratio` (= people ÷ 250), `overloaded` |
| `GET /repair-priority?distance=` | `repair_priority` | Broken / needs-repair boreholes ranked by `people_depending`. `format=csv` available. |
| `GET /best-sites?distance=&n=5` | `best_new_sites` | `n` suggested new borehole sites with `population_covered` |
| `GET /impact?lat=&lng=&distance=` | `suggestion_impact` | `villages_gained`, `population_gained` for a new borehole at the point |

## Community reports

| Endpoint | Body | Notes |
|---|---|---|
| `GET /reports` | – | GeoJSON, newest first |
| `POST /reports` | `{lat, lng, report_type, description, reporter?, water_point_id?}` | `report_type` is one of `broken_water_point`, `new_borehole_request`, `water_quality`, `data_error`, `other`. `description` is 3–1000 characters. |
| `PATCH /reports/<id>` | `{"status": "resolved"}` or `"open"` | |

## Health check
`GET /health` → `{"status": "ok", "water_points": 162, "inspections": 162, "villages": 5684, "postgis": "3.4.2"}`

## Example error
`GET /nearest?lat=-13&lng=34.9` → `400 {"error": "'lat' must be between -15.45 and -14.65"}`
