# Throw Trainer — DLG launch-height training assistant for FrSky Ethos

**Shared rules: read [`BEST_PRACTICES.md`](BEST_PRACTICES.md) first.** It holds
the hard-won rules common to all four Ethos apps (file I/O, sources, events,
paint instruction budget, settings forms, testing, release ZIP). This file
keeps only what is specific to this app.

A Lua widget for FrSky Ethos radios (built/tested on an X14, Ethos 26.1.1)
that reads launch height from Mike Shellim's "DLG for Ethos" template and
helps a DLG pilot tell whether a setup change (camber, trim, ballast, rudder
offset) actually helped, or whether the difference is just throw-to-throw
noise. Full background/rationale lives in the original requirements spec
(not included here, but ask if you need the "why" behind something — most
of it is also captured inline as code comments).

**Status:** working end-to-end on hardware as of this handoff. Real capture,
persistence across reboots, and settings all confirmed functional after a
long debugging chain (see "Hard-won Ethos-Lua facts" below — this is the
single most important section in this file).

## Deployment

Package layout Ethos expects, unzipped onto the transmitter's SD card:

```
scripts/ThrowTrn/
├── main.lua      -- registers the widget, wires all modules together
├── core.lua      -- state, persistence, capture, grouping, statistics
├── draw.lua      -- all rendering (shared by both the Full and Half sizes)
├── screen.lua    -- the interactive app surface (main, CHANGES, revert,
                     review log, keys)
├── config.lua    -- the Settings form
└── Files/        -- runtime data lives here (launches.csv, events.csv,
                     gliders.csv, config.csv, diag.csv) -- ships with a
                     .gitkeep, Lua can't create missing parent directories
```

Widget key is `thrwtrn` (max 7 chars, Ethos constraint). To test a change:
zip the `scripts/` folder, copy to the transmitter's SD card (or internal
storage) under `/scripts/`, reboot, and the widget should appear in the
widget picker on any model screen as "Throw Trainer".

There is **no System Tool anymore** — it was deliberately removed. The
widget is the only surface. Settings are reached by long-pressing the
widget on a model screen (native Ethos "Configure" option, or the widget's
own "Throw Trainer settings" menu entry — both call the same code).

## Architecture

- **`core.lua`** — the only place that touches files, computes statistics,
  or knows what a "group"/"set" is. Everything else asks core for numbers
  and draws them. `core.recordLaunch(height, unit, ts)` is the single
  injection seam every capture path goes through. Also owns hardware
  FS1-FS4 resolution/polling (`core.pollFS`) — see fact #10 below.
