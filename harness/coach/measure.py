"""Size, memory and speed of DLG Coach beside today's two apps, on this
computer (the pretend radio in env.lua, Lua 5.4). The radio's own figures
differ, but the proportions carry over.

    python3 harness/coach/measure.py [path to NiceFlt] [path to ThrowTrn]
"""
import os, sys
from concurrent.futures import ProcessPoolExecutor
import rig

args = [a for a in sys.argv[1:] if a[0] != "-"]
NF = args[0] if args else os.path.join(rig.ROOT, "..", "niceflight", "NiceFlt")
TT = args[1] if len(args) > 1 else os.path.join(rig.ROOT, "ThrowTrn")
DATA = open(os.path.join(rig.HERE, "season.lua"), encoding="utf-8").read()

LUA = r"""
local WHICH, N, FT = ...
KEEP = false
T0 = NOW
season(N, WHICH:find("coach") and "own" or "old")
if WHICH:find("coach") then
  put("imported.csv", "x\n")
  put("coach.csv", "mode," .. WHICH:sub(-2) .. "\nunits,ft\ntheme,2\nday," .. os.date("%Y%m%d", NOW) .. "\n")
end
local apps = {}
local function install(folder)
  BASE = "/scripts/" .. folder .. "/"
  assert(loadfile(BASE .. "main.lua"))().init()
  apps[#apps + 1] = { r = WIDGET, base = BASE }
end
local m0 = mem()
if WHICH == "tt" or WHICH == "both" then install("ThrowTrn") end
if WHICH == "nf" or WHICH == "both" then install("NiceFlt") end
if WHICH:find("coach") then install("DLGCoach") end
local out = { powerup = mem() - m0 }
collectgarbage("incremental")
local peak = 0
local function each(f) for _, a in ipairs(apps) do BASE = a.base; f(a) end peak = math.max(peak, collectgarbage("count") - m0) end
out.create = 0
each(function(a) local n; n, a.w = count(a.r.create); out.create = math.max(out.create, n) end)
out.loadtick, out.steady, out.paint = 0, 0, 0
local ticks = 0
local function sec(what, n)
  for _ = 1, n do
    NOW = NOW + 1
    for _ = 1, 10 do
      each(function(a)
        local before = CNT.inv
        local c = count(a.r.wakeup, a.w); ticks = ticks + 1
        if what then out[what] = math.max(out[what] or 0, c) end
        out.sum = (out.sum or 0) + c
        if CNT.inv > before then
          local p = count(a.r.paint, a.w)
          out.paint = math.max(out.paint, p); out.psum = (out.psum or 0) + p
        end
      end)
    end
  end
end
sec("loadtick", 60)
out.held = mem() - m0
out.loadpeak = peak
out.sum, out.psum = 0, 0
sec("steady", 20)
out.meanwake, out.meanpaint = out.sum / 200, out.psum / 200       -- per tenth of a second, all apps
SIM.fm, SIM.mom, SIM.peak, SIM.alt = 2, 100, 0, 0; sec("flight", 1)
SIM.fm, SIM.mom, SIM.peak, SIM.alt = 3, -100, 120, 120; sec("flight", 1)
SIM.fm = 0; sec("flight", 5); SIM.alt = 420; SIM.peak = 420; sec("flight", 30)
SIM.alt = 0; SIM.fm = 4; sec("flight", 4); SIM.fm = 0; sec("flight", 5)
out.peak = peak
out.flown = mem() - m0
return out
"""


def files_of(folder, src):
    return {f"/scripts/{folder}/{f}": open(os.path.join(src, f), encoding="utf-8").read()
            for f in os.listdir(src) if f.endswith(".lua")}


def one(job):
    which, n = job
    lua = rig.radio({})
    code = {**files_of("ThrowTrn", TT), **files_of("NiceFlt", NF), **files_of("DLGCoach", rig.SRC)}
    lua.globals().CODE = lua.table_from(code)
    lua.execute(DATA)
    out = lua.eval("function(src, ...) return assert(load(src))(...) end")(LUA, which, n)
    return which, n, dict(out)


def disk(*dirs):
    total = 0
    for d in dirs:
        for base, _, fs in os.walk(d):
            total += sum(os.path.getsize(os.path.join(base, f)) for f in fs if not f.endswith(".csv") and f[0] != ".")
    return total / 1024


if __name__ == "__main__":
    print("On the card, KB: Throw Trainer %.0f, Nice Flight! %.0f, both %.0f, DLG Coach %.0f"
          % (disk(TT), disk(NF), disk(TT, NF), disk(rig.SRC)))
    names = {"tt": "Throw Trainer alone", "nf": "Nice Flight! alone", "both": "both apps today",
             "coach-tt": "DLG Coach, Throw Trainer", "coach-nf": "DLG Coach, Nice Flight!"}
    jobs = [(w, n) for n in (0, 220, 1000, 5000) for w in names]
    keys = ["powerup", "held", "loadpeak", "peak", "create", "loadtick", "steady", "flight", "paint", "meanwake", "meanpaint"]
    print("%-28s %5s " % ("memory in KB, speed in steps", "rows") + " ".join("%9s" % k for k in keys))
    with ProcessPoolExecutor(4) as ex:
        for w, n, o in ex.map(one, jobs):
            print("%-28s %5d " % (names[w], n) + " ".join("%9.0f" % (o.get(k) or 0) for k in keys))
