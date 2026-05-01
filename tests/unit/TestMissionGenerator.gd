extends "res://tests/TestBase.gd"


func _init() -> void:
	super("MissionGenerator")


func run() -> void:
	_test_find_hq()
	_test_ratio_to_difficulty()
	_test_bfs_from_friendly()
	_test_border_only_strike()
	_test_border_only_sweep()
	_test_border_only_recon()


func _make_gen() -> Node:
	return load("res://scripts/autoloads/MissionGenerator.gd").new()


func _make_sector(control: int, is_hq: bool = false,
		enemy_fleet: Dictionary = {}) -> SectorData:
	var s := SectorData.new()
	s.control    = control
	s.is_hq      = is_hq
	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "carriers": 0}
	for k in enemy_fleet:
		s.enemy_fleet[k] = enemy_fleet[k]
	s.strategic_value = 2
	s.recompute_strength()
	return s


func _test_find_hq() -> void:
	var gen: Node = _make_gen()
	var sectors: Array = [
		_make_sector(SectorData.SectorControl.FRIENDLY),
		_make_sector(SectorData.SectorControl.FRIENDLY, true),
		_make_sector(SectorData.SectorControl.ENEMY),
	]
	eq("find_hq returns index 1", gen._find_hq(sectors), 1)

	var no_hq: Array = [
		_make_sector(SectorData.SectorControl.FRIENDLY),
		_make_sector(SectorData.SectorControl.ENEMY),
	]
	eq("find_hq returns -1 when no HQ", gen._find_hq(no_hq), -1)
	gen.free()


func _test_ratio_to_difficulty() -> void:
	var gen: Node = _make_gen()
	eq("ratio 0.5 = difficulty 1", gen._ratio_to_difficulty(0.5), 1)
	eq("ratio 1.0 = difficulty 2", gen._ratio_to_difficulty(1.0), 2)
	eq("ratio 1.5 = difficulty 3", gen._ratio_to_difficulty(1.5), 3)
	eq("ratio 2.0 = difficulty 4", gen._ratio_to_difficulty(2.0), 4)
	eq("ratio 3.0 = difficulty 5", gen._ratio_to_difficulty(3.0), 5)
	gen.free()


func _test_bfs_from_friendly() -> void:
	var gen: Node = _make_gen()
	# Linear chain: F(0) — C(1) — E(2) — E(3)
	var sectors: Array = []
	for _i in 4:
		sectors.append(_make_sector(SectorData.SectorControl.ENEMY))
	(sectors[0] as SectorData).control = SectorData.SectorControl.FRIENDLY
	(sectors[1] as SectorData).control = SectorData.SectorControl.CONTESTED
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0, 2]
	(sectors[2] as SectorData).adjacent_indices = [1, 3]
	(sectors[3] as SectorData).adjacent_indices = [2]

	var dists: Array[int] = gen._bfs_from_friendly(sectors)
	eq("dist[0] friendly = 0", dists[0], 0)
	eq("dist[1] 1 hop = 1",    dists[1], 1)
	eq("dist[2] 2 hops = 2",   dists[2], 2)
	eq("dist[3] 3 hops = 3",   dists[3], 3)
	gen.free()


func _test_border_only_strike() -> void:
	var gen: Node = _make_gen()
	# F(0) — E_border(1, has cruiser) — E_deep(2, has cruiser)
	var f := _make_sector(SectorData.SectorControl.FRIENDLY)
	var e_border := _make_sector(SectorData.SectorControl.ENEMY, false, {"cruisers": 1})
	var e_deep   := _make_sector(SectorData.SectorControl.ENEMY, false, {"cruisers": 2})
	f.adjacent_indices       = [1]
	e_border.adjacent_indices = [0, 2]
	e_deep.adjacent_indices   = [1]
	var sectors: Array = [f, e_border, e_deep]

	var m: MissionData = gen._try_strike(sectors, -1)
	ok("strike targets border sector (idx 1), not deep (idx 2)",
		m != null and m.target_sector_idx == 1)
	gen.free()


func _test_border_only_sweep() -> void:
	var gen: Node = _make_gen()
	# F(0) — E_border(1, 2 destroyers) — E_deep(2, 3 destroyers)
	var f        := _make_sector(SectorData.SectorControl.FRIENDLY)
	var e_border := _make_sector(SectorData.SectorControl.ENEMY, false, {"destroyers": 2})
	var e_deep   := _make_sector(SectorData.SectorControl.ENEMY, false, {"destroyers": 3})
	f.adjacent_indices       = [1]
	e_border.adjacent_indices = [0, 2]
	e_deep.adjacent_indices   = [1]
	var sectors: Array = [f, e_border, e_deep]

	var m: MissionData = gen._try_sweep(sectors, -1)
	ok("sweep targets border sector (idx 1), not deep (idx 2)",
		m != null and m.target_sector_idx == 1)
	gen.free()


func _test_border_only_recon() -> void:
	var gen: Node = _make_gen()
	# F(0) — E_border(1) — E_deep(2)
	var f        := _make_sector(SectorData.SectorControl.FRIENDLY)
	var e_border := _make_sector(SectorData.SectorControl.ENEMY)
	var e_deep   := _make_sector(SectorData.SectorControl.ENEMY)
	f.adjacent_indices       = [1]
	e_border.adjacent_indices = [0, 2]
	e_deep.adjacent_indices   = [1]
	var sectors: Array = [f, e_border, e_deep]

	var m: MissionData = gen._try_recon(sectors, -1)
	ok("recon targets border sector (idx 1), not deep (idx 2)",
		m != null and m.target_sector_idx == 1)
	gen.free()
