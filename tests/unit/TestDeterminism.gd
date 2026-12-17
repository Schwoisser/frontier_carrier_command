extends "res://tests/TestBase.gd"

# ── Replay determinism + golden-hash baseline ───────────────────────────────
#
# This suite runs TWO INDEPENDENT CHECKS over the same replay harness. They
# catch different bugs and neither replaces the other:
#
#   A. SAME CODE, TWICE (_compare). Replay one (seed, command log) twice in this
#      process and require identical checkpoint hashes. Proves the sim reads
#      nothing unshared.
#   B. SAME CODE vs A RECORDED BASELINE (_assert_golden). Replay the pinned
#      scenarios and compare against hashes recorded BEFORE a refactor, stored
#      in tests/fixtures/determinism_golden.json. Proves a refactor did not
#      CHANGE the sim's results — which check A cannot see, because a changed
#      result is identical in both of its runs. This is the gate RefactorPlan
#      item 0.1 asks for; every Phase 4 extraction is unverified without it.
#
# What A proves. Lockstep desyncs when the simulation reads ANYTHING that is not
# shared between peers — wall-clock time, an unseeded global randf()/randi(), an
# rng.randomize(), a render-frame counter, hover/selection state. Every one of
# those also varies between two runs in the SAME process, so replaying an
# identical (seed, command log) pair twice and comparing the canonical state
# hash catches the whole class. It is the cheap, fully automated half of the
# determinism guarantee.
#
# What A does NOT prove, and why that is handled elsewhere: it cannot catch sim
# logic that branches on PER-CLIENT state which happens to be constant within
# one process (TacticalView._local_team, _selected_id, cam_zoom). That invariant
# is held by construction instead — _local_team and the _is_local_unit /
# _is_friendly_view / _fog_hidden helpers are documented as rendering-and-HUD
# only, and the sim reads the side-indexed visibility sets, which are identical
# on every peer. A reviewer checking a new sim branch should check that rule.
#
# The two sims are run SEQUENTIALLY rather than side-by-side: TacticalView talks
# to the GameManager / WarStateManager autoload singletons, so two live instances
# in one process would mutate each other's campaign state and the test would
# measure that interference instead of determinism.
#
#
# ╔═══════════════════════════════════════════════════════════════════════════╗
# ║  RE-RECORDING THE GOLDEN FIXTURE DEFEATS CHECK B. READ THIS FIRST.        ║
# ╚═══════════════════════════════════════════════════════════════════════════╝
#
# A red golden check means THE SIMULATION NOW PRODUCES DIFFERENT RESULTS than
# when the baseline was recorded. The natural reaction — re-record it so the
# suite goes green — throws away the only evidence that a refactor changed
# behaviour, and silently converts the new (possibly wrong) behaviour into the
# new "correct" answer. Once that happens the test is worthless and nobody finds
# out for months. Treat a golden failure like a failing assertion, not like a
# stale snapshot.
#
# A golden failure has exactly three legitimate causes:
#
#   1. YOU BROKE SOMETHING. The common case during Phase 4. The reported first
#      diverging (scenario, tick) localises it: re-run the extraction's diff
#      against that tick. FIX THE CODE. Do not re-record.
#   2. YOU CHANGED BEHAVIOUR ON PURPOSE — a balance pass, a new weapon, a
#      changed spawn table, a widened compute_state_hash. Then the baseline is
#      genuinely obsolete. Re-record, and say WHY in the fixture (see below), so
#      the next reader can tell cause 2 from cause 1.
#   3. YOU CHANGED THE HARNESS ITSELF — TICKS, SECTORS, CHECKPOINTS, SCENARIOS,
#      the command logs. Then bump SCENARIO_ID too; the assert path reports a
#      scenario mismatch rather than a bogus divergence.
#
# Re-record procedure (from the repo root):
#
#     FCC_RECORD_GOLDEN=overwrite \
#     FCC_RECORD_REASON="0.3 widened compute_state_hash (docked/order/ammo)" \
#     godot --headless --path . res://tests/TestRunner.tscn
#
#     tests/run_tests.sh          # re-run WITHOUT the env var — a record run
#                                 # verifies nothing; this is what verifies it
#     git diff tests/fixtures/determinism_golden.json   # review, then commit
#
# `FCC_RECORD_GOLDEN=1` records only when NO fixture exists yet (the first-ever
# baseline). Overwriting an existing one deliberately requires the literal value
# `overwrite`. That speed bump is the point: re-recording must be a decision.
#
#
# ── Fixture format ──────────────────────────────────────────────────────────
#
# JSON (as SaveManager uses), tests/fixtures/determinism_golden.json:
#
#   { "format": 1, "scenario_id": "det-v1", "ticks": 240, "sectors": 18,
#     "reason": "<why this baseline was (re)recorded>",
#     "checkpoints": [1, 2, 3, 5, 10, …],
#     "runs": [ { "id": "hq-fed", "seed": 1592202292, "player_faction": 0,
#                 "enemy_faction": 0, "brawl": false, "units": 57,
#                 "hashes": { "1": "-1234567890123456789", … } } ] }
#
# Hashes are stored as DECIMAL STRINGS, not JSON numbers. compute_state_hash
# returns a full signed 64-bit int (SimRandom.mix), and JSON numbers round-trip
# through a double — anything above 2^53 would come back with its low bits
# scrubbed and every comparison would be a lie. Strings round-trip exactly.
#
# Hashes are keyed BY TICK rather than positional, so a changed CHECKPOINTS list
# reports "not recorded at tick N" instead of silently comparing misaligned
# entries. The field list inside compute_state_hash is deliberately invisible
# here: this harness only ever calls it. Item 0.3 widens it; nothing below
# changes except the recorded numbers.
#
#
# ── Pinning ─────────────────────────────────────────────────────────────────
#
# A baseline is only reproducible from a clean checkout if the scenario depends
# on nothing ambient. _pin_env() therefore forces, before every replay, the sim
# inputs that earlier suites in the same run leave behind and that a fresh
# process would not have: NetManager's whole match block (match_seed feeds
# _sector_seed, so a leftover value silently reshapes every spawn), the
# GameManager commander registry (its contents decide whether _spawn_all takes
# the battle-spec path or the legacy single-player path, and in what order unit
# ids are minted), the legacy current_mission pointer, and local_peer_id.
# Everything else comes from the campaign seed, which is pinned per scenario.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const FactionsScript = preload("res://scripts/data/Factions.gd")