- **`draw.lua`** — all `lcd.*` drawing calls live here. Two supported
  sizes now (2026-09 rework, see `screen.lua`'s `layoutKind`) — "full" and
  a wide "half" — sharing one bar-strip renderer; anything smaller gets
  `draw.widget`'s plain "needs Full or Half width" message. The old
  three-tier (A/B/C) compact-cell system was removed at the pilot's
  request. Also owns the day/night palette (`draw.palette`, default day).
- **`screen.lua`** — the interactive layer: the top key row (FS1-4-aligned,
  MARK/UNDO/LOG/CFG), focus/rotary handling, touch hit-testing (see fact
  #10 below), the log page, dialogs. Shared between what used to be two
  hosts (widget + tool); now just the widget, but the option-based
  `screen.new(opts)` API was kept since it doesn't cost anything and the
  separation is still useful.
- **`config.lua`** — builds the Settings form with the real Ethos `form.*`
  API (so switch/source pickers are the native radio ones, not hand-rolled).
- **`main.lua`** — thin glue: loads the other modules, registers the
  widget with Ethos, wraps every entry point in `pcall` (see below for why
  this matters more than it looks like it should).

## Hard-won Ethos-Lua facts (do not regress these)

These cost a very long debugging session each. If you ever touch file I/O
or find yourself reaching for a "standard Lua" idiom, check this list first.

1. **`file:lines()` is not callable.** Ethos's file handles do not support
   the standard `for line in f:lines() do` idiom at all — it throws `method
   'lines' is not callable`. Read files with `f:read(N)` in a loop instead
   (see `readAll()` in `core.lua`).

2. **`file:read()` does not accept string format specifiers.** Neither the
   legacy Lua 5.1 style (`f:read("*a")`) nor the modern Lua 5.2+ style
   (`f:read("a")`) works — both throw `bad argument #1 to 'read'`. (Lua's
   method-call error numbering blames the visible argument, not `self`, so
   that really is complaining about the format string, not the file
   handle.) The only form that works is the **numeric byte-count** form:
   `f:read(2048)` in a loop, concatenating chunks until a short read
   signals EOF. This is what `core.lua`'s `readAll()` does now. If file
   reading ever breaks again, suspect this first.

3. **`system.registerWidget` and `system.registerSystemTool` can both be
   called from one `main.lua`.** An early draft of this project concluded
   otherwise; that conclusion was wrong. The actual cause of that earlier
   failure was a missing icon mask for the tool, not a one-registration
   limit. (Moot now since the System Tool was removed, but worth knowing if
   a second surface is ever added back.)

4. **A widget on a model screen building its own form pages from its own
   event handler is fragile — verify on real hardware before trusting it.**
   It has always reliably worked via the dedicated `configure()` callback
   (that's what `widgetConfigure` in `main.lua` does). Wiring a "CONFIG"
   soft-key into the widget's own custom key-handling loop and calling
   `form.clear()`/`config.build()` from there was tried once (pre-2026-09)
   and crashed `wakeup()` — which also drives real capture, so throws
   silently stopped being recorded, with a persistent system-wide error
   triangle as the only visible symptom. It was re-added 2026-09 at the
   pilot's request (see `main.lua`'s CONFIG comment) and has since tested
   clean in the simulator on both X14 and X20RS, including repeated
   touch-driven opens/closes — but **the specific failure mode was a
   capture outage with no on-screen error**, so treat it as unverified
   until it's been run on real hardware for a real flying session, not
   just confirmed by "the UI looks right in the sim."

5. **Logic switches read ±100, not 0/1.** A "false" switch reads `-100`,
   not `0`. Always test `> 0`, never truthiness.

6. **`source:age()` returns `-1`**, not `nil`, when telemetry has never
   been received. Freshness checks must treat negative age as invalid in
   addition to a large positive age.

7. **Ethos's global "script error" warning icon is sticky.** It can outlive
   the script that caused it — surviving even a full uninstall and reboot
   on some firmware versions. It's cleared from the radio's own **Info
   screen → Reset** (or, on older Ethos without that button, by reselecting
   the model that first showed it, switching that screen to full-screen,
   assigning any widget to it, and rebooting). If you see this icon and
   can't explain it from current code, check whether it's actually stale
   from a *previous* crash before assuming the current build is broken.

8. **Widgets keep running (`wakeup()`) in the background** even when a
   *different* screen of the same model is the one currently displayed —
   this is corroborated by community reports, not officially documented,
   so treat it as "probably true, confirm before relying on it for
   anything safety-critical." It does **not** survive switching to a
   *different model* — the widget only runs while its own model is loaded.
   A full-screen System Tool (if one is ever added back) almost certainly
   does *not* keep running once you navigate away from it.

9. **`model.id()` can return a not-yet-settled value in the first moment
   after power-on**, before the RF module finishes initializing. Identity
   binding (`bindIdentity()` in `core.lua`) is therefore re-checked on
   every `wakeup()`, not trusted forever from a single read at boot — see
   `identityStillCurrent()`. This turned out not to be the actual cause of
   the "data disappears after reboot" saga (that was the `:lines()`/`read()`
   bug above), but it's a real, separate, cheap-to-keep defense and was
   left in.

10. **Function Switches (FS1-FS4) are not logic switches and have no
    documented `CATEGORY_*` constant.** Confirmed via the sister DLGPoker
    project's own hardware sweep: asking a manually-picked FS1 source what
    it is returned raw category number `12`, member `0`, with FS2-FS4 as
    members 1-3 of that same numeric category (`core.lua`'s
    `FS_CATEGORY_NUMERIC`). This literal is inherently fragile — not from
    any FrSky documentation, could differ on another Ethos build — but
    it's the only approach confirmed to work — and Ethos 26.x names it
    `CATEGORY_FUNCTION_SWITCH` (confirmed equal to 12), which `core.lua`
    prefers with 12 as the fallback. **A tap on a touch-capable radio
    fires the widget's `event()` callback TWICE per tap** (press, then
    release), and the two ARE distinguishable: `category` is `EVT_TOUCH`
    (1; keys are `EVT_KEY`, 0) and `value` is the phase — `TOUCH_START`
    16640, `TOUCH_END` 16641, `TOUCH_MOVE` 16642, `TOUCH_LONG` 16643
    (confirmed with the Dial In probe on 26.1.2). The earlier belief that
    the values were an internal counter was wrong. `screen.lua`'s
    `self.event` acts on `TOUCH_END` only and consumes every other touch
    phase before any screen/form gate.

## FS keys follow page visibility, not focus (2026-09-17)

Pilot's decision for both Throw Trainer and Nice Flight!: FS1-FS4 act
whenever the widget's page is ON SCREEN (`screen.visible()`: painted within
the last 2 s), not only while it holds focus. Measured with Nice Flight! in
the simulator: Ethos drops a widget's focus on EVERY RTN press, even one the
widget's event() handled, and after about ten idle seconds, so focus-gated
keys kept going dead ("back is inaccessible", 2026-09-10, was this). The
original reason for the focus gate, a bumped FS acting on a hidden Throw
Trainer, is still covered because a hidden page is not painted. Rotary and
ENTER still need focus; that is Ethos, not us. Not yet run on hardware.

