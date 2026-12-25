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
  $RUN --radio "$RADIO" --release "$ETHOS" --root-directory "$ST" --serve --port $PORT --shots-dir "$OUT" >> "$OUT/sim.log" 2>&1 &
  SIM=$!
  local up=0
  for _ in $(seq 1 90); do
    if cmd status > "$OUT/status.json" 2>/dev/null && grep -q '"ok": *true' "$OUT/status.json"; then up=1; break; fi
    kill -0 $SIM 2>/dev/null || break
    sleep 3
  done
  [ $up = 1 ] || { note "did not start: $(tail -c 500 "$OUT/sim.log" | tr '\n' ' ')"; echo "::error title=simulator::did not start"; exit 1; }
  sleep 4
  # the language question on an empty card (OK is at 70 %, 58 % of the screen)
  quiet touch 560 282; sleep 1; quiet touch 454 210; sleep 1; quiet press ENTER; sleep 1
  quiet press RTN
  quiet reload all
  quiet press ENTER; sleep 1; quiet press RTN; sleep 1
  cmd getInformation > "$OUT/info.json" 2>&1
  note "$(tr -d '\n' < "$OUT/info.json" | head -c 300)"
  grep -q "$ETHOS" "$OUT/info.json" || fail "simulator is not Ethos $ETHOS"
}
stop_sim() { quiet quit; wait $SIM 2>/dev/null; }
shot() { quiet resetBacklightTimer; quiet wait 1500; quiet screenshot "$OUT/$1.png"; quiet wait 500; quiet screenshot "$OUT/$1.png"; }
layout() {
  python3 - "$OUT/model.json" "$OUT/model-$1.json" "$1" "$2" <<'PY'
import json, sys
m = json.load(open(sys.argv[1])); m = m.get("model", m)
m["name"] = "QA PLANE"
m["screens"] = [{"key": sys.argv[3], "widgets": [{"key": "thrwtrn", "title": False}] * int(sys.argv[4])}]
json.dump(m, open(sys.argv[2], "w"))
PY
  cmd applyModelJson "$OUT/model-$1.json" > "$OUT/apply-$1.json" 2>&1
  note "layout $1: $(tr -d '\n' < "$OUT/apply-$1.json" | head -c 120)"
  quiet wait 5000
}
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
# tap X Y, in percent of the screen
tap() {
  read -r W H < <(python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["displays"]["main"]; print(d["width"], d["height"])' "$OUT/info.json")
  quiet touch $((W * $1 / 100)) $((H * $2 / 100)) 80; quiet wait 1500
}
# Ethos hands a widget taps only while it has focus: the first tap gives it that,
# and RTN takes it away again.
# The X14 has no touch screen: there ENTER gives focus and the wheel picks the key.
KEYAT=1
focus() { if [ "$RADIO" = X14 ]; then quiet press ENTER; quiet wait 1500; else tap 50 75; fi; }
appkey() {   # appkey MARK|REVIEW|CHANGES: a key of the app's row, full screen
  local n x
  case "$1" in MARK) n=1; x=13;; REVIEW) n=2; x=42;; CHANGES) n=4; x=87;; esac
  if [ "$RADIO" != X14 ]; then tap $x 23; return; fi
  [ $n = $KEYAT ] || quiet turnRotaryEncoder $((n - KEYAT)); KEYAT=$n
  quiet wait 500; quiet press ENTER; quiet wait 1500
}
