/* Balaka Water Access & Borehole Monitoring - frontend (Leaflet)
 *
 * The browser does NO spatial analysis. Every number and shape comes from the
 * Flask API, which calls PostGIS functions. This file only draws the results
 * and sends new data (water points, inspections, reports) to the database.
 */
'use strict';

const API = '/api';
const STATUS_COLORS = {
  'Functional': '#16a34a', 'Needs repair': '#f59e0b', 'Not functional': '#dc2626', 'Unknown': '#64748b'
};
const SERVED = '#0e7490';      // settlements with water nearby
const UNDERSERVED = '#b91c1c'; // settlements without
const OUTSIDE = '#94a3b8';     // settlements in TAs with no monitoring data

// ---------- small helpers ---------------------------------------------------
const $ = (id) => document.getElementById(id);
const fmt = (n) => (n === null || n === undefined) ? '–' : Number(n).toLocaleString('en-GB');
const dist = (m) => (m === null || m === undefined) ? '–' : (m >= 1000 ? (m / 1000).toFixed(1) + ' km' : Math.round(m) + ' m');
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const pill = (status) => `<span class="pill" style="--c:${STATUS_COLORS[status] || STATUS_COLORS.Unknown}">${esc(status)}</span>`;
const yesNo = (b) => b === true ? 'Yes' : b === false ? 'No' : '–';

async function getJSON(url, options) {
  const res = await fetch(url, options);
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(data.error || `Request failed (${res.status})`);
  return data;
}
const sendJSON = (url, method, body) => getJSON(url, {
  method, headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body)
});

function setStatus(el, text, kind) {
  el.textContent = text;
  el.className = 'status' + (kind ? ' ' + kind : '');
}

// ---------- current settings ------------------------------------------------
function distanceM() { return parseInt($('distance').value, 10); }
function query(extra = {}) {
  const p = new URLSearchParams({ distance: distanceM(), ...extra });
  if (!$('countRepair').checked) p.set('working', 'Functional');
  return p.toString();
}
function isWorking(status) {
  return status === 'Functional' || (status === 'Needs repair' && $('countRepair').checked);
}

// ---------- map and basemaps ------------------------------------------------
const map = L.map('map', { preferCanvas: true, zoomControl: true }).setView([-15.03, 35.05], 10);

const basemaps = {
  'Light grey (Esri)': L.tileLayer('https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Light_Gray_Base/MapServer/tile/{z}/{y}/{x}', {
    maxZoom: 16, attribution: 'Tiles &copy; Esri, HERE, Garmin, &copy; OpenStreetMap contributors' }),
  'OpenStreetMap': L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
    maxZoom: 19, attribution: '&copy; OpenStreetMap contributors' }),
  'Satellite (Esri)': L.tileLayer('https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}', {
    maxZoom: 19, attribution: 'Imagery &copy; Esri' })
};
basemaps['Light grey (Esri)'].addTo(map);

// Panes control drawing order: zones < buffers < settlements < water points
map.createPane('zones').style.zIndex = 380;
map.createPane('buffers').style.zIndex = 390;
map.createPane('villages').style.zIndex = 410;
map.createPane('points').style.zIndex = 430;

function zoneColor(ratio) {           // people per point / 250
  if (ratio > 3) return '#7f1d1d';
  if (ratio > 2) return '#dc2626';
  if (ratio > 1) return '#f97316';
  return '#22c55e';
}

