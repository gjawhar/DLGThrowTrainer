-- Nice Flight! mode: a file that can't be read or written at the wrong moment
-- must never cost a saved flight, a badge or a setting. Runs nf_core.lua on the
-- pretend card of env.lua (storage.py loads that first). Returns true when
-- everything passed.

local fails, passes = 0, 0
local function check(ok, msg)
  if ok then passes = passes + 1; print("  ok   " .. msg) else fails = fails + 1; print("  FAIL " .. msg) end
end
local HOSTSTUB = { VERSION = "1.0.0", dir = "/scripts/DLGCoach/Files/", errSays = true, files = assert(loadfile("files.lua"))() }
function HOSTSTUB.units() return "ft" end
function HOSTSTUB.sensorUnit() end
function HOSTSTUB.theme() return 2 end
function HOSTSTUB.faultOf() end
function HOSTSTUB.shows() return true end

local OLD = 40
local F0, B0
local function card()
  FS.files, FS.fault, FS.off, FS.dieAfter, FS.handles = {}, nil, false, nil, 0
  SIM = freshSim()
  local f = {}
  for i = 1, OLD do
    f[i] = string.format("%d,%s,ft,%d,%d,200,20,2,90,%d,0:0|11:170|140:0,,", T0 - 90000 + i * 200, i % 2 == 0 and "Bull Nose" or "Whip Tail", 90 + i, 150 + i, i % 3 == 0 and 1 or 0)
  end
  F0 = table.concat(f, "\n") .. "\n"
  B0 = "ft,peak,first,400,506,1789000000,Bull Nose,,\nft,rech,rec,506,506,1789000000,Bull Nose,,\n"
  put("nf_flights.csv", F0); put("nf_badges.csv", B0)
  put("nf_config.csv", "*,units,ft\n*,niceHeight,350\nWhip Tail,rxSensor,ADC2\n")
end
local c
local function run(n)
  for _ = 1, n do NOW = NOW + 1; for _ = 1, 3 do local ok, e = pcall(c.wakeup); if not ok and not FS.off then error(e, 0) end end end
end
local function boot() c = assert(loadfile("nf_core.lua"))(HOSTSTUB); pcall(c.init); run(9) end
local function flight(max)
  SIM.fm = 2; SIM.alt = 0; run(1); SIM.fm = 3; SIM.alt = 90; run(1); SIM.fm = 0; run(4)
  SIM.alt = max; run(5); SIM.alt = 0; SIM.fm = 4; run(3); SIM.fm = 0; run(1)
end
local function body(name) return data(name) or "" end
local function healthy() FS.fault, FS.off, FS.dieAfter = nil, false, nil end