## Key design decisions worth preserving

- **One injection seam.** `core.recordLaunch()` is the only way a throw
  gets into the system. (A test-mode feature that injected fabricated
  throws through this same seam was removed once real capture was
  confirmed working — see git history / this doc's "Removed features"
  section if you need to resurrect it for bench testing.)
- **pcall everywhere at the boundary.** `core.init()`, `core.wakeup()`,
  `widgetPaint`, and `widgetConfigure` are all pcall-wrapped, and failures
  surface as visible text (red error screen for paint failures, a status
  line message for init/wakeup/config failures — including on the *empty*
  state screen, which is exactly where an uncaught `core.init()` failure
  used to land looking identical to "fresh install, no data yet"). This
  was added reactively after several rounds of silent failures were very
  hard to diagnose from symptoms alone. **Keep this pattern for any new
  entry point.**
- **`core.wakeup()` retries `core.init()` every cycle until it succeeds**,
  rather than permanently giving up after one failed attempt at widget
  creation. A transient boot-time failure can self-heal instead of
  disabling the app for the rest of the session.
- **Groups/"sets" vs. the delta comparison are deliberately separate
  fields** (`afterN`/`afterAvg` = true count/average for the current set,
  vs. `cmpAfterN`/`cmpAfterAvg` = whatever the delta badge is actually
  comparing, which falls back to a recent-vs-previous window split when no
  "MARK" has ever been pressed). These were briefly the same field and it
  was a real bug: with no MARK pressed, 5 real throws in "Set 1" would
  display as "n=2" because the fallback comparison window only fit 2 per
  side. Do not re-merge these.