const FED: int = FactionsScript.Id.FEDERATION
const LYC: int = FactionsScript.Id.LYCEUM
const LIT: int = FactionsScript.Id.LITANY

const SEED: int = 0x5EED_1234
const SEED_B: int = 0x0C0F_FEE1
const SECTORS: int = 18
# Long enough for spawn scatter, AI acquisition, first weapon fire and the first
# projectile impacts to have happened; short enough to keep the suite quick.
const TICKS: int = 240

# Hashes are compared at every checkpoint, not just the end — an early
# divergence otherwise hides behind a later one, and knowing WHEN two runs split
# is most of the debugging.
#
# Denser than the original [1, 30, 90, 240], because for the golden check the
# checkpoint spacing IS the error bar on "which tick did the refactor change?".
# With 30-tick gaps, a divergence at tick 5 and one at tick 29 both report "tick
# 30" and the suspect window covers a second of simulation. A checkpoint costs
# one compute_state_hash (a fold over units + projectiles) and ~25 bytes of
# fixture — it does NOT cost a sim step — so density is nearly free and the
# limit is only readability. Clustered early (1/2/3/5), where spawn order, RNG
# draw order and the first AI decisions land and where an extraction is most
# likely to shift something by exactly one tick; every 10 thereafter.
const CHECKPOINTS: Array = [
	1, 2, 3, 5,
	10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120,
	130, 140, 150, 160, 170, 180, 190, 200, 210, 220, 230, 240,
]

const GOLDEN_PATH: String = "res://tests/fixtures/determinism_golden.json"
const FIXTURE_FORMAT: int = 1
# Bump whenever the SCENARIOS / TICKS / CHECKPOINTS / command logs change, so a
# stale fixture reports "the harness changed" instead of "the sim diverged".
const SCENARIO_ID: String = "det-v1"
const RECORD_ENV: String = "FCC_RECORD_GOLDEN"
const REASON_ENV: String = "FCC_RECORD_REASON"