const layers = {
  boundary: L.geoJSON(null, { style: { color: '#0f172a', weight: 2.5, fill: false }, interactive: false }),
  tas: L.geoJSON(null, {
    style: (f) => f.properties.monitored
      ? { color: '#0e7490', weight: 1.5, dashArray: null, fillOpacity: 0 }
      : { color: '#94a3b8', weight: 1, dashArray: '3 3', fillColor: '#94a3b8', fillOpacity: 0.12 },
    onEachFeature: (f, l) => l.bindTooltip(`${esc(f.properties.name)}${f.properties.monitored ? '' : ' (no monitoring data yet)'}`, { sticky: true })
  }),
  zones: L.geoJSON(null, {
    pane: 'zones',
    style: (f) => ({ color: '#334155', weight: 0.6, fillColor: zoneColor(f.properties.load_ratio), fillOpacity: 0.35 }),
    onEachFeature: (f, l) => {
      const p = f.properties;
      l.bindPopup(`<h3>Service zone of ${esc(p.code)}</h3>${esc(p.name)} ${pill(p.status)}<br>
        People living closest to this point: <strong>${fmt(p.zone_population)}</strong> (${fmt(p.villages)} settlements)<br>
        Load: <strong>${p.load_ratio}×</strong> the 250-person standard${p.overloaded ? ' (overloaded)' : ''}<br>
        Users reported in survey: ${fmt(p.reported_users)} · zone area ${p.area_sqkm} km²`);
    }
  }),
  buffers: L.geoJSON(null, {
    pane: 'buffers',
    style: { color: '#0891b2', weight: 1, fillColor: '#06b6d4', fillOpacity: 0.15 },
    interactive: false
  }),
  villages: L.geoJSON(null, {
    pane: 'villages',
    pointToLayer: (f, ll) => L.circleMarker(ll, {
      pane: 'villages', radius: villageRadius(f.properties.population) * 0.8, weight: 0,
      fillColor: f.properties.monitored ? SERVED : OUTSIDE, fillOpacity: f.properties.monitored ? 0.45 : 0.3
    }),
    onEachFeature: (f, l) => l.on('click', () => { clickedVillage = f.properties; })
  }),
  underserved: L.geoJSON(null, {
    pane: 'villages',
    pointToLayer: (f, ll) => L.circleMarker(ll, {
      pane: 'villages', radius: villageRadius(f.properties.population),
      weight: 0, fillColor: UNDERSERVED, fillOpacity: 0.75
    }),
    onEachFeature: (f, l) => l.on('click', () => { clickedVillage = f.properties; })
  }),
  points: L.geoJSON(null, {
    pane: 'points',
    pointToLayer: (f, ll) => {
      const p = f.properties, c = STATUS_COLORS[p.status] || STATUS_COLORS.Unknown;
      return L.circleMarker(ll, {
        pane: 'points', radius: 6, color: p.in_district ? '#fff' : c, weight: 2,
        fillColor: p.in_district ? c : '#fff', fillOpacity: 1
      });
    },
    onEachFeature: (f, l) => {
      const p = f.properties;
      l.bindTooltip(`${esc(p.code)} · ${esc(p.status)}`);
      l.on('click', (e) => { L.DomEvent.stopPropagation(e); selectWaterPoint(p.id); });
    }
  }),
  sites: L.layerGroup(),
  reports: L.layerGroup(),
  nearest: L.layerGroup(),
  highlight: L.layerGroup()
};

['boundary', 'tas', 'buffers', 'villages', 'underserved', 'points', 'sites', 'reports', 'nearest', 'highlight']
  .forEach((k) => layers[k].addTo(map));

L.control.layers(basemaps, {
  'District boundary': layers.boundary,
  'Traditional Authorities': layers.tas,
  'Water points': layers.points,
  'Service area (buffers)': layers.buffers,
  'Thiessen service zones (load)': layers.zones,
  'All settlements': layers.villages,
  'Underserved settlements (red)': layers.underserved,
  'Suggested new boreholes': layers.sites,
  'Community reports': layers.reports
}, { collapsed: window.innerWidth < 800 }).addTo(map);
L.control.scale({ imperial: false }).addTo(map);

// Load the zones only when the layer is switched on (it is a heavier query)
map.on('overlayadd', (e) => { if (e.layer === layers.zones) loadZones(); });

// Legend
const legend = L.control({ position: 'bottomright' });
legend.onAdd = () => {
  const d = L.DomUtil.create('div', 'legend' + (window.innerWidth < 800 ? ' collapsed' : ''));
  L.DomEvent.disableClickPropagation(d);
  d.addEventListener('click', (e) => { if (e.target.closest('.legend-title')) d.classList.toggle('collapsed'); });
  const st = Object.entries(STATUS_COLORS).map(([t, c]) =>
    `<div class="row"><span class="sw" style="background:${c};border:2px solid #fff;box-shadow:0 0 0 1px ${c}"></span>${t}</div>`).join('');
  d.innerHTML = `<strong class="legend-title" title="Show / hide">Legend ▾</strong><div class="legend-body">${st}
    <div class="row"><span class="sw" style="background:#fff;border:2px solid #16a34a"></span>Water point outside Balaka</div>
    <div class="row"><span class="sw" style="background:${UNDERSERVED}"></span>Underserved settlement</div>
    <div class="row"><span class="sw" style="background:${SERVED};opacity:.6"></span>Served settlement</div>
    <div class="row"><span class="sw" style="background:${OUTSIDE};opacity:.6"></span>Settlement, TA not monitored</div>
    <div class="row"><span class="sq" style="background:rgba(6,182,212,.25);border:1px solid #0891b2"></span>Within reach of water</div>
    <div class="row"><span class="sq" style="background:rgba(148,163,184,.3);border:1px dashed #94a3b8"></span>TA with no monitoring data</div>
    <div class="row"><span class="sq" style="background:#f97316;opacity:.6"></span>Zone load &gt; 250 people</div>
    <div class="row"><span class="sw" style="background:#7c3aed"></span>Suggested new borehole</div>
    <div class="row"><span class="sq" style="background:#be185d;border-radius:2px"></span>Community report</div></div>`;
  return d;
};
legend.addTo(map);

