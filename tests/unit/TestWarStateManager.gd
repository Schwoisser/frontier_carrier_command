extends "res://tests/TestBase.gd"


func _init() -> void:
	super("WarStateManager")


func run() -> void:
	_test_evaluate_flip()
	_test_recompute_supply_tier()
	_test_apply_mission_kills()
	_test_count_control()
	_test_mark_scanned()
	_test_flip_unlocks_intel()
	_test_ticks_for_repair()
	_test_advance_war()
	_test_hq_index()
	_test_occupied_sector_exempt()
	_test_eval_flip_defer()
	_test_reinforcement_side_routing()
	_test_formations_carry_no_ui_label()


func _make_sectors(controls: Array) -> Array:
	var result: Array = []
	for c in controls:
		var s := SectorData.new()
		s.control = c
		result.append(s)
	return result


func _test_evaluate_flip() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm.sectors = _make_sectors([SectorData.SectorControl.FRIENDLY])

	var s: SectorData = wsm.sectors[0]
	s.enemy_strength   = 10.0
	s.friendly_strength = 1.0
	# enemy_strength > friendly * 1.8 → should flip toward CONTESTED then ENEMY
	wsm._evaluate_flip(0)
	eq("FRIENDLY flips to CONTESTED under pressure", s.control, SectorData.SectorControl.CONTESTED)

	wsm._evaluate_flip(0)
	eq("CONTESTED flips to ENEMY under continued pressure", s.control, SectorData.SectorControl.ENEMY)

	# Reverse: friendly overwhelms
	s.friendly_strength = 20.0
	s.enemy_strength    = 1.0
	wsm._evaluate_flip(0)
	eq("ENEMY flips to CONTESTED under friendly dominance", s.control, SectorData.SectorControl.CONTESTED)
	wsm._evaluate_flip(0)
	eq("CONTESTED flips to FRIENDLY under friendly dominance", s.control, SectorData.SectorControl.FRIENDLY)
	wsm.free()


func _test_recompute_supply_tier() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	# 10 sectors: 7 friendly, 2 contested, 1 enemy → ratio 0.7 → tier 4
	wsm.sectors = _make_sectors([
		SectorData.SectorControl.FRIENDLY, SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.FRIENDLY, SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.FRIENDLY, SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.CONTESTED, SectorData.SectorControl.CONTESTED,
		SectorData.SectorControl.ENEMY,
	])
	wsm.supply_tier = 1   # reset so change is detected
	wsm._recompute_supply_tier()
	eq("7/10 friendly = tier 4", wsm.supply_tier, 4)

	# 5 friendly, 5 enemy → ratio 0.5 → tier 3
	wsm.sectors = _make_sectors([
		SectorData.SectorControl.FRIENDLY, SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.FRIENDLY, SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.ENEMY, SectorData.SectorControl.ENEMY,
		SectorData.SectorControl.ENEMY, SectorData.SectorControl.ENEMY,
		SectorData.SectorControl.ENEMY,
	])
	wsm.supply_tier = 4
	wsm._recompute_supply_tier()
	eq("5/10 friendly = tier 3", wsm.supply_tier, 3)

	# 1 friendly, 9 enemy → ratio 0.1 → tier 1
	wsm.sectors = _make_sectors([
		SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.ENEMY, SectorData.SectorControl.ENEMY,
		SectorData.SectorControl.ENEMY, SectorData.SectorControl.ENEMY,
		SectorData.SectorControl.ENEMY, SectorData.SectorControl.ENEMY,
		SectorData.SectorControl.ENEMY, SectorData.SectorControl.ENEMY,
		SectorData.SectorControl.ENEMY,
	])
	wsm.supply_tier = 4
	wsm._recompute_supply_tier()
	eq("1/10 friendly = tier 1", wsm.supply_tier, 1)
	wsm.free()


