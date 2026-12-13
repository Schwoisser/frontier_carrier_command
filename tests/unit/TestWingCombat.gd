extends "res://tests/TestBase.gd"

# =============================================================================
#  TestWingCombat — characterisation of the signature-ability handlers.
#
#  Written for RefactorPlan Phase 4 step 8, which moves the eighteen
#  `try_fire_*` / `try_passive_*` handlers (plus frigate_picket_dest,
#  fire_split_s, missile_lock_broken, gunship_protectee) out of
#  TacticalView.gd into scripts/sim/WingCombat.gd. Before this suite those
#  functions had ZERO coverage of any kind — the golden determinism fixture
#  was the only thing standing between the move and a silent behaviour change.
#
#  CHARACTERISATION, not specification. Every number below was read off the
#  live code, not chosen. The suite's job is to pin the observable contract
#  of each handler — charge accounting, the gates that abort WITHOUT spending
#  a charge, and the per-craft fan-out — so that a future edit to the module
#  has to be deliberate.
#
#  Every assertion goes through the TacticalView forwarders (`v._fire_split_s`
#  style names are gone, so the ones without a forwarder are called on the
#  module directly as `WingCombat.fire_split_s(v, …)`). That is itself part of
#  the contract: the forwarders are the names the rest of the codebase uses.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const WingCombat = preload("res://scripts/sim/WingCombat.gd")

const SEED: int = 0x5EED_9871
const SECTORS: int = 18


func _init() -> void:
	super("WingCombat")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	_test_module_surface()
	_test_missile_lock_broken(v)
	_test_dive_boost_fans_out(v)
	_test_dive_boost_gates(v)
	_test_cloak_fans_out(v)
	_test_siege_asteroid_block(v)
	_test_siege_commits_when_clear(v)
	_test_passive_siege_gates(v)
	_test_split_s_fans_out(v)
	_test_split_s_tail_timer_decays(v)
	_test_frigate_picket_fallback(v)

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


# A live craft of `type_key` in wing `widx`, craft slot `cidx`.
func _craft(type_key: String, widx: int, cidx: int):
	var u = TV.TUnit.new()
	u.id = widx * 100 + cidx
	u.team = 0
	u.is_wing = true
	u.ai_controlled = false
	u.unit_type = type_key
	u.wing_idx = widx
	u.craft_idx = cidx
	u.hull = 1.0
	u.position = Vector2(5000.0, 5000.0)
	return u


# Register a whole wing with the view: _units (by id) and _wing_index (the
# (team, wing_idx) bucket _wing_craft reads).
func _register(v: Node, widx: int, craft: Array) -> void:
	for c in craft:
		v._units[c.id] = c
	v._wing_index[Vector2i(0, widx)] = craft


func _clear(v: Node) -> void:
	v._units.clear()
	v._wing_index.clear()
	v._hazards = []
	v._mission_time = 0.0
	# Fog surfaces the handlers walk. Mounting the scene loads a real sector,
	# so these start populated; every test here wants a blank battlefield.
	v._visible_enemy_ids.clear()
	v._visible_friendly_ids.clear()
	for team_key in v._vis_units_by_team:
		(v._vis_units_by_team[team_key] as Array).clear()


# ---------------------------------------------------------------------------
# Module surface — every handler the move was supposed to carry across.
# ---------------------------------------------------------------------------

func _test_module_surface() -> void:
	var names: Array = [
		"try_fire_scout_ping_for", "try_passive_scout_ping",
		"try_fire_dive_boost_for", "try_fire_torpedo_salvo_for",
		"try_fire_flak_cloud_for", "try_fire_cloak_for",
		"try_fire_pd_surge_for", "try_fire_siege_mode_for",
		"try_passive_siege", "try_passive_long_lance",
		"try_passive_pd_surge", "frigate_picket_dest",
		"try_stealth_dagger_cloak", "try_passive_flak_cloud",
		"try_passive_split_s", "fire_split_s",
		"missile_lock_broken", "gunship_protectee",
	]
	eq("WingCombat carries all 18 ability handlers", names.size(), 18)
	var have: Dictionary = {}
	# Script-typed local — see docs/conventions.md § Reflection on scripts.
	var wc_script: Script = WingCombat
	for m: Dictionary in wc_script.get_script_method_list():
		have[String(m["name"])] = true
	for n: String in names:
		ok("WingCombat.%s exists" % n, have.has(n))


# ---------------------------------------------------------------------------
# missile_lock_broken — the truth table a guided projectile reads every frame.
# ---------------------------------------------------------------------------

func _test_missile_lock_broken(v: Node) -> void:
	v._mission_time = 10.0
	var u = _craft("FIGHTER", 1, 0)
	ok("a plain target holds the lock", not v._missile_lock_broken(u))

	u.cloak_until = 12.0
	ok("an active cloak breaks the lock", v._missile_lock_broken(u))

	# Firing opens a decloak window; while it is open the lock holds again.
	u.cloak_decloak_until = 11.0
	ok("…but not inside the post-shot decloak window",
		not v._missile_lock_broken(u))

	u.cloak_until = -1.0
	u.cloak_decloak_until = 0.0
	u.splits_until = 12.0
	ok("an active Split-S breaks the lock", v._missile_lock_broken(u))


