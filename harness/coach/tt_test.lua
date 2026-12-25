-- ThrowTrainer execution harness: mocks the Ethos globals, runs the SAME
-- require chain main.lua uses, then drives the app through the 2.0 flows.
-- Run from a scratch dir holding copies of the 5 .lua files + a Files/ dir.

local failures = 0
local function check(cond, msg)
  if cond then print("  ok   " .. msg) else failures = failures + 1; print("  FAIL " .. msg) end
end

-- ---------------------------------------------------------------- mocks

CATEGORY_TELEMETRY_SENSOR, CATEGORY_LOGIC_SWITCH, CATEGORY_FLIGHT, CATEGORY_TRIM = 1, 2, 3, 4
OPTION_SENSOR_MAX = 99
FONT_XS, FONT_S, FONT_M, FONT_L, FONT_XL = 0, 1, 2, 3, 4
SOLID, DOTTED = 0, 1
KEY_ROTARY_RIGHT, KEY_ROTARY_LEFT, KEY_ENTER_BREAK, KEY_RTN_FIRST, KEY_EXIT_FIRST = 11, 12, 13, 14, 15
-- Real 26.1.2 values (Dial In probe): a tap is TOUCH_START then TOUCH_END.
EVT_KEY, EVT_TOUCH = 0, 1
TOUCH_START, TOUCH_END, TOUCH_MOVE, TOUCH_LONG = 16640, 16641, 16642, 16643

-- Controllable source values. rud is writable (a VAR); trims are not.
-- camber/elev are PER FLIGHT MODE, like the real trims (TrimProbe-confirmed):
-- a read returns the active mode's value, so a change made "in Zoom" must
-- not leak into Launch's reading the way a single global would.
SIM = { alt = 0, altPeak = 0, altAge = 100, call = -100, mom = -100,
        rxv = 7.9, rxAge = 100, rxLow = -100,
        fm = 0, camber = { [2] = 0, [3] = 0 }, elev = { [2] = 0, [3] = 0 },
        rud = 0, rudSettleAt = 0, fs = { -100, -100, -100, -100 } }

local function mkSrc(get, set, age, unit, name)
  local s = {}
  function s:value(opts)
    if opts and opts.options == OPTION_SENSOR_MAX then return SIM.altPeak end
    return get()
  end
  if set then
    local base = s.value
    function s:value(x, ...)
      if type(x) == "number" then set(x) return end
      return base(self, x, ...)
    end
  end
  function s:age() return age and age() or 0 end
  function s:stringUnit() return unit or "" end
  function s:name() return name or "mock" end
  return s
end

system = {
  getSource = function(spec)
    if spec.category == CATEGORY_TELEMETRY_SENSOR and spec.name == "Altitude" then
      return mkSrc(function() return SIM.alt end, nil, function() return SIM.altAge end, "m")
    elseif spec.category == CATEGORY_LOGIC_SWITCH and spec.name == "ALT_CALL" then
      return mkSrc(function() return SIM.call end)
    elseif spec.category == CATEGORY_LOGIC_SWITCH and spec.name == "MOM_LAUNCH" then
      return mkSrc(function() return SIM.mom end)
    elseif spec.category == CATEGORY_TELEMETRY_SENSOR and spec.name == "RxBatt" then
      return mkSrc(function() return SIM.rxv end, nil, function() return SIM.rxAge end, "V", "RxBatt")
    elseif spec.category == CATEGORY_TELEMETRY_SENSOR and spec.name == "AN1" then
      return mkSrc(function() return 4.1 end, nil, function() return 100 end, "V", "AN1")
    elseif spec.category == CATEGORY_LOGIC_SWITCH and spec.name == "RXBAT_LOW" then
      return mkSrc(function() return SIM.rxLow end)
    elseif spec.category == CATEGORY_FLIGHT and spec.member == 0 then
      return mkSrc(function() return SIM.fm end)
    elseif spec.category == CATEGORY_TRIM and spec.member == 2 then
      return mkSrc(function() return SIM.camber[SIM.fm] or 0 end)
    elseif spec.category == CATEGORY_TRIM and spec.member == 1 then
      return mkSrc(function() return SIM.elev[SIM.fm] or 0 end)
    elseif spec.category == 12 then
      local m = spec.member
      return mkSrc(function() return SIM.fs[m + 1] end)
    elseif spec.category == nil and spec.name == "V_RudOffset" then
      -- Reads before SIM.rudSettleAt return 0 regardless -- models the
      -- radio reporting an unsettled VAR value for a moment after power-on.
      return mkSrc(function()
        if os.time() < SIM.rudSettleAt then return 0 end
        return SIM.rud
      end, function(x) SIM.rud = x end)
    end
    return nil
  end,
  getVersion = function() return { board = "X20RS" } end,
  playHaptic = function() end,
}

model = { id = function() return { 0, 1 } end, name = function() return "DLG V220X" end }

