class_name Fog
extends RefCounted

# ---------------------------------------------------------------------------
# Fog — fog of war (RefactorPlan Phase 4, step 13).
#
#     const Fog = preload("res://scripts/sim/Fog.gd")
#
# One per-tick pass and four accessors:
#
#   * `update_visibility` — rebuilds both sides' visible-id sets and their
#     last-known-position memories from detect ranges, cloak state, nebula
#     attenuation and active pings.
#   * `vis_set_for(team)` / `vis_units_for(team)` / `last_known_for(team)` —
#     the side-indexed accessors CLAUDE.md § Multiplayer requires every reader
#     to go through, instead of touching `_visible_enemy_ids` /
#     `_visible_friendly_ids` / `_last_known_by_team` directly.
#   * `fog_hidden(u)` — the render-side predicate.
#
# `_local_team` IS read here, and that is correct: CLAUDE.md scopes it to
# "rendering / fog / HUD only". `fog_hidden` is the boundary — it answers
# "should the LOCAL player see this", which is a presentation question. The
# sim-side question is `vis_set_for(team)`, which takes the side as an
# argument and never consults `_local_team`. Keep that split: a sim path that
# reaches for `fog_hidden` is a desync waiting to happen.
#
# Moved out of TacticalView BYTE-FOR-BYTE — the only edits are the mechanical
# ones listed under TRANSFORMS. No behaviour change is intended, and the
# golden determinism fixture (tests/fixtures/determinism_golden.json) is the
# gate that says so, alongside tests/unit/TestFogOfWar.gd — which drives the
# real `_update_visibility` on a mounted view (RefactorPlan 0.2 retired the
# mirror suite that used to stand in for it).
#
# NOT PURE — all five take the TacticalView as `view` (untyped, the pattern
# FactionBase.gd:69-71 documents):
#
#   state      _units, _visible_enemy_ids, _visible_friendly_ids,
#              _vis_units_by_team, _last_known_by_team, _cloak_revealers,
#              _pings, _active_factions, _mission_time, _local_team
#   calls out  _rebuild_unit_grid, _in_nebula, _reveal_cloaked,
#              _nearest_visible_enemy, _pick_enemy_wing_target
#   consts     read off the view (`view.GHOST_LINGER`, `view.PING_RADIUS`,
#              `view.NEBULA_SENSOR_MULT`) — no const moved.
#
# NOT DONE HERE, deliberately: the plan suggested hoisting the `view.` derefs
# into locals, since this is the hottest per-tick phase and every member read
# now costs an extra indirection. That is a performance change, not a
# refactor — it cannot ride along in a move that is proven correct by being
# byte-identical, and it wants its own before/after measurement. It belongs
# in PerfPlan.md against a profile, not here.
#
# TRANSFORMS applied to the moved bodies, and nothing else:
#   1. `func _name(` → `static func name(view, `.
#   2. calls between moved functions lose the underscore and gain `view` as
#      the first argument, QUALIFIED as `Fog.name(...)` — see the
#      `rotate_toward` incident in docs/conventions.md § Reflection on
#      scripts.
#   3. every other `_identifier` → `view._identifier`.
#   4. every TacticalView const → `view.CONST`.
#   5. `self` → `view` at the one faction-hook site
#      (`FactionHulls.handler(f).on_visibility(view)`).
# Comment text was left untouched, so inverting rules 1-5 reproduces the
# original bytes exactly — verified mechanically. The diff between that raw
# transform and this file is exactly TWO `:=` annotations, `neb_mult2` and
# `ping_r2`, both `float`: a const squared cannot infer its type through an
# untyped receiver (same cause as CarrierAuto's `trigger_r2`).
#
# DETERMINISM / ORDER — three hazards the plan flagged, all still live:
#   * `update_visibility` ERASES from a Dictionary while walking a snapshot of
#     its own `keys()`. The snapshot is what makes that legal; iterating the
#     Dictionary directly instead would be a different pass.
#   * The `ei` / `fi` early-outs decide WHICH side's Dictionary is written
#     first. Both sides' sets are read later in the same tick by the AI, so
#     the write order is observable, not an implementation detail.
#   * Candidate walks break ties over the spatial-hash bucket ring order.
# ---------------------------------------------------------------------------

const TUnit = preload("res://scripts/sim/TUnit.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")



