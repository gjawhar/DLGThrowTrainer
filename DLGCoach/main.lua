-- DLG Coach: Throw Trainer and Nice Flight! in one widget.
--
-- Ethos runs every installed main.lua at power-up, on every model, so this
-- file only registers the widget. host.lua loads on the first create and
-- brings in the rest a file at a time from wakeup.
--
-- The app's name, widget key and folder are set here and nowhere else in the
-- app (tools/make_coach_zip.py reads them from this file).
local APP = { NAME = "DLG Coach", KEY = "dlgcoch", FOLDER = "DLGCoach", VERSION = "1.0.0" }

local host, loadError, triedAt = nil, nil, nil
-- Absolute folders first: a relative path inside a callback may not resolve
-- against this script's folder. The file found must also say it is this app.
local DIRS = { "/scripts/" .. APP.FOLDER .. "/", "SCRIPTS:/" .. APP.FOLDER .. "/", "" }

local function loadHost()
  if host then return true end
  local now = os.time()
  if triedAt and now >= triedAt and now - triedAt < 5 then return false end
  triedAt = now
  for _, d in ipairs(DIRS) do
    local f, err = loadfile(d .. "host.lua")
    if f then
      local ok, mod = pcall(f, APP, d)
      if ok and type(mod) == "table" and mod.KEY == APP.KEY then
        host, loadError = mod, nil
        return true
      end
      loadError = ok and "not this app's files" or tostring(mod)
    elseif not loadError then
      loadError = tostring(err)
    end
  end
  return false
end

local function paintError(what, err)
  local w, h = lcd.getWindowSize()
  lcd.color(lcd.RGB(30, 10, 10))
  lcd.drawFilledRectangle(0, 0, w, h)
  lcd.color(lcd.RGB(240, 90, 70))
  lcd.drawText(4, 4, APP.NAME .. " " .. what)
  lcd.drawText(4, 22, string.sub(tostring(err or "loading"), 1, 60))
end

local function create()
  loadHost()
  return {}
end

local function paint(widget)
  if not host then paintError("failed to load:", loadError) return end
  local ok, err = pcall(host.paint, widget, lcd.getWindowSize())
  if not ok then
    paintError("error (paint):", err)
    pcall(host.paintError, tostring(err))
  end
end

-- Runs on every screen page of the model: throws and flights are recorded
-- while another page is showing.
local function wakeup(widget)
  if not host and not loadHost() then lcd.invalidate() return end
  if not widget then return end
  local ok, err = pcall(host.wakeup, widget)
  if not ok then pcall(host.fault, "wakeup error", tostring(err)); lcd.invalidate() end
end

local function event(widget, category, value, x, y)
  if not host or not widget then return false end
  if lcd.isSwiping and lcd.isSwiping() then return false end
  if lcd.hasFocus and not lcd.hasFocus() then return false end
  local ok, handled = pcall(host.event, widget, category, value, x, y)
  if not ok then pcall(host.fault, "event error", tostring(handled)) return true end
  if handled and lcd.resetFocusTimeout then pcall(lcd.resetFocusTimeout) end
  return handled
end

local function menu(widget)
  if not host then return {} end
  local ok, items = pcall(host.menu, widget)
  return ok and items or {}
end

-- No `configure` entry on purpose: Ethos opens a widget's configure page the
-- moment it is added to a screen, which looked like the app starting on its
-- settings (Nice Flight! feedback #1). Settings are on the CFG key and in the
-- long-press menu.
local function init()
  system.registerWidget({ key = APP.KEY, name = APP.NAME, create = create, paint = paint,
                          wakeup = wakeup, event = event, menu = menu, title = false })
end

return { init = init }