- **Soft key identifiers vs. labels are separate.** The widget's keys
  array is `{"CHANGE", "LOG", "CONFIG", "SETUP"}` internally (matches
  `core.change()` etc., and 1:1 with FS1-FS4), but displayed labels are
  remapped via `KEY_LABEL` in `screen.lua` (CHANGE → "MARK", LOG →
  "REVIEW LOG", CONFIG → "CFG", SETUP → "CHANGES"). UNDO stopped being a
  key in 2.0 — it lives inside Review Log (ENTER on the newest entry,
  twice). If you rename a key's *label* again, do it in that map, not by
  renaming the identifier everywhere.
- **2.0 auto-detected setup marks** (core.lua's "setup marks" section and
  screen.lua's CHANGES / REVERT_CONFIRM / REVERTING screens): trims are
  read via `CATEGORY_TRIM` members 2 (Throttle = camber/reflex) and 1
  (Elevator), read-only, per flight mode; `V_RudOffset` is a writable
  VAR; flight mode via `CATEGORY_FLIGHT` member 0 (Launch = 2, Zoom = 3).
  events.csv is 10 columns (deltas + revertToGrp); pre-2.0 4-column rows
  load unchanged. The rudder-offset baseline is read 2 s after boot
  because the VAR reads 0 for the first moments after power-on.
- **Throw capture has two triggers** (core.lua `captureThrow`,
  `realCapture`, `pollLaunchCycle`, `pollScheduledCapture`): the ALT_CALL
  edge (a 100 ms pulse -- LSW24 `dur=0.1s` -- which polling CAN miss when
  wakeup stalls, e.g. as the callout audio starts; proven in the field
  2026-09-12: radio said "3 feet", no edge seen, widget alive) and the
  flight mode leaving Launch/Zoom + CAPTURE_DELAY_SEC. One attempt per
  launch cycle (`S.captured`, reset on entering Launch). Callout edges
  within BOOT_CALL_IGNORE_SEC of boot are ignored (the template fires one
  at power-on). Launch mode = launch button held, and that button also
  resets the altitude sensor (SF11), so a bench press reads ~0 and is
  refused as below floor -- same as the radio's own "zero" callout.
- **Post-launch sensor reset window** (RESET_WAIT_SEC / RESET_GRACE_SEC in
  core.lua): SF11 resets the Altitude sensor on the launch button and its
  `age()` reads -1 for 3-5 s afterwards even though packets arrive (every
  throw in the 2026-09-13/15 field logs shows the blip). captureThrow
  defers once for RESET_WAIT_SEC when age is -1 within RESET_GRACE_SEC of
  Launch; `inResetGrace()` also mutes the on-screen warning and the
  telem_lost diag row in that window. `core.telemetryState()` = ok / none
  (age -1, "no telemetry link") / stale -- screen.lua picks the wording.
- **In-place model switch** (wakeup's identityStillCurrent branch) rebinds
  the glider, reloads config, re-resolves the RX source, restarts the
  boot ignore window (the template fires the ALT_CALL pulse on a model
  switch too) and drops any launch cycle in progress. Writes a `model`
  diag row. Harness "in-place model switch" covers settings/RX/identity
  in both directions.
- **Config persistence by NAME works where source objects don't**: the
  RX voltage sensor is stored as `cfg.rxSensor` (a string, default
  "RxBatt") and re-resolved via `system.getSource` at boot
  (`core.resolveRxSource`). This is the pattern to use for the
  still-open changeSwitch/undoSwitch persistence bug: persist
  `src:name()` and look it up by name, don't tostring() the object.
- **Main's top-right `RX 7.92V` readout** (`core.rxBatt()`, drawn on the
  COMPARE header line in paintMain) reads the `RxBatt` sensor and the
  template's `RXBAT_LOW` logic switch (red when > 0). Value is nil, shown
  as `RX --`, when the sensor is missing OR older than the stale limit --
  never show a frozen voltage. Both sources are optional and included in
  the wakeup retry set and the diag boot row (`rx=ok/MISSING`).
- **Boot-time writes can be dropped on the X14** (3 of the first ~10 real
  boots lost the diag `boot` row while the events.csv write a moment
  earlier landed). The boot row is therefore written from wakeup
  (`pollBootRow`, BOOT_ROW_DELAY_SEC after init, retried each second up to
  BOOT_ROW_MAX_TRIES), diag.csv's row count is taken once in init rather
  than by a read immediately before the first append, a failed append is
  counted and reported as ` lost=N` on the next row that lands, and a
  successful write clears a previous write error (`clearWriteError`) so
  "storage: append ..." can't stay on the status line all session.
- **A peak of 0 is never a throw** (`recordLaunch`, `height <= 0`) whatever
  the floor -- with floor 0 for yard testing, bench presses of the launch
  button (sensor reset to 0) were logged as 0 ft throws.
- **`Files/diag.csv` is the field trouble log** (core.lua's diagnostics
  section, `core.diag(code, detail)`): boot/sources/throw/refused/
  telem_lost/telem_back/rud_base/mark/init_error/io_error rows, capped at
  DIAG_CAP with DIAG_SLACK hysteresis. Every refusal path in realCapture
  writes one. Event-driven only -- never call it per wakeup. Details must
  not contain commas. Not cleared by erase. Added after the 2026-09-11
  field test left "throws weren't registering" with nothing to inspect.
- **Run `python3 harness/run.py` before every deploy** — a lupa-driven
  suite (mocked Ethos globals, the real require chain) that executes the
  actual widget code. It found the duplicate-mark bug the simulator
  didn't. `harness/sim/ThrowSim/` is a simulator macro that injects
  VariADV altitude frames for testing capture.
- **CSV schema has a trailing `seed` column** on launch rows (`"1"` or
  `""`). Sample/demo data seeded via Config → Data → "Seed sample data" is
  flagged this way and auto-purges itself the moment a genuine throw comes
  in (`purgeSeedIfPresent()`), so bench-seeded data can never bias a real
  average. If you add more columns, append them — don't reorder existing
  ones, since old rows in the field won't have new trailing columns.

## Known, unfixed bug — flagged early, never actually fixed

**Switch/source-type config fields do not survive a reboot.**
`changeSwitch`, `undoSwitch` in `core.lua`'s config are Ethos *source*
objects (assigned via the native `form.addSourceField` picker in
`config.lua`). `core.saveConfig()` persists every config value with
`tostring(v)` into `config.csv`. That's fine for numbers, but calling
`tostring()` on a source object does not produce something that can be
turned back into a usable source — on the next boot, `loadConfig()` reads
it back as an inert string, and `pollSwitches()`'s call to `:value()` on
that string fails silently inside a `pcall`, so the assigned switch just
stops doing anything. **No error, no warning — it just quietly stops
working after the first reboot following assignment.**

This was identified in the very first round of work on this codebase and
flagged repeatedly, but the fix was never implemented (attention kept
going to higher-priority bugs — the file-reading crash chain ate most of
the debugging budget). The likely correct fix: route these specific fields
through Ethos's native `storage.write`/`storage.read` (which is documented
to handle the `source` type correctly for widget config), rather than the
hand-rolled CSV, while leaving the numeric fields (floor/ceiling/window/
theme/bars) on the CSV scheme they're already using. This has **not been
attempted or verified** — treat it as an open task, not a known-good plan.

