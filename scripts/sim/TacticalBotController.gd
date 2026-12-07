class_name TacticalBotController
extends RefCounted

# ── Tactical bot commander — FIRST SLICE (M4 cont.) ─────────────────────────
#
# A deterministic, PURE controller that flies a bot-commander-owned carrier and
# its wings by emitting the SAME CommandData a human issues. It does NOT mutate
# state itself: decide() returns an Array[CommandData] that the caller applies
# DIRECTLY via TacticalView._apply_command (NOT submit() — every lockstep peer
# runs decide() identically inside the barrier; broadcasting would double-apply).
#
# DETERMINISM IS THE WHOLE POINT (lockstep MP). decide() reads ONLY canonical sim
# state: unit positions / hulls / team / owner / docked / is_carrier / is_wing /
# wing_idx / order. It NEVER touches render fog (_visible_enemy_ids is per-client),
# _selected_id, camera, or wall-clock. The only randomness source is SimRandom
# keyed on already-synchronized state (sim tick, match seed, unit ids) passed in
# by the caller — there are no bare randf()/randi() calls.
#
# Target selection is fog-FREE on purpose: the bot's vision is sim-canonical
# (team-relative), distinct from the human's render fog. The caller passes a
# nearest_enemy_fn(from: Vector2, target_team: int, max_dist: float) -> unit
# that wraps TacticalView._nearest_in_range (which already ignores fog,
# fog_visible=false) so the bot's read is identical on every client.
#
# FIRST-SLICE SCOPE (deliberately small — see TacticalBotController docs in the
# plan's M4 "deferred"): per bot-owned carrier this cadence-tick we emit
#   1. SET_ORDER ATTACK on each airborne owned wing leader (drive them onto the
#      nearest enemy capital via the existing team-relative ATTACK AI),
#   2. LAUNCH_WING for each ready docked reserve wing leader,
#   3. a coarse carrier ADD_WAYPOINT toward the enemy cluster centroid,
#   4. CARRIER_JUMP (in-system warp) toward the enemy when it is far away and
#      the drive is charged — the same command the WARP button submits.
# It does NOT yet drive per-wing strike-target micro, evasion, retreat jumps, or
# the full team-agnostic _move_wing dispatch — those are the rest of M4.

const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

# WingOrder enum mirrors TacticalView.WingOrder. ATTACK == 1. Kept as a local
# const so this module stays scene-free (TacticalView.WingOrder is an inner enum
# on a Node script and is not importable here without the scene).
const ORDER_ATTACK: int = 1

# Cadence — bots re-decide every N sim ticks. A coarse cadence keeps the command
# volume sane and is itself deterministic (gated purely on _sim_tick by the
# caller). The salt namespaces this module's SimRandom keys.
const DECIDE_CADENCE: int = 30          # at 30 Hz sim, ~once/second
const _SALT_BOT: int = 0x70B0_7C71      # arbitrary fixed salt for key namespacing

# Carrier waypoint nudge cap — don't pile up waypoints; only emit a fresh carrier
# waypoint when the carrier has none queued, so the bot doesn't spam a growing
# waypoint list every cadence tick.
const CARRIER_ENGAGE_STANDOFF: float = 900.0   # park this far short of the centroid

# In-system jump (WARP). The bot jumps only when the fight is far enough away that
# flying there would take a long time, and arrives JUMP_STANDOFF short of the
# enemy centroid — outside the brawl, so the waypoint above closes the rest and
# the wings riding along (they gather within CARRIER_INSYS_JUMP_GATHER) don't
# rematerialise inside enemy flak.
const JUMP_MIN_DIST: float = 4000.0
const JUMP_STANDOFF: float = 2500.0
# Mirrors TacticalView.CARRIER_INSYS_JUMP_RANGE (TacticalView is a scene script,
# not importable here). TestTacticalBotController asserts the two stay equal.
# TacticalView clamps the destination anyway; mirroring it keeps the bot from
# relying on that clamp to pick a sensible point.
const JUMP_RANGE: float = 7000.0

# "Is there any enemy on the board" search radius. Must be FINITE: TacticalView's
# bucket search walks ceil(max_dist / bucket) rings, and int(ceil(INF)) wraps to
# a negative ring count, so an INF query finds nothing and the bot never
# ordered ATTACK (found by tests/tools/FactionDuel.gd). Larger than the world
# diagonal (19800 × 14140 ≈ 24300), so it still covers the whole map.
const ENEMY_SEARCH_RANGE: float = 25000.0


