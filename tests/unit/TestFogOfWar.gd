extends "res://tests/TestBase.gd"

# =============================================================================
#  TestFogOfWar — drives the REAL TacticalView._update_visibility().
#
#  This suite used to reimplement the fog pass over Dictionary fakes and assert
#  against its own copy (RefactorPlan 0.2). The copy drifted twice over: it
#  auto-revealed the primary target (removed from the real code), it carried a
#  world 2.8x too small, and every detect range in it was stale. A detection
#  regression — the one thing this file exists to catch — could not fail it.
#
#  Rules now in force here:
#    * Constants are READ off the live script (`TV.WORLD_W`, `TV.ENEMY_STATS`,
#      `TV.WING_STATS`), never retyped.
#    * Visibility assertions run the real `_update_visibility()` on a mounted
#      TacticalView with a controlled unit set installed in `_units`.
#    * The stat-table COLUMN indices are pinned against the real spawn paths
#      (`_new_enemy` reads ENEMY_STATS[4]; `_spawn_player_craft` reads
#      WING_STATS[6]) rather than trusted from a comment.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")

const SEED: int = 0x5EED_F06
const SECTORS: int = 18

# Stat-table column indices for detect_range. Pinned by
# _test_stat_table_columns against what the real spawn functions read.
const E_DETECT := 4   # ENEMY_STATS [speed, atk, def, atk_range, DETECT, patrol, accel, turn]
const W_DETECT := 6   # WING_STATS  [speed, atk, def, atk_range, accel, turn, DETECT]


func _init() -> void:
	super("FogOfWar")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()

	# Table-shape / spawn-path tests run first, while the live sector fleet is
	# still intact — the scenario tests below replace `_units` wholesale.
	_test_world_size()
	_test_stat_table_columns(v)
	_test_detect_ranges(v)
	_test_enemy_detect_ranges()
	_test_scout_standoff_clears_every_sensor()

	_test_basic_visibility(v)
	_test_visibility_is_reciprocal(v)
	_test_out_of_range_hidden(v)
	_test_primary_is_not_auto_revealed(v)
	_test_dead_friendly_no_detection(v)
	_test_docked_friendly_no_detection(v)
	_test_dead_enemy_excluded(v)
	_test_zero_detect_range_no_detection(v)
	_test_multiple_friendlies_extend_coverage(v)
	_test_boundary_exactly_at_range(v)
	_test_boundary_just_outside_range(v)
	_test_cloaked_enemy_stays_hidden(v)
	_test_nebula_halves_sensor_reach(v)
	_test_vis_arrays_match_the_sets(v)

	_unmount(v)
	GameManager.new_campaign(SECTORS, SEED)


# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------

func _mount() -> Node:
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _rng() -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	return rng


# A bare TUnit carrying only the fields _update_visibility reads. Real class,
# real defaults — the rest of the unit stays at its production defaults so a
# newly-added gate in the fog pass shows up here instead of being mirrored away.
func _unit(id: int, team: int, hull: float, docked: bool,
		detect_range: float, pos: Vector2, utype: String = "frigate"):
	var u = TV.TUnit.new()
	u.id = id
	u.team = team
	u.hull = hull
	u.docked = docked
	u.detect_range = detect_range
	u.position = pos
	u.unit_type = utype
	return u


# Install a controlled unit set on the mounted view and neutralise the other
# inputs of the fog pass (hazards, sensor pings, cloak revealers) so a scenario
# exercises the plain range test. The nebula / cloak cases set their own.
func _install(v: Node, units: Array) -> void:
	v._units.clear()
	for u in units:
		v._units[u.id] = u
	v._hazards = []
	v._pings = []
	v._cloak_revealers = 0
	v._primary_id = -1


# Install + wipe both sides' contact memory + run the real pass from t=0.
func _fog(v: Node, units: Array) -> void:
	_install(v, units)
	v._last_known_by_team = {0: {}, 1: {}}
	v._mission_time = 0.0
	v._update_visibility()


func _sees_enemy(v: Node, id: int) -> bool:
	return v._vis_set_for(0).has(id)


func _sees_friendly(v: Node, id: int) -> bool:
	return v._vis_set_for(1).has(id)


