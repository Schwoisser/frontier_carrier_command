extends RefCounted

# Per-side visibility, contact memory and spatial queries. The grid built at
# the end of one tick is shared with movement and weapons on the next tick.

const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Cloak reveal (hull data `cloak_reveal_range`). A cloaked unit inside a
# revealing opponent's range is held decloaked until the next visibility pass,
# through the same window that firing while cloaked opens — so every cloak
# check in the sim (fog, target pickers, missile lock) agrees without knowing
# about factions.
func _reveal_cloaked() -> void:
	var hold: float = tv._mission_time + TV.SIM_DT * 1.5
	for r: TV.TUnit in tv._units.values():
		if r.cloak_reveal_range <= 0.0 or r.hull <= 0.0 or r.docked:
			continue
		var r2: float = r.cloak_reveal_range * r.cloak_reveal_range
		for o: TV.TUnit in tv._units.values():
			if o.team == r.team or o.hull <= 0.0 or o.docked \
					or o.cloak_until <= tv._mission_time or o.cloak_decloak_until >= hold:
				continue
			if o.position.distance_squared_to(r.position) <= r2:
				o.cloak_decloak_until = hold


# Rebuild the per-team spatial hash buckets. Live-and-undocked only — query
# helpers don't have to re-filter on hull/dock. Called once per frame from
# _update_visibility; queries in the next frame's AI run see ≤1-frame stale
# positions, same staleness model as _visible_enemy_ids.
func _rebuild_unit_grid() -> void:
	tv._grid_t0.clear()
	tv._grid_t1.clear()
	for u: TV.TUnit in tv._units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		var key := Vector2i(
			floori(u.position.x / float(TV._GRID_BUCKET)),
			floori(u.position.y / float(TV._GRID_BUCKET))
		)
		var grid: Dictionary = tv._grid_t1 if u.team == 1 else tv._grid_t0
		var arr: Array = grid.get(key, [])
		arr.append(u)
		grid[key] = arr


# Spatial-hash nearest query. Walks the (max_dist / _GRID_BUCKET + 1)-ring of
# buckets around `from`. fog_visible respects _visible_enemy_ids when team == 1
# (the player's fog rules); team-0 queries ignore it.
func _bucket_nearest(from: Vector2, team: int, max_dist: float, fog_visible: bool) -> TV.TUnit:
	var grid: Dictionary = tv._grid_t1 if team == 1 else tv._grid_t0
	if grid.is_empty():
		return null
	var radius_buckets := int(ceil(max_dist / float(TV._GRID_BUCKET))) + 1
	var cx := floori(from.x / float(TV._GRID_BUCKET))
	var cy := floori(from.y / float(TV._GRID_BUCKET))
	var best: TV.TUnit = null
	var best_d2 := max_dist * max_dist
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), [])
			for u: TV.TUnit in bucket:
				# hull/dock pre-filtered by _rebuild_unit_grid; recheck guards
				# against same-frame deaths between rebuild and query.
				if u.hull <= 0.0 or u.docked:
					continue
				if fog_visible and team == 1 and not tv._visible_enemy_ids.has(u.id):
					continue
				var d2 := from.distance_squared_to(u.position)
				if d2 < best_d2:
					best_d2 = d2
					best = u
	return best


# Bucket-ring candidate sweep — returns every live, undocked team unit inside
# `max_dist` of `from`. Same staleness contract as _bucket_nearest (≤1-frame
# stale positions). Callers do their own per-unit scoring; the bucket walk
# only narrows the candidate set so the scoring loop runs on ~K hits instead
# of all N units.
func _bucket_unit_candidates(from: Vector2, team: int, max_dist: float) -> Array:
	var out: Array = []
	var grid: Dictionary = tv._grid_t1 if team == 1 else tv._grid_t0
	if grid.is_empty():
		return out
	var radius_buckets := int(ceil(max_dist / float(TV._GRID_BUCKET))) + 1
	var cx := floori(from.x / float(TV._GRID_BUCKET))
	var cy := floori(from.y / float(TV._GRID_BUCKET))
	var r2 := max_dist * max_dist
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), [])
			for u: TV.TUnit in bucket:
				if u.hull <= 0.0 or u.docked:
					continue
				if from.distance_squared_to(u.position) <= r2:
					out.append(u)
	return out


