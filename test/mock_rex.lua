-- A small stand-in for the parts of Rex's Lua block API that viewer.lua uses. Only for tests.
local M = { declared = nil, timers = {}, redraws = 0 }
rex = { tui = {}, text = {}, json = {}, exec = {} }
local span_mt = {}
local style_mt = { __call = function(st, text) return setmetatable({ style = st, text = tostring(text) }, span_mt) end }
function rex.tui.style(t)
  assert(type(t) == "table", "rex.tui.style takes a table")
  for k in pairs(t) do assert(({ fg = 1, bg = 1, bold = 1, dim = 1, italic = 1, reverse = 1, underline = 1, link = 1, strikethrough = 1 })[k], "unknown style field " .. k) end
  return setmetatable({ fg = t.fg, bg = t.bg, bold = t.bold }, style_mt)
end
local function chars(s) local out = {} for c in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = c end return out end
function rex.text.wrap(s, w) local out = {} for i = 1, #s, w do out[#out + 1] = s:sub(i, i + w - 1) end return out end
local frame = {}; frame.__index = frame
local function new(grid, x0, y0, w, h) return setmetatable({ grid = grid, x0 = x0, y0 = y0, width = w, height = h }, frame) end
function frame:print(x, y, ...)
  assert(not self.grid.over, "frame used after draw")
  for i = 1, select("#", ...) do
    local sp = select(i, ...)
    if type(sp) ~= "table" then sp = { text = tostring(sp), style = {} } end
    assert(getmetatable(sp) == span_mt or sp.style, "argument must be a string, a number or a span")
    for _, c in ipairs(chars(sp.text)) do
      if x >= 1 and x <= self.width and y >= 1 and y <= self.height then self.grid[self.y0 + y - 1][self.x0 + x - 1] = { c = c, fg = sp.style.fg, bg = sp.style.bg } end
      x = x + 1
    end
  end
  return math.min(x, self.width + 1)
end
function frame:print_right(y, ...)
  local w = 0
  for i = 1, select("#", ...) do w = w + #chars(select(i, ...).text) end
  self:print(self.width - w + 1, y, ...); return self.width - w + 1
end
function frame:cut_top(n) n = math.min(n, self.height) return new(self.grid, self.x0, self.y0, self.width, n), new(self.grid, self.x0, self.y0 + n, self.width, self.height - n) end
function frame:cut_bottom(n) n = math.min(n, self.height) return new(self.grid, self.x0, self.y0, self.width, self.height - n), new(self.grid, self.x0, self.y0 + self.height - n, self.width, n) end
function frame:hints(list) local s = "" for _, h in ipairs(list) do s = s .. " " .. h.key .. " " .. h.label .. " " end self:print(1, 1, s) end
function rex.block_type(t) M.declared = t; return t end
function M.block(options, state)
  local self = setmetatable({ options = options or {}, state = state or {}, id = "block:test" }, { __index = M.declared })
  function self:redraw() M.redraws = M.redraws + 1 end
  function self:every(s, fn) M.timers[#M.timers + 1] = fn end
  function self:set_title(t) self.title_set = t end
  function self:close() self.closed = true end
  return self
end
function M.draw(self, w, h)
  local grid = {}
  for y = 1, h do grid[y] = {} for x = 1, w do grid[y][x] = { c = " " } end end
  M.declared.draw(self, new(grid, 1, 1, w, h)); grid.over = true
  return grid
end
function M.tick() for _, fn in ipairs(M.timers) do fn() end end
return M