# The recorded scenarios. Each is a full campaign boot pinned by seed and by
# both factions, so the fixture reproduces from a clean checkout.
#
# Why three and why these: the first is the quiet HQ sector the suite has always
# used — mostly movement, orders, waypoints and the carrier jump, and it is
# FREE because check A already replays it. A golden over that alone would
# verify almost nothing of Phase 4, so two BRAWL scenarios follow: they drop the
# player fleet onto the enemy centroid in the busiest sector and order a general
# attack, which puts weapon selection, damage rolls, projectile flight, deaths
# and the faction hooks under the hash. The mixed-faction brawl additionally
# covers the per-unit fstate fold and the beam/shield trait paths. Two extra
# 240-tick replays is the price; SCENARIOS is the single knob if the suite ever
# needs to get cheaper.
const SCENARIOS: Array = [
	{"id": "hq-fed",      "seed": SEED,   "pf": FED, "ef": FED, "brawl": false},
	{"id": "brawl-fed",   "seed": SEED,   "pf": FED, "ef": FED, "brawl": true},
	{"id": "brawl-mixed", "seed": SEED_B, "pf": LYC, "ef": LIT, "brawl": true},
]

var _saved_env: Dictionary = {}


func _init() -> void:
	super("Determinism")


func run() -> void:
	_pin_env()

	var scen0: Dictionary = SCENARIOS[0]
	var a := _replay(_command_log(), scen0)
	var b := _replay(_command_log(), scen0, true)
	_compare("same commands with different local presentation", a, b)

	# A DIFFERENT command log must produce a different trajectory. Without this
	# the suite would still pass if compute_state_hash were stubbed to a
	# constant, or if commands never reached the sim at all.
	var c := _replay(_divergent_command_log(), scen0)
	ok("different command log diverges", _differs(a["hashes"], c["hashes"]))

	# The hash must actually move as the sim advances — a frozen hash would make
	# every equality check above vacuous.
	var first_tick: int = CHECKPOINTS[0]
	var last_tick: int = CHECKPOINTS[CHECKPOINTS.size() - 1]
	ok("state hash advances with the sim",
		_hash_at(a["hashes"], first_tick) != _hash_at(a["hashes"], last_tick))

	# Both runs must have had something to simulate.
	ok("units were spawned", int(a["units"]) > 0)

	_test_twin_hardpoints_get_distinct_index()

	# Check B. Reuses `a` for SCENARIOS[0] rather than replaying it again.
	_run_golden(a)

	_unpin_env()


# Shot rolls are keyed on the hardpoint index. Array.find compares Dictionaries
# by content, so two content-equal twin mounts on one unit used to share an
# index (and roll identical hits/damage on the same tick). _hp_index matches by
# identity: every hardpoint resolves to its own slot.
func _test_twin_hardpoints_get_distinct_index() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	GameManager.new_campaign(SECTORS, SEED, FED, FED)
	var view: Node = TacticalScene.instantiate()
	view.set_process(false)
	tree.root.add_child(view)
	var twins: int = 0
	var wrong: int = 0
	for u in view._units.values():
		var ws: Array = u.weapons
		for i in ws.size():
			if view._hp_index(u, ws[i]) != i:
				wrong += 1
			if ws.find(ws[i]) != i:
				twins += 1
	ok("roster has content-equal twin hardpoints (test is meaningful): %d" % twins, twins > 0)
	eq("every hardpoint resolves to its own index", wrong, 0)
	tree.root.remove_child(view)
	view.free()


# ── Harness ─────────────────────────────────────────────────────────────────

