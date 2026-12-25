"""Syntax-check every ThrowTrn/*.lua file, then execute the mock-Ethos
harness (test.lua) against fresh copies in a scratch dir, so nothing in
the repo's own Files/ (or the simulator's) is ever touched.

    pip3 install lupa     # once; no system Lua needed
    python3 harness/run.py
"""
import os, shutil, sys, tempfile
import lupa.lua54 as lupa        # the radio runs Lua 5.4; plain lupa is 5.5

here = os.path.dirname(os.path.abspath(__file__))
src  = os.path.join(here, "..", "ThrowTrn")
files = ["main.lua", "core.lua", "draw.lua", "screen.lua", "config.lua"]

lua = lupa.LuaRuntime(unpack_returned_tuples=True)
check = lua.eval("function(s,n) local fn,e=load(s,n) if fn then return true,nil else return false,e end end")
bad = False
for f in files:
    ok, err = check(open(os.path.join(src, f), encoding="utf-8").read(), f)
    print(("syntax ok   " if ok else "SYNTAX ERR  ") + f, err or "")
    bad = bad or not ok
if bad:
    sys.exit(1)

run = tempfile.mkdtemp(prefix="tt_run_")
os.mkdir(os.path.join(run, "Files"))
for f in files:
    shutil.copy(os.path.join(src, f), run)
for f in ("test.lua", "storage_test.lua"):
    shutil.copy(os.path.join(here, f), run)
os.chdir(run)
# storage faults first: test.lua ends the process
src54 = open("storage_test.lua", encoding="utf-8").read()
if not lupa.LuaRuntime(unpack_returned_tuples=True).execute(src54):
    sys.exit(1)
lua.execute(open("test.lua", encoding="utf-8").read())
