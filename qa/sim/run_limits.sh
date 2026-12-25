#!/usr/bin/env bash
# Does Ethos cut any callback off with a season of throws? For this version and,
# to compare, the one before (from git).
#   qa/sim/run_limits.sh <ethos-tools> <radio> <ethos version> <git ref or ""> <throws per set>
set -u
ET="$1"; RADIO="$2"; ETHOS="$3"; REF="$4"; PER="$5"
LABEL="${REF:-this}-$PER"
OUT="qa-out/limits-$LABEL"; ST="qa-card/limits-$LABEL"
rm -rf "$OUT" "$ST"; mkdir -p "$OUT" "$ST/scripts"
if [ -n "$REF" ]; then git archive "$REF" ThrowTrn | tar -x -C "$ST/scripts"; else cp -r ThrowTrn "$ST/scripts/"; fi
F="$ST/scripts/ThrowTrn/Files"; mkdir -p "$F"
python3 qa/sim/trace.py "$ST/scripts/ThrowTrn"
. qa/sim/sim.sh
start_sim
cmd getModelJson "$OUT/model.json" > /dev/null 2>&1
layout full_screen 1; quiet wait 4000
IFS=, read -r GID MID NAME < "$F/gliders.csv"
python3 qa/sim/card.py "$F" "$GID" "$MID" "QA PLANE" "$PER"
KEYAT=1; FROM=$(wc -l < "$OUT/sim.log")
quiet reload all; quiet press RTN; quiet wait 15000
AFTER=$(wc -l < "$OUT/sim.log")
focus; appkey REVIEW; quiet press RTN; quiet wait 1000
focus; appkey CHANGES; quiet press RTN; quiet wait 1000
focus; appkey MARK; appkey MARK
tally() { sed -E 's/^[0-9]+ +//' | grep -E "QA |Max instr" | sort | uniq -c | sort -rn | head -12; }
note "power-up:"; tail -n +"$FROM" "$OUT/sim.log" | head -n $((AFTER - FROM)) | tally >> "$OUT/summary.txt"
note "keys:"; tail -n +"$AFTER" "$OUT/sim.log" | tally >> "$OUT/summary.txt"
note "$(grep ',mem,' "$F/diag.csv" | tail -1 | cut -d, -f3-)"
note "events: $(tail -3 "$F/events.csv" | tr '\n' ';')"
[ -n "$REF" ] || ! grep -q "Max instructions" "$OUT/sim.log" || fail "Ethos cut a callback off"
[ -n "$REF" ] || grep -q '^#unmark' "$F/events.csv" || fail "the keys did not land"
stop_sim
finish "limits $LABEL"