# ---------------------------------------------------------------------------
# Constants / tables
# ---------------------------------------------------------------------------

func _test_world_size() -> void:
	eq("WORLD_W", TV.WORLD_W, 19800.0)
	eq("WORLD_H", TV.WORLD_H, 14140.0)
	ok("the world is wider than it is tall", TV.WORLD_W > TV.WORLD_H)
	# A Scout's sensor bubble must stay small against the map, or fog is free.
	ok("the map is many Scout sensor-diameters across",
		TV.WORLD_W > TV.WING_STATS["SCOUT"][W_DETECT] * 8.0)


# The column indices above are an assumption about two tables; this pins them
# to the spawn code that actually reads them. If a column is inserted into
# either table, this fails here rather than silently testing the wrong number.
func _test_stat_table_columns(v: Node) -> void:
	eq("ENEMY_STATS rows are 8 wide", (TV.ENEMY_STATS["frigate"] as Array).size(), 8)
	eq("WING_STATS rows are 7 wide", (TV.WING_STATS["SCOUT"] as Array).size(), 7)

	# _new_enemy: u.detect_range = stats[4]
	var foe = v._new_enemy("frigate", Vector2(9000.0, 7000.0), _rng())
	approx("a spawned NPC frigate carries ENEMY_STATS[4] as its detect range",
		foe.detect_range, float((TV.ENEMY_STATS["frigate"] as Array)[E_DETECT]))

	# _spawn_player_craft: u.detect_range = stats[6]
	var craft = _first_federation_wing(v)
	ok("the mounted sector has a player wing to check", craft != null)
	if craft != null:
		approx("a spawned player craft carries WING_STATS[6] as its detect range",
			craft.detect_range,
			float((TV.WING_STATS[craft.unit_type] as Array)[W_DETECT]))


func _first_federation_wing(v: Node):
	var ids: Array = v._units.keys()
	ids.sort()
	for id: int in ids:
		var u = v._units[id]
		# Federation hulls only — a faction hull scales the table through
		# FactionHulls.wing_stats, so the raw column would not match.
		if u.is_wing and not u.ai_controlled and u.traits == null \
				and TV.WING_STATS.has(u.unit_type):
			return u
	return null


func _test_detect_ranges(v: Node) -> void:
	# Sensor reach is per-airframe, not one flat number: Scout is the sensor
	# platform, Recon sits between it and the line craft, everything else is 500.
	approx("SCOUT detect", float(TV.WING_STATS["SCOUT"][W_DETECT]), 1000.0)
	approx("RECON detect", float(TV.WING_STATS["RECON"][W_DETECT]), 800.0)
	approx("FIGHTER detect", float(TV.WING_STATS["FIGHTER"][W_DETECT]), 500.0)
	approx("FRIGATE detect", float(TV.WING_STATS["FRIGATE"][W_DETECT]), 620.0)
	ok("SCOUT out-senses RECON",
		float(TV.WING_STATS["SCOUT"][W_DETECT]) > float(TV.WING_STATS["RECON"][W_DETECT]))
	for key: String in ["FIGHTER", "HEAVY_FIGHTER", "BOMBER", "GUNSHIP", "SHUTTLE"]:
		ok("RECON out-senses %s" % key,
			float(TV.WING_STATS["RECON"][W_DETECT])
				> float(TV.WING_STATS[key][W_DETECT]))

	# The carrier's sensor reach is a spawn-site literal, not a table entry —
	# read it off the live carrier rather than retyping it. The point of the
	# original assertion stands: scouts cover ground the carrier cannot.
	var carrier = v._units.get(v._carrier_id)
	ok("the mounted sector has a carrier", carrier != null)
	if carrier != null:
		ok("every wing out-senses the carrier it flies from",
			float(TV.WING_STATS["FIGHTER"][W_DETECT]) > carrier.detect_range)
		ok("the carrier still has sensors of its own", carrier.detect_range > 0.0)