# Returns true on the cadence ticks a bot should re-decide. Gated purely on the
# sim tick so every lockstep peer agrees.
static func should_decide(sim_tick: int) -> bool:
	return sim_tick > 0 and (sim_tick % DECIDE_CADENCE) == 0


# Decide commands for ALL bot-owned carriers this cadence-tick.
#
# Args (all canonical sim state):
#   units            : the live unit collection (Dictionary id->unit or Array).
#   bot_owner_ids    : Array[int] of owner_peer_ids whose commanders are bots.
#   sim_tick         : TacticalView._sim_tick (SimRandom key part).
#   match_seed       : NetManager.match_seed (SimRandom key part).
#   nearest_enemy_fn : Callable(from: Vector2, target_team: int, max_dist: float) -> unit-or-null.
#                      MUST be fog-free / sim-canonical (wrap _nearest_in_range).
#
# Returns Array[CommandData] in a DETERMINISTIC order (sorted by owner id, then
# unit id) so apply order is identical on every client.
static func decide(units, bot_owner_ids: Array, sim_tick: int,
		match_seed: int, nearest_enemy_fn: Callable) -> Array:
	var cmds: Array = []
	if bot_owner_ids.is_empty():
		return cmds

	var all_units: Array = _as_unit_list(units)

	# Deterministic owner iteration order.
	var owners: Array = bot_owner_ids.duplicate()
	owners.sort()

	for owner_id: int in owners:
		var carrier = _carrier_of(all_units, owner_id)
		if carrier == null:
			continue
		cmds.append_array(_decide_for_carrier(
			all_units, carrier, owner_id, sim_tick, match_seed, nearest_enemy_fn))
	return cmds


# ── Per-carrier decision ────────────────────────────────────────────────────

static func _decide_for_carrier(all_units: Array, carrier, owner_id: int,
		sim_tick: int, match_seed: int, nearest_enemy_fn: Callable) -> Array:
	var out: Array = []
	var enemy_team: int = _enemy_team_of(carrier.team)

	# Sim-canonical (fog-free) check: is there a reachable enemy capital at all?
	# nearest_enemy_fn wraps TacticalView._nearest_in_range (fog_visible=false), so
	# this read is identical on every lockstep peer. INF range == "anywhere on map".
	# If the map is clear of enemies, hold wings on ESCORT rather than ATTACK into
	# nothing (avoids wings wandering off when the fight is over).
	var have_enemy: bool = false
	if nearest_enemy_fn.is_valid():
		have_enemy = nearest_enemy_fn.call(carrier.position, enemy_team, ENEMY_SEARCH_RANGE) != null
	else:
		have_enemy = _enemy_centroid(all_units, enemy_team) != Vector2.INF

	# 1) Owned wing leaders. Airborne leaders → ATTACK; ready docked leaders → LAUNCH.
	#    Iterate in id order for deterministic command ordering.
	var leaders: Array = _owned_wing_leaders(all_units, owner_id)
	for lead in leaders:
		if lead.docked:
			# Reserve / docked wing that has finished its dock cycle → launch it.
			if _wing_ready_to_launch(all_units, lead.wing_idx, lead.team):
				out.append(CommandDataScript.launch_wing(lead.id))
		elif have_enemy:
			# Airborne wing with an enemy on the board → ATTACK. The existing
			# team-relative ATTACK AI flies the wing onto the nearest enemy
			# capital, so the bot reuses that scoring rather than re-implementing
			# it. Idempotent: only emit if not already attacking to avoid churning
			# the AI state every cadence tick.
			if lead.order != ORDER_ATTACK:
				out.append(CommandDataScript.set_order(lead.id, ORDER_ATTACK))

	# 2) Carrier waypoint toward the enemy cluster centroid (coarse).
	#    Only when the carrier has no queued waypoint, to avoid spamming a growing
	#    list every cadence tick.
	if carrier.waypoints.is_empty():
		var centroid: Vector2 = _enemy_centroid(all_units, enemy_team)
		if centroid != Vector2.INF:
			# Park a standoff short of the centroid along the carrier→centroid
			# axis so the carrier advances toward the fight without diving into it.
			var to_c: Vector2 = centroid - carrier.position
			var dist: float = to_c.length()
			var dest: Vector2 = centroid
			if dist > CARRIER_ENGAGE_STANDOFF:
				dest = carrier.position + to_c.normalized() * (dist - CARRIER_ENGAGE_STANDOFF)
			out.append(CommandDataScript.add_waypoint(carrier.id, dest))

	# 3) In-system jump toward the enemy when it is far and the drive is ready.
	var jump = _jump_command(all_units, carrier, enemy_team)
	if jump != null:
		out.append(jump)

	return out


