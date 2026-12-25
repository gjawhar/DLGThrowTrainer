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
local realRemove = os.remove
os.remove = function(p) if FAULT("remove", p) then return nil end return realRemove(p) end
local RENAME = function(a, b)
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

os.rename = RENAME

-- ---------------------------------------------------------------- card

local SIZE = 150                              -- saved throws per glider
local FILES = { "gliders.csv", "launches.csv", "events.csv", "config.csv", "diag.csv" }
local function card()
  FAULT = function() return false end; handles = 0
  for _, f in ipairs(FILES) do rremove("Files/" .. f); rremove("Files/" .. (f:gsub("csv", "tmp"))) end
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
end
local function rows(f, gid)                 -- the file's rows for a glider (nil = all), as one string
  local out = {}
  for l in (slurp(f) or ""):gmatch("[^\n]+") do
    if l:sub(1, 1) == "#" then            -- a comment, "# end"
    elseif not gid or l:find("," .. gid .. ",", 1, true) or l:find("^" .. gid .. ",") then out[#out + 1] = l end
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
  -- (without os.stat it can't be told from a missing file: "loading")
  check(text == (withStat and "can't read saved throws - retrying" or "loading throw log") and (bad or not withStat), "and the screen says so")
  check(core.recordLaunch(130, "ft") == "held" and (not withStat or core.status():find("(1 throw waiting)", 1, true)), "a throw meanwhile waits")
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
  card(); local whole = slurp("launches.csv"); rremove("Files/launches.csv"); put("launches.tmp", whole .. "# end\n"); bootOk()
  check(#core.S.launches == 150 and rows("launches.csv") .. "\n" == whole, "a finished .tmp with the old file gone is put back")

  -- 8. a throw whose own save failed: undo must not take an older one
  card(); bootOk(); FAULT = on("a", "launches.csv"); core.recordLaunch(133, "ft"); FAULT = function() return false end
  core.undo()
  check(count("launches.csv", "G1") == 150 and #core.S.launches == 150, "undo of a throw that never reached the card removes no other")

  -- 9. fresh card, and a second plane
  card(); for _, f in ipairs(FILES) do rremove("Files/" .. f) end
  boot(); run(5)
  check(core.S.gid and #core.S.launches == 10 and core.S.launches[1].seed, "a fresh install still starts within seconds, with samples")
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

-- ---------------------------------------------------------------- the tester's cases (2026-12-25)

os.stat = stat
print("\n-- cases found by the separate tester")
do
  -- the folder check failing at power-up is not "no folder"
  card(); boot(on("w", "probe", 9)); run(1)
  check(core.S.gid == nil and core.loading(), "Files/ not writable for a moment: wait, not a new glider")
  core.recordLaunch(130, "ft"); FAULT = function() return false end; run()
  check(core.S.gid == "G1" and count("launches.csv", "G1") == 151 and core.S.ioError == nil, "  then the glider, and the throw saved " .. tostring(core.S.gid) .. count("launches.csv", "G1") .. tostring(core.S.ioError))
  -- every file out of sight at power-up is not "a fresh card"
  card(); boot(function(o, p) return (o == "stat" or o == "r") and not p:find("probe") end); run(1)
  FAULT = function() return false end; run()
  check(core.S.gid == "G1" and count("gliders.csv") == 2, "all files unseen at power-up: no new glider")
  -- a throw whose save fails is saved later, and says so until then
  card(); bootOk(); FAULT = on("a", "launches.csv"); core.recordLaunch(133, "ft"); run(5)
  check(core.S.ioError == "append launches", "a throw that can't be saved keeps the storage warning up")
  FAULT = function() return false end; run(3)
  check(count("launches.csv", "G1") == 151 and core.S.ioError == nil, "  and is saved once the card works")
  -- a card that is full: write answers nil and a text, half the row lands
  card(); bootOk(); local ro = io.open; local full = true
  io.open = function(p, m)
    local h = ro(p, m)
    if not h or not (m == "a" or m == "w") then return h end
    return { read = h.read, close = h.close, write = function(f, t)
      if full then h.write(f, t:sub(1, 9)) return nil, "no space" end
      return h.write(f, t) end }
  end
  os.stat = nil; local whole = slurp("launches.csv")
  core.recordLaunch(134, "ft"); core.undo(); core.erase()
  check(slurp("launches.csv"):sub(1, #whole) == whole, "full card: undo and erase leave the file alone")
  full = false; run(3); io.open = ro; os.stat = stat; bootOk()
  check(core.S.launches[#core.S.launches].h == 134 and count("events.csv", "G2") == 5, "  and the throw is saved when there is room")
  -- the last line cut short by a power-off
  card(); local h = ropen("Files/launches.csv", "ab"); h:write("1790000008,G1"); h:close(); bootOk()
  core.recordLaunch(135, "ft"); bootOk()
  check(core.S.launches[#core.S.launches].h == 135, "a row after a cut-off line is not glued to it")
  -- an error in the trouble log costs nothing
  card(); boot(on("r", "launches.csv")); run(4)
  for i = 1, 3 do core.recordLaunch(140 + i, "ft") end
  FAULT = function(o, p) if p:find("diag", 1, true) then error("diag") end return false end; run()
  check(#core.S.launches == 153 and not core.logUnread(), "diag.csv failing: waiting throws all recorded, warning gone")
  FAULT = function() return false end; bootOk(); check(#core.S.launches == 153, "  and saved")
  -- clearing samples never takes a real throw
  card(); bootOk(); core.S.launches = {}; core.touch(); core.seedDemo(); core.recordLaunch(150, "ft")
  check(count("launches.csv", "G1") == 151 and not slurp("launches.csv"):find(",ok,1\n"), "clearing samples keeps real throws")
  -- erase: both files or neither
  card(); bootOk(); local l, e = slurp("launches.csv"), slurp("events.csv")
  FAULT = on("w", "events"); core.erase(); FAULT = function() return false end; bootOk()
  check(slurp("launches.csv") == l and rows("events.csv", "G2") ~= "" and count("launches.csv", "G1") == 150, "erase with one file unwritable takes neither")
  -- settings: too low for the default minimum, fine for this plane's own
  card(); put("config.csv", "G1,floor,10\n"); boot(on("r", "config.csv")); run(8)
  check(core.recordLaunch(20, "ft") == "held", "settings unreadable: a low throw waits for this plane's minimum")
  FAULT = function() return false end; run(); check(count("launches.csv", "G1") == 151, "  and is recorded")
  card(); bootOk(); FAULT = on("w", "config"); core.S.cfg.window = 44; core.saveConfig()
  SIM.id, SIM.name = 2, "Whip Tail"; run(3); core.S.cfg.window = 55; core.saveConfig(); FAULT = function() return false end; run(5)
  check(slurp("config.csv"):find("G1,window,44", 1, true) and slurp("config.csv"):find("G2,window,55", 1, true), "settings of two planes, both saved late")
end

-- ---------------------------------------------------------------- every single call

-- One session: power-up, throws, undo, MARK and its removal, a setting, a plane
-- change and back, erase of the other plane's log. FAULT sees every file call,
-- so call number n can be made to fail, or be the last before the power goes.
os.stat = stat
print("\n-- one fault at every file call, and power-off at every file call")
SIZE = 25                                    -- the sweeps restart hundreds of times
local THROWS = { 301, 302, 303, 304, 305 }
local function session()
  boot(FAULT); run(9)
  core.recordLaunch(301, "ft"); run(2)
  core.recordLaunch(399, "ft"); run(1)
  for _ = 1, 4 do if core.undo() ~= false then break end run(1) end
  run(1); core.recordLaunch(302, "ft"); run(2)
  core.change(); run(1); core.recordLaunch(303, "ft"); run(1)
  core.S.cfg.window = 33; core.saveConfig(); run(2)
  SIM.id, SIM.name = 2, "Whip Tail"; run(9)
  SIM.id, SIM.name = 1, "Bull Nose"; run(9)
  core.recordLaunch(304, "ft"); run(1); core.recordLaunch(305, "ft"); run(3)
end
local function heights(gid)
  local h = {}
  for l in rows("launches.csv", gid):gmatch("[^\n]+") do
    local f = {}; for x in (l .. ","):gmatch("([^,]*),") do f[#f + 1] = x end
    h[#h + 1] = f[3]
  end
  return table.concat(h, " ")
end
-- what must be true after a healthy restart; new = the session's throws too
local function intact(new)
  SIM.id, SIM.name = 1, "Bull Nose"
  FAULT = function() return false end
  bootOk()
  local old = {}; for i = 1, SIZE do old[i] = 80 + i end
  local h1, want = heights("G1"), table.concat(old, " ")
  local why
  if core.S.gid ~= "G1" or #core.S.launches < SIZE then why = "G1 not loaded: " .. tostring(core.S.gid) .. " " .. #core.S.launches
  elseif h1:sub(1, #want) ~= want then why = "G1's saved throws changed"
  elseif heights("G2") ~= want then why = "G2's throws changed"
  elseif count("gliders.csv") ~= 2 then why = "gliders " .. slurp("gliders.csv")
  elseif not slurp("config.csv"):find("G1,floor,40", 1, true) or not slurp("config.csv"):find("G2,rxSensor,AN1", 1, true) then why = "settings " .. slurp("config.csv")
  elseif count("events.csv", "G2") ~= 5 + (new and 0 or 0) then why = "G2's marks"
  elseif new then
    for _, t in ipairs(THROWS) do if not h1:find(" " .. t, 1, true) then why = "throw " .. t .. " lost" end end
    if not slurp("config.csv"):find("G1,window,33", 1, true) then why = "setting lost" end
  end
  return why
end
for _, mode in ipairs({ "normal", "no rename", "rename refuses" }) do
  local calls = 0
  local function setup()
    os.rename = RENAME
    card()
    if mode == "no rename" then os.rename = nil elseif mode == "rename refuses" then os.rename = function() return nil end end
  end
  setup(); FAULT = function() calls = calls + 1 return false end
  session()
  check(intact(true) == nil, mode .. ": healthy session keeps everything (" .. calls .. " file calls) " .. tostring(intact(true) or ""))
  for _, width in ipairs({ 1, 2, 3 }) do
    local bad = {}
    for at = 1, calls do
      setup(); local n = 0
      FAULT = function() n = n + 1 return n >= at and n < at + width end
      local ok, e = pcall(session)
      local why = ok and intact(true) or not ok and "error " .. tostring(e)
      if why then bad[#bad + 1] = at .. ": " .. why end
    end
    check(#bad == 0, string.format("%s: %d failed call(s) in a row, anywhere, cost nothing (%d) %s", mode, width, #bad, table.concat(bad, "; "):sub(1, 400)))
  end
  local bad = {}
  for at = 1, calls do
    setup(); local n = 0
    FAULT = function() n = n + 1 if n >= at then error("power off") end return false end
    pcall(session)
    local why = intact(false)
    if why then bad[#bad + 1] = at .. ": " .. why end
  end
  check(#bad == 0, string.format("%s: power off at any file call keeps every saved throw (%d) %s", mode, #bad, table.concat(bad, "; "):sub(1, 400)))
end
os.rename = RENAME

print(string.format("\nstorage: %d ok, %d failed", passes, fails))
for _, f in ipairs(FILES) do rremove("Files/" .. f) end
return fails == 0
