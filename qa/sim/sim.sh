# Shared by the simulator runs (sourced): starts FrSky's simulator on a card folder.
#   ET = ethos-tools folder, RADIO, ETHOS = exact Ethos version, ST = card, OUT = results
RUN="node $ET/simulation/run_wasm.js"
PORT="${PORT:-8766}"
FAILS=""
step() { echo "== $*"; }
note() { echo "$*"; echo "$*" >> "$OUT/summary.txt"; }
cmd()  { $RUN "$@" --port $PORT; }
quiet() { cmd "$@" > /dev/null 2>&1; }
fail() { note "FAIL $*"; FAILS="$FAILS [$*]"; }
start_sim() {
  $RUN --radio "$RADIO" --release "$ETHOS" --root-directory "$ST" --serve --port $PORT --shots-dir "$OUT" > "$OUT/sim.log" 2>&1 &
  SIM=$!
  local up=0
  for _ in $(seq 1 90); do
    if cmd status > "$OUT/status.json" 2>/dev/null && grep -q '"ok": *true' "$OUT/status.json"; then up=1; break; fi
    kill -0 $SIM 2>/dev/null || break
    sleep 3
  done
  [ $up = 1 ] || { note "did not start: $(tail -c 500 "$OUT/sim.log" | tr '\n' ' ')"; echo "::error title=simulator::did not start"; exit 1; }
  sleep 4
  quiet touch 560 282; sleep 2                    # language question on an empty card
  quiet press RTN
  quiet reload all
  quiet press ENTER; sleep 1; quiet press RTN; sleep 1
  cmd getInformation > "$OUT/info.json" 2>&1
  note "$(tr -d '\n' < "$OUT/info.json" | head -c 300)"
  grep -q "$ETHOS" "$OUT/info.json" || fail "simulator is not Ethos $ETHOS"
}
stop_sim() { quiet quit; wait $SIM 2>/dev/null; }
shot() { quiet resetBacklightTimer; quiet wait 1500; quiet screenshot "$OUT/$1.png"; quiet wait 500; quiet screenshot "$OUT/$1.png"; }
macro() { cmd startMacro "/macros/$1.lua" "${2:-120000}" > "$OUT/$1.json" 2>&1; quiet wait 1000; savelog "$1"; }
LOGPOS=0
savelog() {   # every new log line since the last call, appended to log.txt
  LOGPOS=$(cmd getLog $LOGPOS 2>/dev/null | python3 -c '
import json, sys
try: d = json.load(sys.stdin)
except Exception: d = {}
with open(sys.argv[1], "a") as f:
    for l in d.get("lines") or d.get("log") or []:
        f.write((l if isinstance(l, str) else l.get("text") or json.dumps(l)) + "\n")
print(d.get("next", sys.argv[2]))' "$OUT/log.txt" "$LOGPOS")
}
finish() {   # notes for the cloud, which can read annotations but not downloads
  python3 - "$OUT" "$1" <<'PY'
import sys
t = open(sys.argv[1] + "/summary.txt").read().replace("%", "%25").replace("\n", " || ")
for i in range(0, min(len(t), 27000), 3000):
    print("::notice title=%s %d::%s" % (sys.argv[2], i // 3000 + 1, t[i:i + 3000]))
PY
  if [ -n "$FAILS" ]; then echo "::error title=$1::failed:$FAILS"; exit 1; fi
}