func _test_enemy_detect_ranges() -> void:
	# Enemy AI aggro ranges. Capital classes mirror the player airframes.
	approx("enemy frigate detect",
		float(TV.ENEMY_STATS["frigate"][E_DETECT]), 620.0)
	approx("enemy destroyer detect",
		float(TV.ENEMY_STATS["destroyer"][E_DETECT]), 500.0)
	approx("enemy cruiser detect",
		float(TV.ENEMY_STATS["cruiser"][E_DETECT]), 500.0)
	eq("enemy carrier is sensor-blind (escorts do the seeing)",
		float(TV.ENEMY_STATS["carrier"][E_DETECT]), 0.0)
	eq("enemy support carrier is sensor-blind too",
		float(TV.ENEMY_STATS["support_carrier"][E_DETECT]), 0.0)
	ok("the frigate is the enemy picket (longest reach of the classes)",
		float(TV.ENEMY_STATS["frigate"][E_DETECT])
			>= float(TV.ENEMY_STATS["destroyer"][E_DETECT]))
	# Enemy capital detect mirrors the matching player airframe exactly — the
	# parity rule in docs/combat-units.md § Enemy Capitals.
	for pair in [["frigate", "FRIGATE"], ["destroyer", "DESTROYER"], ["cruiser", "CRUISER"]]:
		approx("%s detect matches the player %s" % pair,
			float(TV.ENEMY_STATS[pair[0]][E_DETECT]),
			float(TV.WING_STATS[pair[1]][W_DETECT]))


# SCOUT_SAFE_DIST is the standoff a SCOUT / RECON airframe holds on RECON order.
# Enemy detect range IS aggro range (docs/combat.md § Fog of War), so "safe" can
# only mean OUTSIDE EVERY enemy sensor envelope — and the standoff must still
# sit inside the retreating airframe's own sensors, because the retreat only
# considers enemies in the side's visibility set.
#
# This used to pin the opposite: the constant was 520 against a 620 px frigate
# picket, and the suite asserted `> destroyer(500)` and `< frigate(620)` — the
# broken relationship recorded as reality. Both bounds are now DERIVED from the
# live tables, so a stat change that re-breaks the invariant fails here instead
# of being retyped into agreement.
func _test_scout_standoff_clears_every_sensor() -> void:
	var worst: float = 0.0
	var worst_name: String = ""
	for key_v in TV.ENEMY_STATS:
		var d: float = float(TV.ENEMY_STATS[key_v][E_DETECT])
		if d > worst:
			worst = d
			worst_name = String(key_v)
	# Carrier-launched enemy small craft fly the player airframes, so their
	# sensors count toward the envelope too (docs/combat-units.md).
	for key: String in ["FIGHTER", "HEAVY_FIGHTER", "BOMBER"]:
		var dw: float = float(TV.WING_STATS[key][W_DETECT])
		if dw > worst:
			worst = dw
			worst_name = key
	ok("the longest enemy sensor reach is the %s at %.0f px" % [worst_name, worst],
		worst > 0.0)
	ok("SCOUT_SAFE_DIST %.0f clears every enemy sensor envelope (%s, %.0f)"
			% [TV.SCOUT_SAFE_DIST, worst_name, worst],
		TV.SCOUT_SAFE_DIST > worst)
	# The other bound: a standoff at or beyond the airframe's own detect range
	# would make it break away from contacts it cannot see, so it could never
	# observe anything.
	for key: String in ["SCOUT", "RECON"]:
		ok("%s out-senses its own standoff (%.0f > %.0f)"
				% [key, float(TV.WING_STATS[key][W_DETECT]), TV.SCOUT_SAFE_DIST],
			float(TV.WING_STATS[key][W_DETECT]) > TV.SCOUT_SAFE_DIST)


# ---------------------------------------------------------------------------
# Visibility — real _update_visibility()
# ---------------------------------------------------------------------------

func _test_basic_visibility(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2(100.0, 100.0)),            # friendly wing
		_unit(2, 1, 1.0, false, 0.0, Vector2(100.0 + dr - 1.0, 100.0)), # enemy, just inside
	])
	ok("an enemy inside wing sensor range is visible", _sees_enemy(v, 2))
	ok("the friendly is not in the enemy-contact set", not _sees_enemy(v, 1))
	ok("a sensorless enemy sees nothing back", not _sees_friendly(v, 1))


