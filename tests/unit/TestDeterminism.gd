extends "res://tests/TestBase.gd"

# ── Replay-determinism harness (multiplayer Phase 1) ─────────────────────────
#
# The regression test §3 of specs/multiplayer-plan.md calls for: "run two local
# sims from the same seed + command log, assert identical state hash at tick K".
# This is that harness.
#
# What it actually proves. Lockstep desyncs when the simulation reads ANYTHING
# that is not shared between peers — wall-clock time, an unseeded global
# randf()/randi(), an rng.randomize(), a render-frame counter, hover/selection
# state. Every one of those also varies between two runs in the SAME process, so
# replaying an identical (seed, command log) pair twice and comparing the
# canonical state hash catches the whole class. It is the cheap, fully automated
# half of the determinism guarantee.
#
# The second run varies local presentation state. Both runs still use the same
# local team, so review new simulation branches for dependencies on local fog
# or ownership. Simulation decisions should use the side-indexed visibility sets.
#
# The two sims are run SEQUENTIALLY rather than side-by-side: TacticalView talks
# to the GameManager / WarStateManager autoload singletons, so two live instances
# in one process would mutate each other's campaign state and the test would
# measure that interference instead of determinism.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")

const SEED: int = 0x5EED_1234
const SECTORS: int = 18
# Long enough for spawn scatter, AI acquisition, first weapon fire and the first
# projectile impacts to have happened; short enough to keep the suite quick.
const TICKS: int = 240
# Hashes are compared at every checkpoint, not just the end — an early
# divergence otherwise hides behind a later one, and knowing WHEN two runs split
# is most of the debugging.
const CHECKPOINTS: Array[int] = [1, 30, 90, 240]


func _init() -> void:
	super("Determinism")


func run() -> void:
	var a := _replay(_command_log())
	var b := _replay(_command_log(), true)
	_compare("same commands with different local presentation", a, b)

	# A DIFFERENT command log must produce a different trajectory. Without this
	# the suite would still pass if compute_state_hash were stubbed to a
	# constant, or if commands never reached the sim at all.
	var c := _replay(_divergent_command_log())
	ok("different command log diverges", a["hashes"] != c["hashes"])

	# The hash must actually move as the sim advances — a frozen hash would make
	# every equality check above vacuous.
	ok("state hash advances with the sim",
		a["hashes"][0] != a["hashes"][a["hashes"].size() - 1])

	# Both runs must have had something to simulate.
	ok("units were spawned", int(a["units"]) > 0)

	_test_twin_hardpoints_get_distinct_index()


# Shot rolls are keyed on the hardpoint index. Array.find compares Dictionaries
# by content, so two content-equal twin mounts on one unit used to share an
# index (and roll identical hits/damage on the same tick). _hp_index matches by
# identity: every hardpoint resolves to its own slot.
func _test_twin_hardpoints_get_distinct_index() -> void:
	var tree := Engine.get_main_loop() as SceneTree
	GameManager.new_campaign(SECTORS, SEED)
	var view: Node = TacticalScene.instantiate()
	view.set_process(false)
	tree.root.add_child(view)
	var twins: int = 0
	var wrong: int = 0
	for u in view._units.values():
		var ws: Array = u.weapons
		for i in ws.size():
			if view._tc_combat._hp_index(u, ws[i]) != i:
				wrong += 1
			if ws.find(ws[i]) != i:
				twins += 1
	ok("roster has content-equal twin hardpoints (test is meaningful): %d" % twins, twins > 0)
	eq("every hardpoint resolves to its own index", wrong, 0)
	tree.root.remove_child(view)
	view.free()


# ── Harness ─────────────────────────────────────────────────────────────────

# Boot a fresh campaign + tactical view, apply `log` at its scheduled ticks,
# step TICKS fixed steps, and return the checkpoint hashes.
#   log: { tick:int -> Array[CommandData] }
func _replay(log: Dictionary, vary_presentation: bool = false) -> Dictionary:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return {"hashes": [], "units": 0}

	# Deterministic campaign — same seed, same map, same roster, same garrisons.
	GameManager.new_campaign(SECTORS, SEED)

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

	var hashes: Array = []
	for t in range(1, TICKS + 1):
		if log.has(t):
			for cmd in log[t]:
				view.apply_command_external(cmd)
		view.sim_step_once()
		if CHECKPOINTS.has(t):
			hashes.append(view.compute_state_hash())

	var unit_count: int = view._units.size()
	tree.root.remove_child(view)
	view.free()
	return {"hashes": hashes, "units": unit_count}


func _compare(label: String, a: Dictionary, b: Dictionary) -> void:
	var ha: Array = a["hashes"]
	var hb: Array = b["hashes"]
	eq("%s — checkpoint count" % label, ha.size(), CHECKPOINTS.size())
	eq("%s — same checkpoint count" % label, ha.size(), hb.size())
	for i in mini(ha.size(), hb.size()):
		eq("%s — hash @ tick %d" % [label, CHECKPOINTS[i]], ha[i], hb[i])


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
