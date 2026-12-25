-- ThrowTrainer 1.4.0 -- DLG throw height trainer for FrSky Ethos.
--
-- Widget-only. A full-screen System Tool used to be registered alongside the
-- widget (see project history for why: FrSky's own lazy-loading example
-- registers both from one main.lua, and that pattern worked fine here too),
-- but it's been removed -- the widget is the only surface now, reached from
-- a model screen or its own configure()/menu() routes, never from the
-- System menu. Test mode (the bench-only fabricated-data driver) has also
-- been removed now that real capture is confirmed working end to end --
-- see project history if it's ever needed again for future development.
--
-- loadfile with a relative path resolves against this script's own folder
-- and is the pattern FrSky uses in its shipped scripts.

--
-- The four modules load on the first create, configure or menu call, not
-- when this file runs. Ethos runs every installed script's main.lua at
-- power-up, so loading them here kept ~200 KB of compiled code in Lua RAM on
-- every model, including the ones with no Throw Trainer screen. On an X20 Pro
-- (26.2.0) with Nice Flight!, Wingman and Throw Trainer installed, Ethos
-- killed Lua for "too much RAM" (2026-12-01). Loading costs ~500 VM
-- instructions, well inside create's budget.
local core, draw, config, screen
local loadError, loadTriedAt = nil, nil
-- Absolute folders first: a relative path inside a callback may not resolve
-- against this script's folder, and NiceFlt, ThrowTrn and Wingman all ship a
-- core.lua. The core found must also say it is this app (core.APP).
local DIRS = { "/scripts/ThrowTrn/", "SCRIPTS:/ThrowTrn/", "" }

local function loadModules()
  if screen then return true end
  local now = os.time()
  if loadTriedAt and now >= loadTriedAt and now - loadTriedAt < 5 then return false end
  loadTriedAt = now
  local ok, err = pcall(function()
    local base, c, firstErr
    for _, d in ipairs(DIRS) do
      local f, e = loadfile(d .. "core.lua")
      if f then
        local okC, mod = pcall(f)
        if okC and type(mod) == "table" and mod.APP == "thrwtrn" then base, c = d, mod break end
        e = okC and ("not this app's core.lua in '" .. d .. "'") or mod
      end
      if f then firstErr = e else firstErr = firstErr or e end   -- a file that exists says more
    end
    if not c then error(firstErr or "core.lua not found") end
    local d = assert(loadfile(base .. "draw.lua"))(c)
    local cf = assert(loadfile(base .. "config.lua"))(c, d)
    local sc = assert(loadfile(base .. "screen.lua"))(c, d, cf)
    core, draw, config, screen = c, d, cf, sc
  end)
  if not ok then loadError = tostring(err) return false end
  loadError = nil
  return true
end

-- What a cell shows when the modules could not be loaded.
local function paintLoadError(w, h)
  lcd.color(lcd.RGB(30, 10, 10))
  lcd.drawFilledRectangle(0, 0, w, h)
  lcd.color(lcd.RGB(240, 90, 70))
  lcd.drawText(4, 4, "Throw Trainer failed to load:")
  lcd.drawText(4, 22, string.sub(loadError or "loading", 1, 60))
end

-- ---------------------------------------------------------------- widget

