#!/usr/bin/env node
// mapd.mjs: draws a MapLibre style with ml2drender and prints it as terminal cells.
// The Rex block in viewer.lua calls it. Each cell is a half block: its top pixel is the
// text color and its bottom pixel is the background color.
//
//   node mapd.mjs render '{"cols":120,"rows":40,"lng":139.77,"lat":35.68,"zoom":3}'
//   node mapd.mjs serve [SOCKET]     keeps the renderer warm, answers GET /render?p=<json>, /ping and /stop
//   node mapd.mjs png '{...}' out.png  writes the picture before it is cut into cells
//
// Output: "REXMAP 1 cols rows lng lat zoom ms" and then one line for each row of cells,
// made of runs "ttttttbbbbbb:n" (top color, bottom color, number of cells).
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { homedir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { MapRenderer } from '@ml2drender/node';

const DEFAULT_STYLE = 'https://demotiles.maplibre.org/style.json';
const CACHE_DIR = join(process.env.XDG_CACHE_HOME || join(homedir(), '.cache'), 'rexmap');
const DEFAULT_SOCKET = join(CACHE_DIR, 'mapd.sock');
const CACHE_MS = 7 * 24 * 3600 * 1000; // tiles, sprites and glyphs are kept on disk for a week
const IDLE_MS = 15 * 60 * 1000; // the server stops when nobody asked for this long
const BACKDROP = [16, 20, 24]; // shows where the style draws nothing
const TILE = 512;

const isHttp = s => /^https?:\/\//i.test(s);

// ---------------------------------------------------------------- resources
// Reads a web address through a disk cache, or a local file. null means "not there".
// fresh: download again, whatever the cache holds.
async function load(url, base, fresh) {
  if (!isHttp(url)) {
    if (url.startsWith('file://')) {
      // What a style from the web names is read from the web: it has no business with files here.
      if (base && isHttp(base)) throw new Error('a style from the web may not read a local file: ' + url);
      url = new URL(url).pathname;
    } else if (base && isHttp(base)) return load(new URL(url, base).href, base);
    else url = resolve(base ? dirname(base) : '.', url);
    return existsSync(url) ? new Uint8Array(readFileSync(url)) : null;
  }
  const file = join(CACHE_DIR, 'http', createHash('sha1').update(url).digest('hex'));
  if (!fresh) {
    try {
      if (Date.now() - statSync(file).mtimeMs < CACHE_MS) return new Uint8Array(readFileSync(file));
    } catch { /* not cached */ }
  }
  const res = await fetch(url, { signal: AbortSignal.timeout(15000) });
  if (res.status === 404 || res.status === 204) return null;
  if (!res.ok) throw new Error(`HTTP ${res.status} for ${url}`);
  const bytes = new Uint8Array(await res.arrayBuffer());
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file + '.tmp' + process.pid, bytes);
  renameSync(file + '.tmp' + process.pid, file);
  return bytes;
}

// Deletes downloads that are too old to be read again. Without this the folder only grows.
function sweep() {
  const dir = join(CACHE_DIR, 'http');
  let names = [];
  try { names = readdirSync(dir); } catch { /* no folder yet */ }
  for (const name of names) {
    const file = join(dir, name);
    try {
      if (Date.now() - statSync(file).mtimeMs >= CACHE_MS) rmSync(file, { force: true });
    } catch { /* gone meanwhile, or not a file: leave it */ }
  }
}

