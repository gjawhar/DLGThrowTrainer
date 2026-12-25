-- Throw Trainer mode, screens: the main readout, the log,
-- the soft-key row and the key handling. Loaded by host.lua
-- only while this mode is in use. A copy of ThrowTrn/screen.lua: CFG is on FS4
-- (as in Nice Flight! mode) and Review Log's rows are built a few at a time.
--
--   keys    -- the soft-key row, one key per physical FS switch.
--   dialogs -- Erase uses a real dialog via screen.confirmErase, reached from
--              the settings form, not from this key row directly.

local core, draw, config = ...
local screen = {}

local MAIN, LOG, CONFIG = 1, 4, 5

-- Always 4, matching FS1-FS4 -- independent of how many real keys V.keys
-- actually holds (all 4 slots filled as of 2.0). See paintMain's key row
-- for how a slot beyond #V.keys renders.
local KEY_SLOTS = 4

-- Touch support (X20RS and other touch-capable radios): tap a key directly
-- instead of rotating focus onto it first. Same heuristic already confirmed
-- working in the DLGPoker project -- system.getVersion().board, excluding
-- "X14" specifically, since there is no confirmed "has touchscreen" field
-- to check directly. Computed once, not every frame -- the board is not
-- going to change mid-session.
local touchCapable = nil
local function isTouchCapable()
  if touchCapable ~= nil then return touchCapable end
  local ok, v = pcall(system.getVersion)
  local board = (ok and v and v.board) or ""
  touchCapable = not string.find(tostring(board), "X14")
  return touchCapable
end

-- Ethos delivers a tap as two event() calls -- TOUCH_START then TOUCH_END,
-- category EVT_TOUCH -- plus TOUCH_MOVE/TOUCH_LONG for drags and holds
-- (confirmed with the Dial In probe on 26.1.2: 1 / 16640 / 16641 / 16642 /
-- 16643). Fallback literals cover firmware that predates the named globals.
local EVT_TOUCH_CAT = rawget(_G, "EVT_TOUCH") or 1
local TOUCH_END_VAL = rawget(_G, "TOUCH_END") or 16641

-- A caller that threads category through gets an exact answer; one that
-- doesn't falls back to the old "touch radio with real coordinates" guess.
local function isTouchEvent(category, x, y)
  if category ~= nil then return category == EVT_TOUCH_CAT end
  return isTouchCapable() and x ~= nil and y ~= nil and x > 0 and y > 0
end

-- Safe button first, so the default action is never destructive. Doesn't
-- depend on any per-instance state, so it's exposed at module level and
-- usable directly from main.lua's widgetConfigure (the widget's settings
-- page), not just from inside a screen.new() instance's own CONFIG key.
local function confirmErase()
  if core.logUnread() then core.erase() return end   -- refuses, and says why
  local nL, nC = core.counts()
  form.openDialog({
    title = "Erase all data",
    message = string.format(
      "Delete %d throws and %d change markers for %s? This cannot be undone.",
      nL, nC, core.S.name),
    width = 500,
    buttons = {
      { label = "Keep data", action = function() return true end },
      { label = "Erase",     action = function() core.erase() lcd.invalidate() return true end },
    },
  })
end

screen.confirmErase = confirmErase

-- ---------------------------------------------------------------- instance

