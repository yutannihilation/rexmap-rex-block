---@diagnostic disable: undefined-global, deprecated
-- viewer.lua: a map pane for Rex. It shows a MapLibre style, and a GeoJSON file on top of it if you name one.
-- The picture comes from mapd.mjs (ml2drender, no GPU) and is drawn with half blocks: two pixels for each cell.
--
-- init.lua:   rex.plugin { name = "rexmap", module = "rexmap.viewer" }
-- Open it:    rex block new rexmap.map.viewer
--             rex block new rexmap.map.viewer '{"geojson":"/data/parcels.geojson"}'
--             rex block new rexmap.map.viewer '{"style":"https://tiles.openfreemap.org/styles/liberty","lng":139.767,"lat":35.681,"zoom":4}'
--
-- This uses Rex's experimental Lua block API (server 1.1.0-preview.2 or later), which is not documented yet.
local style = rex.tui.style
local floor, max, min = math.floor, math.max, math.min
local pi = math.pi

-- The folder of this file, where mapd.mjs and node_modules are.
local function here()
  local ok, info = pcall(function() return debug.getinfo(1, "S") end)
  local dir = ok and info and type(info.source) == "string" and info.source:match("^@(.*)[/\\][^/\\]*$")
  if dir then return dir end
  return (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") or "") .. "/.config") .. "/rex/rexmap"
end
local DIR = here()
local SOCKET = (os.getenv("XDG_CACHE_HOME") or (os.getenv("HOME") or "") .. "/.cache") .. "/rexmap/mapd.sock"
local TILE = 512

local C = {
  title = style { fg = "#4fb3a9", bold = true },
  dim = style { fg = { light = "#5f5f5f", dark = "#a8a8a8" } },
  plain = style {},
  alert = style { fg = { light = "#ab003f", dark = "#ff6b80" }, bold = true },
}

---------------------------------------------------------------- the helper
-- The warm server is not asked before this time (os.time()): until then each picture starts node.
-- It is set when the server could not be started, or was slow twice in a row. math.huge means "until r is pressed".
local server_off_until = 0
local RETRY = 60 -- seconds
local slow = 0 -- how many times in a row the server did not answer in time
local login_path

local function env()
  if login_path == nil then
    local ok, p = pcall(rex.exec.login_path)
    login_path = ok and p or false
  end
  return login_path and { PATH = login_path } or nil
end

local function is_frame(r) return r and r.ok and type(r.stdout) == "string" and (r.stdout:sub(1, 7) == "REXMAP " or r.stdout:sub(1, 4) == "ERR ") end
-- curl ends with 28 when the time it was given is over: somebody took the request and has not answered yet.
local function is_slow(r) return r and (r.code == 28 or r.timed_out) end

local function ask_server(body, seconds)
  return rex.exec({ "curl", "-sS", "-G", "--max-time", tostring(seconds), "--unix-socket", SOCKET,
    "--data-urlencode", "p=" .. body, "http://localhost/render" }, { env = env(), timeout = seconds + 5 })
end

local function ping()
  local r = rex.exec({ "curl", "-s", "--max-time", "1", "--unix-socket", SOCKET, "http://localhost/ping" }, { env = env(), timeout = 3 })
  return r and r.ok and r.stdout == "OK\n"
end

-- Returns the text mapd.mjs answered, or nil and why not.
local function fetch(self, params)
  local body = rex.json.encode(params)
  local node, helper = self.options.node or "node", self.options.helper or (DIR .. "/mapd.mjs")
  if os.time() >= server_off_until then
    local r = ask_server(body, 30)
    -- Without curl (r is nil) nobody could talk to a server, so none is started.
    if r and not is_frame(r) and not is_slow(r) then
      -- Nobody answers: start the server, which stays for the other map panes and stops when idle.
      local h = rex.exec.start({ node, helper, "serve", SOCKET }, { env = env(), detach = true, stdout = false, stderr = false })
      if h then
        for _ = 1, 30 do
          rex.sleep(0.1)
          if ping() then break end
        end
        r = ask_server(body, 30)
      end
    end
    if is_frame(r) then
      slow = 0
      return r.stdout
    elseif is_slow(r) then
      -- The server is there but slow. It is left alone: this picture starts node, and the next one asks the
      -- server again. A server that is slow twice in a row is not asked for a while, like one that is not there.
      slow = slow + 1
      if slow >= 2 then server_off_until = os.time() + RETRY end
    else
      -- It could not be started: try again later. Without curl (r is nil) there is no way to reach a server.
      slow = 0
      server_off_until = r and os.time() + RETRY or math.huge
    end
  end
  local r, err = rex.exec({ node, helper, "render", body }, { env = env(), timeout = 40 })
  if is_frame(r) then return r.stdout end
  -- node prints where an error was thrown first, and the error some lines below.
  local stderr = r and r.stderr or ""
  local why = r and (stderr:match("[^\n]*Error[^\n]*") or stderr:match("[^\n]+") or (r.timed_out and "timed out") or ("exit " .. tostring(r.code))) or tostring(err)
  local hint = stderr:find("ERR_MODULE_NOT_FOUND", 1, true) and (". Run bun install in " .. DIR) or ""
  return nil, "mapd.mjs did not run: " .. why .. hint
end

-- Turns the answer into rows of spans. A cell is "▀" in the color of its top pixel on the color of its bottom pixel.
local function parse(text)
  local head, rest = text:match("^([^\n]*)\n(.*)$")
  if not head then return nil, "empty answer" end
  if head:sub(1, 4) == "ERR " then return nil, head:sub(5) end
  local cols, rows, lng, lat, zoom, ms = head:match("^REXMAP 1 (%d+) (%d+) (%S+) (%S+) (%S+) (%d+)")
  if not cols then return nil, "unexpected answer: " .. head:sub(1, 80) end
  local styles, out = {}, {}
  for line in rest:gmatch("[^\n]+") do
    local spans = {}
    for cell, n in line:gmatch("(%x+):(%d+)") do
      local st = styles[cell]
      local top, bottom = cell:sub(1, 6), cell:sub(7, 12)
      if not st then
        st = top == bottom and style { bg = "#" .. top } or style { fg = "#" .. top, bg = "#" .. bottom }
        styles[cell] = st
      end
      spans[#spans + 1] = st((top == bottom and " " or "▀"):rep(tonumber(n)))
    end
    out[#out + 1] = spans
  end
  return { rows = out, cols = tonumber(cols), height = tonumber(rows), lng = tonumber(lng), lat = tonumber(lat), zoom = tonumber(zoom), ms = tonumber(ms) }
end

---------------------------------------------------------------- the view
local function merc(lat) return math.log(math.tan(pi / 4 + max(-85, min(85, lat)) * pi / 360)) end
local function unmerc(y) return math.atan(math.exp(y)) * 360 / pi - 90 end

local function changed(self)
  local s, v = self.state, self.view
  -- false for "no overlay": a block that Rex brings back can then tell it from "never written".
  s.lng, s.lat, s.zoom, s.labels, s.geojson, s.style = v.lng, v.lat, v.zoom, self.labels, self.geojson or false, self.style
  self.dirty = true
  self:redraw()
end

-- Moves the view by a part of the pane. dx and dy are in panes: 0.25 is a quarter of the width or height.
local function pan(dx, dy) return function(self)
  local v = self.view
  if not (v.lng and self.frame) then return end
  local world = TILE * 2 ^ v.zoom -- the width of the world in cell pixels
  v.lng = ((v.lng + dx * self.frame.cols * 360 / world + 180) % 360) - 180
  v.lat = unmerc(merc(v.lat) - dy * self.frame.height * 2 * 2 * pi / world)
  changed(self)
end end
local function zoom(by) return function(self)
  local v = self.view
  if not v.lng then return end
  v.zoom = max(-4, min(22, v.zoom + by))
  changed(self)
end end
local function fit(self) self.view = {}; changed(self) end
local function retitle(self) self:set_title(self.geojson and "Map: " .. (self.geojson:match("[^/\\]+$") or "") or "Map") end

-- A file must be a full path: the renderer would read a relative one from its own folder, not from yours.
local function is_full(path) return path:match("^/") or path:match("^%a:[/\\]") or path:match("^%a[%w+.-]*://") end

local function render(self)
  local w, h = self.want_w, self.want_h
  self.dirty, self.asked_w, self.asked_h = false, w, h
  if w < 8 or h < 4 then return end
  for _, name in ipairs { "style", "geojson" } do
    local path = self[name]
    if path and not is_full(path) then
      self.err = ("write the %s as a full path, not %s"):format(name, path)
      self:redraw()
      return
    end
  end
  local v = self.view
  local fresh = self.fresh -- set by r: the renderer reads the style again
  self.fresh = nil
  local text, err = fetch(self, { cols = w, rows = h, lng = v.lng, lat = v.lat, zoom = v.zoom,
    style = self.style, geojson = self.geojson, labels = self.labels or nil, ss = self.options.ss, fresh = fresh })
  local frame
  if text then frame, err = parse(text) end
  if frame then
    self.frame, self.err = frame, nil
    -- The helper chose the view (the first picture, or a fit) or kept it inside the world.
    if not self.dirty then v.lng, v.lat, v.zoom = frame.lng, frame.lat, frame.zoom end
    self.state.lng, self.state.lat, self.state.zoom = v.lng, v.lat, v.zoom
  else
    self.err = err or "no picture"
  end
  self:redraw()
end

local function degrees(v, pos, neg) return ("%.4f°%s"):format(math.abs(v), v < 0 and neg or pos) end

local function draw(self, f)
  local bar, foot
  bar, f = f:cut_top(1)
  f, foot = f:cut_bottom(1)
  self.want_w, self.want_h = f.width, f.height

  local v, where = self.view, "…"
  if v.lng then where = ("%s %s  z %.1f"):format(degrees(v.lat, "N", "S"), degrees(v.lng, "E", "W"), v.zoom) end
  local x = bar:print(1, 1, C.title(" Map "), C.plain(" " .. where))
  if self.geojson then x = bar:print(x, 1, C.dim("  │  " .. (self.geojson:match("[^/\\]+$") or self.geojson))) end
  if self.dirty or not (self.frame or self.err) then bar:print(x, 1, C.dim("  │  drawing…"))
  elseif self.frame and not self.err then bar:print_right(1, C.dim(("%d×%d px  %d ms "):format(self.frame.cols, self.frame.height * 2, self.frame.ms))) end

  if self.frame then
    for y, spans in ipairs(self.frame.rows) do
      local at = 1
      for i = 1, #spans, 64 do at = f:print(at, y, unpack(spans, i, min(i + 63, #spans))) end
    end
  end
  if self.err then
    local lines = rex.text.wrap(self.err, max(10, f.width - 4))
    for i, line in ipairs(lines) do f:print(3, 1 + i, C.alert(line)) end
  end
  foot:hints {
    { key = "hjkl", label = "move" }, { key = "HJKL", label = "move far" }, { key = "i/o", label = "zoom" },
    { key = "f", label = "fit" }, { key = "t", label = self.labels and "hide labels" or "labels" }, { key = "r", label = "reload" }, { key = "q", label = "close" },
  }
end

---------------------------------------------------------------- the block
local keys = {
  h = pan(-0.25, 0), l = pan(0.25, 0), k = pan(0, -0.25), j = pan(0, 0.25),
  H = pan(-0.9, 0), L = pan(0.9, 0), K = pan(0, -0.9), J = pan(0, 0.9),
  i = zoom(0.5), o = zoom(-0.5), I = zoom(2), O = zoom(-2),
  f = fit,
  t = function(self) self.labels = not self.labels; changed(self) end,
  r = function(self) server_off_until = 0; self.fresh = true; changed(self) end,
  q = function(self) self:close() end,
}
keys.left, keys.right, keys.up, keys.down = keys.h, keys.l, keys.k, keys.j
keys["="], keys["-"], keys["0"] = keys.i, keys.o, keys.f

rex.block_type {
  name = "rexmap.map.viewer",
  title = "Map",
  description = "A map drawn from a MapLibre style with ml2drender, and a GeoJSON file on top of it.",
  options = {
    style = "string?",   -- a style's web address or file. Without it: MapLibre's demo tiles
    geojson = "string?", -- a file to draw on the style. The first view shows all of it
    lng = "number?", lat = "number?", zoom = "number?",
    labels = "boolean?", -- labels are large in a pane, so they are off unless you ask
    ss = "number?",      -- rendered pixels for each cell pixel, each way: 1 to 4. Without it: 2
    node = "string?", helper = "string?", -- where node and mapd.mjs are, if not in PATH and beside this file
  },
  keys = keys,
  draw = draw,
  on = { resize = function(self) self:redraw() end },
  methods = {
    view = {
      description = "The center, zoom, overlay and size of the map now.",
      run = function(self)
        local v, fr = self.view, self.frame
        return { lng = v.lng, lat = v.lat, zoom = v.zoom, geojson = self.geojson, style = self.style, labels = self.labels or false,
          cols = fr and fr.cols, rows = fr and fr.height, error = self.err }
      end,
    },
    fly = {
      description = "Move the map: { lng, lat, zoom }. The zoom stays if you leave it out.",
      args = { lng = "number", lat = "number", zoom = "number?" },
      run = function(self, a)
        self.view = { lng = a.lng, lat = a.lat, zoom = a.zoom or self.view.zoom or 4 }
        changed(self); return true
      end,
    },
    overlay = {
      description = "Draw a GeoJSON file on the map and show all of it: { path }. Without a path the overlay goes.",
      args = { path = "string?" },
      run = function(self, a) self.geojson = a.path; self.view = {}; retitle(self); changed(self); return true end,
    },
    restyle = {
      description = "Draw another MapLibre style: { style } is its web address or file.",
      args = { style = "string" },
      run = function(self, a) self.style = a.style; changed(self); return true end,
    },
  },
  create = function(self)
    local o, s = self.options, self.state
    -- A block that Rex brings back keeps the view it had.
    self.style = s.style or o.style
    local geojson = s.geojson
    if geojson == nil then geojson = o.geojson end
    self.geojson = geojson or nil -- false was written when the overlay was taken away
    self.labels = s.labels
    if self.labels == nil then self.labels = o.labels or false end
    local lng, lat, z = s.lng or o.lng, s.lat or o.lat, s.zoom or o.zoom
    self.view = lng and lat and { lng = lng, lat = lat, zoom = z or 4 } or {}
    self.dirty = true
    retitle(self)
    -- draw cannot run a command, so a timer makes the picture when the view or the size of the pane changed.
    -- Keys pressed while a picture is made wait, and the next picture covers all of them.
    self:every(0.15, function()
      if not self.want_w then return end
      if self.dirty or self.want_w ~= self.asked_w or self.want_h ~= self.asked_h then render(self) end
    end)
  end,
}