# ---------------------------------------------------------------------------
# Dive Boost — a wing-level charge that stamps every craft.
# ---------------------------------------------------------------------------

func _test_dive_boost_fans_out(v: Node) -> void:
	_clear(v)
	v._mission_time = 20.0
	var wing: Array = [_craft("HEAVY_FIGHTER", 3, 0), _craft("HEAVY_FIGHTER", 3, 1),
		_craft("HEAVY_FIGHTER", 3, 2)]
	var leader = wing[0]
	leader.dive_charges = 1
	_register(v, 3, wing)

	v._try_fire_dive_boost_for(leader)
	eq("the dive charge is spent on the leader", leader.dive_charges, 0)
	for c in wing:
		approx("every craft gets DIVE_MULT", c.speed_mul, TV.DIVE_MULT)
		approx("every craft gets the same dive_until",
			c.dive_until, 20.0 + TV.DIVE_DURATION)
	_clear(v)


func _test_dive_boost_gates(v: Node) -> void:
	_clear(v)
	v._mission_time = 20.0
	# Wrong airframe — a Fighter has no dive, and the call must not spend.
	var wrong: Array = [_craft("FIGHTER", 4, 0)]
	wrong[0].dive_charges = 1
	_register(v, 4, wrong)
	v._try_fire_dive_boost_for(wrong[0])
	eq("a non-HEAVY_FIGHTER never spends a dive charge", wrong[0].dive_charges, 1)

	# Already boosted — speed_mul > 1 blocks a second dive.
	var hf: Array = [_craft("HEAVY_FIGHTER", 5, 0)]
	hf[0].dive_charges = 1
	hf[0].speed_mul = TV.DIVE_MULT
	_register(v, 5, hf)
	v._try_fire_dive_boost_for(hf[0])
	eq("a boosted wing cannot re-dive", hf[0].dive_charges, 1)

	# A docked / dead craft is rejected outright.
	var docked: Array = [_craft("HEAVY_FIGHTER", 6, 0)]
	docked[0].dive_charges = 1
	docked[0].docked = true
	_register(v, 6, docked)
	v._try_fire_dive_boost_for(docked[0])
	eq("a docked wing cannot dive", docked[0].dive_charges, 1)
	_clear(v)


# ---------------------------------------------------------------------------
# Stealth Fighter cloak — same wing-level shape, RECON airframe.
# ---------------------------------------------------------------------------

func _test_cloak_fans_out(v: Node) -> void:
	_clear(v)
	v._mission_time = 30.0
	var wing: Array = [_craft("RECON", 7, 0), _craft("RECON", 7, 1)]
	var leader = wing[0]
	leader.cloak_charges = 1
	_register(v, 7, wing)

	WingCombat.try_fire_cloak_for(v, leader)
	eq("the cloak charge is spent", leader.cloak_charges, 0)
	for c in wing:
		approx("every craft cloaks for CLOAK_DURATION",
			c.cloak_until, 30.0 + TV.CLOAK_DURATION)

	# Re-firing while cloaked is blocked (and costs nothing).
	leader.cloak_charges = 1
	WingCombat.try_fire_cloak_for(v, leader)
	eq("a cloaked wing cannot re-cloak", leader.cloak_charges, 1)
	_clear(v)


# ---------------------------------------------------------------------------
# Cruiser Siege Mode — the asteroid-field block is the interesting gate: it
# aborts WITHOUT consuming the charge, because siege promises an anchor and
# _apply_hazard_pushback would drag the hull anyway.
# ---------------------------------------------------------------------------

func _test_siege_asteroid_block(v: Node) -> void:
	_clear(v)
	v._mission_time = 40.0
	var cruiser = _craft("CRUISER", 8, 0)
	cruiser.siege_charges = 1
	cruiser.velocity = Vector2(10.0, 0.0)
	_register(v, 8, [cruiser])
	v._hazards = [{"kind": "asteroid", "center": cruiser.position, "radius": 400.0}]

	WingCombat.try_fire_siege_mode_for(v, cruiser)
	eq("siege inside an asteroid field spends no charge", cruiser.siege_charges, 1)
	ok("…and does not anchor", cruiser.siege_until <= v._mission_time)
	approx("…and leaves velocity alone", cruiser.velocity.x, 10.0)
	_clear(v)


