-- Every screen of one mode, drawn by today's app and by DLG Coach from the same
-- card, at every slot size and in both themes. Returns each screen as a list of
-- drawing calls, so screens.py can compare them one for one.
local WHICH, MODE, N = ...
local coach = WHICH == "coach"
KEEP = false
local OPS
local NOWAT = {}
local function say(v) return type(v) == "table" and "#" .. table.concat(v, ",") or type(v) == "number" and string.format("%.1f", v) or tostring(v) end
for _, k in ipairs({ "drawText", "drawFilledRectangle", "drawRectangle", "drawLine", "color", "font", "pen" }) do
  local real = lcd[k]
  lcd[k] = function(...)
    do
      local t = { ... }
      for i = 1, #t do t[i] = say(t[i]) end
      local op = table.concat(t, " ")
      if k == "color" or k == "font" or k == "pen" then NOWAT[k] = op          -- carried on what is drawn with it
      elseif OPS then OPS[#OPS + 1] = k .. " " .. op .. "  [" .. (NOWAT.color or "") .. " " .. (NOWAT.font or "") .. " " .. (NOWAT.pen or "") .. "]" end
    end
    return real(...)
  end
end
season(N, coach and "own" or "old")
if coach then
  put("imported.csv", "x\n")
  put("coach.csv", "mode," .. MODE .. "\nunits,ft\ntheme,2\nday," .. os.date("%Y%m%d", NOW) .. "\n")
end
local folder = coach and "DLGCoach" or MODE == "tt" and "ThrowTrn" or "NiceFlt"
BASE = "/scripts/" .. folder .. "/"
assert(loadfile(BASE .. "main.lua"))().init()
R = WIDGET; WG = R.create()
for _ = 1, 80 do NOW = NOW + 1; for _ = 1, 10 do R.wakeup(WG) end end
if coach then HOST = upv(upv(R.create, "loadHost"), "host") end
local C
if coach then C = core(MODE) else
  for _, f in ipairs({ R.wakeup, R.paint, R.create }) do C = C or upv(f, "core") end
end
local V = WG.app.V
local out = {}
local function shot(name)
  R.wakeup(WG); R.paint(WG); R.wakeup(WG)
  OPS = {}; R.paint(WG)
  out[name] = table.concat(OPS, "\n"); OPS = nil
end
for theme = 1, 2 do
  if coach then HOST.setTheme(theme) else C.S.cfg.theme = theme end
  for _, sz in ipairs({ { 800, 480 }, { 784, 294 }, { 640, 360 }, { 480, 320 }, { 480, 272 }, { 390, 294 }, { 240, 136 } }) do
    W, H = sz[1], sz[2]
    local at = (theme == 1 and "day " or "night ") .. W .. "x" .. H .. " "
    for _, s in ipairs(MODE == "tt" and { 1, 4 } or { "auto", "history", "histrecap", "badges", "stats" }) do
      if s == "histrecap" then V.histFlight = C.history()[1] end
      V.screen = s
      shot(at .. s)
      V.screen = MODE == "tt" and 1 or "auto"
    end
  end
end
-- The live screens: on the launch, climbing, after a thermal, landed.
W, H = 800, 480
local function sec(n) for _ = 1, n do NOW = NOW + 1; for _ = 1, 10 do R.wakeup(WG) end end end
SIM.fm, SIM.mom, SIM.peak, SIM.alt = 2, 100, 0, 0; sec(1); shot("live launch")
SIM.fm, SIM.mom, SIM.peak, SIM.alt = 3, -100, 120, 120; sec(1); shot("live zoom")
SIM.fm = 0; sec(5); shot("live after launch")
SIM.alt, SIM.peak = 420, 420; sec(30); shot("live thermal")
SIM.age = 9000; sec(5); shot("live link lost"); SIM.age = 100
SIM.alt = 0; SIM.fm = 4; sec(4); SIM.fm = 0; shot("live landed"); sec(3); shot("live recap")
return out
