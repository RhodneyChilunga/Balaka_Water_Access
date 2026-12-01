# Installing the app on your own computer (Windows)

The database is **already built** and included in the zip as `database\balaka_water.dump`, so you do **not** need to process any GIS data. You install three free programs once, then double-click two files.

Time needed: about 20–30 minutes, mostly downloads. Do it **before** presentation day, with internet.

---

## 1. Install PostgreSQL (the database server)

1. Go to <https://www.postgresql.org/download/windows/> and click **Download the installer** (EDB). Choose **PostgreSQL 17** (16 also works).
2. Run the installer and keep the defaults. Keep all components ticked, including **Stack Builder**.
3. When asked for a **password for the "postgres" user**, choose one and **write it down**. You need it in step 4.
4. Keep port **5432**.
5. At the end, leave **"Launch Stack Builder at exit"** ticked and click Finish.

## 2. Install PostGIS (the spatial extension)

1. In **Stack Builder**, select your PostgreSQL (for example "PostgreSQL 17 on port 5432") and click Next.
2. Open **Spatial Extensions**, tick **PostGIS 3.x Bundle**, then click Next to download and install.
3. Accept the defaults. If it asks to set environment variables or install extra drivers, answering *Yes* is fine.

(If Stack Builder did not open: Start menu → *PostgreSQL 17* → *Application Stack Builder*.)

## 3. Install Python

1. Go to <https://www.python.org/downloads/> and download Python 3.12 or newer.
2. In the first installer screen, **tick "Add python.exe to PATH"**, then click *Install Now*.

## 4. Set up the app (one double-click)

1. Unzip `balaka-water-access.zip` to a simple place, for example `C:\balaka-water-access`. Do not run it from inside the zip.
2. Double-click **`setup_windows.bat`**.
3. Type the **postgres password** from step 1, then press Enter twice (the second Enter keeps port 5432).
4. Wait until you see **"Setup finished"**. The script:
   - creates the database `balaka_water` and restores all the data into it;
   - writes your settings into `backend\.env`;
   - installs the Python packages.

If Windows shows *"Windows protected your PC"*, click **More info**, then **Run anyway**. It is a plain text script, and you can open it in Notepad to read it.

## 5. Run the app

Double-click **`start_windows.bat`**. A black window opens (keep it open), and the browser opens **http://localhost:5001** with the map.

To stop the app, close the black window.

## Resetting the demo data

The demo adds a test borehole, an inspection and maybe a report. To go back to the original data, **run `setup_windows.bat` again**. It replaces the database in a few seconds and skips the Python step.

Do this after rehearsing and again just before presenting.

## Seeing the database itself (for questions)

Open **pgAdmin 4** (installed with PostgreSQL) and go to Servers → PostgreSQL 17 → Databases → **balaka_water** → Schemas → public:
- **Tables:** `water_points`, `inspections`, `villages`, `tas`, `boundary`, `reports`.
- **Functions:** the analysis (`access_stats`, `nearest_water_point`, `service_zones`, `repair_priority` …).
- **Query Tool:** paste queries from `database\demo_queries.sql`, for example `SELECT * FROM repair_priority(500) LIMIT 10;`

## Common problems

| Message | Fix |
|---|---|
| *PostgreSQL was not found* | Install PostgreSQL (step 1) in the default folder `C:\Program Files\PostgreSQL`. |
| *Could not connect to PostgreSQL* | Wrong password, or the service is stopped. Open *Services*, find **postgresql-x64-17** and click Start. |
| *PostGIS is not installed* | Do step 2 (Stack Builder → Spatial Extensions → PostGIS). |
| *Python was not found* | Reinstall Python and tick **Add python.exe to PATH**. |
| Browser says *can't reach this page* | Wait 5 seconds and refresh. Check the black window is still open and shows no error. |
| Map shows but no background tiles | No internet. The background maps come online, but the analysis still works. Use a phone hotspot. |
| *Port 5001 is in use* | Another copy is already running. Close the other black window, or change `PORT=` in `backend\.env`. |

## Rebuilding the database from the raw data (optional, advanced)

The SQL that built the database is in `database\01_schema.sql` … `05_checks.sql`, and `database\load_data.sh` runs it from the files in `database\data\`. This needs GDAL (`ogr2ogr`) and a bash shell such as Git Bash or the OSGeo4W Shell from QGIS. You only need it to show or change how the data was cleaned. The `.dump` file is the result of exactly this process.
