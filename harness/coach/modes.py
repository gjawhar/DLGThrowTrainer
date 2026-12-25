"""Runs Throw Trainer's and Nice Flight!'s own test suites on DLG Coach's
copies of their code (tt_*.lua, nf_*.lua).   python3 harness/coach/modes.py"""
import os, shutil, sys, tempfile
from lupa.lua54 import LuaRuntime

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "..", "DLGCoach")
bad = 0
for mode, name in (("tt", "Throw Trainer"), ("nf", "Nice Flight!")):
    if len(sys.argv) > 1 and sys.argv[1] != mode:
        continue
    run = tempfile.mkdtemp(prefix="coach_" + mode)
    shutil.copytree(SRC, run, dirs_exist_ok=True)
    os.chdir(run)
    lua, out = LuaRuntime(unpack_returned_tuples=True), []
    def note(*a):
        out.append(" ".join(str(x) for x in a))
        if "-v" in sys.argv: print(out[-1], flush=True)
    lua.globals().print = note
    lua.execute("os.exit = function() end")
    try:
        lua.execute(open(os.path.join(HERE, mode + "_test.lua"), encoding="utf-8").read())
    except Exception as e:
        out.append("  FAIL stopped: " + str(e)[:600])
    fails = [l for l in out if "FAIL" in l and "FAILURE" not in l]
    ok = sum(l.startswith("  ok") for l in out)
    print(f"{name}: {ok} passed, {len(fails)} failed")
    print("\n".join(fails))
    bad += len(fails)
sys.exit(1 if bad else 0)