static func update_visibility(view) -> void:
	if view._cloak_revealers > 0:
		view._reveal_cloaked()
	view._visible_enemy_ids.clear()
	view._visible_friendly_ids.clear()
	# Primary target is NOT auto-revealed — players must scout to it like any
	# other enemy. Removes a free-information shortcut and rewards Scout /
	# Stealth Fighter use. See docs/combat.md § Fog of War.

	# Snapshot both teams in one pass and resolve both directions of visibility
	# in a single nested loop — one d² compute per (friendly, enemy) pair feeds
	# both _visible_enemy_ids (friendly sees enemy) and _visible_friendly_ids
	# (enemy sees friendly). Cloaked units on either side are excluded; nebula
	# obscures symmetrically.
	var neb_mult2: float = view.NEBULA_SENSOR_MULT * view.NEBULA_SENSOR_MULT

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

	for u: TUnit in view._units.values():
		if u.hull <= 0.0:
			continue
		var is_cloaked: bool = u.cloak_until > view._mission_time \
				and u.cloak_decloak_until <= view._mission_time
		# Units with no detect range (stations, escort targets) contribute 0 —
		# they're seen but don't see. Docked units also contribute 0 sensor
		# (they're inside the parent hull) but can still be "seen" if they
		# weren't already filtered out elsewhere; docked friendlies skip the
		# snapshot entirely since they're inside the carrier.
		var dr2: float = 0.0
		if u.detect_range > 0.0 and not u.docked:
			dr2 = u.detect_range * u.detect_range
		var in_neb: bool = view._in_nebula(u.position)
		if u.team == 0:
			if u.docked:
				continue
			f_id.append(u.id)
			f_pos.append(u.position)
			f_dr2.append(dr2)
			f_eff2.append(dr2 * neb_mult2)
			f_in_neb.append(in_neb)
			f_cloaked.append(is_cloaked)
		elif u.team == 1:
			if u.docked:
				continue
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
						view._visible_enemy_ids[e_id_v] = true
						e_done = true

			# Enemy sees friendly? (gate friendly cloak)
			if not f_done:
				var lim2_e: float = e_eff2v if nebbed else e_dr2v
				if d2 <= lim2_e:
					view._visible_friendly_ids[f_id[fi]] = true
					f_seen[fi] = 1

	# Active sensor pings (Scout ability) force-reveal every enemy inside their
	# radius for the duration of the pulse — bypasses fog and nebulas.
	if not view._pings.is_empty():
		var ping_r2: float = view.PING_RADIUS * view.PING_RADIUS
		for ping: Dictionary in view._pings:
			var pp: Vector2 = ping.get("pos", Vector2.ZERO)
			var ping_team: int = int(ping.get("team", 0))
			var ping_set: Dictionary = Fog.vis_set_for(view, ping_team)
			for enemy: TUnit in view._units.values():
				if enemy.team == ping_team or enemy.hull <= 0.0:
					continue
				if ping_set.has(enemy.id):
					continue
				if enemy.position.distance_squared_to(pp) <= ping_r2:
					ping_set[enemy.id] = true

	# HOOK on_visibility — both sets are built; a faction may add or remove ids.
	for f: int in view._active_factions:
		FactionHulls.handler(f).on_visibility(view)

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
	for u: TUnit in view._units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		if view._visible_enemy_ids.has(u.id):
			vis0.append(u)
		elif view._visible_friendly_ids.has(u.id):
			vis1.append(u)
	view._vis_units_by_team[0] = vis0
	view._vis_units_by_team[1] = vis1

	# Update each SIDE's last-known memory from that side's visibility set, then
	# prune. Both tables are maintained whether or not a match is live: in
	# single-player side 1's table is simply never read, and keeping one code
	# path avoids a second behaviour to reason about.
	for team: int in [0, 1]:
		var mem: Dictionary = Fog.last_known_for(view, team)
		for id: int in Fog.vis_set_for(view, team):
			var u: TUnit = view._units.get(id) as TUnit
			if u != null:
				mem[id] = {
					"pos": u.position,
					"facing": u.facing,
					"type": u.unit_type,
					"faction": u.faction,
					"last_seen": view._mission_time,
				}
		# Prune entries for dead-or-erased units. Ghosts persist for
		# GHOST_LINGER seconds after death so the player sees the kill register
		# (gray '?' blip lingers for a beat) before the entry is dropped.
		for id: int in mem.keys():
			var lk: Dictionary = mem[id]
			var u: TUnit = view._units.get(id) as TUnit
			var dead := (u == null) or (u.hull <= 0.0)
			if dead:
				if not lk.has("death_seen_at"):
					lk["death_seen_at"] = view._mission_time
					mem[id] = lk
				var seen_at: float = float(lk.get("death_seen_at", view._mission_time))
				if view._mission_time - seen_at >= view.GHOST_LINGER:
					mem.erase(id)

	view._rebuild_unit_grid()


static func vis_set_for(view, team: int) -> Dictionary:
	return view._visible_enemy_ids if team == 0 else view._visible_friendly_ids


static func vis_units_for(view, team: int) -> Array:
	return view._vis_units_by_team[1 if team == 1 else 0]


static func last_known_for(view, team: int) -> Dictionary:
	return view._last_known_by_team[1 if team == 1 else 0]


static func fog_hidden(view, u: TUnit) -> bool:
	if u == null or u.team == view._local_team:
		return false
	return not Fog.vis_set_for(view, view._local_team).has(u.id)