function villageRadius(pop) { return Math.max(1.5, Math.min(9, 1 + Math.sqrt(pop || 0) / 7)); }

// ---------- loading the layers ------------------------------------------------
let clickedVillage = null;
let pointsData = { features: [] };

async function loadBaseLayers() {
  const [boundary, tas, villages] = await Promise.all([
    getJSON(`${API}/boundary`), getJSON(`${API}/tas`), getJSON(`${API}/villages`)
  ]);
  layers.boundary.addData(boundary);
  layers.tas.clearLayers().addData(tas);
  layers.villages.clearLayers().addData(villages);
  // Start zoomed on the monitored TAs (that is where the data is)
  const mon = L.featureGroup(layers.tas.getLayers().filter((l) => l.feature.properties.monitored));
  map.fitBounds((mon.getLayers().length ? mon : layers.boundary).getBounds(), { padding: [10, 10] });
}

async function loadWaterPoints() {
  pointsData = await getJSON(`${API}/water-points`);
  layers.points.clearLayers().addData(pointsData);
  const sel = $('rWp'), keep = sel.value;
  sel.innerHTML = '<option value="">None</option>' + pointsData.features
    .map((f) => `<option value="${f.properties.id}">${esc(f.properties.code)} ${esc(f.properties.name)}</option>`).join('');
  sel.value = keep;
}

async function loadZones() {
  try {
    layers.zones.clearLayers().addData(await getJSON(`${API}/zones?${query()}`));
  } catch (err) { setStatus($('status'), err.message, 'error'); }
}

// ---------- the analysis: buffers + underserved + stats ----------------------
let runId = 0;
async function runAnalysis() {
  const id = ++runId;
  const status = $('status');
  setStatus(status, 'Running PostGIS analysis…');
  const t0 = performance.now();
  try {
    const q = query();
    const [buffers, underserved, stats, repair] = await Promise.all([
      getJSON(`${API}/buffers?${q}`),
      getJSON(`${API}/underserved?${q}`),
      getJSON(`${API}/stats?${q}`),
      getJSON(`${API}/repair-priority?${q}`)
    ]);
    if (id !== runId) return; // a newer run started meanwhile
    layers.buffers.clearLayers().addData(buffers);
    layers.underserved.clearLayers().addData(underserved);
    showStats(stats);
    showRepair(repair);
    updateDownloads();
    if (map.hasLayer(layers.zones)) loadZones();
    layers.sites.clearLayers(); $('bestSites').innerHTML = '';
    setStatus(status, `Done in ${((performance.now() - t0) / 1000).toFixed(1)} s · ${fmt(underserved.features.length)} underserved settlements`, 'ok');
  } catch (err) {
    if (id === runId) setStatus(status, err.message, 'error');
  }
}

