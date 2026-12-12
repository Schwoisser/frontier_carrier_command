#!/usr/bin/env bash
# Full unit-test suite, green from a cold checkout.
#
#   tests/run_tests.sh              # import assets, then run every suite
#   tests/run_tests.sh --no-import  # skip the import (faster; only safe when
#                                   # no asset under assets/ has changed)
#
# Why the import step: `.godot/` is gitignored, so a fresh clone — or a pull
# that adds art — has no imported textures. The suite run alone then fails
# seven suites with "Failed loading resource" noise: the sprite and backdrop
# suites directly, and the suites that instance TacticalView by cascade
# (CampaignBattle, SectorSimDriver, SectorTransitions, CampaignMatch,
# Factions). None of those are real failures. `--import` is idempotent and
# cheap once the cache is warm, so it stays on by default.
#
# Exits with the runner's own code: 0 = all suites passed, 1 = a suite failed.
# Needs `godot` on PATH.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT" || exit 1

if [[ "${1:-}" == "--no-import" ]]; then
	shift
else
	IMPORT_LOG=$(mktemp "/tmp/fcc_import_XXXX.log")
	echo "[tests] importing assets (res://assets → .godot/imported)…"
	if ! timeout 600 godot --headless --import --path . > "$IMPORT_LOG" 2>&1; then
		echo "[tests] IMPORT FAILED — tail of $IMPORT_LOG:"
		tail -20 "$IMPORT_LOG"
		exit 1
	fi
	rm -f "$IMPORT_LOG"
fi

# A suite whose run() aborts on a GDScript runtime error still prints a PASS
# report and still exits 0 — the assertions after the abort simply never run.
# Tee the output and treat any SCRIPT ERROR as a failure, so a silently
# truncated suite cannot read as green.
OUT=$(mktemp "/tmp/fcc_tests_XXXX.log")
timeout 900 godot --headless --path . res://tests/TestRunner.tscn 2>&1 | tee "$OUT"
RC=${PIPESTATUS[0]}
if grep -q "SCRIPT ERROR" "$OUT"; then
	echo
	echo "[tests] FAILED — a suite hit a runtime script error (shown above);"
	echo "[tests] its remaining assertions never ran, so the report is incomplete."
	rm -f "$OUT"
	exit 1
fi
rm -f "$OUT"
exit $RC