// ---------------------------------------------------------------- style
function bboxOf(geojson) {
  const b = [Infinity, Infinity, -Infinity, -Infinity];
  let lo = Infinity, hi = -Infinity; // the longitudes again, counted from 0 to 360
  let far = true; // no point is nearer to the 0° meridian than to the 180° one
  let whole = false; // a line or ring goes all the way around, from -180 to 180
  const walk = (c, joined) => {
    if (typeof c[0] === 'number') {
      const x = c[0] < 0 ? c[0] + 360 : c[0];
      if (x < lo) lo = x;
      if (x > hi) hi = x;
      if (Math.abs(c[0]) < 90) far = false;
      if (c[0] < b[0]) b[0] = c[0];
      if (c[1] < b[1]) b[1] = c[1];
      if (c[0] > b[2]) b[2] = c[0];
      if (c[1] > b[3]) b[3] = c[1];
    } else {
      if (joined && c.length > 1 && typeof c[0][0] === 'number') {
        for (let i = 1; i < c.length; i++) if (Math.abs(c[i][0] - c[i - 1][0]) >= 360) whole = true;
      }
      for (const x of c) walk(x, joined);
    }
  };
  const geom = g => {
    if (!g) return;
    if (g.type === 'GeometryCollection') g.geometries.forEach(geom);
    else if (g.coordinates) walk(g.coordinates, g.type !== 'Point' && g.type !== 'MultiPoint');
  };
  if (geojson.type === 'FeatureCollection') geojson.features.forEach(f => geom(f.geometry));
  else if (geojson.type === 'Feature') geom(geojson.geometry);
  else geom(geojson);
  if (!Number.isFinite(b[0])) return null;
  // A box wider than half the world may be a small one across the 180° meridian. It is taken as that when
  // every point is on that side of the world and nothing goes all the way around.
  // Then the longitudes counted from 0 to 360 give the box.
  if (b[2] - b[0] > 180 && far && !whole) { b[0] = lo; b[2] = hi; }
  return b;
}

// The layers that draw a GeoJSON file on top of the style.
function overlayLayers() {
  const color = '#ff3b6b';
  return [
    { id: 'rexmap-fill', type: 'fill', source: 'rexmap-overlay', filter: ['==', ['geometry-type'], 'Polygon'], paint: { 'fill-color': color, 'fill-opacity': 0.3 } },
    { id: 'rexmap-line', type: 'line', source: 'rexmap-overlay', paint: { 'line-color': color, 'line-width': 1.5 } },
    { id: 'rexmap-point', type: 'circle', source: 'rexmap-overlay', filter: ['==', ['geometry-type'], 'Point'], paint: { 'circle-color': color, 'circle-radius': 2, 'circle-stroke-color': '#ffffff', 'circle-stroke-width': 0.5 } },
  ];
}

// A warm renderer for each style, label choice and overlay. The map holds promises, so that two requests
// for a style that is not there yet wait for one renderer and do not build two.
const renderers = new Map();
function rendererFor(p) {
  let styleRef = p.style || DEFAULT_STYLE;
  if (styleRef.startsWith('file://')) styleRef = fileURLToPath(styleRef); // from here on a file is a path
  let stamp = '';
  if (p.geojson) stamp = String(statSync(p.geojson).mtimeMs);
  if (!isHttp(styleRef)) stamp += ':' + statSync(styleRef).mtimeMs;
  const key = JSON.stringify([styleRef, !!p.labels, p.geojson || '', stamp]);
  if (p.fresh) { // "r": read the style again, for every labels choice and overlay it was drawn with
    for (const k of [...renderers.keys()]) if (JSON.parse(k)[0] === styleRef) renderers.delete(k);
  }
  let entry = renderers.get(key);
  if (entry) return entry;
  entry = build(styleRef, p);
  renderers.set(key, entry);
  entry.then(
    () => { while (renderers.size > 4) renderers.delete(renderers.keys().next().value); }, // the oldest go
    () => { if (renderers.get(key) === entry) renderers.delete(key); }, // a failure is not kept, and pushes nothing out
  );
  return entry;
}