function showStats({ summary: s, by_ta }) {
  $('summaryFor').textContent = `within ${dist(s.distance_m)}`;
  $('studyNote').innerHTML = `Study area: <strong>${(s.study_tas || []).map(esc).join(', ') || 'none'}</strong>
    (${fmt(s.study_area_sqkm)} km², ${fmt(s.population_total)} people), the TAs with monitoring data.`;
  $('sWp').textContent = fmt(s.water_points);
  $('sWpBreak').textContent = `(${s.functional} OK · ${s.needs_repair} need repair · ${s.not_functional} broken)`;
  $('sFunc').textContent = (s.pct_fully_functional ?? 0) + '%';
  $('sPctServed').textContent = (s.pct_population_served ?? 0) + '%';
  $('sUnderPop').textContent = fmt(s.population_underserved);
  $('sUnderVil').textContent = `in ${fmt(s.villages_underserved)} of ${fmt(s.villages_total)} settlements`;
  $('sPerPoint').textContent = fmt(s.people_per_working_point);
  $('sAvgDist').textContent = dist(s.avg_distance_m_weighted);
  $('sFarthest').textContent = s.farthest_village
    ? `Farthest settlement: ${s.farthest_village} (${s.farthest_village_ta}), ${dist(s.farthest_distance_m)} from the nearest working water point. ${s.pct_area_covered}% of the study area is within ${dist(s.distance_m)}.`
    : '';

  $('taTable').querySelector('tbody').innerHTML = by_ta.map((r) => `
    <tr class="clickable${r.monitored ? '' : ' dim'}" data-ta="${esc(r.ta)}">
      <td>${esc(r.ta)}</td>
      <td class="r">${fmt(r.water_points)}</td>
      <td class="r">${r.monitored ? fmt(r.people_per_working) : '–'}</td>
      <td class="r">${r.monitored ? `${fmt(r.underserved_population)} (${r.pct_underserved}%)` : 'no data'}</td>
    </tr>`).join('');
}

function showRepair({ items }) {
  $('repairTable').querySelector('tbody').innerHTML = items.slice(0, 15).map((r) => `
    <tr class="clickable" data-id="${r.water_point_id}" title="${esc(r.reason)}">
      <td>${r.rank}</td><td>${esc(r.code)}<br><span class="muted">${esc(r.name)}</span></td>
      <td>${pill(r.status)}</td><td class="r">${fmt(r.people_depending)}</td>
    </tr>`).join('') || '<tr><td colspan="4" class="muted">No boreholes need repair.</td></tr>';
}
$('repairTable').addEventListener('click', (e) => {
  const tr = e.target.closest('tr[data-id]');
  if (tr) selectWaterPoint(+tr.dataset.id, true);
});

// Click a TA row -> zoom to it
$('taTable').addEventListener('click', (e) => {
  const tr = e.target.closest('tr[data-ta]');
  if (!tr) return;
  layers.tas.eachLayer((l) => {
    if (l.feature.properties.name === tr.dataset.ta) {
      map.fitBounds(l.getBounds());
      l.setStyle({ color: '#7c3aed', weight: 3, dashArray: null });
      setTimeout(() => layers.tas.resetStyle(l), 2500);
    }
  });
});

function updateDownloads() {
  const q = query();
  $('dlCsv').href = `${API}/underserved?${q}&format=csv`;
  $('dlGeo').href = `${API}/underserved?${q}&format=download`;
  $('dlAll').href = `${API}/village-access?${q}`;
  $('dlRepair').href = `${API}/repair-priority?${q}&format=csv`;
}

// ---------- controls ---------------------------------------------------------
let debounce;
function onDistanceChange() {
  $('distanceLabel').textContent = dist(distanceM());
  document.querySelectorAll('.chip').forEach((c) => c.classList.toggle('active', +c.dataset.m === distanceM()));
  clearTimeout(debounce);
  debounce = setTimeout(runAnalysis, 300);
}
$('distance').addEventListener('input', onDistanceChange);
document.querySelectorAll('.chip').forEach((c) => c.addEventListener('click', () => {
  $('distance').value = c.dataset.m;
  onDistanceChange();
}));
$('countRepair').addEventListener('change', runAnalysis);

// ---------- click on the map: nearest / add point / report -------------------
let mode = 'nearest';
let addMarker = null;
let reportMarker = null;

document.querySelectorAll('.tab').forEach((t) => t.addEventListener('click', () => {
  mode = t.dataset.mode;
  document.querySelectorAll('.tab').forEach((x) => x.classList.toggle('active', x === t));
  $('nearestBox').classList.toggle('hidden', mode !== 'nearest');
  $('addForm').classList.toggle('hidden', mode !== 'add');
  $('reportForm').classList.toggle('hidden', mode !== 'report');
}));
map.getContainer().style.cursor = 'crosshair';

map.on('click', (e) => {
  const village = clickedVillage; clickedVillage = null;
  if (mode === 'nearest') findNearest(e.latlng, village);
  else if (mode === 'add') placeAdd(e.latlng);
  else placeReport(e.latlng);
});

