class_name TacticalBotController
extends RefCounted

# ── Tactical bot commander (M4) ─────────────────────────────────────────────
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
# WHAT A BOT DOES (per bot-owned carrier, every DECIDE_CADENCE ticks):
#   1. LAUNCH_WING for each ready docked reserve wing leader.
#   2. Fleet-vs-fleet wing orders. A wing whose side can SEE an enemy in its
#      engage radius gets SET_STRIKE_TARGET on a role-scored pick: screen craft
#      (fighters, gunships, frigates, scouts) intercept whatever threatens the
#      carrier and prefer small craft; strike craft (bombers, heavy fighters,
#      destroyers, cruisers, stealth) prefer capitals. The per-airframe base
#      score is TacticalView._target_score (the enemy AI's own picker), passed
#      in as score_fn; this module only adds the bot layer on top (guard bonus,
#      capital bias, hysteresis). A wing that sees nothing advances to a rally
#      point ahead of its carrier, toward the nearest enemy COMBAT unit, so the
#      two fleets meet between the carriers. Wings on RECALL (hull / winchester
#      RTB) are left alone until they dock and relaunch.
#   3. Carrier standoff. The carrier holds CARRIER_STANDOFF from the nearest
#      enemy combat unit (wings and escort capitals — NOT the enemy carrier,
#      which is only the fallback when nothing else is out), advancing only
#      when further than that and stopping (no waypoint → auto-broadside) inside
#      the band. It backs away when an enemy capital (incl. the enemy carrier)
#      closes inside CARRIER_RETREAT_RANGE.
#   4. CARRIER_JUMP (in-system warp) toward the enemy front when it is far away
#      and the drive is charged — the same command the WARP button submits.
#
# Knowledge model: carrier navigation, the rally point and the jump read enemy
# positions FOG-FREE (canonical sim state — the bot knows which sector the enemy
# fleet is in, as the strategic layer does); wing TARGET picks read only what
# the bot's side can see (visible_fn wraps TacticalView._vis_units_for, which is
# sim state, identical on every client — not the local render fog).

const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

# WingOrder enum mirrors TacticalView.WingOrder (ESCORT 0, ATTACK 1, STRIKE 2,
# PATROL 3, RECALL 4, RECON 5, WAYPOINT 6). Kept as local consts so this module
# stays scene-free (TacticalView.WingOrder is an inner enum on a Node script).
# TestTacticalBotController asserts they stay equal.
const ORDER_ATTACK: int = 1
const ORDER_STRIKE: int = 2
const ORDER_RECALL: int = 4
const ORDER_WAYPOINT: int = 6

# Cadence — bots re-decide every N sim ticks. A coarse cadence keeps the command
# volume sane and is itself deterministic (gated purely on _sim_tick by the
# caller). The salt namespaces this module's SimRandom keys.
const DECIDE_CADENCE: int = 30          # at 30 Hz sim, ~once/second
const _SALT_BOT: int = 0x70B0_7C71      # arbitrary fixed salt for key namespacing

# ── Carrier standoff ────────────────────────────────────────────────────────
# Distance the carrier holds from the nearest enemy combat unit. Beyond the
# longest wing-borne gun the duel fleets carry (destroyer torpedoes 1280 px) so
# the carriers stay out of the brawl their wings fight.
const CARRIER_STANDOFF: float = 1500.0
# Hold band around the standoff: advance only past STANDOFF + HOLD_FAR; never
# advance when closer (enemy wings swarming the carrier are its escorts' job).
const CARRIER_HOLD_FAR: float = 350.0
# An enemy CAPITAL (escort capital or carrier) inside this range makes the
# carrier back off to CARRIER_STANDOFF from it.
const CARRIER_RETREAT_RANGE: float = 1100.0
# Re-issue a carrier waypoint only when the wanted point moved this far from
# the queued one (keeps the command stream quiet while holding).
const CARRIER_REPATH: float = 250.0
# Keep carrier destinations this far inside the world edge.
const WORLD_W: float = 19800.0
const WORLD_H: float = 14140.0
const WORLD_MARGIN: float = 400.0

