# DLG Coach

Throw Trainer and Nice Flight! in one widget. Key `dlgcoch`, folder `DLGCoach`.
The approved mock-up is the spec; the two separate apps are not changed by it.

- **One question a day.** On the ground, the first time the radio is turned on
  that day. Launching without an answer opens the mode used last. Never asked in
  the air, nor in a cell under 440x240.
- **Switching later:** CFG (FS4 in both modes), first row. Asked for in the air it
  waits for the landing: nothing loads from the card in flight.
- **A setup change is sensed, marked by the next throw, and greys the earlier bars.**
  That is all: Throw Trainer's CHANGES page (revert, accept a baseline, adjust the
  rudder offset) is not here (Gihad, 2026-12-25), and FS3 is empty. Old rows from it
  still count and show in Review Log.
- **Both modes always record.** `tt_core.lua` and `nf_core.lua` run all the time;
  only the screens and drawing of the mode in use are loaded.
- **First start** copies what the two apps saved (`import.lua`). Their own files are
  only ever read. After that the apps don't share anything.

- **Nothing saved is ever rewritten** (`nf_diag.csv`/`tt_diag.csv` excepted). Undo,
  erase, a setting: each adds a line. What can't be saved yet waits in memory, is on
  screen, and is saved as soon as the card takes it; the status line says so.

| File | What it does |
| --- | --- |
| `main.lua` | registers the widget; loads `host.lua` in the first create |
| `host.lua` | loads the rest one file per wakeup; question, mode, units, theme, FS1-4 |
| `import.lua`, `ask.lua` | first-start copy; the daily question (both let go after use) |
| `files.lua` | every read and write of the card, one copy for both modes |
| `tt_*.lua`, `nf_*.lua` | the two modes, carried over from `ThrowTrn/` (2.1.5, a6f5998) and the Nice Flight! repository, edited here since |
| `settings.lua` | the one settings page |

Checks (`harness/coach/`, all in the "DLG Coach" workflow): `modes.py` (both apps' own
suites on the new code), `run.py` (question, switching, import), `storage.py` (a fault
and a power cut at every card access), `budget.py` (instruction limits), `screens.py`
(every screen against today's apps), `measure.py` (size, memory, speed), `render.py`
(pictures). `qa/sim/coach/run.py` flies it on the real firmware in FrSky's simulator.
Install ZIP: `python3 tools/make_coach_zip.py`.