local drawn = {}
lcd = {
  color = function() end, pen = function() end, font = function() end,
  invalidate = function() end, resetFocusTimeout = function() end,
  hasFocus = function() return true end, isSwiping = function() return false end,
  RGB = function(r, g, b) return { r, g, b } end, GREY = function(v) return { v, v, v } end,
  getWindowSize = function() return 800, 480 end,
  getTextSize = function(t) return #tostring(t) * 8, 18 end,
  drawText = function(x, y, t) assert(type(t) == "string", "drawText got " .. type(t)); drawn[#drawn + 1] = t end,
  drawFilledRectangle = function() end, drawRectangle = function() end, drawLine = function() end,
}
form = { openDialog = function() end, clear = function() end }

-- ---------------------------------------------------------------- require chain (as main.lua)

-- What host.lua gives each mode; the tests stand in for it here.
HOSTSTUB = { VERSION = "1.0.0", dir = "Files/", u = "m", th = 2, show = "tt" }
function HOSTSTUB.units() return HOSTSTUB.u or "ft" end
function HOSTSTUB.sensorUnit(u) if not HOSTSTUB.u then HOSTSTUB.u = u end end
function HOSTSTUB.theme() return HOSTSTUB.th end
function HOSTSTUB.faultOf() end
function HOSTSTUB.shows(m) return HOSTSTUB.show == m end
HOSTSTUB.files = assert(loadfile("files.lua"))()
local core   = assert(loadfile("tt_core.lua"))(HOSTSTUB)
local draw   = assert(loadfile("tt_draw.lua"))(core)
local config = { build = function() end }
local screen = assert(loadfile("tt_screen.lua"))(core, draw, config)
print("require chain loaded")

local app = screen.new({ keys = { "CHANGE", "LOG", false, "CONFIG" }, dialogs = false, needsFocus = true })

-- Entering Launch mimics the template's SF11 (MOM_LAUNCH -> Reset
-- Telemetry: Altitude): the sensor's running max drops to 0, so a Launch
-- visit without a throw reads a ~0 peak exactly as on the radio.
local lastFm = SIM.fm
local function tick()
  if SIM.fm == 2 and lastFm ~= 2 then SIM.altPeak = 0 end
  lastFm = SIM.fm
  core.wakeup(); app.prepare(); drawn = {}; app.paint(800, 480)
end
local function sawText(pat) for _, t in ipairs(drawn) do if t:find(pat, 1, true) then return true end end return false end
local function throw(height)
  SIM.fm = 2; tick(); SIM.fm = 3; tick(); SIM.fm = 0
  SIM.altPeak = height; SIM.call = 100; tick(); SIM.call = -100; tick()