func _nearest_enemy_to_carrier(carrier: TV.TUnit, max_range: float) -> TV.TUnit:
	if carrier.team == 0:
		return _bucket_nearest(carrier.position, 1, max_range, true)
	# A team-1 commander's carrier (PvP / bot): nearest team-0 unit its side
	# sees. _bucket_nearest's fog filter only knows team 0's view.
	var best: TV.TUnit = null
	var best_d2 := INF
	var seen: Dictionary = tv._vis_set_for(carrier.team)
	for u: TV.TUnit in _bucket_unit_candidates(carrier.position, 0, max_range):
		if not seen.has(u.id):
			continue
		var d2 := carrier.position.distance_squared_to(u.position)
		if d2 < best_d2:
			best_d2 = d2
			best = u
	return best


# Nearest opponent visible to `team` (default 0 — the single-player player
# side). Walks the per-side visible array rather than every unit in the sim:
# this is called per craft per tick, so an O(all units) scan here cost ~10k
# iterations a tick at match scale.
func _nearest_visible_enemy(from: Vector2, prefer_types: Array,
		team: int = 0) -> TV.TUnit:
	var best: TV.TUnit = null
	var best_d2 := INF
	for u: TV.TUnit in tv._vis_units_for(team):
		if prefer_types.size() > 0 and not prefer_types.has(u.unit_type):
			continue
		var d2 := from.distance_squared_to(u.position)
		if d2 < best_d2:
			best_d2 = d2
			best = u
	return best


func _nearest_last_known_pos(from: Vector2, team: int, prefer_types: Array) -> Vector2:
	var best_pos := Vector2.ZERO
	var best_d2  := INF
	var mem: Dictionary = tv._last_known_for(team)
	for id: int in mem:
		var u: TV.TUnit = tv._units.get(id) as TV.TUnit
		if u != null and u.hull <= 0.0:
			continue
		var lk: Dictionary = mem[id]
		if prefer_types.size() > 0 and not prefer_types.has(lk["type"] as String):
			continue
		var lp: Vector2 = lk["pos"] as Vector2
		var d2 := from.distance_squared_to(lp)
		if d2 < best_d2:
			best_d2 = d2
			best_pos = lp
	return best_pos


func _nearest_enemy_to_pos(from: Vector2, max_dist: float) -> TV.TUnit:
	# Mirror of _nearest_friendly_in_range for team-0 NPC capitals — finds the
	# closest live team-1 unit within range. Ignores fog (NPC capitals don't
	# share the player's sensor restrictions).
	return _bucket_nearest(from, 1, max_dist, false)


func _nearest_team_unit(from: Vector2, team: int) -> TV.TUnit:
	# Closest live undocked unit on the given team (no range cap) — used by
	# the hunter ai_state to vector toward the player. Walks the per-tick team
	# roster (_team_roster) instead of all of _units; same _units order and the
	# same strict-< first-minimum, so the pick is identical.
	var best: TV.TUnit = null
	var best_d2 := INF
	for u: TV.TUnit in _team_roster(team):
		if u.hull <= 0.0 or u.docked:
			continue
		var d2 := from.distance_squared_to(u.position)
		if d2 < best_d2:
			best_d2 = d2
			best = u
	return best


func _team_roster(team: int) -> Array:
	var key := Vector3i(tv._sim_tick, tv._units.size(), tv._next_id)
	if tv._team_roster_key[team] != key:
		var arr: Array = []
		for u: TV.TUnit in tv._units.values():
			if u.team == team:
				arr.append(u)
		tv._team_roster_cache[team] = arr
		tv._team_roster_key[team] = key
	return tv._team_roster_cache[team]


func _nearest_friendly_in_range(from: Vector2, max_dist: float) -> TV.TUnit:
	return _bucket_nearest(from, 0, max_dist, false)
