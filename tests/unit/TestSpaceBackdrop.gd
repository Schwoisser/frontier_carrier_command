extends "res://tests/TestBase.gd"

# Space backdrop regions (scripts/render/SpaceBackdrop.gd, specs/backgrounds.md).
# Render only — nothing here touches the sim.
#
#   1. region_map is deterministic: same sectors + seed → same regions, and a
#      save-style round trip of the positions does not move a sector.
#   2. Every region shows up on a map with enough sectors; the HQ is always
#      GIANT_EDGE; regions are patches (a sector mostly shares a region with a
#      neighbour), and small maps still answer.
#   3. The mapping reads sectors without changing them, and a stale index
#      still answers.
#   4. Every region has a far tile and a mid tile; a body where one is listed.
#   5. The sim never consults it: only TacticalView's background hook names
#      the backdrop, compute_state_hash does not, and no other script outside
#      scripts/render does.

const SpaceBackdrop = preload("res://scripts/render/SpaceBackdrop.gd")
const TV_PATH: String = "res://scripts/ui/TacticalView.gd"


func _init() -> void:
	super("SpaceBackdrop")


func run() -> void:
	_test_deterministic()
	_test_coverage()
	_test_pure()
	_test_art()
	_test_sim_never_reads()


func _test_deterministic() -> void:
	for seed_val: int in [1, 4242, 987654321]:
		var a: Array = SectorMapGenerator.generate(35, seed_val)
		var b: Array = SectorMapGenerator.generate(35, seed_val)
		var ra: PackedInt32Array = SpaceBackdrop.region_map(a, seed_val)
		eq("same map, same regions (seed %d)" % seed_val, ra,
			SpaceBackdrop.region_map(b, seed_val))
		eq("one region per sector (seed %d)" % seed_val, ra.size(), a.size())
		# A save writes positions as JSON numbers; nudge them like a lossy
		# round trip would.
		for s: SectorData in b:
			s.position = Vector2(float("%.4f" % s.position.x), float("%.4f" % s.position.y))
		eq("position round trip keeps regions (seed %d)" % seed_val, ra,
			SpaceBackdrop.region_map(b, seed_val))


func _test_coverage() -> void:
	var orders: Dictionary = {}
	for seed_val: int in range(100, 140):
		var sectors: Array = SectorMapGenerator.generate(35, seed_val)
		var rm: PackedInt32Array = SpaceBackdrop.region_map(sectors, seed_val)
		var seen: Dictionary = {}
		var with_twin: int = 0
		for i in rm.size():
			seen[rm[i]] = true
			if rm[i] < 0 or rm[i] >= SpaceBackdrop.COUNT:
				ok("region in range (seed %d sector %d)" % [seed_val, i], false)
			var s: SectorData = sectors[i]
			if s.is_hq and rm[i] != SpaceBackdrop.Region.GIANT_EDGE:
				ok("HQ is GIANT_EDGE (seed %d)" % seed_val, false)
			for nb: int in s.adjacent_indices:
				if rm[nb] == rm[i]:
					with_twin += 1
					break
		if seen.size() != SpaceBackdrop.COUNT:
			ok("all %d regions on the map (seed %d, got %d)" % [
				SpaceBackdrop.COUNT, seed_val, seen.size()], false)
		if with_twin * 2 < rm.size():
			ok("regions are patches (seed %d: %d of %d share with a neighbour)" % [
				seed_val, with_twin, rm.size()], false)
		for i in rm.size():
			if (sectors[i] as SectorData).is_enemy_origin:
				orders[rm[i]] = true
	ok("40 maps: every region present, HQ = giant, patches hold", true)
	ok("the seed shuffles which region sits where (%d distinct)" % orders.size(),
		orders.size() >= 4)
	# Small maps.
	eq("empty map", SpaceBackdrop.region_map([], 5).size(), 0)
	var small: Array = SectorMapGenerator.generate(4, 7)
	var rs: PackedInt32Array = SpaceBackdrop.region_map(small, 7)
	eq("small map answers for every sector", rs.size(), small.size())


