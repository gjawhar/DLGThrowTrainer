-- Reading and writing the card, one copy for Throw Trainer, Nice Flight! and
-- the shared settings. Each calls host.files(S, opts) with its own state table
-- and gets the same functions on its own files; S.dir carries the folder and
-- the file prefix ("tt_", "nf_"). Taken from Throw Trainer 2.1.5, where every
-- branch below answers a fault found in the field or by a tester. Two rules
-- stand above the rest: a file that can't be read is an error and never
-- "empty", and nothing here ever rewrites a saved file.
--
--   opts.bases      the file names, in the order rows still to be saved go out
--   opts.noun       what they hold, for the status line ("throws")
--   opts.who()      the plane named in diag rows
--   opts.setStatus  shows a line of text
--   opts.busy()     true while flying: housekeeping waits
--   opts.log()      where trouble goes instead of this state's own diag file

return function(S, opts)

S.seen, S.torn, S.unsaved, S.statOk, S.unsure = {}, {}, {}, false, 0

-- Has this moment come? Also when the clock was set back in the meantime.
local function due(t)
  local now = os.time()
  return not t or now >= t or t - now > 10
end

-- nil whatever way this firmware says no: some calls raise instead.
local function fopen(p, mode)
  local ok, f = pcall(io.open, p, mode)
  return ok and f or nil
end

-- One write. A full card may raise, return false, or return nil and a text.
local function put(f, text)
  local ok, r, err = pcall(f.write, f, text)
  return ok and r ~= false and err == nil
end

-- Does this firmware's io.open say when there simply is no such file? Asked
-- once, of a file that can't exist. Then a failed open that says anything else,
-- or nothing, is a card fault.
local function saysMissing(err) return type(err) == "string" and string.find(err, "No such file", 1, true) ~= nil end

local function path(base)
  if not S.dir then return nil end
  return S.dir .. base .. ".csv"
end

