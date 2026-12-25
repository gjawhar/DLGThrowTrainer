-- Storage faults: a file that can't be read or written at the wrong moment must
-- never cost a saved throw, a glider's identity or another glider's settings.
-- Runs the real core.lua against real files in Files/, with faults injected
-- into io and os. Returns true when everything passed. Run by run.py.

local fails, passes = 0, 0
local function check(ok, msg)
  if ok then passes = passes + 1; print("  ok   " .. msg)
  else fails = fails + 1; print("  FAIL " .. msg) end
end

CATEGORY_TELEMETRY_SENSOR, CATEGORY_LOGIC_SWITCH, CATEGORY_FLIGHT, CATEGORY_TRIM = 1, 2, 3, 4
OPTION_SENSOR_MAX = 99
local SIM = { id = 1, name = "Bull Nose", fm = 0, peak = 0 }
local function src(get) return { value = function(_, o)
    if type(o) == "table" and o.options == 99 then return SIM.peak end
    return get() end, age = function() return 100 end,
  stringUnit = function() return "ft" end, name = function() return "m" end } end
system = { getSource = function(q)
  if q.category == 3 then return src(function() return SIM.fm end) end
  return src(function() return -100 end) end }
model = { id = function() return { 0, SIM.id } end, name = function() return SIM.name end }

local now = 1790000000
os.time = function() return now end

-- ---------------------------------------------------------------- faults

-- FAULT(op, path) -> true makes that one call fail. Ops: stat, r, a, w (open),
-- read, short (a read that ends early without an error), write, rename.
local FAULT = function() return false end
local ropen, rrename, rremove = io.open, os.rename, os.remove
local function slurp(f)
  local h = ropen("Files/" .. f, "rb"); if not h then return nil end
  local s = h:read("a"); h:close(); return s
