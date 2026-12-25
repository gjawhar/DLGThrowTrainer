-- Storage faults: a file that can't be read or written at the wrong moment must
-- never cost a saved throw, a glider's identity or another glider's settings.
-- The app only ever adds to its files, so the first check everywhere is that
-- what was there still is, byte for byte. Runs the real core.lua against real
-- files in Files/, with faults injected into io and os. Returns true when everything passed. Run by run.py.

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
-- read, short (a read that ends early without an error), write, close.
-- CUTAT = how much of a failing write lands: a number of bytes (from the end if
-- negative), or a fraction. SOFT = it answers nil and a text, not an error.
local NONE = function() return false end
local FAULT, CUTAT, SOFT = NONE, 0.5, false
local ropen, rremove = io.open, os.remove
local function slurp(f)
  local h = ropen("Files/" .. f, "rb"); if not h then return nil end
  local s = h:read("a"); h:close(); return s
end
local function put(f, s, mode) local h = ropen("Files/" .. f, mode or "wb"); h:write(s); h:close() end
local handles, wiped = 0, nil
io.open = function(p, m)
  m = m or "r"
  if FAULT(m, p) then return nil, "Input/output error" end
  if m == "w" and not p:find("probe.tmp", 1, true) and not p:find("diag.csv", 1, true) then wiped = p end
  local h, err = ropen(p, m)
  if not h then return nil, err end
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
    write = function(_, s)
      if not FAULT("write", p) then return h:write(s) end
      local n = CUTAT % 1 ~= 0 and #s * CUTAT // 1 or CUTAT < 0 and math.max(0, #s + CUTAT) or CUTAT
      h:write(s:sub(1, math.tointeger(n)))
      if SOFT then return nil, "no space" end
      error("card full")
    end,
    close = function()
      if shut then return end
      shut = true; handles = handles - 1; h:close()
      if FAULT("close", p) then return nil, "Input/output error" end
      return true
    end,
  }
end
os.remove = function(p) if FAULT("remove", p) then return nil end return rremove(p) end
os.rename = function() error("the app never renames a file") end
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
local function dead(o, p) return o ~= "remove" end                  -- the card is gone
local function unreadable(file) return function(o, p) return (o == "r" or o == "stat") and p:find(file, 1, true) ~= nil end end

-- ---------------------------------------------------------------- card

