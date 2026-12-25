"""DLG Coach on FrSky's Ethos simulator (the radio's real firmware), with a
made-up model and made-up data. Needs Node 18+, lupa and pillow.

    python3 qa/sim/coach/run.py <ethos-tools> <radio> <ethos version> <what> [NiceFlt folder]

what: coach = DLG Coach's first start on a card with the two apps' files: the
      copying, the question, a flight, switching, a switch asked for in the air,
      a restart. tt / nf / both = today's apps, for the memory comparison.
"""
import glob, json, os, re, shutil, subprocess, sys, time

ET, RADIO, ETHOS, WHAT = sys.argv[1:5]
NICE = sys.argv[5] if len(sys.argv) > 5 else None
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
sys.path.insert(0, os.path.join(ROOT, "harness", "coach"))
OUT, CARD = os.path.abspath("qa-out/" + WHAT), os.path.abspath("qa-card/" + WHAT)
RUN = ["node", os.path.join(ET, "simulation", "run_wasm.js")]
PORT = "8766"
notes, fails = [], []


def note(t): print(t, flush=True); notes.append(str(t))
def check(ok, what):
    note(("ok    " if ok else "FAIL  ") + what)
    if not ok: fails.append(what)


def cmd(*a, timeout=200):
    p = subprocess.run([*RUN, *map(str, a), "--port", PORT], capture_output=True, text=True, timeout=timeout)
    try: return json.loads(p.stdout)
    except ValueError: return {"raw": p.stdout[-300:] + p.stderr[-300:]}


def season(rows):
    import rig
    lua = rig.radio({})
    lua.execute(open(os.path.join(ROOT, "harness", "coach", "season.lua")).read())
    lua.globals().season(rows, "old")
    for p, text in dict(lua.globals().FS.files).items():
        q = CARD + p
        os.makedirs(os.path.dirname(q), exist_ok=True)
        # the simulator's first model has receiver 0
        open(q, "w").write(text.replace("G1,0|1,", "G1,0|0,") if p.endswith("gliders.csv") else text)


def read(path):
    try: return open(CARD + path, encoding="utf-8", errors="replace").read()
    except OSError: return None


def rows(text): return [l for l in (text or "").split("\n") if l and l[0] != "#"]


MORE = {}                                   # per sensor: the extra fields its kind has


def model(base, widgets, layout, only=None):
    m = json.loads(json.dumps(base))
    ref = lambda c, n: {"category": c, "member": n}
    def ls(name, source):
        return {"key": "gt", "name": name, "comment": "", "values": [source, 50], "negative": False,
                "activeCondition": ref("always_on", 0),    # null means never
                "delayOn": 0, "delayOff": 0, "minDuration": 0, "maxDuration": 0, "confirmOn": False, "confirmOff": False, "checkInterval": 0}
    m["name"] = "Bull Nose"
    # a second press of FS4 is only a new press on switches that spring back
    if "functionSwitches" in m: m["functionSwitches"].update(config="multi_moment_switches", state=0)
    # the sticks work the made-up plane: 0 launch button, 1 Zoom, 2 Landing; SD-SF stay off
    m["logicSwitches"] = [ls(n, ref(c, i)) for n, c, i in
                          (("MOM_LAUNCH", "analog", 0), ("ZOOM_MODE", "analog", 1), ("LANDING_MODE", "analog", 2),
                           ("ALT_CALL", "switch", 3), ("RXBAT_LOW", "switch", 4), ("SPEED", "switch", 5))]
    first = m["flightModes"][0]
    m["flightModes"] = [dict(first, name="Cruise")] + [
        dict(first, key=i, name=n, activeCondition=ref("logic_switch", s)) for i, n, s in
        ((1, "Speed", 5), (2, "Launch", 0), (3, "Zoom", 1), (4, "Landing", 2))]
    m["vars"] = [{"key": 0, "name": "V_RudOffset", "comment": "", "values": {"defaultValue": 0, "rates": []}, "min": -1000, "max": 1000, "actions": []}]
    def sensor(name, app, unit, dec):
        return {"key": {"type": "sport", "module": 0, "band": 0, "rx": 0, "physId": 0x1A, "appId": app, "subId": 0}, "name": name, "displayUnit": unit,
                "displayDecimals": dec, "writeLogs": False, "resetCondition": ref("logic_switch", 0) if name == "Altitude" else None, **MORE.get(name, {})}
    m["telemetry"] = {"competition": False, "sensors": [sensor(*x) for x in
                                          (("Altitude", 0x0100, UNITS["ft"], 0), ("RxBatt", 0xF104, UNITS["V"], 2)) if only in (None, x[0])]}
    m["screens"] = [{"key": layout, "widgets": [{"key": k, "title": False} for k in widgets]}]
    return m


