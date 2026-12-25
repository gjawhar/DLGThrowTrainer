#!/usr/bin/env bash
# What Ethos's file calls return, on the FrSky simulator.
#   qa/sim/run_files.sh <ethos-tools> <radio> <ethos version>
set -u
ET="$1"; RADIO="$2"; ETHOS="$3"
OUT="qa-out/files"; ST="qa-card/files"
rm -rf "$OUT" "$ST"; mkdir -p "$OUT" "$ST/macros" "$ST/scripts/ThrowTrn/Files"
cp qa/sim/macros/*.lua "$ST/macros/"
. qa/sim/sim.sh
start_sim
macro qa_files
grep "QA file" "$OUT/log.txt" >> "$OUT/summary.txt" || cat "$OUT/qa_files.json" >> "$OUT/summary.txt"
grep -q "QA file done" "$OUT/log.txt" || fail "the macro did not finish"
stop_sim
finish "file calls on Ethos $ETHOS"
