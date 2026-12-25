-- First run only: brings over what Throw Trainer and Nice Flight! have saved.
--
-- The old files are only ever read. Each is copied a few KB a wakeup to a
-- ".new" file, its size checked, and renamed into place, so a radio switched
-- off half way leaves either no copy or a whole one, and the next power-up
-- carries on. "imported.csv" is written when everything is in; from then on
-- this file is never needed again. A copy already in place is never replaced:
-- it may hold throws recorded since.

local host = ...
local import = { changed = false }

local CHUNK, CHUNKS = 2048, 4                -- a wakeup copies up to 8 KB
local TRIES, WAIT = 4, 1                     -- a file must fail this often, this many seconds apart
local JOBS = {
  { app = "ThrowTrn", mode = "tt", bases = { "gliders", "config", "events", "launches" } },
  { app = "NiceFlt",  mode = "nf", bases = { "config", "badges", "flights" } },
}
-- A file that must be there when one of these others is: one that looks missing
-- beside them is a card that didn't answer. (Settings alone prove nothing: they
-- may have been changed before the first flight.)
local NEEDS = { gliders = "config events launches", launches = "events", flights = "badges" }
local list, at = {}, 1
for _, j in ipairs(JOBS) do
  for _, b in ipairs(j.bases) do list[#list + 1] = { app = j.app, mode = j.mode, base = b, tries = 0 } end
end

local state = "marker"
local copy, nextTry, problem = nil, 0, nil
local markerTries, copied, skipped = 0, {}, {}

-- exists, size (nil when this firmware can't tell)
local function info(p)
  if os.stat then
    local ok, st = pcall(os.stat, p)
    if ok and st then return true, type(st) == "table" and tonumber(st.size) or nil end
  end
  local f = io.open(p, "r")
  if f then f:close() return true end
  return false
end

local function target(j) return host.dir .. j.mode .. "_" .. j.base .. ".csv" end

local function source(j)
  for _, d in ipairs({ "/scripts/", "SCRIPTS:/", "../" }) do
    local p = d .. j.app .. "/Files/" .. j.base .. ".csv"
    local there, size = info(p)
    if there then return p, size end
  end
end

local function done(j) copy = nil; at = at + 1; nextTry = 0 end

local function failed(j, why)
  if copy then
    pcall(function() copy.from:close() end)
    pcall(function() copy.to:close() end)
    copy = nil
  end
  j.tries = j.tries + 1
  nextTry = os.time() + WAIT
  if j.tries >= TRIES then
    problem = { "Can't read what " .. host.name(j.mode) .. " saved",
                "Nothing saved is lost, and it keeps trying.",
                "New throws are not recorded until it can,",
                "or until you press ENTER to start without it." }
    if j.why ~= why then j.why = why; skipped.last = j.app .. "/" .. j.base .. " " .. why end
  end
end

local function start(j)
  local p, size = source(j)
  local there, have = info(target(j))
  -- in place from an earlier start (without os.rename a cut-off copy is
  -- possible, and is shorter than the original)
  if there and (os.rename or not (size and have and have < size)) then done(j) return end
  if not p then
    -- "missing" is believed when the look at the start of the import, a
    -- second or more ago, said so too
    local beside = false
    for _, o in ipairs(list) do beside = beside or o.app == j.app and o.seen and string.find(NEEDS[j.base] or "", o.base, 1, true) end
    if j.seen or beside then failed(j, "missing") else done(j) end
    return
  end
  local from = io.open(p, "r")
  if not from then failed(j, "open") return end
  local tmp = target(j) .. (os.rename and ".new" or "")
  local to = io.open(tmp, "w")
  if not to then from:close() failed(j, "write") return end
  copy = { from = from, to = to, tmp = tmp, size = size, got = 0 }
end

local function finish(j)
  local c = copy
  pcall(function() c.from:close() end)
  local okClose = pcall(function() c.to:close() end)
  local there, size = info(c.tmp)
  if not okClose or not there or (c.size and c.got ~= c.size) or (size and size ~= c.got) then
    copy = nil
    failed(j, "short " .. c.got .. "/" .. tostring(c.size))
    return
  end
  if os.rename then
    pcall(os.rename, c.tmp, target(j))
    if not info(target(j)) then copy = nil failed(j, "rename") return end
  end
  copied[#copied + 1] = j.mode .. "_" .. j.base .. "=" .. c.got
  if j.base == "config" then import.changed = true end
  j.ok = true
  problem = nil
  done(j)
end

local function more(j)
  for _ = 1, CHUNKS do
    local ok, chunk = pcall(function() return copy.from:read(CHUNK) end)
    if not ok then failed(j, "read") return end
    if chunk and chunk ~= "" then
      local okW, res, err = pcall(copy.to.write, copy.to, chunk)
      if not okW or res == false or err ~= nil then failed(j, "write") return end
      copy.got = copy.got + #chunk
    end
    if not chunk or #chunk < CHUNK then finish(j) return end
  end
end

-- Units and theme were per app; Nice Flight!'s units were the pilot's own
-- choice, so they lead. (coach.csv holds one of each.)
local function sharedSettings(set)
  for _, j in ipairs(list) do
    if j.base == "config" and j.ok then
      -- each is a list of changes (or one row per setting): the last one counts
      local units, theme, rest = nil, nil, ""
      local f = io.open(target(j), "r")
      while f do
        local chunk = f:read(CHUNK)
        for l in string.gmatch(rest .. (chunk or ""), "([^\r\n]*)\r?\n") do
          units = string.match(l, "^%*,units,(%a+)") or units
          theme = tonumber(string.match(l, "^[^#][^,]*,theme,(%d)")) or theme
        end
        rest = string.match(rest .. (chunk or ""), "[^\n]*$")
        if not chunk or #chunk < CHUNK then f:close() f = nil end
      end
      if j.mode == "nf" and (units == "ft" or units == "m") then set.units = units end
      if theme then set.theme = theme end      -- Nice Flight! comes last and wins
    end
  end
end

-- Called once a wakeup; true when the app can start.
function import.step(set)
  if not host.due(nextTry) then return false end
  if state == "marker" then
    if info(host.dir .. "imported.csv") then return true end
    markerTries = markerTries + 1
    if markerTries < 3 then return false end
    for _, j in ipairs(list) do j.seen = source(j) ~= nil end
    nextTry = os.time() + WAIT
    state = "copy"
  elseif state == "copy" then
    local j = list[at]
    if not j then
      sharedSettings(set)
      state = "mark"
    elseif copy then more(j)
    else start(j) end
  else
    local f = io.open(host.dir .. "imported.csv", "w")
    if f then
      f:write(os.time() .. "," .. (#copied > 0 and table.concat(copied, " ") or "nothing to bring over")
              .. (skipped.last and (" left " .. skipped.last) or "") .. "\n")
      f:close()
    end
    return true                              -- no marker written: the next power-up looks again
  end
  return false
end

function import.problem() return problem end

function import.event(value)
  if not problem or value ~= KEY_ENTER_BREAK then return false end
  problem = nil
  done(list[at])
  return true
end

function import.summary()
  if state == "marker" then return nil end
  return (#copied > 0 and table.concat(copied, " ") or "nothing to bring over")
    .. (skipped.last and (" problem " .. skipped.last) or "")
end

return import