UNITS = {"ft": 14, "V": 2}
CLOCK = {"n": 0}


def macro(part, timeout=400):
    CLOCK["n"] += 1
    text = 'PART = "%s"\n' % part + open(os.path.join(ROOT, "qa/sim/coach/fly.lua"), encoding="utf-8").read()
    os.makedirs(CARD + "/macros", exist_ok=True)
    open(CARD + "/macros/fly.lua", "w").write(text)
    r = cmd("startMacro", "/macros/fly.lua", timeout * 1000, timeout=timeout + 30)
    log(); note("macro %s: %s" % (part, json.dumps(r)[:200]))


LOG, POS = [], [0]


def log():
    for _ in range(20):
        d = cmd("getLog", POS[0])
        ls = [l if isinstance(l, str) else l.get("text", json.dumps(l)) for l in d.get("lines") or []]
        LOG.extend(ls)
        POS[0] = d.get("next", POS[0])
        if not d.get("more"): break


def settle(): cmd("press", "ENTER"); time.sleep(1); cmd("press", "RTN"); time.sleep(1)


shutil.rmtree(OUT, ignore_errors=True); shutil.rmtree(CARD, ignore_errors=True)
os.makedirs(OUT); os.makedirs(CARD + "/scripts"); os.makedirs(CARD + "/documents")
season(1000)
before = {p: open(p, "rb").read() for p in glob.glob(CARD + "/scripts/*/Files/*.csv")}
apps = {"coach": ["DLGCoach"], "tt": ["ThrowTrn"], "nf": ["NiceFlt"], "both": ["ThrowTrn", "NiceFlt"]}[WHAT]
for a in apps:
    shutil.copytree(NICE if a == "NiceFlt" else os.path.join(ROOT, a), CARD + "/scripts/" + a, dirs_exist_ok=True)
KEY = {"DLGCoach": "dlgcoch", "ThrowTrn": "thrwtrn", "NiceFlt": "niceflt"}

sim = subprocess.Popen([*RUN, "--radio", RADIO, "--release", ETHOS, "--root-directory", CARD, "--serve", "--port", PORT, "--shots-dir", OUT],
                       stdout=open(OUT + "/sim.log", "w"), stderr=subprocess.STDOUT)