# ── Wing engagement ─────────────────────────────────────────────────────────
# A wing only takes a target its side can see within this radius of itself.
const ENGAGE_RADIUS: float = 2500.0
# Screen craft weight threats inside this radius of their own carrier by
# GUARD_MUL (lower score = preferred; ~2.2× the distance): they peel off to
# defend the carrier.
const GUARD_RADIUS: float = 1000.0
const GUARD_MUL: float = 0.2
# Strike craft weight capitals by CAPITAL_MUL (bombers already get this from
# _target_score's bomber ladder, so they are not double-counted). Scores are
# squared distances, so 0.15 lets a capital ~2.6× further away win.
const CAPITAL_MUL: float = 0.15
# Hysteresis: keep the current strike target while its score is within this
# factor of the best pick, so wings don't flip targets every cadence tick.
const SWITCH_RATIO: float = 2.0
# A wing whose STRIKE target slipped out of sight keeps chasing it (STRIKE flies
# to the last-known point) while the target is still this close; past it, the
# wing re-joins the advance.
const LOST_TARGET_KEEP: float = 1500.0
# Rally point: this far ahead of the carrier toward the enemy front (short of
# the front itself). Smaller while the front is far, so wings stay inside the
# in-system-jump gather ring (TacticalView.CARRIER_INSYS_JUMP_GATHER = 900).
const RALLY_LEAD: float = 1200.0
const RALLY_LEAD_TRANSIT: float = 700.0
const RALLY_SHORT: float = 150.0
const RALLY_REPATH: float = 250.0

const SCREEN_TYPES: Array = ["FIGHTER", "GUNSHIP", "FRIGATE", "SCOUT"]
const STRIKE_TYPES: Array = ["HEAVY_FIGHTER", "DESTROYER", "CRUISER"]
const CAPITAL_TYPES: Array = ["FRIGATE", "DESTROYER", "CRUISER",
	"frigate", "destroyer", "cruiser", "carrier", "support_carrier"]

# In-system jump (WARP). The bot jumps only when the fight is far enough away that
# flying there would take a long time, and arrives JUMP_STANDOFF short of the
# enemy front — outside the brawl, so the waypoint above closes the rest and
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
#   visible_fn       : Callable(team: int) -> Array of the opposing units side
#                      `team` can see (TacticalView._vis_units_for — sim state).
#                      Invalid → every live enemy counts as seen (tests).
#   score_fn         : Callable(wing, candidate, d2: float) -> float, lower is
#                      better (TacticalView._target_score). Invalid → d2, with
#                      any wing weighted ×0.5 (the default airframe arm).
#
# Returns Array[CommandData] in a DETERMINISTIC order (sorted by owner id, then
# unit id) so apply order is identical on every client.
static func decide(units, bot_owner_ids: Array, sim_tick: int,
		match_seed: int, nearest_enemy_fn: Callable,
		visible_fn: Callable = Callable(), score_fn: Callable = Callable()) -> Array:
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
			all_units, carrier, owner_id, sim_tick, match_seed, nearest_enemy_fn,
			visible_fn, score_fn))
	return cmds


# ── Per-carrier decision ────────────────────────────────────────────────────

static func _decide_for_carrier(all_units: Array, carrier, owner_id: int,
		_sim_tick: int, _match_seed: int, nearest_enemy_fn: Callable,
		visible_fn: Callable, score_fn: Callable) -> Array:
	var out: Array = []
	var enemy_team: int = _enemy_team_of(carrier.team)

	# Sim-canonical (fog-free) check: is there a reachable enemy at all?
	var have_enemy: bool = false
	if nearest_enemy_fn.is_valid():
		have_enemy = nearest_enemy_fn.call(carrier.position, enemy_team, ENEMY_SEARCH_RANGE) != null
	else:
		have_enemy = _enemy_centroid(all_units, enemy_team) != Vector2.INF

	# The enemy front: nearest enemy combat unit (fog-free), else its carrier.
	var front = _enemy_front(all_units, carrier, enemy_team)

	# What this side can see (sim-canonical), once per carrier.
	var seen: Array = _seen_enemies(all_units, carrier.team, enemy_team, visible_fn)

	# 1) Owned wing leaders, in id order for deterministic command ordering.
	var leaders: Array = _owned_wing_leaders(all_units, owner_id)
	for lead in leaders:
		if lead.docked:
			# Reserve / docked wing that has finished its dock cycle → launch it.
			if _wing_ready_to_launch(all_units, lead.wing_idx, lead.team):
				out.append(CommandDataScript.launch_wing(lead.id))
			continue
		if not have_enemy or lead.order == ORDER_RECALL:
			continue
		out.append_array(_wing_orders(all_units, lead, carrier, front, seen, score_fn))

	# 2) Carrier standoff / retreat.
	if front != null:
		out.append_array(_carrier_orders(all_units, carrier, enemy_team, front))

	# 3) In-system jump toward the enemy when it is far and the drive is ready.
	var jump = _jump_command(carrier, front)
	if jump != null:
		out.append(jump)

	return out


