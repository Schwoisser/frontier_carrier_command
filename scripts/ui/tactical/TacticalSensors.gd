extends RefCounted

# Per-side visibility, contact memory and spatial queries. The grid built at
# the end of one tick is shared with movement and weapons on the next tick.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")

var tv: TV
var _team_roster_cache: Array = [[], []]
var _team_roster_key: Array = [Vector3i(-1, -1, -1), Vector3i(-1, -1, -1)]


func _init(view: TV) -> void:
	tv = view


func _update_visibility() -> void:
	if tv._cloak_revealers > 0:
		_reveal_cloaked()
	tv._visible_enemy_ids.clear()
	tv._visible_friendly_ids.clear()
	_detect_contacts()
	_apply_pings()

	# HOOK on_visibility — both sets are built; a faction may add or remove ids.
	for f: int in tv._active_factions:
		FactionHulls.handler(f).on_visibility(tv)

	_rebuild_visible_units()
	_update_contact_memory()
	_rebuild_unit_grid()


func _detect_contacts() -> void:
	# Primary target is NOT auto-revealed — players must scout to it like any
	# other enemy. Removes a free-information shortcut and rewards Scout /
	# Stealth Fighter use. See docs/combat.md § Fog of War.

	# Snapshot both teams in one pass and resolve both directions of visibility
	# in a single nested loop — one d² compute per (friendly, enemy) pair feeds
	# both _visible_enemy_ids (friendly sees enemy) and _visible_friendly_ids
	# (enemy sees friendly). Cloaked units on either side are excluded; nebula
	# obscures symmetrically.
	var neb_mult2 := Balance.NEBULA_SENSOR_MULT * Balance.NEBULA_SENSOR_MULT

	var f_id:      PackedInt32Array  = PackedInt32Array()
	var f_pos:     PackedVector2Array = PackedVector2Array()
	var f_dr2:     PackedFloat32Array = PackedFloat32Array()
	var f_eff2:    PackedFloat32Array = PackedFloat32Array()
	var f_in_neb:  Array[bool]        = []
	var f_cloaked: Array[bool]        = []

	var e_id:      PackedInt32Array  = PackedInt32Array()
	var e_pos:     PackedVector2Array = PackedVector2Array()
	var e_dr2:     PackedFloat32Array = PackedFloat32Array()
	var e_eff2:    PackedFloat32Array = PackedFloat32Array()
	var e_in_neb:  Array[bool]        = []
	var e_cloaked: Array[bool]        = []

	for u: TUnit in tv._units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		var is_cloaked: bool = u.cloak_until > tv._mission_time \
				and u.cloak_decloak_until <= tv._mission_time
		# Sensorless units can be seen but contribute no detection range.
		var dr2: float = 0.0
		if u.detect_range > 0.0:
			dr2 = u.detect_range * u.detect_range
		var in_neb: bool = tv._in_nebula(u.position)
		if u.team == 0:
			f_id.append(u.id)
			f_pos.append(u.position)
			f_dr2.append(dr2)
			f_eff2.append(dr2 * neb_mult2)
			f_in_neb.append(in_neb)
			f_cloaked.append(is_cloaked)
		elif u.team == 1:
			e_id.append(u.id)
			e_pos.append(u.position)
			e_dr2.append(dr2)
			e_eff2.append(dr2 * neb_mult2)
			e_in_neb.append(in_neb)
			e_cloaked.append(is_cloaked)

	var nf := f_id.size()
	var ne := e_id.size()

	# Visibility is a SET membership problem, so a pair stops being interesting
	# the moment both of its directions are settled. Tracking that explicitly
	# turns the hot inner loop from "always compute a distance and do two
	# Dictionary.has() lookups" into "usually skip" — at match scale this loop
	# is 84 x 84 pairs per tick, and in a brawl most units are mutually visible
	# within the first few ticks, so most of that work was re-deriving a known
	# answer. f_seen is a byte array rather than a Dictionary lookup for the
	# same reason.
	var f_seen: PackedByteArray = PackedByteArray()
	f_seen.resize(nf)   # zero-filled
	for ei in ne:
		var ep:        Vector2 = e_pos[ei]
		var e_neb:     bool    = e_in_neb[ei]
		var e_dr2v:    float   = e_dr2[ei]
		var e_eff2v:   float   = e_eff2[ei]
		var e_cloak:   bool    = e_cloaked[ei]
		var e_id_v:    int     = e_id[ei]
		# A cloaked enemy can never be seen; a sensorless one can never see.
		# If both hold there is nothing this enemy can contribute at all.
		var e_done: bool  = e_cloak
		var e_blind: bool = e_dr2v <= 0.0
		if e_done and e_blind:
			continue
		for fi in nf:
			# "Nothing left to learn from this friendly": either it is already
			# visible to the enemy side, or it can never become visible.
			var f_done: bool = e_blind or f_cloaked[fi] or f_seen[fi] == 1
			if e_done and f_done:
				continue
			var d2 := ep.distance_squared_to(f_pos[fi])
			var nebbed: bool = e_neb or f_in_neb[fi]

			# Friendly sees enemy? (gate enemy cloak)
			if not e_done:
				var f_dr2v: float = f_dr2[fi]
				if f_dr2v > 0.0:
					var lim2_f: float = f_eff2[fi] if nebbed else f_dr2v
					if d2 <= lim2_f:
						tv._visible_enemy_ids[e_id_v] = true
						e_done = true

			# Enemy sees friendly? (gate friendly cloak)
			if not f_done:
				var lim2_e: float = e_eff2v if nebbed else e_dr2v
				if d2 <= lim2_e:
					tv._visible_friendly_ids[f_id[fi]] = true
					f_seen[fi] = 1