# The real pass resolves BOTH directions from one distance compute. The old
# mirror only modelled "friendly sees enemy", so a regression in the enemy's
# view of the player was invisible to this suite.
func _test_visibility_is_reciprocal(v: Node) -> void:
	_fog(v, [
		_unit(1, 0, 1.0, false,   0.0, Vector2.ZERO),          # blind friendly
		_unit(2, 1, 1.0, false, 600.0, Vector2(300.0, 0.0)),   # enemy with sensors
	])
	ok("an enemy with sensors sees the blind friendly", _sees_friendly(v, 1))
	ok("…and the blind friendly does not see it back", not _sees_enemy(v, 2))

	_fog(v, [
		_unit(1, 0, 1.0, false, 600.0, Vector2.ZERO),
		_unit(2, 1, 1.0, false, 600.0, Vector2(300.0, 0.0)),
	])
	ok("two sensor-equipped sides see each other",
		_sees_enemy(v, 2) and _sees_friendly(v, 1))


func _test_out_of_range_hidden(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2.ZERO),
		_unit(2, 1, 1.0, false, 0.0, Vector2(dr + 100.0, 0.0)),
	])
	ok("an enemy beyond wing sensor range is hidden", not _sees_enemy(v, 2))


# REGRESSION GUARD, inverted deliberately. The primary mission target used to
# be revealed for free; TacticalView._update_visibility removed that ("Primary
# target is NOT auto-revealed — players must scout to it like any other
# enemy"). The old mirror still handed it out.
func _test_primary_is_not_auto_revealed(v: Node) -> void:
	var dr: float = TV.WING_STATS["SCOUT"][W_DETECT]
	var primary = _unit(7, 1, 1.0, false, 0.0, Vector2(TV.WORLD_W - 100.0, TV.WORLD_H - 100.0))
	primary.is_primary_target = true
	_fog(v, [_unit(1, 0, 1.0, false, dr, Vector2.ZERO), primary])
	v._primary_id = 7
	v._update_visibility()
	ok("the primary target out of sensor range is NOT revealed", not _sees_enemy(v, 7))
	ok("…and leaves no last-known contact either",
		not v._last_known_for(0).has(7))

	# …and with no friendly on the map at all it is still hidden.
	_fog(v, [primary])
	v._primary_id = 7
	v._update_visibility()
	ok("the primary target is not revealed to an empty fleet", not _sees_enemy(v, 7))


func _test_dead_friendly_no_detection(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 0.0, false, dr,  Vector2.ZERO),            # dead
		_unit(2, 1, 1.0, false, 0.0, Vector2(200.0, 0.0)),
	])
	ok("a dead friendly detects nothing", not _sees_enemy(v, 2))


func _test_docked_friendly_no_detection(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, true,  dr,  Vector2.ZERO),            # in the bay
		_unit(2, 1, 1.0, false, 0.0, Vector2(200.0, 0.0)),
	])
	ok("a docked wing detects nothing", not _sees_enemy(v, 2))

	# The same rule binds the other side: a docked enemy is neither seer nor seen.
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2.ZERO),
		_unit(2, 1, 1.0, true,  0.0, Vector2(200.0, 0.0)),
	])
	ok("a docked enemy is not a contact", not _sees_enemy(v, 2))


func _test_dead_enemy_excluded(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2.ZERO),
		_unit(2, 1, 0.0, false, 0.0, Vector2(100.0, 0.0)),     # dead
	])
	ok("a dead enemy is not added to the contact set", not _sees_enemy(v, 2))


func _test_zero_detect_range_no_detection(v: Node) -> void:
	_fog(v, [
		_unit(1, 0, 1.0, false, 0.0, Vector2.ZERO),            # no sensors
		_unit(2, 1, 1.0, false, 0.0, Vector2(50.0, 0.0)),      # 50 px away
	])
	ok("a sensorless friendly sees nothing, however close", not _sees_enemy(v, 2))


func _test_multiple_friendlies_extend_coverage(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2.ZERO),
		_unit(2, 0, 1.0, false, dr,  Vector2(dr * 2.0, 0.0)),
		# 2*dr from the left wing (hidden alone), dr/2 from the right one.
		_unit(3, 1, 1.0, false, 0.0, Vector2(dr * 2.5, 0.0)),
	])
	ok("a second wing reveals what the first cannot", _sees_enemy(v, 3))


