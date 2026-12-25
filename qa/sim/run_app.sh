#!/usr/bin/env bash
# The whole app on the FrSky simulator, driven through its keys, with a season of
# made-up throws and the card failing for real (files made unreadable on the host).
#   qa/sim/run_app.sh <ethos-tools> <radio> <ethos version>
set -u
ET="$1"; RADIO="$2"; ETHOS="$3"
OUT="qa-out/app-$RADIO"; ST="qa-card/app-$RADIO"
rm -rf "$OUT" "$ST"; mkdir -p "$OUT" "$ST/macros" "$ST/scripts"
cp -r ThrowTrn "$ST/scripts/"; mkdir -p "$ST/scripts/ThrowTrn/Files"
cp qa/sim/macros/*.lua "$ST/macros/"
F="$ST/scripts/ThrowTrn/Files"
. qa/sim/sim.sh
[ "$(id -u)" = 0 ] && { echo "run as a normal user: root can read any file"; exit 1; }
check() { if eval "$2"; then note "ok   $1"; else fail "$1"; fi; }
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
power_cycle() { savelog; quiet reload all; LOGPOS=0; quiet press RTN; quiet wait "${1:-9000}"; }
rows() { grep -vc '^#' "$F/$1"; }
same_start() { cmp -s -n "$(stat -c %s "$OUT/start-$1")" "$OUT/start-$1" "$F/$1"; }
untouched() { for f in gliders launches events config; do check "$1: $f.csv still starts with all it held" "same_start $f.csv"; done; }

step "a fresh card"
start_sim
cmd getModelJson "$OUT/model.json" > /dev/null 2>&1
layout full_screen 1
quiet wait 5000
shot 01-fresh
check "a fresh card gets a glider and sample throws" "[ -s '$F/gliders.csv' ] && [ \$(rows launches.csv) = 10 ]"
IFS=, read -r GID MID NAME < "$F/gliders.csv"
note "glider $GID, model id $MID"

step "a season of throws"
python3 qa/sim/card.py "$F" "$GID" "$MID" "QA PLANE"
for f in gliders launches events config; do cp "$F/$f.csv" "$OUT/start-$f.csv"; done
power_cycle
shot 02-season
check "loaded: the power-up was logged after set 40" "grep -q ',$GID,power,41,' '$F/events.csv'"
note "$(grep ',mem,' "$F/diag.csv" | tail -1)"
check "all 440 throws loaded" "grep ',mem,' '$F/diag.csv' | tail -1 | grep -q 'launches=440'"

step "MARK, then MARK again (cancel), then MARK and remove it in Review Log"
quiet press FS1; quiet wait 1500; quiet press FS1; quiet wait 1500
check "a cancelled mark is a line added" "[ \$(tail -1 '$F/events.csv' | cut -c1-8) = '#unmark,' ]"
quiet press FS1; quiet wait 1500; quiet press FS2; quiet wait 1500
quiet press ENTER; quiet wait 800; quiet press ENTER; quiet wait 1500
shot 03-review-log
check "a mark removed in Review Log is a line added" "[ \$(grep -c '^#unmark,' '$F/events.csv') = 2 ]"
quiet press RTN
untouched "after undo"

step "the log can't be read at power-up"
chmod 000 "$F/launches.csv"
power_cycle 12000
shot 04-log-unreadable
check "nothing new was made of it" "[ \$(rows gliders.csv) = 2 ] && [ -z \"\$(grep seed '$F/launches.csv' 2>/dev/null)\" ]"
check "and the trouble log says so" "grep -q 'io_error,read launches' '$F/diag.csv'"
quiet press FS2; quiet wait 1500; shot 05-log-unreadable-review; quiet press RTN
chmod 644 "$F/launches.csv"; quiet wait 4000
shot 06-log-back
check "it loads by itself when the file is back" "grep -q 'io_back,read throws' '$F/diag.csv'"

step "the glider list can't be read at power-up"
chmod 000 "$F/gliders.csv"
power_cycle 14000
shot 07-gliders-unreadable
chmod 644 "$F/gliders.csv"; quiet wait 4000
check "no new glider" "[ \$(rows gliders.csv) = 2 ]"
shot 08-gliders-back

step "the marks can't be written"
chmod 444 "$F/events.csv"
quiet press FS1; quiet wait 4000
shot 09-cant-save
N=$(rows events.csv)
chmod 644 "$F/events.csv"; quiet wait 3500
check "the mark is saved when the card works again" "[ \$(rows events.csv) = $((N + 1)) ]"
shot 10-saved
untouched "after the faults"

step "the simulator killed while it runs, then on again"
kill -9 $SIM; wait $SIM 2>/dev/null
start_sim; quiet wait 9000
shot 11-after-kill
check "still two gliders" "[ \$(rows gliders.csv) = 2 ]"
untouched "after the kill"

step "erase and samples, in the app's own core on this firmware"
layout 1x2 2; shot 12-half
chmod 000 "$F/launches.csv"; power_cycle 12000; shot 13-half-unreadable; chmod 644 "$F/launches.csv"; quiet wait 3000
macro qa_core
grep "QA core" "$OUT/log.txt" | tee -a "$OUT/summary.txt"
check "core macro finished without an error" "grep -q 'QA core done' '$OUT/log.txt' && ! grep -q 'QA core FAIL' '$OUT/log.txt'"
untouched "at the end"
savelog
check "no script error" "! grep -qE 'attempt to|stack traceback|\.lua:[0-9]+:|failed to load' '$OUT/log.txt'"
check "no instruction limit hit" "! grep -q 'Max instructions' '$OUT/log.txt'"
grep -E 'attempt to|\.lua:[0-9]+:|Max instructions' "$OUT/log.txt" | head -5 >> "$OUT/summary.txt"
note "last trouble rows: $(tail -12 "$F/diag.csv" | tr '\n' ';')"
stop_sim
finish "app on $RADIO, Ethos $ETHOS"
