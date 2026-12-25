"""Makes every file call fail in turn, and cuts the power at every one, while a
session of throws (tt), of flights (nf) or of the whole app runs. Nothing saved
may be lost.    python3 harness/coach/storage.py [tt | nf | whole 1..4]"""
import os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "..", "DLGCoach")


PARTS = 4


def one(mode, part=0):
    from lupa.lua54 import LuaRuntime
    test = open(os.path.join(HERE, mode + "_storage_test.lua"), encoding="utf-8").read()
    run = tempfile.mkdtemp(prefix="coach_st_")
    shutil.copytree(SRC, run, dirs_exist_ok=True)
    os.chdir(run)
    out = []
    if mode == "tt":
        lua = LuaRuntime(unpack_returned_tuples=True)
    else:
        import rig
        lua = rig.radio()
        lua.globals().PART, lua.globals().PARTS = part, PARTS
    lua.globals().print = lambda *a: out.append(" ".join(str(x) for x in a))
    try:
        ok = lua.execute(test)
    except Exception as e:
        ok = False
        out.append("  FAIL stopped: " + str(e)[:800])
    print("\n".join(l for l in out if "-v" in sys.argv or "FAIL" in l or l.strip().startswith("storage:")))
    return 0 if ok else 1


if len(sys.argv) > 1 and sys.argv[1] in ("tt", "nf"):
    sys.exit(one(sys.argv[1]))
if len(sys.argv) > 1 and sys.argv[1] == "whole":
    sys.exit(one("whole", int(sys.argv[2])))
jobs = [subprocess.Popen([sys.executable, os.path.abspath(__file__)] + a)
        for a in [["tt"], ["nf"]] + [["whole", str(i + 1)] for i in range(PARTS)]]
sys.exit(1 if any([j.wait() for j in jobs]) else 0)
