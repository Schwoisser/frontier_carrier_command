extends RefCounted

# Target scoring, firing arcs and range checks. Reuse one candidate list per attacker.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit

var tv: TV
# ── Weapon broad-phase scratch buffers ──────────────────────────────────────
# Reused across every attacker every tick instead of allocating a fresh Array
# per unit (168 units x 30 ticks/s = 5k allocations/s otherwise). _wcand_n is
# the live length; entries past it are stale and must not be read.
var _wcand: Array[TUnit] = []
var _wcand_d2: PackedFloat32Array = PackedFloat32Array()
var _wcand_n: int = 0


# Shared default for read-only bucket lookups (grid.get(key, _NO_UNITS)): a
# miss no longer allocates a fresh Array. Never append to it.
var _NO_UNITS: Array = []


func _init(view: TV) -> void:
	tv = view


func _pick_enemy_wing_target(wing: TUnit) -> TUnit:
	# Per-airframe scoring lives in _target_score. The candidate gate (team,
	# hull, dock, cloak, detect range) stays here so every airframe shares the
	# same eligibility rules. Enemies now respect fog symmetrically — they
	# can only target friendlies that have been seen by an enemy sensor this
	# frame (_visible_friendly_ids, populated in _update_visibility).
	var best: TUnit = null
	var dr2 := wing.detect_range * wing.detect_range
	var best_score := dr2 + 1.0
	var wp := wing.position
	# Pre-resolved, pre-filtered (hull/dock) array for this side — see
	# _vis_units_for. Distance is tested before the class and cloak checks
	# because it rejects the most candidates for the least work.
	for u: TUnit in tv._vis_units_for(wing.team):
		var d2 := wp.distance_squared_to(u.position)
		if d2 > dr2:
			continue
		if not (u.is_wing or u.is_carrier or u.is_npc_capital or u.is_station):
			continue
		# Cloak skip is redundant with the visibility set (cloaked units are
		# excluded from it), but kept defensively.
		if u.cloak_until > tv._mission_time and u.cloak_decloak_until <= tv._mission_time:
			continue
		var score := _target_score(wing, u, d2)
		if score < best_score:
			best_score = score
			best = u
	return best


# Team-symmetric fog query: returns the visibility set FROM the perspective of
# `wing`. For team-0 (player) callers, returns the player's view of enemies
# (_visible_enemy_ids). For team-1 (enemy) callers, returns the enemy's view of
# friendlies (_visible_friendly_ids). Use this in any reactive trigger that
# scans for "who can I see right now" so the same code works on both teams.
func _visible_to(wing: TUnit) -> Dictionary:
	if wing.team == 0:
		return tv._visible_enemy_ids
	return tv._visible_friendly_ids