func _test_apply_mission_kills() -> void:
	# apply_mission_kills replaces the old _modify_strength: it decrements the
	# sector's enemy_fleet by the killed counts and recomputes derived strength.
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	var s := SectorData.new()
	s.control = SectorData.SectorControl.ENEMY
	s.enemy_fleet = {"frigates": 3, "destroyers": 2, "cruisers": 1, "carriers": 0}
	s.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s.recompute_strength()
	wsm.sectors = [s]

	wsm.apply_mission_kills(0, {"frigates": 1, "destroyers": 1})
	eq("apply_mission_kills decrements frigates",   int(s.enemy_fleet["frigates"]),   2)
	eq("apply_mission_kills decrements destroyers", int(s.enemy_fleet["destroyers"]), 1)
	# Strength: 2*1 + 1*2 + 1*4 = 8.0
	approx("apply_mission_kills recomputes strength", s.enemy_strength, 8.0)

	# Floor at zero
	wsm.apply_mission_kills(0, {"frigates": 99})
	eq("apply_mission_kills floors at 0", int(s.enemy_fleet["frigates"]), 0)

	# Out-of-range index is a no-op
	wsm.apply_mission_kills(99, {"frigates": 1})
	eq("apply_mission_kills oob is no-op", int(s.enemy_fleet["destroyers"]), 1)
	wsm.free()