async function findNearest(latlng, village) {
  const p = new URLSearchParams({ lat: latlng.lat.toFixed(6), lng: latlng.lng.toFixed(6), k: 3 });
  if (!$('countRepair').checked) p.set('working', 'Functional');
  try {
    const data = await getJSON(`${API}/nearest?${p}`);
    const n = data.nearest;
    layers.nearest.clearLayers();
    L.polyline([latlng, [n.lat, n.lng]], { color: '#111', weight: 2, dashArray: '6 6' }).addTo(layers.nearest);
    L.circleMarker(latlng, { radius: 5, color: '#111', fillColor: '#fff', fillOpacity: 1, weight: 2 })
      .addTo(layers.nearest)
      .bindPopup(`${village ? `<h3>${esc(village.name)}</h3>Population ≈ ${fmt(village.population)}<br>` : ''}
        Nearest working water point: <strong>${esc(n.code)}</strong><br>${dist(n.distance_m)} (≈ ${n.walk_minutes} min walk one way)`)
      .openPopup();
    const ok = n.distance_m <= distanceM();
    $('nearestResult').innerHTML = `
      <div class="result">
        ${village ? `<div><strong>${esc(village.name)}</strong> · ≈ ${fmt(village.population)} people</div>` : ''}
        <div>Nearest working water point: <strong>${esc(n.code)}</strong> ${esc(n.name)} ${pill(n.status)}</div>
        <div class="big">${dist(n.distance_m)}</div>
        <div>≈ ${n.walk_minutes} min walk one way (≈ ${2 * n.walk_minutes} min round trip) ·
          <span style="color:${ok ? 'var(--good)' : 'var(--bad)'}">${ok ? 'within' : 'beyond'} ${dist(distanceM())}</span></div>
        <ol class="nearest-list">${data.results.map((r) =>
          `<li data-id="${r.water_point_id}">${esc(r.code)} · ${dist(r.distance_m)} · ${esc(r.status)} · ${fmt(r.users)} users</li>`).join('')}</ol>
      </div>`;
  } catch (err) {
    $('nearestResult').innerHTML = `<p class="status error">${esc(err.message)}</p>`;
  }
}
$('nearestResult').addEventListener('click', (e) => {
  const li = e.target.closest('li[data-id]');
  if (li) selectWaterPoint(+li.dataset.id, true);
});

// ---------- CREATE: add a new water point ------------------------------------
function placeAdd(latlng) {
  if (addMarker) addMarker.setLatLng(latlng);
  else {
    addMarker = L.marker(latlng, { draggable: true }).addTo(map);
    addMarker.on('dragend', () => showAddCoords(addMarker.getLatLng()));
  }
  showAddCoords(latlng);
}
function showAddCoords(ll) { $('aCoords').textContent = `Location: ${ll.lat.toFixed(5)}, ${ll.lng.toFixed(5)}`; }

$('addForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const st = $('aStatusMsg');
  if (!addMarker) return setStatus(st, 'Click the map first to set the location.', 'error');
  const ll = addMarker.getLatLng();
  $('aSubmit').disabled = true;
  try {
    const r = await sendJSON(`${API}/water-points`, 'POST', {
      lat: ll.lat, lng: ll.lng, name: $('aName').value, source_type: $('aType').value,
      status: $('aStatus').value, users: $('aUsers').value, managed_by: $('aManaged').value,
      inspector: $('aInspector').value
    });
    const w = r.water_point;
    setStatus(st, `Saved as ${w.code} in ${w.ta || 'no TA'}. The analysis has been re-run.`, 'ok');
    map.removeLayer(addMarker); addMarker = null;
    $('aCoords').textContent = 'Location: not set. Click the map.';
    $('aName').value = ''; $('aUsers').value = '';
    await loadWaterPoints();
    await refreshStudyArea();
    runAnalysis();
    selectWaterPoint(w.id);
  } catch (err) {
    setStatus(st, err.message, 'error');
  } finally {
    $('aSubmit').disabled = false;
  }
});

// The study area can grow when points are added, so reload TAs and settlements
async function refreshStudyArea() {
  const [tas, villages] = await Promise.all([getJSON(`${API}/tas`), getJSON(`${API}/villages`)]);
  layers.tas.clearLayers().addData(tas);
  layers.villages.clearLayers().addData(villages);
}

// ---------- READ / UPDATE / DELETE: one water point -------------------------
let selectedId = null;