# Per-airframe target preference. Lower score = preferred. Returns a multiplier
# applied to base_d2 (squared distance) so all airframes share the same range
# fall-off; per-airframe biases just rescale. Per-unit agents add their case to
# express role-specific preferences (Stealth Fighter hunts wounded capitals,
# Fighter covers strike wings, etc).
func _target_score(wing: TUnit, candidate: TUnit, base_d2: float) -> float:
	var capital: bool = candidate.is_carrier or candidate.is_npc_capital or candidate.is_station
	# Focus broker — soft preference applied across every airframe arm. The
	# parent carrier's _tick_enemy_focus stamps focus_target_id on the most-
	# shot-at wounded friendly; matching candidates get the FOCUS_BROKER_WEIGHT
	# (< 1.0) multiplier. Stays compatible with the Fighter Wingman Cover
	# weight (×0.225) so fighters can still peel to cover a wingmate.
	var focus_mul: float = 1.0
	if wing.team == 1 and wing.parent_id in tv._units:
		var parent: TUnit = tv._units[wing.parent_id]
		if parent.focus_target_id == candidate.id and candidate.id != -1:
			focus_mul = Balance.FOCUS_BROKER_WEIGHT
	match wing.unit_type:
		"BOMBER":
			# Bombers prefer heaviest capital first (hangar > line > screen),
			# then small craft last. _bomber_target_weight encodes the ladder.
			# Clamp the weight floor at 0.40 — the raw 0.20 carrier weight pulled
			# bombers across the 19,800-px map for a distant carrier even when a
			# closer cruiser was on offer. Flooring carrier/support_carrier/cruiser
			# to the same 0.40 makes distance the tiebreaker among heavy capitals;
			# destroyer (0.55), frigate (0.85), small craft (1.0) keep their gap.
			return base_d2 * maxf(_bomber_target_weight(candidate), 0.40) * focus_mul
		"RECON":
			# Stealth Fighter — capital prey only. De-weight wings heavily so a
			# straggler frigate doesn't pull the dagger off a wounded cruiser.
			# Low-hull capitals (≤60%) are juicier — finish-the-wreck targeting.
			if candidate.is_wing:
				return base_d2 * 6.0 * focus_mul
			if not capital:
				return base_d2 * 3.0 * focus_mul
			var w: float = 1.0
			if candidate.hull < 0.6:
				w *= 0.5
			return base_d2 * w * focus_mul
		"FIGHTER":
			# Wingman Cover — bias toward enemies whose current target is a
			# friendly Bomber, Heavy Fighter, Scout, or capital (the slow /
			# fragile ships that need cover). The Hellcat peels off to whoever
			# is shooting their wingmate.
			if candidate.is_wing:
				var weight: float = 0.5
				var ctid: int = candidate.target_id
				if ctid in tv._units:
					var ct: TUnit = tv._units[ctid]
					if ct.team == wing.team and ct.hull > 0.0:
						var protectee: bool = ct.is_carrier or ct.is_npc_capital \
							or (ct.is_wing and (ct.unit_type == "BOMBER" \
								or ct.unit_type == "HEAVY_FIGHTER" \
								or ct.unit_type == "SCOUT"))
						if protectee:
							weight *= 0.45
				return base_d2 * weight * focus_mul
			return base_d2 * focus_mul
		_:
			# Default: prefer wings (small craft), fall through to capitals.
			if candidate.is_wing:
				return base_d2 * 0.5 * focus_mul
			return base_d2 * focus_mul


# Bomber tiered capital preference. Heaviest capital first (Proposal #4).
# Carrier 0.20, support carrier 0.25, cruiser 0.35, destroyer 0.55, frigate
# 0.85, small craft 1.0. Used by both _target_score (enemy bomber AI) and
# _bomber_pick_capital (friendly bomber ATTACK target).
func _bomber_target_weight(target: TUnit) -> float:
	if target.is_carrier:
		if target.unit_type == "carrier":
			return 0.20
		return 0.25                                  # support_carrier
	match target.unit_type:
		"cruiser",   "CRUISER":   return 0.35
		"destroyer", "DESTROYER": return 0.55
		"frigate",   "FRIGATE":   return 0.85
		_: return 1.0


# Friendly bomber's ATTACK target picker — heaviest visible capital first.
# Returns null if no capital is visible (caller falls back to any enemy).
func _bomber_pick_capital(from: Vector2, team: int = 0) -> TUnit:
	var best: TUnit = null
	var best_score := INF
	# Pre-resolved, hull/dock-filtered array for this side (see _vis_units_for)
	# instead of re-resolving every visible id to a unit on each call.
	for u: TUnit in tv._vis_units_for(team):
		if not tv._is_capital(u):
			continue
		var w: float = _bomber_target_weight(u)
		if w >= 1.0:
			continue                                  # not a capital tier
		var d2: float = from.distance_squared_to(u.position)
		var s: float = d2 * w
		if s < best_score:
			best_score = s
			best = u
	return best