try:
    for _ in range(90):
        if cmd("status").get("ok"): break
        if sim.poll() is not None: break
        time.sleep(3)
    else: check(False, "the simulator starts")
    time.sleep(4)
    cmd("touch", 560, 282); time.sleep(2); cmd("press", "RTN")
    info = cmd("getInformation"); note(json.dumps(info)[:200])
    check(ETHOS in json.dumps(info), "it is Ethos " + ETHOS)
    cmd("reload", "all"); settle()
    cmd("getModelJson", OUT + "/base.json")
    base = json.load(open(OUT + "/base.json")); base = base.get("model", base)
    note("base: " + json.dumps({k: base.get(k) for k in ("flightModes", "logicSwitches", "vars", "telemetry", "functionSwitches", "screens")})[:1500])

    def apply(widgets, layout):
        json.dump(model(base, widgets, layout), open(OUT + "/model.json", "w"))
        r = cmd("applyModelJson", OUT + "/model.json"); note("model: " + json.dumps(r)[:300])
        cmd("wait", 3000); settle()

    # a sensor's kind decides which extra fields it must have: the firmware names them one by one
    for name in ("Altitude", "RxBatt"):
        extra, last = MORE.setdefault(name, {}), None
        for _ in range(24):
            json.dump(model(base, ["none"], "full_screen", name), open(OUT + "/try.json", "w"))
            r = cmd("applyModelJson", OUT + "/try.json")
            if r.get("ok"): break
            missing = re.search(r"key '(\w+)' not found", str(r.get("error")))
            kind = re.search(r"type must be (\w+)", str(r.get("error")))
            if missing: last = missing[1]; extra[last] = {"ratio": 132}.get(last, 0)
            elif kind and last: extra[last] = {"boolean": False, "string": "", "array": [], "object": {}}.get(kind[1], 0)
            else: break
        note(name + " fields " + json.dumps(extra) + ": " + json.dumps(r)[:200])
    log(); LOG.clear()                      # those refusals are this script's own

    def saved_mode():                             # coach.csv is a list of changes: the last row counts
        return (re.findall(r"^mode,(\w+)", read("/scripts/DLGCoach/Files/coach.csv") or "", re.M) or [None])[-1]

    if WHAT == "coach":
        apply([KEY["DLGCoach"]], "full_screen")
        macro("start")
        F = "/scripts/DLGCoach/Files/"
        check(read(F + "imported.csv") is not None, "the first start finished copying: " + str(read(F + "imported.csv")))
        for app, mode, names in (("ThrowTrn", "tt", ("launches", "events", "gliders")), ("NiceFlt", "nf", ("flights", "badges"))):
            for n in names:
                old, new = read(f"/scripts/{app}/Files/{n}.csv"), read(F + f"{mode}_{n}.csv") or ""
                check(new.startswith(old), f"{app} {n}.csv was copied whole ({len(old)} bytes, now {len(new)})")
        nf0, tt0 = len(rows(read(F + "nf_flights.csv"))), len(rows(read(F + "tt_launches.csv")))
        ev = len(rows(read(F + "tt_events.csv")))
        macro("pick flight")
        nf1, tt1 = len(rows(read(F + "nf_flights.csv"))), len(rows(read(F + "tt_launches.csv")))
        note("last flight: " + str((rows(read(F + "nf_flights.csv")) or [""])[-1]) + "   last throw: " + str((rows(read(F + "tt_launches.csv")) or [""])[-1]))
        check(nf1 == nf0 + 1 and tt1 == tt0 + 1, f"one flight in both logs (flights {nf0}->{nf1}, throws {tt0}->{tt1})")
        check(saved_mode() == "nf", "the question's answer is saved")
        macro("switch")
        check(saved_mode() == "tt", "settings switch to Throw Trainer")
        macro("change")
        new = rows(read(F + "tt_events.csv"))[ev:]
        check(len(new) == 1 and re.search(r",setup,\d+,,,12(\.0)?,", new[0]), "a setup change is marked by the next throw: " + str(new))
        ev, nf1, tt1 = ev + len(new), len(rows(read(F + "nf_flights.csv"))), len(rows(read(F + "tt_launches.csv")))
        macro("inair")
        check(len(rows(read(F + "tt_events.csv"))) == ev, "no setup change marked by an ENTER too many")
        check(saved_mode() == "nf", "a switch asked for in the air happens after landing")
        nf2, tt2 = len(rows(read(F + "nf_flights.csv"))), len(rows(read(F + "tt_launches.csv")))
        check(nf2 == nf1 + 1 and tt2 == tt1 + 1, f"and that flight is in both logs ({nf2}, {tt2})")
        cmd("reload", "all"); settle(); macro("again")
        check(saved_mode() == "nf", "a restart keeps the mode")
        apply([KEY["DLGCoach"]] * 2, "2x1"); macro("half")
        changed = [os.path.relpath(p, CARD) for p, b in before.items() if open(p, "rb").read() != b]
        check(not changed, "the old apps' files are untouched " + str(changed))
        for m in ("tt", "nf"):
            d = read(F + m + "_diag.csv") or ""
            note(m + " trouble log: " + " / ".join(d.split("\n")[-26:]))
            check(not re.search(r",(painterr|init_error|io_error)", d), m + " trouble log has no errors")
    else:
        apply([KEY[a] for a in apps], "full_screen" if len(apps) == 1 else "2x1")
        macro("idle")
        for a in apps: note(a + " log: " + " / ".join((read(f"/scripts/{a}/Files/diag.csv") or "").split("\n")[-8:]))
    log()
finally:
    cmd("quit"); sim.wait(30)
for l in LOG:
    if "QA coach" in l: note(l)
bad = [l for l in LOG if re.search(r"attempt to|stack traceback|\.lua:\d+:|Max instructions|too much RAM|rror", l)]
if WHAT == "coach": check(not bad, "no script errors in the radio's log " + " / ".join(bad[:6])[:900])
else: note("today's app, for comparison only: %d script errors %s" % (len(bad), " / ".join(bad[:6])[:900]))
for p in glob.glob(CARD + "/documents/*.png"): shutil.copy(p, OUT)
text = "\n".join(notes)
open(OUT + "/summary.txt", "w").write(text)
text = text.replace("%", "%25").replace("\n", " || ")
for i in range(0, min(len(text), 27000), 3000): print("::notice title=%s %d::%s" % (WHAT, i // 3000 + 1, text[i:i + 3000]))
if fails:
    print("::error title=%s::%s" % (WHAT, "; ".join(fails)[:900])); sys.exit(1)
