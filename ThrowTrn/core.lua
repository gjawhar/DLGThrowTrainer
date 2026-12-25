-- ThrowTrainer core: identity, persistence, capture, grouping, statistics.
-- Loaded once by main.lua and shared by the widget and the tool, so there is
-- exactly one in-memory state and one set of files.

local core = {}

core.VERSION = "2.1.5"
core.APP = "thrwtrn"          -- main.lua checks it: never run a sibling app's core.lua

-- ---------------------------------------------------------------- constants

local LOG_CAP       = 5000           -- rolling record cap
local STATUS_SEC    = 3              -- status line dwell, wall-clock seconds
-- The telemetry freshness gate is S.cfg.stale (seconds, 0 = off), see
-- defaults() -- no longer a constant here.

core.STATUS_SEC = STATUS_SEC

-- Throw capture timing (2026-09-12, see realCapture / pollLaunchCycle).
-- CAPTURE_DELAY_SEC mirrors the template's own EXIT_ZOOM_DELAY (Edge(not
-- ZOOM_MODE) + 3 s) so the widget and the radio's height callout read
-- the same settled peak. BOOT_CALL_IGNORE_SEC: the template's ALT_CALL
-- fires once ~3 s after power-on (that same edge, taken at boot), with
-- no telemetry yet -- a real edge, not a stale-state artefact, so it
-- can't be filtered by seeding the previous value; ignoring callout
-- edges in a short window after boot is what removes it.
local CAPTURE_DELAY_SEC     = 3
local BOOT_CALL_IGNORE_SEC  = 10
-- The template's SF11 resets the Altitude sensor on the launch button,
-- and for the next 3-5 s (field logs, 2026-09-13/15) its age() reads -1
-- ("never received") even though packets are arriving. A capture that
-- lands inside that window would be refused as stale for no reason, so
-- captureThrow waits once, RESET_WAIT_SEC, if age is still -1 within
-- RESET_GRACE_SEC of the launch. The same grace keeps the on-screen "no
-- telemetry" warning and the telem_lost diag row from firing on every
-- single throw.
local RESET_WAIT_SEC   = 2
local RESET_GRACE_SEC  = 10
-- diag "boot" row: written from wakeup this long after init, retried
-- once a second until it lands (see pollBootRow / diag's comment).
local BOOT_ROW_DELAY_SEC = 1
local BOOT_ROW_MAX_TRIES = 30

-- DLG template flight-mode numbering (CATEGORY_FLIGHT member 0's value),
-- confirmed in reference_category_flight.md. Setup marks are only watched
-- for and only confirmed while in one of these two.
local FM_LAUNCH = 2
local FM_ZOOM   = 3
-- Exposed so screen.lua can name a flight mode without hardcoding the DLG
-- template's numbering a second time.
core.FM_LAUNCH = FM_LAUNCH
core.FM_ZOOM   = FM_ZOOM

-- ---------------------------------------------------------------- state

local S = {
  ready      = false,
  gid        = nil,
  modelId    = "",
  name       = "",
  unit       = "",              -- whatever the sensor reports; never converted
  launches   = {},              -- active glider only, oldest first
  events     = {},              -- active glider only, oldest first
  sessionLaunches = 0,          -- appended during this power-on
  sessionEvents   = 0,
  seen       = {},              -- files read or written this power-on: one of
                                -- these gone "missing" is a card fault
  inTmp      = {},              -- files whose newest whole copy is still the
                                -- .tmp a rewrite could not swap in (see settle)
  torn       = {},              -- files that end in half a line
  unsaved    = {},              -- rows whose append failed, per file, in order
  statOk     = false,           -- os.stat has worked this session
  held       = {},              -- throws waiting for the log to be readable
  readFail   = nil,             -- { what, since } while a file can't be read
  cfgPending = false,           -- config.csv not read yet, S.cfg is defaults
  cfgUnseen  = false,           -- there was no config.csv to be seen at the load
  cfgSave    = {},              -- gid -> settings still to be written
  seq        = 0,               -- append order within this power-on
  dir        = nil,             -- resolved Files/ path, nil = no persistence
  ioError    = nil,
  status     = nil,
  statusAt   = 0,
  altSrc     = nil,
  callSrc    = nil,
  launchSrc  = nil,
  -- Raw FS1-FS4 sources. What each ACTUALLY does is whatever screen.lua's
  -- V.keys currently holds at that index (all 4 slots filled as of 2.0 --
  -- CHANGE/LOG/CONFIG/SETUP) -- core.pollFS below only does edge-detection
  -- and returns an index, it doesn't hardcode an action per FS.
  fs1        = nil,
  fs2        = nil,
  fs3        = nil,
  fs4        = nil,
  -- All four only act once Throw Trainer's widget is the visible, focused
  -- thing on screen -- see main.lua's widgetWakeup and core.pollFS below.
  prevCall   = -100,
  -- Launch-cycle tracking for the flight-mode capture path (2026-09-12):
  prevFM     = nil,     -- last flight-mode reading, nil until the first
  launchSeen = false,   -- Launch mode entered since the last capture cycle
  captured   = false,   -- this cycle already produced a capture attempt
  captureAt  = nil,     -- os.time() at which the fm path reads the peak
  captureVia = nil,     -- trigger name carried across a RESET_WAIT deferral
  captureWaited = false,-- the one RESET_WAIT_SEC deferral has been used
  lastLaunchAt = nil,   -- os.time() Launch mode was last entered
  bootAt     = 0,
  prevChange = -100,
  prevUndo   = -100,
  prevFS1    = -100,
  prevFS2    = -100,
  prevFS3    = -100,
  prevFS4    = -100,
  lastChangeAt = 0,
  undoArmed    = false,
  cfg        = {},

  -- ---- 2.0: auto-detected setup marks (camber/reflex, elevator, rudder
  -- offset) -- see project memory project_throwtrainer_2.0_marks.md for
  -- the full spec and the probe results these read mechanisms rest on.
  camberSrc  = nil,   -- CATEGORY_TRIM member 2 ("Trim Throttle")
  elevSrc    = nil,   -- CATEGORY_TRIM member 1 ("Trim Elevator")
  rudSrc     = nil,   -- VAR "V_RudOffset", no category
  fmSrc      = nil,   -- CATEGORY_FLIGHT member 0 ("Current F.M.")
  -- Camber/elev baselines are PER FLIGHT MODE (keyed by FM_LAUNCH/FM_ZOOM)
  -- -- confirmed via TrimProbe that a trim's value() only ever reflects
  -- whichever mode is CURRENTLY active, so there is no way to read
  -- Launch's camber while sitting in Zoom. Each mode's baseline is
  -- captured lazily, the first time that mode is actually visited after a
  -- reset -- see core.pollSetupChange. rud has no such split: V_RudOffset
  -- is a Variable, not a trim, readable at any time regardless of flight
  -- mode (only its EFFECT on the rudder channel is Launch-only).
  baseCamberByFM = {},
  baseElevByFM   = {},
  baseRud    = nil,
  rudBaselineAt = 0,  -- os.time() after which baseRud may be read, see
                      -- RUD_SETTLE_SEC / core.captureSetupBaseline
  -- Marks with grp > this count toward "since baseline", and the set just
  -- before the first of them is what COMPARE's top row averages (see
  -- core.baselineGroup). Never persisted directly -- derived from the log
  -- on every load as the group of the most recent "revert" or "accept"
  -- event (see deriveBaselineGrp), which is what makes it survive a power
  -- cycle at all (an earlier version only ever set it in memory, so a
  -- completed revert's baseline silently evaporated on reboot).
  baselineGrp = 0,
  -- pendingByFM[FM_LAUNCH] / pendingByFM[FM_ZOOM] = {camber=, elev=}
  -- deltas, independently -- both can be live at once (the pilot adjusted
  -- something in each mode before ever throwing), matching the approved
  -- Setup Change Detected mockup showing both cards simultaneously.
  pendingByFM = {},
  pendingRud  = nil,  -- rud delta, watched only while fm == FM_LAUNCH
  -- Edge-triggered, not level: true for exactly one paint after
  -- hasPendingSetup() flips false->true, then consumed (see
  -- core.consumeSetupJustDetected). screen.lua uses this to auto-switch to
  -- the Setup Change Detected screen ONCE per newly-detected change, not on
  -- every paint while a change sits pending -- otherwise a pilot who
  -- deliberately backs out to LOG or CFG while a change is still
  -- unconfirmed would get yanked back to it on the very next frame.
  setupJustDetected = false,
  -- Edge, same pattern: true for one paint after core.recordLaunch logs a
  -- throw, consumed by screen.lua to drop back to Main from wherever it
  -- was (see core.consumeLaunchRecorded).
  launchJustRecorded = false,
  -- Set only while the Reverting-to-Mark screen is live: { grp, ts, axes =
  -- { {fm, axis, label, current, target}, ... }, rud = {label,current,target}
  -- or nil }. Targets are snapshotted ONCE by core.beginRevert and never
  -- recomputed from a moving "current" afterward -- see its own comment.
  -- nil the rest of the time.
  revertTarget = nil,
}

core.S = S

-- ---------------------------------------------------------------- config

-- Shipping defaults. (Dropped to 0/0 during 2026-09-09/10 simulator
-- testing so telemetry-less sim throws still registered; restored for
-- the field test. For sim work, lower "Minimum height" in CFG instead --
-- it's a per-glider setting -- rather than editing this again.)
local DEFAULTS_FT = { floor = 25 }
local DEFAULTS_M  = { floor = 8  }

local function defaults()
  local d = {
    floor        = DEFAULTS_FT.floor,
    timeout      = 15,          -- capture window cap, seconds
    stale        = 2,           -- telemetry freshness gate, seconds; 0 = off
                                 -- (2026-09-10: a CFG setting rather than a
                                 -- code constant so simulator testing, where
                                 -- injected frames don't keep the sensor's
                                 -- age fresh reliably, can switch it off
                                 -- without a must-revert-before-shipping edit)
    bars         = 0,           -- 0 = auto
    window       = 20,          -- rolling comparison window
    theme        = 2,           -- 1 Night, 2 Day -- day/outdoor use is the
                                 -- common case, so that's the default now
    changeSwitch = nil,
    undoSwitch   = nil,
    -- Telemetry sensor NAME for the Main-screen RX voltage readout. A
    -- string, not a source object, on purpose: source objects don't
    -- survive config.csv (see CLAUDE.md's switch-persistence note --
    -- tostring() of a source is inert on reload), a name re-resolves at
    -- boot. Pilot's 2026-09-12 request: some setups feed RX voltage
    -- through an analog input (e.g. "AN1") rather than the RxBatt sensor.
    rxSensor     = "RxBatt",
  }
  return d
end

core.defaults = defaults

-- Swap the floor default for metres rather than converting 25 ft into an
-- awkward 7.6 m. Only applied while the value is still the default.
local function applyUnitDefaults()
  if S.unit ~= "m" then return end
  if S.cfg.floor == DEFAULTS_FT.floor then S.cfg.floor = DEFAULTS_M.floor end
end

function core.activeGid()
  return S.gid
end

function core.configGid()
  return S.gid
end

-- ---------------------------------------------------------------- files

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

local function tryDir(dir)
  local path = dir .. "probe.tmp"
  local f = io.open(path, "w")
  if not f then return false end
  f:write("x")
  f:close()
  if os.remove then pcall(os.remove, path) end
  return true
end

-- Ethos resolves relative paths against the script folder, but that is not
-- guaranteed for every build, so probe the candidates once and remember which
-- one actually accepted a write.
local function resolveDir()
  local candidates = {
    "Files/",
    "/scripts/ThrowTrn/Files/",
    "SCRIPTS:/ThrowTrn/Files/",
  }
  for i = 1, #candidates do
    local ok, works = pcall(tryDir, candidates[i])
    if ok and works then return candidates[i] end
  end
  return nil
end

local function fileName(base)
  return base .. ".csv"
end

local function path(base)
  if not S.dir then return nil end
  return S.dir .. fileName(base)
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
  for _, base in ipairs({ "gliders", "launches", "events" }) do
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
  for _, base in ipairs({ "launches", "events", "gliders", "config" }) do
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
  if why == "missing" and #(S[base] or {}) > 0 then lines = nil end
  if lines then return lines end
  if diag then diag("io_error", "read " .. base .. " " .. tostring(why)) end
  return nil, "read"
end
local function saveLines(base, lines) return not S.dir or rewrite(base, lines) end
-- Both logs or neither.
local function saveBoth(launches, events)
  if not S.dir then return true end
  if not prepare("launches", launches) then return false end
  if not prepare("events", events) then dropTmp("launches") return false end
  commit("launches", launches)
  commit("events", events)
  return true
end

-- Is this raw line the glider's? The gid is field 2 of both logs.
local function ownLine(line, gid)
  local c = string.find(line, ",", 1, true)
  return c and string.sub(line, c + 1, c + #gid + 1) == gid .. "," or false
end

-- What a refused undo, cancel, erase or mark says. Nothing was changed, in
-- memory or on the card, so the pilot can simply try again.
local function refuse(why)
  core.setStatus(why == "write" and "can't save - nothing changed"
                 or "can't read saved throws - nothing changed")
  return false
end

core.readRows = readRows
core.rewrite  = rewrite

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
  local ok = put(f, table.concat({ tostring(os.time()), S.gid or "", code, detail }, ",") .. "\n")
  pcall(f.close, f)
  S.diagLost = ok and 0 or (S.diagLost or 0) + 1
  if not ok then S.ioError = "append diag" return false end
  clearWriteError()
  S.diagCount = S.diagCount + 1
  if S.diagCount > DIAG_CAP + DIAG_SLACK then
    local rows = {}
    local nextLine, _, failed = openLines("diag")
    for line in nextLine do rows[#rows + 1] = line end
    if failed() or #rows == 0 then return true end      -- never rewrite it from a failed read
    local kept = {}
    for i = math.max(1, #rows - DIAG_CAP + 1), #rows do kept[#kept + 1] = rows[i] end
    rewrite("diag", kept)
    S.diagCount = #kept
  end
  return true
end
-- The trouble log must never be the trouble: an error in it would abort
-- whatever was being saved.
diag = function(code, detail)
  local ok, res = pcall(writeDiag, code, detail)
  return ok and res or false
end
core.diag = diag
core.DIAG_CAP = DIAG_CAP
core.DIAG_SLACK = DIAG_SLACK

-- ---------------------------------------------------------------- identity

local function modelIdString()
  local ok, ids = pcall(model.id)
  if not ok or type(ids) ~= "table" then return "?" end
  local parts = {}
  for i = 1, #ids do parts[#parts + 1] = tostring(ids[i]) end
  if #parts == 0 then
    -- Some builds return a keyed table rather than an array.
    for k, v in pairs(ids) do parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
    table.sort(parts)
  end
  return table.concat(parts, "|")
end

local function modelName()
  local ok, n = pcall(model.name)
  if ok and type(n) == "string" and n ~= "" then return n end
  return "model"
end

-- Identity is derived from gliders.csv keyed on model.id(), not from widget
-- storage. Storage travels with a cloned model and so cannot distinguish a
-- clone from its original; a clone receives a fresh receiver number, so it
-- simply will not be found here and is minted a new id automatically.
-- Returns "new" when this glider has never been seen before (a fresh mint, not
-- a rename of an existing one), "known" when it has, and nil plus the reason
-- when gliders.csv could not be read: S.gid is then nil and the caller tries
-- again (see "boot load"). Guessing "new" there cost the glider its history
-- for good, because the new id was written over the old one (fixed in 2.1.5).
-- "missing" is suspect too, the more so beside other data files (why is then
-- "missing", on an empty card "blank"); acceptMissing says it has had its chances.
local function bindIdentity(acceptMissing)
  S.modelId = modelIdString()
  S.name    = modelName()
  S.gid     = nil

  if not flush("gliders") then return nil, "unsaved" end   -- its own row may be in there
  local rows, why = readRows("gliders")
  if not rows then return nil, why end
  if why == "missing" and not acceptMissing then
    for _, base in ipairs({ "launches", "events", "config" }) do
      if fileInfo(path(base)) then return nil, why end
    end
    return nil, "blank"
  end
  local byBoth, byId = nil, nil

  for i = 1, #rows do
    local r = rows[i]
    if r[2] == S.modelId then
      byId = byId or r
      if r[3] == S.name then byBoth = byBoth or r end   -- the oldest row wins
    end
  end

  local hit = byBoth or byId
  if hit then
    S.gid = hit[1]
    if hit[3] ~= S.name then       -- renamed: refresh the readable name only
      hit[3] = S.name
      rewrite("gliders", rows)
    end
    return "known"
  end
  S.gid = "G" .. tostring(os.time()) .. "-" .. string.gsub(S.modelId, "|", "_")
  appendRow("gliders", { S.gid, S.modelId, S.name })   -- tried until it is on the card
  return "new"
end

-- ---------------------------------------------------------------- sources

local function getSensor(name)
  local ok, src = pcall(system.getSource,
    { category = CATEGORY_TELEMETRY_SENSOR, name = name })
  if ok then return src end
  return nil
end

local function getLogic(name)
  local ok, src = pcall(system.getSource,
    { category = CATEGORY_LOGIC_SWITCH, name = name })
  if ok then return src end
  return nil
end

-- Direct flight-mode read, confirmed working -- see project memory
-- reference_category_flight.md. system.getFlightMode() does not exist on
-- this firmware; CATEGORY_FLIGHT member 0 ("Current F.M.") is the real
-- source, its :value() a live numeric index matching the DLG template's
-- own numbering: 0=Cruise, 1=CAL, 2=Launch, 3=Zoom, 4=Landing, 5=Speed,
-- 6=Therm2, 7=Therm1.
local function getFlightModeSrc()
  local ok, src = pcall(system.getSource, { category = CATEGORY_FLIGHT, member = 0 })
  if ok then return src end
  return nil
end

-- Function Switches (FS1-FS4) are not logic switches and have no
-- documented CATEGORY_* constant -- confirmed via the DLGPoker project's
-- own hardware sweep (its spec S11): asking a manually-picked FS1 source
-- what it is returned raw category number 12, member 0, with FS2-FS4 as
-- members 1-3 of that same numeric category. Ethos 26.x names it
-- CATEGORY_FUNCTION_SWITCH (confirmed equal to 12 by the Dial In probe);
-- the literal stays as the fallback for firmware without the constant.
local FS_CATEGORY_NUMERIC = rawget(_G, "CATEGORY_FUNCTION_SWITCH") or 12

local function getFS(member)
  local ok, src = pcall(system.getSource,
    { category = FS_CATEGORY_NUMERIC, member = member })
  if ok then return src end
  return nil
end

-- Camber/reflex and Elevator are genuine Ethos trims (independent per
-- flight mode natively -- confirmed live-tracking AND per-FM scoping via
-- a throwaway TrimProbe tool, 2026-09-08). CATEGORY_TRIM member indices
-- are NOT the standard AETR order on this template -- confirmed by name
-- in the probe sweep: 0=Rudder, 1=Elevator, 2=Throttle, 3=Aileron. Throttle
-- is repurposed for camber/reflex (the DLG template's own convention --
-- see dlg_ethos_220_SettingsRef.xlsx's "Controls and FMs" sheet: "Throttle
-- trim -- Camber/reflex adjustment, per flight mode"). These are
-- READ-ONLY from Lua -- confirmed both empirically (a value() write is a
-- silent no-op) and against FrSky's own Ethos Lua reference docs (Source
-- class's value() write capability is documented as scoped to "Lua
-- sources / Vars / Telemetry sensors" -- trims aren't in that list, and
-- no model.setTrim or equivalent exists). Do not add write code for these.
local function getTrimMember(member)
  local ok, src = pcall(system.getSource, { category = CATEGORY_TRIM, member = member })
  if ok then return src end
  return nil
end

-- V_RudOffset is an Ethos model Variable (Ethos 1.5+'s own named-variable
-- feature), not a trim -- resolves via a bare name lookup, no category,
-- and unlike the trims above IS writable via src:value(x) (confirmed by
-- CurveVarProbe). Only takes effect in Launch mode per the DLG template's
-- own Mixers sheet (the "RudderOffset" mixer line is Launch-only).
local function getVar(name)
  local ok, src = pcall(system.getSource, { name = name })
  if ok then return src end
  return nil
end

-- The RX voltage sensor comes from config by name (cfg.rxSensor,
-- default "RxBatt"). Tried as a telemetry sensor first, then as a bare
-- name lookup so a non-telemetry-category source picked in CFG still
-- resolves. Called from resolveSources (before config is loaded, so the
-- default applies), again from core.init once config IS loaded, and from
-- core.setRxSensor. Retried on a slow cadence in wakeup while nil rather
-- than every wakeup -- it's a cosmetic readout, and a model that simply
-- has no such sensor shouldn't pay a per-wakeup lookup for it forever.
function core.resolveRxSource()
  local name = S.cfg and S.cfg.rxSensor
  if type(name) ~= "string" or name == "" then name = "RxBatt" end
  S.rxBattSrc = getSensor(name)
  if not S.rxBattSrc then
    local ok, src = pcall(system.getSource, { name = name })
    if ok then S.rxBattSrc = src end
  end
  S.rxRetryAt = os.time() + 5
end

function core.rxSensorName()
  local name = S.cfg and S.cfg.rxSensor
  if type(name) ~= "string" or name == "" then name = "RxBatt" end
  return name
end

-- CFG setter: nil/"" restores the default. Persists the name and
-- re-resolves immediately so the corner readout follows the picker.
function core.setRxSensor(name)
  if type(name) ~= "string" or name == "" then name = nil end
  S.cfg.rxSensor = name or "RxBatt"
  core.saveConfig()
  core.resolveRxSource()
end

local function resolveSources()
  S.altSrc    = getSensor("Altitude")
  S.callSrc   = getLogic("ALT_CALL")
  S.launchSrc = getLogic("MOM_LAUNCH")
  S.fs1 = getFS(0)
  S.fs2 = getFS(1)
  S.fs3 = getFS(2)
  S.fs4 = getFS(3)
  S.camberSrc = getTrimMember(2)
  S.elevSrc   = getTrimMember(1)
  S.rudSrc    = getVar("V_RudOffset")
  S.fmSrc     = getFlightModeSrc()
  -- Receiver battery, shown small on Main (pilot's request 2026-09-12:
  -- they were flipping to the telemetry screen between throws just to
  -- check it). "RxBatt" is the sensor the DLG template's own RXBAT_LOW
  -- switch reads (SettingsRef, LSW27: "RxBatt < 7.00V"); the switch is
  -- what turns the readout red, so the widget agrees with the radio's
  -- own low-battery call rather than inventing a threshold. Both are
  -- optional -- a model without them just shows "RX --".
  core.resolveRxSource()
  S.rxLowSrc  = getLogic("RXBAT_LOW")
  if S.altSrc then
    local ok, u = pcall(function() return S.altSrc:stringUnit() end)
    if ok and type(u) == "string" and u ~= "" then S.unit = u end
  end
  if S.unit == "" then S.unit = "ft" end
end

core.resolveSources = resolveSources

-- One-line picture of what resolveSources found, for diag rows. "ok" or
-- "MISSING" per source so a grep for MISSING finds every bad boot. The
-- same string is what the wakeup retry compares to notice a late arrival.
local function sourcesSummary()
  local function ok(v) return v and "ok" or "MISSING" end
  local nfs = (S.fs1 and 1 or 0) + (S.fs2 and 1 or 0) + (S.fs3 and 1 or 0) + (S.fs4 and 1 or 0)
  return string.format("alt=%s call=%s launch=%s fm=%s rud=%s camber=%s elev=%s fs=%d rx=%s:%s unit=%s",
    ok(S.altSrc), ok(S.callSrc), ok(S.launchSrc), ok(S.fmSrc), ok(S.rudSrc),
    ok(S.camberSrc), ok(S.elevSrc), nfs, core.rxSensorName(), ok(S.rxBattSrc), S.unit or "")
end
core.sourcesSummary = sourcesSummary

-- ---------------------------------------------------------------- config io

-- A read that keeps failing: one diag row when it starts, one when it ends,
-- and the text core.status() shows meanwhile.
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

-- While config.csv can't be read S.cfg is the defaults, S.cfgPending is set and
-- pollConfig keeps trying; a setting changed meanwhile (it differs from
-- S.cfgBase) is kept on top of what the file says once it is read.
local storeConfig
local function loadConfig()
  local edits = {}
  if S.cfgPending and S.cfgPending == S.modelId then
    for k, v in pairs(S.cfg) do
      if S.cfgBase[k] ~= v then edits[k] = v end
    end
  end
  S.cfg = defaults()
  local gid = core.configGid()
  if gid and S.cfgSave[gid] and not S.cfgPending then   -- back before they were saved
    S.cfg = S.cfgSave[gid]
    return
  end
  local rows, why
  if gid then rows, why = readRows("config") end
  for i = 1, #(rows or {}) do
    local r = rows[i]
    if r[1] == gid then
      local key, raw = r[2], r[3]
      local num = tonumber(raw)
      if num then S.cfg[key] = num
      elseif raw == "" then S.cfg[key] = nil
      else S.cfg[key] = raw end
    end
  end
  applyUnitDefaults()
  S.cfgBase = {}
  for k, v in pairs(S.cfg) do S.cfgBase[k] = v end
  for k, v in pairs(edits) do S.cfg[k] = v end
  S.cfgRetryAt = os.time() + 1
  if not rows then
    S.cfgPending = S.modelId
    if gid then readFailed("settings", "config", why) end
    return
  end
  S.cfgPending, S.cfgUnseen = false, why == "missing"
  readWorked("settings")
  if next(edits) then storeConfig() end
end

local function writeConfig(gid, cfg)
  local rows, why = readRows("config")
  if not rows then return false end        -- other gliders' settings are in there
  local kept = {}
  for i = 1, #rows do
    if rows[i][1] ~= gid then kept[#kept + 1] = rows[i] end
  end
  local d = defaults()
  for k, v in pairs(cfg) do
    -- Only persist genuine departures from the defaults, so a later default
    -- change is picked up rather than frozen by an old write.
    if v ~= nil and v ~= d[k] and type(v) ~= "table" then
      kept[#kept + 1] = { gid, k, tostring(v) }
    end
  end
  if why ~= "missing" then return rewrite("config", kept) end
  -- No config.csv: add to it rather than replace it. If it was there after all
  -- nothing is lost, and the later row wins when it is read.
  for i = 1, #kept do
    if not appendLine("config", table.concat(kept[i], ",")) then return false end
  end
  return true
end

storeConfig = function()
  local gid = core.configGid()
  S.cfgSave[gid] = S.cfg
  S.cfgRetryAt = os.time() + 1
  if writeConfig(gid, S.cfg) then S.cfgSave[gid] = nil end
end

function core.saveConfig()
  if not S.dir or S.cfgPending then return end   -- pending: loadConfig saves the edits
  if S.cfgUnseen then                            -- look again before writing over it
    S.cfgPending = S.modelId
    loadConfig()
  else
    storeConfig()
  end
end

-- Once a second while settings are still to be read or written.
local function pollConfig()
  if not (S.cfgPending or next(S.cfgSave)) or os.time() < (S.cfgRetryAt or 0) then return end
  S.cfgRetryAt = os.time() + 1
  local gid, cfg = next(S.cfgSave)
  if gid and writeConfig(gid, cfg) then S.cfgSave[gid] = nil end
  if S.cfgPending and S.gid then
    loadConfig()
    if not S.cfgPending then core.resolveRxSource() end
  end
end

core.loadConfig = loadConfig

-- ---------------------------------------------------------------- log io

-- S.baselineGrp is a pure function of the log: the group of the latest
-- "revert" or "accept" event, 0 if there's never been one. Re-derived
-- after anything that changes S.events (load, undo, erase, seed purge)
-- rather than persisted as its own value -- one source of truth, and it
-- can't drift from the log it describes.
local function deriveBaselineGrp()
  local g = 0
  for i = 1, #S.events do
    local e = S.events[i]
    if (e.type == "revert" or e.type == "accept") and e.grp > g then g = e.grp end
  end
  S.baselineGrp = g
end

-- A loaded launch is the smallest table that holds it: four fields, so Lua
-- gives it a 4-slot hash instead of 8. "u" is set only when the row's unit
-- is not "ft" and "seed" only on sample rows (readers take a missing u as
-- "ft", see core.unitOf, and a missing seed as false). A season of throws
-- was ~1 MB of these at 5000 rows; Lua RAM ran out on an X20 Pro 2026-12-01.
local function launchFromRow(r)
  local rec = { ts = tonumber(r[1]) or 0, h = tonumber(r[3]) or 0,
                grp = tonumber(r[5]) or 1, st = r[6] or "ok" }
  local u = r[4]
  if u == nil or u == "" then u = S.unit end
  if u ~= "ft" then rec.u = u end
  if r[7] == "1" then rec.seed = true end   -- sample data, see core.seedDemo
  return rec
end
function core.unitOf(rec) return rec.u or "ft" end

local function eventFromRow(r)
  return {
    ts   = tonumber(r[1]) or 0,
    type = r[3] or "change",
    grp  = tonumber(r[4]) or 1,
    -- Trailing columns, "setup"-type events only (2.0). Absent/blank
    -- on every pre-2.0 row and on manual "change"/"power" rows alike --
    -- tonumber(nil-or-"") is nil either way, so this reads back exactly
    -- as "no delta on this axis" with no special-casing needed. Five
    -- columns, not three -- Launch and Zoom camber/elev are tracked
    -- independently (see core.confirmPendingSetup), so one mark event
    -- can carry deltas for both modes plus rud all at once. Column 10,
    -- "revertToGrp", is "type"=="revert" rows only -- which mark's own
    -- group this row reverted back to (see core.finishRevert).
    launchCamber = tonumber(r[5]),
    launchElev   = tonumber(r[6]),
    rud          = tonumber(r[7]),
    zoomCamber   = tonumber(r[8]),
    zoomElev     = tonumber(r[9]),
    revertToGrp  = tonumber(r[10]),
  }
end

-- One CSV line of launches.csv / events.csv into list, if it belongs to
-- glider gid. Checked on the raw line before it is split: field 2 is the
-- gid, so ",<gid>," right after the timestamp.
local function logLine(list, make, gid, line)
  if ownLine(line, gid) then list[#list + 1] = make(splitLine(line)) end
end

local function finishLog(launches, events)
  S.launches, S.events = launches, events
  core.touch()
  S.sessionLaunches = 0
  S.sessionEvents   = 0
  deriveBaselineGrp()
end

-- Finishes a boot load still in progress, synchronously. Every function
-- that changes the log calls it first, so nothing is added to a half-loaded
-- log and then overwritten when the load ends. False when the log can't be
-- read right now: the caller must then leave everything as it is. Assigned in
-- "boot load".
local ensureLoaded

-- ---------------------------------------------------------------- grouping

-- Every event kind that opens a real current/previous-set boundary --
-- everything except "power". "setup" (auto-detected), "revert" and
-- "accept" count exactly like a manual "change" here, so the delta
-- badge's fallback-to-recent-window logic (core.stats) must not fire just
-- because the only boundary so far wasn't key-pressed.
local function isMark(e)
  local t = e.type
  return t == "change" or t == "setup" or t == "revert" or t == "accept"
end

-- Flagged records are excluded from every average, per S7.
local function valid(rec) return rec.st == "ok" end

-- ONE pass over the log, cached until the log changes: current group, per
-- group counts and valid heights, every valid height, lifetime best, and
-- whether any mark exists. Before this each of those was its own scan and
-- a main-screen paint ran a dozen of them; with a season of throws that
-- crossed Ethos's per-callback instruction budget ("Max instructions
-- count reached", a pilot's X20, 2026-10-13) and blanked the screen. The
-- key covers every edit the app makes; core.touch() is for the rest.
local function revKey()
  local nl, ne = #S.launches, #S.events
  local l, e = S.launches[nl], S.events[ne]
  return table.concat({ nl, ne, l and l.grp or 0, l and l.st or "", l and l.h or 0,
                        e and e.grp or 0, e and e.type or "", S.baselineGrp or 0, S.rev or 0 }, "/")
end
function core.touch() S.rev = (S.rev or 0) + 1 end
-- The log's revision key, for screen-side caches (Review Log rows).
function core.logKey() return revKey() end

local function index()
  local key = revKey()
  local I = S.index
  if I and I.key == key then return I end
  I = { key = key, cur = 1, nAll = {}, counts = {}, heights = {}, all = {}, best = nil, hasChange = false }
  for i = 1, #S.launches do
    local r = S.launches[i]
    if r.grp > I.cur then I.cur = r.grp end
    I.nAll[r.grp] = (I.nAll[r.grp] or 0) + 1
    if valid(r) then
      I.counts[r.grp] = (I.counts[r.grp] or 0) + 1
      local h = I.heights[r.grp]
      if not h then h = {}; I.heights[r.grp] = h end
      h[#h + 1] = r.h
      I.all[#I.all + 1] = r.h
      if not I.best or r.h > I.best then I.best = r.h end
    end
  end
  for i = 1, #S.events do
    local e = S.events[i]
    if e.grp > I.cur then I.cur = e.grp end
    if isMark(e) then I.hasChange = true end
  end
  S.index, S.statsCache = I, nil
  return I
end

function core.currentGroup() return index().cur end

local function countIn(grp) return index().nAll[grp] or 0 end

function core.lastEvent()
  if #S.events == 0 then return nil end
  return S.events[#S.events]
end

-- Armed is derived, never stored: the current group is empty and the boundary
-- that opened it was a change rather than a power cycle.
function core.isArmed()
  local cur = core.currentGroup()
  if countIn(cur) > 0 then return false end
  local e = core.lastEvent()
  return e ~= nil and e.type == "change" and e.grp == cur
end

function core.hasChange() return index().hasChange end

-- ---------------------------------------------------------------- statistics

local function mean(list)
  if #list == 0 then return nil end
  local sum = 0
  for i = 1, #list do sum = sum + list[i] end
  return sum / #list
end

-- Shared with the index: callers only read these lists.
local EMPTY = {}
local function heightsIn(grp) return index().heights[grp] or EMPTY end

-- Average height of one specific group, flagged records excluded --
-- exposed for Review Log's per-mark delta (this group's average vs the one
-- right before it), which needs an arbitrary group's figure, not just the
-- current/before pair core.stats already computes.
function core.groupAvg(grp)
  return mean(heightsIn(grp))
end

-- The most recent closed group that actually holds data. A group emptied by
-- undo is skipped rather than reported as an empty Before.
function core.beforeGroup()
  local I = index()
  for g = I.cur - 1, 1, -1 do
    if (I.counts[g] or 0) > 0 then return g end
  end
  return nil
end

-- The set COMPARE's top row averages: the last set with throws BEFORE the
-- first mark since baseline -- i.e. how the glider flew before any of the
-- changes still being compared against were made. With exactly one mark
-- since baseline this is the same set core.beforeGroup returns (hence the
-- "Previous set" label in that case); with two or more it reaches back
-- past all of them, which is the whole point of the "Original baseline"
-- label. An earlier version only ever changed the LABEL and kept showing
-- the previous set's figure underneath it regardless -- fixed 2026-09-10
-- while building accept-as-baseline, which would otherwise have been a
-- numeric no-op. nil when there's no mark since baseline at all (callers
-- fall back to the previous-set / recent-window comparison as before).
function core.baselineGroup()
  local firstMark
  for i = 1, #S.events do
    local e = S.events[i]
    if isMark(e) and e.grp > (S.baselineGrp or 0) then
      if not firstMark or e.grp < firstMark then firstMark = e.grp end
    end
  end
  if not firstMark then return nil end
  local c = index().counts
  for g = firstMark - 1, 1, -1 do
    if (c[g] or 0) > 0 then return g end
  end
  return nil
end

local function tail(list, n)
  local out = {}
  local from = #list - n + 1
  if from < 1 then from = 1 end
  for i = from, #list do out[#out + 1] = list[i] end
  return out
end

local function validHeights() return index().all end

-- Everything the views need, computed in one place so the widget and the tool
-- can never disagree about a figure. Cached with the index: a paint asks
-- for this several times and the answer only changes when the log does.
local statsUncached
function core.stats(barCount)
  local I = index()
  local key = tostring(barCount or 12) .. "/" .. tostring(S.cfg.window or 20) .. "/" .. tostring(S.unit)
  local c = S.statsCache
  if c and c.key == key and c.index == I then return c.st end
  local st = statsUncached(barCount)
  S.statsCache = { key = key, index = I, st = st }
  return st
end

statsUncached = function(barCount)
  local cur = core.currentGroup()
  local bg  = core.beforeGroup()
  local after  = heightsIn(cur)
  local before = bg and heightsIn(bg) or {}
  local all    = validHeights()

  local marksSinceBaseline = 0
  for i = 1, #S.events do
    local e = S.events[i]
    if isMark(e) and e.grp > (S.baselineGrp or 0) then
      marksSinceBaseline = marksSinceBaseline + 1
    end
  end
  local blg = core.baselineGroup()
  local baseline = blg and heightsIn(blg) or nil

  local st = {
    unit      = S.unit,
    armed     = core.isArmed(),
    hasChange = core.hasChange(),
    group     = cur,
    -- COMPARE panel label rule (2.0): exactly one mark since baseline ->
    -- "Previous set" is accurate (it IS the one set right before this
    -- one); two or more -> "Original baseline", since the comparison is
    -- however many marks back to the actual baseline, not to "the set
    -- right before this one." screen.lua reads this to pick the label.
    marksSinceBaseline = marksSinceBaseline,
    -- Always the TRUE current/previous set, never overwritten below. The
    -- "SET n . n=" panel reads these, so they must reflect every throw
    -- actually in the set regardless of what the delta comparison ends up
    -- using.
    afterN    = #after,
    beforeN   = #before,
    afterAvg  = mean(after),
    beforeAvg = mean(before),
    allN      = #all,
    allAvg    = mean(all),
    last      = S.launches[#S.launches],
    fallback  = false,
  }

  st.best = index().best

  -- Best within the current (open) set, for the "avg .. best .." context
  -- line under the hero number -- distinct from the lifetime best above.
  st.afterBest = nil
  for i = 1, #after do
    if not st.afterBest or after[i] > st.afterBest then st.afterBest = after[i] end
  end

  local wn = S.cfg.window or 20
  st.windowAvg    = mean(tail(all, wn))
  st.windowN      = math.min(wn, #all)
  st.windowTarget = wn        -- the configured size, for the "Last 20" label

  -- The comparison figures (delta badge + COMPARE panel's "prev" row) are
  -- kept separate from afterN/beforeN above on purpose. With no change ever
  -- recorded there's no real previous set to compare against, so this
  -- substitutes a recent-vs-previous window split -- but overwriting
  -- afterN/beforeN directly (as this used to) made the "SET n . n=" panel
  -- show only the window size instead of the true throw count: 5 real
  -- throws in Set 1 would show as "n=2" because the fallback window only
  -- fit 2 a side, and the badge could never clear n>=3 no matter how many
  -- throws actually landed. cmp* keeps the substitution scoped to just the
  -- comparison.
  st.cmpAfterN, st.cmpAfterAvg   = st.afterN, st.afterAvg
  st.cmpBeforeN, st.cmpBeforeAvg = st.beforeN, st.beforeAvg

  -- With no change ever recorded there is nothing to compare, so fall back to
  -- recent-vs-previous over the same span the bar strip is showing. The span
  -- also has to shrink to half the available throws, or a fresh log would show
  -- nothing at all until it held twice the bar count.
  if not st.hasChange then
    local n = barCount or 12
    local half = math.floor(#all / 2)
    if half < n then n = half end
    if #all >= 2 and n >= 1 then
      local recent = tail(all, n)
      local prevEnd = #all - #recent
      local prev = {}
      local from = prevEnd - n + 1
      if from < 1 then from = 1 end
      for i = from, prevEnd do prev[#prev + 1] = all[i] end
      st.cmpAfterAvg, st.cmpAfterN   = mean(recent), #recent
      st.cmpBeforeAvg, st.cmpBeforeN = mean(prev), #prev
      st.fallback = true
    end
  end

  if st.cmpAfterAvg and st.cmpBeforeAvg then
    st.delta = st.cmpAfterAvg - st.cmpBeforeAvg
    st.confident = (st.cmpAfterN >= 3 and st.cmpBeforeN >= 3)
  end

  -- COMPARE's top row: the genuine baseline set when there is one (see
  -- core.baselineGroup), otherwise whatever the comparison above settled
  -- on -- identical to cmpBeforeAvg with exactly one mark since baseline,
  -- and with none at all. The delta badge deliberately keeps using
  -- cmpBeforeAvg ("vs previous set") either way, matching the mockup.
  if baseline and #baseline > 0 then
    st.baselineAvg, st.baselineN = mean(baseline), #baseline
  else
    st.baselineAvg, st.baselineN = st.cmpBeforeAvg, st.cmpBeforeN
  end

  return st
end

-- Bars for the strip, newest last, tagged with how they should be coloured.
function core.strip(n)
  local cur = core.currentGroup()
  local bg  = core.beforeGroup()
  local out = {}
  local from = #S.launches - n + 1
  if from < 1 then from = 1 end
  for i = from, #S.launches do
    local r = S.launches[i]
    local band = "old"
    if r.grp == cur then band = "after"
    elseif bg and r.grp == bg then band = "before" end
    out[#out + 1] = { h = r.h, st = r.st, band = band, grp = r.grp }
  end
  return out
end

-- Boundaries falling inside the visible strip, as bar-gap indices.
function core.stripBoundaries(bars)
  local marks = {}
  for i = 2, #bars do
    if bars[i].grp ~= bars[i - 1].grp then
      local kind = "change"
      for j = 1, #S.events do
        if S.events[j].grp == bars[i].grp then kind = S.events[j].type end
      end
      marks[#marks + 1] = { at = i, kind = kind }
    end
  end
  return marks
end

-- ---------------------------------------------------------------- status

-- Dwell is measured against os.time, not os.clock: os.clock reports CPU time
-- consumed by the script, which advances far slower than real time, so a
-- message timed with it would linger long past its usefulness.
function core.setStatus(text)
  S.status = text
  S.statusAt = os.time()
end

-- The log is there but can't be read: an empty screen must not claim "no throws".
function core.logUnread() return S.readFail ~= nil and S.readFail.what == "throws" end

-- Second value true: a fault, to be drawn in the warning colour.
function core.status()
  if S.status and os.time() - (S.statusAt or 0) > STATUS_SEC then S.status = nil end
  if S.status then return S.status end
  -- one slow read is not worth a warning: it says "loading" for the first 2 s
  local rf = S.readFail
  if rf and os.time() - rf.since >= 2 then
    local n = #S.held
    return "can't read saved " .. rf.what .. " - retrying"
      .. (n > 0 and string.format(" (%d throw%s waiting)", n, n == 1 and "" or "s") or ""), true
  end
  return S.load and "loading throw log" or nil
end

-- ---------------------------------------------------------------- haptic

-- Degrade to silence where there is no vibration motor rather than erroring.
local function haptic(pattern)
  if system.playHaptic then pcall(system.playHaptic, pattern) end
end

core.haptic = haptic

-- ---------------------------------------------------------------- writes

local function trim()
  if #S.launches <= LOG_CAP then return end
  local drop = #S.launches - LOG_CAP
  local lines = linesToEdit("launches")
  if not lines then return end              -- the next throw tries again
  local gid = core.activeGid()
  local kept, seen = {}, 0
  for i = 1, #lines do
    if ownLine(lines[i], gid) then seen = seen + 1 end
    if seen > drop or not ownLine(lines[i], gid) then kept[#kept + 1] = lines[i] end
  end
  if not saveLines("launches", kept) then return end
  for _ = 1, drop do table.remove(S.launches, 1) end
end

-- Takes the active glider's rows out of both log files: all of them, or only
-- the sample throws. Both are read before either is written, so a file that
-- can't be read changes nothing. Returns true, or false and "read" / "write".
local function dropGliderRows(samplesOnly)
  local gid = S.gid or ""
  local la, why = linesToEdit("launches")
  if not la then return false, why end
  local ev, why2 = linesToEdit("events")
  if not ev then return false, why2 end
  local keptL, keptE, real = {}, {}, false
  for i = 1, #la do
    local own = ownLine(la[i], gid)
    if own and samplesOnly and string.sub(la[i], -2) ~= ",1" then own, real = false, true end
    if not own then keptL[#keptL + 1] = la[i] end
  end
  for i = 1, #ev do                         -- real throws keep their marks
    if real or not ownLine(ev[i], gid) then keptE[#keptE + 1] = ev[i] end
  end
  if saveBoth(keptL, keptE) then return true end
  return false, "write"
end

-- If the only data on file is the seed sample (see core.seedDemo), the
-- first genuine capture wipes it before doing anything else, so a 50ft
-- demo throw can never end up averaged in with a real flight. False when the
-- files couldn't be read or written: the throw then waits (see holdThrow).
local function purgeSeedIfPresent()
  local hasSeed = false
  for i = 1, #S.launches do
    if S.launches[i].seed then hasSeed = true break end
  end
  if not hasSeed then return true end
  if not dropGliderRows(true) then return false end
  S.launches, S.events = {}, {}
  S.sessionLaunches, S.sessionEvents = 0, 0
  deriveBaselineGrp()
  core.setStatus("sample data cleared - tracking real throws")
  return true
end

-- A throw flown while the log can't be read is kept here, with its own time,
-- and recorded by pollHeld once it can: writing it blind would put it in the
-- wrong set, or under no glider at all. Lost only if the radio is switched off
-- first. The model id keeps it with the plane that flew it.
local function holdThrow(height, unit, ts)
  S.held[#S.held + 1] = { h = height, u = unit, ts = ts, modelId = S.modelId }
  S.heldRetryAt = os.time() + 1
  diag("held", string.format("h=%s waiting=%d", tostring(height), #S.held))
  return "held"
end

local function pollHeld()
  if #S.held == 0 or S.load or os.time() < (S.heldRetryAt or 0) then return end
  local other = {}
  while #S.held > 0 do                      -- one at a time: an error costs none of them
    local t = S.held[1]
    if t.modelId == S.modelId then
      local n = #S.held
      local st = core.recordLaunch(t.h, t.u, t.ts)
      table.remove(S.held, 1)
      if #S.held == n then break end        -- held again (at the end): try later
      diag("throw", string.format("h=%d %s was held, %s", t.h, t.u, tostring(st)))
    else
      other[#other + 1] = table.remove(S.held, 1)
    end
  end
  for i = 1, #other do S.held[#S.held + 1] = other[i] end
end

-- THE INJECTION SEAM. The real capture path calls this and only this.
function core.recordLaunch(height, unit, ts)
  if not height then return nil end
  height = math.floor(height + 0.5)
  ts = ts or os.time()
  unit = unit or S.unit
  if height > 0 and not (ensureLoaded() and purgeSeedIfPresent()) then
    return holdThrow(height, unit, ts)
  end
  -- too low for the default minimum, but this plane's own may be lower
  if height > 0 and S.cfgPending and height < (S.cfg.floor or 25) then
    return holdThrow(height, unit, ts)
  end

  -- A peak of zero (or less) is never a throw, whatever the floor: with
  -- the floor at 0 for yard testing, bench presses of the launch button
  -- (which resets the sensor to 0) were being logged as 0 ft throws
  -- (2026-09-12 field log).
  if height <= 0 or height < (S.cfg.floor or 25) then
    -- Discarded, armed state intact -- but not silently any more (2026-09-09):
    -- a throw genuinely clearing the floor was hard to tell apart from
    -- one that didn't while debugging a separate capture issue, since
    -- neither one said anything on screen. A quick status line costs
    -- nothing and makes "did that count?" answerable at a glance.
    core.setStatus(string.format("%d %s - below floor, not recorded", height, unit))
    return "low"
  end

  -- No ceiling/ "high" flag on new throws any more -- removed at the pilot's
  -- request (S.cfg.ceiling no longer exists). A "high" status can still show
  -- up on log/strip rows written by an older version of the app before this
  -- removal; draw.lua and screen.lua still render that legacy status
  -- correctly rather than silently reinterpreting old data.
  local st = "ok"

  -- A throw that clears the floor is, per the pilot's spec, exactly the
  -- moment a pending auto-detected setup change gets confirmed into a
  -- real mark -- BEFORE grp is read below, so this throw becomes the new
  -- group's first throw (no separate "armed and waiting" gap the way a
  -- manual MARK leaves one). A discarded "low" throw above never reaches
  -- here, so it can't spuriously confirm a change that hasn't really been
  -- test-flown yet.
  core.confirmPendingSetup()

  local grp = core.currentGroup()
  S.seq = S.seq + 1
  local rec = { ts = ts, h = height, u = unit, grp = grp, st = st, seq = S.seq,
                seed = false }
  S.launches[#S.launches + 1] = rec
  S.sessionLaunches = S.sessionLaunches + 1
  S.launchJustRecorded = true

  appendRow("launches", { tostring(ts), core.activeGid(), tostring(height),
                          unit, tostring(grp), st, "" })
  trim()
  return st
end

-- Pre-loads a set of sample throws so the UI has something to show before
-- the first real flight -- split across two sets with a marker between
-- them (2026-09, pilot's request), so the demo actually exercises the
-- current/previous-set comparison and the strip captions, instead of one
-- flat, uncomparable blob of bars. Not counted toward this session (so
-- UNDO can't pick a seed row apart one at a time -- Erase or a real throw
-- are the only ways out), and refuses to run over an existing real log
-- rather than silently discarding it. The marker event needs no seed flag
-- of its own -- purgeSeedIfPresent already wipes every event for this
-- glider the moment any seeded launch is found, which is safe here since
-- a fresh/all-seed log can't have a real event to lose yet.
function core.seedDemo(n, minHeight, maxHeight)
  if not ensureLoaded() then return refuse("read") end
  if #S.launches > 0 then
    core.setStatus("erase real data first")
    return false
  end
  n = n or 10
  minHeight = minHeight or 60
  maxHeight = maxHeight or 95
  local gid = S.gid
  local base = os.time()
  local firstN = math.max(1, math.floor(n / 2))

  for i = 1, n do
    if i == firstN + 1 then
      S.seq = S.seq + 1
      local markTs = base - (n - i)
      S.events[#S.events + 1] = { ts = markTs, type = "change", grp = 2, seq = S.seq }
      appendRow("events", { tostring(markTs), gid, "change", "2" })
    end

    local grp = (i <= firstN) and 1 or 2
    S.seq = S.seq + 1
    local ts = base - (n - i)
    local height = math.random(minHeight, maxHeight)
    S.launches[#S.launches + 1] = {
      ts = ts, h = height, u = S.unit, grp = grp, st = "ok",
      seed = true, seq = S.seq,
    }
    appendRow("launches", { tostring(ts), gid, tostring(height), S.unit,
                            tostring(grp), "ok", "1" })
  end
  core.setStatus(string.format("seeded %d sample throws from %d-%d %s",
    n, minHeight, maxHeight, S.unit))
  return true
end

-- extra (optional) carries either a "setup" mark's trim/VAR deltas --
-- {launchCamber=, launchElev=, rud=, zoomCamber=, zoomElev=}, any of which
-- may be nil (that axis untouched); five separate fields, not three, since
-- Launch and Zoom camber/elev are tracked independently (see
-- core.confirmPendingSetup) -- or a "revert" row's {revertToGrp=}, which
-- mark's own group this reverted back to (see core.finishRevert). Every
-- other kind ("change", "power") passes no extra, so those rows' trailing
-- columns just come out blank, same as every pre-2.0 row already on disk.
-- Returns nil, with nothing added, when the log can't be read right now.
local function addEvent(kind, extra)
  if not ensureLoaded() then return nil end
  local grp = core.currentGroup() + 1
  local ts = os.time()
  S.seq = S.seq + 1
  local e = { ts = ts, type = kind, grp = grp, seq = S.seq }
  if extra then
    e.launchCamber = extra.launchCamber
    e.launchElev   = extra.launchElev
    e.rud          = extra.rud
    e.zoomCamber   = extra.zoomCamber
    e.zoomElev     = extra.zoomElev
    e.revertToGrp  = extra.revertToGrp
  end
  S.events[#S.events + 1] = e
  S.sessionEvents = S.sessionEvents + 1
  appendRow("events", { tostring(ts), core.activeGid(), kind, tostring(grp),
    (extra and extra.launchCamber) and tostring(extra.launchCamber) or "",
    (extra and extra.launchElev)   and tostring(extra.launchElev)   or "",
    (extra and extra.rud)          and tostring(extra.rud)          or "",
    (extra and extra.zoomCamber)   and tostring(extra.zoomCamber)   or "",
    (extra and extra.zoomElev)     and tostring(extra.zoomElev)     or "",
    (extra and extra.revertToGrp)  and tostring(extra.revertToGrp)  or "" })
  return e
end

-- ---------------------------------------------------------------- change

-- One entry point for the key and the switch, so behaviour cannot depend on
-- how CHANGE was triggered.
function core.change()
  if not ensureLoaded() then return refuse("read") end
  if core.isArmed() then
    -- Second press while armed cancels: a change with no throws under it
    -- carries no information, so nothing is lost.
    local e = S.events[#S.events]
    local lines, why = linesToEdit("events")
    if not lines then return refuse(why) end
    for i = #lines, 1, -1 do
      if ownLine(lines[i], core.activeGid()) and tonumber(splitLine(lines[i])[4]) == e.grp then
        table.remove(lines, i)
        break
      end
    end
    if not saveLines("events", lines) then return refuse("write") end
    table.remove(S.events)
    if S.sessionEvents > 0 then S.sessionEvents = S.sessionEvents - 1 end
    haptic(". .")
    core.setStatus("change cancelled")
    return "cancelled"
  end

  addEvent("change")
  haptic(60)
  core.setStatus("change recorded")
  return "armed"
end

-- ---------------------------------------------------------------- undo

-- Most recent event of any kind, limited to this power-on session. Covers
-- "setup" (auto-detected) marks as well as manual "change" ones as of 2.0 --
-- Review Log surfaces both kinds the same way, so a pilot who fat-fingers a
-- setup change into an accidental early confirmation needs to be able to
-- remove it too, not just a manual MARK.
function core.undoTarget()
  local lastL = S.launches[#S.launches]
  local lastE = S.events[#S.events]
  local haveL = S.sessionLaunches > 0 and lastL
  local haveE = S.sessionEvents > 0 and lastE
    and (lastE.type == "change" or lastE.type == "setup" or lastE.type == "accept")

  if haveL and haveE then
    -- Ordered by append sequence, not timestamp: os.time() has one-second
    -- resolution, so a throw and a CHANGE in the same second would tie and
    -- undo would remove the wrong one.
    if (lastL.seq or 0) >= (lastE.seq or 0) then
      return { kind = "launch", rec = lastL }
    end
    return { kind = "change", rec = lastE }
  elseif haveL then
    return { kind = "launch", rec = lastL }
  elseif haveE then
    return { kind = "change", rec = lastE }
  end
  return nil
end

-- The files are read and written first and memory follows only when that
-- worked. Until 2.1.5 it was the other way round, and a launches.csv that
-- could not be read at that moment was written back empty: every throw of
-- every glider gone.
function core.undo()
  if not ensureLoaded() then return refuse("read") end
  local t = core.undoTarget()
  if not t then return false end
  local gid = core.activeGid()

  if t.kind == "launch" then
    local lines, why = linesToEdit("launches")
    if not lines then return refuse(why) end
    -- this very throw, not just the glider's last row
    local head = string.format("%d,%s,%d,", t.rec.ts, gid, t.rec.h)
    for i = #lines, 1, -1 do
      if string.sub(lines[i], 1, #head) == head then
        table.remove(lines, i)
        if not saveLines("launches", lines) then return refuse("write") end
        break
      end
    end
    table.remove(S.launches)
    S.sessionLaunches = S.sessionLaunches - 1
    core.touch()
    core.setStatus("throw removed")
  else
    local g = t.rec.grp
    local la, why = linesToEdit("launches")
    if not la then return refuse(why) end
    local ev, why2 = linesToEdit("events")
    if not ev then return refuse(why2) end
    for i = #ev, 1, -1 do
      if ownLine(ev[i], gid) and tonumber(splitLine(ev[i])[4]) == g then
        table.remove(ev, i)
        break
      end
    end
    -- Merging adjacent groups requires renumbering everything above.
    local function renumber(lines, field, from)
      local moved = false
      for i = 1, #lines do
        if ownLine(lines[i], gid) then
          local r = splitLine(lines[i])
          local rg = tonumber(r[field]) or 1
          if rg >= from then
            r[field] = tostring(rg - 1)
            lines[i], moved = table.concat(r, ","), true
          end
        end
      end
      return moved
    end
    renumber(ev, 4, g + 1)
    local ok
    if renumber(la, 5, g) then ok = saveBoth(la, ev) else ok = saveLines("events", ev) end
    if not ok then return refuse("write") end

    table.remove(S.events)
    S.sessionEvents = S.sessionEvents - 1
    for i = 1, #S.launches do
      if S.launches[i].grp >= g then S.launches[i].grp = S.launches[i].grp - 1 end
    end
    for i = 1, #S.events do
      if S.events[i].grp > g then S.events[i].grp = S.events[i].grp - 1 end
    end
    core.touch()
    deriveBaselineGrp()
    core.setStatus("change removed")
  end
  return true
end

-- ---------------------------------------------------------------- erase

function core.counts()
  local changes = 0
  for i = 1, #S.events do
    if S.events[i].type == "change" then changes = changes + 1 end
  end
  return #S.launches, changes
end

-- Filtered delete, not a file deletion: every other glider's history survives,
-- and the gliders.csv row stays so name, id and settings persist.
function core.erase()
  if not ensureLoaded() then return refuse("read") end
  local ok, why = dropGliderRows()
  if not ok then return refuse(why) end
  S.launches, S.events = {}, {}
  S.sessionLaunches, S.sessionEvents = 0, 0
  deriveBaselineGrp()
  if system.playHaptic then pcall(system.playHaptic, 200) end
  core.setStatus("data erased")
end

-- ---------------------------------------------------------------- capture

local function srcValue(src, opts)
  if not src then return nil end
  local ok, v
  if opts then
    ok, v = pcall(function() return src:value(opts) end)
  else
    ok, v = pcall(function() return src:value() end)
  end
  if ok then return v end
  return nil
end

local function srcAge(src)
  if not src then return -1 end
  local ok, v = pcall(function() return src:age() end)
  if ok and type(v) == "number" then return v end
  return -1
end

function core.telemetryLive()
  local limit = S.cfg.stale
  if limit == nil then limit = 2 end
  if limit <= 0 then return true end      -- gate switched off (CFG), see defaults()
  local age = srcAge(S.altSrc)
  return age >= 0 and age < limit * 1000
end

-- The on-screen "no telemetry" warning, debounced: true only once the
-- feed has been stale for TELEM_WARN_SEC continuously. realCapture keeps
-- using the strict per-read telemetryLive() above for the record gate --
-- that's where strictness matters. This one only decides what the
-- bottom line of Main shows, and a feed hovering right at the 2 s edge
-- (pilot, 2026-09-10, simulator) made that line flicker between the set
-- captions and the warning every frame. Same os.time-based dwell idea as
-- core.status.
-- Receiver battery for the Main-screen corner readout. value is nil when
-- the sensor is missing OR its reading is older than the stale limit
-- (same rule as the altitude gate; limit 0 = never stale) -- a frozen
-- last value would be exactly the wrong thing to reassure a pilot with.
-- low mirrors the template's RXBAT_LOW logic switch (> 0 = active).
function core.rxBatt()
  local out = { value = nil, unit = "V", low = false, present = S.rxBattSrc ~= nil }
  if not S.rxBattSrc then return out end
  local limit = S.cfg.stale
  if limit == nil then limit = 2 end
  local age = srcAge(S.rxBattSrc)
  local fresh = (limit <= 0) or (age >= 0 and age < limit * 1000)
  local v = srcValue(S.rxBattSrc)
  if fresh and type(v) == "number" then out.value = v end
  local ok, u = pcall(function() return S.rxBattSrc:stringUnit() end)
  if ok and type(u) == "string" and u ~= "" then out.unit = u end
  if S.rxLowSrc then
    local l = srcValue(S.rxLowSrc)
    out.low = type(l) == "number" and l > 0
  end
  return out
end

local TELEM_WARN_SEC = 3
-- True while the altitude sensor's age reads -1 inside the post-launch
-- reset grace: the feed isn't gone, the template just reset the sensor.
local function inResetGrace()
  return S.lastLaunchAt ~= nil
     and os.time() - S.lastLaunchAt <= RESET_GRACE_SEC
     and srcAge(S.altSrc) < 0
end

function core.telemetryWarning()
  if core.telemetryLive() or inResetGrace() then
    S.staleSince = nil
    return false
  end
  S.staleSince = S.staleSince or os.time()
  return os.time() - S.staleSince >= TELEM_WARN_SEC
end

-- What the warning line should say: "none" = the sensor has never
-- received anything (no link to the plane -- go check the receiver),
-- "stale" = it had data and stopped. Pilot's field report 2026-09-15:
-- "stale telemetry" read like a hiccup when the radio had never linked.
function core.telemetryState()
  if core.telemetryLive() then return "ok" end
  if srcAge(S.altSrc) < 0 then return "none" end
  return "stale"
end

-- ---------------------------------------------------------------- setup marks (2.0)

-- Two DIFFERENT things share the word "baseline" here, and confusing them
-- was a real bug (found by the pilot, 2026-09-09): the TRIM/VAR values
-- below (baseCamber/baseElev/baseRud) are what a new setup change gets
-- DETECTED against, and the pilot's own spec is explicit that these
-- reset fresh every power-on ("the settings as they stood when the
-- transmitter powered on"). S.baselineGrp is a completely different
-- thing -- how far back the COMPARE panel's label counts marks (see
-- core.stats' marksSinceBaseline) -- and must NOT reset on every boot:
-- a mark made two power-cycles ago is still exactly one mark ago for
-- that purpose. So this function only ever touches the trim/VAR values;
-- S.baselineGrp is derived from the log (see deriveBaselineGrp) and only
-- moves forward when an "accept" (core.acceptBaseline) or a completed
-- revert (core.finishRevert) logs its event. Getting this right matters:
-- the first version of
-- this function bumped baselineGrp here too, which meant a single reboot
-- made a real, still-relevant mark stop counting -- exactly the "shows
-- Original baseline for what's really just one mark" bug.
-- Seconds after a (re)baseline before the rudder-offset baseline is
-- actually read. Same settling window identityStillCurrent documents for
-- model.id(): right after power-on, sources can briefly read unsettled
-- values. Pilot-reported 2026-09-10: after a restart with V_RudOffset
-- genuinely sitting at +5, the app showed a phantom "+5 pending" -- an
-- eager init-time read had captured 0 as the baseline. Camber/elev never
-- hit this because their baselines are captured lazily on the first
-- Launch visit; this gives rud an equivalent delay (core.wakeup does the
-- deferred read).
local RUD_SETTLE_SEC = 2

function core.captureSetupBaseline()
  S.baseCamberByFM = {}
  S.baseElevByFM   = {}
  -- rud is readable any time (a Variable, not a trim -- see the state
  -- table comment), so it doesn't wait for a flight mode -- but it does
  -- wait for the radio to settle, see RUD_SETTLE_SEC above.
  S.baseRud = nil
  S.rudBaselineAt = os.time() + RUD_SETTLE_SEC
  S.pendingByFM = {}
  S.pendingRud  = nil
end

function core.currentFlightMode()
  local v = srcValue(S.fmSrc)
  if type(v) ~= "number" then return nil end
  return v
end

function core.hasPendingSetup()
  return S.pendingByFM[FM_LAUNCH] ~= nil or S.pendingByFM[FM_ZOOM] ~= nil or S.pendingRud ~= nil
end

-- Confirmed drift THIS SESSION: every "setup" mark's deltas since the
-- last power-on, summed per axis, plus how many such marks there were.
-- This is what the CHANGES screen shows under/behind any pending delta.
-- Pilot's call, 2026-09-10, after two rounds: pending-only read "+0
-- everywhere" right after a confirmed change, and "since the COMPARE
-- baseline" (the first replacement) surprised them by still showing
-- yesterday's drift after a reload -- the power-on baseline is the
-- reference the pilot actually thinks in, and it's the same reference
-- the pending (blue) part already uses. Session boundary = the latest
-- "power" event (core.init logs one whenever there's history); with no
-- power event on record every mark is this session's. Pending,
-- unconfirmed deltas are deliberately NOT included -- callers stack
-- those on top so the two stay visually distinct. The COMPARE baseline
-- (S.baselineGrp, ACCEPT/revert) is a separate question and untouched.
function core.driftThisSession()
  -- Since the latest power-on, accept OR revert -- after either of the
  -- last two the setup is the baseline again (see core.sessionBaselineGrp).
  local since = core.sessionBaselineGrp()
  local d = { launchCamber = 0, launchElev = 0, rud = 0, zoomCamber = 0, zoomElev = 0 }
  local n = 0
  for i = 1, #S.events do
    local e = S.events[i]
    if e.type == "setup" and e.grp > since then
      n = n + 1
      for k in pairs(d) do
        if e[k] then d[k] = d[k] + e[k] end
      end
    end
  end
  return d, n
end

-- Reads and clears the "a change just became pending" edge in one step, so
-- two callers can never both see it true. screen.lua calls this from its
-- own paint(); nothing else should touch S.setupJustDetected directly.
function core.consumeSetupJustDetected()
  local v = S.setupJustDetected
  S.setupJustDetected = false
  return v
end

-- Same read-and-clear shape for "a throw was just recorded" -- screen.lua
-- uses it to return to Main after any throw (pilot's call 2026-09-10).
function core.consumeLaunchRecorded()
  local v = S.launchJustRecorded
  S.launchJustRecorded = false
  return v
end

-- Called every wakeup. Camber/elev are watched per-FM: whichever mode is
-- CURRENTLY active gets its baseline captured lazily (the first tick it's
-- ever seen active after a reset) and its own delta computed -- the OTHER
-- mode's already-detected pending delta (if any) is left untouched, so
-- both can show as pending at once, matching the approved Setup Change
-- Detected mockup's two independent Launch/Zoom cards. rud is only
-- watched while in Launch specifically (it only ever takes effect there
-- -- see the Mixers sheet), even though it could technically be READ from
-- any mode. Outside Launch/Zoom entirely, this does nothing at all --
-- whatever's already pending just sits there, since the underlying trim/
-- VAR values don't revert just because flight mode changed.
function core.pollSetupChange()
  if not S.ready then return end
  local fm = core.currentFlightMode()
  if fm ~= FM_LAUNCH and fm ~= FM_ZOOM then return end

  local hadPending = core.hasPendingSetup()

  local camber = srcValue(S.camberSrc)
  local elev   = srcValue(S.elevSrc)

  if S.baseCamberByFM[fm] == nil then S.baseCamberByFM[fm] = camber end
  if S.baseElevByFM[fm]   == nil then S.baseElevByFM[fm]   = elev   end

  local baseCamber, baseElev = S.baseCamberByFM[fm], S.baseElevByFM[fm]
  local dCamber = (type(camber) == "number" and type(baseCamber) == "number" and camber - baseCamber ~= 0) and (camber - baseCamber) or nil
  local dElev   = (type(elev)   == "number" and type(baseElev)   == "number" and elev   - baseElev   ~= 0) and (elev   - baseElev)   or nil

  S.pendingByFM[fm] = (dCamber or dElev) and { camber = dCamber, elev = dElev } or nil

  if fm == FM_LAUNCH then
    local rud = srcValue(S.rudSrc)
    local dRud = (type(rud) == "number" and type(S.baseRud) == "number" and rud - S.baseRud ~= 0) and (rud - S.baseRud) or nil
    S.pendingRud = dRud
  end

  if core.hasPendingSetup() and not hadPending then
    S.setupJustDetected = true
  end
end

-- Called from core.recordLaunch, right before that throw is grouped --
-- see the call site for why this specific injection point makes the
-- confirming throw itself the new group's first throw, with no separate
-- "armed and waiting" gap the way a manual MARK has. Gathers whatever's
-- pending across BOTH flight modes plus rud into ONE mark event -- a
-- single confirming throw closes out everything detected so far, not just
-- whichever mode happened to be active at that exact moment. Re-baselines
-- every axis that had a pending delta to the value it was detected at, so
-- a further, unrelated drift after this throw is measured from here, not
-- from the pre-mark baseline. An axis with nothing pending keeps its
-- existing baseline untouched.
function core.confirmPendingSetup()
  if not core.hasPendingSetup() then return end
  local pLaunch = S.pendingByFM[FM_LAUNCH]
  local pZoom   = S.pendingByFM[FM_ZOOM]

  addEvent("setup", {
    launchCamber = pLaunch and pLaunch.camber,
    launchElev   = pLaunch and pLaunch.elev,
    rud          = S.pendingRud,
    zoomCamber   = pZoom and pZoom.camber,
    zoomElev     = pZoom and pZoom.elev,
  })
  diag("mark", string.format("Lcam=%s Lele=%s rud=%s Zcam=%s Zele=%s",
    tostring(pLaunch and pLaunch.camber), tostring(pLaunch and pLaunch.elev),
    tostring(S.pendingRud), tostring(pZoom and pZoom.camber), tostring(pZoom and pZoom.elev)))

  -- Re-baseline each confirmed axis to the value it was detected AT
  -- (baseline + delta), NOT a live trim read gated on being in that mode:
  -- the confirming throw always arrives after the model has already left
  -- Launch/Zoom (ALT_CALL only fires once it has -- see the template's
  -- own LSW24), so a mode-gated live read never ran, the old baseline
  -- stayed put, and the very next visit to that mode re-detected the same
  -- delta as a brand-new change -- a duplicate mark on every following
  -- throw. Caught by the execution harness 2026-09-10. Rud below never had
  -- this problem (a VAR, readable any time) and is unchanged.
  for _, fm in ipairs({ FM_LAUNCH, FM_ZOOM }) do
    local pend = S.pendingByFM[fm]
    if pend then
      if pend.camber and S.baseCamberByFM[fm] then
        S.baseCamberByFM[fm] = S.baseCamberByFM[fm] + pend.camber
      end
      if pend.elev and S.baseElevByFM[fm] then
        S.baseElevByFM[fm] = S.baseElevByFM[fm] + pend.elev
      end
      S.pendingByFM[fm] = nil
    end
  end
  if S.pendingRud then
    S.baseRud = srcValue(S.rudSrc) or S.baseRud
    S.pendingRud = nil
  end
  haptic(60)
end

-- "Accept current setup as baseline" (2026-09-10, the last item from the
-- original 2.0 spec): nothing about the trims/VAR changes -- this only
-- moves the COMPARE baseline forward to right now, so the marks made so
-- far stop counting as "changes still under evaluation" and the next
-- mark compares against THIS setup's flying, not the original one.
-- Logged as its own "accept" event: that's what persists it (see
-- deriveBaselineGrp), gives it a Review Log row, and opens a fresh set
-- boundary like every other mark so post-accept throws read as their own
-- set. Refuses while a setup change is still pending unconfirmed -- that
-- would quietly bless a change no throw has tested yet, exactly what the
-- throw-confirms rule exists to prevent -- and while a manual MARK is
-- armed with no throws under it, which would just orphan an empty set.
-- Returns true on success; the caller shows the status either way.
function core.acceptBaseline()
  if not ensureLoaded() then return refuse("read") end
  if core.hasPendingSetup() then
    core.setStatus("throw to confirm the pending change first")
    return false
  end
  if core.isArmed() then
    core.setStatus("cancel or fly the pending MARK first")
    return false
  end
  local e = addEvent("accept")
  S.baselineGrp = e.grp
  haptic(60)
  core.setStatus("current setup accepted as baseline")
  return true
end

-- ---------------------------------------------------------------- revert (2.0)

-- The "last known" value for a per-flight-mode trim axis, whether or not
-- that mode is the one currently active -- a trim's :value() only ever
-- reflects whichever mode is live right now (TrimProbe-confirmed scoping,
-- see project memory), so the OTHER mode's card on the Reverting screen has
-- to fall back to whatever was last captured for it (baseline + any still-
-- pending delta) rather than a fresh read. Equals a genuinely live read
-- whenever fm IS the active mode, since core.pollSetupChange keeps that
-- mode's baseline/pending current on every wakeup regardless of which
-- screen is showing.
function core.currentAxisValue(fm, axis)
  local base = (axis == "camber") and S.baseCamberByFM[fm] or S.baseElevByFM[fm]
  if base == nil then return nil end
  local pending = S.pendingByFM[fm]
  local pendingDelta = pending and pending[axis]
  return base + (pendingDelta or 0)
end

-- Rudder offset is the one axis this app can actually edit directly --
-- confirmed read-write via CurveVarProbe, unlike the two trims (read-only
-- from Lua, see the Write path section above). Exposed for the Setup
-- Change Detected screen's own rotary handling (2026-09-09, pilot's own
-- request: a manual CHANGES key plus in-app editing, rather than needing
-- the radio's separate VARs config page). This is a genuine live edit,
-- not a revert -- core.pollSetupChange picks up the resulting difference
-- from baseline on its own next poll exactly like an external edit would,
-- and it still needs a throw to confirm it into an official mark, same as
-- always. No baseline touched here -- letting the ordinary detection path
-- see the change is the whole point, not bypassing it.
function core.nudgeRud(delta)
  if not S.rudSrc then return end
  local cur = srcValue(S.rudSrc)
  if type(cur) ~= "number" then return end
  pcall(function() S.rudSrc:value(cur + delta) end)
end

-- What reverting to `mark` (a "setup" event) would mean for each axis, right
-- now: core.lua only ever stores each mark's own DELTA, never an absolute
-- snapshot, so the target has to be reconstructed as "current known value,
-- minus every later mark's delta for that same axis" -- which only needs
-- data already on hand (no historical baseline lookup), because a trim/VAR's
-- real value persists across power cycles even though S.baseCamberByFM
-- itself gets re-captured fresh every boot (see core.captureSetupBaseline).
-- Deliberately checks ALL FOUR camber/elev slots, not just the ones `mark`
-- itself touched -- if a LATER mark also changed an axis this one never
-- did, reverting to this point in history has to undo that later change
-- too, not just replay this mark's own recorded fields. An axis with no
-- net change since `mark` (sumAfter == 0) is omitted -- nothing to revert.
local function revertTargetsSince(sinceGrp, includePending)
  local specs = {
    { field = "launchCamber", fm = FM_LAUNCH, axis = "camber", label = "Camber" },
    { field = "launchElev",   fm = FM_LAUNCH, axis = "elev",   label = "Elevator" },
    { field = "zoomCamber",   fm = FM_ZOOM,   axis = "camber", label = "Camber" },
    { field = "zoomElev",     fm = FM_ZOOM,   axis = "elev",   label = "Elevator" },
  }
  local function differs(a, b) return math.floor(a + 0.5) ~= math.floor(b + 0.5) end
  local out = {}
  for i = 1, #specs do
    local s = specs[i]
    local sumAfter = 0
    for j = 1, #S.events do
      local e = S.events[j]
      if e.type == "setup" and e.grp > sinceGrp and e[s.field] then
        sumAfter = sumAfter + e[s.field]
      end
    end
    local current = core.currentAxisValue(s.fm, s.axis)
    if current ~= nil then
      local pend = S.pendingByFM[s.fm]
      local pd = (includePending and pend and pend[s.axis]) or 0
      local target = current - sumAfter - pd
      if differs(target, current) then
        out[#out + 1] = { fm = s.fm, axis = s.axis, label = s.label,
                           current = current, target = target }
      end
    end
  end

  -- Rudder offset has no per-FM split (a Variable, readable any time) and
  -- is writable, so its target isn't gated on a flight mode being visited.
  local rudSumAfter = 0
  for j = 1, #S.events do
    local e = S.events[j]
    if e.type == "setup" and e.grp > sinceGrp and e.rud then
      rudSumAfter = rudSumAfter + e.rud
    end
  end
  local current = srcValue(S.rudSrc)
  if current ~= nil then
    local pd = (includePending and S.pendingRud) or 0
    local target = current - rudSumAfter - pd
    if differs(target, current) then
      out[#out + 1] = { fm = FM_LAUNCH, axis = "rud", label = "Rudder offset",
                         current = current, target = target }
    end
  end
  return out
end

-- Revert to a specific confirmed mark: undo every LATER confirmed mark.
-- A still-pending delta is left alone -- it hasn't been confirmed into
-- anything yet, and the next throw will handle it either way.
function core.revertTargetsFor(mark)
  return revertTargetsSince(mark.grp, false)
end

-- The group the CHANGES screen measures "since baseline" from: the latest
-- power-on, accept or revert event (0 if none). Power-on because the
-- pilot thinks in "what did I change today"; accept/revert because after
-- either the setup IS the baseline again, whatever happened earlier in
-- the session. Both core.driftThisSession and revertTargetsToBaseline
-- key off this so the pills and REVERT can never disagree.
function core.sessionBaselineGrp()
  local g = 0
  for i = 1, #S.events do
    local e = S.events[i]
    local t = e.type
    if (t == "power" or t == "accept" or t == "revert") and e.grp > g then g = e.grp end
  end
  return g
end

-- Revert to baseline (the CHANGES screen's REVERT key, pilot's request
-- 2026-09-10): undo everything since sessionBaselineGrp -- confirmed marks
-- AND any still-pending delta, since the pilot's intent is "put it all
-- back", not "put back only what a throw has blessed".
function core.revertTargetsToBaseline()
  return revertTargetsSince(core.sessionBaselineGrp(), true)
end

-- Snapshots revertTargetsFor(mark) ONCE into S.revertTarget -- the fixed
-- reference the Reverting screen compares against -- and, for rudder
-- offset specifically, writes the target immediately (confirmed
-- read-write via CurveVarProbe; trims are not, see project memory), since
-- that's the one axis this app can actually finish on the pilot's behalf.
-- Re-baselines rud right away too, so core.pollSetupChange doesn't see its
-- own write as a brand-new pending change on the very next wakeup.
-- Idempotent -- calling this again (e.g. re-entering Revert Confirm for
-- the same mark after backing out) just recomputes and overwrites.
function core.beginRevert(mark)
  if not ensureLoaded() then return refuse("read") end
  local targets = mark.toBaseline and core.revertTargetsToBaseline() or core.revertTargetsFor(mark)
  local axes, rud = {}, nil
  for i = 1, #targets do
    local t = targets[i]
    if t.axis == "rud" then rud = t else axes[#axes + 1] = t end
  end
  S.revertTarget = { grp = mark.grp, ts = mark.ts, axes = axes, rud = rud,
                     toBaseline = mark.toBaseline or false }
  if rud then
    local ok = pcall(function() S.rudSrc:value(rud.target) end)
    if ok then S.baseRud = rud.target end
  end
  return true
end

-- Live per-axis current-vs-target, read fresh every call (unlike the fixed
-- targets themselves) so the Reverting screen can show real-time progress
-- as the pilot's own trim taps close the gap. Matching is compared as
-- whole numbers -- every value this feature deals with is already a
-- whole-number trim/VAR reading (see the mockup's own "+2"/"+4"-style
-- figures), so this avoids a false non-match from float noise.
function core.revertProgress()
  if not S.revertTarget then return nil end
  local function roundEq(a, b)
    return a ~= nil and b ~= nil and math.floor(a + 0.5) == math.floor(b + 0.5)
  end
  local out = { axes = {} }
  for i = 1, #S.revertTarget.axes do
    local a = S.revertTarget.axes[i]
    local current = core.currentAxisValue(a.fm, a.axis)
    out.axes[#out.axes + 1] = { fm = a.fm, axis = a.axis, label = a.label,
      current = current, target = a.target, matched = roundEq(current, a.target) }
  end
  if S.revertTarget.rud then
    local r = S.revertTarget.rud
    local current = srcValue(S.rudSrc)
    out.rud = { label = r.label, current = current, target = r.target,
                matched = roundEq(current, r.target) }
  end
  return out
end

-- True once every trim axis in the current revert reads its target --
-- screen.lua polls this to decide when to auto-close back to Main. Rud
-- isn't checked here: it was already written (and re-baselined) the
-- instant core.beginRevert ran, so it can only ever fail to match if the
-- write itself silently failed, in which case there is nothing further
-- for the pilot to physically do about it anyway.
function core.revertAllMatched()
  local p = core.revertProgress()
  if not p then return false end
  for i = 1, #p.axes do
    if not p.axes[i].matched then return false end
  end
  return true
end

-- Called once core.revertAllMatched() goes true. Logs a "revert" mark (a
-- real group boundary, same as any other mark -- pilot's own call,
-- 2026-09-09: post-revert throws should read as their own set, not get
-- lumped in with the throws taken under the since-corrected settings) and
-- moves S.baselineGrp forward to it, so COMPARE's "how many marks back"
-- label counts fresh from here (the dialog's own "this starts a new
-- baseline from here"). Also re-baselines every axis THIS revert actually
-- touched to its final (now-matching) value and clears any leftover
-- pending delta for just those flight modes -- otherwise the very next
-- throw would immediately re-confirm the same physical change a second
-- time as a brand-new "setup" mark. Deliberately scoped to only the FMs
-- this revert touched, not both unconditionally: an unrelated pending
-- change already sitting in the OTHER mode (nothing to do with this
-- revert) must survive, not get silently discarded here.
function core.finishRevert()
  if not S.revertTarget or not ensureLoaded() then return end
  local finals, touchedFMs = {}, {}
  for i = 1, #S.revertTarget.axes do
    local a = S.revertTarget.axes[i]
    finals[#finals + 1] = { fm = a.fm, axis = a.axis, value = core.currentAxisValue(a.fm, a.axis) }
    touchedFMs[a.fm] = true
  end

  local e = addEvent("revert", { revertToGrp = S.revertTarget.grp })
  S.baselineGrp = e.grp

  for i = 1, #finals do
    local f = finals[i]
    if f.value ~= nil then
      if f.axis == "camber" then S.baseCamberByFM[f.fm] = f.value
      else S.baseElevByFM[f.fm] = f.value end
    end
  end
  for fm in pairs(touchedFMs) do S.pendingByFM[fm] = nil end

  S.revertTarget = nil
  -- Discard any edge the revert's own trim-matching adjustments raised --
  -- see core.consumeSetupJustDetected's own comment; without this, backing
  -- out to Main right after a completed revert could immediately bounce
  -- straight into Setup Change Detected for what's actually already-
  -- resolved, stale state from mid-revert, not a genuine new change.
  core.consumeSetupJustDetected()
  haptic(60)
end

-- Launch height is the sensor's running peak (the template resets it on
-- the launch button via SF11 "Reset Telemetry: Altitude", so the value
-- belongs to the throw that just finished). Two independent triggers
-- read it, whichever comes first, one attempt per launch cycle:
--
--  "call" -- the ALT_CALL logic switch's rising edge. This was the ONLY
--            trigger through 2.0.1 and it is a 100 ms pulse (LSW24,
--            "dur=0.1s"): if Ethos doesn't run wakeup() inside that
--            window the throw is simply never seen -- no refusal, no
--            row, nothing. It fires at the exact moment the radio starts
--            synthesising the height callout, which is when a wakeup
--            stall is likeliest. 2026-09-12 field test: radio announced
--            "3 feet", diag.csv shows no edge at all, widget provably
--            alive (it logged the link loss 20 s later). Same signature
--            as the 2026-09-11 session on fresh 26.1.2 firmware.
--  "fm"   -- flight mode is STATE, not a pulse, and it's already polled
--            every wakeup. Launch mode = launch button held; Zoom follows
--            it (sticky until the elevator push). When the mode leaves
--            Launch/Zoom after a Launch visit, pollLaunchCycle schedules
--            a read CAPTURE_DELAY_SEC later, the template's own callout
--            delay. A wakeup gap can delay this path, never lose it.
--
-- Both go through captureThrow so the stale/floor gates and the diag
-- rows are identical; the row says which trigger won (via=call|fm).
local function captureThrow(via)
  local age = srcAge(S.altSrc)
  -- Sensor just reset by the launch button (see RESET_WAIT_SEC): give the
  -- first packet a moment instead of refusing outright. Once per cycle.
  if age < 0 and not S.captureWaited and S.lastLaunchAt
     and os.time() - S.lastLaunchAt <= RESET_GRACE_SEC then
    S.captureWaited = true
    S.captureVia    = via
    S.captureAt     = os.time() + RESET_WAIT_SEC
    diag("wait", string.format("age=-1 %ds after launch, waiting %ds via=%s",
      os.time() - S.lastLaunchAt, RESET_WAIT_SEC, via))
    return
  end
  S.captured = true
  local peak = srcValue(S.altSrc, { options = OPTION_SENSOR_MAX })
  local peakTxt = type(peak) == "number" and string.format("%.1f", peak) or "nil"

  if not core.telemetryLive() then
    if age < 0 then
      core.setStatus("no telemetry link - not recorded")
      diag("refused", string.format("nolink age=-1ms peak=%s via=%s", peakTxt, via))
    else
      core.setStatus("stale telemetry - not recorded")
      diag("refused", string.format("stale age=%dms limit=%ss peak=%s via=%s",
        age, tostring(S.cfg.stale), peakTxt, via))
    end
    return
  end

  if type(peak) ~= "number" then
    core.setStatus("no altitude reading")
    diag("refused", string.format("noalt age=%dms via=%s", age, via))
    return
  end
  local st = core.recordLaunch(peak, S.unit, os.time())
  if st == "held" then return end            -- holdThrow wrote its own row
  if st == "low" then
    diag("refused", string.format("low h=%s floor=%s age=%dms via=%s",
      peakTxt, tostring(S.cfg.floor), age, via))
  else
    diag("throw", string.format("h=%s %s grp=%d age=%dms via=%s",
      peakTxt, S.unit, core.currentGroup(), age, via))
  end
end

local function realCapture()
  local call = srcValue(S.callSrc)
  if type(call) ~= "number" then return end
  local rising = (S.prevCall <= 0 and call > 0)
  S.prevCall = call
  if not rising then return end
  if os.time() - S.bootAt < BOOT_CALL_IGNORE_SEC then
    diag("ignored", string.format("call %ds after boot", os.time() - S.bootAt))
    return
  end
  if S.captured then return end        -- fm path already took this cycle
  captureThrow("call")
end

-- Flight-mode side of capture, see captureThrow. Entering Launch starts a
-- fresh cycle (clears `captured`, so a second real throw is never masked
-- by the first). Leaving Launch/Zoom after a Launch visit arms the timer;
-- bouncing back into Launch/Zoom before it fires disarms it, and the
-- next exit re-arms -- so a mode flicker can't double-capture and can't
-- capture early. A Launch visit with no throw (bench press of the launch
-- button) still runs the cycle: SF11 has reset the altitude, so the peak
-- reads ~0 and it's refused as below floor -- the same "zero" the radio
-- itself calls out in that situation.
local function pollLaunchCycle()
  local fm = core.currentFlightMode()
  if fm == nil then return end
  local prev = S.prevFM
  S.prevFM = fm
  if prev == nil then return end          -- first reading: just establish state
  local inLZ  = (fm == FM_LAUNCH or fm == FM_ZOOM)
  local wasLZ = (prev == FM_LAUNCH or prev == FM_ZOOM)
  if fm == FM_LAUNCH and prev ~= FM_LAUNCH then
    S.launchSeen    = true
    S.captured      = false
    S.captureAt     = nil
    S.captureWaited = false
    S.captureVia    = nil
    S.lastLaunchAt  = os.time()
  elseif S.launchSeen and wasLZ and not inLZ then
    S.captureAt = os.time() + CAPTURE_DELAY_SEC
  elseif inLZ and S.captureAt then
    S.captureAt = nil
  end
end

local function pollScheduledCapture()
  if not S.captureAt or os.time() < S.captureAt then return end
  S.captureAt  = nil
  S.launchSeen = false
  local via = S.captureVia or "fm"
  S.captureVia = nil
  if not S.captured then captureThrow(via) end
end

-- Rising-edge detection shared by both assignable switches: level is ignored,
-- so a toggle left ON cannot re-trigger.
local function switchRose(src, prevKey)
  if not src then return false end
  local v = srcValue(src)
  if type(v) ~= "number" then return false end
  local prev = S[prevKey]
  S[prevKey] = v
  return prev <= 0 and v > 0
end

-- switchRose already requires a genuine low-to-high transition, so this only
-- has to stop a contact bouncing within the same second.
local function fireChange()
  if os.time() ~= S.lastChangeAt then
    S.lastChangeAt = os.time()
    S.undoArmed = false
    core.change()
  end
end

-- Destructive with no screen on this path, so it needs two activations.
-- Armed state rather than a stopwatch: os.clock measures CPU time, which
-- starts near zero and advances far slower than real time, so a timed
-- window would have treated the very first flick as a confirmation.
local function fireUndoFlick()
  if S.undoArmed then
    S.undoArmed = false
    if core.undoTarget() then core.undo() else core.setStatus("nothing to undo") end
  elseif core.undoTarget() then
    S.undoArmed = true
    core.setStatus("flick UNDO again to remove")
  else
    core.setStatus("nothing to undo")
  end
end

-- Pilot-assignable CHANGE/UNDO switches only -- these fire regardless of
-- which widget/screen currently has focus, by design (a dedicated switch
-- is a deliberate assignment, not a stray input). Hardware FS1-FS4 are
-- handled separately by core.pollFS below: at the pilot's explicit request
-- (2026-09) NONE of the four act until Throw Trainer's widget is actually
-- the visible, focused thing on screen -- see main.lua's widgetWakeup for
-- where that gate lives.
local function pollSwitches()
  local cs = S.cfg.changeSwitch
  if cs and switchRose(cs, "prevChange") then fireChange() end

  local us = S.cfg.undoSwitch
  if us and switchRose(us, "prevUndo") then fireUndoFlick() end
end

-- Hardware FS1-FS4, matching the on-screen key row 1:1 -- whatever that
-- row currently holds (all 4 slots filled as of 2.0). This only does the
-- edge-detection and reports which one (if any) rose this tick -- the
-- focus/visibility gate and the actual dispatch live in main.lua's
-- widgetWakeup, which is the layer that actually knows about screen.lua
-- and can check whether this widget instance is the one currently on
-- screen.
function core.pollFS()
  if switchRose(S.fs1, "prevFS1") then return 1 end
  if switchRose(S.fs2, "prevFS2") then return 2 end
  if switchRose(S.fs3, "prevFS3") then return 3 end
  if switchRose(S.fs4, "prevFS4") then return 4 end
  return nil
end

-- ---------------------------------------------------------------- lifecycle

-- Re-checked on every wakeup rather than trusted forever from the single
-- read at init. model.id() can apparently return a not-yet-settled value in
-- the first moment or two after power-on, before the RF module finishes
-- initializing -- previously that one bad read at create() time would
-- permanently bind the wrong (almost certainly empty) glider identity for
-- the rest of the session, so real throws already on disk under the correct
-- id would never show up until the next reboot got lucky. This also
-- incidentally covers a genuine model switch mid-session, which a
-- bind-once guard would otherwise never notice. The check itself is just a
-- string compare; the expensive part (re-reading gliders/launches/events)
-- only runs on an actual mismatch, which should be rare once settled.
local function identityStillCurrent()
  return modelIdString() == S.modelId
end

-- ---------------------------------------------------------------- boot load

-- Ethos caps the VM instructions of EVERY callback, create included. An
-- X20 Pro on 26.2.0 killed Nice Flight!'s create for parsing its whole log
-- there (2026-11-28); this core.init measured 80k with 440 throws. So
-- init (and an in-place model switch) only STARTS the log load and wakeup
-- runs it LOAD_SLICE lines at a time.
-- When it ends, a never-before-seen glider is seeded with demo data (the
-- same core.seedDemo as Config -> Data, purged by the first real throw)
-- and, after a power-up, a "power" event closes the open group.
local LOAD_SLICE = 60

-- Lua RAM in use once the log is in, one diag row per power-up: Ethos
-- killed Lua for "too much RAM" on an X20 Pro (2026-12-01) and nothing
-- recorded how close each app ran. Shared by every script, so the figure
-- includes the other widgets.
local function memRow()
  if S.memLogged then return end
  S.memLogged = true
  local ok, kb = pcall(collectgarbage, "count")
  if ok and type(kb) == "number" then
    diag("mem", string.format("lua=%dK launches=%d", math.floor(kb), #S.launches))
  end
end

-- A file that can't be read is tried again once a second for as long as it
-- takes (S.load stays set, throws wait in S.held). One that is missing where
-- there should be one is given MISSING_TRIES before "there is none" is believed.
local MISSING_TRIES = 5
local BLANK_TRIES   = 2             -- no data files at all: a fresh install, surely

local function resetLog()
  if S.load and S.load.close then S.load.close() end   -- a load restarted half way
  S.launches, S.events = {}, {}
  core.touch()
end

local function startLoad(fresh, boot, tries)
  resetLog()
  S.load = { stage = "launches", fresh = fresh, boot = boot, gid = core.activeGid() or "",
             launches = {}, events = {}, tries = tries or 0 }
end

-- Which glider is this, then its settings and its log. Returns what
-- bindIdentity found; nil = gliders.csv unreadable, bootLoadStep tries again.
local function identify(boot, tries)
  tries = tries or 0
  local who, why
  if not S.cardReady then
    if not S.dir then S.dir = resolveDir() end
    if S.dir and S.diagCount == nil then S.diagCount = countLines("diag") end
    S.cardReady = S.dir and recoverTmp() or tries >= MISSING_TRIES
    if S.cardReady then
      if S.dir then clearDirError() else S.ioError = NO_DIR_ERROR end
    end
  end
  if S.cardReady then
    who, why = bindIdentity(tries >= MISSING_TRIES)
    if why == "blank" and tries >= BLANK_TRIES then who, why = bindIdentity(true) end
  end
  if who then
    loadConfig()
    startLoad(who == "new", boot)
    core.resolveRxSource()          -- its name comes from the settings
    S.lastSources = sourcesSummary()
    return who
  end
  if tries == 0 then loadConfig() end   -- no glider yet: plain defaults
  resetLog()
  S.load = { stage = "identity", boot = boot, tries = tries + 1, retryAt = os.time() + 1 }
  if why ~= "blank" and why ~= "missing" then readFailed("throws", "gliders", why or "card") end
  return nil
end

-- One slice. False when there is nothing to do but wait for the next try.
local function bootLoadStep()
  local ld = S.load
  if ld.retryAt and os.time() < ld.retryAt then return false end
  ld.retryAt = nil
  if ld.stage == "identity" then return identify(ld.boot, ld.tries) ~= nil end
  if not ld.next and not flush(ld.stage) then ld.retryAt = os.time() + 1 return false end
  local budget = LOAD_SLICE
  while not ld.done and budget > 0 do
    if not ld.next then ld.next, ld.close, ld.failed = openLines(ld.stage) end
    local line = ld.next()
    if line then
      logLine((ld.stage == "launches") and ld.launches or ld.events,
              (ld.stage == "launches") and launchFromRow or eventFromRow, ld.gid, line)
      budget = budget - 1
    else
      -- Never a part of a log, and never none in place of one: that would
      -- number new throws into the wrong set.
      local why = ld.failed()
      if why == "missing" and (ld.fresh or ld.tries >= MISSING_TRIES) then why = false end
      if why then
        if why ~= "missing" then readFailed("throws", ld.stage, why) end
        startLoad(ld.fresh, ld.boot, ld.tries + 1)
        S.load.retryAt = os.time() + 1
        return false
      end
      if ld.stage == "launches" then
        ld.stage, ld.next = "events", nil
      else
        ld.done = true
        finishLog(ld.launches, ld.events)
        readWorked("throws")
        if ld.fresh then
          S.load = nil; core.seedDemo(); S.load = ld        -- seedDemo must not wait on this load
        end
        return true
      end
    end
  end
  if not ld.done then return true end
  -- Both files are in. Two more wakeups, because each step walks the whole
  -- log once (core.index, ~45 instructions a throw): the power-up event
  -- (isArmed builds the index), then the index that event changed, so no
  -- paint has to build it.
  if not ld.powered then
    ld.powered = true
    -- A power cycle closes the open group without arming CHANGE.
    if ld.boot and #S.launches > 0 and not core.isArmed() then
      S.load = nil; addEvent("power"); S.load = ld        -- addEvent must not wait on this load
    end
  else
    S.load = nil
    core.currentGroup()
    memRow()
  end
  return true
end

function core.loading() return S.load ~= nil end
ensureLoaded = function()
  while S.load do
    if not bootLoadStep() then return false end
  end
  return true
end

function core.init()
  if S.ready then return end
  S.bootAt = os.time()
  S.cardReady = false
  resolveSources()
  -- No file is touched here (create is capped): the first wakeup finds the
  -- folder, the glider and its settings, later ones load the log in slices
  -- (see "boot load"). The power-cycle event that closes the open group is
  -- added when the load finishes.
  S.modelId, S.gid = modelIdString(), nil
  loadConfig()                    -- defaults, no glider yet
  resetLog()
  S.load = { stage = "identity", boot = true, tries = 0 }
  -- Fresh trim/VAR baseline every boot, per the pilot's own spec -- see
  -- core.captureSetupBaseline's comment for why this does NOT also touch
  -- S.baselineGrp (the COMPARE label's mark count, which must survive a
  -- reboot untouched).
  core.captureSetupBaseline()
  S.ready = true
  -- The boot row is written from wakeup, BOOT_ROW_DELAY_SEC after init,
  -- and retried until it lands (see pollBootRow) -- not here, where 3 of
  -- the first ~10 real boots lost it (see diag's comment).
  S.bootRowAt   = os.time() + BOOT_ROW_DELAY_SEC
  S.bootRowTries = 0
  S.lastSources = sourcesSummary()
  -- One follow-up row if anything is still missing well after boot, so a
  -- source that never arrives shows up without flooding a row per wakeup.
  S.sourcesCheckAt = os.time() + 15
end

local function pollBootRow()
  if not S.bootRowAt or os.time() < S.bootRowAt then return end
  local ok = diag("boot", "v" .. core.VERSION .. " " .. sourcesSummary()
    .. string.format(" stale=%s floor=%s", tostring(S.cfg.stale), tostring(S.cfg.floor))
    .. (S.recovered and " recovered=" .. S.recovered or ""))
  S.bootRowTries = (S.bootRowTries or 0) + 1
  if ok or S.bootRowTries >= BOOT_ROW_MAX_TRIES then
    S.bootRowAt = nil
  else
    S.bootRowAt = os.time() + 1     -- try again next second
  end
end

function core.wakeup()
  if not S.ready then
    -- init() failed at create() time (or hasn't been attempted yet).
    -- Retrying here rather than staying permanently bailed-out means a
    -- transient boot-time failure gets another chance every wakeup instead
    -- of silently disabling the whole widget for the rest of the session.
    local ok, err = pcall(core.init)
    if not ok then
      core.setStatus("init error: " .. tostring(err))
      -- S.dir may already be resolved (it's the first thing init does),
      -- in which case this is recordable; if not, diag just returns false.
      pcall(diag, "init_error", tostring(err):gsub(",", ";"))
    end
    return
  end
  if not identityStillCurrent() then
    -- In-place model switch on the radio (no restart): rebind the glider
    -- and swap its data, settings and RX source. Logged like a boot so a
    -- field session's diag.csv shows which plane the widget was on and
    -- what it resolved -- field-verified 2026-09-15 that settings and RX
    -- source do follow the switch (harness "in-place model switch").
    local who = identify(false)
    core.captureSetupBaseline()
    -- The template's logic switches re-initialise on a model switch and
    -- fire the same ALT_CALL pulse they fire ~3 s after boot (seen twice
    -- in the 2026-09-15 log, refused only because telemetry happened to
    -- be down). With the plane already on it would read the previous
    -- flight's peak as a throw on the newly selected plane -- so the
    -- boot ignore window restarts here, and any half-finished launch
    -- cycle from the other model is dropped.
    S.bootAt = os.time()
    S.prevFM, S.launchSeen, S.captured, S.captureAt = nil, false, false, nil
    S.captureWaited, S.captureVia, S.lastLaunchAt = false, nil, nil
    diag("model", string.format("%s %s%s %s stale=%s floor=%s",
      S.name or "?", S.modelId or "?", who == "new" and " (new)" or (not who and " (unread)" or ""),
      sourcesSummary(), tostring(S.cfg.stale), tostring(S.cfg.floor)))
  end

  -- Defensive re-resolution for EVERY source resolveSources() sets, not
  -- just the four 2.0 ones -- mirrors identityStillCurrent's own
  -- established reasoning just above (model.id() can return a
  -- not-yet-settled value in the first moment or two after power-on): a
  -- source that failed to resolve at core.init() time never got a second
  -- chance before this fix, since resolveSources() used to only ever run
  -- once. Confirmed as a real bug 2026-09-09, twice over: first for
  -- rudder offset specifically (resolved via a bare getVar name lookup,
  -- while camber/elev resolve via CATEGORY_TRIM + member index -- a
  -- different code path that happened to work), then -- after the first
  -- fix only widened this to the four 2.0 sources -- for altSrc/callSrc
  -- too: an entire test session's real throws silently never got
  -- captured at all (every row in Review Log turned out to be original
  -- seed data, not a single real capture since boot), consistent with
  -- ALT_CALL (S.callSrc) having failed that same one-shot resolution and
  -- realCapture's own `if type(call) ~= "number" then return end` guard
  -- silently discarding every throw for the rest of the session as a
  -- result. Widened to cover every 1.4.0 AND 2.0 source resolveSources()
  -- touches, not just the newest ones -- the failure mode isn't specific
  -- to any one source, so the fix shouldn't be either. Cheap once
  -- everything's actually resolved (eight already-true boolean checks),
  -- and backfills rud's OWN baseline the moment it newly resolves rather
  -- than a full captureSetupBaseline() call, which would also wipe out
  -- any OTHER axis's already-legitimate pending delta. Camber/elev need
  -- no equivalent backfill even if THEY were the ones that failed to
  -- resolve -- their baselines are captured lazily inside
  -- core.pollSetupChange itself the next time that flight mode is
  -- visited, not eagerly the way rud's is. altSrc/callSrc/launchSrc need
  -- no backfill of any kind -- realCapture just starts working the very
  -- next tick once they're no longer nil.
  if not S.rxBattSrc and os.time() >= (S.rxRetryAt or 0) then
    core.resolveRxSource()
  end
  if not (S.camberSrc and S.elevSrc and S.rudSrc and S.fmSrc
          and S.altSrc and S.callSrc and S.launchSrc
          and S.fs1 and S.fs2 and S.fs3 and S.fs4) then
    resolveSources()
    local now = sourcesSummary()
    if now ~= S.lastSources then
      diag("sources", now)
      S.lastSources = now
    end
  end
  pollBootRow()
  if S.sourcesCheckAt and os.time() >= S.sourcesCheckAt then
    S.sourcesCheckAt = nil
    local now = sourcesSummary()
    if now:find("MISSING", 1, true) then diag("sources", "still " .. now) end
  end

  -- Altitude feed health, edge-logged: one row when it has been stale for
  -- TELEM_WARN_SEC (same dwell as the on-screen warning), one when it
  -- comes back with how long it was gone. With the stale gate off
  -- (cfg.stale = 0) telemetryLive is always true and nothing is logged.
  if S.altSrc then
    if core.telemetryLive() or inResetGrace() then
      if S.telemLostLogged then
        diag("telem_back", string.format("after=%ds", os.time() - S.telemStaleAt))
        S.telemLostLogged = false
      end
      S.telemStaleAt = nil
    else
      S.telemStaleAt = S.telemStaleAt or os.time()
      if not S.telemLostLogged and os.time() - S.telemStaleAt >= TELEM_WARN_SEC then
        diag("telem_lost", string.format("age=%dms", srcAge(S.altSrc)))
        S.telemLostLogged = true
      end
    end
  end

  -- Deferred rudder-offset baseline (see RUD_SETTLE_SEC): read once the
  -- settling window after the last captureSetupBaseline has passed. Also
  -- naturally covers a rudSrc that only resolved on a retry above -- it
  -- just gets read whenever it first exists after the window.
  if S.baseRud == nil and S.rudSrc and os.time() >= (S.rudBaselineAt or 0) then
    S.baseRud = srcValue(S.rudSrc)
    diag("rud_base", "v=" .. tostring(S.baseRud))
  end

  -- the log loads a slice per wakeup after boot or a model switch. Every
  -- poller below keeps running meanwhile (skipping them lost Nice Flight!'s
  -- flight-mode history); anything that would change the log (a capture, a
  -- setup mark, a key) finishes the load first via ensureLoaded.
  if S.load then bootLoadStep() end
  pollUnsaved()
  pollConfig()
  pollHeld()

  pollLaunchCycle()
  realCapture()
  pollScheduledCapture()
  pollSwitches()
  core.pollSetupChange()
end

return core
