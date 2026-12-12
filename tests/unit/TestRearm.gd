extends "res://tests/TestBase.gd"

# =============================================================================
#  TestRearm — the dock / rearm / relaunch cycle.
#
#  Rewritten for RefactorPlan 0.2. This suite used to retype REARM_TIME and
#  hand-copy four pieces of TacticalView logic (the dock-timer tick, the launch
#  guard, the hangar-panel status strings and the progress fraction) and then
#  assert against its own copies. It now mounts a TacticalView and drives the
#  real functions: `_dock_time`, the `_sim_step` dock tick, `_launch_wing`,
#  `_wing_all_ready_to_launch`, `_wing_max_dock_timer`, `_wing_max_dock_total`.
#
#  Not covered, deliberately: the hangar panel's literal status STRINGS. They
#  are computed inline inside `_draw_hangar_panel` and are not reachable
#  without a draw pass, so there is nothing here to call. The old mirror had
#  already drifted away from them ("14s" vs the live "REARM 14s"). What the
#  panel READS is covered instead — see _test_panel_reads_the_slowest_craft.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")

const SEED: int = 0x5EED_4EA4
const SECTORS: int = 18

# Scratch ids / wing slots well clear of anything the live sector spawns.
const TEST_WING_IDX := 900
const TEST_ID_BASE := 900_000
# Scratch craft are owned by a peer that is NOT a commander, so the carrier's
# auto-scramble reflex (which launches every READY wing a HUMAN commander owns
# when their carrier is hit) can never relaunch a wing mid-assertion.
const SCRATCH_PEER := 7_777_777


func _init() -> void:
	super("Rearm")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	_test_rearm_time_constant()
	_test_dock_time_scales_with_damage(v)
	_test_rtb_sets_dock_timer(v)
	_test_reserve_wing_no_timer(v)
	_test_timer_ticks_down(v)
	_test_timer_clamps_at_zero(v)
	_test_launch_blocked_while_rearming(v)
	_test_launch_allowed_when_ready(v)
	_test_wing_launches_as_a_group(v)
	_test_full_rearm_cycle(v)
	_test_panel_reads_the_slowest_craft(v)
	_test_multiple_wings_tick_independently(v)

	_unmount(v)
	GameManager.new_campaign(SECTORS, SEED)


# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------

func _mount() -> Node:
	var view: Node = TacticalScene.instantiate()
	view.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(view)
	return view