local SIZE = 150                              -- saved throws per glider
local LOGS = { "gliders.csv", "launches.csv", "events.csv", "config.csv" }
local FILES = { "gliders.csv", "launches.csv", "events.csv", "config.csv", "diag.csv" }
local start = {}                              -- the files as the card began
local function card()
  FAULT, CUTAT, SOFT = NONE, 0.5, false; handles, wiped = 0, nil
  for _, f in ipairs(FILES) do rremove("Files/" .. f) end
  SIM.id, SIM.name, SIM.fm = 1, "Bull Nose", 0
  put("gliders.csv", "G1,0|1,Bull Nose\nG2,0|2,Whip Tail\n")
  local L, E = {}, {}
  for g = 1, 2 do
    local grp = 1
    for i = 1, SIZE do
      if i % (SIZE // 5) == 0 then grp = grp + 1; E[#E + 1] = (now - 90000 + i * 9) .. ",G" .. g .. ",change," .. grp .. ",,,,,," end
      L[#L + 1] = (now - 90000 + i * 10) .. ",G" .. g .. "," .. (80 + i) .. ",ft," .. grp .. ",ok,"
    end
  end
  put("launches.csv", table.concat(L, "\n") .. "\n")
  put("events.csv", table.concat(E, "\n") .. "\n")
  put("config.csv", "G1,floor,40\nG2,floor,55\nG2,rxSensor,AN1\n")
  for _, f in ipairs(LOGS) do start[f] = slurp(f) end
end
-- nil, or which file no longer starts with what the card began with
local function harmed()
  if wiped then return "opened for writing: " .. wiped end
  for _, f in ipairs(LOGS) do
    if (slurp(f) or ""):sub(1, #start[f]) ~= start[f] then return f .. " changed" end
  end
end
local core
local function run(n) for _ = 1, n or 30 do now = now + 1; core.wakeup() end end
local function boot(fault)
  core = assert(loadfile("core.lua"))()
  if fault then FAULT = fault end
  local ok, e = pcall(core.init); if not ok then print("init", e) end
end
local function bootOk() FAULT = NONE; boot(); run() end
local function plane(id) SIM.id, SIM.name = id, ({ "Bull Nose", "Whip Tail", "Storm Zen" })[id] end
-- throws and marks as the app has them (power rows aside), as text
local function log()
  local t = {}
  for _, r in ipairs(core.S.launches) do t[#t + 1] = r.ts .. ":" .. r.h .. "/" .. r.grp end
  for _, e in ipairs(core.S.events) do if e.type ~= "power" then t[#t + 1] = e.type .. e.grp end end
  return table.concat(t, " ")
end
local function last() local r = core.S.launches[#core.S.launches]; return r and r.h end
local function n() return #core.S.launches end
local function lines(f, text) local k = 0; for l in slurp(f):gmatch("[^\n]+") do if l:find(text, 1, true) then k = k + 1 end end return k end

for _, withStat in ipairs({ true, false }) do
  os.stat = withStat and stat or nil
  print("\n-- storage faults, " .. (withStat and "with os.stat" or "firmware without os.stat"))

  card(); bootOk()
  check(core.S.gid == "G1" and n() == 150 and core.S.cfg.floor == 40, "healthy card: glider, settings and 150 throws")

  -- 1. everything that takes something out: in memory, and the same after a restart
  core.recordLaunch(120, "ft"); core.recordLaunch(121, "ft"); core.undo()
  check(last() == 120 and n() == 151, "undo a throw")
  local was = log(); bootOk(); check(log() == was, "  still gone after a restart")
  core.change(); check(core.change() == "cancelled", "MARK twice cancels it"); bootOk(); check(log() == was, "  still gone after a restart")
  core.change(); core.recordLaunch(122, "ft"); core.recordLaunch(123, "ft"); core.undo(); core.undo(); core.undo()
  check(log() == was, "undo two throws and the mark"); bootOk(); check(log() == was, "  still gone after a restart")
  local g = core.currentGroup()
  core.S.sessionEvents = 0; core.change(); core.recordLaunch(124, "ft")
  core.S.sessionLaunches = 0; core.undo()
  check(core.S.launches[n()].grp == g, "undo a mark with a throw under it: the throw joins the set before")
  was = log(); bootOk(); check(log() == was, "  the same after a restart")
  core.erase(); check(n() == 0 and #core.S.events == 0, "erase"); core.recordLaunch(99, "ft"); bootOk()
  check(n() == 1 and last() == 99, "  still erased after a restart, the throw after it is there")
  plane(2); run(); check(n() == 150 and core.S.cfg.floor == 55, "the other glider has all of its own")
  check(not harmed(), "nothing that was on the card was touched " .. tostring(harmed() or ""))

  -- 2. the reviewed fault: undo and the rest while the card is out of reach
  for _, f in ipairs({ dead, on("r", "csv"), on("a", "csv"), on("write", "csv"), on("read", "csv"), on("short", "csv") }) do
    card(); bootOk(); core.recordLaunch(120, "ft"); core.recordLaunch(121, "ft")
    FAULT = f; core.undo(); core.change(); core.recordLaunch(122, "ft"); run(5)
    FAULT = NONE; run(5)
    local want = log(); bootOk()
    check(n() == 152 and last() == 122 and log() == want and not harmed(), "undo, MARK and a throw with the card failing: all saved later")
  end

  -- 3. the glider list unreadable at power-up
  card(); boot(unreadable("gliders.csv")); run(12)
  check(core.S.gid == nil and n() == 0 and core.loading(), "gliders.csv unreadable: no new glider, no sample throws")
  local text, bad = core.status()
  check(text == "can't read saved throws - retrying" and bad, "  and the screen says so")
  check(core.recordLaunch(130, "ft") == "held" and core.status():find("(1 throw waiting)", 1, true), "  a throw meanwhile waits")
  check(core.undo() == false and core.status() == "can't read saved throws - nothing changed", "  undo refuses")
  FAULT = NONE; run()
  check(core.S.gid == "G1" and n() == 151 and last() == 130 and core.status() == nil, "  then the glider, its history and the throw are all there")
  check(slurp("gliders.csv") == start["gliders.csv"] and core.S.cfg.floor == 40, "  gliders.csv untouched, settings read")

  -- 4. the log unreadable at power-up
  for _, f in ipairs({ "launches.csv", "events.csv" }) do
    card(); boot(unreadable(f)); run(60); core.recordLaunch(130, "ft"); core.erase()
    check(n() == 0 and core.loading() and core.logUnread(), f .. " unreadable: still trying after a minute")
    FAULT = NONE; run()
    check(n() == 151 and core.S.launches[151].grp >= 6, "  the throw lands in the set after the saved ones")
    bootOk(); check(n() == 151 and not harmed(), "  and is saved")
  end

  -- 5. the whole card gone at power-up, for any time
  for _, sec in ipairs({ 1, 3, 7, 20 }) do
    card(); boot(dead); run(sec); core.recordLaunch(130, "ft"); run(2); FAULT = NONE; run()
    check(core.S.gid == "G1" and n() == 151 and lines("gliders.csv", "") == 2 and core.S.ioError == nil, "card gone for " .. sec .. " s at power-up: same glider, throw kept")
    bootOk(); check(n() == 151 and last() == 130 and not harmed(), "  and saved")
    -- it can't be read but can be written: a new glider must not come of it
    card(); boot(function(o) return o == "stat" or o == "r" end); run(sec); core.recordLaunch(130, "ft"); FAULT = NONE; run()
    check(core.S.gid == "G1" and n() == 151 and not core.S.launches[1].seed, "  the same when only reading fails")
  end

  -- 6. settings
  card(); bootOk(); core.S.cfg.window = 33; core.saveConfig(); core.S.cfg.floor = 25; core.saveConfig(); run(3); bootOk()
  check(core.S.cfg.window == 33 and core.S.cfg.floor == 25, "settings saved, one of them back to the default")
  card(); bootOk(); for i = 1, 60 do core.S.cfg.window = i; core.saveConfig() end; run(3); bootOk()
  check(core.S.cfg.window == 60 and lines("config.csv", "window") <= 2, "turning a number writes it at most every two seconds")
  card(); boot(unreadable("config.csv")); run(8)
  core.S.cfg.window = 33; core.saveConfig()
  check(core.status() == "can't read saved settings - retrying", "settings unreadable at power-up: the screen says so")
  FAULT = NONE; run(5)
  check(core.S.cfg.floor == 40 and core.S.cfg.window == 33 and core.status() == nil, "  read later, the one changed meanwhile kept")
  bootOk(); check(core.S.cfg.floor == 40 and core.S.cfg.window == 33, "  and saved")
  card(); boot(unreadable("gliders.csv")); run(4); core.S.cfg.window = 44; core.saveConfig(); FAULT = NONE; run(); bootOk()
  check(core.S.cfg.window == 44 and core.S.cfg.floor == 40, "a setting changed before the glider is known is kept too")
  card(); put("config.csv", "G1,floor,10\n"); start["config.csv"] = "G1,floor,10\n"; boot(unreadable("config.csv")); run(8)
  check(core.recordLaunch(20, "ft") == "held", "a low throw waits for this plane's own minimum")
  FAULT = NONE; run(); check(last() == 20, "  and is recorded")
  card(); bootOk(); FAULT = dead; core.S.cfg.window = 44; core.saveConfig(); plane(2); run(3); core.S.cfg.window = 55; core.saveConfig()
  FAULT = NONE; run(8); check(core.S.cfg.window == 55 and core.S.cfg.floor == 55, "settings of two planes, both saved late")
  plane(1); run(); check(core.S.cfg.window == 44 and core.S.cfg.floor == 40, "  and the first one's")

  -- 7. a line cut short anywhere, with the write failing in either way
  local bad = {}
  for _, soft in ipairs({ false, true }) do
    for cut = 0, 45 do
      card(); bootOk(); local was = n()
      CUTAT, SOFT = cut, soft; FAULT = on("write", "launches.csv", 1)
      core.recordLaunch(133, "ft"); run(3)
      core.recordLaunch(144, "ft"); core.undo()
      local want = log(); bootOk()
      if log() ~= want or n() ~= was + 1 or last() ~= 133 or harmed() then bad[#bad + 1] = cut .. (soft and "s" or "") end
      -- the same with the power going at that moment, then another session
      card(); bootOk(); CUTAT, SOFT = cut, soft; FAULT = on("write", "launches.csv"); core.recordLaunch(133, "ft")
      bootOk(); local ghost = n() == 151 and last() ~= 133
      core.recordLaunch(155, "ft"); bootOk()
      if ghost or last() ~= 155 or n() > 152 or core.S.launches[150].h ~= 230 or harmed() then bad[#bad + 1] = "off" .. cut end
    end
  end
  check(#bad == 0, "a throw's line cut short at any byte: saved once, no ghost throw " .. table.concat(bad, " "))
  card(); bootOk(); FAULT = on("close", "launches.csv", 1); core.recordLaunch(133, "ft"); run(3); bootOk()
  check(n() == 151, "a save that worked but reported an error counts once")
  card(); put("launches.csv", (start["launches.csv"]:sub(1, -2))); start["launches.csv"] = start["launches.csv"]:sub(1, -2)
  bootOk(); check(n() == 150, "a file edited on a computer, no newline at its end"); plane(2); run(); core.recordLaunch(133, "ft"); bootOk()
  check(n() == 151 and core.S.launches[150].h == 230 and not harmed(), "  loses nothing when a throw is added")

  -- 8. what the pilot is told
  card(); bootOk(); FAULT = on("a", "launches.csv"); core.recordLaunch(433, "ft"); run(5)
  local text, bad = core.status()
  check(text == "can't save throws - retrying" and bad, "a throw that can't be saved: the screen says so")
  FAULT = NONE; run(3); check(core.status() == nil and lines("launches.csv", ",433,") == 1, "  and stops once it is saved")
  FAULT = on("a", "config.csv"); core.S.cfg.window = 9; core.saveConfig(); run(5)
  check(core.status() == "can't save settings - retrying", "the same for a setting"); FAULT = NONE; run(3); check(core.status() == nil, "  and stops")

  -- a throw waiting for the plane it was flown with
  card(); boot(unreadable("launches.csv")); run(5); core.recordLaunch(441, "ft"); local at = now; plane(2); FAULT = NONE; run()
  text, bad = core.status()
  check(text == "throw not saved yet - go back to Bull Nose" and bad, "a throw waiting for the other plane: the screen says so")
  plane(1); run(); check(last() == 441 and core.S.launches[n()].ts == at and core.status() == nil, "  saved on the way back, with its own time")
  check(core.S.events[#core.S.events].type == "power" and core.S.launches[n()].grp > core.S.launches[n() - 1].grp, "  in a set after the power-up")
  -- a card that reads but won't be written: every plane still shows its throws
  card(); boot(function(o) return o == "a" or o == "w" end); run(); core.recordLaunch(442, "ft"); plane(2); run()
  check(n() == 150 and core.status() == "can't save throws - retrying", "card that can't be written: the other plane's throws are there")
  plane(1); run(); check(n() == 151 and last() == 442, "  and the unsaved one is still there on the way back")
  FAULT = NONE; run(5); bootOk(); check(n() == 151 and last() == 442, "  and saved once it can be")

  -- a throw's line cut two bytes short, then away and back while it still waits
  local twice = {}
  for cut = -4, 0 do
    card(); bootOk(); CUTAT = cut == 0 and 99 or cut; local once = true
    FAULT = function(o, p) if not p:find("launches", 1, true) then return false end
      if o == "write" and once then once = false; return true end
      return not once and (o == "a" or o == "write") end
    core.recordLaunch(445, "ft"); plane(2); run(5); plane(1); run()
    local shown = n(); FAULT = NONE; run(3); bootOk()
    if shown ~= 151 or n() ~= 151 or last() ~= 445 then twice[#twice + 1] = cut .. "/" .. shown .. "/" .. n() end
  end
  check(#twice == 0, "a cut-off throw, away to another plane and back: there once " .. table.concat(twice, " "))

  -- a revert's line ends in a set number: cut before it, it still has every comma
  local rev = {}
  for cut = -5, -1 do
    card(); bootOk(); CUTAT = cut
    core.beginRevert({ grp = core.sessionBaselineGrp(), ts = 1, toBaseline = true })
    local once = true
    FAULT = function(o, p) if not p:find("events", 1, true) then return false end
      if o == "write" and once then once = false; return true end
      return not once and (o == "a" or o == "write") end
    core.finishRevert(); run(3)
    plane(2); run(5); plane(1); run(); FAULT = NONE; run(3)
    local seen = 0
    for _, e in ipairs(core.S.events) do if e.type == "revert" then seen = seen + 1 end end
    bootOk()
    local again = 0
    for _, e in ipairs(core.S.events) do if e.type == "revert" then again = again + 1 end end
    if seen ~= 1 or again ~= 1 then rev[#rev + 1] = cut .. "/" .. seen .. "/" .. again end
  end
  check(#rev == 0, "a cut-off revert, away and back: there once " .. table.concat(rev, " "))
  -- the glider list read short without a word, and not to be written: no new glider
  if not withStat then
    card(); plane(2)
    boot(function(o, p) return p:find("gliders", 1, true) and (o == "short" or o == "a") end); run(8)
    core.recordLaunch(446, "ft"); FAULT = NONE; run(); bootOk()
    check(core.S.gid == "G2" and n() == 151 and last() == 446, "glider list read short: the throw is under the right glider")
  end

  -- a long list of settings is read in pieces
  card(); local long = {}
  for i = 1, 400 do long[i] = (i % 2 == 0 and "G1" or "G2") .. ",window," .. i .. "," end
  put("config.csv", table.concat(long, "\n") .. "\n", "ab"); start["config.csv"] = slurp("config.csv")
  boot(); local most = 0
  for _ = 1, 30 do now = now + 1; local c = 0; debug.sethook(function() c = c + 1 end, "", 1); core.wakeup(); debug.sethook(); most = math.max(most, c) end
  check(core.S.cfg.window == 400 and core.S.cfg.floor == 40 and most < 16000, "400 setting changes on file: read in pieces (" .. most .. ")")

  -- the size decides whether a line landed, not the calls
  if withStat then
    card(); bootOk(); local hide = 0
    CUTAT = 9; FAULT = function(o, p) return p:find("launches", 1, true) and (o == "stat" or o == "r" or o == "write") end
    core.recordLaunch(443, "ft"); FAULT = NONE; run(3); core.recordLaunch(444, "ft"); bootOk()
    check(n() == 152 and core.S.launches[151].h == 443 and last() == 444, "a line cut short while the size can't be asked is saved again")
    card(); boot(on("r", "none.tmp")); run(); os.stat = function(p) if FAULT("stat", p) then return nil end return stat(p) end
    CUTAT = 9; FAULT = function(o, p) return p:find("launches", 1, true) and (o == "stat" or o == "r" or o == "write") end
    core.recordLaunch(443, "ft"); FAULT = NONE; run(3); core.recordLaunch(444, "ft"); bootOk()
    check(n() == 152 and core.S.launches[151].h == 443 and last() == 444, "  the same where errors have no text")
    os.stat = stat
  end
  check(core.recordLaunch(0, "ft") == "low" and n() > 0, "a 0 ft reading is no throw")

  -- 9. fresh card, a second plane, sample throws, a renamed plane
  card(); for _, f in ipairs(FILES) do rremove("Files/" .. f); start[f] = "" end
  boot(); run(6)
  check(core.S.gid and n() == 10 and core.S.launches[1].seed and lines("gliders.csv", "") == 1, "a fresh install still starts within seconds, with samples")
  core.recordLaunch(101, "ft"); check(n() == 1 and #core.S.events <= 1, "  the first real throw clears them")
  bootOk(); check(n() == 1 and last() == 101, "  for good")
  card(); plane(3); bootOk()
  check(core.S.gid ~= "G1" and core.S.gid ~= "G2" and lines("gliders.csv", "") == 3 and not harmed(), "a new plane is added beside the others")
  plane(1); run(); check(n() == 150, "  and they keep theirs"); plane(3); run(); check(n() == 10 and core.status() == nil, "  and it keeps its samples")
  card(); SIM.name = "Bull Nose 2"; bootOk(); bootOk()
  check(core.S.gid == "G1" and n() == 150 and lines("gliders.csv", "") == 3 and lines("gliders.csv", "Bull Nose 2") == 1, "a renamed plane keeps its history")

  -- 10. a throw held on one plane stays with it; one waiting when MARK is pressed comes first
  card(); boot(unreadable("gliders.csv")); run(2); core.recordLaunch(140, "ft"); FAULT = NONE; plane(2); run()
  check(core.S.gid == "G2" and n() == 150 and #core.S.held == 1, "held throw is not given to the other plane")
  plane(1); run(); check(n() == 151, "  and is saved when its own plane is back")
  card(); boot(unreadable("launches.csv")); run(5); core.recordLaunch(141, "ft"); FAULT = NONE; now = now + 1; core.change()
  check(core.isArmed() and core.S.events[#core.S.events].grp > core.S.launches[n()].grp and last() == 141, "MARK right after the card is back: the waiting throw goes in the set before it")
  check(handles == 0, "no file handle left open (" .. handles .. ")")

  -- 11. random use with random faults, cuts and power-offs. Healthy again, the
  -- card must hold exactly what the app shows, and nothing old may be touched.
  local bad = {}
  for seed = 1, 150 do
    card(); math.randomseed(seed)
    local rate, off = 0, 0
    local function fault(o, p)
      if p:find("probe", 1, true) or p:find("none.tmp", 1, true) then return false end
      if o == "short" and not withStat then return false end          -- can't be noticed there
      CUTAT, SOFT = math.random(0, 60), math.random() < 0.5
      return math.random() < rate
    end
    for part = 1, 3 do
      boot(fault); rate = ({ 0.05, 0.3, 0.7 })[math.random(3)]
      for _ = 1, 50 do
        now = now + 1; core.wakeup()
        local k = math.random(26)
        if k <= 3 then core.recordLaunch(300 + math.random(99), "ft")
        elseif k <= 5 then core.undo()
        elseif k <= 7 then core.change()
        elseif k == 8 then core.S.cfg.window = math.random(3, 99); core.saveConfig()
        elseif k == 9 then plane(math.random(2))
        elseif k == 10 and math.random(5) == 1 then core.erase() end
      end
      if math.random(2) == 1 then rate = 0; run() end                 -- a healthy end, or the power goes
    end
    rate = 0; run()
    local want, gid, win = log(), core.S.gid, core.S.cfg.window
    bootOk()
    local why = harmed() or log() ~= want and "log differs" or core.S.gid ~= gid and "glider" or core.S.cfg.window ~= win and "setting"
       or #core.S.held > 0 and "held" or core.status()
    if why then bad[#bad + 1] = seed .. " " .. why end
  end
  check(#bad == 0, "150 random runs with failing calls and power-offs: the card holds what the screen shows (" .. table.concat(bad, ", "):sub(1, 300) .. ")")
end

-- ---------------------------------------------------------------- every single call

-- One session: power-up, throws, undo, MARK and its removal, a setting, a plane
-- change and back. FAULT sees every file call, so call number n can be made to
-- fail, or be the last before the power goes.
SIZE = 25                                    -- the sweeps restart hundreds of times
local function session()
  boot(FAULT); run(9)
  core.recordLaunch(301, "ft"); run(2)
  core.recordLaunch(399, "ft"); run(1)
  for _ = 1, 40 do if core.undo() ~= false then break end run(1) end
  run(1); core.recordLaunch(302, "ft"); run(2)
  core.change(); run(1); core.recordLaunch(303, "ft"); run(1)
  core.S.cfg.window = 33; core.saveConfig(); run(3)
  plane(2); run(9); plane(1); run(9)
  core.recordLaunch(304, "ft"); run(1); core.recordLaunch(305, "ft"); run(3)
end
-- after a healthy restart: the old throws, then the new ones, nothing else
local function intact(all, noCfg)
  plane(1); bootOk()
  if core.S.gid ~= "G1" then return "glider " .. tostring(core.S.gid) end
  local why, h = harmed(), {}
  if why then return why end
  for i, r in ipairs(core.S.launches) do
    if i <= SIZE then if r.h ~= 80 + i then return "old throw " .. i end else h[#h + 1] = r.h end
  end
  local new = table.concat(h, " ")
  if n() < SIZE then return "only " .. n() .. " throws" end
  if all then
    if new ~= "301 302 303 304 305" then return "new throws: " .. new end
    if not noCfg and core.S.cfg.window ~= 33 or core.S.cfg.floor ~= 40 then return "settings" end
  else
    local ok = false                          -- as far as it got
    for _, t in ipairs({ "", "301", "301 399", "301 302", "301 302 303", "301 302 303 304", "301 302 303 304 305" }) do ok = ok or t == new end
    if not ok then return "new throws: " .. new end
  end
end
for _, withStat in ipairs({ true, false }) do
  os.stat = withStat and stat or nil
  print("\n-- one fault at every file call, and power-off at every file call, " .. (withStat and "with" or "without") .. " os.stat")
  local calls = 0
  local function real(o) return withStat or o ~= "short" end
  card(); FAULT = function(o) if real(o) then calls = calls + 1 end return false end
  session(); local why = intact(true)
  check(not why, "healthy session keeps everything (" .. calls .. " file calls) " .. tostring(why or ""))
  for _, width in ipairs({ 1, 2, 3, 8, 40 }) do
    local bad = {}
    for at = 1, calls do
      card(); local k = 0; CUTAT = at % 50
      FAULT = function(o) if not real(o) then return false end k = k + 1 return k >= at and k < at + width end
      local ok, e = pcall(session); run(50)
      local why = not ok and "error " .. tostring(e) or intact(true, width == 40)      -- a setting may go with half a minute of no card at all
      if why then bad[#bad + 1] = at .. ": " .. why end
    end
    check(#bad == 0, string.format("%d failed call(s) in a row, anywhere, cost nothing (%d) %s", width, #bad, table.concat(bad, "; "):sub(1, 400)))
  end
  local bad = {}
  for at = 1, calls do
    card(); local k = 0; CUTAT = at % 50
    FAULT = function(o) if not real(o) then return false end k = k + 1 if k > at then error("power off") end return k == at end
    pcall(session)
    local why = intact(false)
    if why then bad[#bad + 1] = at .. ": " .. why end
  end
  check(#bad == 0, string.format("power off at any file call keeps every saved throw (%d) %s", #bad, table.concat(bad, "; "):sub(1, 400)))
end

print(string.format("\nstorage: %d ok, %d failed", passes, fails))
for _, f in ipairs(FILES) do rremove("Files/" .. f) end
return fails == 0
