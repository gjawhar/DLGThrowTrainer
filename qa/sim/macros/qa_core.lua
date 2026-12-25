-- Throws, undo, a cut-off write and erase in the installed core.lua, on the
-- radio's own firmware (QA macro). Prints "QA core ..." lines.
local function say(ok, name, x) print("QA core " .. (ok and "ok   " or "FAIL ") .. name .. " " .. tostring(x or "")) end
local DIR = "/scripts/ThrowTrn/"
local function fresh() local c = assert(loadfile(DIR .. "core.lua"))() c.init() return c end
local function run(c, sec)
  for _ = 1, sec * 10 do c.wakeup() simulator.sleep(0.1) end
end
local ok, err = pcall(function()
  local c = fresh(); run(c, 4)
  local n0 = #c.S.launches
  say(n0 >= 440, "log loaded", n0)
  c.recordLaunch(151, "ft"); c.recordLaunch(152, "ft"); c.undo()
  c = fresh(); run(c, 4)
  say(#c.S.launches == n0 + 1 and c.S.launches[n0 + 1].h == 151, "throw kept, the other undone, after a restart", #c.S.launches)
  -- a write cut short part way, on the real card calls
  local open, broken = io.open, true
  io.open = function(p, m)
    local f, e, k = open(p, m)
    if not (f and broken and m == "a" and string.find(p, "launches", 1, true)) then return f, e, k end
    return { write = function(_, t) f:write(string.sub(t, 1, 20)) return nil, "No space left", 28 end,
             close = function() return f:close() end }
  end
  c.recordLaunch(153, "ft"); run(c, 3)
  say(c.status() == "can't save throws - retrying", "says it can't save", c.status())
  broken = false; run(c, 2); io.open = open
  say(c.status() == nil, "message gone", c.status())
  c = fresh(); run(c, 4)
  say(#c.S.launches == n0 + 2 and c.S.launches[n0 + 2].h == 153, "the cut-off throw is there once", #c.S.launches)
  c.erase(); c.recordLaunch(154, "ft")
  c = fresh(); run(c, 4)
  say(#c.S.launches == 1 and c.S.launches[1].h == 154, "erase, then a throw", #c.S.launches)
end)
if not ok then say(false, "error", err) end
print("QA core done")
