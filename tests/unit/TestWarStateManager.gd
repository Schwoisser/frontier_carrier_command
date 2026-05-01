extends "res://tests/TestBase.gd"


func _init() -> void:
	super("WarStateManager")


func run() -> void:
	_test_ticks_for_damage()
	_test_evaluate_flip()
	_test_recompute_supply_tier()
	_test_modify_strength()
	_test_count_control()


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


func _test_modify_strength() -> void:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	var s := SectorData.new()
	s.friendly_strength = 5.0
	s.enemy_strength    = 3.0

	wsm._modify_strength(s, true,  2.0)
	approx("add 2 to friendly", s.friendly_strength, 7.0)

	wsm._modify_strength(s, false, -1.0)
	approx("subtract 1 from enemy (floor 0)", s.enemy_strength, 2.0)

	wsm._modify_strength(s, false, -99.0)
	approx("enemy floor at 0.0", s.enemy_strength, 0.0)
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
