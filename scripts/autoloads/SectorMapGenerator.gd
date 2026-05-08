class_name SectorMapGenerator

# Generates a procedural sector graph in the style of Elite/Frontier:
#   - N systems scattered in 2D space
#   - Connected by jump range proximity
#   - HQ anchored at one extreme, enemy origin at the other
#   - Systems named via syllable combinator

const MAP_WIDTH  := 1800.0
const MAP_HEIGHT := 1200.0
const JUMP_RANGE := 380.0       # max distance for a direct jump lane
const MIN_LINKS  := 2           # minimum links per node (enforced after proximity pass)

const _SYL_A := ["Al","Be","Ce","De","El","Fa","Ga","He","In","Jo",
				  "Ka","Le","Ma","No","Or","Pe","Ra","Se","Te","Ul",
				  "Ve","Xe","Ys","Zo","Ar","Br","Co","Dr","En","Fr"]
const _SYL_B := ["lar","nis","tar","ron","sol","den","vex","mir","ath",
				  "ber","cor","dun","eth","for","gul","hun","ith","jov",
				  "ker","lun","mor","nox","pax","ryn","sun","tor","ven","zur"]
const _SUFFIX := ["","","","","","" ," Prime"," Minor"," Station"," Reach"," Gate"]


static func generate(count: int, seed_val: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val

	var sectors: Array = []

	# --- 1. Scatter positions with a minimum separation ----------------------
	var positions: Array[Vector2] = []
	var attempts := 0
	while positions.size() < count and attempts < count * 40:
		attempts += 1
		var pos := Vector2(
			rng.randf_range(80.0, MAP_WIDTH  - 80.0),
			rng.randf_range(80.0, MAP_HEIGHT - 80.0)
		)
		if _too_close(pos, positions, 90.0):
			continue
		positions.append(pos)

	count = positions.size()  # actual count after placement

	# --- 2. Create SectorData nodes ------------------------------------------
	var used_names: Dictionary = {}
	for i in count:
		var s := SectorData.new()
		s.position = positions[i]
		s.sector_name = _unique_name(rng, used_names)
		s.strategic_value = rng.randi_range(1, 5)
		sectors.append(s)

	# --- 3. Build adjacency by jump range ------------------------------------
	for i in count:
		for j in range(i + 1, count):
			var d: float = (positions[i] as Vector2).distance_to(positions[j])
			if d <= JUMP_RANGE:
				if not sectors[i].adjacent_indices.has(j):
					sectors[i].adjacent_indices.append(j)
				if not sectors[j].adjacent_indices.has(i):
					sectors[j].adjacent_indices.append(i)

	# --- 4. Enforce minimum links (connect nearest neighbor if isolated) -----
	for i in count:
		while sectors[i].adjacent_indices.size() < MIN_LINKS:
			var nearest := _nearest_not_linked(i, sectors, positions)
			if nearest == -1:
				break
			sectors[i].adjacent_indices.append(nearest)
			sectors[nearest].adjacent_indices.append(i)

	# --- 5. Ensure full connectivity (bridge disconnected components) --------
	_ensure_connected(sectors, positions)

	# --- 6. Anchor HQ and enemy origin at opposite graph extremes ------------
	var hq_idx    := _leftmost(positions)
	var enemy_idx := _rightmost(positions)

	# In the unlikely case they're the same node (tiny map), offset enemy
	if hq_idx == enemy_idx:
		enemy_idx = (hq_idx + 1) % count

	sectors[hq_idx].is_hq           = true
	sectors[enemy_idx].is_enemy_origin = true

	# --- 7. Set initial control & fleets via BFS distance from HQ ----------
	var dist_from_hq    := _bfs_distances(hq_idx,    sectors)
	var dist_from_enemy := _bfs_distances(enemy_idx, sectors)
	var max_dist := 1

	for i in count:
		if dist_from_hq[i] > max_dist:
			max_dist = dist_from_hq[i]

	for i in count:
		var dh: int = dist_from_hq[i]
		var de: int = dist_from_enemy[i]

		if dh < de:
			sectors[i].control = SectorData.SectorControl.FRIENDLY
			_seed_friendly_fleet(sectors[i], rng, dh, sectors[i].is_hq)
		elif de < dh:
			sectors[i].control = SectorData.SectorControl.ENEMY
			_seed_enemy_fleet(sectors[i], rng, de, sectors[i].is_enemy_origin)
		else:
			sectors[i].control = SectorData.SectorControl.CONTESTED
			_seed_contested_fleet(sectors[i], rng)

		# Friendly/contested sectors start scanned (our forces have eyes-on);
		# enemy sectors require a RECON to reveal their roster.
		sectors[i].scanned = sectors[i].control != SectorData.SectorControl.ENEMY
		sectors[i].recompute_strength()

	return sectors


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

static func _too_close(pos: Vector2, existing: Array[Vector2], min_d: float) -> bool:
	for p in existing:
		if pos.distance_to(p) < min_d:
			return true
	return false


static func _unique_name(rng: RandomNumberGenerator, used: Dictionary) -> String:
	var name_str := ""
	var tries := 0
	while tries < 100:
		tries += 1
		name_str = (_SYL_A[rng.randi() % _SYL_A.size()]
				  + _SYL_B[rng.randi() % _SYL_B.size()]
				  + _SUFFIX[rng.randi() % _SUFFIX.size()])
		if not used.has(name_str):
			used[name_str] = true
			return name_str
	return "Sector-%d" % rng.randi_range(100, 999)


static func _nearest_not_linked(idx: int, sectors: Array, positions: Array[Vector2]) -> int:
	var best := -1
	var best_d := INF
	for j in sectors.size():
		if j == idx or sectors[idx].adjacent_indices.has(j):
			continue
		var d: float = (positions[idx] as Vector2).distance_to(positions[j])
		if d < best_d:
			best_d = d
			best = j
	return best


static func _ensure_connected(sectors: Array, positions: Array[Vector2]) -> void:
	var n := sectors.size()
	for _pass in range(n):
		var comp := _find_components(sectors, n)
		if comp.size() == 1:
			break
		# Connect the two closest nodes from different components
		var best_i := -1
		var best_j := -1
		var best_d := INF
		for i in n:
			for j in range(i + 1, n):
				if comp[i] == comp[j]:
					continue
				var d: float = (positions[i] as Vector2).distance_to(positions[j])
				if d < best_d:
					best_d = d
					best_i = i
					best_j = j
		if best_i == -1:
			break
		sectors[best_i].adjacent_indices.append(best_j)
		sectors[best_j].adjacent_indices.append(best_i)


static func _find_components(sectors: Array, n: int) -> Array[int]:
	var comp: Array[int] = []
	comp.resize(n)
	comp.fill(-1)
	var c := 0
	for start in n:
		if comp[start] != -1:
			continue
		var queue := [start]
		while queue.size() > 0:
			var cur: int = queue.pop_front()
			if comp[cur] != -1:
				continue
			comp[cur] = c
			for nb in sectors[cur].adjacent_indices:
				if comp[nb] == -1:
					queue.append(nb)
		c += 1
	return comp


static func _bfs_distances(start: int, sectors: Array) -> Array[int]:
	var n := sectors.size()
	var dist: Array[int] = []
	dist.resize(n)
	dist.fill(-1)
	dist[start] = 0
	var queue := [start]
	while queue.size() > 0:
		var cur: int = queue.pop_front()
		for nb in sectors[cur].adjacent_indices:
			if dist[nb] == -1:
				dist[nb] = dist[cur] + 1
				queue.append(nb)
	# Unreachable nodes get max int (shouldn't happen after connectivity pass)
	for i in n:
		if dist[i] == -1:
			dist[i] = 9999
	return dist


static func _leftmost(positions: Array[Vector2]) -> int:
	var best := 0
	for i in positions.size():
		if positions[i].x < positions[best].x:
			best = i
	return best


static func _rightmost(positions: Array[Vector2]) -> int:
	var best := 0
	for i in positions.size():
		if positions[i].x > positions[best].x:
			best = i
	return best


static func _seed_friendly_fleet(s: SectorData, _rng: RandomNumberGenerator,
		dist: int, is_hq: bool) -> void:
	# Cap-shaped initial fleet.
	#   Anchor (HQ): 100 % of cap on every class.
	#   1 hop away:  60 % rounded, all classes.
	#   Further:     30 % on frigates only.
	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.friendly_fleet = _cap_shaped_fleet(s, dist, is_hq)


static func _seed_enemy_fleet(s: SectorData, _rng: RandomNumberGenerator,
		dist: int, is_origin: bool) -> void:
	s.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.enemy_fleet = _cap_shaped_fleet(s, dist, is_origin)


static func _seed_contested_fleet(s: SectorData, _rng: RandomNumberGenerator) -> void:
	# Contested sectors start empty — fleets converge on them via migration.
	s.enemy_fleet    = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}


static func _cap_shaped_fleet(s: SectorData, dist: int, is_anchor: bool) -> Dictionary:
	var caps: Dictionary = s.garrison_cap()
	if is_anchor:
		return _scale_caps(caps, 1.0, false)
	elif dist <= 1:
		return _scale_caps(caps, 0.6, false)
	else:
		return _scale_caps(caps, 0.3, true)


static func _scale_caps(caps: Dictionary, frac: float, frigates_only: bool) -> Dictionary:
	var out := {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	for k: String in caps:
		if frigates_only and k != "frigates":
			continue
		out[k] = int(round(float(caps[k]) * frac))
	return out
