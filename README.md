# rexmap: a map pane for Rex

A Rex block that shows a MapLibre style, with a GeoJSON file on top if you name one.
[ml2drender](https://github.com/MIERUNE/ml2drender) draws the map on the CPU, and the block
paints it with half blocks: each terminal cell shows two pixels.

It is a prototype. It uses Rex's experimental Lua block API (`rex.block_type`, `rex.tui`),
which is not documented and may change. It has been run against a stand-in for that API
(`test/`), not inside Rex.

## Requirements

- Rex server 1.1.0-preview.2 or later, and a Rex app that shows plugin blocks (Mac 1.0.2-preview.1 or later)
- A Node.js that ml2drender supports: 22.23.4 or later in 22, 24.22.1 or later in 24, or 26.12.1 or later
- `bun`, to install ml2drender, and `curl`
- macOS or Linux (x64 or arm64). On Windows the warm server is not used.

## Install

```sh
./install.sh
```

It copies `viewer.lua`, `mapd.mjs`, `package.json` and `bun.lock` to `~/.config/rex/rexmap`, and installs
ml2drender there with `bun install --frozen-lockfile`: the versions that `bun.lock` names, without running
install scripts. It stops if `node` is not a version that ml2drender supports. Then it adds this line to
`~/.config/rex/init.lua`:

```lua
rex.plugin { name = "rexmap", module = "rexmap.viewer" }
```

You can run it again after you change a file. It asks a warm server that is running to stop
(see "Getting a picture"), so the next picture starts the `mapd.mjs` that was just copied.

What it leaves on your machine:

| Place | Holds |
|---|---|
| `~/.config/rex/rexmap/` | `viewer.lua`, `mapd.mjs`, `package.json`, `bun.lock` and `node_modules` |
| `~/.config/rex/init.lua` | The `rex.plugin` line. It is added once |
| `~/.cache/rexmap/mapd.sock` | The socket of the warm server, while one runs. A server that crashed or was stopped with `SIGKILL` leaves the file, and the next server replaces it |
| `~/.cache/rexmap/http/` | What was downloaded: styles, tiles, sprites and glyphs |

`XDG_CONFIG_HOME`, as `install.sh` sees it, moves the first two. `XDG_CACHE_HOME`, as Rex and `node` see it, moves the last two;
`install.sh` uses its own to find a warm server to stop.
To remove the block, delete the line, `~/.config/rex/rexmap/` and `~/.cache/rexmap/`.

## Use

```sh
rex block new rexmap.map.viewer
rex block new rexmap.map.viewer '{"geojson":"/data/parcels.geojson"}'
rex block new rexmap.map.viewer '{"style":"https://tiles.openfreemap.org/styles/liberty","lng":139.767,"lat":35.681,"zoom":4}'
```

| Option | Meaning |
|---|---|
| `style` | A style's web address or file. Without it: MapLibre's demo tiles |
| `geojson` | A file to draw on the style (EPSG:4326). The first view shows all of it |
| `lng`, `lat`, `zoom` | The first view. The zoom is MapLibre's, for a map as wide as the pane has cells |
| `labels` | `true` draws the style's labels. They are large in a pane, so they are off by default |
| `ss` | Rendered pixels for each cell pixel, each way: 1 to 4. Default 2 |
| `node`, `helper` | Where `node` and `mapd.mjs` are, if not in `PATH` and beside `viewer.lua` |

- Write `style` and `geojson` files as full paths. The block refuses a relative path (also one that starts
  with `~`), because the renderer would read it from its own folder, which need not be yours.
- `lng` and `lat` go together: one without the other is ignored. With both and no `zoom`, the zoom is 4.
  With both, the first view is the one you gave, not the whole overlay.
- The pane needs at least 8 × 4 cells for the map, and two more rows: the bar above it and the keys below it.

| Key | Does |
|---|---|
| `h` `j` `k` `l` or arrows | Move a quarter of the pane |
| `H` `J` `K` `L` | Move almost a whole pane |
| `i` `o` or `=` `-` | Zoom in and out by half a level (`I` `O`: two levels) |
| `f` or `0` | Fit the overlay, or the world |
| `t` | Labels on and off |
| `r` | Read the style again and draw, and try the warm server again |
| `q` | Close |

The block also has methods, so a script or an agent can drive the map with `rex block call`:
`view`, `fly` (`{ "lng", "lat", "zoom" }`), `overlay` (`{ "path" }`) and `restyle` (`{ "style" }`).

| Method | Takes | Does |
|---|---|---|
| `view` | Nothing | Answers `lng`, `lat`, `zoom`, `geojson`, `style`, `labels`, the `cols` and `rows` of the last picture, and `error` if the last picture failed |
| `fly` | `lng`, `lat`, and `zoom` if you want | Moves the map. Without `zoom` the zoom stays, or is 4 if the block has no view yet |
| `overlay` | `path` if you want | Draws the file and shows all of it. Without `path` the overlay goes and the view is the world again |
| `restyle` | `style` | Draws another style. The view stays |

The block writes its view, labels choice, overlay and style into the state that Rex hands to a block it
brings back, so that block looks as it did. What was written wins over the options, and an overlay you took
away stays away. No view is written between `f` (or `overlay`) and the next picture that succeeds, so there
the `lng`, `lat` and `zoom` options apply again.

## How it works

- `viewer.lua` declares the block. `draw` cannot run a command, so a timer asks for a new picture
  when the view or the size of the pane changed.
- `mapd.mjs` renders with `@ml2drender/node`, averages the pixels down to two for each cell, and
  answers runs of cells with their two colors. The first request starts it as a server on a Unix
  socket (`~/.cache/rexmap/mapd.sock`), so later pictures do not start node again. It stops
  after 15 minutes without a request. Tiles, sprites and glyphs are kept in `~/.cache/rexmap/http` for a week.
- Try the renderer without Rex: `node mapd.mjs png '{"cols":120,"rows":40}' out.png`

The rest of this section says the same in more detail.

```
 key or method        viewer.lua (in Rex)                       mapd.mjs (node)
 ─────────────►  change the view, mark it "dirty"
                 timer, every 0.15 s:
                   dirty, or the pane has a new size?
                   curl --unix-socket mapd.sock  ───────────►  GET /render?p={cols, rows, lng, lat, zoom, …}
                                                               load the style, the tiles, the overlay
                                                               ml2drender draws cols × rows·2 pixels (× ss)
                                                               average, round, join equal cells into runs
                   text: one header, one line a row  ◄───────  "REXMAP 1 …" or "ERR …"
                   turn runs into colored "▀" and " "
 draw  ◄───────  print the rows, the bar and the keys
```

### Files

| File | What it is |
|---|---|
| `rexmap/viewer.lua` | The block: options, keys, methods, drawing, and how it asks for a picture |
| `rexmap/mapd.mjs` | The renderer: a command (`render`, `png`) and a server (`serve`) |
| `rexmap/package.json` | Names the one dependency, `@ml2drender/node` |
| `rexmap/bun.lock` | The exact version of it, and of what it needs, that is installed |
| `install.sh` | Copies the four files above into Rex's configuration, installs the dependency and declares the plugin |
| `test/mock_rex.lua` | A stand-in for the drawing side of Rex's Lua API: styles, spans, the frame, the block and its timer |
| `test/run_test.py` | Adds the rest of the stand-in (`rex.exec`, `rex.sleep`, `rex.json.encode`), runs `viewer.lua` on it with the real `mapd.mjs`, and saves what the pane would show |

### The picture loop (`viewer.lua`)

- `draw` only prints what the block already has, and notes the size of the map area: the pane without its
  first and last row.
- A key or a method changes the view and marks the block dirty. Nothing is rendered then.
- A timer runs every 0.15 seconds. If the block is dirty, or the map area is not the size the last picture
  was asked for, it asks for one picture of the view as it is now. So several keys pressed quickly make one picture.
- The answer names the view it drew. The block takes that view as its own, because the renderer may have
  chosen it (the first picture, or a fit) or moved it back inside its limits. It does not if the view was
  changed again while the picture was made.
- If the picture fails, the block keeps the last picture and prints the reason on it. `r` asks again.

### Getting a picture

`viewer.lua` tries three things, in this order:

1. Ask the warm server: `curl` on the Unix socket, with 30 seconds to answer.
2. If nobody is there, start `node mapd.mjs serve` as a process of its own, ping it up to 30 times,
   0.1 seconds apart, and ask again.
3. If there is still no answer, run `node mapd.mjs render` once, with 40 seconds to answer.
   This starts node for the picture, so it is slower.

What comes after step 3 depends on why it was needed:

- The server was there but did not answer in its 30 seconds. It is left alone, step 2 is not tried,
  and the next picture asks it again. It goes on loading meanwhile.
- The server could not be started, or was slow twice in a row. For 60 seconds every map pane goes
  straight to step 3, and then the server is tried again. `r` tries it at once.
- `curl` could not be run. Every map pane goes straight to step 3 until you press `r` in one of them.

An answer that starts with `ERR` (a file that is not there, a style that does not parse) is an answer:
it is shown, and the server is not started again.

All map panes share one server. Two servers cannot run on one socket: a second one that finds the first
alive exits, and one that finds a socket file nobody answers on replaces the file.

### The answer

`mapd.mjs` answers in text. For example, the start of an answer for 120 × 40 cells:

```
REXMAP 1 120 40 139.767000 35.681000 3.000 212
0c2a4a0c2a4a:57 0c2a4a1c3c20:3 1c3c201c3c20:60
…
```

- The header: `REXMAP`, the version of this format (1), columns, rows, the longitude, latitude and zoom
  that were drawn, and the milliseconds it took.
- Then one line for each row of cells. A run is `ttttttbbbbbb:n`: the color of the top pixel, the color of
  the bottom pixel, and how many cells in a row have these two.
- A failure is one line: `ERR` and the reason, at most 300 characters.

The block prints a run as `▀` in the top color on the bottom color. Where the two are the same it prints
spaces on that color.

### From pixels to cells

- A cell is one pixel wide and two high, so a map area of `cols` × `rows` cells is a picture of
  `cols` × `rows`·2 pixels. The renderer brings the size into 8 to 500 columns and 4 to 250 rows:
  a map area wider than 500 columns gets a picture 500 wide.
- ml2drender draws `ss` times as many pixels each way (`pixelRatio`), and `mapd.mjs` averages each
  `ss` × `ss` square into one. This is what smooths the edges.
- Where the style draws nothing, or draws something you can see through, the color behind is `#101418`.
- Red, green and blue are each rounded to a multiple of 4, and to 255 at the top. Neighbors that look the same then have the same color and
  join into one run, which makes the answer shorter and gives Rex fewer pieces to print.

### The view and the zoom

- The zoom is MapLibre's: at zoom `z` the world is 512 × 2^`z` pixels wide. A pixel here is a cell wide,
  so the numbers are small. The world is as wide as a pane of 120 columns at zoom log2(120 / 512) ≈ −2.1,
  and at zoom 3 that pane shows about 10.5° of longitude.
- Without a view, the renderer shows all of the overlay in 85 % of the map area, at zoom 18 at most.
  Without an overlay it shows the world, centered on 0°, 20° N.
- The renderer keeps the latitude between 85° S and 85° N, wraps the longitude at 180°, and keeps the zoom
  between one level below "the world as wide as the pane" and 22.
- Moving adds a part of the pane to the center, in Web Mercator: `h` `j` `k` `l` a quarter of the width
  or height, `H` `J` `K` `L` nine tenths.

### Styles and the overlay

- A style is read from a web address or from a file. Addresses that a style writes relative to itself
  (sources, tiles, sprites, glyphs) are read relative to the style.
- Without `labels`, every `symbol` layer is taken out of the style before it is drawn. This takes out the
  icons too.
- The overlay is added to the style as a GeoJSON source and three layers above all others, in `#ff3b6b`:
  a fill at 30 % for polygons, a line 1.5 pixels wide for lines and the edges of polygons, and a circle
  of radius 2 with a thin white edge for points. Its bounding box is what `f` fits.

### What is kept, and for how long

| What | Where | Until |
|---|---|---|
| The warm server | A `node` process, on `~/.cache/rexmap/mapd.sock` | 15 minutes without a request |
| A renderer for each style, labels choice and overlay, and for each version of a style or overlay file | In the server, four at most | A fifth is made: the oldest goes |
| Decoded tiles, sprites and glyphs | In each renderer | The renderer goes. There is no time limit; ml2drender's `lru` rule decides which tiles stay |
| Downloads: styles from the web, tiles, sprites, glyphs | `~/.cache/rexmap/http/`, a file for each address | A week, then the next request downloads again. A server deletes the files older than that when it starts |

- A style file or an overlay file that changed on disk is read again at the next picture.
- A style from the web is not checked for changes by itself. `r` downloads the style again and makes a new
  renderer for it. Its tiles, sprites and glyphs still come from the downloads of the last week; to get
  those again too, stop the server (it stops cleanly on `SIGTERM`) and delete `~/.cache/rexmap/http/`.
- A style from the web may not name a local file (`file://…`): the picture fails with that reason.
- Two requests at once for a style the server has not drawn yet wait for one renderer.
- A download waits 15 seconds at most. An address that answers 404 or 204 counts as "nothing there" and is not kept.

### Without Rex

`mapd.mjs` is a command too. Run it where ml2drender is installed, for example after `bun install --frozen-lockfile` in `rexmap/`:

| Command | Does |
|---|---|
| `node mapd.mjs render '<json>'` | Prints one answer, as above |
| `node mapd.mjs png '<json>' FILE` | Writes the picture before it is cut into cells, to look at it |
| `node mapd.mjs serve [SOCKET]` | Is the warm server: `GET /render?p=<json>`, `GET /ping` and `GET /stop` |

The JSON takes `cols`, `rows`, `lng`, `lat`, `zoom`, `style`, `geojson`, `labels`, `ss` and `fresh` (read the style again), and `bearing`, which the block never sends.

`test/run_test.py` opens a block on the stand-in, presses keys, calls methods, resizes the pane, opens a
file that is not there and brings a block back, and saves a picture of the pane after each step (see `test/README.md`).
It makes a cache folder of its own for the run, so it starts the `mapd.mjs` beside it and does not use a
warm server that is already running. At the end it stops its server and deletes the folder.

## Limits

- The picture is coarse: a 120 × 40 pane shows 120 × 80 pixels. `rex.tui` has an image widget that
  would be sharper, but nothing public says how to call it.
- No mouse. Web Mercator only, though ml2drender can draw other CRSs.
- The overlay is read whole and drawn in one color.
- An overlay wider than half the world is taken to cross the 180° meridian, and is fitted there, when all of it
  lies beyond 90° E and 90° W and none of its lines goes from 180° W to 180° E. Otherwise it is fitted around the world.