func _apply_pings() -> void:
	# Active sensor pings (Scout ability) force-reveal every enemy inside their
	# radius for the duration of the pulse — bypasses fog and nebulas.
	if not tv._pings.is_empty():
		var ping_r2 := Balance.PING_RADIUS * Balance.PING_RADIUS
		for ping: Dictionary in tv._pings:
			var pp: Vector2 = ping.get("pos", Vector2.ZERO)
			var ping_team: int = int(ping.get("team", 0))
			var ping_set: Dictionary = tv._vis_set_for(ping_team)
			for enemy: TUnit in tv._units.values():
				if enemy.team == ping_team or enemy.hull <= 0.0:
					continue
				if ping_set.has(enemy.id):
					continue
				if enemy.position.distance_squared_to(pp) <= ping_r2:
					ping_set[enemy.id] = true


func _rebuild_visible_units() -> void:
	# Materialise each side's visible-opponent set as an ARRAY of TUnit, once
	# per tick. Target pickers run per CRAFT (128 followers in a 4v4), and every
	# one of them was walking a Dictionary of ids and resolving each id back to
	# a unit — ~10k redundant Dictionary lookups per tick between
	# _pick_enemy_wing_target and _nearest_visible_enemy. Built by walking
	# _units once, so the array order is _units insertion order: a single
	# canonical order shared by every consumer, which keeps nearest-target
	# tie-breaking stable.
	var vis0: Array[TUnit] = []
	var vis1: Array[TUnit] = []
	for u: TUnit in tv._units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		if tv._visible_enemy_ids.has(u.id):
			vis0.append(u)
		elif tv._visible_friendly_ids.has(u.id):
			vis1.append(u)
	tv._vis_units_by_team[0] = vis0
	tv._vis_units_by_team[1] = vis1


func _update_contact_memory() -> void:
	# Update each SIDE's last-known memory from that side's visibility set, then
	# prune. Both tables are maintained whether or not a match is live: in
	# single-player side 1's table is simply never read, and keeping one code
	# path avoids a second behaviour to reason about.
	for team: int in [0, 1]:
		var mem: Dictionary = tv._last_known_for(team)
		for id: int in tv._vis_set_for(team):
			var u: TUnit = tv._units.get(id) as TUnit
			if u != null:
				mem[id] = {
					"pos": u.position,
					"facing": u.facing,
					"type": u.unit_type,
					"faction": u.faction,
					"last_seen": tv._mission_time,
				}
		# Prune entries for dead-or-erased units. Ghosts persist for
		# GHOST_LINGER seconds after death so the player sees the kill register
		# (gray '?' blip lingers for a beat) before the entry is dropped.
		for id: int in mem.keys():
			var lk: Dictionary = mem[id]
			var u: TUnit = tv._units.get(id) as TUnit
			var dead := (u == null) or (u.hull <= 0.0)
			if dead:
				if not lk.has("death_seen_at"):
					lk["death_seen_at"] = tv._mission_time
					mem[id] = lk
				var seen_at: float = float(lk.get("death_seen_at", tv._mission_time))
				if tv._mission_time - seen_at >= Balance.GHOST_LINGER:
					mem.erase(id)