async function selectWaterPoint(id, zoom) {
  selectedId = id;
  try {
    const { water_point: w, inspections } = await getJSON(`${API}/water-points/${id}`);
    layers.highlight.clearLayers();
    L.circleMarker([w.lat, w.lng], { radius: 13, color: '#7c3aed', weight: 3, fill: false, interactive: false })
      .addTo(layers.highlight);
    if (zoom) map.setView([w.lat, w.lng], Math.max(map.getZoom(), 14));
    $('wpEmpty').classList.add('hidden');
    $('wpDetails').classList.remove('hidden');
    $('wpInfo').innerHTML = `
      <div><strong>${esc(w.code)}</strong> · ${esc(w.name)} ${pill(w.status)}</div>
      <dl class="kv">
        <dt>Type</dt><dd>${esc(w.source_type)}</dd>
        <dt>TA</dt><dd>${esc(w.ta || '–')}</dd>
        <dt>Users</dt><dd>${fmt(w.users)}${w.users > 250 ? ' <span style="color:var(--bad)">(above 250 standard)</span>' : ''}</dd>
        <dt>Farthest user</dt><dd>${dist(w.max_distance_m)}</dd>
        <dt>Water today</dt><dd>${yesNo(w.water_today)}</dd>
        <dt>Dry season gap</dt><dd>${yesNo(w.seasonal_shortage)}</dd>
        <dt>Quality issue</dt><dd>${esc(w.quality_issue || 'None reported')}</dd>
        <dt>Problems seen</dt><dd>${esc(w.current_issue || 'None')}</dd>
        <dt>Managed by</dt><dd>${esc(w.managed_by || '–')}</dd>
        <dt>Committee</dt><dd>${w.committee_members ? `${w.committee_members} members (${fmt(w.committee_women)} women)` : '–'}</dd>
        <dt>Tariff</dt><dd>${w.has_tariff ? `Yes, MWK ${fmt(w.tariff_mwk)}` : yesNo(w.has_tariff)}</dd>
        <dt>Last inspected</dt><dd>${esc(w.last_inspected || '2023 survey')}</dd>
        <dt>Source</dt><dd class="muted">${esc(w.source)}</dd>
      </dl>`;
    $('wpHistory').innerHTML = inspections.map((i) => `
      <li style="--c:${STATUS_COLORS[i.status]}"><strong>${esc(i.inspected_on || '2023 survey')}</strong> · ${esc(i.status)}
        ${i.users !== null ? ` · ${fmt(i.users)} users` : ''}<br>
        <span class="muted">${esc(i.notes || '')}${i.inspector ? ' · ' + esc(i.inspector) : ''}</span></li>`).join('');
    $('iDate').value = new Date().toISOString().slice(0, 10);
    $('iStatus').value = w.status;
    setStatus($('iStatusMsg'), '');
    const card = $('wpCard');
    card.classList.remove('flash'); void card.offsetWidth; card.classList.add('flash');
    card.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
  } catch (err) {
    setStatus($('iStatusMsg'), err.message, 'error');
  }
}

// MONITORING: save an inspection -> trigger updates the status -> re-run analysis
$('inspForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  if (!selectedId) return;
  const st = $('iStatusMsg');
  try {
    const r = await sendJSON(`${API}/water-points/${selectedId}/inspections`, 'POST', {
      inspected_on: $('iDate').value, status: $('iStatus').value, users: $('iUsers').value,
      water_today: $('iWater').value, notes: $('iNotes').value, inspector: $('iInspector').value
    });
    $('iNotes').value = ''; $('iUsers').value = '';
    await loadWaterPoints();
    await selectWaterPoint(selectedId);
    setStatus(st, `Inspection saved. Status is now "${r.water_point.status}". Analysis re-run.`, 'ok');
    runAnalysis();
  } catch (err) {
    setStatus(st, err.message, 'error');
  }
});

$('wpDelete').addEventListener('click', async () => {
  if (!selectedId) return;
  const code = $('wpInfo').querySelector('strong')?.textContent || 'this water point';
  if (!confirm(`Delete ${code} and all its inspections from the database?`)) return;
  try {
    await getJSON(`${API}/water-points/${selectedId}`, { method: 'DELETE' });
    selectedId = null;
    layers.highlight.clearLayers();
    $('wpDetails').classList.add('hidden');
    $('wpEmpty').classList.remove('hidden');
    await loadWaterPoints();
    await refreshStudyArea();
    runAnalysis();
  } catch (err) {
    setStatus($('iStatusMsg'), err.message, 'error');
  }
});

