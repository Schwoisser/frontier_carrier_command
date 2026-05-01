extends "res://tests/TestBase.gd"


func _init() -> void:
	super("SectorMapGenerator")


func run() -> void:
	_test_bfs_distances()
	_test_rightmost()
	_test_find_components_connected()
	_test_find_components_disconnected()


func _make_sector() -> SectorData:
	var s := SectorData.new()
	s.control = SectorData.SectorControl.CONTESTED
	return s


func _test_bfs_distances() -> void:
	# Linear: 0 — 1 — 2 — 3
	var sectors: Array = []
	for _i in 4:
		sectors.append(_make_sector())
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0, 2]
	(sectors[2] as SectorData).adjacent_indices = [1, 3]
	(sectors[3] as SectorData).adjacent_indices = [2]

	var dists: Array[int] = SectorMapGenerator._bfs_distances(0, sectors)
	eq("dist 0→0 = 0", dists[0], 0)
	eq("dist 0→1 = 1", dists[1], 1)
	eq("dist 0→2 = 2", dists[2], 2)
	eq("dist 0→3 = 3", dists[3], 3)

	# From node 2
	var dists2: Array[int] = SectorMapGenerator._bfs_distances(2, sectors)
	eq("dist 2→0 = 2", dists2[0], 2)
	eq("dist 2→3 = 1", dists2[3], 1)


func _test_rightmost() -> void:
	var positions: Array[Vector2] = [
		Vector2(0.0, 100.0),
		Vector2(500.0, 200.0),
		Vector2(200.0, 50.0),
	]
	eq("rightmost is index 1", SectorMapGenerator._rightmost(positions), 1)


func _test_find_components_connected() -> void:
	# Fully connected graph: 0—1—2—3
	var sectors: Array = []
	for _i in 4:
		sectors.append(_make_sector())
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0, 2]
	(sectors[2] as SectorData).adjacent_indices = [1, 3]
	(sectors[3] as SectorData).adjacent_indices = [2]

	var comp: Array[int] = SectorMapGenerator._find_components(sectors, 4)
	# All nodes in same component — all component IDs should be equal
	ok("fully connected: all same component",
		comp[0] == comp[1] and comp[1] == comp[2] and comp[2] == comp[3])


func _test_find_components_disconnected() -> void:
	# Two disconnected components: {0,1} and {2,3}
	var sectors: Array = []
	for _i in 4:
		sectors.append(_make_sector())
	(sectors[0] as SectorData).adjacent_indices = [1]
	(sectors[1] as SectorData).adjacent_indices = [0]
	(sectors[2] as SectorData).adjacent_indices = [3]
	(sectors[3] as SectorData).adjacent_indices = [2]

	var comp: Array[int] = SectorMapGenerator._find_components(sectors, 4)
	ok("nodes 0 and 1 in same component", comp[0] == comp[1])
	ok("nodes 2 and 3 in same component", comp[2] == comp[3])
	ok("components 0-1 and 2-3 are different", comp[0] != comp[2])
