"""Builds the DLG Coach install ZIP for FrSky Suite, with the same rules and
checks as make_zip.py. Name, key, folder and version are read from
DLGCoach/main.lua of the ref it builds from, so they can't disagree.

    python3 tools/make_coach_zip.py [ref, default HEAD] [out.zip]
"""
import os, re, sys
import make_zip as mz


def build(ref="HEAD", out=None):
    app = dict(re.findall(r'(\w+) = "([^"]*)"', re.search(r"local APP = {(.*?)}", mz.git("show", ref + ":DLGCoach/main.lua"), re.S)[1]))
    assert app["FOLDER"] == "DLGCoach" and len(app["KEY"]) <= 7, app
    mz.FOLDER, mz.KEY, mz.NAME, mz.PREFIX = app["FOLDER"], app["KEY"], app["NAME"], "DLGCoach"
    mz.INTRO = ("Throw Trainer and Nice Flight! in one app. It asks which one to show on the first flight of the day, "
                "records every throw and flight for both, and copies what the two apps have already saved. "
                "Needs Mike Shellim's DLG for Ethos template and an Altitude sensor.")
    return mz.build(ref, app["VERSION"], out)


if __name__ == "__main__":
    a = sys.argv[1:]
    out, ref, names, problems = build(a[0] if a else "HEAD", os.path.abspath(a[1]) if len(a) > 1 else None)
    print("%s  (built from %s)" % (out, ref))
    for n in names:
        print("  ", n)
    print("FrSky Suite manifest check:", "OK, installable" if not problems else "PROBLEMS: " + "; ".join(problems))
    sys.exit(1 if problems else 0)
