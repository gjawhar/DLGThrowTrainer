-- A pretend radio for DLG Coach: Ethos globals, a card held in memory (with
-- faults that can be switched on) and a clock moved by hand. The app's own
-- main.lua is run unchanged from "/scripts/DLGCoach/" on that card.
--
-- Globals for the tests: SIM (what the model's sensors and switches read),
-- FS (the card), CNT, W/H, and the helpers at the bottom.

local nop = function() end

CATEGORY_TELEMETRY_SENSOR, CATEGORY_LOGIC_SWITCH, CATEGORY_FLIGHT, CATEGORY_TRIM = 1, 2, 3, 4
CATEGORY_FUNCTION_SWITCH = 12
OPTION_SENSOR_MAX = 99
FONT_XS, FONT_S, FONT_STD, FONT_M, FONT_L, FONT_XL, FONT_XXL = 0, 1, 2, 2, 3, 4, 5
SOLID, DOTTED = 0, 1
KEY_ROTARY_RIGHT, KEY_ROTARY_LEFT, KEY_ENTER_BREAK, KEY_RTN_FIRST, KEY_EXIT_FIRST = 11, 12, 13, 14, 15
EVT_KEY, EVT_TOUCH = 0, 1
TOUCH_START, TOUCH_END, TOUCH_MOVE, TOUCH_LONG = 16640, 16641, 16642, 16643

function freshSim()
  return { alt = 0, peak = 0, age = 100, unit = "ft", fm = 0, call = -100, mom = -100, rud = 0, rxv = 7.9,
           camber = {}, elev = {}, fs = { -100, -100, -100, -100 }, id = 1, name = "Bull Nose",
           focus = true, sw = -100, haptics = 0, tones = 0 }
end
SIM = freshSim()
CNT = { src = 0, inv = 0, open = 0, write = 0, load = {} }

-- ---------------------------------------------------------------- the card

-- FS.files[path] = text. FS.fault(path, mode) may return "open", "read",
-- "short", "write" or nil; FS.off = true is a radio switched off (every
-- operation throws), after FS.dieAfter more writes.
FS = { files = {}, fault = nil, off = false, dieAfter = nil, stat = true, rename = true }
BASE = "/scripts/DLGCoach/"                   -- where a relative path points; measure.py changes it
local function norm(p)
  p = p:gsub("^SCRIPTS:/", "/scripts/")
  if p:sub(1, 3) == "../" then p = "/scripts/" .. p:sub(4) end
  if p:sub(1, 1) ~= "/" then p = BASE .. p end
  return p
end
FS.norm = norm
local function faulted(p, m) return FS.fault and FS.fault(p, m) end
local function wrote()
  if FS.dieAfter then
    FS.dieAfter = FS.dieAfter - 1
    if FS.dieAfter < 0 then FS.off = true end
  end
  if FS.off then error("POWER OFF", 0) end
end

io.open = function(path, mode)
  if FS.off then error("POWER OFF", 0) end
  local p = norm(path)
  mode = mode or "r"
  CNT.open = CNT.open + 1
  local bad = faulted(p, mode)
  if bad == "open" then return nil, "cannot open" end
  local pos = 1
  if mode == "r" then
    if not FS.files[p] then return nil, "No such file or directory" end
  else
    if not p:match("^/scripts/[^/]+/Files/") then return nil, "no such folder" end
    if bad == "write" then return nil, "write failed" end
    wrote()
    if mode == "w" or not FS.files[p] then FS.files[p] = "" end
  end
  local f, closed = {}, false
  FS.handles = (FS.handles or 0) + 1
  function f:read(n)
    assert(not closed, "read on a closed file")
    assert(type(n) == "number", "bad argument #1 to 'read'")
    local now = faulted(p, "read")
    if now == "read" then error("read failed", 0) end
    if now == "short" then return nil end
    local s = (FS.files[p] or ""):sub(pos, pos + n - 1)
    pos = pos + #s
    if s == "" then return nil end
    return s
  end
  function f:write(s)
    assert(not closed and mode ~= "r", "write on this handle")
    if faulted(p, "writing") then error("write failed", 0) end
    wrote()
    CNT.write = CNT.write + 1
    FS.files[p] = FS.files[p] .. tostring(s)
    return f
  end
  function f:close() assert(not closed, "closed twice"); closed = true; FS.handles = FS.handles - 1 end
  return f
end
os.stat = function(path)
  if FS.off then error("POWER OFF", 0) end
  if not FS.stat then error("no os.stat", 0) end
  local p = norm(path)
  if faulted(p, "stat") or not FS.files[p] then return nil end
  return { size = #FS.files[p] }
end
os.remove = function(path) wrote(); FS.files[norm(path)] = nil; return true end
os.rename = function(a, b)
  wrote()
  a, b = norm(a), norm(b)
  if faulted(b, "rename") or not FS.files[a] or FS.files[b] then return nil, "rename failed" end
  FS.files[b], FS.files[a] = FS.files[a], nil
  return true
end
os.mkdir = nop

local realLoad = load
loadfile = function(path)
  local p = norm(path)
  CNT.load[#CNT.load + 1] = p:match("[^/]+$")
  if faulted(p, "load") then return nil, "cannot load " .. path end
  if not CODE[p] then return nil, "cannot open " .. path end
  return realLoad(CODE[p], "@" .. p)
end
require = function() error("require is not allowed") end

-- ---------------------------------------------------------------- clock

T0 = 1790000000                               -- a fixed afternoon
NOW = T0
local realDate = os.date
os.time = function(t) return t and T0 or NOW end
os.date = function(fmt, t) return realDate("!" .. (fmt or "%c"), t or NOW) end
os.clock = function() error("os.clock is CPU time on the radio") end

-- ---------------------------------------------------------------- sources, model

local function src(get, o)
  local s = {}
  function s:value(x)
    if type(x) == "number" then if o.set then o.set(x) end return end
    if type(x) == "table" and x.options == OPTION_SENSOR_MAX then return SIM.peak end
    return get()
  end
  function s:age() return o.age and o.age() or 100 end
  function s:stringUnit() return o.unit or "" end
  function s:name() return o.name or "m" end
  function s:category() return o.cat or 0 end
  function s:member() return o.mem or 0 end
  function s:options() return 0 end
  return s
end
SRC = src
-- extra named sensors and switches a test adds: EXTRA[name] = function() return value end
EXTRA = {}
system = {
  getSource = function(q)
    CNT.src = CNT.src + 1
    if type(q) == "string" then q = { name = q } end
    local c, n, m = q.category, q.name, q.member
    local id = SIM.id
    if n and SIM.gone and SIM.gone[n] then return nil end
    if n == "Altitude" then
      return src(function() return SIM.alt end, { unit = SIM.unit, name = n, cat = c,
        age = function() return SIM.id == id and SIM.age or -1 end })
    end
    if n == "RxBatt" then return src(function() return SIM.rxv end, { unit = "V", name = n, cat = c }) end
    if n == "ALT_CALL" then return src(function() return SIM.call end, { name = n, cat = c }) end
    if n == "MOM_LAUNCH" then return src(function() return SIM.mom end, { name = n, cat = c }) end
    if n == "RXBAT_LOW" then return src(function() return -100 end, { name = n, cat = c }) end
    if n == "V_RudOffset" then return src(function() return SIM.rud end, { name = n, set = function(v) SIM.rud = v end }) end
    if n and EXTRA[n] then return src(EXTRA[n], { name = n, cat = c, unit = "V" }) end
    if c == 3 then return src(function() return SIM.fm end, { cat = 3 }) end
    if c == 4 and m == 2 then return src(function() return SIM.camber[SIM.fm] or 0 end, { cat = 4, mem = 2 }) end
    if c == 4 and m == 1 then return src(function() return SIM.elev[SIM.fm] or 0 end, { cat = 4, mem = 1 }) end
    if c == 12 and m then return src(function() return SIM.fs[m + 1] end, { name = "FS" .. (m + 1), cat = 12, mem = m }) end
    if c == 7 then return src(function() return SIM.sw end, { name = "SA up", cat = 7, mem = m }) end
  end,
  getVersion = function() return { board = "X20RS", simulation = SIM.simulation or false } end,
  playHaptic = function() SIM.haptics = SIM.haptics + 1 end,
  playTone = function() SIM.tones = SIM.tones + 1 end,
  registerWidget = function(d) WIDGET = d end,
}
model = { id = function() return { 0, SIM.id } end, name = function() return SIM.name end }

-- ---------------------------------------------------------------- screen

W, H = 800, 480
local FH = { [0] = 17, 20, 25, 28, 37, 47 }   -- measured on the X14
local CW = { [0] = 8, 9, 11, 13, 18, 24 }
local cf = 1
DRAWN, KEEP = {}, true
lcd = {
  color = function(c) assert(c, "no colour") end, pen = nop,
  font = function(f) assert(FH[f], "unknown font"); cf = f end,
  invalidate = function() CNT.inv = CNT.inv + 1 end, resetFocusTimeout = nop,
  hasFocus = function() return SIM.focus end, isSwiping = function() return false end,
  RGB = function(r, g, b) return { r, g, b } end, GREY = function(v) return { v, v, v } end,
  getWindowSize = function() return W, H end,
  getTextSize = function(t) return #tostring(t) * CW[cf] + 0.5, FH[cf] + 0.0 end,
  drawText = function(x, y, t)
    assert(type(t) == "string" and type(x) == "number" and type(y) == "number", "drawText arguments")
    if KEEP then DRAWN[#DRAWN + 1] = { x = x, y = y, t = t, w = #t * CW[cf], h = FH[cf], f = cf } end
  end,
  drawFilledRectangle = nop, drawRectangle = nop, drawLine = nop,
  loadBitmap = function() return nil end,
}

-- The settings page: every row's getter runs when it is added, as on the
-- radio, and FORM keeps the rows so a test can press and edit them.
FORM = { rows = {}, open = false }
local label
local function add(row)
  row.label = label
  if row.get then row.get() end
  FORM.rows[#FORM.rows + 1] = row
  FORM.open = true
  return { suffix = nop, step = nop, text = row.text, focus = function(self) FORM.focus = self end }
end
form = {
  openDialog = function(d) FORM.dialog = d end,
  clear = function() FORM.rows, FORM.open = {}, false; FORM.cleared = (FORM.cleared or 0) + 1 end,
  addLine = function(t) label = t return {} end,
  addExpansionPanel = function(t)
    assert(type(t) == "string")
    FORM.rows[#FORM.rows + 1] = { panel = t }
    return { addLine = function(_, l) label = l return {} end, open = nop }
  end,
  addNumberField = function(_, _, lo, hi, get, set) return add({ kind = "number", lo = lo, hi = hi, get = get, set = set }) end,
  addChoiceField = function(_, _, options, get, set) return add({ kind = "choice", options = options, get = get, set = set }) end,
  addSourceField = function(_, _, get, set) return add({ kind = "source", get = get, set = set }) end,
  addStaticText = function(_, _, t) return add({ kind = "text", text = t }) end,
  addButton = function(_, _, b) return add({ kind = "button", text = b.text, press = b.press }) end,
  addTextButton = function(_, _, t, fn) assert(type(t) == "string" and fn); return add({ kind = "button", text = t, press = fn }) end,
}

-- ---------------------------------------------------------------- helpers

-- Counts every VM instruction of one callback, as the radio's cap does.
function count(f, ...)
  local n = 0
  debug.sethook(function() n = n + 1 end, "", 1)
  local r = table.pack(pcall(f, ...))
  debug.sethook()
  if not r[1] then error(r[2], 0) end
  return n, r[2]
end
function mem() collectgarbage() collectgarbage() return collectgarbage("count") end
function upv(f, name)
  for i = 1, 200 do
    local n, v = debug.getupvalue(f, i)
    if not n then return nil end
    if n == name then return v end
  end
end
function data(name) return FS.files["/scripts/DLGCoach/Files/" .. name] end
function put(name, text) FS.files["/scripts/DLGCoach/Files/" .. name] = text end
function old(app, name, text) FS.files["/scripts/" .. app .. "/Files/" .. name] = text end
-- What counts of a file that is only ever added to: a line a failed save cut
-- short ends in "#torn", and the whole line before it may come once more.
function counted(text)
  local out, last, again = {}, nil, nil
  for l in (text or ""):gmatch("[^\n]+") do
    if l:sub(-5) == "#torn" then again = last
    elseif l ~= again then out[#out + 1] = l; last, again = l, nil end
  end
  return #out > 0 and table.concat(out, "\n") .. "\n" or ""
end
function lines(text)                         -- data rows; "#..." is a line that takes something out
  local n = 0
  for l in counted(text):gmatch("[^\n]+") do if l:sub(1, 1) ~= "#" then n = n + 1 end end
  return n
end

-- Powers the radio on: a new Lua state would run main.lua again, so the app is
-- loaded afresh; the card keeps what it had.
function powerOn()
  FS.off, FS.dieAfter, FS.handles = false, nil, 0
  WIDGET = nil
  assert(loadfile("/scripts/DLGCoach/main.lua"))().init()
  R = WIDGET
  WG = R.create()
  HOST = upv(R.create, "loadHost") and upv(upv(R.create, "loadHost"), "host")
end
-- One second of radio time: ten wakeups and a repaint when asked for.
PEAK = { wakeup = 0, paint = 0 }
function tick(n)
  for _ = 1, n or 1 do
    NOW = NOW + 1
    for _ = 1, 10 do
      local before = CNT.inv
      R.wakeup(WG)
      if CNT.inv > before then paint() end
    end
  end
end
function paint() DRAWN = {}; R.paint(WG) end
function saw(text) for _, d in ipairs(DRAWN) do if d.t:find(text, 1, true) then return d end end end
function screenText() local t = {} for _, d in ipairs(DRAWN) do t[#t + 1] = d.t end return table.concat(t, " | ") end
function key(v) local r = R.event(WG, EVT_KEY, v, 0, 0) return r end
function tap(x, y) R.event(WG, EVT_TOUCH, TOUCH_START, x, y) return R.event(WG, EVT_TOUCH, TOUCH_END, x, y) end
function press(i) SIM.fs[i] = 100; tick(1); SIM.fs[i] = -100; tick(1) end
function settle() for _ = 1, 60 do tick(1) if upv(HOST.wakeup, "stage") == "ready" and not core("tt").loading() and not core("nf").loading() then tick(2) return true end end return false end
function core(m) return HOST.core(m) end
function app() return WG.app end
-- A launch and a flight: height in the sensor's unit, max reached, seconds.
function launch(height)
  SIM.mom, SIM.fm, SIM.peak, SIM.alt = 100, 2, 0, 0
  tick(1)
  SIM.mom, SIM.fm, SIM.peak, SIM.alt = -100, 3, height, height
  tick(1)
  SIM.fm = 0
  tick(4)
end
function land() SIM.alt = 0; SIM.fm = 4; tick(4); SIM.fm = 0; tick(2) end
function fly(height, max, secs)
  launch(height)
  if max > height then SIM.alt = max; SIM.peak = max end
  tick(secs or 40)
  land()
end
function row(text) for _, r in ipairs(FORM.rows) do if (r.label and r.label:find(text, 1, true)) or (r.text and r.text:find(text, 1, true)) then return r end end end
