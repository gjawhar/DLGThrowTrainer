"""Loads DLG Coach (or a changed copy of it) onto the pretend radio in env.lua."""
import os
from lupa.lua54 import LuaRuntime

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
SRC = os.path.join(ROOT, "DLGCoach")


def code(src=SRC):
    return {f: open(os.path.join(src, f), encoding="utf-8").read()
            for f in sorted(os.listdir(src)) if f.endswith(".lua")}


def radio(files=None):
    lua = LuaRuntime(unpack_returned_tuples=True, encoding="utf-8")
    files = files or code()
    lua.globals().CODE = lua.table_from({"/scripts/DLGCoach/" + k: v for k, v in files.items()})
    lua.execute(open(os.path.join(HERE, "env.lua"), encoding="utf-8").read())
    return lua