# Per-craft target acquisition. Followers prefer whatever the leader is
# engaging when in range; otherwise the nearest visible enemy in detect range.
# Each craft running its own pick lets the formation spread fire across
# multiple targets when the leader is committed.
func _follower_pick_target(follower: TUnit, leader: TUnit) -> TUnit:
	var dr2: float = follower.detect_range * follower.detect_range
	# Player-commanded leaders' STRIKE order: prefer the strike target if their
	# side can see it. Control, not side: a team-1 human or bot wing strikes too.
	if not follower.ai_controlled:
		if leader.order == TV.WingOrder.STRIKE and leader.strike_target_id in tv._units:
			var st: TUnit = tv._units[leader.strike_target_id]
			if st.hull > 0.0 and not st.docked \
					and tv._vis_set_for(follower.team).has(st.id) \
					and follower.position.distance_squared_to(st.position) <= dr2:
				return st
	# Enemy leader pursuing a target: same preference, but fog-gated.
	# The leader may be holding a target_id that is no longer visible to any
	# enemy sensor (lost-contact window). Followers don't inherit a target the
	# enemy collectively can't see.
	if follower.team == 1 and leader.target_id in tv._units:
		var lt: TUnit = tv._units[leader.target_id]
		if lt.hull > 0.0 and not lt.docked \
				and tv._visible_friendly_ids.has(lt.id) \
				and follower.position.distance_squared_to(lt.position) <= dr2:
			return lt
	# Fall through: a human-commanded craft takes the nearest opponent its own
	# side can see; an AI craft runs the scored picker (which also range-gates
	# on its detect_range).
	if not follower.ai_controlled:
		return tv._sensors._nearest_visible_enemy(follower.position, [], follower.team)
	return _pick_enemy_wing_target(follower)


# The target a wing on ATTACK engages, or null. Bombers prefer the heaviest
# visible capital — torpedoes are wasted on screen targets. Everyone else takes
# the nearest visible escort capital (NPC or a commander's capital wing, see
# _ATTACK_PREFER_TYPES), then the nearest visible enemy of any kind.
func _attack_pick_target(wing: TUnit) -> TUnit:
	var tgt: TUnit = null
	if wing.unit_type == "BOMBER":
		tgt = _bomber_pick_capital(wing.position, wing.team)
	if tgt == null:
		tgt = tv._sensors._nearest_visible_enemy(wing.position, Balance._ATTACK_PREFER_TYPES, wing.team)
	if tgt == null:
		tgt = tv._sensors._nearest_visible_enemy(wing.position, [], wing.team)
	return tgt


func _is_capital_target(target: TUnit) -> bool:
	return target.is_carrier or target.is_station or target.is_npc_capital \
		or target.unit_type == "carrier" \
		or target.unit_type == "support_carrier" \
		or target.unit_type == "cruiser" \
		or target.unit_type == "destroyer" \
		or target.unit_type == "frigate" \
		or target.unit_type == "CRUISER" \
		or target.unit_type == "DESTROYER" \
		or target.unit_type == "FRIGATE"


# A weapon's reach this tick, including the two posture multipliers that stretch
# it. Shared by the broad-phase sizing and the narrow-phase range test so the
# two can never disagree about how far a hardpoint actually reaches.
func _effective_weapon_range(attacker: TUnit, w: Dictionary) -> float:
	var rng: float = float(w["range"])
	if attacker.siege_until > tv._mission_time:
		rng *= Balance.CAP_SIEGE_RANGE_MUL
	if tv._tc_move._broadside_buff_active(attacker, w):
		rng *= Balance.BROADSIDE_RANGE_MUL
	return rng