-- What must be true after a healthy restart; new = the session's own flights too.
local FLIGHTS = { 512, 330, 730 }
local function intact(new)
  healthy(); SIM = freshSim(); boot(); run(20)
  local f, b, cfg = body("nf_flights.csv"), body("nf_badges.csv"), body("nf_config.csv")
  if f:sub(1, #F0) ~= F0 then return "saved flights changed" end
  if b:sub(1, #B0) ~= B0 then return "saved badges changed" end
  f, b = counted(f), counted(b)
  if not cfg:find("Whip Tail,rxSensor,ADC2", 1, true) then return "the other plane's RX source" end
  if not cfg:find("niceHeight,") or c.S.cfg.niceHeight ~= (new and 320 or c.S.cfg.niceHeight) then return "settings " .. tostring(c.S.cfg.niceHeight) end
  if c.S.cfg.niceHeight ~= 350 and c.S.cfg.niceHeight ~= 320 then return "nice height " .. c.S.cfg.niceHeight end
  for l in f:gmatch("[^\n]+") do
    local _, n = l:gsub(",", "")
    if n ~= 12 and new and l:sub(-5) ~= "#torn" then return "broken row " .. l end
  end
  if new then
    for _, h in ipairs(FLIGHTS) do
      local _, n = f:gsub("," .. h .. ",%d+,", "")
      if n ~= 1 then return "flight " .. h .. " saved " .. n .. " times" end
    end
    local _, first = b:gsub("peak,first,400,", "")
    if first ~= 1 then return "Peak 400 awarded again" end
    if not b:find("peak,first,600,730", 1, true) then return "Peak 600 missing" end
  end
  local n = 0
  for _, p in ipairs(c.S.acc.order) do n = n + p.throws end
  if n < OLD or new and n ~= OLD + 3 then return n .. " flights loaded" end
  if FS.handles ~= 0 then return FS.handles .. " files left open" end
end
local function session()
  boot(); flight(512)
  c.S.cfg.niceHeight = 320; c.saveConfig(); run(2)
  SIM.name = "Whip Tail"; run(4); flight(330)
  SIM.name = "Bull Nose"; run(3); flight(730); run(4)
end

print("\n-- single cases")
card(); FS.fault = function(p, m) if p:find("nf_flights") and (m == "r" or m == "read") then return m == "r" and "open" or "read" end end
boot(); flight(512); run(3)
check(c.S.held[1] and c.status() == "can't read saved flights - retrying (1 flight waiting)", "flights unreadable: the flight waits: " .. tostring(c.status()))
check(c.erase() == false and body("nf_flights.csv") == F0, "erase is refused meanwhile")
healthy(); run(8)
check(#c.S.held == 0 and lines(data("nf_flights.csv")) == OLD + 1, "and is saved when they read again")
card(); boot(); FS.fault = function(p, m) if p:find("nf_flights") and (m == "a" or m == "writing") then return m == "a" and "open" or "write" end end
flight(512); run(3)
check(select(2, c.status()) and lines(data("nf_flights.csv")) == OLD, "a flight that can't be saved says so: " .. tostring(c.status()))
healthy(); run(3)
check(lines(data("nf_flights.csv")) == OLD + 1 and not select(2, c.status()), "and is saved later")
card(); boot(); c.erase(); run(8)
check(#c.S.acc.order == 0 and next(c.S.B.perModel) == nil and data("nf_flights.csv") == F0 .. "#erase,,,\n", "erase: nothing left to see, by adding a line")
boot(); run(8); check(#c.S.acc.order == 0 and #c.history() == 0 and next(c.S.B.perModel) == nil, "still erased after a restart")
card(); FS.files = {}; boot(); check(not c.loading(), "a fresh card is ready within seconds")
c.seedDemo(); run(8); check(#c.history() == 3, "samples show")
flight(200); run(8)
check(#c.S.acc.order == 1 and c.S.acc.order[1].throws == 1 and c.S.B.perModel["Whip Tail"] == nil, "the first real flight clears them")
boot(); run(8); check(#c.S.acc.order == 1 and c.S.acc.order[1].throws == 1 and #c.history() == 0 and c.S.B.perModel["Whip Tail"] == nil and not c.S.hasSeed, "for good")
card(); boot(); c.seedDemo(); run(5)
FS.fault = function(p, m) if p:find("nf_badges") and m == "r" then return "open" end end
flight(200); run(5); healthy(); run(5)
check(body("nf_flights.csv"):sub(1, #F0) == F0, "samples that can't be cleared cost no real flight")

local function count() local n = 0; for _, p in ipairs(c.S.acc.order) do n = n + p.throws end return n end
card(); FS.fault = function(_, m) if m == "a" or m == "w" or m == "writing" then return m == "writing" and "write" or "open" end end
boot(); flight(512); c.S.cfg.niceHeight = 320; c.saveConfig(); run(3); SIM.name = "Whip Tail"; run(6)
check(count() == OLD + 1 and c.S.cfg.niceHeight == 320 and c.S.cfg.rxSensor == "ADC2" and c.status() == "can't save flights - retrying", "a card that reads but can't be written: everything shows, and the new flight")
c.S.cfg.climb = 77; c.saveConfig(); c.S.reloadFlights = true; run(8)
check(count() == OLD + 1 and c.S.B.perModel["Bull Nose"], "  also when the log is read again")
healthy(); run(6); check(lines(data("nf_flights.csv")) == OLD + 1 and data("nf_config.csv"):find("climb,77"), "  and all is saved once it can be")
SIM.name = "Bull Nose"; boot(); run(8); check(count() == OLD + 1 and c.S.cfg.niceHeight == 320 and c.S.cfg.climb == 77, "  for good")
card(); local long = {}
for i = 1, 400 do long[i] = "*,niceHeight," .. (300 + i) end
put("nf_config.csv", data("nf_config.csv") .. table.concat(long, "\n") .. "\n"); boot(); run(6)
check(count() == OLD and c.S.cfg.niceHeight == 700 and not c.S.cfgPending, "400 setting changes on file are read in pieces")
SIM.name = "Whip Tail"; c.wakeup(); check(c.S.cfg.niceHeight == 700 and c.S.cfg.rxSensor ~= "ADC2", "  another plane keeps the pilot's heights meanwhile")
c.S.cfg.stale = 7; c.saveConfig(); run(6)
check(c.S.cfg.rxSensor == "ADC2" and c.S.cfg.stale == 7 and data("nf_config.csv"):find("stale,7"), "  gets its own sensor, and a change made meanwhile is kept")
card(); put("nf_config.csv", "*,niceHeight,90\n*,units,m\n*,niceHeight,120\n*,units,ft\n*,climb,60\n"); boot(); run(4)
check(c.S.cfg.niceHeight == 300 and c.S.cfg.climb == 60, "heights typed in metres don't count in feet: " .. c.S.cfg.niceHeight)
card(); boot(); FS.fault = function(p, m) if p:find("nf_flights") and m == "a" then return "open" end end
flight(512); NOW = NOW - 5000; healthy(); run(4)
check(lines(data("nf_flights.csv")) == OLD + 1, "the clock set back doesn't stop a waiting flight from being saved")

print("\n-- one fault at every file call, and power-off at every file call")
for _, mode in ipairs({ "normal", "no rename", "no stat" }) do
  local rename = os.rename
  if mode == "no rename" then os.rename = nil end
  FS.stat = mode ~= "no stat"
  local calls = 0
  card(); FS.fault = function(p) if not p:find("diag") then calls = calls + 1 end end
  session()
  local why = intact(true)
  check(not why, mode .. ": healthy session (" .. calls .. " file calls) " .. tostring(why or ""))
  local kinds = { r = "open", a = "open", w = "write", read = "read", writing = "write", stat = "stat", rename = "rename" }
  for _, width in ipairs({ 1, 2, 3 }) do
    local bad = {}
    for at = 1, calls do
      card(); local n = 0
      FS.fault = function(p, m)
        if p:find("diag") then return end
        n = n + 1
        if n >= at and n < at + width then return kinds[m] end
      end
      local ok, e = pcall(session)
      local w = ok and intact(true) or not ok and "error " .. tostring(e)
      if w then bad[#bad + 1] = at .. ": " .. w end
    end
    check(#bad == 0, string.format("%s: %d failed call(s) in a row anywhere cost nothing (%d) %s", mode, width, #bad, table.concat(bad, "; "):sub(1, 500)))
  end
  local bad = {}
  for at = 1, calls do
    card(); local n = 0
    FS.fault = function(p) if not p:find("diag") then n = n + 1; if n >= at then FS.off = true; error("POWER OFF", 0) end end end
    pcall(session)
    local w = intact(false)
    if w then bad[#bad + 1] = at .. ": " .. w end
  end
  check(#bad == 0, string.format("%s: power off at any file call keeps every saved flight (%d) %s", mode, #bad, table.concat(bad, "; "):sub(1, 500)))
  os.rename = rename
end
FS.stat = true
print(string.format("\nstorage: %d ok, %d failed", passes, fails))
return fails == 0