local function splitLine(line)
  local out = {}
  for field in string.gmatch(line .. ",", "([^,]*),") do
    out[#out + 1] = field
  end
  return out
end

-- Reads the whole file in fixed-size chunks using the numeric byte-count
-- form of read(), rather than any string format specifier, and rather than
-- the standard-Lua idiom `for line in f:lines() do`. Confirmed on hardware,
-- the hard way, across three attempts: Ethos's file handles reject
-- :lines() outright ("method 'lines' is not callable"), and reject *both*
-- the legacy Lua 5.1 format string ("*a") and the modern Lua 5.2+ one ("a")
-- as an argument to read() ("bad argument #1 to 'read'" either way -- Lua's
-- method-call error numbering blames the visible argument, not self, so
-- that #1 is genuinely the format string, not the file handle). The
-- numeric form is the one read mode with no string specifier to reject, so
-- it's the last fallback that doesn't depend on a guess about which
-- spelling this particular Lua build accepts.
--
-- Wrapped in pcall and made to fail soft (empty rows + a status message)
-- rather than propagating: this function runs inside core.init(), and an
-- uncaught error there is exactly what's caused every "data looks like it
-- vanished" symptom so far, repeatedly, across a completely different
-- reboot each time. A failure to read one file should degrade gracefully,
-- not take the whole app down again.
-- A file's data lines, one per call, streamed: never the whole file in RAM,
-- only the 2 KB chunk being split. Empty lines are skipped.
-- Only numeric reads work on Ethos (BEST_PRACTICES 1), so each 2 KB chunk is
-- cut into its complete lines in one gmatch pass (a short chunk is the end of
-- the file) and the unfinished tail waits for the next chunk. The handle
-- closes at the end, on a read error (the third return value then says so,
-- and the unfinished tail is dropped, never returned as a line), or when the
-- caller calls the second return value (a load abandoned half way). Lua RAM
-- was the limit on an X20 Pro (2026-12-01): the whole-file reads held the
-- text twice, plus every line.
local CHUNK = 2048

-- A line that a failed write or a power-off cut short is never repaired: the
-- next append puts "#torn" at its end, and every reader passes over such a
-- line. What to put before the next append when a file is found ending without
-- a newline: "\n" keeps that line, TORN .. "\n" strikes it out. A log line with
-- all its commas is whole; in the glider list half a row does no harm and a
-- lost one would make a known plane look new.
local TORN = "#torn"
local function logCut(commas)
  return function(line)
    local _, n = string.gsub(line, ",", "")
    local whole = n >= commas and string.sub(line, -1) == ","
      and not string.find(line, ",revert,", 1, true)      -- Throw Trainer's, that one ends in a set number
    return whole and "\n" or TORN .. "\n"
  end
end
local CUT = {
  launches = logCut(6), events = logCut(9),
  gliders = function() return "\n" end,
  config = function() return TORN .. "\n" end,
  diag = function() return "\n" end,
  flights = logCut(12), badges = logCut(8),
  coach = function() return TORN .. "\n" end,
}

-- Is the file on the card, and how big (nil when os.stat can't say)?
-- false = there is no such file; nil = can't tell.
local function fileInfo(p)
  if os.stat then
    local ok, st = pcall(os.stat, p)
    if ok and st then
      local size = type(st) == "table" and tonumber(st.size) or nil
      if size then S.statOk = true end
      return true, size
    end
  end
  local ok, f, err = pcall(io.open, p, "r")
  if ok and f then pcall(f.close, f) return true end
  S.errSays = S.errSays or saysMissing(err)
  if not S.errSays then             -- would this radio say so? Ask about one that surely isn't there
    local asked, _, text = pcall(io.open, (S.dir or p) .. "none.tmp", "r")
    S.errSays = asked and saysMissing(text)
  end
  if S.errSays and not (ok and saysMissing(err)) then return nil end
  return false
end

-- AN UNREADABLE FILE IS AN ERROR, NEVER "EMPTY" (2.1.5). Until then a failed
-- open looked like a file with no rows, and undo wrote that nothing back over
-- every glider's throws. The third return value says how the read went:
-- false = all of it, "missing" = there is no such file, anything else = the
-- file is there (or was, this session) and could not be read in full.
local function openLines(base)
  local p = path(base)
  if not p then return function() return nil end, function() end, function() return false end end
  local there, size = fileInfo(p)
  local f = there and fopen(p, "r")
  if not f then
    local why = there ~= false and "open failed" or (S.seen[base] and "vanished" or "missing")
    return function() return nil end, function() end, function() return why end
  end
  S.seen[base] = true
  local queue, qi, qn = {}, 1, 0
  local rest, eof, failed, got = "", false, false, 0
  local function close()
    if f then pcall(function() f:close() end) f = nil end
    eof = true
  end
  local function nextLine()
    while true do
      if qi <= qn then
        qi = qi + 1
        return queue[qi - 1]
      elseif eof then
        if rest == "" then return nil end
        local last = rest                           -- the last line, without its newline
        rest, qi, qn = "", 1, 0
        S.torn[base] = CUT[base](last)
        if S.torn[base] == "\n" then
          local q = S.unsaved[base]
          if q and q[1] == last then S.torn[base] = TORN .. "\n" end     -- will be saved again
          return last
        end
      else
        local ok, chunk = pcall(function() return f:read(CHUNK) end)
        if not ok then
          failed, chunk, rest = "read failed", nil, ""
        end
        got = got + (chunk and #chunk or 0)
        if not chunk or chunk == "" or #chunk < CHUNK then
          close()
          if not failed and (size and got < size or not size and S.statOk) then
            failed, chunk, rest = "short read " .. got .. "/" .. tostring(size), nil, ""
          end
        end
        if chunk and chunk ~= "" then
          local data, last = rest .. chunk, nil
          qi, qn = 1, 0
          for l, e in string.gmatch(data, "([^\r\n]*)\r?\n()") do
            if l ~= "" then qn = qn + 1; queue[qn] = l end
            last = e
          end
          rest = last and string.sub(data, last) or data
        end
      end
    end
  end
  return nextLine, close, function() return failed end
end

-- Every row, split. Returns the rows; {}, "missing" when there is no such file;
-- nil and the reason when it could not be read in full.
local function readRows(base)
  local rows = {}
  local nextLine, _, failed = openLines(base)
  for line in nextLine do
    if string.byte(line, 1) ~= 35 and string.sub(line, -#TORN) ~= TORN then   -- 35 = "#"
      rows[#rows + 1] = splitLine(line)
    end
  end
  local why = failed()
  if why == "missing" then return {}, why end
  if why then return nil, why end
  return rows
end

-- Row count, 2 KB at a time: the whole diag.csv was read into one string
-- just to count it.
local function countLines(base)
  local p = path(base)
  local f = p and fopen(p, "r")
  if not f then return 0 end
  local n = 0
  pcall(function()
    while true do
      local chunk = f:read(2048)
      if not chunk or chunk == "" then break end
      local _, k = string.gsub(chunk, "\n", "")
      n = n + k
      if #chunk < 2048 then break end
    end
  end)
  pcall(function() f:close() end)
  return n
end

-- Defined further down (diagnostics section); forward-declared so the two
-- writers above it can report their own failures through it.
local diag

-- NOTHING HERE EVER REWRITES A FILE (2.1.5, diag.csv excepted). Undo, erase and
-- the like used to write the whole history back without the rows that went,
-- so a read or write that failed at that moment, or a power-off, could cost
-- every glider's throws. Now they add a line that says what went (see "log
-- operations") and a change is always an append: the worst a fault can do is
-- cut that one new line short.

-- One line at the end of a file. True only if it is known to be on the card.
local function appendLine(base, line)
  local p = path(base)
  local there, before = fileInfo(p)
  if there == false and not S.seen[base] then before = 0 end
  local f = fopen(p, "a")
  if not f then return false end
  local text = (S.torn[base] or "") .. line .. "\n"
  local ok = put(f, text)
  local shut, r = pcall(f.close, f)
  local _, after = fileInfo(p)
  if before and after then                  -- the sizes know better than the calls
    if after == before then return false end        -- nothing landed
    ok, S.unsure = after == before + #text, 0
  else
    -- Not known: say it failed. If it did land, the second copy of the line is
    -- passed over when the log is read. (Three times, then believe the calls.)
    S.unsure = S.unsure + 1
    ok = ok and shut and r ~= false and (not S.statOk or S.unsure > 3)
  end
  S.torn[base] = not ok and (base == "gliders" and "\n" or TORN .. "\n") or nil
  if ok then S.seen[base] = true end
  return ok
end

-- Writes the lines still waiting for this file, oldest first.
local function flush(base)
  local q = S.unsaved[base]
  while q do
    if not appendLine(base, q[1]) then return false end
    table.remove(q, 1)
    if #q == 0 then S.unsaved[base] = nil; q = nil end
  end
  return true
end

-- A line that can't be written now is kept and tried again once a second
-- (pollUnsaved): until 2.1.5 that throw was on screen but never on the card.
local function append(base, line)
  if not S.dir then return false end
  local q = S.unsaved[base] or {}
  S.unsaved[base] = q
  q[#q + 1] = line
  if #q > 1 and not due(S.unsavedAt) then return false end
  S.unsavedAt = os.time() + 1
  if flush(base) then return true end
  S.unsavedSince = S.unsavedSince or os.time()
  if diag and #q == 1 then diag("io_error", "append " .. base) end
  return false
end
local function appendRow(base, fields) return append(base, table.concat(fields, ",")) end

local function pollUnsaved()
  if not next(S.unsaved) then S.unsavedSince = nil return end
  if not due(S.unsavedAt) then return end
  S.unsavedAt = os.time() + 1
  for _, base in ipairs(opts.bases) do
    -- not while it is being read a slice at a time: the reader adds these itself
    local busy = S.load and S.load.next and S.load.stage == base or base == "config" and S.cfgRead
    local n = not busy and S.unsaved[base] and #S.unsaved[base]
    if n and flush(base) then diag("io_back", string.format("saved %d %s late", n, base)) end
  end
end

-- What an undo, erase or mark says when the log isn't in and can't be read.
-- Nothing was changed, so the pilot can simply try again.
local function refuse()
  opts.setStatus("can't read saved " .. opts.noun .. " - nothing changed")
  return false
end

-- ---------------------------------------------------------------- diagnostics

-- Files/diag.csv: one row per thing worth knowing about after a session,
-- `ts,gid,code,detail`. Exists because the 2026-09-11 field test (first
-- ~7 throws not registered on a fresh Ethos 26.1.2, callouts still
-- playing) left nothing to look at afterwards: every failure the widget
-- can detect was a status line that lasts STATUS_SEC seconds, or
-- nothing at all. Codes written so far:
--   boot        version + which sources resolved (see sourcesSummary)
--   sources     the resolved set changed after boot (a late sensor, etc.)
--   throw       a recorded throw: height, sensor age at the callout edge
--   refused     a throw NOT recorded and why: stale / noalt / low
--   telem_lost  altitude feed stale for TELEM_WARN_SEC+ (then telem_back)
--   rud_base    the deferred rudder-offset baseline read
--   mark        a pending setup change confirmed into a mark
--   init_error  core.init() raised (the text)
--   io_error    a launches/events/config write failed
-- Detail strings use spaces, never commas -- readRows splits on commas.
-- Never per-wakeup: every writer above fires on an event, so a session
-- adds tens of rows, not thousands. Capped by rewrite once DIAG_SLACK
-- rows past DIAG_CAP so the file can't grow without bound on the card,
-- and the cap costs one read+rewrite per ~DIAG_SLACK appends, not per
-- append. Not per-glider and deliberately NOT cleared by core.erase --
-- it's the widget's own history, not the pilot's data.
local DIAG_CAP   = 300
local DIAG_SLACK = 50

-- The row count is taken ONCE, in core.init right after the Files/ dir
-- resolves (see there), not lazily here: the boot row went missing on 3
-- of the first ~10 real boots (2026-09-12/15 field logs) while the
-- events.csv write a moment earlier always landed -- the one thing
-- unique to that first diag write was a read of the same file
-- immediately followed by opening it for append, in one call. A failed
-- append is counted (S.diagLost) and reported as " lost=N" on the next
-- row that does land, so a dropped write is never invisible.
local function writeDiag(code, detail)
  if opts.log then return opts.log(code, detail) end
  local p = path("diag")
  if not p then return false end
  if S.diagCount == nil then S.diagCount = 0 end
  local f = fopen(p, "a")
  if not f then
    S.diagLost = (S.diagLost or 0) + 1
    return false
  end
  detail = tostring(detail or "")
  if (S.diagLost or 0) > 0 then
    detail = detail .. " lost=" .. S.diagLost
  end
  local ok = put(f, table.concat({ tostring(os.time()), opts.who() or "", code, detail }, ",") .. "\n")
  pcall(f.close, f)
  S.diagLost = ok and 0 or (S.diagLost or 0) + 1
  if not ok then return false end
  S.diagCount = S.diagCount + 1
  return true
end

-- Cut back to the newest DIAG_CAP rows, from wakeup and never in the air (it
-- reads and writes the whole file). As text, not row by row: 350 rows cost 43k
-- instructions that way, in one wakeup.
local function trimDiag()
  if (S.diagCount or 0) <= DIAG_CAP + DIAG_SLACK or opts.busy and opts.busy() then return end
  local p = path("diag")
  local _, size = fileInfo(p)
  local f = fopen(p, "r")
  if not f then return end
  local parts, got = {}, 0
  local ok = pcall(function()
    while true do
      local chunk = f:read(CHUNK)
      if not chunk or chunk == "" then break end
      parts[#parts + 1], got = chunk, got + #chunk
      if #chunk < CHUNK then break end
    end
  end)
  pcall(f.close, f)
  S.diagCount = DIAG_CAP                    -- after a failed read too: not again on every wakeup
  if not ok or got == 0 or size and size ~= got then return end
  local text = table.concat(parts)
  if string.sub(text, -1) ~= "\n" then text = text .. "\n" end
  local _, rows = string.gsub(text, "\n", "")
  local at = 1
  for _ = 1, rows - DIAG_CAP do at = string.find(text, "\n", at, true) + 1 end
  f = fopen(p, "w")
  if not f then return end
  put(f, string.sub(text, at))
  pcall(f.close, f)
end

-- The trouble log must never be the trouble: an error in it would abort
-- whatever was being saved.
diag = function(code, detail)
  local ok, res = pcall(writeDiag, code, detail)
  return ok and res or false
end

-- "There is none" has been believed: put an empty file there (opening to add
-- never empties one), so the next power-up needn't wonder.
local function touch(base)
  local f = S.dir and fopen(path(base), "a")
  if f then pcall(f.close, f) S.seen[base] = true end
end

-- A read that keeps failing: one diag row when it starts, one when it ends.
-- S.readFail is what the status line goes by.
local function readFailed(what, base, why)
  if S.readFail and S.readFail.what == what then return end
  S.readFail = { what = what, since = os.time() }
  diag("io_error", "read " .. base .. " " .. tostring(why))
end
local function readWorked(what)
  if not (S.readFail and S.readFail.what == what) then return end
  diag("io_back", "read " .. what .. " after=" .. (os.time() - S.readFail.since) .. "s")
  S.readFail = nil
end

-- A settings file that isn't there: believed at once when the radio says so in
-- words, else only after MISS_TRIES looks (one a second), in case it is the card
-- that doesn't answer.
local MISS_TRIES = 5
local missed = {}
local function reallyMissing(base)
  if S.errSays then return true end
  missed[base] = (missed[base] or 0) + 1
  return missed[base] > MISS_TRIES
end

return { due = due, reallyMissing = reallyMissing, splitLine = splitLine, openLines = openLines, readRows = readRows, countLines = countLines,
         fileInfo = fileInfo, path = path, appendLine = appendLine, flush = flush, append = append,
         appendRow = appendRow, pollUnsaved = pollUnsaved, trimDiag = trimDiag, refuse = refuse, diag = diag,
         touch = touch, readFailed = readFailed, readWorked = readWorked, TORN = TORN,
         DIAG_CAP = DIAG_CAP, DIAG_SLACK = DIAG_SLACK }
end
