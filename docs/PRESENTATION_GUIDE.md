# Presentation guide (live, 6 minutes, strictly timed)

**When:** 2 December, 13:00, COM Lab 2
**Format:** Slide **1 min** → live demo **3 min** → questions **2 min**. Every member must speak and be ready for questions.

Speakers below are labelled **A, B, C, D**. Assign them to your members. If you are 3 people, D's lines go to C. If you are 5 or more, split the demo steps.

---

## Before you leave home (the day before)

1. On the laptop you will present from, follow **docs/INSTALL_CLIENT.md**: install PostgreSQL + PostGIS and Python, then double-click `setup_windows.bat`.
2. **Work offline-safe:**
   - The map tiles and Leaflet come from the internet. If the lab Wi-Fi is weak, use a phone hotspot.
   - The analysis itself is local and does not need the internet.
3. Rehearse the full 6 minutes **at least twice with a timer**.
4. Charge the laptop and bring the charger and an HDMI adapter.

## 10 minutes before your turn

1. Reset the demo data: double-click `setup_windows.bat` (removes rehearsal points, inspections and reports in a few seconds).
2. Double-click `start_windows.bat`. The browser opens `http://localhost:5001`. Wait until the status says **"Done in … s"**.
3. Open `docs/slide.pptx` (or `slide.png`) full screen in a second window.
4. Optional: pgAdmin 4 open on the `balaka_water` database (Query Tool), in case an examiner asks to see the database.
5. Zoom the browser to about 90% so the side panel and map both fit on the projector.

---

## Part 1 · The slide (1 minute) · Speaker A

Show `docs/slide.pptx`. Read at a calm pace (about 140 words):

> "Our project is the **Balaka Water Access and Borehole Monitoring System**.
> The spatial problem: many people in Balaka live far from a working water point, and many boreholes are broken. The national standard is a water point within **500 metres** and no more than **250 people per borehole**. We need to know who is underserved, where, and which boreholes to fix first.
> We used real 2023 survey data for 154 boreholes in TA Chanthunya and STA Phalula, GRID3 settlements and NSO population, all stored in **PostgreSQL with PostGIS**.
> The spatial methods, all running in the database, are: **buffer analysis**, **nearest-neighbour analysis**, **point-in-polygon and spatial join** to count people, **spatial difference** to find underserved settlements, **Thiessen polygons** to measure borehole overload, a **unique-catchment** analysis to rank repairs, and **maximal covering** to suggest new borehole sites.
> The result: only **38%** of people are within 500 metres, and there are **494 people per working borehole**, almost double the standard. Now the demo."

## Part 2 · Live demo (3 minutes)

Keep your hands on the mouse and talk while clicking. The times below are cumulative.

### 0:00–0:30 · The data and the map · Speaker B
- Point at the map. "These are 162 boreholes from the database, coloured by status: green functional, amber needs repair, red broken."
- Point out that the grey hatched TAs have no monitoring data yet.
- Click one green borehole. Card 4 shows its details and inspection history. "Every attribute comes from the `water_points` table, and the history from the `inspections` table."

### 0:30–1:15 · Buffer, point-in-polygon and the slider · Speaker B
- "The blue area is a **500 m buffer** around every working borehole, merged with ST_Union. Red dots are **underserved settlements**: no working water point within 500 m (spatial difference)."
- Read card 2: **38.3%** served, **43,593** people underserved, **494** people per working point.
- Click **1 km** → about 52%. Click back to **500 m**.
- Untick **"Count boreholes that need repair as working"** → about 31%. "If the amber pumps fail, access drops to 31%." Tick it again.

### 1:15–1:45 · Nearest neighbour · Speaker C
- Tab **"Nearest water"** is selected. Click on **Rivirivi** (north of the study area, around lat −15.02, lng 34.96; a big red dot).
- "PostGIS uses the `<->` nearest-neighbour operator. The nearest working borehole is about **3.1 km** away, over 45 minutes each way carrying water."

### 1:45–2:20 · CREATE: add a new borehole (database write) · Speaker C
- Click tab **"Add water point"**. Click on the same red dot at Rivirivi.
- Name it "New borehole Rivirivi", status Functional, users 250. Click **Save water point to database**.
- "It is saved with an INSERT. A **trigger** found its TA by point-in-polygon. The analysis re-ran: people served went from 38.3% to about 40%."

### 2:20–2:50 · Monitoring and repair priority · Speaker D
- In card 5 **Repair priority**, click **#1 BLK-0056 near Kankao**. "Unique catchment analysis: about 490 people have no other working borehole within 500 m, so fix this one first."
- In card 4, record an inspection: status **Functional**, notes "Pump rods replaced". Click **Save inspection**.
- "The inspection is stored in history, and a **trigger** updates the current status. It turned green and left the repair list."

### 2:50–3:00 · Thiessen zones and new sites · Speaker D
- Layer switcher → tick **Thiessen service zones**. "Each zone is the area closest to one borehole. Orange and red zones serve more than 250 people."
- If there is time, click **Find 5 best new sites**: "5 new boreholes here would serve 5,369 more people."
- Stop at 3:00. Say "Thank you, we welcome questions."

> **If something fails live:** stay calm, say "let me show it from the database", and run the matching query in `database/demo_queries.sql` in psql. Screenshots are in `docs/screenshots/` as a last resort.

