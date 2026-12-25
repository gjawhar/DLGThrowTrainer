"""Instruction limits.   python3 harness/coach/budget.py"""
import os, sys
import rig

lua = rig.radio()
for f in ("season.lua", "budget_test.lua"):
    out = lua.execute(open(os.path.join(rig.HERE, f), encoding="utf-8").read())
sys.exit(1 if out else 0)
