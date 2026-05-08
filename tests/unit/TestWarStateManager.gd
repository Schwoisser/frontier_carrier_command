extends "res://tests/TestBase.gd"


func _init() -> void:
	super("WarStateManager")


func run() -> void:
	_test_ticks_for_damage()
	_test_evaluate_flip()
	_test_recompute_supply_tier()
	_test_apply_mission_kills()
	_test_count_control()
	_test_mark_scanned()
	_test_flip_unlocks_intel()


func _make_sectors(controls: Array) -> Array:
	var result: Array = []
	for c in controls:
		var s := SectorData.new()
		s.control = c
		result.append(s)
	return result


func _test_ticks_for_damage() -> void:
	# Uses static logic — instantiate directly without autoload
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	eq("hull 1.0 = 1 tick",  wsm.ticks_for_damage(1.0), 1)
	eq("hull 0.9 = 1 tick",  wsm.ticks_for_damage(0.9), 1)
	eq("hull 0.89 = 2 ticks", wsm.ticks_for_damage(0.89), 2)
	eq("hull 0.6 = 2 ticks",  wsm.ticks_for_damage(0.6), 2)
	eq("hull 0.59 = 4 ticks", wsm.ticks_for_damage(0.59), 4)
	eq("hull 0.3 = 4 ticks",  wsm.ticks_for_damage(0.3), 4)
	eq("hull 0.29 = 7 ticks", wsm.ticks_for_damage(0.29), 7)
	eq("hull 0.0 = 7 ticks",  wsm.ticks_for_damage(0.0), 7)
	wsm.free()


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