# Orders for one airborne wing leader: strike a visible target, keep chasing a
# target that just slipped out of sight, or advance to the rally point.
static func _wing_orders(all_units: Array, lead, carrier, front, seen: Array,
		score_fn: Callable) -> Array:
	var out: Array = []
	var pick = pick_target(lead, carrier, seen, score_fn)
	var cur = _unit_by_id(all_units, lead.strike_target_id) \
			if lead.order == ORDER_STRIKE else null
	if cur != null and (cur.hull <= 0.0 or cur.docked):
		cur = null
	if pick != null:
		# Hysteresis — keep a still-visible current target unless the new pick
		# is much better.
		if cur != null and cur.id != pick.id and seen.has(cur):
			var d2c: float = lead.position.distance_squared_to(cur.position)
			var d2p: float = lead.position.distance_squared_to(pick.position)
			if _bot_score(lead, cur, d2c, carrier, score_fn) \
					<= _bot_score(lead, pick, d2p, carrier, score_fn) * SWITCH_RATIO:
				pick = cur
		if lead.order != ORDER_STRIKE or lead.strike_target_id != pick.id:
			out.append(CommandDataScript.set_strike_target(lead.id, pick.id))
		return out
	# Nothing in sight. A target that just slipped into fog is still worth the
	# chase while it is close (STRIKE flies to its last-known point).
	if cur != null and lead.position.distance_to(cur.position) <= LOST_TARGET_KEEP:
		return out
	if front == null:
		return out
	var rally: Vector2 = rally_point(carrier, front.position)
	var queued: Vector2 = lead.waypoints.back() if not lead.waypoints.is_empty() else Vector2.INF
	if lead.order != ORDER_WAYPOINT or queued == Vector2.INF \
			or queued.distance_to(rally) > RALLY_REPATH:
		if not lead.waypoints.is_empty():
			out.append(CommandDataScript.clear_waypoints(lead.id))
		out.append(CommandDataScript.add_waypoint(lead.id, rally))
	return out


# Best target for `wing` among the enemies its side sees, or null. Public so
# tests can assert the role preferences directly.
static func pick_target(wing, carrier, seen: Array, score_fn: Callable = Callable()):
	var best = null
	var best_score: float = INF
	var r2: float = ENGAGE_RADIUS * ENGAGE_RADIUS
	for u in seen:
		if u.hull <= 0.0 or u.docked:
			continue
		var d2: float = wing.position.distance_squared_to(u.position)
		if d2 > r2:
			continue
		var s: float = _bot_score(wing, u, d2, carrier, score_fn)
		# Ties break on the lower id so every peer picks the same unit whatever
		# order the visible array came in.
		if s < best_score or (s == best_score and best != null and u.id < best.id):
			best_score = s
			best = u
	return best


# The bot layer over the per-airframe base score. Lower is better.
static func _bot_score(wing, cand, d2: float, carrier, score_fn: Callable) -> float:
	var s: float
	if score_fn.is_valid():
		s = float(score_fn.call(wing, cand, d2))
	else:
		# Mirrors _target_score's default arm: any wing (capital wings too) ×0.5.
		s = d2 * (0.5 if cand.is_wing else 1.0)
	var wtype: String = wing.unit_type
	if SCREEN_TYPES.has(wtype):
		# Screen: whatever is inside the guard ring around our carrier first.
		if carrier != null and not cand.is_carrier \
				and cand.position.distance_to(carrier.position) <= GUARD_RADIUS:
			s *= GUARD_MUL
	elif STRIKE_TYPES.has(wtype):
		if _is_capital_unit(cand):
			s *= CAPITAL_MUL
	return s


# Where wings with nothing in sight gather: ahead of the carrier toward the
# enemy front, short of the front itself.
static func rally_point(carrier, front_pos: Vector2) -> Vector2:
	var to_f: Vector2 = front_pos - carrier.position
	var dist: float = to_f.length()
	if dist < 1.0:
		return carrier.position
	var lead: float = RALLY_LEAD_TRANSIT if dist > JUMP_MIN_DIST else RALLY_LEAD
	return carrier.position + to_f / dist * minf(lead, maxf(dist - RALLY_SHORT, 0.0))


# Carrier waypoint commands: retreat from a close enemy capital, advance to the
# standoff, or stop inside the hold band.
static func _carrier_orders(all_units: Array, carrier, enemy_team: int, front) -> Array:
	var out: Array = []
	var dest: Vector2 = Vector2.INF
	var threat = _nearest_enemy_capital(all_units, carrier, enemy_team)
	if threat != null and carrier.position.distance_to(threat.position) < CARRIER_RETREAT_RANGE:
		var away: Vector2 = carrier.position - threat.position
		if away.length() < 1.0:
			away = Vector2.LEFT if enemy_team == 1 else Vector2.RIGHT
		dest = threat.position + away.normalized() * CARRIER_STANDOFF
	else:
		var to_f: Vector2 = front.position - carrier.position
		var dist: float = to_f.length()
		if dist > CARRIER_STANDOFF + CARRIER_HOLD_FAR:
			dest = carrier.position + to_f / dist * (dist - CARRIER_STANDOFF)
	if dest == Vector2.INF:
		# Inside the band: stop (no waypoint lets the auto-broadside take over).
		if not carrier.waypoints.is_empty():
			out.append(CommandDataScript.clear_waypoints(carrier.id))
		return out
	dest = Vector2(clampf(dest.x, WORLD_MARGIN, WORLD_W - WORLD_MARGIN),
		clampf(dest.y, WORLD_MARGIN, WORLD_H - WORLD_MARGIN))
	var queued: Vector2 = carrier.waypoints.back() if not carrier.waypoints.is_empty() else Vector2.INF
	if queued == Vector2.INF or queued.distance_to(dest) > CARRIER_REPATH:
		if not carrier.waypoints.is_empty():
			out.append(CommandDataScript.clear_waypoints(carrier.id))
		out.append(CommandDataScript.add_waypoint(carrier.id, dest))
	return out