func _test_boundary_exactly_at_range(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2.ZERO),
		_unit(2, 1, 1.0, false, 0.0, Vector2(dr, 0.0)),
	])
	ok("an enemy exactly at detect_range is visible (<=)", _sees_enemy(v, 2))


func _test_boundary_just_outside_range(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2.ZERO),
		_unit(2, 1, 1.0, false, 0.0, Vector2(dr + 1.0, 0.0)),
	])
	ok("one pixel past detect_range is hidden", not _sees_enemy(v, 2))


func _test_cloaked_enemy_stays_hidden(v: Node) -> void:
	var dr: float = TV.WING_STATS["SCOUT"][W_DETECT]
	var ghost = _unit(2, 1, 1.0, false, 0.0, Vector2(100.0, 0.0))
	_install(v, [_unit(1, 0, 1.0, false, dr, Vector2.ZERO), ghost])
	v._last_known_by_team = {0: {}, 1: {}}
	v._mission_time = 10.0
	ghost.cloak_until = 20.0          # cloak live
	ghost.cloak_decloak_until = 0.0   # not held decloaked
	v._update_visibility()
	ok("a cloaked enemy 100 px away is still hidden", not _sees_enemy(v, 2))

	# Firing (or a reveal) opens a decloak window — then it is seen.
	ghost.cloak_decloak_until = 11.0
	v._update_visibility()
	ok("…and is seen the moment its cloak drops", _sees_enemy(v, 2))


func _test_nebula_halves_sensor_reach(v: Node) -> void:
	var dr: float = TV.WING_STATS["SCOUT"][W_DETECT]
	var inside: float = dr * TV.NEBULA_SENSOR_MULT
	var at := Vector2(5000.0, 5000.0)
	var units := [
		_unit(1, 0, 1.0, false, dr,  at),
		_unit(2, 1, 1.0, false, 0.0, at + Vector2(inside + 50.0, 0.0)),
	]
	_fog(v, units)
	ok("in clear space the contact is well inside sensor range", _sees_enemy(v, 2))

	# One nebula blob wide enough to swallow both units.
	_install(v, units)
	v._hazards = [{
		"kind": "nebula",
		"center": at,
		"radius": 4000.0,
		"blobs": [{"off": Vector2.ZERO, "r": 4000.0}],
	}]
	v._last_known_by_team = {0: {}, 1: {}}
	v._mission_time = 0.0
	v._update_visibility()
	ok("the same contact drops out inside a nebula", not _sees_enemy(v, 2))

	# …and reappears once it closes inside the halved reach.
	units[1].position = at + Vector2(inside - 50.0, 0.0)
	v._update_visibility()
	ok("inside the halved reach it is seen again", _sees_enemy(v, 2))


# _vis_units_by_team is the per-tick materialisation every target picker walks.
# It must agree with the id sets, or the pickers and the HUD disagree.
func _test_vis_arrays_match_the_sets(v: Node) -> void:
	var dr: float = TV.WING_STATS["FIGHTER"][W_DETECT]
	_fog(v, [
		_unit(1, 0, 1.0, false, dr,  Vector2.ZERO),
		_unit(2, 1, 1.0, false, dr,  Vector2(200.0, 0.0)),
		_unit(3, 1, 1.0, false, 0.0, Vector2(dr * 3.0, 0.0)),   # far, hidden
	])
	var arr0: Array = v._vis_units_for(0)
	eq("side 0's visible-opponent array has exactly the seen enemy", arr0.size(), 1)
	if arr0.size() == 1:
		eq("…and it is the right unit", arr0[0].id, 2)
	var arr1: Array = v._vis_units_for(1)
	eq("side 1's array has the friendly its frigate sees", arr1.size(), 1)
	if arr1.size() == 1:
		eq("…and it is the right unit", arr1[0].id, 1)
	ok("the hidden enemy is in neither array and neither set",
		not _sees_enemy(v, 3))

	# Last-known memory is written from the same sets, for both sides.
	ok("the seen enemy is remembered by side 0", v._last_known_for(0).has(2))
	ok("the unseen enemy is not", not v._last_known_for(0).has(3))
	approx("the remembered position is where it was seen",
		float((v._last_known_for(0)[2]["pos"] as Vector2).x), 200.0)