-- Sized to a full model screen page, the widget shows the full app surface.
-- Sized down into a cell alongside other widgets, it falls back to the
-- compact read-out, because soft keys and a log page cannot be made legible
-- in a quarter cell.
--
-- CONFIG key re-added 2026-09 at the pilot's request (reaching settings by
-- backing out of the widget was too much friction). An earlier attempt at
-- this same thing crashed on a widget-hosted model screen -- form-building
-- from a widget's own event handler, not from its dedicated configure()
-- callback, took wakeup() down with it, which silently stopped real
-- capture too. This needs a from-scratch re-verification on real hardware
-- (not just the simulator) before it ships: press CFG, confirm the form
-- opens and closes cleanly, then confirm a throw still gets recorded
-- afterward -- a capture outage here is invisible until someone notices
-- their throws stopped counting.
-- pcall-wrapped for the same reason wakeup/paint already are: if core.init()
-- throws here, this whole function used to abort before ever reaching the
-- `return`, which meant Ethos never got a proper widget instance back and
-- every later paint fell through to the bare draw.widget() branch with an
-- uninitialized core -- S.launches still {}, S.ready still false forever
-- (wakeup's very first line is "if not S.ready then return end", so nothing
-- downstream, including real capture, ever runs again for that boot). That
-- produces exactly a permanently-empty-looking widget regardless of what's
-- actually on disk. core.wakeup() below also retries init on every wakeup
-- until it succeeds, so a transient failure at boot can still self-heal.
local APP_OPTS = {
  -- UNDO removed 2026-09-09 -- MARK's own toggle already cancels a
  -- pending change; "remove the last throw/mark outright" moved into
  -- Review Log instead of staying a dedicated key. That freed FS4,
  -- given back the same day to CHANGES -- a manual way into the Setup
  -- Change Detected screen (see screen.lua's KEY_LABEL and activate())
  -- so a pilot can view/edit current setup deltas without an actual
  -- pending change to trigger it first. All four FS1-FS4 now map to a
  -- real key -- see screen.lua's KEY_SLOTS.
  keys       = { "CHANGE", "LOG", "CONFIG", "SETUP" },
  dialogs    = false,
  needsFocus = true,    -- keys are dimmed until the widget has focus
}

local function widgetCreate()
  if not loadModules() then return {} end
  local ok, err = pcall(core.init)
  if not ok then core.setStatus("init error: " .. tostring(err)) end
  return { app = screen.new(APP_OPTS) }
end

-- Whether the cell is big enough for the full surface is screen.lua's own
-- judgement, so the widget asks rather than repeating the rule. The surface
-- falls back to the compact read-out by itself when it does not fit.
--
-- Both this and widgetWakeup below are pcall-wrapped: wakeup drives real
-- capture in the background on every screen (see the earlier discussion of
-- Ethos's widget scheduling), so an uncaught error there is the likely
-- cause of both a silent capture outage and a persistent system-wide error
-- icon. Catching it surfaces the actual message instead of guessing.
local function widgetPaint(widget)
  local w, h = lcd.getWindowSize()
  if not screen then paintLoadError(w, h) return end
  local ok, err = pcall(function()
    if widget and widget.app then
      widget.app.paint(w, h)
    else
      draw.widget(w, h)
    end
  end)
  if not ok then
    lcd.color(lcd.RGB(30, 10, 10))
    lcd.drawFilledRectangle(0, 0, w, h)
    lcd.color(lcd.RGB(240, 90, 70))
    lcd.drawText(4, 4, "Throw Trainer error (paint):")
    lcd.drawText(4, 22, tostring(err))
  end
end

local function widgetWakeup(widget)
  if not screen then
    -- create could not load the modules (a bad copy, a busy card): retry
    -- every few seconds, and build the app once they are in
    if loadModules() and widget then
      local okI, errI = pcall(core.init)
      if not okI then core.setStatus("init error: " .. tostring(errI)) end
      local okA, app = pcall(screen.new, APP_OPTS)
      if okA then widget.app = app end
    end
    lcd.invalidate()
    return
  end
  if widget and not widget.app then
    local okA, app = pcall(screen.new, APP_OPTS)
    if okA then widget.app = app end
  end
  if widget and widget.app then pcall(widget.app.act) end      -- keys first, then a throw
  local ok, err = pcall(core.wakeup)
  if not ok then core.setStatus("wakeup error: " .. tostring(err)) end

  -- Hardware FS1-FS4, mirroring the on-screen key row 1:1. They act whenever
  -- this widget's page is the one ON SCREEN (screen.visible: painted in the
  -- last two seconds), not only while it holds focus -- the pilot's decision
  -- 2026-09-17 for both apps. The earlier focus gate (his request, 2026-09)
  -- existed so a bumped FS switch could not act on a Throw Trainer nobody was
  -- looking at; visibility covers that, without the keys going dead every
  -- time Ethos takes focus away (each RTN press, and after ten idle seconds).
  local ok2, fs = pcall(core.pollFS)
  if ok2 and fs and widget and widget.app and widget.app.visible()
     and widget.app.fits(lcd.getWindowSize()) then
    local ok3, err3 = pcall(widget.app.pressKey, fs)
    if not ok3 then core.setStatus("FS error: " .. tostring(err3)) end
  end
  -- heavy per-screen rebuilds (Review Log rows) happen here, not in paint
  if widget and widget.app and widget.app.prepare then pcall(widget.app.prepare) end

  lcd.invalidate()
end

-- Input is accepted only when the widget holds focus, which the pilot grants
-- deliberately and Ethos releases again after ten idle seconds. That is what
-- makes an interactive widget safe: recording cannot be altered by a stray
-- touch, because an unfocused widget consumes nothing.
--
-- Swipes are passed straight through, so paging between model screens still
-- works while the widget is focused.
local function widgetEvent(widget, category, value, x, y)
  if not widget or not widget.app then return false end
  -- Only the full surface has keys to press; a compact cell stays a read-out.
  if not widget.app.fits(lcd.getWindowSize()) then return false end
  if lcd.isSwiping and lcd.isSwiping() then return false end
  if lcd.hasFocus and not lcd.hasFocus() then return false end

  -- pcall-wrapped: this is where the new, least-verified code lives (touch
  -- hit-testing, and CONFIG's form-building -- see the crash history noted
  -- above widgetCreate). An error here should not propagate and silently
  -- take wakeup()/real capture down with it.
  --
  -- category is what lets screen.lua tell a touch (EVT_TOUCH, with
  -- TOUCH_START/TOUCH_END phases in value) from a key (EVT_KEY); a tap
  -- arrives as two calls and only the TOUCH_END one acts.
  local ok, handled = pcall(widget.app.event, value, x, y, category)
  if not ok then
    core.setStatus("event error: " .. tostring(handled))
    return true
  end
  -- Any key we act on is also activity, so the focus timeout restarts and the
  -- widget does not drop focus mid-interaction.
  if handled and lcd.resetFocusTimeout then pcall(lcd.resetFocusTimeout) end
  return handled
end

-- The standard Ethos place for widget settings, reachable from the screen
-- editor whether or not any throws exist. screen.confirmErase is a module-
-- level function (not tied to any particular screen.new() instance), so
-- this shares exactly the same erase confirmation as the widget's own CFG
-- key (screen.lua's activate()) -- one implementation, not two that can
-- drift.
--
-- pcall-wrapped: this was the one remaining place in the app calling
-- something that can fail without any error protection. If config.build()
-- throws, Ethos was silently falling back to the normal widget view with no
-- indication anything went wrong -- tapping "Throw Trainer settings" and
-- landing right back on "waiting for a throw" with nothing else showing.
-- Now the failure is at least visible: the error goes to the status line,
-- which the next widget paint (including the empty-state screen) displays.
local function widgetConfigure(widget)
  if not loadModules() then lcd.invalidate() return end
  local ok, err = pcall(function()
    core.init()
    config.build(screen.confirmErase)
  end)
  if not ok then
    core.setStatus("config error: " .. tostring(err))
    lcd.invalidate()
  end
end

-- A second route to settings, from the widget's own menu, for pilots who look
-- there first. Same form again.
local function widgetMenu(widget)
  return {
    { "Throw Trainer settings", function() widgetConfigure(widget) end },
  }
end

-- ---------------------------------------------------------------- register

local function init()
  system.registerWidget({
    key       = "thrwtrn",
    name      = "Throw Trainer",
    create    = widgetCreate,
    paint     = widgetPaint,
    wakeup    = widgetWakeup,
    event     = widgetEvent,
    configure = widgetConfigure,
    menu      = widgetMenu,
    title     = false,
  })
end

return { init = init }
