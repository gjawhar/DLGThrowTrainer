"""Compares every screen of DLG Coach with today's two apps, drawing call by
drawing call. Two differences are expected and left out: CFG and CHANGES change
places in Throw Trainer mode (approved in the mock-up), and the made-up first
throws carry the second they were made, which is 2 s later here.

    python3 harness/coach/screens.py [-v] [NiceFlt] [ThrowTrn]
"""
import collections, difflib, os, re, sys
from concurrent.futures import ProcessPoolExecutor
import rig, measure

HERE = rig.HERE


def draw(job):
    which, mode, n = job
    lua = rig.radio({})
    lua.globals().CODE = lua.table_from({**measure.files_of("ThrowTrn", measure.TT), **measure.files_of("NiceFlt", measure.NF),
                                         **measure.files_of("DLGCoach", rig.SRC)})
    lua.execute(measure.DATA)
    src = open(os.path.join(HERE, "screens.lua"), encoding="utf-8").read()
    return dict(lua.eval("function(src, ...) return assert(load(src, '@screens.lua'))(...) end")(src, which, mode, n))


if __name__ == "__main__":
    failed, swap = 0, re.compile(r"^drawText [\d.]+ 6\.0 (CFG|CHANGES)$")
    verbose = "-v" in sys.argv
    jobs = [(w, m, n) for m in ("tt", "nf") for n in (0, 60) for w in ("today", "coach")]
    with ProcessPoolExecutor(4) as ex:
        got = dict(zip(jobs, ex.map(draw, jobs)))
    for m in ("tt", "nf"):
        for n in (0, 60):
            a, b = got["today", m, n], got["coach", m, n]
            assert a.keys() == b.keys()
            kinds = collections.defaultdict(list)
            for k in a:
                if m == "tt":
                    for side in (a, b):
                        side[k] = "\n".join(re.sub(r"\d\d:\d\d:\d\d", "TIME", l) if n == 0 else l
                                            for l in side[k].split("\n") if not swap.match(l))
                d = [l for l in difflib.unified_diff(a[k].split("\n"), b[k].split("\n"), lineterm="", n=0) if l[:3] not in ("---", "+++") and l[:2] != "@@"]
                kinds["\n".join(d)].append(k)
            same = kinds.pop("", [])
            print(f"{m} {n} rows: {len(same)} of {len(a)} screens drawn exactly the same")
            failed += len(a) - len(same)
            for d, ks in list(kinds.items())[:None if verbose else 12]:
                print("  ", len(ks), "screens, e.g.", ks[0]); print("\n".join("      " + l for l in d.split("\n")[:30 if verbose else 10]))
    sys.exit(1 if failed else 0)
