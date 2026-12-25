-- DLG Coach on the FrSky simulator: flies made-up flights on a made-up model
-- and takes pictures. run.py writes PART above this text and starts it.
--   stick 0 = launch button (Launch mode), stick 1 = Zoom, stick 2 = Landing
local DIR = "/documents/"
local ZOOM, LAND = 2, 1                      -- setAnalog counts sticks 1 and 2 the other way round
local alt = 0                                -- metres
local function frames(seconds)
  for _ = 1, math.floor(seconds / 0.05) do
    for _, f in ipairs({ { 0xF101, 90 }, { 0xF010, 100 }, { 0x0100, math.floor(alt * 100) }, { 0xF104, 790 } }) do
      simulator.injectSPortFrame({ module = 0, band = 0, rx = 0, physId = 0x1A, primId = 0x10, appId = f[1], value = f[2] })
    end
    simulator.sleep(0.05)
  end
end
local function shot(name)
  simulator.resetBacklightTimer(); frames(1.2)
  simulator.screenshot(DIR .. name .. ".png")
end
local function say(...) print("QA coach", ...) end
local function readings()
  local function v(q)
    local ok, s = pcall(system.getSource, q)
    if not ok or not s then return "none" end
    local a, b = pcall(s.value, s); local c, d = pcall(s.age, s)
    return tostring(a and b) .. "/" .. tostring(c and d)
  end
  say("mode", v({ category = CATEGORY_FLIGHT, member = 0 }), "alt", v({ category = CATEGORY_TELEMETRY_SENSOR, name = "Altitude" }),
      "launch", v({ category = CATEGORY_LOGIC_SWITCH, name = "MOM_LAUNCH" }), "sticks", v({ category = CATEGORY_ANALOG, member = 0 }), v({ category = CATEGORY_ANALOG, member = 1 }), v({ category = CATEGORY_ANALOG, member = 2 }),
      "zoom", v({ category = CATEGORY_LOGIC_SWITCH, name = "ZOOM_MODE" }), "landing", v({ category = CATEGORY_LOGIC_SWITCH, name = "LANDING_MODE" }),
      "rx", v({ category = CATEGORY_TELEMETRY_SENSOR, name = "RxBatt" }))
end
local function memory(where)
  local t = {}
  local ok, m = pcall(function() return system.getMemoryUsage() end)
  if ok and type(m) == "table" then for k, x in pairs(m) do t[#t + 1] = k .. "=" .. tostring(x) end end
  table.sort(t)
  say("memory", where, "lua", math.floor(collectgarbage("count")), table.concat(t, " "))
end
-- height and top in metres, seconds in the air; mid() runs at the top, held() with the launch button down
local function fly(height, top, seconds, mid, held)
  alt = 0; simulator.setAnalog(0, 100); frames(2); readings()
  if held then held() end
  simulator.setAnalog(ZOOM, 100); simulator.setAnalog(0, 0)
  for i = 1, 10 do alt = height * i / 10; frames(0.2) end
  readings()
  simulator.setAnalog(ZOOM, 0); frames(5)
  for i = 1, 10 do alt = height + (top - height) * i / 10; frames(seconds / 20) end
  readings()
  if mid then mid() end
  for i = 1, 10 do alt = top * (1 - i / 10); frames(seconds / 20) end
  simulator.setAnalog(LAND, 100); frames(2); readings(); frames(3); simulator.setAnalog(LAND, 0); frames(2)
end
for i = 0, 2 do simulator.setAnalog(i, 0) end
PARTS = {
  start = function() frames(40); memory("ready"); shot("1-question") end,
  pick = function() simulator.press("FS3"); frames(4); shot("2-nice-flight") end,
  flight = function() fly(35, 130, 60, function() shot("3-in-the-air") end); shot("4-recap"); frames(12); memory("after a flight") end,
  switch = function()
    simulator.press("FS4"); frames(3); shot("5-settings")
    -- the first ENTER gives the page Ethos's focus (it has none yet), the next one presses the button
    simulator.press("ENTER"); frames(1); simulator.press("ENTER"); frames(4); shot("6-throw-trainer")
  end,
  change = function()                         -- the pilot moves the rudder offset, then throws
    local v = system.getSource("V_RudOffset")
    say("rudder offset", tostring(v and pcall(v.value, v, 12)), tostring(v and v:value()))
    fly(38, 45, 16, nil, function() shot("6b-change-sensed") end)
    frames(6); shot("6c-change-marked")
    simulator.press("FS3"); frames(2); shot("6d-fs3-does-nothing")
  end,
  inair = function()
    fly(40, 60, 30, function()
      simulator.press("FS4"); frames(2); simulator.press("ENTER"); frames(1); simulator.press("ENTER"); frames(2); shot("7-asked-in-the-air")
    end)
    frames(24); shot("8-opened-after-landing"); memory("after switching")
  end,
  again = function() frames(30); shot("9-same-day-restart"); memory("restart") end,
  half = function() frames(6); shot("10-half") end,
  idle = function() frames(40); memory("ready"); fly(35, 130, 30); frames(8); memory("after a flight"); shot("today") end,
}
say("units", tostring(UNIT_METER), tostring(UNIT_FOOT), tostring(UNIT_VOLT))
frames(1)
for name in string.gmatch(PART, "%a+") do PARTS[name]() end
say("done", PART)