async function build(styleRef, p) {
  const text = new TextDecoder().decode(await load(styleRef, undefined, p.fresh) ?? (() => { throw new Error('style not found: ' + styleRef); })());
  const style = JSON.parse(text);
  if (!p.labels) style.layers = style.layers.filter(l => l.type !== 'symbol');
  let bbox = null;
  if (p.geojson) {
    const data = JSON.parse(readFileSync(p.geojson, 'utf8'));
    bbox = bboxOf(data);
    style.sources = { ...style.sources, 'rexmap-overlay': { type: 'geojson', data } };
    style.layers = [...style.layers, ...overlayLayers()];
  }
  // The style writes some addresses relative to itself.
  const base = isHttp(styleRef) ? styleRef : resolve(styleRef);
  const renderer = await MapRenderer.init(style, {
    loadResource: url => load(url, base),
    cache: { ttlMs: Infinity, tiles: 'lru' },
  });
  return { renderer, bbox, center: style.center, zoom: style.zoom };
}

// ---------------------------------------------------------------- view
const mercY = lat => Math.log(Math.tan(Math.PI / 4 + (Math.max(-85, Math.min(85, lat)) * Math.PI) / 360));
// The view that shows a box of lng/lat in a picture of w × h pixels, with a margin.
function fit(b, w, h) {
  const lng = (b[0] + b[2]) / 2;
  const y = (mercY(b[1]) + mercY(b[3])) / 2;
  const lat = (Math.atan(Math.exp(y)) * 360) / Math.PI - 90;
  const dx = Math.max(b[2] - b[0], 1e-9) / 360;
  const dy = Math.max(mercY(b[3]) - mercY(b[1]), 1e-9) / (2 * Math.PI);
  const zoom = Math.min(Math.log2((w * 0.85) / (TILE * dx)), Math.log2((h * 0.85) / (TILE * dy)));
  return { lng, lat, zoom: Math.min(zoom, 18) };
}

function clampInt(v, lo, hi, dflt) {
  v = Math.round(Number(v));
  return Number.isFinite(v) ? Math.max(lo, Math.min(hi, v)) : dflt;
}

async function picture(p) {
  const cols = clampInt(p.cols, 8, 500, 80);
  const rows = clampInt(p.rows, 4, 250, 24);
  const ss = clampInt(p.ss, 1, 4, 2); // rendered pixels for each cell pixel, each way
  const w = cols, h = rows * 2;
  const entry = await rendererFor(p);
  const whole = Math.log2(w / TILE); // at this zoom the world is as wide as the pane
  let view;
  if (Number.isFinite(p.lng) && Number.isFinite(p.lat) && Number.isFinite(p.zoom)) view = { lng: p.lng, lat: p.lat, zoom: p.zoom };
  else if (entry.bbox) view = fit(entry.bbox, w, h);
  else view = { lng: 0, lat: 20, zoom: whole };
  view.zoom = Math.max(whole - 1, Math.min(22, view.zoom));
  view.lat = Math.max(-85, Math.min(85, view.lat));
  view.lng = ((((view.lng + 180) % 360) + 360) % 360) - 180;
  const image = await entry.renderer.renderView({
    center: [view.lng, view.lat], zoom: view.zoom, bearing: Number(p.bearing) || 0, width: w, height: h, pixelRatio: ss,
  });
  return { image, cols, rows, ss, view };
}

// Averages ss × ss rendered pixels into one cell pixel, over the backdrop, and rounds the color
// a little so that neighbors that look the same become one run.
function cells({ image, cols, rows, ss }) {
  const W = image.width, d = image.data, h = rows * 2, n = ss * ss;
  const px = new Uint8Array(cols * h * 3);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < cols; x++) {
      let r = 0, g = 0, b = 0;
      for (let j = 0; j < ss; j++) {
        let i = ((y * ss + j) * W + x * ss) * 4;
        for (let k = 0; k < ss; k++, i += 4) {
          const a = d[i + 3] / 255;
          r += d[i] * a + BACKDROP[0] * (1 - a);
          g += d[i + 1] * a + BACKDROP[1] * (1 - a);
          b += d[i + 2] * a + BACKDROP[2] * (1 - a);
        }
      }
      const o = (y * cols + x) * 3;
      px[o] = Math.min(255, Math.round(r / n / 4) * 4);
      px[o + 1] = Math.min(255, Math.round(g / n / 4) * 4);
      px[o + 2] = Math.min(255, Math.round(b / n / 4) * 4);
    }
  }
  const hex = o => ((1 << 24) | (px[o] << 16) | (px[o + 1] << 8) | px[o + 2]).toString(16).slice(1);
  const lines = [];
  for (let row = 0; row < rows; row++) {
    const top = row * 2 * cols * 3, bottom = top + cols * 3;
    let out = '', last = '', count = 0;
    for (let x = 0; x < cols; x++) {
      const cell = hex(top + x * 3) + hex(bottom + x * 3);
      if (cell === last) count++;
      else {
        if (count) out += last + ':' + count + ' ';
        last = cell; count = 1;
      }
    }
    lines.push(out + last + ':' + count);
  }
  return lines;
}

