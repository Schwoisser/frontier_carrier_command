#!/usr/bin/env bash
# Multi-client lockstep match test. Launches one host plus N-1 guests, lets them
# play, then diffs every client's periodic state-hash log against the host's.
# Identical hash lines for every shared tick == the match stayed in lockstep.
#
#   tests/tools/mp_match_test.sh <mode> <players> [tag]
#   tests/tools/mp_match_test.sh 1v1  2
#   tests/tools/mp_match_test.sh 2v2  4
#   tests/tools/mp_match_test.sh 4v4  6
#   tests/tools/mp_match_test.sh coop 3
#   tests/tools/mp_match_test.sh campaign 2   # shared campaign, 2v2 seats + bots
#
# The processes start and stop a few hundred ms apart, so one log can carry a
# hash line or two past the point the other stopped. Only the common prefix
# (the first min(len) hash lines) is compared; a run where the logs disagree
# inside that prefix is a desync.
#
# Run from the project root. Needs `godot` on PATH.
set -uo pipefail
MODE=${1:-1v1}; N=${2:-2}; TAG=${3:-$MODE}
DIR=$(mktemp -d "/tmp/mpmatch_${TAG}_XXXX")
TOOL=res://tests/tools/MpMatchTest.gd

timeout 90 godot --headless --path . --script "$TOOL" -- host "$MODE" "$N" > "$DIR/0.log" 2>&1 &
sleep 2.5
for i in $(seq 1 $((N-1))); do
  timeout 90 godot --headless --path . --script "$TOOL" -- join > "$DIR/$i.log" 2>&1 &
  sleep 0.7
done
wait

echo "===== $TAG — $MODE, $N players ====="
ok=1
for i in $(seq 1 $((N-1))); do
  n0=$(grep -c HASH "$DIR/0.log"); ni=$(grep -c HASH "$DIR/$i.log")
  n=$(( n0 < ni ? n0 : ni ))
  if [ "$n" -eq 0 ]; then
    echo "  client $i: NO HASH LINES"; ok=0; continue
  fi
  if diff <(grep HASH "$DIR/0.log" | head -n "$n") <(grep HASH "$DIR/$i.log" | head -n "$n") >/dev/null; then
    echo "  client $i: hashes match host ($n shared lines)"
  else
    echo "  client $i: HASH MISMATCH"; ok=0
    diff <(grep HASH "$DIR/0.log" | head -n "$n") <(grep HASH "$DIR/$i.log" | head -n "$n") | head -6
  fi
done
echo "  hash lines compared: $(grep -c HASH "$DIR/0.log")"
echo "  desyncs: $(cat "$DIR"/*.log | grep -c DESYNC)"
echo "  engine errors: $(cat "$DIR"/*.log | grep -cE '^(ERROR|SCRIPT ERROR)')"
fails=$(cat "$DIR"/*.log | grep -c 'MPTEST\] FAIL')
echo "  harness failures: $fails"
grep -h "view up" "$DIR"/*.log | sed 's/^/  /'
if [ $ok -eq 1 ]; then echo "  => LOCKSTEP OK"; else echo "  => FAILED (logs in $DIR)"; exit 1; fi
rm -rf "$DIR"