end
local function put(f, s) local h = ropen("Files/" .. f, "wb"); h:write(s); h:close() end
local handles = 0
io.open = function(p, m)
  m = m or "r"
  if FAULT(m, p) then return nil end
  local h = ropen(p, m)
  if not h then return nil end
  handles = handles + 1
  local short, shut = false, false
  return {
    read = function(_, n)
      assert(type(n) == "number", "non-numeric read")
      if FAULT("read", p) then error("injected read error") end
      if short then return nil end
      local s = h:read(n)
      if s and FAULT("short", p) then short = true; return s:sub(1, #s // 2) end
      return s
    end,
    write = function(_, s) if FAULT("write", p) then h:write(s:sub(1, #s // 2)); error("card full") end return h:write(s) end,
    close = function() if not shut then shut = true; handles = handles - 1; h:close() end end,
  }
end
os.rename = function(a, b)
  if FAULT("rename", a) then return nil end
  local h = ropen(b, "r"); if h then h:close(); return nil end      -- FAT: never over an existing file
  return rrename(a, b)
end
local function stat(p)
  if FAULT("stat", p) then return nil end
  local h = ropen(p, "rb"); if not h then return nil end
  local n = h:seek("end"); h:close(); return { size = n }
end

local function on(op, file, times)          -- fail op on file, `times` times (nil = for as long as set)
  return function(o, p)
    if o ~= op or not p:find(file, 1, true) then return false end
    if times then if times <= 0 then return false end times = times - 1 end
    return true
  end
end

-- ---------------------------------------------------------------- card

local FILES = { "gliders.csv", "launches.csv", "events.csv", "config.csv", "diag.csv" }
local function card()
  FAULT = function() return false end; handles = 0
  for _, f in ipairs(FILES) do rremove("Files/" .. f); rremove("Files/" .. f:gsub("csv", "tmp")) end
  SIM.id, SIM.name, SIM.fm = 1, "Bull Nose", 0
  put("gliders.csv", "G1,0|1,Bull Nose\nG2,0|2,Whip Tail\n")
  local L, E = {}, {}
  for g = 1, 2 do
    local grp = 1
    for i = 1, 150 do
      if i % 30 == 0 then grp = grp + 1; E[#E + 1] = (now - 90000 + i * 9) .. ",G" .. g .. ",change," .. grp .. ",,,,,," end
      L[#L + 1] = (now - 90000 + i * 10) .. ",G" .. g .. "," .. (80 + i) .. ",ft," .. grp .. ",ok,"
    end
  end
  put("launches.csv", table.concat(L, "\n") .. "\n")
  put("events.csv", table.concat(E, "\n") .. "\n")
  put("config.csv", "G1,floor,40\nG2,floor,55\nG2,rxSensor,AN1\n")
end
local function rows(f, gid)                 -- the file's rows for a glider (nil = all), as one string
  local out = {}
  for l in (slurp(f) or ""):gmatch("[^\n]+") do
    if not gid or l:find("," .. gid .. ",", 1, true) or l:find("^" .. gid .. ",") then out[#out + 1] = l end
  end
  return table.concat(out, "\n"), #out
end
local core
local function run(n) for _ = 1, n or 30 do now = now + 1; core.wakeup() end end
local function boot(fault)
  core = assert(loadfile("core.lua"))()
  if fault then FAULT = fault end
  local ok, e = pcall(core.init); if not ok then print("init", e) end
end
local function bootOk() boot(); run() end
local function count(f, gid) local _, n = rows(f, gid); return n end

for _, withStat in ipairs({ true, false }) do
  os.stat = withStat and stat or nil
  print("\n-- storage faults, " .. (withStat and "with os.stat" or "firmware without os.stat"))

  card(); bootOk()
  check(core.S.gid == "G1" and #core.S.launches == 150, "healthy card: glider and 150 throws")

  -- 1. the reviewed fault: undo while launches.csv can't be read
  for _, op in ipairs(withStat and { "r", "read", "short" } or { "r", "read" }) do
    card(); bootOk(); core.recordLaunch(120, "ft")
    local before = slurp("launches.csv")
    FAULT = on(op, "launches.csv")
    local r = core.undo()
    FAULT = function() return false end
    check(r == false and slurp("launches.csv") == before and #core.S.launches == 151
      and core.status() == "can't read saved throws - nothing changed", "undo refused, nothing changed: " .. op)
    check(core.undo() == true and count("launches.csv") == 300 and #core.S.launches == 150, "  and the next try removes it")
  end
  -- the same with the write failing: open, half way through, or the swap
  for _, f in ipairs({ on("w", "launches"), on("write", "launches"), on("write", "launches", 1) }) do
    card(); bootOk(); core.recordLaunch(120, "ft")
    local before = slurp("launches.csv")
    FAULT = f
    local r = core.undo()
    FAULT = function() return false end
    check(r == false and slurp("launches.csv") == before and #core.S.launches == 151, "undo refused when the write fails")
  end
  card(); bootOk(); core.recordLaunch(120, "ft")
  FAULT = on("rename", "launches")
  check(core.undo() == true and count("launches.csv") == 300, "undo works where rename does not")
  FAULT = function() return false end

  -- 2. undo and cancel of a change
  card(); bootOk(); core.change()
  local ev = slurp("events.csv")
  FAULT = on("r", "events.csv")
  core.change()
  check(slurp("events.csv") == ev and core.isArmed(), "cancelling a MARK refused, still armed")
  core.undo()
  check(slurp("events.csv") == ev and core.isArmed(), "removing it from Review Log refused too")
  FAULT = function() return false end
  check(core.change() == "cancelled" and not core.isArmed(), "and it cancels once the file reads")

  -- 3. erase
  for _, f in ipairs({ "launches.csv", "events.csv" }) do
    card(); bootOk()
    local l, e = slurp("launches.csv"), slurp("events.csv")
    FAULT = on("r", f); core.erase(); FAULT = function() return false end
    check(slurp("launches.csv") == l and slurp("events.csv") == e and #core.S.launches == 150, "erase refused: " .. f)
  end
  card(); bootOk()
  local other = rows("launches.csv", "G2"); core.erase()
  check(count("launches.csv", "G1") == 0 and rows("launches.csv", "G2") == other, "erase takes this glider only")

  -- 4. the glider list unreadable at power-up
  card(); local g0 = slurp("gliders.csv")
  boot(on("r", "gliders.csv")); run(4)
  check(core.S.gid == nil and #core.S.launches == 0 and core.loading(), "gliders.csv unreadable: no new glider, no sample throws")
  local text, bad = core.status()
  check(text == "can't read saved throws - retrying" and bad, "and the screen says so")
  check(core.recordLaunch(130, "ft") == "held" and core.status():find("(1 throw waiting)", 1, true), "a throw meanwhile waits")
  FAULT = function() return false end; run()
  check(core.S.gid == "G1" and core.S.launches[#core.S.launches].h == 130 and #core.S.launches == 151
    and count("launches.csv", "G1") == 151, "then the glider, its history and the throw are all there")
  check(slurp("gliders.csv") == g0 and core.S.cfg.floor == 40 and core.status() == nil, "gliders.csv untouched, settings read, message gone")

  -- 5. the log unreadable at power-up
  for _, f in ipairs({ "launches.csv", "events.csv" }) do
    card(); boot(on("r", f)); run(withStat and 60 or 3)
    core.recordLaunch(130, "ft")
    check(#core.S.launches == 0 and core.loading(), f .. " unreadable: still trying")
    FAULT = function() return false end; run()
    check(#core.S.launches == 151 and core.S.launches[151].grp >= 6, "  the throw lands in the set after the saved ones")
  end

  -- 6. settings
  card(); bootOk()
  FAULT = on("r", "config.csv"); core.S.cfg.floor = 45; core.saveConfig()
  check(slurp("config.csv"):find("G2,floor,55", 1, true), "a setting saved while config.csv is unreadable keeps the other glider's")
  FAULT = function() return false end; run(3)
  check(slurp("config.csv"):find("G1,floor,45", 1, true) and slurp("config.csv"):find("G2,rxSensor,AN1", 1, true), "  and is saved once it reads")
  if withStat then
    card(); boot(on("r", "config.csv")); run(3)
    core.S.cfg.window = 33; core.saveConfig()
    FAULT = function() return false end; run(3)
    check(core.S.cfg.floor == 40 and core.S.cfg.window == 33 and slurp("config.csv"):find("G1,window,33", 1, true)
      and slurp("config.csv"):find("G1,floor,40", 1, true), "settings unreadable at power-up: read later, the new one kept on top")
  end

  -- 7. a rewrite cut off by power-off, before and after the old file went
  card(); put("launches.tmp", "half a li"); bootOk()
  check(#core.S.launches == 150 and slurp("launches.tmp") == nil, "a half-written .tmp is dropped")
  card(); local whole = slurp("launches.csv"); rrename("Files/launches.csv", "Files/launches.tmp"); bootOk()
  check(#core.S.launches == 150 and slurp("launches.csv") == whole, "a finished .tmp with the old file gone is put back")

  -- 8. a throw whose own save failed: undo must not take an older one
  card(); bootOk(); FAULT = on("a", "launches.csv"); core.recordLaunch(133, "ft"); FAULT = function() return false end
  core.undo()
  check(count("launches.csv", "G1") == 150 and #core.S.launches == 150, "undo of a throw that never reached the card removes no other")

  -- 9. fresh card, and a second plane
  card(); for _, f in ipairs(FILES) do rremove("Files/" .. f) end
  boot(); run(2)
  check(core.S.gid and #core.S.launches == 10 and core.S.launches[1].seed, "a fresh install still starts at once with samples")
  core.recordLaunch(101, "ft")
  check(#core.S.launches == 1 and count("launches.csv") == 1, "and the first real throw clears them")
  card(); SIM.id, SIM.name = 3, "Storm Zen"; bootOk()
  check(count("gliders.csv") == 3 and count("launches.csv", "G1") == 150, "a new plane is added beside the others")

  -- 10. a throw held on one plane stays with it across a model switch
  card(); boot(on("r", "gliders.csv")); run(2); core.recordLaunch(140, "ft")
  FAULT = function() return false end; SIM.id, SIM.name = 2, "Whip Tail"; run()
  check(core.S.gid == "G2" and #core.S.launches == 150 and #core.S.held == 1, "held throw is not given to the other plane")
  SIM.id, SIM.name = 1, "Bull Nose"; run()
  check(#core.S.launches == 151 and count("launches.csv", "G1") == 151, "and is saved when its own plane is back")
  check(handles == 0, "no file handle left open (" .. handles .. ")")

  -- 11. random use with random faults: G2 is never touched, and G1 only ever
  -- loses what was undone (its throws are numbered, so any loss shows)
  local bad = {}
  for seed = 1, 60 do
    card(); math.randomseed(seed)
    local g2 = { rows("launches.csv", "G2"), rows("events.csv", "G2"), rows("config.csv", "G2") }
    local old = rows("launches.csv", "G1")
    local rate = 0
    local ops = withStat and { r = 1, a = 1, w = 1, read = 1, short = 1, write = 1, stat = 1 } or { a = 1, w = 1, read = 1, write = 1 }
    local fault = function(o, p) return ops[o] and not p:find("probe", 1, true) and not p:find("diag", 1, true) and math.random() < rate end
    for _ = 1, 3 do
      rate = 0.3; boot(fault)
      for _ = 1, 40 do
        now = now + 1; core.wakeup()
        local k = math.random(12)
        if k == 1 then core.recordLaunch(300 + math.random(99), "ft")
        elseif k == 2 then core.undo()
        elseif k == 3 then core.change()
        elseif k == 4 then core.S.cfg.window = math.random(3, 99); core.saveConfig() end
      end
    end
    rate = 0; bootOk()
    local mine = rows("launches.csv", "G1")
    if rows("launches.csv", "G2") ~= g2[1] or rows("events.csv", "G2") ~= g2[2] or rows("config.csv", "G2") ~= g2[3]
      or mine:gsub(",%d+,ok,", ",ok,"):sub(1, #old:gsub(",%d+,ok,", ",ok,")) ~= old:gsub(",%d+,ok,", ",ok,")
      or core.S.gid ~= "G1" or count("gliders.csv") < 2 then bad[#bad + 1] = seed end
  end
  check(#bad == 0, "60 random runs with 30% of file calls failing lose nothing (" .. table.concat(bad, " ") .. ")")
end

print(string.format("\nstorage: %d ok, %d failed", passes, fails))
for _, f in ipairs(FILES) do rremove("Files/" .. f) end
return fails == 0