end
-- Files/diag.csv rows: {ts, gid, code, detail...}. Detail may itself hold
-- no commas (core promises that), so field 4 is the whole detail string.
local function diagRows() return core.readRows("diag") end
local function lastDiag() local r = diagRows(); return r[#r] or {} end
local function diagHas(code, pat)
  for _, r in ipairs(diagRows()) do
    if r[3] == code and (not pat or (r[4] or ""):find(pat, 1, true)) then return true end
  end
  return false
end

-- ---------------------------------------------------------------- scenario

-- Clock the app can be fast-forwarded on: core.lua reads the global
-- os.time at call time, so bumping tOff skips settle/dwell windows
-- without real sleeps.
local realTime, tOff = os.time, 0
os.time = function() return realTime() + tOff end

print("\n-- boot + seed (V_RudOffset really at +5, first reads unsettled at 0)")
SIM.rud = 5; SIM.rudSettleAt = os.time() + 2
do  -- another plane is known already, so this new one is believed new at once
  local f = io.open("Files/tt_gliders.csv", "w"); f:write("G0,0|9,Other\n"); f:close()
end
core.init()
check(core.S.ready, "core.init ready")
tick()
check(app.V.screen == 1, "starts on MAIN")
check(sawText("FS1") and sawText("FS4"), "key row carries FS1..FS4 tags")
check(sawText("CFG") and not sawText("CHANGES"), "CFG is the 4th key, the 3rd is empty")
check(sawText("RX 7.90V"), "receiver voltage shown top-right on Main")
SIM.rxAge = 9000; tick()
check(sawText("RX --") and not sawText("RX 7.90V"), "stale RxBatt shows RX -- not a frozen value")
SIM.rxAge = 100; SIM.rxLow = 100; tick()
check(sawText("RX 7.90V") and core.rxBatt().low, "RXBAT_LOW active -> low flag (red)")
SIM.rxLow = -100; tick()
core.setRxSensor("AN1"); tick()
check(sawText("RX 4.10V"), "CFG: RX source switched to AN1 by name")
local savedRx = false
for _, r in ipairs(core.readRows("config")) do if r[2] == "rxSensor" and r[3] == "AN1" then savedRx = true end end
check(savedRx, "CFG: rxSensor persisted as a name string in config.csv")
core.setRxSensor("NoSuchSensor"); tick()
check(sawText("RX --"), "CFG: unknown RX source name shows RX --")
core.setRxSensor(nil); tick()
check(sawText("RX 7.90V"), "CFG: clearing the RX source falls back to RxBatt")
check(#core.S.launches == 10, "fresh glider seeded with 10 throws (" .. #core.S.launches .. ")")
check(core.S.baselineGrp == 0, "baselineGrp starts 0")
check(core.S.baseRud == nil, "rud baseline NOT read during the settle window")
check(not diagHas("boot"), "diag: boot row is NOT written inside init")
-- Make the very first append of the boot row fail, the way the radio did
-- on 3 of its first ~10 boots, and check it is retried and the loss counted.
local realOpen, failOnce = io.open, true
io.open = function(p, mode)
  if failOnce and mode == "a" and tostring(p):find("diag", 1, true) then failOnce = false; return nil end
  return realOpen(p, mode)
end
tOff = tOff + 3; tick()
check(not diagHas("boot"), "diag: first boot-row write failed (injected)")
tOff = tOff + 1; tick()
io.open = realOpen
check(diagHas("boot", "v" .. core.VERSION) and diagHas("boot", "alt=ok call=ok"), "diag: boot row retried and landed")
check(diagHas("boot", "lost=1") or diagHas("rud_base", "lost=1"), "diag: the lost write is reported on the next row that landed")
check(not diagHas("boot", "MISSING"), "diag: boot row shows nothing missing")
check(diagHas("boot", "rx=RxBatt:ok"), "diag: boot row reports rx sensor by name")
check(core.S.ioError == nil, "storage error cleared by the next successful write")
check(core.S.baseRud == 5, "rud baseline read after settling (" .. tostring(core.S.baseRud) .. ")")
check(diagHas("rud_base", "v=5"), "diag: rud_base row")
SIM.fm = 2; tick(); SIM.fm = 0
check(not core.hasPendingSetup(), "no phantom rud pending after boot")
-- back to a clean zero for the rest of the script
SIM.rud = 0; core.captureSetupBaseline(); tOff = tOff + 3; tick()
check(core.S.baseRud == 0, "rud baseline re-captured at 0")

-- Callout edges inside BOOT_CALL_IGNORE_SEC of boot are ignored (the
-- template's own boot-time ALT_CALL pulse); move the clock past that.
tOff = tOff + 10; tick()

print("\n-- first real throw purges seed")
throw(60)
check(#core.S.launches == 1, "seed purged, 1 real throw (" .. #core.S.launches .. ")")
throw(65); throw(70)
check(#core.S.launches == 3, "3 real throws")

print("\n-- stale gate: refuses at default, records with limit 0")
check(lastDiag()[3] == "throw" and (lastDiag()[4] or ""):find("h=70.0", 1, true), "diag: recorded throw row (" .. tostring(lastDiag()[4]) .. ")")
SIM.altAge = 5000
throw(50)
check(#core.S.launches == 3, "stale throw refused with default 2 s gate")
check(sawText("stale telemetry"), "stale status shown")
check(lastDiag()[3] == "refused" and (lastDiag()[4] or ""):find("stale age=5000ms", 1, true), "diag: refused stale row (" .. tostring(lastDiag()[4]) .. ")")
core.S.cfg.stale = 0
throw(50)
check(#core.S.launches == 4, "throw recorded with stale gate off")
core.undo()                                   -- keep later averages unchanged
core.S.cfg.stale = 2; SIM.altAge = 100
check(#core.S.launches == 3, "test throw removed again")

print("\n-- diag: below-floor refusal, telemetry lost/back edges, cap")
local floorWas = core.S.cfg.floor
core.S.cfg.floor = 100
throw(50)
check(#core.S.launches == 3, "below-floor throw not recorded")
check(lastDiag()[3] == "refused" and (lastDiag()[4] or ""):find("low h=50.0 floor=100", 1, true), "diag: refused low row (" .. tostring(lastDiag()[4]) .. ")")
core.S.cfg.floor = 0
throw(0)
check(#core.S.launches == 3 and (lastDiag()[4] or ""):find("low h=0.0", 1, true), "peak 0 with floor 0 is still refused (bench press)")
throw(1)
check(#core.S.launches == 4, "peak 1 with floor 0 is recorded")
core.undo()
core.S.cfg.floor = floorWas
SIM.altAge = 5000; tick()
check(not diagHas("telem_lost"), "diag: no telem_lost before the dwell")
tOff = tOff + 4; tick()
check(diagHas("telem_lost", "age=5000ms"), "diag: telem_lost after 3 s stale")
SIM.altAge = 100; tick()
check(diagHas("telem_back", "after="), "diag: telem_back when the feed returns")
local nBefore = #diagRows()
for i = 1, core.DIAG_CAP + 120 do core.diag("test", "row" .. i); if i % 40 == 0 then core.wakeup() end end
core.wakeup()
local n = #diagRows()
check(n <= core.DIAG_CAP + core.DIAG_SLACK and n >= core.DIAG_CAP, "diag: held between DIAG_CAP and DIAG_CAP+SLACK after overflow (" .. n .. ")")
check(lastDiag()[4] == "row" .. (core.DIAG_CAP + 120), "diag: newest row survives the trim")
check(not diagHas("boot"), "diag: oldest rows (boot) trimmed away")

print("\n-- capture: flight-mode path catches a missed ALT_CALL pulse; dedupe; bench press; boot window")
local n0 = #core.S.launches
SIM.fm = 2; tick(); SIM.fm = 3; tick(); SIM.fm = 0; SIM.altPeak = 77; tick()   -- no call pulse at all
check(#core.S.launches == n0, "no capture yet right after leaving Zoom")
tOff = tOff + 4; tick()
check(#core.S.launches == n0 + 1 and core.S.launches[#core.S.launches].h == 77, "missed pulse: fm path records 77 after the delay")
check(lastDiag()[3] == "throw" and (lastDiag()[4] or ""):find("via=fm", 1, true), "diag: throw row says via=fm (" .. tostring(lastDiag()[4]) .. ")")
SIM.call = 100; tick(); SIM.call = -100; tick()
check(#core.S.launches == n0 + 1, "late ALT_CALL after an fm capture is deduped (no double record)")
core.undo()                              -- drop the 77 and keep counts for later checks
check(#core.S.launches == n0, "test throw removed (" .. #core.S.launches .. ")")
throw(66)                                -- normal: call pulse wins
check(#core.S.launches == n0 + 1, "normal throw via call recorded")
check((lastDiag()[4] or ""):find("via=call", 1, true), "diag: normal throw says via=call")
tOff = tOff + 4; tick()
check(#core.S.launches == n0 + 1, "fm timer after a call capture does not double record")
core.undo()
check(#core.S.launches == n0, "test throw removed again (" .. #core.S.launches .. ")")
SIM.fm = 2; tick(); SIM.fm = 0; tick()  -- bench press: Launch, no throw, sensor reset to 0
tOff = tOff + 4; tick()
check(#core.S.launches == n0, "bench launch-button press records nothing")
check(lastDiag()[3] == "refused" and (lastDiag()[4] or ""):find("low h=0.0", 1, true) and (lastDiag()[4] or ""):find("via=fm", 1, true), "diag: bench press refused low via=fm (" .. tostring(lastDiag()[4]) .. ")")
SIM.fm = 2; tick(); SIM.fm = 3; tick(); SIM.fm = 0; tick(); SIM.fm = 3; tick(); SIM.fm = 0; SIM.altPeak = 55; tick()  -- bounce back into Zoom
tOff = tOff + 4; tick(); tOff = tOff + 4; tick()
check(#core.S.launches == n0 + 1, "mode bounce yields exactly one capture (" .. #core.S.launches .. ")")
core.undo()
check(#core.S.launches == n0, "bounce test throw removed")
core.S.bootAt = os.time()                -- pretend we just booted
SIM.call = 100; tick(); SIM.call = -100; tick()
check(#core.S.launches == n0 and lastDiag()[3] == "ignored", "ALT_CALL within 10 s of boot is ignored + logged (" .. tostring(lastDiag()[4]) .. ")")
core.S.bootAt = 0

print("\n-- a setup change is sensed, said on Main and marked by the next throw")
SIM.fm = 2; tick()
SIM.rud = 22; tOff = tOff + 4; tick()
check(core.hasPendingSetup(), "rud +22 pending")
check(app.V.screen == 1 and sawText("Setup change sensed - your next throw marks it"), "Main stays up and says so")
app.pressKey(3); tick()
check(app.V.screen == 1 and not sawText("CHANGES") and not sawText("FS3"), "FS3 is empty and does nothing")
throw(80)
local last = core.S.events[#core.S.events]
check(last and last.type == "setup" and last.rud == 22, "setup mark logged with rud=22")
check(not core.hasPendingSetup() and not sawText("Setup change sensed"), "nothing pending after the throw")
check(SIM.rud == 22, "the rudder offset itself is never touched")
do
  local bars, grey = core.strip(12), 0
  for _, b in ipairs(bars) do if b.grp ~= core.currentGroup() then grey = grey + 1 end end
  check(grey > 0 and #core.stripBoundaries(bars) > 0, "the throws before it are in an earlier set (" .. grey .. " grey bars)")
end
throw(82); throw(84)

print("\n-- COMPARE: one mark -> Previous set, figure = previous set")
local st = core.stats(12)
check(st.marksSinceBaseline == 1, "1 mark since baseline")
check(st.baselineAvg == st.cmpBeforeAvg, "baselineAvg equals previous set with one mark")
tick(); check(sawText("Previous set"), "label Previous set")

print("\n-- second mark (camber in Zoom) -> Original baseline reaches back")
SIM.fm = 3; tick(); SIM.camber[3] = 5; tick()
check(app.V.screen == 1, "still Main")
throw(90); throw(92)
st = core.stats(12)
check(st.marksSinceBaseline == 2, "2 marks since baseline")
check(math.abs(st.baselineAvg - 65) < 0.01, "baselineAvg is original set avg 65 (got " .. tostring(st.baselineAvg) .. ")")
check(math.abs(st.cmpBeforeAvg - 82) < 0.01, "previous set avg 82 (got " .. tostring(st.cmpBeforeAvg) .. ")")
tick(); check(sawText("Original baseline"), "label Original baseline")

print("\n-- rows Throw Trainer wrote for an accepted baseline and a revert still count and show")
do
  local g, ts = core.currentGroup(), os.time()
  local f = io.open("Files/tt_events.csv", "a")
  f:write(string.format("%d,%s,accept,%d,,,,,,\n%d,%s,revert,%d,,,,,,%d\n", ts, core.S.gid, g + 1, ts + 1, core.S.gid, g + 2, g))
  f:close()
  core.S.ready = false; core.init(); while core.loading() do core.wakeup() end
  core.S.bootAt = 0
  check(core.S.baselineGrp == g + 2, "the baseline moved (" .. tostring(core.S.baselineGrp) .. ")")
  check(core.stats(12).marksSinceBaseline == 0, "0 marks since then")
end
app.pressKey(2); tick(); tick()
check(app.V.screen == 4, "on LOG")
check(sawText("BASELINE ACCEPTED") and sawText("REVERTED"), "both rows rendered")
check(sawText("MARK"), "mark rows rendered")

print("\n-- an older entry can't be changed from Review Log")
do
  local n = #core.S.events
  for i = 1, 12 do app.V.logSel = i; tick(); app.event(KEY_ENTER_BREAK); app.V.logRemoveArmed = false; tick() end
  check(app.V.screen == 4 and #core.S.events == n and sawText("only the newest entry can be removed"), "ENTER on it only says so")
end

print("\n-- any throw returns to Main")
throw(75)
check(app.V.screen == 1, "throw from Review Log -> MAIN (screen=" .. app.V.screen .. ")")
throw(77)

print("\n-- the wheel passes over the empty key")
app.V.focus = 2
app.event(KEY_ROTARY_RIGHT, 1); check(app.V.focus == 4, "right: 2 -> 4")
app.event(KEY_ROTARY_LEFT, 1); check(app.V.focus == 2, "left: 4 -> 2")
app.event(KEY_ROTARY_RIGHT, 5); check(app.V.focus == 4, "a fast spin too")
app.V.focus = 1

print("\n-- touch: only TOUCH_END acts, and a screen-changing key can't see its own tap's other phases")
tick()
local kr = app.V.keyRects[2]
check(kr ~= nil, "REVIEW LOG key rect recorded by paint")
if kr then
  local cx, cy = kr.x + kr.w / 2, kr.y + kr.h / 2
  app.event(TOUCH_START, cx, cy, EVT_TOUCH); tick()
  check(app.V.screen == 1, "press phase alone does nothing (screen=" .. app.V.screen .. ")")
  app.event(TOUCH_END, cx, cy, EVT_TOUCH); tick()
  check(app.V.screen == 4, "release phase opens the log (screen=" .. app.V.screen .. ")")
  app.event(TOUCH_MOVE, cx, cy, EVT_TOUCH); app.event(TOUCH_LONG, cx, cy, EVT_TOUCH); tick()
  check(app.V.screen == 4, "move/long phases landing on the new screen are consumed (screen=" .. app.V.screen .. ")")
  app.event(KEY_RTN_FIRST, nil, nil, EVT_KEY); tick(); tick()
  check(app.V.screen == 1, "RTN (an EVT_KEY event) still works (screen=" .. app.V.screen .. ")")
end

print("\n-- in-place model switch (no restart): settings, RX source and identity follow the model")
local idsA = { 0, 1 }
core.setRxSensor("AN1"); core.S.cfg.floor = 40; core.saveConfig(); tick()
check(sawText("RX 4.10V"), "plane A: RX source AN1, floor 40 saved")
local gidA = core.S.gid
model.id = function() return { 30, 61 } end   -- pilot switches models on the radio
model.name = function() return "WHIP TAIL" end
tick(); tick()          -- lets go of one plane, finds the other
check(core.S.gid ~= gidA, "switch: new glider bound in place (" .. tostring(core.S.gid) .. ")")
check(core.S.cfg.floor ~= 40, "switch: plane B gets its own floor (" .. tostring(core.S.cfg.floor) .. "), not plane A's 40")
check(core.rxSensorName() == "RxBatt" and sawText("RX 7.90V"), "switch: plane B RX source is its own default RxBatt (" .. core.rxSensorName() .. ")")
check(diagHas("model", "WHIP TAIL"), "diag: model-switch row written")
core.S.cfg.floor = 33; core.saveConfig()
model.id = function() return idsA end; model.name = function() return "DLG V220X" end
tick(); tick()
check(core.S.gid == gidA, "switch back: plane A identity restored")
check(core.S.cfg.floor == 40 and core.rxSensorName() == "AN1" and sawText("RX 4.10V"), "switch back: plane A floor 40 + RX AN1 restored (floor=" .. tostring(core.S.cfg.floor) .. " rx=" .. core.rxSensorName() .. ")")
model.id = function() return { 30, 61 } end; model.name = function() return "WHIP TAIL" end; tick(); tick()
check(core.S.cfg.floor == 33, "switch again: plane B remembers its own floor 33")
model.id = function() return idsA end; model.name = function() return "DLG V220X" end; tick(); tick()
core.setRxSensor(nil); core.S.cfg.floor = floorWas; core.saveConfig(); tick()

print("\n-- model switch fires the template's callout pulse: ignored for 10 s, launch state dropped")
model.id = function() return { 30, 61 } end; model.name = function() return "WHIP TAIL" end; tick(); tick()
local nB = #core.S.launches
SIM.altPeak = 95; SIM.call = 100; tick(); SIM.call = -100; tick()
check(#core.S.launches == nB and lastDiag()[3] == "ignored", "callout pulse right after a model switch is ignored (" .. tostring(lastDiag()[4]) .. ")")
tOff = tOff + 11; tick()
model.id = function() return idsA end; model.name = function() return "DLG V220X" end; tick(); tick()
tOff = tOff + 11; for _ = 1, 4 do tick() end          -- the log is in again

print("\n-- sensor reset after the launch button: wait for the first packet instead of refusing")
while core.loading() do tick() end          -- a throw during a load would wait for it
local nC = #core.S.launches
SIM.fm = 2; tick(); SIM.fm = 3; tick(); SIM.fm = 0; SIM.altPeak = 80; SIM.altAge = -1; tick()
tOff = tOff + 4; tick()
check(#core.S.launches == nC and lastDiag()[3] == "wait", "age -1 just after launch -> wait row, no refusal (" .. tostring(lastDiag()[4]) .. ")")
check(not core.telemetryWarning(), "no on-screen telemetry warning during the reset grace")
SIM.altAge = 100; tOff = tOff + 2; tick()
check(#core.S.launches == nC + 1 and core.S.launches[#core.S.launches].h == 80, "first packet arrives -> throw recorded after the wait")
check((lastDiag()[4] or ""):find("via=fm", 1, true), "diag: deferred capture keeps its trigger name")
core.undo()
SIM.fm = 2; tick(); SIM.fm = 3; tick(); SIM.fm = 0; SIM.altPeak = 70; SIM.altAge = -1; tick()
tOff = tOff + 4; tick(); tOff = tOff + 3; tick()
check(#core.S.launches == nC and lastDiag()[3] == "refused" and (lastDiag()[4] or ""):find("nolink", 1, true), "still -1 after the wait -> refused as no link (" .. tostring(lastDiag()[4]) .. ")")
check(sawText("no telemetry link"), "status says no telemetry link, not stale")
tOff = tOff + 11; tick(); tOff = tOff + 4; tick()   -- past the reset grace, then past the 3 s warning dwell
check(core.telemetryState() == "none" and sawText("no telemetry link"), "main warning line says no telemetry link when never received")
SIM.altAge = 5000; tick(); tOff = tOff + 4; tick()
check(core.telemetryState() == "stale" and sawText("stale telemetry"), "main warning line says stale telemetry when data stopped")
SIM.altAge = 100; tick()

print("\n-- small layout")
drawn = {}; app.paint(640, 360); app.V.screen = 4; app.paint(640, 360)
app.V.screen = 1
check(true, "640x360 paints without error")

print("\n-- FS keys follow page visibility, not focus (pilot's decision 2026-09-17)")
lcd.hasFocus = function() return false end          -- Ethos took focus away (RTN, or ten idle seconds)
drawn = {}; app.paint(640, 360)
check(app.visible(), "a page painted just now counts as on screen, focused or not")
app.pressKey(2)
check(app.V.screen == 4, "FS2 opens Review Log without focus")
app.V.screen = 1
tOff = tOff + 5
check(not app.visible(), "a page not painted for 5 s counts as hidden, so main.lua ignores FS1-4")
lcd.hasFocus = function() return true end

-- A season's worth of data must paint within Ethos's instruction budget.
-- 40 sets of 11 throws (as on a pilot's X20 that hit "Max instructions
-- count reached" with 2.1.0): count VM instructions for one main paint.
print("\n-- paint cost with 40 sets / 440 throws")
do
  core.erase()
  for g = 1, 40 do
    for _ = 1, 11 do throw(100 + g) end
    if g < 40 then core.change() end
  end
  check(core.currentGroup() == 40 and #core.S.launches == 440, "440 throws in 40 sets (" .. tostring(core.currentGroup()) .. ", " .. tostring(#core.S.launches) .. ")")
  app.V.screen = 1
  local count = 0
  debug.sethook(function() count = count + 1 end, "", 100)
  drawn = {}; app.paint(800, 480)
  debug.sethook()
  local instr = count * 100
  check(instr < 12000, "one main-screen paint under 12k VM instructions, well inside Ethos's budget (" .. tostring(instr) .. ")")
  -- a season of power cycles: 30 empty groups above the data (as on the pilot's X20)
  for g = 41, 70 do core.S.events[#core.S.events + 1] = { ts = os.time(), type = "power", grp = g, seq = 9000 + g } end
  core.touch()
  check(core.currentGroup() == 70 and core.beforeGroup() == 40, "empty power-cycle groups skipped to the last set with throws")
  count = 0
  debug.sethook(function() count = count + 1 end, "", 100)
  for scr = 1, 4 do app.V.screen = scr; drawn = {}; app.paint(800, 480) end
  debug.sethook()
  check(count * 100 < 40000, "all four screens painted once under 40k instructions in total (" .. tostring(count * 100) .. ")")
  app.V.screen = 1
end

-- Ethos caps create too: core.init must not parse the log. An X20 Pro on
-- 26.2.0 killed Nice Flight!'s create for that (2026-11-28); this init
-- measured 80k with 440 throws. Reload the 440-throw log from disk.
print("\n-- boot cost with 440 throws: create stays small, wakeup loads the log in slices")
do
  local function count(fn) local n = 0; debug.sethook(function() n = n + 1 end, "", 1); fn(); debug.sethook(); return n end
  local d = io.open("Files/tt_diag.csv", "w")
  for _ = 1, 340 do d:write(os.time() .. ",g1,boot,v2 alt=ok rx=ok fm=ok\n") end
  d:close()
  local nThrows, nEvents = #core.S.launches, #core.S.events
  core.S.ready = false; core.S.diagCount = nil
  local n = count(function() core.init() end)
  check(n < 3000, "create (core.init) with 440 throws and 340 diag rows under 3k (" .. n .. ")")
  -- create touches no file; the first wakeup finds the folder, glider and settings
  n = count(function() core.wakeup() end)
  check(n < 10000, "the first wakeup (folder, glider, settings) under 10k (" .. n .. ")")
  check(core.S.diagCount == 340, "diag rows counted without parsing them (" .. tostring(core.S.diagCount) .. ")")
  check(core.loading() and sawText ~= nil, "the log is still loading after init")
  local worst, steps = 0, 0
  while core.loading() and steps < 200 do
    local w = count(function() core.wakeup() end)
    if w > worst then worst = w end
    steps = steps + 1
  end
  nEvents = nEvents - 30 + 1                    -- without the empty groups put in above, with the power-up
  check(not core.loading() and #core.S.launches == nThrows and #core.S.events == nEvents,
    "loaded in " .. steps .. " wakeups: every throw and event, the power-up event among them ("
    .. #core.S.events .. "/" .. nEvents .. ")")
  check(core.S.events[#core.S.events].type == "power", "the load ends with the power-up event")
  check(worst < 30000, "no load wakeup over 30k (" .. worst .. "; one of them walks the whole log)")
  -- no paint may have to index the season: Ethos cuts a paint off at 20-40k
  local pmax, pwhere = 0, ""
  local function painted(where)
    local w = count(function() drawn = {}; app.paint(800, 480) end)
    if w > pmax then pmax, pwhere = w, where end
  end
  core.S.ready = false; core.init(); painted("start")
  for i = 1, 40 do core.wakeup(); painted("load " .. i) end
  core.recordLaunch(126, "ft"); painted("throw"); core.undo(); painted("undo")
  core.change(); painted("mark"); core.change(); painted("cancel")
  core.change(); core.undo(); painted("undo mark")
  check(pmax < 12000 and #core.S.launches == nThrows, "no paint after a load, a throw, an undo or a mark over 12k (" .. pmax .. ", " .. pwhere .. ")")
  -- a change made before the load is done finishes the load first, so it is never lost
  core.S.ready = false; core.init()
  check(core.loading(), "loading again after a second init")
  local before = #core.S.launches
  core.recordLaunch(125, "ft")
  check(core.loading() and #core.S.held == 1, "a throw during the load waits for it, no whole log read in one go")
  while core.loading() do core.wakeup() end
  tOff = tOff + 2; core.wakeup()
  check(#core.S.launches == nThrows + 1 and core.S.launches[#core.S.launches].h == 38,
    "a throw recorded mid-load lands after the whole log (" .. before .. " -> " .. #core.S.launches .. ")")
  core.undo(); nThrows = #core.S.launches
  app.V.screen = 4
  count(function() app.prepare() end)
  local np = count(function() drawn = {}; app.paint(800, 480) end)
  check(np < 10000, "Review Log paint reads cached rows, under 10k (" .. np .. ")")
  core.recordLaunch(130, "ft"); app.V.screen = 4
  local w = count(function() app.prepare() end)
  check(w > 1000 and #core.S.launches == nThrows + 1, "a new throw rebuilds the rows in wakeup (" .. w .. ")")
  np = count(function() drawn = {}; app.paint(800, 480) end)
  check(np < 10000, "and the next Review Log paint stays cheap (" .. np .. ")")
  app.V.screen = 1
end

-- ---------------------------------------------------------------- Lua RAM (2026-12-01)

print("\n-- Lua RAM: streamed reads, small records, modules loaded on demand")
do
  -- Every file handle goes through a proxy that refuses a non-numeric read
  -- (Ethos rejects them) and counts handles left open.
  local realOpen, open = io.open, 0
  local maxRead, reads = 0, 0
  local failPath                       -- reads of this file fail from the second chunk on
  io.open = function(p, m)
    local f = realOpen(p, m)
    if not f then return nil end
    open = open + 1
    local closed, nRead = false, 0
    return {
      read = function(_, n)
        assert(type(n) == "number", "non-numeric read " .. tostring(n))
        nRead = nRead + 1
        if failPath and p:find(failPath, 1, true) and nRead >= 2 then error("injected read error") end
        if n > maxRead then maxRead = n end
        reads = reads + 1
        return f:read(n)
      end,
      write = function(_, ...) return f:write(...) end,
      close = function() if not closed then closed = true; open = open - 1 end return f:close() end,
    }
  end

  -- A log with CRLF endings, a comment, lines cut by every 2 KB chunk edge and
  -- no newline after the last line: every throw must come back exactly.
  HOSTSTUB.u = "ft"; core.setUnits()     -- the file's own unit, so heights must come back exactly
  while core.loading() do core.wakeup() end
  local gid = core.S.gid
  local f = realOpen("Files/tt_launches.csv", "w")
  local want, ts = {}, 1700000000
  f:write("# comment line\r\n")
  for i = 1, 400 do
    ts = ts + 60
    local h = 100 + (i * 7) % 300
    want[#want + 1] = h
    f:write(string.format("%d,%s,%d,ft,1,ok,%s", ts, gid, h, (i == 400) and "" or "\r\n"))
  end
  f:close()
  f = realOpen("Files/tt_events.csv", "w"); f:close()
  core.S.memLogged = nil                -- as at a power-up (the first one's row is trimmed by now)
  core.S.ready = false; core.init()
  reads = 0
  core.wakeup()
  check(reads <= 2, "the first load slice reads 2 KB chunks for its lines, not the whole 14 KB file (" .. reads .. " reads)")
  local steps = 0
  while core.loading() and steps < 200 do core.wakeup(); steps = steps + 1 end
  local same = (#core.S.launches == #want)
  for i = 1, math.min(#want, #core.S.launches) do
    if core.S.launches[i].h ~= want[i] then same = false end
  end
  check(same, "a CRLF log cut across 2 KB chunks loads every throw exactly (" .. #core.S.launches .. "/" .. #want .. ")")
  check(maxRead == 2048, "files are read 2 KB at a time, never whole (largest read " .. maxRead .. ")")
  check(open == 0, "no file handle left open after the load (" .. open .. ")")

  local r = core.S.launches[1]
  local nf = 0
  for _ in pairs(r) do nf = nf + 1 end
  check(nf == 4 and core.unitOf(r) == "ft" and not r.seed, "a loaded ft throw is a 4-field record (" .. nf .. ")")
  check(diagHas("mem", "lua="), "a mem diag row reports Lua RAM once the log is in")

  -- a read that fails part way loads nothing (as the whole-file read did),
  -- never half a log or the cut-off line as a throw
  failPath = "launches.csv"
  core.S.ready = false; core.init()
  for _ = 1, 20 do core.wakeup() end
  failPath = nil
  check(core.loading() and #core.S.launches == 0 and open == 0,
    "a launches.csv read error part way loads no throws and keeps trying (" .. #core.S.launches .. ")")
  check(diagHas("io_error", "read launches read failed"), "and says so in diag.csv")
  tOff = tOff + 2
  for _ = 1, 50 do core.wakeup() end
  check(#core.S.launches == #want, "it loads by itself once the file reads again")

  -- a model switch half way through a load closes the file it was reading
  core.S.ready = false; core.init()
  core.wakeup(); core.wakeup()     -- the glider and settings, then the first slice
  check(core.loading() and open == 1, "a load in progress holds one file open")
  core.S.ready = false; core.init()
  check(open == 0, "restarting the load closes that file")
  while core.loading() do core.wakeup() end

  -- (main.lua and the loading of modules: coach_test.lua)
  io.open = realOpen
end

print(string.format("\n%s (%d failure%s)", failures == 0 and "ALL PASSED" or "FAILED", failures, failures == 1 and "" or "s"))
os.exit(failures == 0 and 0 or 1)