func _test_eval_flip_defer() -> void:
	# Mechanism B: apply_mission_kills/apply_friendly_losses with eval_flip=false
	# record the roster change but do NOT flip; a later evaluate_flip_now settles
	# it. Used by flip-suppressed missions so the occupied sector can't flip
	# mid-fight (banner vs control coherence).
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	var s := SectorData.new()
	s.control = SectorData.SectorControl.ENEMY
	# Enemy strength heavily dominant; killing the screen tips it past FLIP_RATIO.
	s.enemy_fleet = {"frigates": 6, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s.friendly_fleet = {"frigates": 5, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s.recompute_strength()
	wsm.sectors = [s]

	# Deferred: roster decrements but control stays ENEMY even though friendly
	# now dominates (6-5 enemy → kill 5 enemy frigates → 1 vs 5 friendly).
	wsm.apply_mission_kills(0, {"frigates": 5}, false)
	eq("deferred kills decrement roster", int(s.enemy_fleet["frigates"]), 1)
	eq("deferred flip does NOT change control",
		int(s.control), int(SectorData.SectorControl.ENEMY))

	# Settle on demand — now the flip evaluates from the final roster.
	wsm.evaluate_flip_now(0)
	ok("evaluate_flip_now settles the deferred flip",
		int(s.control) != int(SectorData.SectorControl.ENEMY))

	# Default arg keeps backward-compatible immediate flip.
	var s2 := SectorData.new()
	s2.control = SectorData.SectorControl.ENEMY
	s2.enemy_fleet = {"frigates": 1, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s2.friendly_fleet = {"frigates": 6, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s2.recompute_strength()
	wsm.sectors = [s2]
	wsm.apply_mission_kills(0, {})   # eval_flip defaults true
	ok("default eval_flip still flips immediately",
		int(s2.control) != int(SectorData.SectorControl.ENEMY))
	wsm.free()


func _test_count_control() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm.sectors = _make_sectors([
		SectorData.SectorControl.FRIENDLY, SectorData.SectorControl.FRIENDLY,
		SectorData.SectorControl.CONTESTED,
		SectorData.SectorControl.ENEMY,
	])
	eq("count FRIENDLY = 2", wsm._count_control(SectorData.SectorControl.FRIENDLY), 2)
	eq("count CONTESTED = 1", wsm._count_control(SectorData.SectorControl.CONTESTED), 1)
	eq("count ENEMY = 1",    wsm._count_control(SectorData.SectorControl.ENEMY), 1)
	wsm.free()


func _test_mark_scanned() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm.sectors = _make_sectors([
		SectorData.SectorControl.ENEMY,
		SectorData.SectorControl.ENEMY,
	])
	ok("scan starts false", not wsm.sectors[0].scanned)
	wsm.mark_scanned(0)
	ok("mark_scanned flips flag", wsm.sectors[0].scanned)
	ok("mark_scanned leaves siblings", not wsm.sectors[1].scanned)
	wsm.mark_scanned(99)  # OOB no-op
	eq("OOB scan keeps size", wsm.sectors.size(), 2)
	wsm.free()


func _test_flip_unlocks_intel() -> void:
	# When an enemy sector flips toward us, the scan flag should auto-set so
	# the player inherits ground-truth intel from the recapture.
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	var s := SectorData.new()
	s.control = SectorData.SectorControl.ENEMY
	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0}
	s.friendly_fleet = {"frigates": 5, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0}
	s.scanned = false
	s.recompute_strength()
	wsm.sectors = [s]
	wsm._evaluate_flip(0)
	ok("flip away from ENEMY scans the sector", s.scanned)
	wsm.free()


func _test_ticks_for_repair() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	eq("no repair = 0 ticks",          wsm.ticks_for_repair(1.0, 1.0), 0)
	eq("negative repair = 0 ticks",    wsm.ticks_for_repair(0.8, 0.5), 0)
	eq("tiny repair = 1 tick",         wsm.ticks_for_repair(0.95, 1.0), 1)
	eq("0.15 repair = 1 tick",         wsm.ticks_for_repair(0.5, 0.65), 1)
	eq("0.30 repair = 2 ticks",        wsm.ticks_for_repair(0.5, 0.8), 2)
	eq("full-from-zero caps at 7",     wsm.ticks_for_repair(0.0, 1.0), 7)
	wsm.free()


func _test_advance_war() -> void:
	# advance_war wraps tick() and emits war_advanced; n<1 is a no-op.
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm.sectors = _make_sectors([SectorData.SectorControl.FRIENDLY])
	var before: int = wsm.war_tick_count
	wsm.advance_war(0, "noop")
	eq("advance_war(0) is a no-op", wsm.war_tick_count, before)
	wsm.advance_war(2, "jump")
	eq("advance_war(2) ticks twice", wsm.war_tick_count, before + 2)
	wsm.free()


func _test_hq_index() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	var a := SectorData.new()
	var b := SectorData.new()
	b.is_hq = true
	wsm.sectors = [a, b]
	eq("hq_index finds the HQ sector", wsm.hq_index(), 1)
	# No HQ flagged → fall back to 0
	var wsm2: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm2.sectors = _make_sectors([SectorData.SectorControl.FRIENDLY])
	eq("hq_index falls back to 0", wsm2.hq_index(), 0)
	wsm.free()
	wsm2.free()


func _test_occupied_sector_exempt() -> void:
	# The occupied sector is skipped by global production AND flip resolution,
	# but combat (apply_mission_kills) still flips it directly.
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	var occupied := SectorData.new()
	occupied.control = SectorData.SectorControl.ENEMY
	occupied.strategic_value = 5
	occupied.enemy_fleet = {"frigates": 1, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0}
	occupied.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0}
	occupied.recompute_strength()
	wsm.sectors = [occupied]
	wsm.set_current_sector(0)

	# Production is skipped for the occupied sector.
	wsm._produce_fleets()
	eq("occupied sector produces nothing", int(occupied.enemy_fleet["frigates"]), 1)

	# Global flip resolution skips it even under overwhelming friendly strength.
	occupied.friendly_strength = 100.0
	occupied.enemy_strength = 1.0
	wsm._resolve_pressure()
	eq("occupied sector exempt from global flip", occupied.control,
		SectorData.SectorControl.ENEMY)

	# But a direct combat hook still flips it.
	wsm._evaluate_flip(0)
	ok("direct _evaluate_flip still flips occupied sector",
		occupied.control != SectorData.SectorControl.ENEMY)
	wsm.free()


func _test_reinforcement_side_routing() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm.sectors = _make_sectors([SectorData.SectorControl.CONTESTED])
	var s: SectorData = wsm.sectors[0]
	# Start both fleets empty so we can read each side's delta cleanly.
	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0}
	s.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0}
	s.recompute_strength()

	# Enemy reinforcement bumps enemy_fleet and leaves friendly_fleet untouched.
	wsm.apply_enemy_reinforcement(0, {"cruisers": 2, "destroyers": 1})
	eq("enemy reinforcement adds enemy cruisers", int(s.enemy_fleet["cruisers"]), 2)
	eq("enemy reinforcement adds enemy destroyers", int(s.enemy_fleet["destroyers"]), 1)
	eq("enemy reinforcement leaves friendly cruisers", int(s.friendly_fleet["cruisers"]), 0)
	eq("enemy reinforcement leaves friendly destroyers", int(s.friendly_fleet["destroyers"]), 0)
	ok("enemy reinforcement lifts enemy strength", s.enemy_strength > 0.0)

	# Friendly reinforcement bumps friendly_fleet and leaves enemy_fleet untouched.
	wsm.apply_friendly_reinforcement(0, {"cruisers": 3})
	eq("friendly reinforcement adds friendly cruisers", int(s.friendly_fleet["cruisers"]), 3)
	eq("friendly reinforcement leaves enemy cruisers", int(s.enemy_fleet["cruisers"]), 2)

	# The legacy friendly name and the side-1 primitive route to the same fleets.
	wsm.apply_reinforcement(0, 1, {"frigates": 4})
	eq("side-1 primitive adds enemy frigates", int(s.enemy_fleet["frigates"]), 4)
	eq("side-1 primitive leaves friendly frigates", int(s.friendly_fleet["frigates"]), 0)
	wsm.apply_reinforcement(0, 0, {"frigates": 5})
	eq("side-0 primitive adds friendly frigates", int(s.friendly_fleet["frigates"]), 5)
	eq("side-0 primitive leaves enemy frigates", int(s.enemy_fleet["frigates"]), 4)

	# Non-positive counts are ignored (mirror of apply_kills floor behaviour).
	wsm.apply_enemy_reinforcement(0, {"cruisers": 0, "destroyers": -2})
	eq("zero count is a no-op", int(s.enemy_fleet["cruisers"]), 2)
	eq("negative count is a no-op", int(s.enemy_fleet["destroyers"]), 1)

	# Out-of-range sector is a safe no-op.
	wsm.apply_enemy_reinforcement(99, {"frigates": 1})
	ok("out-of-range reinforcement is a no-op", true)
	wsm.free()