# Fill the scratch buffers with every opposing unit within `max_rng` of
# `attacker` that passes the weapon-independent filters. Distances are kept so
# the narrow phase doesn't recompute them per hardpoint.
func _gather_weapon_candidates(attacker: TUnit, max_rng: float) -> void:
	_wcand_n = 0
	if max_rng <= 0.0:
		return
	var att_team: int = attacker.team
	var grid: Dictionary = tv._grid_t1 if att_team == 0 else tv._grid_t0
	if grid.is_empty():
		return
	# Human-commanded units fight through fog of war; AI units (enemies and NPC
	# allies) see everything. Gated on CONTROL, not side: in PvP a human fleet
	# sits on team 1 and must still be fog-limited, or that player shoots
	# through the dark. The set consulted is the ATTACKER's side's.
	var fog_filter: bool = not attacker.ai_controlled and not attacker.is_npc_capital
	var ap := attacker.position
	var max_r2 := max_rng * max_rng
	# Hot loop: read the view's clock once (nothing below advances it).
	var mission_time: float = tv._mission_time

	if fog_filter:
		# A fog-limited attacker can only ever shoot what its SIDE can see, and
		# _update_visibility already built exactly that list — hull/dock
		# filtered, ids resolved. Walking it is strictly less work than walking
		# the spatial hash and then re-testing fog membership per candidate
		# (one Dictionary lookup per candidate, ~14k a tick at match scale).
		for cand: TUnit in tv._vis_units_for(att_team):
			# Cloak is rechecked rather than inherited: a Stealth Fighter can
			# pop cloak during the AI pass, after visibility was computed.
			if cand.cloak_until > mission_time \
					and cand.cloak_decloak_until <= mission_time:
				continue
			var d2v: float = ap.distance_squared_to(cand.position)
			if d2v > max_r2:
				continue
			_push_weapon_candidate(cand, d2v)
		return

	# AI attackers (enemies, NPC allies) see through fog, so there is no
	# prebuilt list to reuse — fall back to the spatial hash, which bounds the
	# scan by weapon reach instead of by what anyone can see.
	var radius_buckets: int = int(ceil(max_rng / float(TV._GRID_BUCKET))) + 1
	var cx: int = floori(ap.x / float(TV._GRID_BUCKET))
	var cy: int = floori(ap.y / float(TV._GRID_BUCKET))
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), _NO_UNITS)
			for cand: TUnit in bucket:
				# hull/dock pre-filtered by _rebuild_unit_grid; recheck guards
				# against same-tick deaths/docks between rebuild and query.
				if cand.hull <= 0.0 or cand.docked:
					continue
				if cand.cloak_until > mission_time \
						and cand.cloak_decloak_until <= mission_time:
					continue
				var d2: float = ap.distance_squared_to(cand.position)
				if d2 > max_r2:
					continue
				_push_weapon_candidate(cand, d2)


# Append to the scratch buffers, growing them only on first use.
func _push_weapon_candidate(cand: TUnit, d2: float) -> void:
	if _wcand_n < _wcand.size():
		_wcand[_wcand_n] = cand
		_wcand_d2[_wcand_n] = d2
	else:
		_wcand.append(cand)
		_wcand_d2.append(d2)
	_wcand_n += 1


# Narrow phase: nearest candidate inside THIS hardpoint's range and arc.
# Tie-breaking (strictly-nearest wins) matches the pre-restructure behaviour,
# and candidates are visited in gather order, so the pick is unchanged — which
# matters: this runs inside the lockstep sim.
func _pick_target_from_candidates(attacker: TUnit, w: Dictionary, rng: float) -> TUnit:
	var rng2 := rng * rng
	var arc_c: float = float(w["arc_center"])
	var arc_h: float = float(w["arc_half"])
	var ap := attacker.position
	var af := attacker.facing
	# Torpedoes are anti-capital ordnance — never spend one on a small-craft
	# target (frigate or larger only).
	var capital_only: bool = w.get("kind", "") == "torpedo"
	var best: TUnit = null
	var best_d2: float = rng2
	for i in _wcand_n:
		var d2: float = _wcand_d2[i]
		if d2 > rng2 or d2 >= best_d2:
			continue
		var cand: TUnit = _wcand[i]
		# The gather ran before ANY of this unit's hardpoints fired, and cannons
		# resolve instantly — so an earlier hardpoint may already have killed
		# this candidate. The old per-hardpoint search re-walked the grid and
		# picked that up for free; the shared candidate list has to recheck.
		if cand.hull <= 0.0 or cand.docked:
			continue
		if capital_only and not _is_capital_target(cand):
			continue
		if not _in_arc(af, ap, cand.position, arc_c, arc_h):
			continue
		best_d2 = d2
		best = cand
	return best