async function frame(p) {
  const t = performance.now();
  const pic = await picture(p);
  const lines = cells(pic);
  const v = pic.view;
  const head = ['REXMAP', 1, pic.cols, pic.rows, v.lng.toFixed(6), v.lat.toFixed(6), v.zoom.toFixed(3), Math.round(performance.now() - t)].join(' ');
  return head + '\n' + lines.join('\n') + '\n';
}

const oneLine = e => 'ERR ' + String((e && e.message) || e).replace(/\s+/g, ' ').slice(0, 300) + '\n';

// ---------------------------------------------------------------- commands
async function serve(socket) {
  mkdirSync(dirname(socket), { recursive: true, mode: 0o700 });
  let idle;
  const server = http.createServer(async (req, res) => {
    clearTimeout(idle);
    idle = setTimeout(stop, IDLE_MS);
    let body, quit = false;
    try {
      const url = new URL(req.url, 'http://x'); // throws for a request such as "GET //"
      if (url.pathname === '/ping') body = 'OK\n';
      else if (url.pathname === '/stop') { body = 'OK\n'; quit = true; } // install.sh: let a new mapd.mjs take over
      else if (url.pathname === '/render') body = await frame(JSON.parse(url.searchParams.get('p') || '{}'));
      else body = 'ERR unknown path\n';
    } catch (e) { body = oneLine(e); }
    res.writeHead(200, { 'content-type': 'text/plain; charset=utf-8' });
    res.end(body, () => { if (quit) stop(); });
  });
  const stop = () => { server.close(); rmSync(socket, { force: true }); process.exit(0); };
  server.on('error', e => {
    // Another server already answers on the socket: leave it. A dead socket file is replaced.
    if (e.code !== 'EADDRINUSE') { console.error(e.message); process.exit(1); }
    const probe = http.get({ socketPath: socket, path: '/ping' }, () => process.exit(0));
    probe.on('error', () => { rmSync(socket, { force: true }); server.listen(socket); });
  });
  server.listen(socket, () => { idle = setTimeout(stop, IDLE_MS); sweep(); });
  process.on('SIGTERM', stop);
  process.on('SIGINT', stop);
}

// Is this file the one node was started with? The two paths are compared as real paths, because one
// of them may go through a symlink. If argv names no file (a script on stdin), this file was imported.
function isMain() {
  try {
    return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    return false;
  }
}
if (isMain()) {
  const [cmd, arg, out] = process.argv.slice(2);
  if (cmd === 'serve') serve(arg || DEFAULT_SOCKET);
  else if (cmd === 'render') {
    let body;
    try { body = await frame(JSON.parse(arg || '{}')); } catch (e) { body = oneLine(e); }
    process.stdout.write(body, () => process.exit(0));
  } else if (cmd === 'png' && out) {
    const { image } = await picture(JSON.parse(arg || '{}'));
    writeFileSync(out, await image.toPng());
    process.exit(0);
  } else {
    console.error("usage: mapd.mjs render '<json>' | serve [SOCKET] | png '<json>' FILE");
    process.exit(2);
  }
}

export { bboxOf, cells, fit, frame, picture };