**Workaround until fixed:** assign CHANGE/UNDO via the on-screen soft keys
rather than a physical switch. The on-screen keys are unaffected (they
don't round-trip through config).

## Removed features (in case you need to resurrect one)

- **System Tool** (`system.registerSystemTool`) — removed once the widget
  was confirmed to cover every use case. See "Hard-won facts" #3 and #4
  above before re-adding.
- **Test mode** (`test.lua` — manual/auto/scripted synthetic-throw
  drivers) — removed once real hardware capture was confirmed reliable.
  It hooked into the same `core.recordLaunch()` seam real capture uses, so
  if you need it back for bench work, that architecture is the template:
  never fake data any other way.

## What's verified vs. what's still a guess

**Verified on real hardware (X14, Ethos 26.1.1):** real capture via the
DLG template's `ALT_CALL`/`MOM_LAUNCH` logic switches, persistence across
multiple reboots, settings opening via both the long-press menu and native
configure, day/night theme switching, the bar strip with per-bar labels
and group-boundary markers, identity binding via `model.id()`+name in
`gliders.csv`.

**Verified in the simulator only, NOT yet on real hardware (2026-09
rework — the whole point of this batch was "next time you field-test,
check these"):**
- The Full/Half two-size layout system and the removal of the old
  three-tier compact readout.
- The CONFIG key re-added to the widget's own soft-key row — see fact #4,
  this is the one with real crash history and needs a full flying session,
  not just simulator confirmation.
- Hardware FS1-FS4 driving MARK/UNDO/LOG/CFG, focus-gated so none of it
  fires unless the widget is the visible, focused thing on screen.
- Touch support on a touch-capable radio (tested on the X20RS simulator;
  the TOUCH_END-only phase gate in fact #10 has not been confirmed on a
  physical touchscreen).
- Auto-seeded demo data (with a marker) on a fresh install, and the
  existing purge-on-real-throw behavior correctly clearing it.

**Not verified / best-effort only (pre-existing, unrelated to the above):**
- The switch-persistence bug above.
- Whether widget background execution (`wakeup()` continuing on a
  different screen of the same model) holds on this specific Ethos
  version — see fact #8.
- Rotary/encoder focus-cycling on the widget specifically (vs. the old
  System Tool, where it was more directly tested).
- Behavior when the DLG model is cloned (new receiver number) — the
  identity-binding design handles this in theory (see `bindIdentity()`
  comments) but hasn't been bench-tested with an actual clone.

## Ethos caps a callback's Lua instructions (2.1.1, 2026-10-14)

Ethos aborts any single callback (paint, wakeup, ...) that runs past an
instruction budget, with "Max instructions count reached" (added in Ethos
1.5.3 as infinite-loop protection; Rotorflight measured about 20k VM
instructions per callback). A pilot's X20 hit it in paintMain with 128
throws in 39 sets (plus 30 empty power-cycle groups): `core.stats`,
`core.strip` x2, `isArmed`, `beforeGroup` each rescanned every launch,
~36k instructions a frame. Fix: one cached pass (`index()` in core.lua,
keyed on the log's shape plus `core.touch()`), `core.stats` cached with it.
Main paint on that data: 36k -> 10.8k. The harness counts instructions
with `debug.sethook` on a 40-set log and fails above 12k for main and 40k
for all four screens. Never read a file or scan the whole log inside a
paint; measure any new screen the same way before shipping.

## Lua RAM (2.1.4, 2026-12-01)

An X20 Pro on 26.2.0 showed "Lua has used too much RAM, it has been killed"
with Nice Flight! and Wingman 3.0 also installed. main.lua now loads the four
modules in the first create (or configure), not at the top: Ethos runs every
main.lua at power-up on every model, so ~210 KB of compiled code sat in RAM on
models without the widget. Files are streamed (`openLines`: 2 KB chunks,
lines cut out, the reader kept between load wakeups and closed when
`startLoad` restarts). Loaded launch rows are 4-field tables (`u` only when
not "ft", read through `core.unitOf`; `seed` only on sample rows): ~40% less
per throw. A `mem` diag row gives Lua RAM once per power-up. Still whole-file:
the rewrite paths (undo, erase, seed purge, trim at LOG_CAP) parse the file
into rows. Shared rule: BEST_PRACTICES.md 4b.

## create() is capped too: the log loads in wakeup (2.1.3, 2026-11-28)

An X20 Pro on Ethos 26.2.0 killed Nice Flight!'s create ("Max instructions
count reached", then the widget never appeared) for parsing its whole log
there; this core.init measured 80k with 440 throws. Now core.init resolves
the folder, identity, config and sources and only starts the log load
(`startLoad`); `bootLoadStep()` in wakeup reads LOAD_SLICE (60) lines a
call, then spends one wakeup on the power-up event (isArmed builds the
index) and one on rebuilding the index, so no paint builds it. create:
80k -> 1k; worst load wakeup ~23k at 440 throws (the two index walks).
An in-place model switch uses the same load. All pollers keep running
during it; every function that changes the log (recordLaunch, undo, erase,
seedDemo, addEvent) calls `ensureLoaded()` first. diag rows are counted
with one gsub (`countLines`).

Review Log rows are cached on `core.logKey()` and rebuilt in wakeup
(`app.prepare`, called from main.lua's wakeup): Review Log paint 17.9k ->
2.2k app instructions at 440 throws. The harness checks create, every load
wakeup, a throw recorded mid-load and the cached Review Log paint.

## The history is only ever added to (2.1.5, 2026-12-25)

A code review forced the fault: `readRows` gave `{}` for a file that could not
be opened, so undo wrote launches.csv back empty (every glider's throws gone)
and power-up minted a new id over gliders.csv. A version that rewrote through a
checked .tmp still lost throws when two or three calls failed in a row, so no
file is rewritten any more (diag.csv excepted). Rules:

- **Never open launches, events, gliders or config.csv with "w".** Undo, cancel,
  erase and clearing samples append `#<op>,<gid>,<a>,<b>` (see "log operations"
  in core.lua); `OPS` applies it in memory and at every load. To 2.1.4 and older
  these are comments: after a downgrade removed throws show again.
- config.csv: one row per change, the last one counts. gliders.csv: the oldest
  row with the plane's id and name wins, then the oldest with its id; a rename
  adds a row. A new glider exists only once its row has been read back.
- An append that fails waits in `S.unsaved` and is retried once a second, in
  order; the size before and after says whether it landed. A line cut short gets
  "#torn" put at its end by the next append and is passed over; a row
  repeated right after a "#torn" line counts once.
- `openLines`/`readRows` tell "missing" from "could not read" (os.stat, and
  io.open's "No such file" text where this firmware gives one; a short read by
  size). Unreadable: `S.load` stays set and retries once a second, `S.gid` may be
  nil, throws wait in `S.held`. "Missing" beside other data files is believed
  only after MISSING_TRIES. `ensureLoaded()` returns false meanwhile: check it.
- **create touches no file.** The first wakeup finds the folder, the glider and
  its settings; later ones load the log.
- LOG_CAP limits what is in memory (newest 5,000 throws), not the file.
- `harness/storage_test.lua` fails, cuts short or powers off at every single file
  call and checks that the card still starts with what it held, byte for byte.
  Add a case there for any new file access. `qa/sim/run_files.sh` measures what
  the file calls return on real firmware (26.2.1: stat has size, write returns
  the file, failures return nil, text, code; io functions can be replaced).

**Only a wakeup counts the log (2.1.5).** On the 26.2.1 simulator Ethos cut off
paints AND events that did, at 440 throws (2.1.4 too: every frame after MARK).
So a key's work is queued (`later` in screen.lua) and done by the next wakeup
(`self.prepare`), which also finishes a revert, builds the Review Log rows and
ends with `core.prepare()`. While `S.painting` is set everything answers from
that, at worst a frame old. A throw or mark is added to the index (`addTo`);
new per-log figures belong in `index()`/`core.prepare`. The harness paints and
counts right after each action; every paint is flat at 6-8k up to 5,000 throws.
`.github/workflows/qa.yml` runs the harness, the file calls, the whole app on
the X20RS and X14 simulators and the cut-off check on every push (`qa/sim/`);
Ethos gives a widget taps only after a first tap has given it focus.