# Boot a fresh campaign + tactical view for `scen`, apply `log` at its scheduled
# ticks, step TICKS fixed steps, and return the checkpoint hashes keyed by tick.
#   log:  { tick:int -> Array[CommandData] }
#   scen: one entry of SCENARIOS
func _replay(log: Dictionary, scen: Dictionary, vary_presentation: bool = false) -> Dictionary:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return {"hashes": {}, "units": 0}

	# Deterministic campaign — same seed, same factions, same map, same roster,
	# same garrisons. Both factions are passed explicitly: the defaults are
	# Federation, but a baseline must not depend on a default that can move.
	GameManager.new_campaign(SECTORS, int(scen["seed"]), int(scen["pf"]), int(scen["ef"]))

	var brawl: bool = bool(scen.get("brawl", false))
	if brawl:
		# The HQ sector a campaign boots into is friendly and usually quiet.
		# Fight where the fleets are, picked from the generated war state (a
		# pure function of the campaign seed), not from a hard-coded index that
		# a map-generation change would quietly make meaningless.
		var sector: int = _busiest_sector()
		GameManager.current_sector_idx = sector
		WarStateManager.set_current_sector(sector)

	var view: Node = TacticalScene.instantiate()
	# The sim must never advance off the frame clock during the replay; we step
	# it by hand so the tick count is exact.
	view.set_process(false)
	tree.root.add_child(view)

	if vary_presentation:
		view.ui.selected_id = -1
		view.ui.insysjump_armed = true
		view.cam_zoom = 0.06
		view._profiler.hud_visible = true
		view._notif("Local replay message", 2.0)
		view._effects.flashes.append({"pos": Vector2.ZERO, "ttl": 1.0})

	var hashes: Dictionary = {}
	for t in range(1, TICKS + 1):
		if brawl and t == 2:
			_gather_onto_enemy(view)
		if log.has(t):
			for cmd in log[t]:
				view.apply_command_external(cmd)
		view.sim_step_once()
		if CHECKPOINTS.has(t):
			hashes[t] = view.compute_state_hash()

	var unit_count: int = view._units.size()
	tree.root.remove_child(view)
	view.free()
	return {"hashes": hashes, "units": unit_count}


func _compare(label: String, a: Dictionary, b: Dictionary) -> void:
	var ha: Dictionary = a["hashes"]
	var hb: Dictionary = b["hashes"]
	eq("%s — checkpoint count" % label, ha.size(), CHECKPOINTS.size())
	eq("%s — same checkpoint count" % label, ha.size(), hb.size())
	for t: int in CHECKPOINTS:
		eq("%s — hash @ tick %d" % [label, t], _hash_at(ha, t), _hash_at(hb, t))


func _hash_at(hashes: Dictionary, t: int) -> int:
	return int(hashes.get(t, 0))


# Dictionary `==` semantics vary by engine version; compare tick by tick so the
# answer never depends on whether Variant equality is deep or by reference.
func _differs(a: Dictionary, b: Dictionary) -> bool:
	for t: int in CHECKPOINTS:
		if _hash_at(a, t) != _hash_at(b, t):
			return true
	return false


# Sector holding the most fleet weight, as a pure function of the war state the
# campaign seed generated.
func _busiest_sector() -> int:
	var pick: int = 0
	var best: int = -1
	for i in WarStateManager.sectors.size():
		var s: SectorData = WarStateManager.sectors[i]
		var score: int = int(s.enemy_fleet.get("carriers", 0)) * 10 \
			+ int(s.enemy_fleet.get("support_carriers", 0)) * 5 \
			+ int(s.enemy_fleet.get("cruisers", 0)) + int(s.friendly_fleet.get("frigates", 0))
		if score > best:
			best = score
			pick = i
	return pick


# Drop every team-0 unit in a block beside the team-1 centroid, so 240 ticks are
# enough for a real engagement instead of a long approach. Ids are sorted first:
# the placement must not depend on Dictionary insertion order.
func _gather_onto_enemy(view: Node) -> void:
	var ids: Array = view._units.keys()
	ids.sort()
	var centre := Vector2.ZERO
	var count: int = 0
	for id: int in ids:
		if view._units[id].team == 1:
			centre += view._units[id].position
			count += 1
	if count == 0:
		return
	centre /= float(count)
	var k: int = 0
	for id: int in ids:
		if view._units[id].team == 0:
			view._units[id].position = centre + Vector2(
				300.0 + 12.0 * float(k % 9), 14.0 * float(k / 9))
			k += 1


# ── Ambient-state pinning ───────────────────────────────────────────────────
# See the header. Saved and restored so the suites that run after this one see
# the state they expect.

