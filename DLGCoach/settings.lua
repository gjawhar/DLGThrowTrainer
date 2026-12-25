-- DLG Coach settings, one page for both modes, built with the native Ethos
-- form API. The mode in use has its own section; Units, Theme and the RX
-- voltage sensor belong to both. Stays loaded, so opening it reads nothing.

local host = ...
local settings = {}
local onErase, focusSaid

local function num(core, line, min, max, key, suffix, step)
  local f = form.addNumberField(line, nil, min, max,
    function() return core.S.cfg[key] end,
    function(v) core.S.cfg[key] = v core.saveConfig() end)
  if suffix then f:suffix(suffix) end
  if step then f:step(step) end
end

-- MOM_LAUNCH fires on every throw: on CHANGE it would open a new set with
-- each launch.
local function switchField(core, line, key)
  form.addSourceField(line, nil,
    function() return core.S.sw[key] end,
    function(v)
      if v and core.S.launchSrc then
        local a, b = pcall(function() return v:name() end)
        local c, d = pcall(function() return core.S.launchSrc:name() end)
        if a and c and b == d then core.setStatus("cannot use MOM_LAUNCH") return end
      end
      core.setSwitch(key, v)
    end)
end

local function choice(line, options, get, put)
  form.addChoiceField(line, nil, options, get, put)
end

local function modeRows(core, mode, u, m)
  local panel = form.addExpansionPanel(host.name(mode))
  if mode == "tt" then
    num(core, panel:addLine("Minimum height"), 0, m and 200 or 650, "floor", u)
    num(core, panel:addLine("Comparison window"), 3, 200, "window", "throws")
  else
    num(core, panel:addLine("Height"), m and 30 or 100, m and 1000 or 3000, "niceHeight", u, m and 10 or 50)
    num(core, panel:addLine("Time"), 1, 60, "niceTimeMin", "min")
    form.addStaticText(panel:addLine("A flight is nice when it beats EITHER value"), nil, "")
  end
end

local function moreRows(core, mode, u, m)
  local panel = form.addExpansionPanel("More " .. host.name(mode) .. " settings")
  panel:open(false)
  if mode == "tt" then
    switchField(core, panel:addLine("CHANGE switch"), "changeSwitch")
    switchField(core, panel:addLine("UNDO switch"), "undoSwitch")
    num(core, panel:addLine("Bars (0 = auto)"), 0, 12, "bars")
  else
    choice(panel:addLine("Alerts (sound + vibration)"), { { "On", 1 }, { "Off", 0 } },
      function() return core.S.cfg.alerts end,
      function(v) core.S.cfg.alerts = v core.saveConfig() end)
    num(core, panel:addLine("Climb size (count + graph)"), m and 10 or 25, m and 300 or 1000, "climb", u, m and 5 or 25)
    num(core, panel:addLine("Landing needs altitude under"), m and 5 or 10, m and 100 or 300, "landAlt", u, m and 5 or 10)
    -- shown only in the simulator: matches the flight clock to a macro's speed
    if core.isSimulator() then
      choice(panel:addLine("Simulator time scale"), { { "1x (normal)", 1 }, { "4x", 4 }, { "8x", 8 }, { "16x", 16 } },
        function() return core.S.cfg.timeScale or 1 end,
        function(v) core.S.cfg.timeScale = v core.saveConfig() end)
    end
  end
  -- 0 switches the check off; meant for the simulator, where injected frames
  -- don't keep the sensor's age fresh
  num(core, panel:addLine("Stale telemetry limit (0=off)"), 0, 30, "stale", "s")
end

local function dataRows(core, mode)
  local panel = form.addExpansionPanel("Data")
  panel:open(false)
  local a, b = core.counts()
  local line = panel:addLine("Recorded")
  if mode == "tt" then
    form.addStaticText(line, nil, string.format("%d throws, %d changes", a, b))
    form.addButton(panel:addLine("Seed sample data"), nil,
      { text = "Seed 10 @ 60-95", press = function() core.seedDemo(10, 60, 95) end })
    line = panel:addLine("Erase this glider's throws")
  else
    form.addStaticText(line, nil, string.format("%d flights, %d badges", a, b))
    form.addButton(panel:addLine("Sample data"), nil,
      { text = "Add samples", press = function() core.seedDemo() end })
    line = panel:addLine("Erase all flights and badges")
  end
  form.addButton(line, nil, { text = "Erase...", press = function() if onErase then onErase() end end })
end

-- eraseDialog comes from the mode's screen; a rebuild keeps the last one.
function settings.build(eraseDialog)
  onErase = eraseDialog or onErase
  local mode = host.mode()
  local other = mode == "tt" and "nf" or "tt"
  local core = host.core(mode)
  local u = host.units()
  local m = u == "m"

  local switch = form.addTextButton(form.addLine("Mode: " .. host.name(mode)), nil, "Switch to " .. host.name(other),
    function() host.requestSwitch(other) return true end)

  modeRows(core, mode, u, m)

  local panel = form.addExpansionPanel("Both modes")
  choice(panel:addLine("Units"), { { "ft", 1 }, { "m", 2 } },
    function() return host.unitsShown() == "m" and 2 or 1 end,
    function(v) host.setUnits(v == 2 and "m" or "ft") end)
  choice(panel:addLine("Theme"), { { "Night", 1 }, { "Day", 2 } }, host.theme, host.setTheme)
  -- kept by name: a source object does not survive a reboot
  form.addSourceField(panel:addLine("RX voltage source"), nil, host.rxSource, function(v)
    if v == nil then host.setRxSensor(nil) return end
    local ok, n = pcall(function() return v:name() end)
    if ok and type(n) == "string" and n ~= "" then host.setRxSensor(n)
    else core.setStatus("could not read that source's name") end
  end)

  moreRows(core, mode, u, m)
  dataRows(core, mode)

  -- Text buttons, not static text: a form only scrolls to follow focus, and
  -- static text can't take it, so on a short screen the rows were out of reach.
  panel = form.addExpansionPanel("About - " .. host.NAME .. " " .. host.VERSION)
  panel:open(false)
  local function info(label, text)
    form.addTextButton(panel:addLine(label), nil, tostring(text), function() return true end)
  end
  info("Version", host.VERSION)
  info("Glider", host.core("tt").S.name)
  info("Altitude sensor", host.core("tt").S.sensorUnit)
  info("Storage", host.dir or "unavailable")

  -- CFG, then ENTER switches: without this the first ENTER only wakes the page up
  local ok, err = pcall(function() switch:focus() end)
  if not ok and not focusSaid then focusSaid = true; host.log("focus", tostring(err)) end
end

return settings
