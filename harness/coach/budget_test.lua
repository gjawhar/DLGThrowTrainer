-- Instruction limits with 1,000 throws and 1,000 flights on the card, at every
-- slot size, both themes, every screen. Every instruction is counted. Nice Flight!'s
-- screens are drawn as they are today, so they keep its older 12k paint limit;
-- everything else is held to 10k.
local failed = 0
local worst = {}
local function note(what, n, limit, where)
  if n > (worst[what] and worst[what][1] or -1) then worst[what] = { n, limit, where } end
end
season(1000, "own"); put("imported.csv", "x\n"); put("coach.csv", "mode,tt\nunits,ft\ntheme,2\nday,20200101\n")
KEEP = false
assert(loadfile("/scripts/DLGCoach/main.lua"))().init(); R = WIDGET
local n; n, WG = count(R.create); note("create", n, 3000, "")
HOST = upv(upv(R.create, "loadHost"), "host")
local function paint(where)
  local nf = WG.app and HOST.mode() == "nf"
  note(nf and "paint, Nice Flight!" or "paint", count(R.paint, WG), nf and 12000 or 10000, where)
end
local function go(what, secs, limit)
  for _ = 1, secs do NOW = NOW + 1; for _ = 1, 5 do
    local before = CNT.inv
    note(what, count(R.wakeup, WG), limit, HOST.mode())
    if CNT.inv > before then paint("in " .. what) end
  end end
end
go("wakeup while loading", 80, 10000)
note("event", count(R.event, WG, EVT_KEY, KEY_ROTARY_RIGHT, 1), 3000, "question")
note("event", count(R.event, WG, EVT_KEY, KEY_ENTER_BREAK, 1), 3000, "question")
go("wakeup while switching", 5, 10000)
for _, mode in ipairs({ "tt", "nf" }) do
  if HOST.mode() ~= mode then HOST.requestSwitch(mode); go("wakeup while switching", 5, 10000) end
  go("wakeup, steady", 30, 5000)
  for _, th in ipairs({ 1, 2 }) do
    HOST.setTheme(th)
    for _, sz in ipairs({ { 800, 480 }, { 784, 294 }, { 640, 360 }, { 480, 320 }, { 480, 272 } }) do
      W, H = sz[1], sz[2]
      local at = mode .. " " .. W .. "x" .. H .. " screen "
      local V = WG.app.V
      local list = mode == "tt" and { 1, 2, 3, 4, 5, 6 } or { "auto", "history", "histrecap", "badges", "stats" }
      for _, s in ipairs(list) do
        if mode == "nf" and s == "histrecap" then V.histFlight = core("nf").history()[1] end
        if mode == "tt" and (s == 3 or s == 6) then
          core("tt").S.revertTarget = nil
          V.revertMark = { toBaseline = true }
        end
        V.screen = s
        go("wakeup, new screen", 1, 10000)
        if V.screen ~= s then V.screen = s end
        paint(at .. s)
        if WG.app.V.screen == s then
          for _, k in ipairs({ KEY_ROTARY_RIGHT, KEY_ROTARY_LEFT }) do note("event", count(R.event, WG, EVT_KEY, k, 1), 3000, at .. s) end
        end
        V.screen = mode == "tt" and 1 or "auto"
      end
    end
  end
  W, H = 800, 480
  note("settings page", count(R.menu(WG)[#R.menu(WG)][2]), 8000, mode)
  R.event(WG, EVT_KEY, KEY_RTN_FIRST, 1)
  local t = tick; tick = function(k) go("wakeup in flight", k, 10000) end
  launch(120); SIM.alt = 640; tick(20); SIM.alt = 100; tick(5); SIM.alt = 700; tick(20); land(); tick(5)
  tick = t
end
-- what changes the log: neither the key press nor the paint after it may walk all of it
HOST.requestSwitch("tt"); go("wakeup while switching", 5, 10000); W, H = 800, 480
local c = core("tt")
local function act(what, f) note("change to the log", count(f), 3000, what); paint("after " .. what); go("wakeup, steady", 2, 5000) end
act("mark", c.change); act("cancel", c.change); act("mark again", c.change); act("undo mark", c.undo)
act("throw", function() c.recordLaunch(126, "ft") end); act("undo throw", c.undo)
act("accept", c.acceptBaseline); act("undo accept", c.undo); act("erase", c.erase)
for _, k in ipairs({ "change to the log", "create", "wakeup while loading", "wakeup, steady", "wakeup, new screen", "wakeup in flight", "wakeup while switching", "paint", "paint, Nice Flight!", "event", "settings page" }) do
  local w = worst[k]
  local over = w[1] > w[2]
  if over then failed = failed + 1 end
  print(string.format("%s %-24s %6d of %5d  %s", over and "OVER" or "ok  ", k, w[1], w[2], w[3]))
end
return failed
