# Ethos Lua best practices

Hard-won rules from building Nice Flight!, Throw Trainer, DLG Poker and Flight
Counter 2 for FrSky Ethos (X14, X20/X20RS, Twin X Lite; Ethos 1.6 and 26.1).
Every rule here cost at least one failed field test or a long debugging
session. Each app's own CLAUDE.md holds the app-specific detail; this file is
the shared layer. Source of each lesson in brackets (TT = Throw Trainer,
FC2 = Flight Counter 2, Poker = DLG Poker).

This is the only copy. The other three repos link here from their CLAUDE.md,
so add new lessons to this file.

---

## 1. File I/O

Ethos's `io` is a restricted subset, not standard Lua.

- **`f:lines()` throws** ("method 'lines' is not callable"). Never use it. [TT, Poker]
- **`f:read("*a")`, `f:read("a")`, `f:read()` fail**: they throw "bad argument"
  or, worse, silently return nil. Only numeric byte-count reads work: read
  `f:read(2048)` (or the global form `io.read(f, 512)`) in a loop, concatenate,
  stop on nil, empty, or a short chunk. [TT, Poker, FC2]
- **`f:write()` works** in "w" and "a" modes. Don't "fix" it. [Poker]
- **Lua cannot create missing parent folders.** Ship `Files/.gitkeep` in the
  package, or create the folder with `os.mkdir` (pcall'd) and verify by writing
  a probe file. A missing `Files/` folder once made every I/O failure look the
  same and sent a debugging session the wrong way. [Poker, FC2]
- **An unreadable file is an error, never "empty".** Flight Counter 1.x lost
  pilots' counts by treating a failed or short read at power-up as zero. Return
  `nil, reason` from the reader, compare against `os.stat` size when available,
  show dashes and retry once a second. [FC2]
- **Prefer append-only logs.** A glitch can then lose at most the line being
  written. Undo/erase are new rows, not rewrites. Where a file must be
  rewritten, write a temp file and rename it over the old one (with a direct
  write as fallback). [FC2, NiceFlight badges.csv]
- **Boot-time writes can be dropped.** On the X14, 3 of ~10 boots lost a diag
  row written during init. Write boot rows from wakeup a second after init,
  retry each second, count failed appends and report them (` lost=N`) on the
  next row that lands. Clear a sticky storage error after any later success. [TT]
- **Keep data out of the install folder's way.** Install is a merge, and data
  in `Files/` survives it only because the ZIP doesn't contain those files.
  Flight Counter 2 goes further and keeps data in a sibling folder
  (`FlightCountData/`) so no update can ever touch it. Never ship data files.
- **CSV schema changes: append columns, never reorder.** Old rows in the field
  won't have new trailing columns; loaders must accept the old shape. Strip
  commas and newlines from any free-text field before writing.

## 2. Sources, switches, timers

- **Logic switches read ±100**, not 0/1. Test `> 0`. [TT]
- **`source:age()` is -1** when nothing was ever received. Treat negative age
  as invalid, as well as a large one. [TT]
- **The launch button resets the altitude sensor (SF11)**: `age()` reads -1 for
  3-5 s after a launch even while packets arrive, and Altitude is blank while
  the button is held. Allow a grace window rather than refusing. [TT, NiceFlight]
- **Function switches FS1-FS4**: `system.getSource({category =
  CATEGORY_FUNCTION_SWITCH, member = 0..3})`, with raw `12` as the fallback for
  older firmware. [Poker, TT]
- **Persist sources by name, not object.** `tostring(source)` written to a CSV
  comes back as an inert string and the switch silently stops working after a
  reboot. Either store `src:name()` and re-resolve with `system.getSource` at
  boot [TT RX sensor], or let Ethos persist it through the widget's
  `read()/write()` with `storage.read/write` [FC2 trigger switch]. Throw
  Trainer's CHANGE/UNDO switches still have this bug open.
- **Re-resolve any nil source every wakeup.** A boot-time lookup that fails
  once otherwise kills capture for the whole session. [TT]
- **A pulse can be missed.** The template's `ALT_CALL` is a 100 ms pulse;
  wakeup stalls right as the callout audio starts, so polling missed real
  throws. Prefer a state (flight mode) over a pulse, or use both with
  one-capture-per-cycle dedupe. [TT]
- **Model switch in place re-fires template pulses** and can change the sensor
  unit. On a model switch drop every source, re-detect units, restart the boot
  ignore window, drop any cycle in progress. [TT, NiceFlight]
- **`model.id()` may not be settled right after power-on.** Re-check identity
  every wakeup. Clones may keep the receiver ID (Ethos 1.6), and a rename
  renames the model file, so bind on file + name, not one field. [TT, FC2]
- **Timers** [Poker, from the TimerProbe]:
  - The SYSTEM > TIMERS "Start condition" is `startCondition()`, not
    `countingSource()` (a different property, 26.1.0+ only).
  - It needs a real Source. The documented `startCondition(CATEGORY_ALWAYS_ON)`
    throws "Source expected; got number" on 26.1.2. Get the Source with
    `system.getSource({category = CATEGORY_ALWAYS_ON, member = 0, options = 0})`;
    the bare-constant lookup returns nil. `CATEGORY_NONE` the same way gives
    "---", which stops a timer.
  - An Always-on countdown doesn't stop at zero. Zeroing means value 0 AND
    start condition "---", on every exit path, including tool close.
  - Resolve timers by name; `model.getTimer(index)` was unreliable past index 1.
  - Restoring another timer's start condition is still unconfirmed on hardware.
    Try several lookups, verify each by read-back, and log every step.

## 3. pcall and visible errors

- **pcall every entry point** (`create/init`, `wakeup`, `paint`, `event`,
  `configure`) and show failures as text on screen. Several silent failures in
  these projects were only diagnosable after this. [TT, all]
- **But a pcall can hide a wrong API for months.** DLG Poker's timer setup
  "worked in the sim, not on the radio" because pcall swallowed "Source
  expected". Log the error text of native calls that are expected to work, at
  least once, to diag.csv. [Poker]
- **Retry `init()` from wakeup** until it succeeds, so a transient boot failure
  self-heals. [TT]
- **Write paint errors to diag.csv once per distinct message.** [NiceFlight]
- **A tool script must `return { init = fn }`** and register from `init`.
  Registering at load and returning nothing logs "main.luac should return a
  table" and shows the warning triangle. [Poker]
- **`system.registerSystemTool` needs an icon mask** (`lcd.loadMask`, pcall'd)
  or the tool silently never appears in the System menu. [Poker]
- **The script-error warning triangle is sticky**: it can outlive the script
  that caused it. Clear it from Info > Reset before blaming current code. [TT]

## 4. Paint budget and performance

This is what "making the scripts lighter" came down to.

- **Ethos aborts any callback that runs past an instruction budget** ("Max
  instructions count reached", since 1.5.3). Measured with InstrProbe on the
  26.1.2 sim: paint about 33-40k VM instructions, wakeup effectively uncapped
  (1.3M fine). Ethos 1.6 is tighter: a pilot's X20 on 1.6 died at about 26k.
  [NiceFlight, TT]
- **create is capped too, and on 26.2 probably everything is.** An X20 Pro on
  Ethos 26.2.0 FCC logged "Max instructions count reached" and Nice Flight!
  came up as "needs a full screen": create never returned. Its `core.init`
  parsed every flight plus all of diag.csv just to count rows: 20k
  instructions at 21 flights, 145k at 500. Throw Trainer's `core.init` was
  80k at 440 throws (fixed in 2.1.3: 1k). Nice Flight's `core.init` was inside
  a pcall and the widget still never got created, so do not count on pcall
  to catch the abort. [NiceFlight 1.1.4]
- **Keep create tiny (< ~3k) whatever the log size.** create only resolves
  the folder, config and sources and starts a load; wakeup reads the log a
  slice at a time (Nice Flight: 30 lines per wakeup through a streamed
  line reader kept between wakeups, see 4b, < 10k per wakeup at 1000 flights). Screens
  show empty data and "loading" until it ends. Keep flight/throw detection
  running during the load: skipping it lost the flight-mode history and
  missed the first launch. Anything that reloads directly while a slice load
  is running (erase, seed, units) must cancel it first.
- **Count rows without parsing them**: `local _, n = string.gsub(text, "\n", "")`
  is a handful of VM instructions for any file size (C does the work).
  Parsing diag.csv just to count it cost ~15k at every boot.
- **Budget limits for every callback, not just paint**: create < ~3k,
  each wakeup < ~10-12k, each paint < ~12k app instructions, all measured on
  a large log (1000 flights / a season of throws + a full diag.csv), never on
  the demo seed. Anything per-row in create or paint grows until it breaks.
- **Budget: keep every paint under ~12-18k app instructions** on a realistic
  worst-case dataset (a season of data, not the demo seed).
- **Never read a file or scan the whole log in paint.** Throw Trainer's main
  screen rescanned the launch log a dozen times per frame (36k). One cached
  index pass keyed on the data's shape cut it to 10.8k. Nice Flight's Stats
  went 40k to 7k by filling accumulators at load time and on each new flight.
- **Cache on a revision counter** (`S.dataRev`, `S.version`), bumped where data
  changes, not recomputed every frame.
- **Move heavy geometry to wakeup.** Nice Flight's recap paints straight
  segments first and sets a pending flag; wakeup builds the curve and calls
  `lcd.invalidate()`. First recap paint 28k to 13k.
- **Gate repaints**: invalidate at most once a second plus on a state change
  (or input). Paint is expensive (hundreds of `drawLine` calls). [NiceFlight, FC2]
- **Cache resolved fonts** and other per-frame lookups. [NiceFlight]
- **Big seven-segment digits: few rectangles, built once.** Drawing each
  stroke from 2 px slices cost ~290 rectangles and ~5k instructions per frame.
  Use about three overlapping bands per stroke (a stepped taper), and cache
  the rectangle list per (text, x, y, height) so a repaint is one tight
  `drawFilledRectangle` loop. Nice Flight! Idle: 9.0k -> 3.4k. [NiceFlight 1.1.4]
- **Cache layout per canvas size**: anything solved by a loop (shrink a font
  or digit height until it fits) is computed once per (w, h), not per frame.
- **Cache parsed strings and derived rows** per data revision: never split a
  CSV field or rebuild a list (badge strings, Review Log rows) inside paint.
  Throw Trainer's Review Log rebuilt every row each paint (~16k at 440
  throws, growing with the log); 2.1.3 caches the rows on the log's
  revision key and rebuilds them in wakeup (`app.prepare`): 2.2k a paint.
- **Anything that changes the log during a slice load finishes the load
  first** (`ensureLoaded()` at the top of record/undo/erase/seed/addEvent),
  so nothing is appended to a half-loaded list and overwritten when the
  load ends. Spread one-pass-over-the-log steps (an index rebuild) over
  separate wakeups too: each is ~45 instructions a row. [TT 2.1.3]
- **Keep wakeup cheap per call too**: string compares every wakeup, file
  checks only on change; periodic housekeeping every few seconds, not every
  wakeup. [FC2, NiceFlight]
- **Test the budget in the harness**: count instructions with
  `debug.sethook(fn, "", 50)` per screen, AND for `core.init` (create) and the
  worst wakeup, and fail the build above a limit, on a large dataset (write
  1000 rows straight into the CSVs). Pin the harness clock to a fixed date:
  real-time clocks made tests fail when run near midnight. A pilot with a mixed install (old core.lua, new screen.lua)
  hit the old limit, so tell pilots to copy the whole folder.

## 4b. Lua RAM

- **Ethos kills Lua for "too much RAM".** An X20 Pro on 26.2.0 showed "Lua has
  used too much RAM, it has been killed" (2026-12-01) with Nice Flight!,
  Throw Trainer and Wingman 3.0 installed. The limit is not documented;
  assume the heap is shared by every script and keep each app small.
  [NiceFlight 1.1.5, TT 2.1.4]
- **Ethos runs every installed script's main.lua at power-up, on every
  model.** Modules loaded at the top of main.lua stay in RAM even on models
  without the widget: compiled code is ~200-250 KB per app (lupa, 64-bit;
  compiled size, not source size). Load them in the first create (or
  configure/menu) instead: it costs ~500-700 VM instructions. Try relative
  paths first, then `/scripts/<App>/` and `SCRIPTS:/<App>/`; paint a "failed
  to load" line and retry from wakeup every few seconds if they will not load.
- **Never hold a whole file.** Read 2 KB chunks with `f:read(2048)` and cut
  lines out of them (a short chunk is the end), keeping one chunk at a time;
  a slice load keeps that reader (and its open handle) between wakeups and
  must close it when the load restarts (model switch, init again). Counting
  rows: `gsub` per chunk, not over the file. The whole-file read held the
  text twice (chunks + concat) and a string per line.
- **Size the records you keep.** A table's hash part is a power of two sized
  from its constructor: 6 named fields cost 8 slots, 4 cost 4. Leave rare
  fields out of the constructor and set them only when present (Throw
  Trainer's launch rows: unit only when not "ft", seed only on sample rows).
  Do not keep per-row arrays for a recount you can do by reloading in wakeup
  (Nice Flight's climb-size change). Bound any list that is sorted and cut at
  the end of a load as it grows, not after.
- **Log RAM in the field.** One `mem` diag row per power-up with
  `collectgarbage("count")` after the log is in (it counts every script).

## 5. Time and debouncing

- **Use `os.time()`, never `os.clock()`.** `os.clock()` is CPU time and drifts
  from real time. [FC2, TT, Poker]
- **`os.time()` is whole seconds.** For sub-second holds (1/3 s relaunch, 1 s
  brake), count wakeups while the level holds instead of timing edges. [Poker]
- **A simulator time scale must tolerate steps > 1 s**, and only the flight
  clock should scale. [NiceFlight]

## 6. Input and events

- **A tap arrives as two `event()` calls**: category `EVT_TOUCH` (1), values
  `TOUCH_START` 16640, `TOUCH_END` 16641, `TOUCH_MOVE` 16642, `TOUCH_LONG` 16643.
  Act on `TOUCH_END` only and consume the other phases before any other gate.
  (The earlier "pair every two touches" fix desynced on a stray MOVE.) [TT, Poker]
- **Ethos drops a widget's focus on every RTN**, even a handled one, and after
  ~10 s idle. FS1-FS4 should act whenever the page is visible (painted within
  the last 2 s), not only while focused. Rotary and ENTER still need focus.
  Pilot's decision for all apps, 2026-09-17. [NiceFlight, TT]
- **Avoid `KEY_ENTER_LONG` in a System Tool**: there's a report that receiving
  it suspends all key input. Use ENTER-to-edit, then scroll. [Poker]
- **Every on-screen action must be reachable by wheel + ENTER, by tap and by FS
  key.** Check screens where the rotary is reserved for scrolling (DLG Poker's
  LOG had an unreachable BACK). Clamp scrolling to real content. [Poker]
- **Don't show a key that does nothing.** A placeholder reads as broken; hide
  it, or hide the whole row when nothing is actionable. [Poker]
- **Special functions on the model can switch screens** on every launch and
  pull the display off the widget. Check the model before blaming the code.
  [NiceFlight]
- **A tool's Lua state survives close.** `init()` won't run again; reset module
  UI state on `close()`. [Poker]

## 7. Layout and drawing

- **Measure text, never assume.** Use `lcd.getTextSize` for every gap. X14
  fonts are taller than the simulator's, and fixed gaps overlapped on the
  radio three times in DLG Poker. [Poker]
- **Known font facts**: `FONT_*` are sizes of one typeface (no monospace).
  Largest on the X14 is `FONT_XXL` at 47 px; draw segment digits for bigger
  numbers. Measured heights X14: S 20, M 25, L 28, XL 37. [Poker, NiceFlight]
- **Probe slot and screen sizes** on each radio (FCProbe/FCFonts). Check
  480x320 (Twin X Lite) as well as 800x480; Nice Flight's stats table collided
  there.
- **Copy palettes, don't reinvent them.** The apps share Throw Trainer's
  day/night palettes and badge component. `lcd.pen(DOTTED)` is confirmed; no
  DASHED constant is.
- **Hand-compute the worst case** (max rows, longest text) before adding
  chrome; a badge per row would have pushed DLG Poker's total off screen.

## 8. Settings (config) forms

- **The last rows must be focusable.** Static text can't take focus, and an
  Ethos form only scrolls to follow focus, so on a short screen the bottom rows
  were unreachable. Use `form.addTextButton` (press does nothing) for
  About/Version rows, and put the version in the panel title. Fixed in all four
  apps, 2026-11-11.
- **Use the native pickers** (`addSourceField`, `addSwitchField`,
  `addChoiceField`). There's no timer picker field.
- **Apply destructive actions when the page closes** (Undo, Erase): pick the
  option, then leave Settings, two deliberate steps. Avoid writing a file on
  every scroll step of a number field. [FC2]
- **Edits must take effect immediately.** DLG Poker's timer-name field didn't
  re-resolve until reboot. [Poker]
- **A widget's `configure` opens as soon as the widget is added**, which can
  look like the app launching on its settings. Nice Flight dropped `configure`
  and uses its own CFG key; Flight Counter keeps it and documents it.
- **Opening a form from a widget's own event handler is fragile.** It once
  crashed `wakeup()` and silently stopped capture. Verify on hardware over a
  real session. [TT]
- **Settings that belong to the model** (several widgets on one model): share
  one table, timestamp each save, newest wins at power-up. [FC2]

## 9. Testing

The ladder, cheapest first. Each rung caught bugs the one below missed.

1. **Syntax check isn't enough.** A dropped `local draw = {}` parsed fine and
   crashed on load on the X14. A function called above its local definition is
   a nil global at runtime but parses cleanly (forward-declare it). [Poker]
2. **lupa harness running the real code.** `pip3 install lupa`, then load the
   modules in main.lua's exact require order against mocked Ethos globals, and
   call init/wakeup/paint/event for every screen. Each repo has `harness/run.py`
   (DLG Poker: `run_tests.py`, sync `harness/core.lua` first). Add a test with
   every behavior change. Reset shared state between test sections; leftover
   state caused several false failures.
3. **Mocks must behave like the radio, not like the docs.** Reject bare
   constants where a Source is needed, don't create timers lazily, model
   `options` in Source identity, record drawn text so you can assert what was
   shown (a wrong badge doesn't throw), and inject storage failures, renames,
   clones and model switches. Remember the harness can't validate real file
   I/O semantics.
4. **SVG render harness** (`harness/render.py`): the real paint calls recorded
   as SVG, rasterised with headless Chrome. Look at it after any layout change,
   and use it for README screenshots. Fonts are approximate, so the result is
   about composition, not exact pixels.
5. **Instruction-count checks** per screen (see section 4).
6. **Replay real data.** Nice Flight's `harness/replay.py` runs real Ethos log
   CSVs through the core; `make_macros.py` turns logs into simulator macros,
   and `macro_check.py` runs those macros unmodified against the core.
7. **Simulator** (FrSky Suite, X14 and X20RS profiles, 1.6.7 and 26.1.2). Good
   for UI and flow, but it has diverged from hardware (timer start condition,
   font heights, sensor link timeouts: stream RSSI frames or sensors go "lost"
   within 0.25 s).
8. **Throwaway probe apps on the radio** for any API the docs leave open
   (PokerProbe, TimerProbe, Dial In, FCProbe, FCFonts, InstrProbe). One page
   per question, everything pcall'd, explicit VERDICT rows in a log file. Fold
   the findings into CLAUDE.md, then delete the probe (recoverable from git) or
   keep it under `tools/`.
9. **diag.csv as the field trouble log** in every app: boot (version, which
   sources resolved), each capture/refusal and why, telemetry lost/back, model
   switch, io/init/paint errors. Event-driven only, capped with slack, no
   commas in details. After a field test, read it first.
10. **Real hardware, real session.** Mark claims as "verified on hardware",
    "simulator only" or "unverified" in CLAUDE.md, and keep a FEEDBACK.md table
    (date, report, status, version) of what the pilot reported.

## 10. Release and packaging

- **FrSky Suite needs `ethos_lua_manifest.json` at the ZIP root** ("JSON is
  missing" otherwise), with the app folder at the ZIP root, not under
  `scripts/`. Fields: manifestVersion 1, name, key, version, folder, files
  (globs allowed, must include main.lua), optional introduction/releaseNotes.
  Only listed files are written and nothing is deleted. Never list a data file.
  Build and validate with `python3 tools/make_zip.py` (same script in every
  repo, rules read from FrSky Suite 2.0.1).
- **Manual install = copy the app folder into `scripts/`** on SD card or
  internal storage (whichever the radio uses), as a merge. Deleting the folder
  first takes the data with it.
- **Reboot after every install**: Ethos scans scripts only at boot.
- **Copy the whole folder.** A half-updated install (old core.lua, new
  screen.lua) caused a field crash.
- **Keep `core.VERSION` in step with the tag**; DLG Poker's About screen once
  reported 0.2 at v1.0.1.
- **Widget key max 7 characters.** A rewrite that changes storage gets a new
  folder and key (FlightCount2, `flcnt20`) so the old version is never touched.
  Remove the old widget from screens before deleting its folder, or Ethos shows
  "widget not found".
- **Sample/seed data is flagged** (a `seed` column) and purged on the first
  real event, so it can never bias real stats.

## 11. Working with the pilot

- Approved mockups are the spec; change the mockup before redesigning a screen.
- Don't promise what the radio can't do (monospace digits): check the API
  reference first.
- Record why every reversed decision was reversed (DLG Poker's relaunch logic
  went through five rounds); the next change otherwise undoes it.