## Part 3 · Questions (2 minutes) · everyone

Whoever owns the topic answers: **B** for data and database, **C** for backend and SQL, **D** for frontend and analysis, **A** for the problem and the methods.

### The problem and the methods
- **Why is this a spatial problem?** Access depends on the distance between people and working water points. That is a location question, not just a count.
- **Why 500 m and 250 people?** These are Malawi's rural water supply standards for boreholes. The slider lets you test other distances.
- **What is a buffer?** A zone of fixed distance around a feature. We used `ST_Buffer` in metres, then `ST_Union` to merge the circles into one served area.
- **What is point-in-polygon?** Testing whether a point lies inside a polygon (`ST_Intersects`). We use it to count settlements inside the served area and to find each point's TA.
- **What are Thiessen / Voronoi polygons?** Each polygon contains all the land closer to one borehole than to any other, so it shows the natural catchment of each borehole. We sum the people inside and compare with 250.
- **How does the repair priority work?** For every broken or needs-repair borehole, we count the people within 500 m who have **no other** working borehole within 500 m. More dependent people means a higher priority.
- **How does "best new sites" work?** It is a greedy maximal covering model. Group underserved people into grid cells, try candidate sites, pick the one covering the most people, remove those people, and repeat 5 times.

### The database
- **Which tables?** `water_points`, `inspections` (history), `villages`, `tas`, `boundary` and `reports`. Primary keys everywhere, and foreign keys from inspections and reports to water points.
- **What do the triggers do?**
  - `inspections_apply` copies the latest inspection's status onto the water point.
  - `water_points_locate` gives new points their TA automatically.
- **What is a GIST index?** A spatial index (R-tree-like) that lets PostGIS skip far-away features. Every `geom` has one, plus one on the UTM-transformed geometry.
- **Which CRS and why?** Data is stored in WGS 84 (4326) for the web map. Distances are calculated in UTM 36S (32736) so they are in metres; distances in degrees are meaningless.
- **What does `<->` do?** It is PostGIS's index-assisted nearest-neighbour operator. It finds the nearest points without measuring the distance to every one.
- **How was the data cleaned?**
  - "NA" converted to NULL
  - status labels standardised
  - duplicates within 10 m removed
  - invalid geometries fixed with `ST_MakeValid`
  - clipped to Balaka plus a 5 km border zone (edge effect)
- **How was population estimated?** The NSO 2023 district total (504,349) was split over GRID3 settlements by building count.

### The code
- **Where is the analysis done?** Only in PostGIS SQL functions (`04_analysis_functions.sql`). Flask validates input and calls them, and Leaflet draws the results.
- **How do you prevent SQL injection?** Parameterised queries (`%s`), never joining user text into SQL. Input is also validated (ranges, allowed values, lengths).
- **Where is the password?** In `backend/.env`, which is in `.gitignore`, so it is never pushed to GitHub.

### Limitations (say them honestly)
- **Why only 2 TAs?** The open survey data covers only TA Chanthunya and STA Phalula. WPdx and OpenStreetMap had only 1 and 4 points in Balaka. The system is built so officers can add water points, and any TA with 10+ points joins the analysis automatically.
- **Is 38% real?** It is a lower bound. Other boreholes, shallow wells and taps not in the survey also exist. Distances are straight-line, which understates real walking distance.
- **Future work:** road and path network distance with pgRouting, adding all district water points, user logins for field officers, and a mobile data-collection form.

---

## Key numbers to remember

| | Value |
|---|---|
| Boreholes in study area | 154 (80 functional, 63 need repair, 8 broken, 3 unknown) |
| Study area | TA Chanthunya + STA Phalula, 457 km², ≈ 70,600 people, 1,531 settlements |
| Within 500 m of a working borehole | **38.3%** (30.8% if only fully functional count) |
| Underserved people (500 m) | **43,593** |
| People per working borehole | **494** (standard 250) |
| Average distance to nearest working borehole | 1.7 km |
| Overloaded service zones | 54 of 146 |
| Top repair priority | BLK-0056 near Kankao (≈ 490 people depend on it) |
| 5 new boreholes would serve | 5,369 more people |

---

## Putting the code on GitHub (required: public repository link)

The code is ready in this folder, but it has **not** been pushed anywhere yet, so that each member can make their own commits.

1. One member creates a **public** repository on GitHub named `balaka-water-access`. Leave it empty: no README.
2. That member runs:
   ```bash
   cd balaka-water-access
   git init -b main
   git add README.md .gitignore docs
   git commit -m "Project README and documentation"
   git remote add origin https://github.com/<user>/balaka-water-access.git
   git push -u origin main
   ```
3. Add the other members as collaborators (Settings → Collaborators). Each member then commits the folder they will explain:
   - Database lead: `git add database && git commit -m "Database schema, cleaning and PostGIS analysis functions" && git push`
   - Backend lead: `git add backend && git commit -m "Flask API" && git push`
   - Frontend lead: `git add frontend && git commit -m "Leaflet web map" && git push`

   (Pull first with `git pull` if someone pushed before you.)
4. Put your names in the README "Team" table and on the slide ("Group __"), then commit.
5. Log out of GitHub and open the link to check it is **public**. Submit that link.

`.gitignore` already keeps `.venv/` and `backend/.env` (passwords) out of Git.
