"""DLG Coach's own checks on the pretend radio.   python3 harness/coach/run.py"""
import sys, os
import rig

lua = rig.radio()
lua.execute(open(os.path.join(rig.HERE, "season.lua"), encoding="utf-8").read())
sys.exit(1 if lua.execute(open(os.path.join(rig.HERE, "coach_test.lua"), encoding="utf-8").read()) else 0)
