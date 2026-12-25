-- The whole app on the pretend radio, both modes together: every file call of a
-- session fails in turn, or is the last before the power goes. PART/PARTS split
-- the sweep over processes (storage.py). Returns true when nothing was lost.

local fails, passes = 0, 0
local function check(ok, msg)
  if ok then passes = passes + 1; print("  ok   " .. msg) else fails = fails + 1; print("  FAIL " .. msg) end
end
KEEP = false                                  -- no record of what is drawn
local L0, F0, B0 = {}, {}, "ft,peak,first,400,506,1789000000,Bull Nose,,\n"
for i = 1, 30 do
  L0[i] = string.format("%d,%s,%d,ft,1,ok,", T0 - 90000 + i * 60, i % 5 == 0 and "G8" or "G7", 80 + i)
  F0[i] = string.format("%d,Bull Nose,ft,%d,%d,200,20,2,90,0,0:0|11:170|140:0,,", T0 - 90000 + i * 200, 90 + i, 150 + i)
end
L0, F0 = table.concat(L0, "\n") .. "\n", table.concat(F0, "\n") .. "\n"

-- where = "own": a card DLG Coach has used before. "old": its first start, with
-- the two apps' files to bring over.
local function card(where)
  FS.files, FS.fault, FS.off, FS.dieAfter = {}, nil, false, nil
  SIM = freshSim()
  local function tt(n, t) if where == "own" then put("tt_" .. n, t) else old("ThrowTrn", n, t) end end
  local function nf(n, t) if where == "own" then put("nf_" .. n, t) else old("NiceFlt", n, t) end end
  tt("gliders.csv", "G7,0|1,Bull Nose\nG8,0|2,Whip Tail\n"); tt("launches.csv", L0)
  tt("events.csv", "1789990000,G7,power,1,,,,,,\n"); tt("config.csv", "G7,floor,61\nG8,floor,45\n")
  nf("flights.csv", F0); nf("badges.csv", B0); nf("config.csv", "*,units,ft\n*,niceHeight,350\n")
  if where == "own" then put("coach.csv", "mode,tt\nday,20200101\nunits,ft\n"); put("imported.csv", "x\n") end
end
local function secs(n)                        -- three wakeups a second is plenty here
  for _ = 1, n do
    NOW = NOW + 1
    for _ = 1, 3 do local ok, e = pcall(R.wakeup, WG); if FS.off then error("POWER OFF", 0) end; assert(ok, e) end
    pcall(R.paint, WG)
  end
end
tick = secs
local function session()
  powerOn(); secs(25)
  SIM.fs[3] = 100; secs(1); SIM.fs[3] = -100; secs(4)          -- pick Nice Flight!
  launch(131); SIM.alt = 512; secs(6); land(); secs(3)
  HOST.setUnits("ft"); HOST.requestSwitch("tt"); secs(5)
  launch(132); SIM.alt = 210; secs(6); land(); secs(6)
end
local function intact(new)
  FS.fault, FS.off, FS.dieAfter = nil, false, nil
  SIM = freshSim()
  powerOn(); secs(45)
  local l, f, b = data("tt_launches.csv") or "", data("nf_flights.csv") or "", data("nf_badges.csv") or ""
  if l:sub(1, #L0) ~= L0 then return "saved throws" end
  if f:sub(1, #F0) ~= F0 then return "saved flights" end
  if b:sub(1, #B0) ~= B0 then return "saved badges" end
  l, f = counted(l), counted(f)
  local t, n = core("tt"), core("nf")
  if t.S.gid ~= "G7" or t.S.cfg.floor ~= 61 or n.S.cfg.niceHeight ~= 350 then return "settings " .. tostring(t.S.gid) .. " " .. tostring(t.S.cfg.floor) .. " " .. tostring(n.S.cfg.niceHeight) end
  if not data("tt_config.csv"):find("G8,floor,45", 1, true) then return "the other plane's settings" end
  if new then
    for _, h in ipairs({ 131, 132 }) do
      local _, k = l:gsub(",G7," .. h .. ",", ""); if k ~= 1 then return "throw " .. h .. " saved " .. k .. " times" end
    end
    for _, h in ipairs({ 512, 210 }) do
      local _, k = f:gsub("," .. h .. ",%d+,", ""); if k ~= 1 then return "flight " .. h .. " saved " .. k .. " times" end
    end
  end
  if FS.handles ~= 0 then return FS.handles .. " files left open" end
end
local kinds = { r = "open", a = "open", w = "write", read = "read", writing = "write", stat = "stat", rename = "rename" }
local function mine(p, m) return not p:find("diag") and m ~= "load" end
for _, where in ipairs({ "own", "old" }) do
  local calls = 0
  card(where); FS.fault = function(p, m) if mine(p, m) then calls = calls + 1 end end
  session()
  local why = intact(true)
  check(not why, where .. ": healthy session (" .. calls .. " file calls) " .. tostring(why or ""))
  for _, width in ipairs({ 1, 3, 0 }) do                       -- 0 = power off
    local bad, tried = {}, 0
    for at = PART, calls, PARTS do
      card(where); local n = 0
      tried = tried + 1
      FS.fault = function(p, m)
        if not mine(p, m) then return end
        n = n + 1
        if width == 0 then if n >= at then FS.off = true; error("POWER OFF", 0) end
        elseif n >= at and n < at + width then return kinds[m] end
      end
      local ok, e = pcall(session)
      local w = (ok or width == 0) and intact(width > 0) or not ok and width > 0 and "error " .. tostring(e)
      if w then bad[#bad + 1] = at .. ": " .. w end
    end
    check(#bad == 0, string.format("%s: %s, %d places: %d bad %s", where,
      width == 0 and "power off" or width .. " failed call(s)", tried, #bad, table.concat(bad, "; "):sub(1, 700)))
  end
end
print(string.format("storage: whole app part %d of %d: %d ok, %d failed", PART, PARTS, passes, fails))
return fails == 0