func _unmount(view: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(view)
	view.free()


# A player small-craft wing of `count` craft, docked with `timer` seconds left,
# added to the live sector so the real per-tick dock loop sees it. Returns the
# craft array (index 0 is the leader).
var _next_scratch := TEST_ID_BASE


func _add_wing(v: Node, count: int, docked: bool, timer: float,
		wing_idx: int = TEST_WING_IDX) -> Array:
	var craft: Array = []
	var carrier = v._units.get(v._carrier_id)
	for ci in count:
		var u = TV.TUnit.new()
		u.id = _next_scratch
		_next_scratch += 1
		u.team = 0
		u.owner_peer_id = SCRATCH_PEER
		u.ai_controlled = false
		u.is_wing = true
		u.unit_type = "FIGHTER"
		u.wing_idx = wing_idx
		u.roster_idx = -1          # no WingData behind it — stock hardpoints
		u.craft_idx = ci
		u.hull = 1.0
		u.docked = docked
		u.dock_timer = timer
		u.dock_total = timer
		u.position = carrier.position if carrier != null else Vector2.ZERO
		var s: Array = TV.WING_STATS["FIGHTER"]
		u.speed = float(s[0]); u.accel = float(s[4]); u.turn_rate = float(s[5])
		u.parent_id = carrier.id if carrier != null else -1
		v._units[u.id] = u
		v._register_wing_craft(u)
		craft.append(u)
	return craft


# Drop a scratch wing again so one test's craft can't tick inside the next.
func _drop_wing(v: Node, craft: Array) -> void:
	for u in craft:
		v._units.erase(u.id)
		v._wing_index.erase(Vector2i(u.team, u.wing_idx))


# ---------------------------------------------------------------------------
# Constants / dock time
# ---------------------------------------------------------------------------

func _test_rearm_time_constant() -> void:
	approx("REARM_TIME is the undamaged dock cycle", TV.REARM_TIME, 12.0)
	ok("REARM_TIME > 0", TV.REARM_TIME > 0.0)
	ok("damage lengthens the cycle", TV.REPAIR_TIME_SCALE > 0.0)


# _dock_time is the real RTB cycle length: base rearm plus repair time scaled
# by how much hull the craft lost.
func _test_dock_time_scales_with_damage(v: Node) -> void:
	var craft := _add_wing(v, 1, false, 0.0)
	var u = craft[0]
	approx("an undamaged craft docks for exactly REARM_TIME",
		v._dock_time(u, 0.0), TV.REARM_TIME)
	approx("half-damaged costs REARM_TIME + 0.5 * REPAIR_TIME_SCALE",
		v._dock_time(u, 0.5), TV.REARM_TIME + 0.5 * TV.REPAIR_TIME_SCALE)
	ok("a damaged craft is always slower than an undamaged one",
		v._dock_time(u, 0.5) > v._dock_time(u, 0.0))
	_drop_wing(v, craft)


# ---------------------------------------------------------------------------
# Dock / tick
# ---------------------------------------------------------------------------

func _test_rtb_sets_dock_timer(v: Node) -> void:
	var craft := _add_wing(v, 1, false, 0.0)
	var u = craft[0]
	# What the RTB path does on arrival (TacticalView :8055-8057).
	u.docked = true
	u.dock_timer = v._dock_time(u, 0.0)
	u.dock_total = u.dock_timer
	ok("docked after RTB", u.docked)
	approx("dock_timer set to the dock cycle", u.dock_timer, TV.REARM_TIME)
	ok("the wing is not ready the instant it lands",
		not v._wing_all_ready_to_launch(TEST_WING_IDX, 0))
	_drop_wing(v, craft)


func _test_reserve_wing_no_timer(v: Node) -> void:
	# Reserve wings start docked with dock_timer = 0 — immediately launchable.
	var craft := _add_wing(v, 1, true, 0.0)
	ok("reserve wing: docked", craft[0].docked)
	approx("reserve wing: dock_timer = 0", craft[0].dock_timer, 0.0)
	ok("reserve wing: reads ready",
		v._wing_all_ready_to_launch(TEST_WING_IDX, 0))
	_drop_wing(v, craft)


func _test_timer_ticks_down(v: Node) -> void:
	var craft := _add_wing(v, 1, true, TV.REARM_TIME)
	for _i in 3:
		v.sim_step_once()
	approx("the real sim tick decrements dock_timer by SIM_DT per step",
		craft[0].dock_timer, TV.REARM_TIME - 3.0 * TV.SIM_DT, 0.0001)
	_drop_wing(v, craft)


func _test_timer_clamps_at_zero(v: Node) -> void:
	# Less than one step left — must land on 0, never negative.
	var craft := _add_wing(v, 1, true, TV.SIM_DT * 0.5)
	v.sim_step_once()
	approx("timer clamped at 0, not negative", craft[0].dock_timer, 0.0)
	ok("…and the wing now reads ready",
		v._wing_all_ready_to_launch(TEST_WING_IDX, 0))
	_drop_wing(v, craft)


# ---------------------------------------------------------------------------
# Launch guard — real _launch_wing
# ---------------------------------------------------------------------------

func _test_launch_blocked_while_rearming(v: Node) -> void:
	var craft := _add_wing(v, 1, true, 10.0)
	v._launch_wing(craft[0])
	ok("wing still docked after a blocked launch", craft[0].docked)
	approx("…and its timer was not touched", craft[0].dock_timer, 10.0)
	_drop_wing(v, craft)


func _test_launch_allowed_when_ready(v: Node) -> void:
	var craft := _add_wing(v, 1, true, 0.0)
	v._launch_wing(craft[0])
	ok("a ready wing launches", not craft[0].docked)
	approx("dock_timer is 0 after launch", craft[0].dock_timer, 0.0)
	ok("…and it launches at full hull", craft[0].hull >= 1.0)
	_drop_wing(v, craft)


# A flight relaunches as a group: one craft still rearming holds the whole wing.
func _test_wing_launches_as_a_group(v: Node) -> void:
	var craft := _add_wing(v, 3, true, 0.0)
	craft[2].dock_timer = 4.0          # one straggler still rearming
	ok("a wing with a straggler does not read ready",
		not v._wing_all_ready_to_launch(TEST_WING_IDX, 0))
	v._launch_wing(craft[0])
	ok("…and the leader cannot launch alone", craft[0].docked)

	craft[2].dock_timer = 0.0
	ok("with every craft rearmed the wing reads ready",
		v._wing_all_ready_to_launch(TEST_WING_IDX, 0))
	v._launch_wing(craft[0])
	var airborne := 0
	for u in craft:
		if not u.docked:
			airborne += 1
	eq("the whole flight launches together", airborne, 3)
	_drop_wing(v, craft)


func _test_full_rearm_cycle(v: Node) -> void:
	var craft := _add_wing(v, 1, false, 0.0)
	var u = craft[0]
	ok("starts airborne", not u.docked)

	u.hull = 0.5
	u.docked = true
	u.dock_timer = v._dock_time(u, 1.0 - u.hull)
	u.dock_total = u.dock_timer
	ok("a damaged wing docks for longer than REARM_TIME",
		u.dock_timer > TV.REARM_TIME)
	ok("cannot launch immediately", not v._wing_all_ready_to_launch(TEST_WING_IDX, 0))

	# Compress the remaining cycle to three sim steps rather than running ~1100
	# full ticks of a live sector; repair_rate is set the way the RTB path sets
	# it (missing hull spread evenly over the cycle), so the heal still lands.
	u.dock_timer = 3.0 * TV.SIM_DT
	u.dock_total = u.dock_timer
	u.repair_rate = (1.0 - u.hull) / u.dock_timer
	# FOUR steps for a three-step timer, deliberately. The tick is
	# `maxf(0.0, dock_timer - delta)` (TacticalView.gd:1974), so a timer set to
	# an exact multiple of SIM_DT lands on float residue (~1.5e-8) rather than
	# on zero, and `_wing_all_ready_to_launch` tests `dock_timer > 0.0`
	# STRICTLY — approx(…, 0.0) would accept the residue while the sim does
	# not. A real dock cycle is never an exact multiple, so its last tick
	# overshoots and clamps; this models that rather than the knife edge.
	for _i in 4:
		v.sim_step_once()
	approx("timer at 0 after the full cycle", u.dock_timer, 0.0)
	ok("can launch after rearm", v._wing_all_ready_to_launch(TEST_WING_IDX, 0))
	ok("…and the dock cycle repaired it to full", u.hull > 0.99)

	v._launch_wing(u)
	ok("airborne again after launch", not u.docked)
	_drop_wing(v, craft)


# The hangar panel does not read the leader's own timer — it reads the SLOWEST
# craft of the wing, with dock_total as the progress divisor. Those two
# accessors are what the panel calls; assert them, not the string they format.
func _test_panel_reads_the_slowest_craft(v: Node) -> void:
	var craft := _add_wing(v, 3, true, 0.0)
	craft[0].dock_timer = 2.0;  craft[0].dock_total = 12.0
	craft[1].dock_timer = 9.0;  craft[1].dock_total = 30.0   # the damaged one
	craft[2].dock_timer = 0.0;  craft[2].dock_total = 12.0
	approx("the panel's countdown is the slowest craft's",
		v._wing_max_dock_timer(TEST_WING_IDX, 0), 9.0)
	approx("…and its divisor is that craft's full cycle, not REARM_TIME",
		v._wing_max_dock_total(TEST_WING_IDX, 0), 30.0)
	# Progress fraction as the panel computes it (1 - left / total).
	var left: float = v._wing_max_dock_timer(TEST_WING_IDX, 0)
	var total: float = v._wing_max_dock_total(TEST_WING_IDX, 0)
	approx("progress reads 70 % through a 30 s cycle with 9 s left",
		1.0 - left / total, 0.7)
	ok("the wing is not ready while the straggler rearms",
		not v._wing_all_ready_to_launch(TEST_WING_IDX, 0))

	# An airborne craft contributes nothing to either anchor.
	craft[1].docked = false
	approx("an airborne craft is skipped by the countdown",
		v._wing_max_dock_timer(TEST_WING_IDX, 0), 2.0)
	approx("…and by the divisor", v._wing_max_dock_total(TEST_WING_IDX, 0), 12.0)
	_drop_wing(v, craft)


func _test_multiple_wings_tick_independently(v: Node) -> void:
	var a := _add_wing(v, 1, true,  10.0, TEST_WING_IDX)
	var b := _add_wing(v, 1, true,   5.0, TEST_WING_IDX + 1)
	var c := _add_wing(v, 1, false,  0.0, TEST_WING_IDX + 2)   # airborne
	var t := 3.0 * TV.SIM_DT
	for _i in 3:
		v.sim_step_once()
	approx("wing A ticked", a[0].dock_timer, 10.0 - t, 0.0001)
	approx("wing B ticked", b[0].dock_timer, 5.0 - t, 0.0001)
	approx("an airborne wing's timer is untouched", c[0].dock_timer, 0.0)
	ok("A not ready yet", not v._wing_all_ready_to_launch(TEST_WING_IDX, 0))
	ok("B not ready yet", not v._wing_all_ready_to_launch(TEST_WING_IDX + 1, 0))
	_drop_wing(v, a)
	_drop_wing(v, b)
	_drop_wing(v, c)