# Cloak reveal (hull data `cloak_reveal_range`). A cloaked unit inside a
# revealing opponent's range is held decloaked until the next visibility pass,
# through the same window that firing while cloaked opens — so every cloak
# check in the sim (fog, target pickers, missile lock) agrees without knowing
# about factions.
func _reveal_cloaked() -> void:
	var hold: float = tv._mission_time + TV.SIM_DT * 1.5
	for r: TUnit in tv._units.values():
		if r.cloak_reveal_range <= 0.0 or r.hull <= 0.0 or r.docked:
			continue
		var r2: float = r.cloak_reveal_range * r.cloak_reveal_range
		for o: TUnit in tv._units.values():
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
	for u: TUnit in tv._units.values():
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
func _bucket_nearest(from: Vector2, team: int, max_dist: float, fog_visible: bool) -> TUnit:
	var grid: Dictionary = tv._grid_t1 if team == 1 else tv._grid_t0
	if grid.is_empty():
		return null
	var radius_buckets := int(ceil(max_dist / float(TV._GRID_BUCKET))) + 1
	var cx := floori(from.x / float(TV._GRID_BUCKET))
	var cy := floori(from.y / float(TV._GRID_BUCKET))
	var best: TUnit = null
	var best_d2 := max_dist * max_dist
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), [])
			for u: TUnit in bucket:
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
			for u: TUnit in bucket:
				if u.hull <= 0.0 or u.docked:
					continue
				if from.distance_squared_to(u.position) <= r2:
					out.append(u)
	return out


func _nearest_enemy_to_carrier(carrier: TUnit, max_range: float) -> TUnit:
	if carrier.team == 0:
		return _bucket_nearest(carrier.position, 1, max_range, true)
	# A team-1 commander's carrier (PvP / bot): nearest team-0 unit its side
	# sees. _bucket_nearest's fog filter only knows team 0's view.
	var best: TUnit = null
	var best_d2 := INF
	var seen: Dictionary = tv._vis_set_for(carrier.team)
	for u: TUnit in _bucket_unit_candidates(carrier.position, 0, max_range):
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
		team: int = 0) -> TUnit:
	var best: TUnit = null
	var best_d2 := INF
	for u: TUnit in tv._vis_units_for(team):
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
		var u: TUnit = tv._units.get(id) as TUnit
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


# NPCs and bots can query a team without applying the local player's fog.
func nearest_in_range(from: Vector2, team: int, max_dist: float) -> TUnit:
	return _bucket_nearest(from, team, max_dist, false)


func _nearest_team_unit(from: Vector2, team: int) -> TUnit:
	# Closest live undocked unit on the given team (no range cap) — used by
	# the hunter ai_state to vector toward the player. Walks the per-tick team
	# roster (_team_roster) instead of all of _units; same _units order and the
	# same strict-< first-minimum, so the pick is identical.
	var best: TUnit = null
	var best_d2 := INF
	for u: TUnit in _team_roster(team):
		if u.hull <= 0.0 or u.docked:
			continue
		var d2 := from.distance_squared_to(u.position)
		if d2 < best_d2:
			best_d2 = d2
			best = u
	return best


# Every unit of `team` in _units iteration order, rebuilt lazily once per tick.
# hull / docked / position are NOT snapshotted — callers read them live — so
# only membership and order are cached. The key also carries _units.size() and
# _next_id: any spawn (fresh id) or erase in between rebuilds it, so the list
# always matches what a fresh `_units.values()` walk would visit. team is only
# written at spawn, before a unit enters _units.
func _team_roster(team: int) -> Array:
	var key := Vector3i(tv._sim_tick, tv._units.size(), tv._next_id)
	if _team_roster_key[team] != key:
		var arr: Array = []
		for u: TUnit in tv._units.values():
			if u.team == team:
				arr.append(u)
		_team_roster_cache[team] = arr
		_team_roster_key[team] = key
	return _team_roster_cache[team]
