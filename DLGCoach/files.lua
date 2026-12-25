-- Reading and writing the card, one copy for Throw Trainer, Nice Flight! and
-- the shared settings. Each calls host.files(S, opts) with its own state table
-- and gets the same functions on its own files; S.dir carries the folder and
-- the file prefix ("tt_", "nf_"). Taken from Throw Trainer 2.1.5, where every
-- branch below answers a fault found in the field or by a tester. Two rules
-- stand above the rest: a file that can't be read is an error and never
-- "empty", and at every moment one whole copy of each file is on the card.
--
--   opts.bases      the file names, in the order rows still to be saved go out
--   opts.noun       what they hold, for the status line ("throws")
--   opts.who()      the plane named in diag rows
--   opts.has(base)  true when rows of that file are in memory
--   opts.setStatus  shows a line of text
--   opts.busy()     true while flying: housekeeping waits

return function(S, opts)

S.seen, S.inTmp, S.torn, S.unsaved, S.statOk = {}, {}, {}, {}, false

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

local function path(base)
  if not S.dir then return nil end
  return S.dir .. base .. ".csv"
end
local function tmpPath(base) return S.dir .. base .. ".tmp" end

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
-- only the 2 KB chunk being split. Comment ("#") and empty lines are skipped.
-- Only numeric reads work on Ethos (BEST_PRACTICES 1), so each 2 KB chunk is
-- cut into its complete lines in one gmatch pass (a short chunk is the end of
-- the file) and the unfinished tail waits for the next chunk. The handle
-- closes at the end, on a read error (the third return value then says so,
-- and the unfinished tail is dropped, never returned as a line), or when the
-- caller calls the second return value (a load abandoned half way). Lua RAM
-- was the limit on an X20 Pro (2026-12-01): the whole-file reads held the
-- text twice, plus every line.
local CHUNK = 2048
local settle, isWhole, tmpInfo               -- see "whole-file rewrite"

-- Is the file on the card, and how big (nil without os.stat)? Asked both ways
-- before "no": a wrong "missing" is what makes an app start from nothing. Size
-- -1 = os.stat has worked this session but not now, so a short read could pass
-- unseen: callers take that as a failed read.
local function fileInfo(p)
  if os.stat then
    local ok, st = pcall(os.stat, p)
    if ok and st then
      S.statOk = true
      return true, type(st) == "table" and tonumber(st.size) or nil
    end
  end
  local f = fopen(p, "r")
  if f then pcall(f.close, f) return true, S.statOk and -1 or nil end
  return false, nil
end