func _pin_env() -> void:
	_saved_env = {
		"net_active": NetManager._active,
		"net_host": NetManager._is_host,
		"net_mode": NetManager.match_mode,
		"net_kind": NetManager.match_kind,
		"net_seed": NetManager.match_seed,
		"net_players": NetManager.players,
		"net_seats": NetManager.seats,
		"net_peer": NetManager.local_peer_id,
		"net_coop": NetManager.coop_difficulty,
		"net_bots": NetManager.bots_per_team,
		"net_ai_faction": NetManager.ai_side_faction,
		"gm_peer": GameManager.local_peer_id,
		"gm_players": GameManager.players,
		"gm_mission": GameManager.current_mission,
	}
	# No match: match_seed is folded into _sector_seed(), so a value another
	# suite left behind reshapes every spawn in this one.
	NetManager._active = false
	NetManager._is_host = false
	NetManager.match_mode = ""
	NetManager.match_kind = ""
	NetManager.match_seed = 0
	NetManager.players = []
	NetManager.seats = []
	NetManager.local_peer_id = 0
	NetManager.coop_difficulty = 1
	NetManager.bots_per_team = 0
	NetManager.ai_side_faction = FactionsScript.RANDOM
	# Empty commander registry: new_campaign() is the legacy single-player boot
	# and does not clear it, so a leftover registry would send _spawn_all down
	# the co-located-battle path and mint a different set of unit ids.
	GameManager.local_peer_id = 0
	GameManager.players = {}
	GameManager.current_mission = null


func _unpin_env() -> void:
	if _saved_env.is_empty():
		return
	NetManager._active = bool(_saved_env["net_active"])
	NetManager._is_host = bool(_saved_env["net_host"])
	NetManager.match_mode = String(_saved_env["net_mode"])
	NetManager.match_kind = String(_saved_env["net_kind"])
	NetManager.match_seed = int(_saved_env["net_seed"])
	NetManager.players = _saved_env["net_players"]
	NetManager.seats = _saved_env["net_seats"]
	NetManager.local_peer_id = int(_saved_env["net_peer"])
	NetManager.coop_difficulty = int(_saved_env["net_coop"])
	NetManager.bots_per_team = int(_saved_env["net_bots"])
	NetManager.ai_side_faction = int(_saved_env["net_ai_faction"])
	GameManager.local_peer_id = int(_saved_env["gm_peer"])
	GameManager.players = _saved_env["gm_players"]
	GameManager.current_mission = _saved_env["gm_mission"]
	_saved_env = {}


# ── Golden baseline (check B) ───────────────────────────────────────────────

func _run_golden(primary: Dictionary) -> void:
	var mode: String = OS.get_environment(RECORD_ENV).strip_edges().to_lower()
	if mode == "" or mode == "0" or mode == "false" or mode == "no":
		_assert_golden(primary)
	else:
		_record_golden(primary, mode)


# Hashes for one scenario. SCENARIOS[0] is the run check A already made.
func _scenario_run(scen: Dictionary, primary: Dictionary) -> Dictionary:
	var s0: Dictionary = SCENARIOS[0]
	if String(scen["id"]) == String(s0["id"]):
		return primary
	return _replay(_log_for(scen), scen)


func _log_for(scen: Dictionary) -> Dictionary:
	return _brawl_command_log() if bool(scen.get("brawl", false)) else _command_log()


