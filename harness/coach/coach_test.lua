-- DLG Coach on the pretend radio (env.lua): the parts that belong to neither
-- mode. Each scenario starts with an empty card unless it fills it.

local passed, failed = 0, 0
local function check(ok, what)
  if ok then passed = passed + 1 else failed = failed + 1; print("  FAIL " .. what) end
end
local function scenario(name, fn)
  SIM, EXTRA = freshSim(), {}
  FS.files, FS.fault, FS.off, FS.dieAfter = {}, nil, false, nil
  W, H, NOW = 800, 480, T0
  FORM.dialog = nil; form.clear()
  CNT.load = {}
  local ok, err = pcall(fn)
  if not ok then failed = failed + 1; print("  FAIL " .. name .. " stopped: " .. tostring(err)) end
end
local ASK = "What should this screen show today?"
local function asking() paint() return saw(ASK) ~= nil end
local function boot(tapMode)
  powerOn()
  local ok = settle()
  if tapMode then press(tapMode == "tt" and 1 or 3) settle() end
  return ok
end
local function loadedNow(f) for _, l in ipairs(CNT.load) do if l == f then return true end end return false end
local function hostUp(n) return upv(HOST.wakeup, n) end
local DAY = 86400

-- ---------------------------------------------------------------- start-up

scenario("power-up loads nothing", function()
  WIDGET = nil
  assert(loadfile("/scripts/DLGCoach/main.lua"))().init()
  check(#CNT.load == 1, "main.lua registers without loading a module")
  check(#WIDGET.key <= 7 and WIDGET.name == "DLG Coach" and not WIDGET.configure, "registered as DLG Coach, no configure page")
  local w = WIDGET.create()
  check(#CNT.load == 2 and loadedNow("host.lua"), "create loads host.lua only")
  local most = 0
  for _ = 1, 200 do
    local n = #CNT.load
    NOW = NOW + 0.1 // 1
    WIDGET.wakeup(w)
    most = math.max(most, #CNT.load - n)
    if _ % 10 == 0 then NOW = NOW + 1 end
  end
  check(most <= 2, "at most a screen and the question load in one wakeup (" .. most .. ")")
  check(not loadedNow("nf_screen.lua") and not loadedNow("nf_draw.lua"), "the other mode's screens are not loaded")
  check(WIDGET.wakeup(nil) == nil and WIDGET.event(nil, 0, 1) == false, "a nil widget is survived")
end)

scenario("module missing", function()
  local bad = "tt_screen.lua"
  FS.fault = function(p, m) if m == "load" and p:find(bad, 1, true) then return "load" end end
  powerOn(); tick(10); paint()
  check(saw("can't load"), "a module that can't load says so on screen")
  launch(120); land()
  check((data("tt_launches.csv") or ""):find(",120,"), "and throws are still recorded")
  FS.fault = nil
  tick(5); settle(); paint()
  check(not saw("can't load") and hostUp("stage") == "ready", "it recovers without a restart")
end)

scenario("host missing", function()
  local keep = CODE["/scripts/DLGCoach/host.lua"]
  CODE["/scripts/DLGCoach/host.lua"] = "return { KEY = 'other' }"
  assert(loadfile("/scripts/DLGCoach/main.lua"))().init()
  R = WIDGET; WG = R.create(); paint()
  check(saw("failed to load"), "another app's file is refused, and the screen says so")
  CODE["/scripts/DLGCoach/host.lua"] = keep
  NOW = NOW + 6
  R.wakeup(WG)
  HOST = upv(upv(R.create, "loadHost"), "host")
  check(settle(), "a later wakeup loads it")
end)

-- ---------------------------------------------------------------- the question

scenario("first ever use", function()
  boot()
  check(asking() and saw("Throw Trainer") and saw("Nice Flight!"), "asks on the first day")
  check(not saw("LAST TIME"), "nothing says LAST TIME yet")
  press(3); settle(); paint()
  check(HOST.mode() == "nf" and not asking(), "FS3 picks Nice Flight!")
  check(data("coach.csv"):find("mode,nf") and data("coach.csv"):find("day,"), "and it is saved")
  boot()
  check(not asking() and HOST.mode() == "nf", "not asked again that day")
  NOW = NOW + DAY
  boot()
  check(asking(), "asked again the next day")
  local last = saw("LAST TIME")
  check(last and last.x > 400, "LAST TIME sits on Nice Flight!")
  key(KEY_ENTER_BREAK); settle()
  check(HOST.mode() == "nf" and not asking(), "ENTER keeps the last one")
end)

scenario("all ways to pick", function()
  local function day() NOW = NOW + DAY; boot(); assert(asking(), "not asking") end
  boot("tt")
  day(); key(KEY_ROTARY_RIGHT); paint(); key(KEY_ENTER_BREAK); settle()
  check(HOST.mode() == "nf", "wheel then ENTER")
  day(); press(1); settle(); check(HOST.mode() == "tt", "FS1")
  day(); press(2); press(4); check(asking(), "FS2 and FS4 do nothing")
  tap(600, 250); settle(); check(HOST.mode() == "nf", "tap on the right tile")
  day(); tap(100, 250); settle(); check(HOST.mode() == "tt", "tap on the left tile")
  day(); tap(500, 10); settle(); check(HOST.mode() == "nf", "tap on the FS3 key")
  day(); R.event(WG, EVT_TOUCH, TOUCH_START, 100, 250)
  check(asking(), "a finger down alone picks nothing")
  check(R.event(WG, EVT_KEY, KEY_RTN_FIRST, 0, 0) == false, "Return is left to the radio")
end)

scenario("FS works without focus, not when hidden", function()
  boot()
  SIM.focus = false
  NOW = NOW + 5
  -- hidden: no paint for five seconds
  local realPaint = R.paint
  R = setmetatable({ paint = function() end }, { __index = R })
  tick(3); SIM.fs[3] = 100; tick(1); SIM.fs[3] = -100; tick(2)
  R = getmetatable(R).__index
  check(upv(HOST.wakeup, "asking") == true and HOST.mode() == "tt", "FS3 on a hidden page is ignored")
  paint(); press(3); settle()
  check(HOST.mode() == "nf", "FS3 acts on a visible page without focus")
end)

scenario("launch without picking", function()
  boot("nf")
  NOW = NOW + DAY
  boot()
  check(asking(), "asked")
  launch(110); paint()
  check(not saw(ASK) and HOST.mode() == "nf", "never asked in the air; the last mode opens")
  tick(30); land(); settle()
  check(not asking() and data("coach.csv"):find("day," .. os.date("%Y%m%d", NOW)), "and stays for the day")
  check(lines(data("nf_flights.csv")) == 1 and (data("tt_launches.csv")):find(",110,"), "flight and throw both recorded")
end)

scenario("a bench press of the launch button", function()
  boot()
  SIM.mom, SIM.fm = 100, 2; tick(1); paint()
  check(not saw(ASK), "the question steps aside while the button is held")
  SIM.mom, SIM.fm = -100, 0; tick(8)
  check(asking(), "and comes back when nothing flew")
  check(not data("nf_flights.csv") or lines(data("nf_flights.csv")) == 0, "nothing logged")
end)

scenario("launch while the logs still load", function()
  local t = {}
  for i = 1, 1000 do t[i] = (T0 - DAY + i) .. ",G1,100,ft,1,ok," end
  put("tt_gliders.csv", "G1,0|1,Bull Nose\n"); put("tt_launches.csv", table.concat(t, "\n") .. "\n")
  put("imported.csv", "x\n"); put("coach.csv", "mode,tt\nunits,ft\n")
  powerOn()
  for _ = 1, 8 do R.wakeup(WG) end
  check(core("tt") and core("tt").loading(), "still loading")
  launch(123); tick(20); land(); settle()
  check(lines(data("tt_launches.csv")) == 1001 and lines(data("nf_flights.csv")) == 1, "throw and flight kept (" .. lines(data("tt_launches.csv")) .. ")")
  check(#core("tt").S.launches == 1001, "all 1,001 in memory")
end)

scenario("small and odd slots", function()
  for _, sz in ipairs({ { 800, 480 }, { 784, 294 }, { 640, 360 }, { 480, 320 }, { 480, 272 } }) do
    FS.files = {}; W, H = sz[1], sz[2]
    boot()
    check(asking(), "question shows at " .. W .. "x" .. H)
    for _, d in ipairs(DRAWN) do
      if d.x < 0 or d.y < 0 or d.x + d.w > W + 1 or d.y + d.h > H + 1 then
        check(false, W .. "x" .. H .. " outside the screen: " .. d.t)
      end
    end
    for i, a in ipairs(DRAWN) do for j = i + 1, #DRAWN do local b = DRAWN[j]
      if a.x < b.x + b.w and b.x < a.x + a.w and a.y + 3 < b.y + b.h and b.y + 3 < a.y + a.h then
        check(false, W .. "x" .. H .. " overlap: " .. a.t .. " / " .. b.t)
      end
    end end
  end
  FS.files = {}; W, H = 200, 100
  boot()
  check(not asking() and #DRAWN > 0, "a small slot never asks")
end)

-- ---------------------------------------------------------------- switching

scenario("switch in settings", function()
  boot("tt")
  press(4)
  check(FORM.open and FORM.rows[1].text == "Switch to Nice Flight!" and FORM.rows[1].label == "Mode: Throw Trainer",
    "CFG opens settings with the switch first")
  CNT.load = {}
  FORM.rows[1].press(); settle(); paint()
  check(HOST.mode() == "nf" and not FORM.open, "pressing it closes the page and opens Nice Flight!")
  check(loadedNow("nf_screen.lua") and #CNT.load == 2, "loading its two files only")
  check(saw("NICE FLIGHTS TODAY"), "its main screen shows")
  check(data("coach.csv"):find("mode,nf"), "saved")
  press(4); FORM.rows[1].press(); settle(); paint()
  check(HOST.mode() == "tt" and saw("MARK"), "and back")
  local before = mem()
  for _ = 1, 10 do press(4); FORM.rows[1].press(); settle() end
  local grown = mem() - before
  check(grown < 25, string.format("ten switches keep no old screens in memory (%.0f KB)", grown))
end)

scenario("switch asked for in the air", function()
  boot("tt")
  launch(120); tick(3)
  press(4); CNT.load = {}
  check(FORM.open, "settings open in the air")
  FORM.rows[1].press(); tick(3); paint()
  check(HOST.mode() == "tt" and #CNT.load == 0, "nothing loads in flight")
  check(saw("opens after you land"), "the screen says when: " .. screenText():sub(-90))
  land(); settle()
  check(HOST.mode() == "nf", "it opens after the landing")
  check(lines(data("nf_flights.csv")) == 1, "the flight is logged once")
end)

scenario("asked for and taken back in the air", function()
  boot("tt")
  launch(120); tick(3)
  HOST.requestSwitch("nf"); tick(2); HOST.requestSwitch("tt"); tick(2)
  land(); settle()
  check(HOST.mode() == "tt", "the last word counts")
end)

scenario("sounds only from the mode in use", function()
  boot("tt"); SIM.haptics, SIM.tones = 0, 0
  fly(150, 900, 60)
  check(SIM.tones == 0, "Throw Trainer: Nice Flight!'s sounds stay quiet (" .. SIM.tones .. ")")
  check(lines(data("nf_flights.csv")) == 1 and lines(data("nf_badges.csv")) > 0, "but the flight and its badges are saved")
  press(4); FORM.rows[1].press(); settle(); paint()
  check(not saw("RECAP") and saw("NICE FLIGHTS TODAY"), "no old recap after the switch")
  SIM.tones = 0; launch(150); SIM.alt = 950; tick(60); land(); tick(4)
  check(SIM.tones > 0, "Nice Flight!: its sounds play")
end)

scenario("two widgets of one model", function()
  boot("tt")
  local a, b = WG, R.create()
  for _ = 1, 30 do NOW = NOW + 1; for _ = 1, 5 do R.wakeup(a); R.wakeup(b) end; WG = a; paint(); WG = b; paint() end
  WG = a; launch(130)
  for _ = 1, 3 do WG = a; tick(1); WG = b; tick(1) end
  local _, n = data("tt_launches.csv"):gsub(",130,", "")
  check(n == 1, "one throw, not two (" .. n .. ")")
  WG = a; land(); WG = b; tick(1); press(4); FORM.rows[1].press(); tick(5); WG = a; tick(2); paint()
  check(saw("NICE FLIGHTS TODAY"), "both follow a switch: " .. HOST.mode() .. screenText())
end)

-- ---------------------------------------------------------------- shared settings

scenario("units and theme", function()
  boot("tt")
  fly(100, 300, 30)
  press(4)
  local u = row("Units"); u.set(2); tick(3)
  check(HOST.units() == "m" and data("coach.csv"):find("units,m"), "units saved")
  check(FORM.open and row("Units").get() == 2, "the page rebuilds and stays open")
  key(KEY_RTN_FIRST); settle(); paint()
  local l = core("tt").S.launches
  check(l[#l].h == 30 and saw("30"), "a 100 ft throw reads 30 m (" .. tostring(l[#l].h) .. ")")
  launch(200); land()
  l = core("tt").S.launches
  check(l[#l].h == 61, "a new 200 ft launch is recorded as 61 m (" .. l[#l].h .. ")")
  press(4); row("Units").set(1); tick(3); settle()
  l = core("tt").S.launches
  check(l[#l - 1].h == 100 and l[#l].h == 200, "back in feet: 100 and 200 (" .. l[#l - 1].h .. ", " .. l[#l].h .. ")")
  row("Theme").set(1)
  check(data("coach.csv"):find("theme,1") and core("tt").S.cfg.theme == 1 and core("nf").S.cfg.theme == 1, "one theme for both")
  boot(); check(HOST.theme() == 1 and core("nf").S.cfg.theme == 1, "kept after a restart")
end)

scenario("metres sensor", function()
  SIM.unit = "m"
  boot("nf")
  check(HOST.units() == "m", "a first install follows the sensor")
  fly(40, 120, 40)
  check(data("nf_flights.csv"):find(",m,131,394,"), "flight kept in feet, marked as a metres one: " .. tostring(data("nf_flights.csv")))
  local l = core("tt").S.launches
  check(l[#l].h == 40, "throw in metres")
end)

scenario("settings never read the log", function()
  boot("tt")
  for _, m in ipairs({ "tt", "nf" }) do
    if HOST.mode() ~= m then HOST.requestSwitch(m); settle() end
    local opens, srcs = CNT.open, CNT.src
    local c = count(function() R.menu(WG)[#R.menu(WG)][2]() end)
    check(FORM.focus and FORM.focus.text:find("Switch to", 1, true), m .. ": ENTER switches at once")
    check(CNT.open == opens and CNT.src == srcs, m .. ": opening settings reads no file and looks up no sensor")
    check(c < 8000, m .. ": settings page under 8k (" .. c .. ")")
    key(KEY_RTN_FIRST); tick(1)
  end
  check(R.menu(WG)[1][1] == "Stats" and R.menu(WG)[2][1] == "DLG Coach settings", "long-press menu")
end)

scenario("every setting survives a restart", function()
  EXTRA["ADC2"] = function() return 4.1 end
  boot("tt"); press(4)
  local function src(n) return system.getSource({ category = 7, member = 3, name = n }) end
  row("Minimum height").set(44); row("Comparison window").set(9); row("Bars").set(6)
  row("CHANGE switch").set(src()); row("RX voltage source").set(system.getSource({ name = "ADC2" }))
  tick(1); HOST.requestSwitch("nf"); settle(); press(4)
  row("Height").set(450); row("Time").set(7); row("Alerts").set(0); row("Climb size").set(75); row("Landing needs").set(20); tick(3)
  boot()
  local a, b = core("tt").S, core("nf").S
  check(a.cfg.floor == 44 and a.cfg.window == 9 and a.cfg.bars == 6, "Throw Trainer's")
  check(b.cfg.niceHeight == 450 and b.cfg.niceTimeMin == 7 and b.cfg.alerts == 0 and b.cfg.climb == 75 and b.cfg.landAlt == 20, "Nice Flight!'s")
  check(core("tt").rxSensorName() == "ADC2" and core("nf").rxSensorName() == "ADC2", "the RX voltage source, in both modes")
  check(a.sw.changeSwitch ~= nil, "and the CHANGE switch still points at a switch")
  launch(100); land()
  local n = #core("tt").S.events
  SIM.sw = 100; tick(1); SIM.sw = -100; tick(1)
  check(#core("tt").S.events == n + 1, "which marks a change (" .. #core("tt").S.events - n .. ")")
end)

scenario("erase only touches its own mode", function()
  boot("tt"); fly(100, 400, 40); fly(110, 420, 40)
  press(4); row("Erase this glider").press()
  check(FORM.dialog, "asks first")
  for _, b in ipairs(FORM.dialog.buttons) do if b.label:lower():find("erase") or b.label:lower():find("yes") then b.action() end end
  tick(3); settle()
  check(#core("tt").S.launches == 0 and lines(data("nf_flights.csv")) == 2, "throws gone, flights kept")
  HOST.requestSwitch("nf"); settle(); fly(100, 400, 40); press(4); row("Erase all").press()
  for _, b in ipairs(FORM.dialog.buttons) do if b.label:lower():find("erase") or b.label:lower():find("yes") then b.action() end end
  tick(3); settle()
  check(#core("nf").S.acc.order == 0 and data("nf_flights.csv"):sub(-10) == "#erase,,,\n" and #core("tt").S.launches == 1, "flights gone, throws kept (" .. #core("nf").S.acc.order .. "," .. #core("tt").S.launches .. ")")
end)

-- ---------------------------------------------------------------- model switch

scenario("in-place model switch", function()
  boot("tt"); fly(100, 200, 30)
  SIM.id, SIM.name, SIM.unit = 2, "Whip Tail", "m"; tick(8); settle()
  check(core("tt").S.name == "Whip Tail" and core("nf").S.model == "Whip Tail", "both follow")
  check(HOST.units() == "ft", "the shared units stay as they were")
  launch(50); tick(20); land()
  local l = core("tt").S.launches
  check(l[#l].h == 164, "a metres model still reads in feet (" .. l[#l].h .. ")")
  SIM.id, SIM.name, SIM.unit = 1, "Bull Nose", "ft"; tick(8); settle()
  l = core("tt").S.launches
  check(l[#l].h == 100, "the first plane has its own throws")
end)

-- ---------------------------------------------------------------- bringing the old apps' files over

local function oldFiles()
  old("ThrowTrn", "gliders.csv", "G7,0|1,Bull Nose\nG8,0|2,Whip Tail\n")
  local t = {}
  for i = 1, 700 do t[i] = string.format("%d,%s,%d,ft,1,ok,", T0 - 90000 + i * 60, i % 5 == 0 and "G8" or "G7", 80 + i % 90) end
  old("ThrowTrn", "launches.csv", table.concat(t, "\n") .. "\n")
  old("ThrowTrn", "events.csv", "1789990000,G7,power,1,,,,,,\n")
  old("ThrowTrn", "config.csv", "G7,floor,61\nG7,theme,1\n")
  old("NiceFlt", "config.csv", "*,units,ft\n*,theme,2\n*,niceHeight,350\nBull Nose,rxSensor,ADC2\n")
  local f = {}
  for i = 1, 300 do f[i] = string.format("%d,Bull Nose,ft,%d,%d,200,20,2,90,%d,0:0|11:170|140:0,,", T0 - 90000 + i * 200, 90 + i % 20, 150 + i % 300, i % 3 == 0 and 1 or 0) end
  old("NiceFlt", "flights.csv", table.concat(f, "\n") .. "\n")
  old("NiceFlt", "badges.csv", "ft,peak,first,400,506,1789000000,Bull Nose,,\n")
end
local FILES = { { "ThrowTrn", "tt", { "launches", "events", "gliders", "config" } }, { "NiceFlt", "nf", { "flights", "badges", "config" } } }
local function snapshot() local s = {} for k, v in pairs(FS.files) do if not k:find("DLGCoach") then s[k] = v end end return s end
local function untouched(s) for k, v in pairs(s) do if FS.files[k] ~= v then return false end end return true end
local function allIn()
  for _, a in ipairs(FILES) do for _, b in ipairs(a[3]) do
    local from = FS.files["/scripts/" .. a[1] .. "/Files/" .. b .. ".csv"]
    local to = data(a[2] .. "_" .. b .. ".csv") or ""
    if to:sub(1, #from) ~= from then return false, a[2] .. "_" .. b end
  end end
  return true
end

scenario("import", function()
  EXTRA["ADC2"] = function() return 4.1 end
  oldFiles(); local s = snapshot()
  check(boot(), "starts")
  check(allIn(), "every row came over: " .. tostring(((function() local _, w = allIn() return w or "" end)())))
  check(untouched(s), "the old apps' files are untouched")
  check(#core("tt").S.launches == 560 and core("tt").S.cfg.floor == 61, "Bull Nose's 560 throws and its minimum height")
  check(core("nf").S.acc.order[1].throws == 300 and core("nf").S.cfg.niceHeight == 350, "300 flights and the nice height")
  check(HOST.units() == "ft" and HOST.theme() == 2, "units and theme from Nice Flight!")
  check(core("tt").rxSensorName() == "ADC2", "the RX source picked in one app is used in both")
  check(data("tt_diag.csv"):find("import,tt_gliders=", 1, true), "noted in the log")
  press(1); fly(100, 200, 30)
  local n = lines(data("tt_launches.csv"))
  FS.files["/scripts/ThrowTrn/Files/launches.csv"] = "changed later\n"
  boot()
  check(lines(data("tt_launches.csv")) == n and not data("tt_launches.csv"):find("changed"), "never copied twice")
end)

scenario("only one of the two apps installed", function()
  oldFiles()
  for k in pairs(FS.files) do if k:find("ThrowTrn") then FS.files[k] = nil end end
  boot()
  check(core("nf").S.acc.order[1].throws == 300 and #core("tt").S.launches == 10, "Nice Flight!'s history in, Throw Trainer starts with samples")
end)

scenario("power cut at every write of the import", function()
  oldFiles(); local s = snapshot(); local worst
  for cut = 0, 80 do
    FS.files = {}; for k, v in pairs(s) do FS.files[k] = v end
    NOW = T0
    powerOn(); FS.dieAfter = cut
    for _ = 1, 60 do NOW = NOW + 1; for _ = 1, 10 do pcall(R.wakeup, WG) end if FS.off then break end end
    if not FS.off then check(cut > 20, "the import makes more writes than " .. cut) break end
    boot()
    local ok, what = allIn()
    if not ok or not untouched(s) or #core("tt").S.launches ~= 560 then worst = worst or (cut .. " " .. tostring(what)) end
  end
  check(not worst, "nothing lost whenever the radio went off (write " .. tostring(worst) .. ")")
end)

scenario("an old file that can't be read", function()
  oldFiles()
  local bad = true
  FS.fault = function(p, m) if bad and p:find("ThrowTrn/Files/launches") and m ~= "stat" then return m == "read" and "read" or "open" end end
  powerOn(); tick(12); paint()
  check(saw("Can't read what Throw Trainer saved"), "says so: " .. screenText())
  check(not data("tt_launches.csv"), "and puts nothing in its place")
  bad = false; settle()
  check(allIn(), "it carries on by itself once the file reads")
end)

scenario("an old file that looks missing beside the others", function()
  oldFiles()
  local bad = true
  FS.fault = function(p) if bad and p:find("ThrowTrn/Files/launches") then return "open" end end
  powerOn(); tick(12); paint()
  check(saw("Can't read what Throw Trainer saved"), "is not taken for an empty history: " .. screenText())
  bad = false; settle()
  check(allIn(), "and comes in once the card answers")
end)

scenario("start without it", function()
  oldFiles()
  FS.fault = function(p, m) if p:find("ThrowTrn/Files/launches") and m ~= "stat" then return "open" end end
  powerOn(); tick(12); paint()
  key(KEY_ENTER_BREAK); settle()
  check(hostUp("stage") == "ready", "ENTER starts without it")
  check(data("tt_diag.csv"):find("problem ThrowTrn/launches"), "and it is on record")
end)

scenario("short reads during the import", function()
  oldFiles()
  local n = 0
  FS.fault = function(p, m) if p:find("NiceFlt/Files/flights") and m == "read" then n = n + 1; if n == 3 or n == 9 then return "short" end end end
  boot()
  check(allIn(), "a copy that came up short is made again")
end)

-- ---------------------------------------------------------------- the card misbehaving at power-up

local function writes(p, m) return m == "w" or m == "a" or m == "writing" end
scenario("the data folder can't be written for a moment", function()
  oldFiles(); boot("nf"); fly(100, 400, 40); tick(3)
  local bad = true
  FS.fault = function(p, m) if bad and p:find("DLGCoach") and writes(p, m) then return m == "writing" and "write" or "open" end end
  powerOn(); tick(3); bad = false; settle()
  check(HOST.mode() == "nf" and #core("tt").S.launches > 100 and not saw("What should"), "three seconds: as if nothing had happened")
end)

scenario("the data folder can't be written for a minute", function()
  oldFiles(); boot("nf"); fly(100, 400, 40); tick(3)
  local flights, throws = lines(data("nf_flights.csv")), lines(data("tt_launches.csv"))
  local bad = true
  FS.fault = function(p, m) if bad and p:find("DLGCoach") and writes(p, m) then return m == "writing" and "write" or "open" end end
  powerOn(); tick(20); fly(111, 410, 40); tick(5); paint()
  check(saw("no writable") or core("nf").status() or core("tt").S.ioError, "the screen says so")
  bad = false; tick(30); settle()
  check(lines(data("nf_flights.csv")) == flights + 1 and data("nf_flights.csv"):find(",410,", 1, true), "the flight since then is saved once the folder is back (" .. lines(data("nf_flights.csv")) - flights .. ")")
  check(lines(data("tt_launches.csv")) == throws + 1 and data("tt_launches.csv"):find(",111,", 1, true), "and the throw (" .. lines(data("tt_launches.csv")) - throws .. ")")
  local f, t = core("nf").S.acc.order, #core("tt").S.launches
  boot(); check(#core("tt").S.launches == t and #core("nf").S.acc.order == #f, "the same after a restart")
end)

scenario("a first start with no data folder brings the old files over when it is back", function()
  oldFiles()
  local bad = true
  FS.fault = function(p, m) if bad and p:find("DLGCoach") and writes(p, m) then return m == "writing" and "write" or "open" end end
  powerOn(); tick(15); fly(112, 420, 40)
  bad = false; tick(30); settle()
  check(lines(data("tt_launches.csv") or "") > 100 and lines(data("nf_flights.csv") or "") == 301, "all of it, and the flight since (" .. lines(data("nf_flights.csv")) .. ")")
end)

scenario("coach.csv can't be read", function()
  oldFiles(); boot("nf"); HOST.setTheme(1); tick(3)
  local bad = true
  FS.fault = function(p, m) if bad and p:find("coach.csv", 1, true) and m == "r" then return "open" end end
  powerOn(); tick(15); check(hostUp("stage") == "ready", "the app starts all the same")
  local before = data("coach.csv")
  bad = false; tick(8); settle()
  check(HOST.theme() == 1 and data("coach.csv"):sub(1, #before) == before, "its settings come back when it reads again")
  bad = true; powerOn(); tick(15); press(1); tick(2); bad = false; tick(8); settle()
  check(HOST.mode() == "tt" and HOST.theme() == 1, "a mode picked meanwhile counts, the rest is as saved")
  boot(); check(HOST.mode() == "tt" and HOST.theme() == 1, "and after a restart")
end)

-- ---------------------------------------------------------------- what the tester found

local function own(n, mode, units)
  season(n, "own"); put("imported.csv", "x\n")
  put("coach.csv", "mode," .. mode .. "\nday," .. os.date("%Y%m%d", NOW) .. "\nunits," .. units .. "\ntheme,1\n")
end

scenario("a key pressed while a long log loads", function()
  own(1000, "tt", "ft"); powerOn()
  repeat tick(1) until core("tt") and #core("tt").S.launches > 0
  local t = core("tt")
  check(t.loading(), "still loading")
  local n = #t.S.events
  for _, f in ipairs({ "change", "undo", "erase" }) do
    local cost = count(t[f])
    check(cost < 3000 and t.loading(), f .. " doesn't load the rest in one go (" .. cost .. ")")
  end
  check(tostring(t.S.status):find("still loading"), "and says why nothing happened")
  settle(); check(#t.S.launches > 400 and #t.S.events >= n, "the log is whole afterwards")
end)

scenario("a Nice Flight! setting changed just after power-up", function()
  own(1000, "nf", "ft"); put("nf_config.csv", data("nf_config.csv") .. "*,niceHeight,450\n")
  powerOn(); repeat tick(1) until hostUp("stage") == "ready"
  tick(2); check(core("tt").loading() and core("nf").S.cfg.niceHeight == 450, "the saved setting shows before the logs are in")
  core("nf").S.cfg.niceTimeMin = 12; core("nf").saveConfig(); settle(); tick(5)
  powerOn(); settle()
  check(core("nf").S.cfg.niceTimeMin == 12 and core("nf").S.cfg.niceHeight == 450, "and the change is still there after a restart")
end)

scenario("coach.csv unreadable, saved in the other units", function()
  own(200, "nf", "m"); put("nf_config.csv", "*,units,m\n*,niceHeight,180\n*,climb,20\n"); put("tt_config.csv", "G1,floor,12,\nG1,floorU,m,\n")
  local bad = true
  FS.fault = function(p, m) if bad and p:find("coach.csv", 1, true) and m == "r" then return "open" end end
  powerOn(); tick(9); fly(100, 200, 20); bad = false; tick(20)
  check(HOST.units() == "m" and HOST.mode() == "nf", "units and mode as saved, though a throw came first")
  check(core("nf").S.cfg.niceHeight == 180 and core("nf").S.cfg.climb == 20 and core("tt").S.cfg.floor == 12, "no height is reset")
  boot(); check(core("nf").S.cfg.niceHeight == 180 and core("tt").S.cfg.floor == 12 and HOST.mode() == "nf", "nor after a restart")
end)

scenario("the card is silent for a while at power-up", function()
  for _, secs in ipairs({ 3, 7, 20 }) do
    FS.files, FS.fault = {}, nil
    own(200, "nf", "m"); put("nf_config.csv", "*,units,m\n*,niceHeight,180\n*,climb,20\n"); put("tt_config.csv", "G1,floor,12,m\n")
    local bad = true
    FS.fault = function(p, m) if bad and p:find("DLGCoach/Files") then return m == "writing" and "write" or "open" end end
    powerOn(); tick(secs); bad = false; tick(30); settle()
    local ok = HOST.units() == "m" and core("nf").S.cfg.niceHeight == 180 and core("nf").S.cfg.climb == 20 and core("tt").S.cfg.floor == 12
    boot()
    check(ok and HOST.units() == "m" and HOST.mode() == "nf" and core("nf").S.cfg.niceHeight == 180 and core("tt").S.cfg.floor == 12, secs .. " s: every setting is as saved, after a restart too")
  end
end)

scenario("settings that look missing while the card doesn't answer", function()
  own(200, "tt", "ft"); put("nf_config.csv", "*,units,ft\n*,niceHeight,900\n*,niceTimeMin,20\n"); put("tt_config.csv", "G1,floor,70,ft\n")
  local bad = true
  FS.fault = function(p, m) if bad and (p:find("config.csv", 1, true) or p:find("none.tmp", 1, true)) then return "open" end end
  powerOn(); tick(3); bad = false; settle(); tick(8)
  check(core("nf").S.cfg.niceHeight == 900 and core("nf").S.cfg.niceTimeMin == 20 and core("tt").S.cfg.floor == 70, "they are asked for again")
end)

scenario("Ethos doesn't call for minutes in flight", function()
  own(20, "tt", "ft"); powerOn(); settle(); launch(140); tick(10); NOW = NOW + 300; tick(10); land(); tick(5)
  local dur = tonumber(data("nf_flights.csv"):match("([^\n]*)\n$"):match("^[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,(%d+)"))
  check(dur > 315 and dur < 345, "that is flight time too (" .. dur .. ")")
end)

scenario("samples or erase asked for before the flights are in", function()
  own(400, "nf", "ft"); put("nf_flights.csv", data("nf_flights.csv") .. "1790001099,Whip T")
  powerOn(); repeat tick(1) until core("nf")
  local before = data("nf_flights.csv")
  check(core("nf").loading() and core("nf").seedDemo() == false and core("nf").erase() == false and data("nf_flights.csv") == before, "nothing is written after a line cut short")
  settle(); core("nf").seedDemo(); settle()
  check(data("nf_flights.csv"):find("Whip T#torn\n", 1, true), "later it works")
end)

scenario("the minimum height and its unit are saved as one row", function()
  own(20, "tt", "m"); powerOn(); settle(); core("tt").S.cfg.floor = 18; core("tt").saveConfig(); tick(3)
  check(data("tt_config.csv"):find("G1,floor,18,m\n", 1, true) and not data("tt_config.csv"):find("floorU"), "one row")
  HOST.setUnits("ft"); tick(3); settle(); check(core("tt").S.cfg.floor == 59, "converted with the units")
  boot(); check(core("tt").S.cfg.floor == 59, "and after a restart")
end)

scenario("no data folder, throws, then the units are changed", function()
  own(50, "tt", "ft"); local bad = true
  FS.fault = function(p) if bad and p:find("DLGCoach/Files") then return "open" end end
  powerOn(); tick(15); fly(140, 200, 10); HOST.setUnits("m"); tick(5)
  check(#core("tt").S.launches == 1 and core("tt").S.launches[1].h == 43, "the throw is kept, in metres")
  bad = false; tick(30); settle()
  check(data("tt_launches.csv"):find(",43,m,", 1, true), "and saved so")
end)

scenario("units changed while the minimum height can't be read", function()
  own(50, "tt", "ft"); put("tt_config.csv", "G1,floor,40,\nG1,floorU,ft,\n"); local bad = true
  FS.fault = function(p, m) if bad and p:find("Files/tt_", 1, true) and m == "r" then return "open" end end
  powerOn(); tick(15); HOST.setUnits("m"); tick(3); bad = false; tick(20); settle()
  check(core("tt").S.cfg.floor == 12, "the saved one is converted, not replaced (" .. tostring(core("tt").S.cfg.floor) .. ")")
end)

scenario("two widgets, one settings page", function()
  own(50, "tt", "ft"); powerOn(); local two = R.create()
  local function both(n) for _ = 1, n do NOW = NOW + 1; for _ = 1, 10 do R.wakeup(WG); R.wakeup(two); R.paint(two) end end end
  both(20); two.app.openConfig(); check(FORM.open and two.app.V.inForm, "opened in the second")
  row("Mode: Throw").press(); both(5)
  check(HOST.mode() == "nf" and not FORM.open and not two.app.V.inForm, "closes with the switch")
end)

scenario("asking for the other mode twice in the air", function()
  own(50, "tt", "ft"); powerOn(); settle(); launch(120)
  for _ = 1, 2 do press(4); row("Mode:").press(); tick(3); check(not FORM.open, "the page closes and says it waits") end
  land(); tick(4); check(HOST.mode() == "nf", "it opens after the landing")
end)

scenario("the other mode's trouble shows too", function()
  own(50, "nf", "ft"); powerOn(); settle(); local base = "tt_launches"
  FS.fault = function(p, m) if p:find(base, 1, true) and writes(p, m) then return m == "writing" and "write" or "open" end end
  fly(150, 200, 10); tick(5); core("nf").dismissRecap(); paint(); check(saw("can't save throws"), "throws, on Nice Flight!'s screen")
  base = "nf_flights"; HOST.requestSwitch("tt"); tick(5); fly(152, 200, 10); tick(5); paint()
  check(saw("can't save flights"), "flights, on Throw Trainer's")
end)

scenario("the clock is set during a flight", function()
  for _, jump in ipairs({ -3600, -20, 3600, 86400 * 400 }) do
    FS.files = {}; NOW = T0; own(20, "tt", "ft"); powerOn(); settle()
    local a, b = lines(data("tt_launches.csv")), lines(data("nf_flights.csv"))
    launch(140); NOW = NOW + jump; tick(20); land(); tick(30)
    check(lines(data("tt_launches.csv")) == a + 1 and lines(data("nf_flights.csv")) == b + 1, "one throw and one flight at " .. jump)
    local dur = tonumber(data("nf_flights.csv"):match("([^\n]*)\n$"):match("^[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,(%d+)"))
    check(dur < 60, "and its time is the time flown (" .. dur .. ")")
  end
end)

scenario("an old app that was set up but never flown", function()
  put("/scripts/NiceFlt/Files/config.csv", "niceHeight,450\n")
  powerOn(); tick(25); check(hostUp("stage") == "ready", "is no reason to wait")
end)

scenario("the running totals are the same as a fresh count", function()
  oldFiles(); boot("tt")
  local c, seed, bad, steps = core("tt"), 7, nil, 0
  local function rnd(n) seed = (seed * 1103515245 + 12345) % 2147483648; return seed // 65536 % n end
  local function flat(I)
    local out = {}
    for k, v in pairs(I) do
      if type(v) == "table" then for g, x in pairs(v) do if x ~= 0 then out[#out + 1] = k .. "." .. g .. "=" .. tostring(type(x) == "table" and x.ts or x) end end
      elseif k ~= "key" and k ~= "beforeKey" and k ~= "before" then out[#out + 1] = k .. "=" .. tostring(v) end
    end
    table.sort(out); return table.concat(out, " ")
  end
  for i = 1, 400 do
    local what = rnd(8)
    if what < 3 then c.recordLaunch(60 + rnd(140), "ft") elseif what < 5 then c.change()
    elseif what < 7 then c.undo() else c.recordLaunch(60 + rnd(140), "ft"); c.change() end
    NOW = NOW + 1
    c.currentGroup(); local kept = flat(c.S.index)
    c.S.index = nil; c.currentGroup(); local fresh = flat(c.S.index)
    if kept ~= fresh and not bad then bad = i .. " (" .. what .. ")" end
    steps = i
  end
  check(not bad, steps .. " throws, marks, undos: " .. (bad and "differs at " .. bad or "never different"))
end)

scenario("a second ENTER after switching presses nothing", function()
  oldFiles(); boot("nf"); HOST.requestSwitch("tt")
  for _ = 1, 8 do R.wakeup(WG) end
  check(HOST.mode() == "tt" and hostUp("stage") == "ready", "Throw Trainer is open")
  local n = #core("tt").S.events
  R.event(WG, EVT_KEY, KEY_ENTER_BREAK, 0)
  check(#core("tt").S.events == n, "no mark by accident")
  tick(3); R.event(WG, EVT_KEY, KEY_ENTER_BREAK, 0)
  check(#core("tt").S.events == n + 1, "ENTER works again two seconds later")
end)

scenario("years of rows in coach.csv", function()
  oldFiles(); boot("tt")
  local rows = {}
  for i = 1, 900 do rows[i] = "day," .. 20270000 + i end
  put("coach.csv", table.concat(rows, "\n") .. "\nmode,nf\ntheme,1\n"); powerOn(); tick(20)
  check(hostUp("stage") == "ready" and HOST.mode() == "nf" and HOST.theme() == 1, "read in pieces, the last one counts")
end)

scenario("a card that can be read but not written", function()
  oldFiles(); boot("tt")
  FS.fault = function(p, m) if p:find("DLGCoach") and writes(p, m) then return m == "writing" and "write" or "open" end end
  powerOn(); tick(25); press(1); tick(5)
  local throws, before = #core("tt").S.launches, lines(data("nf_flights.csv"))
  check(throws > 100 and #core("nf").S.acc.order > 0, "everything saved is on screen")
  fly(114, 420, 40); tick(3)
  check(#core("tt").S.launches == throws + 1 and lines(data("nf_flights.csv")) == before, "the new flight shows, unsaved")
  check(select(2, core("tt").status()) and select(2, core("nf").status()), "and both modes say so")
  FS.fault = nil; tick(8)
  check(lines(data("nf_flights.csv")) == before + 1, "saved once the card takes it"); boot()
  check(#core("tt").S.launches == throws + 1, "in both, after a restart")
end)

scenario("old files that end in the middle of a line", function()
  oldFiles()
  local p = "/scripts/ThrowTrn/Files/launches.csv"
  local _, n = FS.files[p]:gsub(",G7,", "")
  FS.files[p] = FS.files[p] .. "1789999999,G7,9"
  boot("tt"); fly(113, 420, 40); boot()
  local L = core("tt").S.launches
  check(#L == n + 1 and L[#L].h == 113, "the half line is passed over, the next throw is whole (" .. #L - n .. ")")
end)

print(string.format("DLG Coach: %d passed, %d failed", passed, failed))
return failed