// ---------- community reports -----------------------------------------------
function placeReport(latlng) {
  if (reportMarker) reportMarker.setLatLng(latlng);
  else {
    reportMarker = L.marker(latlng, { draggable: true }).addTo(map);
    reportMarker.on('dragend', () => onReportMoved(reportMarker.getLatLng()));
  }
  onReportMoved(latlng);
}

async function onReportMoved(latlng) {
  $('rCoords').textContent = `Location: ${latlng.lat.toFixed(5)}, ${latlng.lng.toFixed(5)}`;
  // For a broken water point, pre-select the nearest one (any status)
  if (['broken_water_point', 'water_quality'].includes($('rType').value)) {
    try {
      const p = new URLSearchParams({ lat: latlng.lat, lng: latlng.lng, k: 1,
        working: 'Functional,Needs repair,Not functional,Unknown' });
      const n = (await getJSON(`${API}/nearest?${p}`)).nearest;
      $('rWp').value = String(n.water_point_id);
    } catch (_) { /* outside the area: the API will explain on submit */ }
  }
  updateImpact();
}

async function updateImpact() {
  const box = $('impactBox');
  if (!reportMarker || $('rType').value !== 'new_borehole_request') { box.classList.add('hidden'); return; }
  const ll = reportMarker.getLatLng();
  try {
    const r = await getJSON(`${API}/impact?${query({ lat: ll.lat, lng: ll.lng })}`);
    box.innerHTML = `A new borehole here would bring <strong>${fmt(r.population_gained)}</strong> currently underserved people
      (${fmt(r.villages_gained)} settlements) within ${dist(r.distance_m)} of water.`;
    box.classList.remove('hidden');
  } catch (err) { box.classList.add('hidden'); }
}
$('rType').addEventListener('change', () => reportMarker ? onReportMoved(reportMarker.getLatLng()) : updateImpact());

$('reportForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const st = $('rStatus');
  if (!reportMarker) return setStatus(st, 'Click the map first to set the location.', 'error');
  const desc = $('rDesc').value.trim();
  if (desc.length < 3) return setStatus(st, 'Please write a short description.', 'error');
  const ll = reportMarker.getLatLng();
  $('rSubmit').disabled = true;
  try {
    const r = await sendJSON(`${API}/reports`, 'POST', {
      lat: ll.lat, lng: ll.lng, report_type: $('rType').value,
      water_point_id: $('rWp').value || null, description: desc, reporter: $('rName').value.trim()
    });
    setStatus(st, `Saved as report #${r.report.id} in the reports table.`, 'ok');
    $('rDesc').value = '';
    map.removeLayer(reportMarker); reportMarker = null;
    $('rCoords').textContent = 'Location: not set. Click the map.';
    $('impactBox').classList.add('hidden');
    loadReports();
  } catch (err) {
    setStatus(st, err.message, 'error');
  } finally {
    $('rSubmit').disabled = false;
  }
});

const REPORT_LABELS = {
  broken_water_point: 'Broken water point', new_borehole_request: 'New borehole request',
  water_quality: 'Water quality', data_error: 'Data error', other: 'Other'
};

async function loadReports() {
  const data = await getJSON(`${API}/reports`);
  layers.reports.clearLayers();
  const open = data.features.filter((f) => f.properties.status === 'open').length;
  $('reportCount').textContent = `(${open} open / ${data.features.length})`;
  $('reportList').innerHTML = data.features.length ? '' : '<li class="muted">No reports yet.</li>';
  data.features.forEach((f) => {
    const p = f.properties;
    const [lng, lat] = f.geometry.coordinates;
    const m = L.marker([lat, lng], {
      icon: L.divIcon({ className: 'report-icon', html: 'R', iconSize: [20, 20] }), opacity: p.status === 'open' ? 1 : 0.5
    }).bindPopup(`<h3>Report #${p.id}</h3><span class="tag">${REPORT_LABELS[p.report_type]}</span> (${esc(p.status)})<br>
      ${esc(p.description)}<br>${p.water_point_code ? 'Water point: ' + esc(p.water_point_code) + '<br>' : ''}
      <span class="muted">${esc(p.reporter || 'Anonymous')} · ${esc(p.created_at)}</span>`);
    layers.reports.addLayer(m);
    const li = document.createElement('li');
    if (p.status === 'resolved') li.className = 'resolved';
    li.innerHTML = `<span class="tag">${REPORT_LABELS[p.report_type]}</span> #${p.id} · ${esc(p.created_at)}<br>${esc(p.description)}
      <div class="actions"><button class="btn" data-id="${p.id}" data-s="${p.status === 'open' ? 'resolved' : 'open'}">
        ${p.status === 'open' ? 'Mark resolved' : 'Re-open'}</button></div>`;
    li.addEventListener('click', async (ev) => {
      const b = ev.target.closest('button[data-id]');
      if (b) {
        ev.stopPropagation();
        await sendJSON(`${API}/reports/${b.dataset.id}`, 'PATCH', { status: b.dataset.s });
        return loadReports();
      }
      map.setView([lat, lng], 14); m.openPopup();
    });
    $('reportList').appendChild(li);
  });
}