func _assert_golden(primary: Dictionary) -> void:
	# A missing fixture FAILS; it is never a quiet pass. The choice is
	# deliberate: with no baseline, RefactorPlan 0.1 is not satisfied and every
	# Phase 4 extraction is unverifiable — which is a broken gate, not a
	# nice-to-have. A push_warning in a 44-suite run scrolls past unread and
	# exits 0, so "skip with a warning" would leave the suite green while the
	# thing it is supposed to guard is absent. One documented command clears it.
	if not FileAccess.file_exists(GOLDEN_PATH):
		ok("golden baseline present at %s — ABSENT, so no Phase 4 extraction is verifiable. Record it: %s=1 godot --headless --path . res://tests/TestRunner.tscn (see this file's header)"
			% [GOLDEN_PATH, RECORD_ENV], false)
		return

	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(GOLDEN_PATH))
	if not (parsed is Dictionary):
		ok("golden baseline at %s parses as a JSON object (it does not — re-record it)" % GOLDEN_PATH, false)
		return
	var fx: Dictionary = parsed

	var runs: Array = fx.get("runs", [])
	if runs.is_empty():
		# Covers a placeholder / stub file: present but holding no hashes is
		# exactly as unverified as absent, and must read that way.
		ok("golden baseline at %s holds recorded runs — it holds NONE (placeholder or truncated file), so nothing is verified. Record it: %s=overwrite …" % [GOLDEN_PATH, RECORD_ENV], false)
		return

	# Shape guards. Each is a "the harness changed" signal, NOT a sim
	# divergence, so they report separately and stop before comparing hashes
	# that cannot be meaningfully aligned.
	var shape_ok := true
	if int(fx.get("format", -1)) != FIXTURE_FORMAT:
		eq("golden fixture format", int(fx.get("format", -1)), FIXTURE_FORMAT)
		shape_ok = false
	if String(fx.get("scenario_id", "")) != SCENARIO_ID:
		ok("golden fixture scenario_id matches the harness ('%s' recorded, '%s' now) — the HARNESS changed, not the sim; re-record deliberately"
			% [String(fx.get("scenario_id", "")), SCENARIO_ID], false)
		shape_ok = false
	if int(fx.get("ticks", -1)) != TICKS:
		eq("golden fixture tick count", int(fx.get("ticks", -1)), TICKS)
		shape_ok = false
	if int(fx.get("sectors", -1)) != SECTORS:
		eq("golden fixture sector count", int(fx.get("sectors", -1)), SECTORS)
		shape_ok = false
	if not shape_ok:
		return

	eq("golden fixture run count", runs.size(), SCENARIOS.size())

	for i in SCENARIOS.size():
		var scen: Dictionary = SCENARIOS[i]
		var sid: String = String(scen["id"])
		var rec: Dictionary = _recorded_run(runs, sid)
		if rec.is_empty():
			ok("golden run '%s' is in the fixture (it is not — re-record)" % sid, false)
			continue
		# The scenario's own inputs must match what was recorded, or the
		# comparison is between two different experiments.
		var same_inputs: bool = int(rec.get("seed", 0)) == int(scen["seed"]) \
			and int(rec.get("player_faction", -1)) == int(scen["pf"]) \
			and int(rec.get("enemy_faction", -1)) == int(scen["ef"]) \
			and bool(rec.get("brawl", false)) == bool(scen.get("brawl", false))
		if not same_inputs:
			ok("golden run '%s' was recorded from the same seed + factions (it was not — re-record)" % sid, false)
			continue

		var got: Dictionary = _scenario_run(scen, primary)
		var got_h: Dictionary = got["hashes"]
		var rec_h: Dictionary = rec.get("hashes", {})

		# Unit count first: it is the coarsest signal and the easiest to read.
		# A spawn-order or spawn-count change shows up here before any hash.
		eq("golden '%s' — unit count" % sid, int(got["units"]), int(rec.get("units", -1)))

		var missing: int = 0
		var first_bad: int = -1
		var got_v: int = 0
		var want_v: int = 0
		for t: int in CHECKPOINTS:
			var key: String = str(t)
			if not rec_h.has(key):
				missing += 1
				continue
			var want: int = String(rec_h[key]).to_int()
			var mine: int = _hash_at(got_h, t)
			if mine != want and first_bad < 0:
				first_bad = t
				got_v = mine
				want_v = want
		eq("golden '%s' — checkpoints recorded" % sid, CHECKPOINTS.size() - missing, CHECKPOINTS.size())

		# Report the FIRST diverging tick only. Everything after it is downstream
		# of the same cause, and a wall of mismatched 64-bit numbers hides the
		# one fact worth having: where to look.
		if first_bad < 0:
			ok("golden '%s' matches the baseline at all %d checkpoints" % [sid, CHECKPOINTS.size()], true)
		else:
			ok("golden '%s' DIVERGES FROM THE BASELINE — first at tick %d (sim %d, baseline %d). The sim's results changed since the baseline was recorded; find the cause at that tick. Re-record ONLY if the change was intended (see this file's header)"
				% [sid, first_bad, got_v, want_v], false)


func _recorded_run(runs: Array, sid: String) -> Dictionary:
	for r in runs:
		if r is Dictionary and String((r as Dictionary).get("id", "")) == sid:
			return r as Dictionary
	return {}