func _test_pure() -> void:
	var sectors: Array = SectorMapGenerator.generate(20, 77)
	var before: Array = []
	for s: SectorData in sectors:
		before.append([s.sector_name, s.position, s.control, s.is_hq,
			s.enemy_fleet.duplicate(), s.friendly_fleet.duplicate()])
	SpaceBackdrop.region_map(sectors, 77)
	var same: bool = true
	for i in sectors.size():
		var s: SectorData = sectors[i]
		same = same and before[i] == [s.sector_name, s.position, s.control, s.is_hq,
			s.enemy_fleet, s.friendly_fleet]
	ok("region_map leaves the sectors untouched", same)
	var r: int = SpaceBackdrop.region_for_sector(-1)
	ok("a stale sector index still gets a region", r >= 0 and r < SpaceBackdrop.COUNT)
	r = SpaceBackdrop.region_for_sector(99999)
	ok("an out-of-range sector index still gets a region", r >= 0 and r < SpaceBackdrop.COUNT)


func _test_art() -> void:
	eq("REGIONS matches the enum", SpaceBackdrop.REGIONS.size(), SpaceBackdrop.COUNT)
	var ids: Dictionary = {}
	for r: int in SpaceBackdrop.COUNT:
		var id: String = SpaceBackdrop.region_id(r)
		ids[id] = true
		ok("%s has a far tile" % id, SpaceBackdrop.tex(r, "far") != null)
		ok("%s has a mid tile" % id, SpaceBackdrop.tex(r, "mid") != null)
		if (SpaceBackdrop.REGIONS[r] as Dictionary).has("body_px"):
			ok("%s has its body" % id, SpaceBackdrop.tex(r, "body") != null)
	eq("region ids are unique", ids.size(), SpaceBackdrop.COUNT)
	# Parallax order: nearer layers pan and zoom more, and even the nearest
	# still moves slower than the play field at the widest zoom.
	var far: Dictionary = SpaceBackdrop.LAYER_FAR
	var body: Dictionary = SpaceBackdrop.LAYER_BODY
	var mid: Dictionary = SpaceBackdrop.LAYER_MID
	ok("pan: far < body < mid", far["pan"] < body["pan"] and body["pan"] < mid["pan"])
	ok("zoom: far < body < mid < 1", far["zoom"] < body["zoom"]
		and body["zoom"] < mid["zoom"] and mid["zoom"] < 1.0)
	var z: float = 0.045
	ok("mid layer slower than the play field at the widest zoom",
		float(mid["pan"]) * pow(z / SpaceBackdrop.REF_ZOOM, float(mid["zoom"])) < z)


func _test_sim_never_reads() -> void:
	var src: String = FileAccess.get_file_as_string(TV_PATH)
	var lines: PackedStringArray = src.split("\n")
	var in_hook: bool = false
	var in_hash: bool = false
	var stray: Array = []
	var hash_refs: int = 0
	var hook_seen: bool = false
	for i in lines.size():
		var line: String = lines[i]
		if line.begins_with("func "):
			in_hook = line.begins_with("func _backdrop_view(")
			in_hash = line.begins_with("func compute_state_hash(")
			hook_seen = hook_seen or in_hook
		var names_it: bool = line.contains("_backdrop") or line.contains("SpaceBackdrop")
		if not names_it or line.strip_edges().begins_with("#"):
			continue
		if in_hash:
			hash_refs += 1
		var allowed: bool = in_hook \
			or line.begins_with("const SpaceBackdrop = preload(") \
			or line.begins_with("var _backdrop: SpaceBackdrop") \
			or line.contains("_backdrop_view()")
		if not allowed:
			stray.append(i + 1)
	ok("TacticalView has the backdrop hook", hook_seen)
	eq("compute_state_hash never names the backdrop", hash_refs, 0)
	ok("only the background hook names the backdrop (stray lines: %s)" % str(stray),
		stray.is_empty())
	# Nothing else under scripts/ (outside scripts/render) refers to it.
	var users: Array = []
	_scan("res://scripts", users)
	ok("no other script reads the backdrop (%s)" % str(users), users.is_empty())


func _scan(dir_path: String, users: Array) -> void:
	var d := DirAccess.open(dir_path)
	if d == null:
		return
	for sub: String in d.get_directories():
		if dir_path == "res://scripts" and sub == "render":
			continue
		_scan(dir_path + "/" + sub, users)
	for f: String in d.get_files():
		var p: String = dir_path + "/" + f
		if not f.ends_with(".gd") or p == TV_PATH:
			continue
		if FileAccess.get_file_as_string(p).contains("SpaceBackdrop"):
			users.append(p)
