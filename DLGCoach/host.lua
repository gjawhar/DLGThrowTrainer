-- DLG Coach host: the part that is neither Throw Trainer nor Nice Flight!.
-- It finds the data folder, brings over the two apps' files on the first run,
-- loads the modules one a wakeup, keeps the settings both modes share, asks
-- once a day which mode to show, and switches between them.
--
-- Both cores are always loaded and always running, so every throw and flight
-- is recorded in both whatever is on screen. Only the mode in use has its
-- drawing and screen code in memory; a switch lets go of the other one's.
--
-- Rule kept throughout: nothing is loaded from storage while the glider is
-- flying (inFlight), so a switch or a unit change asked for in the air waits
-- for the landing.

local APP, BASE = ...
local host = { KEY = APP.KEY, NAME = APP.NAME, VERSION = APP.VERSION }

local MODES = { tt = "Throw Trainer", nf = "Nice Flight!" }
host.MODES = MODES
local MIN_FLIGHT_FT = 25            -- lower than this was a bench press, not a flight

local tt, nf, settings, ask         -- modules that stay loaded (ask: only while asking)
local draw, screen                  -- the mode in use
local set = { mode = "tt" }         -- coach.csv: mode, day, units, theme
local asking = false                -- the question of the day has no answer yet
local want, wantUnits = nil, nil    -- asked for, waiting for the ground
local gen = 0                       -- goes up with every mode loaded; apps follow it
local stage = "folder"              -- what the next start-up wakeup does
local import                        -- first-run copy in progress (import.lua)
local faultText, lastPaintErr
local rebuildForm = false

-- ---------------------------------------------------------------- shared settings

-- Has this moment come? Also when the clock was set back in the meantime.
function host.due(t)
  local now = os.time()
  return not t or now >= t or t - now > 10
end
local due = host.due

function host.units() return set.units or "ft" end
function host.theme() return set.theme or 2 end
function host.name(mode) return MODES[mode] end
function host.mode() return set.mode end
function host.asksFirstTime() return not set.day end
-- Is this the mode the pilot is using, or has just asked for? Each core asks
-- before it makes a sound or buzzes.
function host.shows(mode) return (want or set.mode) == mode end

-- coach.csv is a list of changes, "key,value", the last one counts, so saving
-- only adds. `saved` is what the file says; a value the pilot chose while it
-- couldn't be read differs from it and is kept.
local SHARED = { "mode", "day", "units", "theme" }
local setFiles, setS                -- coach.csv through files.lua, like every other file; and its state
local saved = { mode = set.mode }
local setUnread = false             -- it couldn't be read yet

local function saveSet()
  if not host.dir then return end
  for _, k in ipairs(SHARED) do
    if set[k] ~= saved[k] then
      saved[k] = set[k]
      setFiles.appendRow("coach", { k, tostring(set[k]) })
    end
  end
end