# In-arc test. arc_center is offset from forward (0=fore, PI=aft, ±PI/2=side).
# arc_half is half the cone width; >= PI is treated as omni (always true).
func _in_arc(facing: float, from_pos: Vector2, target_pos: Vector2,
		arc_center: float, arc_half: float) -> bool:
	if arc_half >= PI:
		return true
	var diff := target_pos - from_pos
	if diff.length_squared() < 0.001:
		return true
	var rel := wrapf(diff.angle() - facing - arc_center, -PI, PI)
	return absf(rel) <= arc_half


func _find_target_for_weapon(attacker: TUnit, w: Dictionary) -> TUnit:
	var rng := _effective_weapon_range(attacker, w)
	var rng2: float  = rng * rng
	var arc_c: float = float(w["arc_center"])
	var arc_h: float = float(w["arc_half"])
	var ap := attacker.position
	var af := attacker.facing
	var att_team := attacker.team
	var att_npc  := attacker.is_npc_capital
	# Human-commanded units fight through fog of war; AI units (enemies and NPC
	# allies) see everything. Gated on CONTROL, not side: in PvP a human fleet
	# sits on team 1 and must still be fog-limited, or that player shoots
	# through the dark (Agent #5).
	var fog_filter := not attacker.ai_controlled and not att_npc
	# ...and it must consult the ATTACKER's side's visibility set, not team 0's.
	var fog_set: Dictionary = tv._vis_set_for(att_team)
	# Torpedoes are anti-capital ordnance — never spend one on a small-craft
	# target (frigate or larger only).
	var capital_only: bool = String(w.get("kind", "")) == "torpedo"
	# Query the opposite-team bucket grid (rebuilt per-frame in _update_visibility,
	# pre-filtered to live + undocked). Replaces the prior _units.values() walk;
	# at 90+ units × 6 weapons/unit this was the dominant per-frame cost.
	var target_team: int = 1 if att_team == 0 else 0
	var grid: Dictionary = tv._grid_t1 if target_team == 1 else tv._grid_t0
	if grid.is_empty():
		return null
	var radius_buckets: int = int(ceil(rng / float(TV._GRID_BUCKET))) + 1
	var cx: int = floori(ap.x / float(TV._GRID_BUCKET))
	var cy: int = floori(ap.y / float(TV._GRID_BUCKET))
	var best: TUnit = null
	var best_d2: float = rng2
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), [])
			for cand: TUnit in bucket:
				# hull/dock pre-filtered by _rebuild_unit_grid; recheck guards
				# against same-frame deaths/docks between rebuild and query.
				if cand.hull <= 0.0 or cand.docked:
					continue
				# Friendly attackers (carrier + wings) are restricted to fog-
				# visible enemies; NPC capitals and enemies always "see" all
				# opponents.
				if fog_filter and not fog_set.has(cand.id):
					continue
				# Cloaked targets (player Stealth Fighter, enemy Phantom-Veil
				# frigate) drop off opposing target acquisition entirely.
				# Firing decloaks for CLOAK_DECLOAK_DURATION; during that
				# window the unit is targetable again.
				if cand.cloak_until > tv._mission_time \
						and cand.cloak_decloak_until <= tv._mission_time:
					continue
				if capital_only and not _is_capital_target(cand):
					continue
				var d2: float = ap.distance_squared_to(cand.position)
				if d2 > rng2:
					continue
				if d2 >= best_d2:
					continue
				if not _in_arc(af, ap, cand.position, arc_c, arc_h):
					continue
				best_d2 = d2
				best = cand
	return best


func has_candidates() -> bool:
	return _wcand_n > 0