# CARRIER_JUMP toward the enemy front, or null. Reads only sim state (the
# carrier's channel/cooldown timers and live enemy positions), so every lockstep
# peer emits the same command on the same tick. _begin_insys_jump rejects a jump
# that is channeling or cooling down; checking here too keeps the bot from
# re-issuing a dead command every cadence tick.
static func _jump_command(carrier, front):
	if front == null:
		return null
	if carrier.insys_jump_remaining > 0.0 or carrier.insys_jump_cooldown > 0.0:
		return null
	var to_c: Vector2 = front.position - carrier.position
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


# Live airborne/docked wing LEADERS owned by owner_id: per wing_idx the craft
# with the lowest craft_idx (TacticalView promotes the lowest live craft_idx
# when a leader dies), ties on the lower id. SET_STRIKE_TARGET / ADD_WAYPOINT
# act on the unit they name, so they must name the real leader. Returns one
# per wing_idx in ascending leader-id order.
static func _owned_wing_leaders(all_units: Array, owner_id: int) -> Array:
	var by_wing: Dictionary = {}   # wing_idx -> leader unit
	for u in all_units:
		if not u.is_wing or u.owner_peer_id != owner_id or u.hull <= 0.0:
			continue
		var key: int = u.wing_idx
		if not by_wing.has(key):
			by_wing[key] = u
			continue
		var cur = by_wing[key]
		if u.craft_idx < cur.craft_idx or (u.craft_idx == cur.craft_idx and u.id < cur.id):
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


static func _is_capital_unit(u) -> bool:
	return u.is_carrier or CAPITAL_TYPES.has(u.unit_type)


# Enemy COMBAT unit: a live, undocked wing or escort capital — anything that
# fights, but not the carrier itself (nor transports / props).
static func _is_combat_unit(u, enemy_team: int) -> bool:
	if u.team != enemy_team or u.hull <= 0.0 or u.docked or u.is_carrier:
		return false
	return u.is_wing or CAPITAL_TYPES.has(u.unit_type)


# The enemy front for `carrier`: the nearest enemy combat unit (fog-free), or
# the nearest live enemy carrier when no combat unit is out. null if neither.
# Ties break on the lower id.
static func _enemy_front(all_units: Array, carrier, enemy_team: int):
	var best = null
	var best_d2: float = INF
	for u in all_units:
		if not _is_combat_unit(u, enemy_team):
			continue
		var d2: float = carrier.position.distance_squared_to(u.position)
		if d2 < best_d2 or (d2 == best_d2 and u.id < best.id):
			best_d2 = d2
			best = u
	if best != null:
		return best
	for u in all_units:
		if not u.is_carrier or u.team != enemy_team or u.hull <= 0.0:
			continue
		var d2: float = carrier.position.distance_squared_to(u.position)
		if d2 < best_d2 or (d2 == best_d2 and u.id < best.id):
			best_d2 = d2
			best = u
	return best


# Nearest live enemy capital (escort capital or carrier), fog-free. null if none.
static func _nearest_enemy_capital(all_units: Array, carrier, enemy_team: int):
	var best = null
	var best_d2: float = INF
	for u in all_units:
		if u.team != enemy_team or u.hull <= 0.0 or u.docked or not _is_capital_unit(u):
			continue
		var d2: float = carrier.position.distance_squared_to(u.position)
		if d2 < best_d2 or (d2 == best_d2 and u.id < best.id):
			best_d2 = d2
			best = u
	return best


# The enemies side `team` can see: visible_fn (sim-canonical side visibility)
# or, without one, every live undocked enemy.
static func _seen_enemies(all_units: Array, team: int, enemy_team: int,
		visible_fn: Callable) -> Array:
	if visible_fn.is_valid():
		return visible_fn.call(team)
	var out: Array = []
	for u in all_units:
		if u.team == enemy_team and u.hull > 0.0 and not u.docked:
			out.append(u)
	return out


static func _unit_by_id(all_units: Array, id: int):
	if id < 0:
		return null
	for u in all_units:
		if u.id == id:
			return u
	return null