func _record_golden(primary: Dictionary, mode: String) -> void:
	var exists: bool = FileAccess.file_exists(GOLDEN_PATH)
	if exists and mode != "overwrite" and mode != "force":
		ok("%s=%s refuses to overwrite the existing baseline at %s. Overwriting is a decision, not a retry: use %s=overwrite and set %s to why the sim's results legitimately changed."
			% [RECORD_ENV, mode, GOLDEN_PATH, RECORD_ENV, REASON_ENV], false)
		return

	var reason: String = OS.get_environment(REASON_ENV).strip_edges()
	if reason == "":
		reason = "(no %s given — the next reader cannot tell an intended change from a regression)" % REASON_ENV
		push_warning("[Determinism] recording the golden baseline with no %s set." % REASON_ENV)

	var payload: Dictionary = {
		"format": FIXTURE_FORMAT,
		"scenario_id": SCENARIO_ID,
		"ticks": TICKS,
		"sectors": SECTORS,
		"reason": reason,
		# Written into the file as well as this script's header, because the
		# file is what somebody opens when the test goes red.
		"warning": "RECORDED BASELINE. A red golden check means the sim's results CHANGED. Re-recording to make it green destroys the test — see tests/unit/TestDeterminism.gd's header before touching this file.",
		"checkpoints": CHECKPOINTS,
		"runs": [],
	}
	for i in SCENARIOS.size():
		var scen: Dictionary = SCENARIOS[i]
		var got: Dictionary = _scenario_run(scen, primary)
		var got_h: Dictionary = got["hashes"]
		var out_h: Dictionary = {}
		for t: int in CHECKPOINTS:
			# Decimal strings: a 64-bit hash does not survive a JSON number.
			out_h[str(t)] = str(_hash_at(got_h, t))
		(payload["runs"] as Array).append({
			"id": String(scen["id"]),
			"seed": int(scen["seed"]),
			"player_faction": int(scen["pf"]),
			"enemy_faction": int(scen["ef"]),
			"brawl": bool(scen.get("brawl", false)),
			"units": int(got["units"]),
			"hashes": out_h,
		})

	var wrote: bool = _write_json(GOLDEN_PATH, payload)
	print("\n[Determinism] GOLDEN BASELINE %s %s"
		% ["REWRITTEN" if exists else "RECORDED", GOLDEN_PATH])
	print("[Determinism] reason: %s" % reason)
	print("[Determinism] A RECORD RUN VERIFIES NOTHING — it writes whatever the sim does right now.")
	print("[Determinism] Re-run the suite WITHOUT %s, then review `git diff %s` before committing.\n"
		% [RECORD_ENV, GOLDEN_PATH])
	ok("golden baseline written to %s" % GOLDEN_PATH, wrote)


func _write_json(path: String, payload: Dictionary) -> bool:
	var abs_dir: String = ProjectSettings.globalize_path(path.get_base_dir())
	if not DirAccess.dir_exists_absolute(abs_dir):
		DirAccess.make_dir_recursive_absolute(abs_dir)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		# res:// is writable from a source run but not from an exported pack;
		# fall back to the globalized path rather than failing silently.
		f = FileAccess.open(ProjectSettings.globalize_path(path), FileAccess.WRITE)
	if f == null:
		push_warning("[Determinism] cannot open %s for writing (%d)" % [path, FileAccess.get_open_error()])
		return false
	f.store_string(JSON.stringify(payload, "\t") + "\n")
	f.close()
	return true


# ── Command logs ────────────────────────────────────────────────────────────
# Unit ids are assigned in a deterministic spawn order, so addressing units by
# id across two replays is sound. Ids are kept low and the commands harmless
# (orders + waypoints) so a roster change doesn't make the test brittle: a
# command naming a unit that doesn't exist is dropped by _apply_command's null
# guard, which still exercises the command path.

func _command_log() -> Dictionary:
	return {
		10: [CommandDataScript.set_order(1, 1)],                        # ATTACK
		25: [CommandDataScript.add_waypoint(2, Vector2(4000, 6000))],
		40: [CommandDataScript.set_order(3, 3)],                        # PATROL
		70: [CommandDataScript.set_order(1, 5)],                        # RECON
		120: [CommandDataScript.carrier_jump(0, Vector2(5000, 7000))],
	}


func _divergent_command_log() -> Dictionary:
	return {
		10: [CommandDataScript.set_order(1, 4)],                        # RECALL
		25: [CommandDataScript.add_waypoint(2, Vector2(9000, 2000))],
	}


# Brawl scenarios: launch everything in the hangar, then order a general attack.
# The id sweep is blanket (ids above the roster are dropped by _apply_command's
# null guard) so the log does not have to track roster size.
func _brawl_command_log() -> Dictionary:
	var launch: Array = []
	var attack: Array = []
	for i in 40:
		launch.append(CommandDataScript.launch_wing(i))
		attack.append(CommandDataScript.set_order(i, 1))                # ATTACK
	return {3: launch, 6: attack}