func _test_siege_commits_when_clear(v: Node) -> void:
	_clear(v)
	v._mission_time = 40.0
	var cruiser = _craft("CRUISER", 9, 0)
	cruiser.siege_charges = 1
	cruiser.velocity = Vector2(10.0, 0.0)
	_register(v, 9, [cruiser])

	WingCombat.try_fire_siege_mode_for(v, cruiser)
	eq("a clear cruiser spends the siege charge", cruiser.siege_charges, 0)
	approx("…anchors for CAP_SIEGE_DURATION",
		cruiser.siege_until, 40.0 + TV.CAP_SIEGE_DURATION)
	approx("…and bleeds velocity to zero instantly", cruiser.velocity.length(), 0.0)
	_clear(v)


func _test_passive_siege_gates(v: Node) -> void:
	_clear(v)
	v._mission_time = 40.0
	# An AI-controlled cruiser never auto-sieges (passive triggers are a
	# player-commanded convenience, not an enemy behaviour).
	var bot = _craft("CRUISER", 10, 0)
	bot.ai_controlled = true
	bot.siege_charges = 1
	_register(v, 10, [bot])
	v._try_passive_siege(bot)
	eq("an AI cruiser never auto-sieges", bot.siege_charges, 1)

	# AUTO-SIEGE flipped off holds the charge.
	var held = _craft("CRUISER", 11, 0)
	held.siege_charges = 1
	held.stance["AUTO-SIEGE"] = false
	_register(v, 11, [held])
	v._try_passive_siege(held)
	eq("AUTO-SIEGE off holds the charge", held.siege_charges, 1)
	_clear(v)


# ---------------------------------------------------------------------------
# Fighter Split-S. fire_split_s is the stamp; try_passive_split_s is the
# trigger, and its `delta` accumulator is the one float the move had to carry
# across untouched.
# ---------------------------------------------------------------------------

func _test_split_s_fans_out(v: Node) -> void:
	_clear(v)
	v._mission_time = 50.0
	var wing: Array = [_craft("FIGHTER", 12, 0), _craft("FIGHTER", 12, 1)]
	var leader = wing[0]
	leader.splits_charges = 1
	leader.fighter_tail_timer = 1.5
	var base_turn: float = 2.5
	for c in wing:
		c.turn_rate = base_turn
	_register(v, 12, wing)

	WingCombat.fire_split_s(v, leader)
	eq("the Split-S charge is spent", leader.splits_charges, 0)
	approx("the tail timer resets on fire", leader.fighter_tail_timer, 0.0)
	approx("the re-fire lockout spans duration + cooldown",
		leader.splits_cooldown_until,
		50.0 + TV.FIGHTER_SPLITS_DURATION + TV.FIGHTER_SPLITS_COOLDOWN)
	for c in wing:
		approx("every craft gets the speed multiplier",
			c.speed_mul, TV.FIGHTER_SPLITS_SPEED_MUL)
		approx("every craft's turn_rate is scaled, not replaced",
			c.turn_rate, base_turn * TV.FIGHTER_SPLITS_TURN_MUL)
		approx("every craft's Split-S window matches the leader's",
			c.splits_until, 50.0 + TV.FIGHTER_SPLITS_DURATION)
	_clear(v)


func _test_split_s_tail_timer_decays(v: Node) -> void:
	_clear(v)
	v._mission_time = 60.0
	var wing: Array = [_craft("FIGHTER", 13, 0), _craft("FIGHTER", 13, 1)]
	var leader = wing[0]
	leader.splits_charges = 1
	leader.fighter_tail_timer = 0.5
	_register(v, 13, wing)

	# No projectiles, no visible chaser: the trigger bleeds the accumulated
	# tail time back down by exactly `delta` and spends nothing.
	v._try_passive_split_s(leader, 0.2)
	approx("no chaser bleeds the tail timer by delta",
		leader.fighter_tail_timer, 0.3)
	eq("…and spends no charge", leader.splits_charges, 1)

	# Three more frames clamp at zero rather than going negative.
	for _i in 3:
		v._try_passive_split_s(leader, 0.2)
	approx("the tail timer clamps at zero", leader.fighter_tail_timer, 0.0)

	# Followers bail before the scan — only the leader carries the timer.
	var follower = wing[1]
	follower.fighter_tail_timer = 0.5
	v._try_passive_split_s(follower, 0.2)
	approx("a follower's timer is never touched",
		follower.fighter_tail_timer, 0.5)
	_clear(v)


# ---------------------------------------------------------------------------
# Frigate picket slot — with nothing visible the picket falls back to the
# carrier's own heading.
# ---------------------------------------------------------------------------

func _test_frigate_picket_fallback(v: Node) -> void:
	_clear(v)
	var carrier = _craft("carrier", 14, 0)
	carrier.is_wing = false
	carrier.is_carrier = true
	carrier.facing = 0.0
	carrier.position = Vector2(4000.0, 4000.0)

	var dest: Vector2 = v._frigate_picket_dest(carrier)
	var want: Vector2 = carrier.position + Vector2.RIGHT * TV.FRIGATE_PICKET_DISTANCE
	approx("with nothing visible the picket sits dead ahead",
		dest.distance_to(want), 0.0, 0.5)
	_clear(v)