-- AN UNREADABLE FILE IS AN ERROR, NEVER "EMPTY" (2.1.5). Until then a failed
-- open looked like a file with no rows, and undo wrote that nothing back over
-- every glider's throws. The third return value says how the read went:
-- false = all of it, "missing" = there is no such file, anything else = the
-- file is there (or was, this session) and could not be read in full.
local function openPath(p, base)
  local there, size = fileInfo(p)
  local f = there and fopen(p, "r")
  if not f then
    local why = there and "open failed" or (S.seen[base] and "vanished" or "missing")
    return function() return nil end, function() end, function() return why end
  end
  S.seen[base] = true
  local queue, qi, qn = {}, 1, 0
  local rest, eof, failed, got = "", false, false, 0
  local function close()
    if f then pcall(function() f:close() end) f = nil end
    eof = true
  end
  local byte = string.byte
  local function keep(l)                            -- data line? (CR stripped)
    if byte(l, -1) == 13 then l = string.sub(l, 1, -2) end
    if l ~= "" and byte(l, 1) ~= 35 then qn = qn + 1; queue[qn] = l end   -- 35 = "#"
  end
  local function nextLine()
    while true do
      if qi <= qn then
        qi = qi + 1
        return queue[qi - 1]
      elseif eof then
        if rest == "" then return nil end
        S.torn[base] = true                         -- the next append starts a new line
        qi, qn = 1, 0
        keep(rest)                                  -- the last line, without a newline
        rest = ""
      else
        local ok, chunk = pcall(function() return f:read(CHUNK) end)
        if not ok then
          failed, chunk, rest = "read failed", nil, ""
        end
        got = got + (chunk and #chunk or 0)
        if not chunk or chunk == "" or #chunk < CHUNK then
          close()
          if not failed and size and (size < 0 or got < size) then
            failed, chunk, rest = "short read " .. got .. "/" .. size, nil, ""
          end
        end
        if chunk and chunk ~= "" then
          local data, last = rest .. chunk, nil
          qi, qn = 1, 0
          for l, e in string.gmatch(data, "([^\r\n]*)\r?\n()") do
            if l ~= "" and byte(l, 1) ~= 35 then qn = qn + 1; queue[qn] = l end   -- 35 = "#"
            last = e
          end
          rest = last and string.sub(data, last) or data
        end
      end
    end
  end
  return nextLine, close, function() return failed end
end

local function openLines(base)
  local p = path(base)
  if not p then return function() return nil end, function() end, function() return false end end
  if not S.inTmp[base] and not fileInfo(p) and isWhole(tmpPath(base)) then S.inTmp[base] = tmpInfo(base) end
  if S.inTmp[base] and not settle(base) then p = tmpPath(base) end
  return openPath(p, base)
end

-- Every data line. Returns the lines; {}, "missing" when there is no such file;
-- nil and the reason when it could not be read in full. A caller that is going
-- to write the file back must stop on nil.
local function collect(make, nextLine, _, failed)
  local rows = {}
  for line in nextLine do rows[#rows + 1] = make and make(line) or line end
  local why = failed()
  if why == "missing" then return {}, why end
  if why then return nil, why end
  return rows
end
local function readLines(base) return collect(nil, openLines(base)) end
local function readRows(base) return collect(splitLine, openLines(base)) end   -- split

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

-- A write error is a status-line message ("storage: append diag"), and it
-- used to be sticky: one failed append -- which the radio does produce,
-- right after boot -- kept that message on the bottom line for the whole
-- session, hiding the telemetry warning and the set captions. Any later
-- successful write clears it. The "no writable Files/ folder" case is
-- different (nothing can succeed after it) and is left alone.
local NO_DIR_ERROR = "no writable Files/ folder"
local function clearDirError()
  if S.ioError == NO_DIR_ERROR then S.ioError = nil end
end
local function clearWriteError()
  if next(S.unsaved) then return end         -- a throw still isn't on the card
  if S.ioError and S.ioError ~= NO_DIR_ERROR then S.ioError = nil end
end

-- One line at the end of a file. True only if it landed whole, as far as this
-- firmware can tell (without os.stat the size can't be compared).
local function appendLine(base, line)
  if S.inTmp[base] then settle(base) end
  local p = S.inTmp[base] and tmpPath(base) or path(base)
  local there, before = fileInfo(p)
  if not there then before = 0 end
  local f = fopen(p, "a")
  if not f then return false end
  -- the file ends in half a line (a write that broke off, now or before the
  -- power went): start a new one, or this row would be glued to it and lost
  local text = (S.torn[base] and "\n" or "") .. line .. "\n"
  local ok = put(f, text)
  pcall(f.close, f)
  local _, after = fileInfo(p)
  if ok and before and after and before >= 0 and after >= 0 then ok = after >= before + #text end
  S.torn[base] = not ok or nil
  if ok then S.seen[base] = true end
  if S.inTmp[base] then S.inTmp[base].size = after end
  return ok
end

-- Writes the rows still waiting for this file, oldest first.
local function flush(base)
  local q = S.unsaved[base]
  while q do
    if not appendLine(base, q[1]) then return false end
    table.remove(q, 1)
    if #q == 0 then S.unsaved[base] = nil; q = nil end
  end
  return true
end

-- A row that can't be written now is kept and tried again once a second
-- (pollUnsaved): until 2.1.5 that throw was on screen but never on the card.
local function appendRow(base, fields)
  if not S.dir then return false end
  local q = S.unsaved[base] or {}
  S.unsaved[base] = q
  q[#q + 1] = table.concat(fields, ",")
  S.unsavedAt = os.time() + 1
  if flush(base) then clearWriteError() return true end
  if diag and #q == 1 then diag("io_error", "append " .. base) end
  S.ioError = "append " .. base
  return false
end

local function pollUnsaved()
  if not next(S.unsaved) or os.time() < (S.unsavedAt or 0) then return end
  S.unsavedAt = os.time() + 1
  for _, base in ipairs(opts.bases) do
    local n = S.unsaved[base] and #S.unsaved[base]
    if n and flush(base) then diag("io_back", string.format("saved %d %s late", n, base)) end
  end
  clearWriteError()
end

-- ---- whole-file rewrite
--
-- For undo, erase and the like, which drop rows of the active glider and must
-- keep every other glider's. In two steps, so that at every moment one whole
-- copy is on the card and the app knows which:
--   prepare  writes <base>.tmp, ending in "# end" (a comment to every reader).
--            If that fails nothing has happened yet.
--   settle   puts it in the place of the .csv. If that fails, now or because
--            the power went, the .tmp IS the file (S.inTmp) until it works.
-- At power-up a .tmp holding "# end" is therefore newer than the .csv, and one
-- without it is scrap.
local END = "# end"

local function writeRows(p, rows)
  local f = fopen(p, "w")
  if not f then return false end
  local bytes, ok = 0, true
  for i = 1, #rows + 1 do
    local r = rows[i] or END
    local l = (type(r) == "string" and r or table.concat(r, ",")) .. "\n"   -- a row, or a raw line
    bytes = bytes + #l
    if not put(f, l) then ok = false break end
  end
  pcall(f.close, f)
  if not ok then return false end
  local there, size = fileInfo(p)
  return there and (size == nil or size == bytes)
end

-- true / false, or nil when it can't be read just now
isWhole = function(p)
  local there, size = fileInfo(p)
  if not there then return false end
  local f = fopen(p, "r")
  if not f then return nil end
  local prev, found, got = "", false, 0
  local ok = pcall(function()
    while not found do
      local chunk = f:read(CHUNK)
      if not chunk or chunk == "" then break end
      got = got + #chunk
      found = string.find(prev .. chunk, END .. "\n", 1, true) ~= nil
      prev = string.sub(chunk, -#END)
      if #chunk < CHUNK then break end
    end
  end)
  pcall(f.close, f)
  if found then return true end
  if not ok or (size and (size < 0 or got < size)) then return nil end
  return false
end

-- A whole .tmp left lying would win over the .csv at the next power-up, so
-- unless the removal says it worked, empty it first and remove it then.
local function dropTmp(base)
  local tmp = tmpPath(base)
  for _ = 1, 3 do
    if os.remove then
      local ok, r = pcall(os.remove, tmp)
      if ok and r then return end
    end
    local f = fopen(tmp, "w")
    if f then
      pcall(f.close, f)
      if os.remove then pcall(os.remove, tmp) end
      return
    end
  end
end

tmpInfo = function(base)
  local _, size = fileInfo(tmpPath(base))
  return { size = size }
end

settle = function(base, rows)
  local p, tmp = path(base), tmpPath(base)
  if not fileInfo(tmp) then
    -- Swapped after all, or just not to be seen now? Only the size tells the
    -- new file from the old one (nil without os.stat: then ask once more).
    local there, size = fileInfo(p)
    if not there or size ~= S.inTmp[base].size or (size == nil and fileInfo(tmp)) then return false end
    S.inTmp[base] = nil
    return true
  end
  local done = false
  if os.rename and os.remove then
    pcall(os.remove, p)
    local ok, r = pcall(os.rename, tmp, p)
    done = ok and r
  end
  if not done then                         -- no usable rename: copy it
    rows = rows or collect(nil, openPath(tmp, base))
    done = rows and writeRows(p, rows)
    if done then dropTmp(base) end
  end
  if done then S.inTmp[base] = nil end
  return done and true or false
end

local function prepare(base, rows)
  if S.inTmp[base] and not settle(base) then return false end    -- never over the only copy
  if writeRows(tmpPath(base), rows) then return true end      -- its size is read in commit
  dropTmp(base)
  S.ioError = "rewrite " .. base
  if diag and base ~= "diag" then diag("io_error", "rewrite " .. base) end
  return false
end

local function commit(base, rows)
  S.inTmp[base], S.torn[base] = tmpInfo(base), nil
  settle(base, rows)
  S.seen[base] = true
  clearWriteError()
end

local function rewrite(base, rows)
  if not S.dir or not prepare(base, rows) then return false end
  commit(base, rows)
  return true
end

-- Leftover .tmp files at power-up. False: one can't be read, so which copy
-- counts isn't known yet.
local function recoverTmp()
  local sure = true
  for _, base in ipairs(opts.bases) do
    if fileInfo(tmpPath(base)) then
      local whole = isWhole(tmpPath(base))
      if whole then
        S.inTmp[base], S.recovered = tmpInfo(base), base
        settle(base)
      elseif whole == nil then sure = false
      elseif fileInfo(path(base)) then dropTmp(base) end
    end
  end
  return sure
end

-- For undo and the rest: the lines of a file about to be rewritten, or nil and
-- "read" / "write" when they can't be had. "Missing" only counts as empty when
-- nothing in memory came from it. With no Files/ folder at all the app runs
-- from memory.
local function linesToEdit(base)
  if not S.dir then return {} end
  if not flush(base) then return nil, "write" end
  local lines, why = readLines(base)
  if why == "missing" and opts.has(base) then lines = nil end
  if lines then return lines end
  if diag then diag("io_error", "read " .. base .. " " .. tostring(why)) end
  return nil, "read"
end
local function saveLines(base, lines) return not S.dir or rewrite(base, lines) end
-- Both logs or neither.
local function saveBoth(baseA, a, baseB, b)
  if not S.dir then return true end
  if not prepare(baseA, a) then return false end
  if not prepare(baseB, b) then dropTmp(baseA) return false end
  commit(baseA, a)
  commit(baseB, b)
  return true
end

-- What a refused undo, cancel, erase or mark says. Nothing was changed, in
-- memory or on the card, so the pilot can simply try again.
local function refuse(why)
  opts.setStatus(why == "write" and "can't save - nothing changed"
                 or "can't read saved " .. opts.noun .. " - nothing changed")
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
  local p = path("diag")
  if not p then return false end
  if S.diagCount == nil then S.diagCount = 0 end
  local f = fopen(p, "a")
  if not f then
    S.ioError = "append diag"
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
  if not ok then S.ioError = "append diag" return false end
  clearWriteError()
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
  local text = string.gsub(table.concat(parts), END .. "\n", "")
  if string.sub(text, -1) ~= "\n" then text = text .. "\n" end
  local _, rows = string.gsub(text, "\n", "")
  local at = 1
  for _ = 1, rows - DIAG_CAP do at = string.find(text, "\n", at, true) + 1 end
  rewrite("diag", { string.sub(text, at, -2) })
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

return { splitLine = splitLine, openLines = openLines, readLines = readLines, readRows = readRows,
         countLines = countLines, fileInfo = fileInfo, path = path, appendLine = appendLine,
         flush = flush, appendRow = appendRow, pollUnsaved = pollUnsaved, trimDiag = trimDiag, rewrite = rewrite,
         recoverTmp = recoverTmp, linesToEdit = linesToEdit, saveLines = saveLines, saveBoth = saveBoth,
         refuse = refuse, clearDirError = clearDirError, diag = diag, NO_DIR = NO_DIR_ERROR,
         touch = touch, readFailed = readFailed, readWorked = readWorked, DIAG_CAP = DIAG_CAP, DIAG_SLACK = DIAG_SLACK }
end