# CARRIER_JUMP toward the enemy centroid, or null. Reads only sim state (the
# carrier's channel/cooldown timers and live enemy positions), so every lockstep
# peer emits the same command on the same tick. _begin_insys_jump rejects a jump
# that is channeling or cooling down; checking here too keeps the bot from
# re-issuing a dead command every cadence tick.
static func _jump_command(all_units: Array, carrier, enemy_team: int):
	if carrier.insys_jump_remaining > 0.0 or carrier.insys_jump_cooldown > 0.0:
		return null
	var centroid: Vector2 = _enemy_centroid(all_units, enemy_team)
	if centroid == Vector2.INF:
		return null
	var to_c: Vector2 = centroid - carrier.position
	var dist: float = to_c.length()
	if dist < JUMP_MIN_DIST:
		return null
	var hop: float = minf(dist - JUMP_STANDOFF, JUMP_RANGE)
	return CommandDataScript.carrier_jump(carrier.id, carrier.position + to_c / dist * hop)


# ── Canonical-state helpers (fog-free, deterministic) ───────────────────────

static func _as_unit_list(units) -> Array:
	# Accept either a Dictionary (id -> unit) or an Array of units.
	if units is Dictionary:
		return (units as Dictionary).values()
	if units is Array:
		return units
	return []


# The single carrier owned by owner_id (live). null if none.
static func _carrier_of(all_units: Array, owner_id: int):
	for u in all_units:
		if u.is_carrier and u.owner_peer_id == owner_id and u.hull > 0.0:
			return u
	return null


# Live airborne/docked wing LEADERS (craft_idx == 0 convention; we approximate by
# taking the lowest-id live craft per wing_idx for this owner) owned by owner_id.
# Returns one representative per (wing_idx) in ascending leader-id order.
static func _owned_wing_leaders(all_units: Array, owner_id: int) -> Array:
	var by_wing: Dictionary = {}   # wing_idx -> leader unit (lowest id)
	for u in all_units:
		if not u.is_wing or u.owner_peer_id != owner_id or u.hull <= 0.0:
			continue
		var key: int = u.wing_idx
		if not by_wing.has(key) or u.id < by_wing[key].id:
			by_wing[key] = u
	var leaders: Array = by_wing.values()
	leaders.sort_custom(func(a, b): return a.id < b.id)
	return leaders


# A wing is ready to launch when EVERY surviving craft of that wing is docked and
# has finished its dock cycle (dock_timer <= 0). Mirrors the human LAUNCH gate.
static func _wing_ready_to_launch(all_units: Array, wing_idx: int, team: int) -> bool:
	var any: bool = false
	for u in all_units:
		if not u.is_wing or u.wing_idx != wing_idx or u.team != team or u.hull <= 0.0:
			continue
		any = true
		if not u.docked:
			return false        # at least one craft already airborne — not "ready"
		if u.dock_timer > 0.0:
			return false        # still rearming
	return any


static func _enemy_team_of(team: int) -> int:
	# First-slice two-team model: 0 <-> 1. Wider topologies handled in full M4.
	return 1 if team == 0 else 0


# Hull-weighted centroid of all live enemy units. Vector2.INF if none exist.
static func _enemy_centroid(all_units: Array, enemy_team: int) -> Vector2:
	var sum: Vector2 = Vector2.ZERO
	var wsum: float = 0.0
	for u in all_units:
		if u.team != enemy_team or u.hull <= 0.0 or u.docked:
			continue
		var w: float = maxf(0.05, u.hull)
		sum += u.position * w
		wsum += w
	if wsum <= 0.0:
		return Vector2.INF
	return sum / wsum