// ---------- best new borehole sites ------------------------------------------
$('bestSitesBtn').addEventListener('click', async () => {
  const btn = $('bestSitesBtn');
  btn.disabled = true; btn.textContent = 'Searching…';
  try {
    const data = await getJSON(`${API}/best-sites?${query({ n: 5 })}`);
    layers.sites.clearLayers();
    let total = 0;
    $('bestSites').innerHTML = data.sites.map((s) => {
      total += s.population_covered;
      L.circle([s.lat, s.lng], { radius: data.distance_m, color: '#7c3aed', weight: 2, fillOpacity: 0.08, dashArray: '5 5', interactive: false })
        .addTo(layers.sites);
      L.marker([s.lat, s.lng], { icon: L.divIcon({ className: 'site-icon', html: s.pick, iconSize: [24, 24] }) })
        .bindPopup(`<h3>Suggested borehole ${s.pick}</h3>${esc(s.name)} (${esc(s.ta)})<br>
          Would serve <strong>${fmt(s.population_covered)}</strong> underserved people`)
        .addTo(layers.sites);
      return `<li data-lat="${s.lat}" data-lng="${s.lng}"><strong>${esc(s.name)}</strong> (${esc(s.ta)})<br>
        +${fmt(s.population_covered)} people · ${fmt(s.villages_covered)} settlements</li>`;
    }).join('') + (data.sites.length ? `<p class="note">Together: <strong>${fmt(total)}</strong> more people within ${dist(data.distance_m)}.</p>` : '<p class="note">Nobody is underserved at this distance.</p>');
    if (data.sites.length) map.fitBounds(L.featureGroup(layers.sites.getLayers()).getBounds(), { padding: [30, 30] });
  } catch (err) {
    $('bestSites').innerHTML = `<p class="status error">${esc(err.message)}</p>`;
  } finally {
    btn.disabled = false; btn.textContent = 'Find 5 best new sites';
  }
});
$('bestSites').addEventListener('click', (e) => {
  const li = e.target.closest('li[data-lat]');
  if (li) map.setView([+li.dataset.lat, +li.dataset.lng], 14);
});

// ---------- shareable links --------------------------------------------------
// e.g.  /?d=500&functional=1&zones=1&sites=1&near=-15.03,34.88&embed=1
function applyUrlParams() {
  const u = new URLSearchParams(location.search);
  if (u.has('d')) {
    $('distance').value = Math.min(3000, Math.max(100, parseInt(u.get('d'), 10) || 500));
    onDistanceChange(); clearTimeout(debounce);
  }
  if (u.get('functional') === '1') $('countRepair').checked = false;
  if (u.get('zones') === '1') { layers.zones.addTo(map); }
  if (u.get('embed') === '1') {               // map only (used for the slide picture)
    document.body.classList.add('embed');
    map.invalidateSize();
  }
  return u;
}

// ---------- start ------------------------------------------------------------
(async function init() {
  const u = applyUrlParams();
  try {
    await loadBaseLayers();
    await Promise.all([loadWaterPoints(), runAnalysis(), loadReports()]);
    if (u.get('sites') === '1') $('bestSitesBtn').click();
    if (u.has('near')) {
      const [lat, lng] = u.get('near').split(',').map(Number);
      if (Number.isFinite(lat) && Number.isFinite(lng)) findNearest(L.latLng(lat, lng), null);
    }
  } catch (err) {
    setStatus($('status'), 'Could not reach the API: ' + err.message, 'error');
  }
})();