# top_migration_formations hands the UI a numeric size_class and nothing else:
# this autoload is sim state and must not mint presentation strings (the
# SMALL/MEDIUM/LARGE wording now lives with the panel that draws it).
func _test_formations_carry_no_ui_label() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm.sectors = _make_sectors([
		SectorData.SectorControl.FRIENDLY, SectorData.SectorControl.CONTESTED])
	wsm.migration_events = [
		{"from": 0, "to": 1, "side": 0, "frigates": 1, "capitals": 0, "size_class": 1},
		{"from": 1, "to": 0, "side": 1, "frigates": 1, "capitals": 1, "size_class": 3},
	]
	var top: Array = wsm.top_migration_formations(6)
	eq("both formations returned", top.size(), 2)
	eq("sorted largest-first", int((top[0] as Dictionary)["size_class"]), 3)
	ok("entries carry the numeric size class", (top[0] as Dictionary).has("size_class"))
	ok("no UI label stamped into sim data", not (top[0] as Dictionary).has("size_label"))
	ok("migration_size_label is gone from the sim autoload",
		not wsm.has_method("migration_size_label"))
	# Copies, not the live log — mutating the result must not reach the autoload.
	(top[0] as Dictionary)["size_class"] = 99
	var again: Array = wsm.top_migration_formations(6)
	eq("returned entries are copies", int((again[0] as Dictionary)["size_class"]), 3)
	eq("limit caps the count", (wsm.top_migration_formations(1) as Array).size(), 1)
	wsm.free()