-- Each host gets its own view state, so scrolling the log in the widget does
-- not move the cursor in another instance.
function screen.new(opts)
  local V = {
    screen  = MAIN,
    focus   = 1,
    logTop  = 1,
    logSel  = 1,
    -- Two-step arm/confirm for Review Log's "remove" action (same proven
    -- pattern as the old hardware-UNDO flick, see core.lua's fireUndoFlick)
    -- -- only ever true while the row currently selected is the actual
    -- core.undoTarget(); moving the cursor or leaving Review Log disarms it.
    logRemoveArmed = false,
    inForm  = false,
    keys    = opts.keys,
    dialogs = opts.dialogs,
    -- Hit-test rectangles for the current key row, rebuilt every paint --
    -- keyed by the SAME index activate() already uses for rotary+enter, so
    -- a tap and a rotary-select land on exactly the same action.
    keyRects = {},
  }

  local self = { V = V }

  -- ------------------------------------------------------------ dialogs

  -- confirmUndo() (the UNDO key's own double-press/dialog confirmation)
  -- was removed here 2026-09-09 along with the UNDO key itself. Its job
  -- was two things: canceling a still-pending mark (core.change()'s own
  -- toggle already covers that, no key needed) and removing the last
  -- throw or confirmed mark outright (core.undo()/core.undoTarget(),
  -- both still intact in core.lua) -- that second part now lives in
  -- Review Log instead, see activateLogRow below (select the most recent
  -- row, press ENTER twice), using Review Log's own row-selection state
  -- rather than a bare V.undoArmed flag.

  self.confirmErase = confirmErase

  -- ------------------------------------------------------------ main page

  -- Throw Trainer is only offered at two sizes, both chosen at the pilot's
  -- request (2026-09) so the numbers stay legible and the strip has room to
  -- be read at a glance -- anything smaller falls back to draw.widget's
  -- plain "needs Full or Half" message.
  --   full -- the rich, interactive layout: key row, LAST LAUNCH + COMPARE
  --           panels, then the strip.
  --   half -- a wide-but-shorter slot (the "super wide" one full-width
  --           half-height placements make). Deliberately passive-only, by
  --           the pilot's explicit request: no keys, no settings, no
  --           marking a change -- just the bar strip, each bar labeled
  --           with its own value, filling essentially the whole slot.
  -- Width, not the tier label alone, is what actually distinguishes "half"
  -- from a narrow-but-tallish cell that happens to clear the same height --
  -- a half-width column is not what this shape means.
  local function layoutKind(w, h)
    local m = draw.metrics(w, h)
    if m.tier == "A" and h >= 12 * m.th then return "full" end
    -- The real bottom-half X14 slot measured out to ~6.5x th -- 7x
    -- rejected it outright (confirmed on-device, 2026-09).
    if w >= 20 * m.th and h >= 6 * m.th then return "half" end
    return nil
  end

  -- Whether this instance currently accepts input at all. Half is passive
  -- history only (see layoutKind above) -- no keys, nothing to focus -- so
  -- only Full reports true here. main.lua's widgetEvent/widgetWakeup use
  -- this to decide whether rotary, tap, or hardware FS should reach this
  -- instance at all.
  local function fits(w, h)
    return layoutKind(w, h) == "full"
  end

  self.fits = fits

  -- "On screen right now": paint only runs for the page being displayed, so a
  -- recent paint means the pilot can see the widget. FS1-FS4 are gated on
  -- THIS, not on focus (pilot's decision 2026-09-17, both apps: "I want the FS
  -- keys to work whenever the page is active"). Ethos drops a widget's focus
  -- on every RTN press -- even one the widget handled -- and after ten idle
  -- seconds (measured in the simulator with Nice Flight!), so focus-gated
  -- keys kept going dead; "back is inaccessible" (2026-09-10) was the same
  -- thing. A hidden page still ignores the switches, which was the original
  -- worry behind the focus gate.
  function self.visible() return V.lastPaint ~= nil and os.time() - V.lastPaint <= 2 end

  -- Soft-key identifiers stay the same internally (activate() switches on
  -- them, and switch-assignment mirrors the CHANGE key) -- only the printed
  -- label changed, so relabelling is purely cosmetic and touches nothing
  -- else.
  -- UNDO removed 2.0 -- pressing MARK again while a mark is still pending
  -- already cancels it (core.change()'s existing toggle), which covers
  -- what pilots actually used UNDO for day to day. "Undo my last throw /
  -- confirmed mark" (the other thing the old UNDO key did) moves into
  -- Review Log -- select the most recent row there and remove it --
  -- rather than staying a dedicated top-row key, per the pilot's own
  -- call (2026-09-09). LOG is relabeled REVIEW LOG to match; the key
  -- identifier stays "LOG" internally, only the printed label changed.
  -- (Throw Trainer's CHANGES key is gone here, Gihad 2026-12-25: a setup change
  -- is sensed, marked by the next throw and turns the earlier bars grey, but
  -- putting it back is the pilot's own business. FS3 is empty.)
  local KEY_LABEL = { CHANGE = "MARK", LOG = "REVIEW LOG", CONFIG = "CFG" }

  -- Shared by both layouts -- whatever's worth saying (an error, a stale-
  -- telemetry warning) matters the same regardless of which one is showing.
  local function drawStatus(pad, sy, w, p)
    local status, fault = core.status()
    lcd.font(FONT_S)
    if status then
      lcd.color(fault and p.bad or p.armed)
      draw.textAt(pad, sy, status, w - pad * 2)
    elseif core.telemetryWarning() then
      lcd.color(p.bad)
      draw.textAt(pad, sy, core.telemetryState() == "none" and "no telemetry link" or "stale telemetry", w - pad * 2)
    elseif core.hasPendingSetup() then
      lcd.color(p.armed)
      draw.textAt(pad, sy, "Setup change sensed - your next throw marks it", w - pad * 2)
    end
  end

  -- The FS-aligned key row (pilot, 2026-09-10: "align the top buttons into
  -- quarters like everywhere else and align them to FS buttons"). Always
  -- exactly KEY_SLOTS columns; items[i] = { label=, style="normal"|
  -- "armed"|"disabled", focused=bool } or nil for an empty slot.
  --
  -- On a widget the row is only live once it has focus, so it's dimmed
  -- until then. The focused key gets a solid fill rather than a thin
  -- border -- a thin-vs-thick distinction was too subtle to track while
  -- turning the wheel; a disabled-but-focused key keeps the outline and
  -- just thickens it. Each key carries its physical tag ("FS1".."FS4")
  -- in its left edge, same idea as DLGPoker's "FS1 MIN" -- FONT_XS is
  -- pcall-guarded with FONT_S as fallback, like the FONT_L uses
  -- elsewhere. Returns the tap rects (only while live, on touch radios)
  -- and the row height.
  local function drawKeyRow(w, m, p, live, items)
    local line = m.th + 4
    local keyRowH = line + m.pad * 2
    local kw = math.floor(w / KEY_SLOTS)
    local rects = {}
    for i = 1, KEY_SLOTS do
      local kx = (i - 1) * kw
      local it = items[i]
      lcd.font(FONT_S)
      if it then
        local bx, by, bw2, bh2 = kx + 2, 0, kw - 4, keyRowH - m.pad
        local focused  = live and it.focused
        local armed    = it.style == "armed"
        local disabled = it.style == "disabled"
        local labelColor
        if not live or disabled then
          lcd.color(p.line)
          lcd.drawRectangle(bx, by, bw2, bh2, focused and 2 or 1)
          labelColor = p.line
        elseif focused then
          lcd.color(armed and p.armed or p.text)
          lcd.drawFilledRectangle(bx, by, bw2, bh2)
          labelColor = p.bg
        else
          lcd.color(armed and p.armed or p.line)
          lcd.drawRectangle(bx, by, bw2, bh2, 1)
          labelColor = armed and p.armed or p.dim
        end

        if not pcall(lcd.font, FONT_XS) then pcall(lcd.font, FONT_S) end
        lcd.color((focused and not disabled) and p.bg or p.line)
        draw.textAt(bx + 4, by + 2, "FS" .. i)
        lcd.font(FONT_S)

        lcd.color(labelColor)
        local tw = lcd.getTextSize(it.label)
        draw.textAt(kx + math.floor((kw - tw) / 2), m.pad, it.label, kw - 6)

        -- Tap targets only exist once the row is actually live, matching
        -- the visual affordance -- a dimmed, unfocused key can't be woken
        -- up by a stray tap any more than it could by a stray rotary press.
        if live and isTouchCapable() then
          rects[i] = { x = kx, y = 0, w = kw, h = keyRowH }
        end
      end
    end
    return rects, keyRowH
  end

  local function paintMain(w, h)
    local kind = layoutKind(w, h)
    if not kind then
      draw.widget(w, h)
      return
    end

    local m = draw.metrics(w, h)
    local p = draw.palette()
    local st = core.stats(m.bars)
    local pad = m.pad * 2
    local line = m.th + 4

    draw.clear(w, h, p)
    lcd.font(FONT_S)

    if kind == "half" then
      -- Pure passive history, filling the entire slot: no key row, no
      -- title bar, no hero number, no delta, and (2026-09) no "current
      -- set"/"previous set" captions either -- this size is read-only by
      -- design, so labelling which bars belong to which set implies a
      -- kind of analysis this view isn't meant to offer. Marking a change
      -- happens on the Full layout; this is just the bars, each one
      -- labeled with its own value.
      local stripH = h - pad * 2
      if stripH < m.th * 2 then stripH = m.th * 2 end
      local status, fault = core.status()
      local top = pad
      if fault then                         -- a line above the bars, or in the middle when there are none
        lcd.font(FONT_S)
        lcd.color(p.bad)
        draw.textAt(pad, core.logUnread() and pad + math.floor(stripH / 2) - m.th or pad, status, w - pad * 2)
        top = pad + m.th
      end
      draw.strip(pad, top, w - pad * 2, stripH - (top - pad), core.strip(m.bars), m, p)
      return
    end

    -- Key row first, pinned to the very top of the canvas. Physical
    -- FS1-FS4 sit ABOVE the screen on the X14 (same layout the DLGPoker
    -- project uses), so the on-screen labels sit as close to those buttons
    -- as the canvas allows -- directly under them -- rather than at the
    -- bottom, which used to force a top-to-bottom mental jump on every
    -- press. All 4 slots hold a real key as of 2.0 (MARK/REVIEW LOG/CFG/
    -- CHANGES, UNDO removed); see drawKeyRow for the rendering rules.
    local live = true       -- FS keys work whenever this page is showing, see self.visible
    local items = {}
    for i = 1, KEY_SLOTS do
      local id = V.keys[i]
      if id then
        local armedKey = (id == "CHANGE" and st.armed)
        items[i] = { label = armedKey and "CANCEL" or (KEY_LABEL[id] or id),
                     style = armedKey and "armed" or "normal",
                     focused = V.focus == i }
      end
    end
    local keyRowH
    V.keyRects, keyRowH = drawKeyRow(w, m, p, live, items)

    -- No title bar (model name + unit) any more -- removed 2026-09-10 at
    -- the pilot's request to give the strip the row back: the unit already
    -- sits next to the hero number and on every log row, and the model
    -- name is on the radio's own screen. Content starts right under the
    -- key row; the strip below absorbs the freed height.
    local y = keyRowH + pad

    local colW   = math.floor(w * 0.46)
    local rightX = math.floor(w * 0.52)
    local colTop = y

    -- Left column: the throw that just happened, and how it compares.
    lcd.color(p.dim)
    draw.textAt(pad, y, "LAST LAUNCH", colW)
    y = y + line
    local _, heroH = draw.hero(pad, y, st.last and st.last.h, st.unit, p.text, FONT_XL, FONT_M)
    -- heroH is FONT_XL's height, not m.th (which is measured from FONT_S) --
    -- using m.th here was the bug behind the badge overlapping the number.
    y = y + heroH + 10

    local suffix
    if st.armed then suffix = nil
    else suffix = "vs previous set" end
    local _, bh = draw.deltaBadge(pad, y, st, suffix, colW, p)
    y = y + bh + m.pad

    lcd.font(FONT_S)
    lcd.color(p.dim)
    -- No set number and no throw count here -- the strip right below shows
    -- exactly these throws as bars, so a count would just repeat what's
    -- already countable on screen.
    if st.afterN > 0 then
      draw.textAt(pad, y, "CURRENT SET", colW)
      y = y + line
      draw.textAt(pad, y, string.format("avg %s  best %s",
        draw.fmt1(st.afterAvg), draw.fmt(st.afterBest)), colW)
    else
      draw.textAt(pad, y, core.logUnread() and "CURRENT SET" or "CURRENT SET . no throws yet", colW)
    end

    -- Right column: how this set stacks up against everything else on
    -- record, cheapest comparison first.
    local ry = colTop
    lcd.color(p.dim)
    draw.textAt(rightX, ry, "COMPARE", w - rightX - pad)
    -- Receiver battery, top-right corner, on the COMPARE header line
    -- (its right half is otherwise empty -- the values start on the rows
    -- below). Small on purpose: it's a glance check between throws, not a
    -- readout. Red = the template's own RXBAT_LOW says so; "--" = sensor
    -- missing or stale, never a frozen old number (see core.rxBatt).
    local rx = core.rxBatt()
    local rxTxt = rx.value and string.format("RX %.2f%s", rx.value, rx.unit) or "RX --"
    lcd.font(FONT_S)
    lcd.color(rx.low and p.bad or (rx.value and p.text or p.dim))
    local rxW = lcd.getTextSize(rxTxt)
    draw.textAt(w - pad - rxW, ry, rxTxt)
    lcd.color(p.dim)
    ry = ry + line + 2

    -- "Last N" keeps its number -- that's a configured window size, not a
    -- throw count, and it's not visible anywhere else on screen. Lifetime
    -- and this row drop theirs: this row's throws are exactly the
    -- "previous set"/"current set" bars in the strip below (countable
    -- there), and Lifetime's count is churn that doesn't change what to
    -- do next.
    --
    -- Label rule (2.0, confirmed with the pilot): exactly one mark since
    -- baseline -> "Previous set" is accurate, it IS the one set right
    -- before this one. Two or more (including the st.fallback case, no
    -- mark yet at all) -> "Original baseline", since the comparison is
    -- however many marks back to the real baseline, not to "the set right
    -- before this one" -- calling that "previous" would be misleading
    -- once there's more than one mark to contend with.
    local baselineLabel = (st.marksSinceBaseline == 1) and "Previous set" or "Original baseline"
    local rows = {
      -- st.baselineAvg, not cmpBeforeAvg: the figure now genuinely reaches
      -- back to the baseline set (see core.baselineGroup), not just the
      -- label. The delta badge above keeps "vs previous set" on purpose.
      { label = baselineLabel,
        value = draw.fmt1(st.baselineAvg), color = p.text },
      { label = string.format("Last %d", st.windowTarget or 20),
        value = draw.fmt1(st.windowAvg), color = p.text },
      { label = "Lifetime",
        value = draw.fmt1(st.allAvg), color = p.text },
      { label = "Best ever",
        value = draw.fmt(st.best), color = p.accent },
    }
    local labelW = math.floor((w - rightX - pad) * 0.62)
    for i = 1, #rows do
      lcd.font(FONT_S)
      lcd.color(p.dim)
      draw.textAt(rightX, ry, rows[i].label, labelW)
      lcd.font(FONT_M)
      lcd.color(rows[i].color)
      local vw = lcd.getTextSize(rows[i].value)
      draw.textAt(w - pad - vw, ry - 2, rows[i].value)
      ry = ry + line
    end

    -- The strip fills whatever's left below the two panels, down to the
    -- true bottom edge -- "align to the bottom," per the pilot (2026-09-09).
    -- A fixed status-line reservation used to sit here (before that, a
    -- 30%-of-h cap) -- both left a permanent dead gap at the bottom
    -- whenever nothing was actually being said, which is most of the
    -- time. Captions and the status line now share ONE line instead,
    -- mutually exclusive -- a real status (an error, a warning) always
    -- wins that line over the decorative current/previous-set captions,
    -- rather than the two needing separate reserved space.
    --
    -- Top clearance bumped from pad*2 to pad*3: the tallest bar's own
    -- value label sits almost exactly at `top` (see draw.strip), so pad*2
    -- was leaving it close enough to "avg .. best .." above to read as
    -- overlapping, not just close.
    local top = math.max(y, ry) + m.pad * 3
    local avail = h - top - pad
    local status = core.status()
    local hasStatus = status ~= nil or core.telemetryWarning() or core.hasPendingSetup()
    local wantCaption = (not hasStatus) and avail > (m.th * 3)
    local capH = (wantCaption or hasStatus) and (m.th + 2) or 0
    local stripH = avail - capH
    if stripH < m.th * 2 then stripH = m.th * 2 end

    draw.strip(pad, top, w - pad * 2, stripH, core.strip(m.bars), m, p)
    if wantCaption then
      draw.stripCaptions(pad, top + stripH + 2, w - pad * 2, core.strip(m.bars), p)
    elseif hasStatus then
      drawStatus(pad, top + stripH + 2, w, p)
    end
  end

  -- Camber and reflex are the SAME physical trim axis, not two separate
  -- ones -- see project memory: flaperons trimmed below center is Camber,
  -- above center is Reflex, and which name applies depends only on which
  -- side of center the trim currently sits on. The log picks the name from whichever number it's actually
  -- displaying alongside it (pilot's own clarification, 2026-09-09:
  -- positive reads as Reflex) rather than hardcoding "Camber" -- a real
  -- labeling bug an earlier version had throughout this file.
  local function camberLabel(v) return v and v > 0 and "Reflex" or "Camber" end

  -- ------------------------------------------------------------ log page

  -- Merged, newest-first: every throw AND every boundary event (manual
  -- "change" mark, auto "setup" mark, "revert", or a plain power-cycle
  -- "baseline" divider) -- the pilot's own ask for 2.0 ("merge existing
  -- plain LOG page with new MARK rows"), and the approved mockup shows
  -- power-cycle boundaries too ("-- BASELINE -- power cycle, ..."), so
  -- those are included here as well (an earlier version of this function
  -- hid them entirely -- fixed 2026-09-09 after re-reading the mockup
  -- itself). Grouped by set rather than interleaved by raw append order: a
  -- boundary event's own .grp field is exactly the set NUMBER it opened,
  -- so walking sets newest-to-oldest and, for each one, showing its own
  -- boundary (if any) followed by its own throws (newest-first)
  -- reproduces the true chronology without needing a reliable cross-array
  -- timestamp/seq to merge by -- which doesn't exist for rows reloaded
  -- from disk (launches.csv never persisted seq, only ever set in-memory
  -- by core.recordLaunch for the current session -- see core.lua's
  -- loadLog). Each throw also carries its own ordinal (`ord`, counting
  -- from the oldest throw on record) so a mark row can cross-reference
  -- "confirmed by throw #N", matching the mockup.
  --
  -- Both paintLog (rendering) and activateLogRow (the row action) call
  -- this, so the row a pilot sees selected and the row that action acts on
  -- can never disagree about what's at a given index.
  -- Rebuilt only when the log changes (core.logKey): rebuilding on every
  -- paint walked the whole log, ~16k instructions at 440 throws and growing
  -- (2026-11-28). Rows hold the records themselves, so a flag change on an
  -- old throw still shows.
  local logRowsCache, logRowsKey
  -- Built newest first, LOG_STEP rows at a time: the visible top of the list
  -- is there at once and the rest follows over the next wakeups, so opening
  -- the log costs the same whatever its length. Sets only ever go up through
  -- launches.csv, so walking back from the newest throw meets them in order.
  local LOG_STEP = 60
  local job
  local function startLogRows()
    local E = core.S.events
    job = { out = {}, g = core.currentGroup(), i = #core.S.launches, byGrp = {}, opened = false }
    for i = 1, #E do
      local e = E[i]
      local t = e.type
      if t == "setup" then t = "change" end
      local b = job.byGrp[e.grp]
      if not b then b = {}; job.byGrp[e.grp] = b end
      b[t] = e
    end
  end

  local function stepLogRows(n)
    local J, L = job, core.S.launches
    local out = J.out
    while J.g >= 1 and n > 0 do
      local b = J.byGrp[J.g]
      if not J.opened then
        J.opened = true
        local g = J.g
        if b then
          if b.change then
            J.mark = { kind = "mark", e = b.change, grp = g }
            out[#out + 1] = J.mark
          end
          if b.revert then
            local to = J.byGrp[b.revert.revertToGrp]
            out[#out + 1] = { kind = "revert", e = b.revert, grp = g, revertedMark = to and to.change }
          end
          if b.accept then out[#out + 1] = { kind = "accept", e = b.accept, grp = g } end
          if b.power then out[#out + 1] = { kind = "baseline", e = b.power, grp = g } end
        end
      end
      local r = L[J.i]
      if r and r.grp >= J.g then
        out[#out + 1] = { kind = "throw", rec = r, ord = J.i, grp = J.g }
        -- the confirming throw is the OLDEST one in the set it opened (see
        -- core.recordLaunch), so the last one met here is the one that stays
        if J.mark then J.mark.confirmedByOrd = J.i end
        J.i = J.i - 1
      else
        J.g, J.opened, J.mark = J.g - 1, false, nil
      end
      n = n - 1
    end
    if J.g < 1 then job = nil end
  end

  local function buildLogRows()
    local key = core.logKey()
    if key ~= logRowsKey then
      startLogRows()
      logRowsCache, logRowsKey = job.out, key
      stepLogRows(LOG_STEP)
    end
    return logRowsCache
  end

  -- Called from wakeup: the first rows after the log changed, then the rest.
  function self.prepare()
    if V.screen ~= LOG then return end
    local key = logRowsKey
    buildLogRows()
    if job and key == logRowsKey then stepLogRows(LOG_STEP * 2) end
  end

  -- Full words, not the packed abbreviations an earlier version used --
  -- mark rows get two lines now (see paintLog), so there's room, and this
  -- matches the mockup's own "Camber +2, Rudder offset +1" style. Most
  -- marks only ever touch one or two of the five possible fields (see
  -- core.lua's addEvent), so this only prints what's really there. A
  -- mode qualifier is only added when BOTH Launch and Zoom contributed to
  -- the same mark -- the common case (one mode) stays as clean as the
  -- mockup's own examples. Manual "change" marks carry no deltas at all;
  -- the caller's own "MARK" label already says enough, so this returns "".
  local function markSummaryText(e)
    if e.type ~= "setup" then return "" end
    local function d(v)
      if not v then return nil end
      local n = math.floor(v + 0.5)
      return (n >= 0 and "+" or "") .. tostring(n)
    end
    local bothModes = (e.launchCamber or e.launchElev) and (e.zoomCamber or e.zoomElev)
    local parts = {}
    local function add(label, v, mode)
      if not v then return end
      parts[#parts + 1] = label .. " " .. d(v) .. (bothModes and (" (" .. mode .. ")") or "")
    end
    add(camberLabel(e.launchCamber), e.launchCamber, "Launch")
    add("Elevator", e.launchElev, "Launch")
    add("Rudder offset", e.rud, "Launch")
    add(camberLabel(e.zoomCamber), e.zoomCamber, "Zoom")
    add("Elevator", e.zoomElev, "Zoom")
    return table.concat(parts, ", ")
  end

  -- Throw and baseline rows are one line tall; mark and revert rows are
  -- two (title + delta on line one, timestamp/caption on line two) --
  -- matches the mockup's own taller mark rows. Scrolling below accounts
  -- for this directly rather than assuming a uniform row height.
  local function logRowHeight(row, line)
    if row.kind == "mark" or row.kind == "revert" or row.kind == "accept" then
      return line * 2
    end
    return line
  end

  local function paintLog(w, h)
    local m = draw.metrics(w, h)
    local p = draw.palette()
    local pad = m.pad * 2
    local line = m.th + 2
    local headerH = line

    draw.clear(w, h, p)
    lcd.font(FONT_S)
    lcd.color(p.dim)
    draw.textAt(pad, pad, "REVIEW LOG - newest first", w - pad * 2)

    local entries = logRowsCache
    if not entries then return end              -- just opened: the next wakeup builds them
    local total = #entries
    if total == 0 then
      local status, fault = core.status()
      lcd.color(fault and p.bad or p.dim)
      draw.textAt(pad, pad + headerH * 2, fault and status or "no throws recorded", w - pad * 2)
      return
    end

    if V.logSel < 1 then V.logSel = 1 end
    if V.logSel > total then V.logSel = total end
    if V.logTop < 1 then V.logTop = 1 end
    if V.logTop > V.logSel then V.logTop = V.logSel end

    -- Persistent footer, one line, reserved below the row area -- shows
    -- what ENTER does right now. This is the pilot-reported fix
    -- (2026-09-09): core.setStatus("press again to remove") was already
    -- being called correctly when a removal armed, but paintLog never
    -- actually rendered core.status() anywhere, so arming only showed as
    -- an unexplained red row with no indication of what a second press
    -- would do. Matches the mockup's own persistent bottom hint line.
    local footerH = line + 6

    -- Bottom-anchored scroll under variable row heights: keep pulling
    -- logTop forward (dropping older rows off the top) while the selected
    -- row still doesn't fit in the space below the header.
    local avail = h - (pad + headerH) - m.pad - footerH
    local top, used = V.logSel, logRowHeight(entries[V.logSel], line)
    while top > V.logTop and used + logRowHeight(entries[top - 1], line) <= avail do
      top = top - 1
      used = used + logRowHeight(entries[top], line)
    end
    V.logTop = top

    -- Shared column grid for throw rows: ordinal, height, status, time, set.
    local colN, colA, colB, colC, colD = 0.00, 0.07, 0.20, 0.50, 0.74
    local curGrp, prevGrp = core.currentGroup(), core.beforeGroup()

    local y = pad + headerH
    local i = V.logTop
    while i <= total do
      local row = entries[i]
      local rh = logRowHeight(row, line)
      if y + rh > h - pad - footerH then break end

      -- Theme-aware selection wash (2026-09-09, pilot-reported: the old
      -- lcd.GREY(60) fill was a hardcoded dark grey that ignored the
      -- active theme -- fine on Night, but read as a near-black block on
      -- Day, swallowing the text drawn on top of it instead of
      -- highlighting it). p.dimBg is the same neutral wash already used
      -- for every other "highlighted but not urgent" surface in this app
      -- (e.g. an unchanged pill on Setup Change Detected), so this now
      -- actually adapts with the theme like everything else on screen.
      if i == V.logSel then
        lcd.color(V.logRemoveArmed and p.badBg or p.dimBg)
        lcd.drawFilledRectangle(pad, y, w - pad * 2, rh)
      end

      if row.kind == "throw" then
        local rec = row.rec
        lcd.color(p.dim)
        draw.textAt(pad + math.floor(w * colN) + 2, y, tostring(row.ord) .. ".", w * (colA - colN))
        lcd.color(rec.st == "ok" and p.text or (rec.st == "low" and p.bad or p.high))
        draw.textAt(pad + math.floor(w * colA), y, draw.fmt(rec.h, core.unitOf(rec)), w * (colB - colA))
        if rec.st ~= "ok" then
          draw.textAt(pad + math.floor(w * colB), y,
            rec.st == "low" and "low" or "high", w * (colC - colB))
        end
        lcd.color(p.dim)
        draw.textAt(pad + math.floor(w * colC), y, os.date("%H:%M:%S", rec.ts), w * (colD - colC))
        -- Same vocabulary as the strip captions and the mockup's own log
        -- ("current set" / "previous set"); only older sets keep a number.
        local setLabel = "set " .. tostring(rec.grp)
        if rec.grp == curGrp then setLabel = "current set"
        elseif rec.grp == prevGrp then setLabel = "previous set" end
        draw.textAt(pad + math.floor(w * colD), y, setLabel, w * (1 - colD))

      elseif row.kind == "baseline" then
        lcd.color(p.dim)
        draw.textAt(pad + 4, y,
          "-- BASELINE -- power cycle, " .. os.date("%H:%M:%S", row.e.ts), w - pad * 2)

      else -- "mark" or "revert" -- same two-line shape, orange accent bar
        lcd.color(p.marker)
        lcd.drawFilledRectangle(pad, y, 3, rh)
        local tx = pad + 8

        local title, caption
        if row.kind == "mark" then
          local e = row.e
          local summary = markSummaryText(e)
          title = "MARK" .. (summary ~= "" and ("  " .. summary) or "")
          local kindDesc = (e.type == "setup") and "auto-detected" or "manual"
          if row.confirmedByOrd then
            caption = os.date("%H:%M:%S", e.ts) .. " -- " .. kindDesc ..
              ", confirmed by throw #" .. row.confirmedByOrd
          else
            caption = os.date("%H:%M:%S", e.ts) .. " -- " .. kindDesc .. ", armed"
          end
        elseif row.kind == "revert" then
          title = "REVERTED"
          local backTo = row.revertedMark
            and ("mark from " .. os.date("%H:%M:%S", row.revertedMark.ts)) or "baseline"
          caption = os.date("%H:%M:%S", row.e.ts) .. " -- back to " .. backTo
        else -- "accept"
          title = "BASELINE ACCEPTED"
          caption = os.date("%H:%M:%S", row.e.ts) .. " -- current setup is the new baseline"
        end

        -- Height delta vs the set right before this boundary, same
        -- up/down glyph + signed convention as the main screen's delta
        -- badge (see draw.lua's deltaInfo) -- "--" until this boundary's
        -- own set has at least one throw to average. Measured BEFORE the
        -- title is drawn (2026-09-09, pilot-reported truncation: a mark
        -- touching both Launch and Zoom produces a long summary like
        -- "Camber +41 (Launch), Elevator -12 (Launch), Camber +7 (Zoom)"
        -- that a flat 90px reservation for this figure was cutting off
        -- mid-word) so the title gets back whatever room the actual
        -- (usually much narrower) delta text isn't using.
        lcd.font(FONT_S)
        local after, before = core.groupAvg(row.grp), core.groupAvg(row.grp - 1)
        local dtxt, dcolor = "--", p.dim
        if after and before then
          local dv = after - before
          local glyph = (dv >= 0) and "\226\150\178" or "\226\150\188"
          dtxt = glyph .. " " .. draw.signed1(dv)
          dcolor = (dv >= 0) and p.good or p.bad
        end
        local dw = lcd.getTextSize(dtxt)

        lcd.color(p.text)
        draw.textAt(tx, y, title, w - pad - tx - dw - 10)

        lcd.color(dcolor)
        draw.textAt(w - pad - dw, y, dtxt)

        lcd.color(p.dim)
        draw.textAt(tx, y + line, caption, w - pad - tx)
      end

      y = y + rh
      i = i + 1
    end

    local footerY = h - pad - line
    lcd.color(p.line)
    lcd.drawLine(pad, footerY - 4, w - pad, footerY - 4)
    lcd.font(FONT_S)
    if V.logRemoveArmed then
      lcd.color(p.bad)
      draw.textAt(pad, footerY, "Press ENTER again to remove this entry", w - pad * 2)
    else
      local status, fault = core.status()
      if status then
        lcd.color(fault and p.bad or p.armed)
        draw.textAt(pad, footerY, status, w - pad * 2)
      else
        lcd.color(p.dim)
        draw.textAt(pad, footerY, "ENTER: remove the newest entry", w - pad * 2)
      end
    end
  end

  -- ------------------------------------------------------------ actions

  local function activate(i)
    local key = V.keys[i]
    if key == "CHANGE" then
      core.change()
    elseif key == "LOG" then
      V.screen = LOG
      V.logSel, V.logTop = 1, 1
      V.logRemoveArmed = false
    elseif key == "CONFIG" then
      V.screen = CONFIG
      -- paintMain stops running the instant V.inForm is set, so its own
      -- top-of-frame clear (above) never gets a chance to run for this
      -- transition -- without this, the last custom-drawn frame stays on
      -- screen underneath the form fields (this was the settings/main
      -- overlap bug). clearAll rather than clear: this runs from an event
      -- handler, not paint, so lcd.getWindowSize() isn't safe to call here.
      draw.clearAll(draw.palette())
      form.clear()
      V.inForm = true
      config.build(confirmErase)
    end
    lcd.invalidate()
  end

  -- Review Log's row action -- what ENTER does depends on which row is
  -- selected:
  --   1. The current core.undoTarget() (the single most-recently-appended
  --      session item, whatever kind) -- two-step arm/confirm remove, same
  --      as before (2026-09-09, pilot's own call via AskUserQuestion: this
  --      capability moved here from the old dedicated UNDO key). Mirrors
  --      the old hardware-UNDO flick pattern -- see core.lua's
  --      fireUndoFlick -- so a destructive action still needs two
  --      deliberate presses with no dialog.
  --   2. Anything else -- no action, just a status explaining why.
  local function activateLogRow()
    local row = buildLogRows()[V.logSel]
    if not row then return end
    local t = core.undoTarget()
    local isTarget = t and (
      (row.kind == "throw" and t.kind == "launch" and row.rec == t.rec) or
      (row.kind == "mark" and t.kind == "change" and row.e == t.rec))
    if isTarget then
      if V.logRemoveArmed then
        V.logRemoveArmed = false
        core.undo()
      else
        V.logRemoveArmed = true
        core.setStatus("press again to remove")
      end
      lcd.invalidate()
      return
    end

    V.logRemoveArmed = false
    core.setStatus("only the newest entry can be removed")
    lcd.invalidate()
  end

  -- The long-press menu opens settings the same way the CFG key does.
  function self.openConfig()
    if V.inForm then return end
    for i = 1, #V.keys do if V.keys[i] == "CONFIG" then activate(i) end end
  end

  -- Public entry point for hardware FS1-FS4 -- see main.lua's widgetWakeup,
  -- which only calls this once it's already confirmed this instance is the
  -- visible, focused one. Mirrors what a tap or a rotary+ENTER on the same
  -- key index would do.
  function self.pressKey(i)
    if V.inForm then return end
    if V.screen == MAIN and V.keys[i] then
      V.focus = i
      activate(i)
    end
  end

  -- Direction is in the key constant; x is a detent magnitude, so using it
  -- lets a fast spin move more than one step.
  local function step(value, x)
    local n = math.abs(tonumber(x) or 1)
    if n < 1 then n = 1 end
    if value == KEY_ROTARY_RIGHT then return n end
    if value == KEY_ROTARY_LEFT then return -n end
    return 0
  end

  -- ------------------------------------------------------------ events

  function self.event(value, x, y, category)
    -- Act on a tap's release only. Every other touch phase (start, move,
    -- long-hold) is consumed here, ahead of the V.inForm/V.screen gates, so
    -- a key whose action changes screens never sees the same tap's other
    -- phases land on whatever is now underneath it.
    if isTouchEvent(category, x, y) and value ~= TOUCH_END_VAL then
      return true
    end

    -- A form owns its own keys; only RTN needs intercepting to get back.
    if V.inForm then
      if value == KEY_RTN_FIRST or value == 99 then
        form.clear()
        V.inForm = false
        V.screen = MAIN
        -- Mirror the entry-side clear: wipe whatever the form left behind
        -- so there's no one-frame flash of stale form content before
        -- paintMain's own clear runs on the next paint. Same reasoning as
        -- above -- not inside paint(), so use clearAll, not clear.
        draw.clearAll(draw.palette())
        lcd.invalidate()
        return true
      end
      return false
    end

    -- Touch: hit-test against the rectangles paintMain
    -- recorded this same frame.
    local touch = isTouchEvent(category, x, y)
    if V.screen == MAIN and touch then
      for i, r in pairs(V.keyRects) do
        if x >= r.x and x <= r.x + r.w and y >= r.y and y <= r.y + r.h then
          V.focus = i
          activate(i)
          return true
        end
      end
    end
    if value == KEY_ROTARY_RIGHT or value == KEY_ROTARY_LEFT then
      local d = step(value, x)
      if V.screen == MAIN then
        -- Wrap modularly, so a fast spin overshooting by 2 lands on the
        -- second key rather than collapsing onto the first.
        V.focus = ((V.focus - 1 + d) % #V.keys) + 1
        if not V.keys[V.focus] then V.focus = ((V.focus - 1 + (d < 0 and -1 or 1)) % #V.keys) + 1 end
      elseif V.screen == LOG then
        V.logSel = V.logSel + d
        -- Moving the cursor is a deliberate change of mind about which row
        -- is selected, so any still-armed remove no longer applies to it.
        V.logRemoveArmed = false
      end
      lcd.invalidate()
      return true
    end

    -- Act on BREAK, not FIRST: BREAK also fires after a long press, and there
    -- is no separate long-press constant to distinguish them on FIRST.
    if value == KEY_ENTER_BREAK then
      if V.screen == MAIN then
        activate(V.focus)
      elseif V.screen == LOG then
        activateLogRow()
      end
      return true
    end

    if value == KEY_RTN_FIRST or value == KEY_EXIT_FIRST or value == 99 then
      if V.screen ~= MAIN then
        V.screen = MAIN
        lcd.invalidate()
        return true
      end
      -- Unhandled on the main page: lets a tool close, and lets a widget pass
      -- the key back to the model screen.
      return false
    end

    return false
  end

  function self.paint(w, h)
    if V.inForm then return end
    V.lastPaint = os.time()
    -- Any recorded throw returns to Main, whatever screen was up -- pilot's
    -- call 2026-09-10: "every time you throw, the behavior should stay the
    -- same."
    if core.consumeLaunchRecorded() then V.screen = MAIN end

    if V.screen == LOG and fits(w, h) then
      paintLog(w, h)
    else
      paintMain(w, h)
    end
  end

  function self.reset()
    V.screen = MAIN
    V.focus = 1
    V.inForm = false
    V.logRemoveArmed = false
  end

  function self.leaveForm()
    if V.inForm then
      form.clear()
      V.inForm = false
      V.screen = MAIN
      draw.clearAll(draw.palette())
    end
  end

  return self
end

return screen