-- Reads SET_SLICE lines a call (a row a day adds up). False (and why) when it
-- can't be read, nil when there is more to come.
local SET_SLICE = 100
local setRead                       -- the read in progress
local function readSet()
  setUnread = true
  host.setRetryAt = os.time() + 5
  local r = setRead or { file = {} }
  if not setRead then r.next, r.close, r.failed = setFiles.openLines("coach") end
  setRead = nil
  local file = r.file
  local function take(line)
    if string.sub(line, -#setFiles.TORN) == setFiles.TORN then return end
    local k, v = string.match(line, "^(%a+),([^,]*)")
    if k == "mode" and MODES[v] or k == "day" or k == "units" and (v == "ft" or v == "m") then file[k] = v
    elseif k == "theme" and tonumber(v) then file.theme = tonumber(v) end
  end
  local more = true
  for _ = 1, SET_SLICE do
    local line = r.next()
    if not line then more = false break end
    take(line)
  end
  if more then setRead, host.setRetryAt = r, 0 return nil end
  local why = r.failed()
  if why and why ~= "missing" then return false, why end
  for _, line in ipairs(setS.unsaved.coach or {}) do take(line) end      -- still waiting to be saved
  setUnread = false
  for _, k in ipairs(SHARED) do
    if set[k] == saved[k] and file[k] ~= nil then set[k] = file[k] end
    saved[k] = file[k]
  end
  saveSet()
  return true, why
end

local function today()
  local ok, d = pcall(os.date, "%Y%m%d", os.time())
  return ok and tostring(d) or tostring(math.floor(os.time() / 86400))
end

-- Until the pilot chooses, the units are those of the first altitude sensor
-- the app sees.
function host.sensorUnit(u)
  if not u or set.units or wantUnits or setUnread then return end
  if stage == "ready" then wantUnits = u else set.units = u; saveSet() end
end

function host.unitsShown() return wantUnits or host.units() end
function host.setUnits(u)
  if u == host.unitsShown() then return end
  wantUnits = u
end

function host.setTheme(v)
  set.theme = v
  tt.S.cfg.theme, nf.S.cfg.theme = v, v
  saveSet()
  lcd.invalidate()
end

function host.rxSource() return ((set.mode == "tt") and tt or nf).S.rxBattSrc end
function host.setRxSensor(name)
  tt.setRxSensor(name)
  nf.setRxSensor(name)
end

-- The other mode's trouble with the card, for the status line of the one in use.
function host.faultOf(mode)
  local c = mode == "tt" and tt or mode == "nf" and nf
  if not c then return nil end
  local text, fault = c.ownStatus()
  return fault and text or nil
end

function host.core(mode) return mode == "tt" and tt or nf end

-- ---------------------------------------------------------------- in the air?

-- True from the launch button until the landing. A flight that has not
-- reached MIN_FLIGHT_FT ten seconds in was a press on the bench.
local function inFlight()
  if not nf then return false end
  local F = nf.S.F
  if F then return F.maxAlt >= MIN_FLIGHT_FT or not F.launchFrozen end
  return nf.S.armed or tt.S.captureAt ~= nil
end
host.inFlight = inFlight

local function status(text)
  local c = host.core(set.mode)
  if c then c.setStatus(text) end
end

-- ---------------------------------------------------------------- modules

local function load(file, ...)
  local f, err = loadfile(BASE .. file)
  if not f then error(err or (file .. " not found")) end
  return f(...)
end

-- The folder that takes a write, or else the one that has this app's files: a
-- card that can be read but not written still shows everything.
local function findFolder()
  local places = { "/scripts/" .. APP.FOLDER .. "/Files/", "SCRIPTS:/" .. APP.FOLDER .. "/Files/", "Files/" }
  for _, d in ipairs(places) do
    local ok, f = pcall(io.open, d .. "probe.tmp", "w")
    if ok and f then
      local wrote, r, err = pcall(f.write, f, "x")
      pcall(f.close, f)
      if os.remove then
        pcall(os.remove, d .. "probe.tmp")
        -- does this firmware say when there simply is no such file? (files.lua)
        local asked, none, text = pcall(io.open, d .. "none.tmp", "r")
        host.errSays = asked and not none and type(text) == "string" and string.find(text, "No such file", 1, true) ~= nil
      end
      if wrote and r ~= false and err == nil then return d end
    end
  end
  for _, d in ipairs(places) do
    local ok, f = pcall(io.open, d .. "imported.csv", "r")
    if ok and f then pcall(f.close, f) return d end
  end
end

local function log(code, detail) if tt then pcall(tt.diag, code, (string.gsub(detail, ",", ";"))) end end
host.log = log

local loading                        -- the mode whose two files are being loaded
local function loadMode(mode)
  draw, screen = nil, nil            -- let go of the other mode first: the two never sit in memory together
  loading = mode
  stage = "draw"
end

-- One step per wakeup: each file is compiled in a tick of its own, and
-- capture starts as soon as the cores are in, before any screen is.
local tries = 0
local late = false                  -- the folder was found after the app had started without it
local function again() tries = tries + 1; host.retryAt = os.time() + 1 end
local TRIES = 5                      -- seconds a card gets to answer before the app starts without it

local STEPS = {
  folder = function()
    host.dir = findFolder()
    if not host.dir and tries < TRIES then again() return end
    tries, stage = 0, "files"
  end,
  files = function()
    host.files = host.files or load("files.lua")
    setS = setS or { dir = host.dir, errSays = host.errSays }
    setS.dir = host.dir
    setFiles = setFiles or host.files(setS, { bases = { "coach" }, noun = "settings",
      who = function() return "" end, setStatus = function() end, log = function(...) return host.log(...) end })
    if host.dir then
      local ok, why = readSet()
      if ok == nil then return end
      -- gone after the first run is odd, but costs no more than one question
      local odd = why == "missing" and tries < 2 and setFiles.fileInfo(host.dir .. "imported.csv")
      if odd or not ok and tries < TRIES then again() return end
      if late and not setUnread then host.sensorUnit(tt.S.altSrc and tt.S.sensorUnit) end
    else
      setUnread = true               -- not chosen yet is something else than not known yet
    end
    tries, stage = 0, "import"
  end,
  import = function()
    if host.dir and not import then import = load("import.lua", host) end
    if import and not import.step(set) then return end
    if import then
      host.imported = import.summary()
      if import.changed then saveSet() end
    end
    import = nil
    stage = "tt"
  end,
  tt = function() tt = tt or load("tt_core.lua", host); tt.init(); if late then tt.setUnits(); tt.cardBack() end stage = "nf" end,
  nf = function() nf = nf or load("nf_core.lua", host); nf.init(); if late then nf.unitsFound(host.units()); nf.cardBack() end late = false; stage = "settings" end,
  settings = function()
    settings = load("settings.lua", host)
    asking = set.day ~= today()
    if host.imported then log("import", host.imported) end
    loadMode(set.mode)
  end,
  draw = function() draw = load(loading .. "_draw.lua", host.core(loading)); stage = "screen" end,
  screen = function()
    screen = load(loading .. "_screen.lua", host.core(loading), draw, settings)
    if asking and not ask then ask = load("ask.lua", host) end
    gen, loading = gen + 1, nil
    stage = "ready"
  end,
}

local function step()
  host.retryAt = nil
  local ok, err = pcall(STEPS[stage])
  if ok then
    faultText = nil
  else
    faultText = tostring(err)
    host.retryAt = os.time() + 2
    log("load_error", stage .. " " .. faultText)
  end
end

-- ---------------------------------------------------------------- the question

-- The answer for today. Taken from a pick, or from a launch: nobody is asked
-- in the air, the mode used last opens and stays.
local function answer(mode, launched)
  asking, ask = false, nil
  set.day = today()
  if setUnread and not launched then saved.mode = nil end    -- a pick counts, whatever the file turns out to say
  if mode ~= set.mode then want = mode else want = nil; saveSet() end
  log("mode", MODES[mode])
  lcd.invalidate()
end
host.answer = answer

local waitingSaid                   -- the mode the pilot was told opens after landing

local function questionShown(w, h)
  return asking and ask and stage == "ready" and ask.fits(w, h) and not inFlight()
end

function host.requestSwitch(mode) want, waitingSaid = mode, nil end

-- ---------------------------------------------------------------- widget

-- FS1-FS4, read once for both modes. They act on the page that is on screen
-- (painted in the last two seconds), whether or not it holds focus.
local FS_CATEGORY = rawget(_G, "CATEGORY_FUNCTION_SWITCH") or 12
local fs, fsPrev, fsAt, fsHit, fsHitAt = {}, {}, 0, nil, 0
local function pollFS()
  local now = os.time()
  if now ~= fsAt and not (fs[1] and fs[2] and fs[3] and fs[4]) then
    fsAt = now
    for i = 1, 4 do
      if not fs[i] then
        local ok, src = pcall(system.getSource, { category = FS_CATEGORY, member = i - 1 })
        if ok then fs[i] = src end
      end
    end
  end
  for i = 1, 4 do
    local ok, v = false, nil
    if fs[i] then ok, v = pcall(fs[i].value, fs[i]) end
    if ok and type(v) == "number" then
      if fsPrev[i] and fsPrev[i] <= 0 and v > 0 then fsHit, fsHitAt = i, now end
      fsPrev[i] = v
    end
  end
  if fsHit and now - fsHitAt > 1 then fsHit = nil end
end

local apps = setmetatable({}, { __mode = "k" })       -- every widget's app, by widget
local function leaveForms()
  for _, app in pairs(apps) do if app.leaveForm then app.leaveForm() end end
end

local function appOf(widget)
  if widget.gen ~= gen and screen then
    widget.app = screen.new({ keys = { "CHANGE", "LOG", false, "CONFIG" }, needsFocus = true })
    widget.gen = gen
    apps[widget] = widget.app
  end
  return screen and widget.app or nil
end

local lastModel
local function followModel()
  local ok, n = pcall(model.name)
  if ok and n ~= lastModel then
    if lastModel then fs, fsPrev = {}, {} end
    lastModel = n
  end
end

-- One voltage sensor for both modes: a pilot who had picked one for this plane
-- in only one of the two apps keeps that pick. In memory; choosing a source in
-- settings writes it for both.
local rxFor
local function shareRxSensor()
  local name = tt.S.name
  if rxFor == name or not tt.S.gid or tt.S.cfgPending or nf.S.cfgPending or nf.S.model == nil then return end
  rxFor = name
  local a, b = tt.rxSensorName(), nf.rxSensorName()
  if a == b then return end
  if a == "RxBatt" then tt.S.cfg.rxSensor = b; tt.resolveRxSource()
  else nf.S.cfg.rxSensor = a; nf.resolveRxSource() end
end

local pickedAt                      -- when a mode was opened (see host.event)
local function applyRequests(widget)
  if not (want or wantUnits) then waitingSaid = nil return end
  if inFlight() then
    if want and want ~= set.mode and waitingSaid ~= want then
      waitingSaid = want
      leaveForms()
      status(MODES[want] .. " opens after you land")
      pickedAt = os.time()
    end
    return
  end
  if wantUnits then
    set.units, wantUnits = wantUnits, nil
    saveSet()
    tt.setUnits()
    nf.setUnits(set.units)
    rebuildForm = true
  end
  if want then
    local mode = want
    want, waitingSaid = nil, nil
    if mode ~= set.mode then
      leaveForms()
      host.core(mode).S.recap = nil          -- an old recap must not greet the pilot
      set.mode = mode
      saveSet()
      loadMode(mode)
      pickedAt = os.time()
    end
  end
end

function host.wakeup(widget)
  if stage ~= "ready" then
    if due(host.retryAt) then step() end
    lcd.invalidate()
  end
  followModel()
  -- each in its own pcall: a fault in one must not stop the other recording
  if tt then
    tt.S.wait = nf and nf.S.load and nf.S.load.stage == "card"        -- both modes' settings come before either log
    local ok, err = pcall(tt.wakeup)
    if not ok then host.fault("tt wakeup", tostring(err)) end
  end
  if nf then
    nf.S.hold = tt.loading() and not (nf.S.load and nf.S.load.stage == "card")    -- one log at a time
    local ok, err = pcall(nf.wakeup)
    if not ok then host.fault("nf wakeup", tostring(err)) end
  end
  pollFS()
  if stage ~= "ready" then return end

  if not inFlight() then
    if not host.dir and due(host.dirRetryAt) then
      host.dirRetryAt = os.time() + 5
      host.dir = findFolder()
      if host.dir then late, stage = true, "files" return end
    end
    if host.dir then setFiles.pollUnsaved() end
    if host.dir and setUnread and due(host.setRetryAt) then
      local before = host.units()
      if readSet() and host.units() ~= before then tt.setUnits(); nf.unitsFound(host.units()) end
      if not setUnread and tt.S.altSrc then host.sensorUnit(tt.S.sensorUnit) end     -- none saved: the sensor's
    end
  end
  shareRxSensor()
  if asking and (tt.S.sessionLaunches > 0 or #tt.S.held > 0 or (nf.S.F and nf.S.F.maxAlt >= MIN_FLIGHT_FT)) then
    answer(set.mode, true)
  end
  applyRequests(widget)
  if stage ~= "ready" then return end

  local app = appOf(widget)
  local w, h = lcd.getWindowSize()
  local now = os.time()
  local seen = widget.paintAt and now - widget.paintAt <= 2
  if fsHit and seen then
    local i = fsHit
    fsHit = nil
    if questionShown(w, h) then ask.press(i)
    elseif app.fits(w, h) then app.pressKey(i) end
  end
  if rebuildForm then
    rebuildForm = false
    for _, a in pairs(apps) do
      if a.V.inForm then form.clear(); settings.build() break end
    end
  end
  if app.prepare then app.prepare() end
  if draw.graphPrepare and draw.graphPrepare() then lcd.invalidate() end
  -- Ethos drops a widget's focus after ten idle seconds; on a list being read
  -- it is held, so the wheel keeps working
  if app.scrolls and app.scrolls() and lcd.hasFocus and lcd.resetFocusTimeout and lcd.hasFocus()
     and (not widget.focusHeldAt or now - widget.focusHeldAt >= 5) then
    widget.focusHeldAt = now
    lcd.resetFocusTimeout()
  end
  if questionShown(w, h) then
    if widget.paintAt ~= now or ask.dirty then lcd.invalidate() end
  elseif not app.needsPaint or app.needsPaint() then
    lcd.invalidate()
  end
end

local function paintMessage(w, h, lines)
  lcd.color(lcd.RGB(246, 246, 248))
  lcd.drawFilledRectangle(0, 0, w, h)
  lcd.font(FONT_S)
  local _, th = lcd.getTextSize("8")
  for i, l in ipairs(lines) do
    lcd.color(i == 1 and lcd.RGB(20, 20, 22) or lcd.RGB(110, 110, 116))
    lcd.drawText(8, 8 + (i - 1) * (th + 6), l)
  end
end

function host.paint(widget, w, h)
  widget.paintAt = os.time()
  if import and import.problem and import.problem() then
    paintMessage(w, h, import.problem())
    return
  end
  local app = stage == "ready" and appOf(widget)
  if not app then
    paintMessage(w, h, { APP.NAME, faultText and ("can't load: " .. string.sub(faultText, -60)) or "loading" })
    return
  end
  if questionShown(w, h) then ask.paint(w, h, draw, set.mode) else app.paint(w, h) end
end

function host.event(widget, category, value, x, y)
  if import and import.event then return import.event(value) end
  if stage ~= "ready" then return false end
  -- The ENTER that opened this mode, or a second one from an impatient thumb,
  -- must not press MARK on the page it opened (seen in the simulator, 2026-12-25).
  if pickedAt then
    if os.time() - pickedAt >= 2 or os.time() < pickedAt then pickedAt = nil
    elseif category == EVT_KEY then return true end
  end
  local app = appOf(widget)
  local w, h = lcd.getWindowSize()
  if questionShown(w, h) then return ask.event(value, x, y, category) end
  if not app.fits(w, h) then return false end
  return app.event(value, x, y, category)
end

function host.menu(widget)
  if stage ~= "ready" then return {} end
  local app = appOf(widget)
  local items = {}
  if app.open then items[1] = { "Stats", function() app.open("stats") end } end
  items[#items + 1] = { APP.NAME .. " settings", function() app.openConfig() end }
  return items
end

-- ---------------------------------------------------------------- faults

function host.fault(what, err)
  status(what .. ": " .. err)
  if host.lastFault ~= err then host.lastFault = err; log("fault", what .. " " .. err) end
end

function host.paintError(err)
  if lastPaintErr ~= err then lastPaintErr = err; log("painterr", err) end
end

return host
