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
#      KNOWN enemy combat unit (wings and escort capitals — NOT the enemy
#      carrier, which is only the fallback when nothing else is known),
#      advancing only when further than that and stopping (no waypoint →
#      auto-broadside) inside the band. It backs away when a known enemy capital
#      (incl. the enemy carrier) closes inside CARRIER_RETREAT_RANGE; a retreat
#      that runs into the world edge slides along it instead of stopping.
#   4. CARRIER_JUMP (in-system warp) toward the enemy front when it is far away
#      and the drive is charged — the same command the WARP button submits.
#   5. Search. With no known contact at all, the enemy front is replaced by a
#      search point on the enemy's deployment side (search_point): the carrier
#      advances on it (staying CARRIER_STANDOFF short), the wings rally ahead of
#      the carrier, and once there the point sweeps the enemy edge.
#
# Knowledge model: everything reads only what the bot's SIDE knows. Wing target
# picks use what the side sees now (visible_fn wraps TacticalView._vis_units_for).
# The front, rally point, retreat threat and jump use "contacts" (known_fn wraps
# TacticalView._bot_known_enemies): visible enemies at their true positions plus
# the side's last-known memory (_last_known_for) for the ones in fog. Both are
# sim state, identical on every client — never the local render fog. Stale
# memory (older than LAST_KNOWN_MAX_AGE, or a spot a friendly unit is standing
# on without seeing anything) is dropped so the bot searches instead of parking
# on an empty ghost. The only fog-free read left is "is any enemy alive at all"
# (nearest_enemy_fn), which only gates whether wings get orders.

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
# A cornered retreat slides along the edge in the direction it already leaned
# when that lean (the free-axis share of the unit retreat vector) is at least
# this; below it (head-on into the wall) it slides toward the map centre.
const SLIDE_MIN_LEAN: float = 0.05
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

# ── Contacts (last-known memory) and search ─────────────────────────────────
# A last-known contact older than this (sim seconds since last seen) is dropped.
const LAST_KNOWN_MAX_AGE: float = 60.0
# A last-known contact with a live friendly unit (any commander on the side)
# within this radius that still isn't visible is "checked, empty" and dropped.
# Smaller than every sensor range in the game, so a friendly there would see it.
const LAST_KNOWN_CLEAR_R: float = 500.0
# Search point: the enemy's deployment edge. Mirrors the x inset of
# TacticalView._carrier_spawn_anchor (team 0 left, team 1 right).
const SEARCH_EDGE_INSET: float = 1415.0
# Within this x distance of the enemy edge the search sweeps along it instead
# of heading for its middle.
const SEARCH_SWEEP_X: float = 3000.0
# The sweep switches end (0.2 / 0.8 of the map height) every SEARCH_SWEEP_TICKS
# sim ticks (a pure function of the tick, so every peer agrees).
const SEARCH_SWEEP_TICKS: int = 1800     # 60 s at 30 Hz
const SEARCH_SWEEP_LO: float = 0.2
const SEARCH_SWEEP_HI: float = 0.8
# A blind jump toward a search point lands this far short of it (further than
# a jump at a known front: nobody knows what is there).
const SEARCH_JUMP_STANDOFF: float = 5000.0
# A jump shorter than this is not worth the cooldown (= the shortest hop the
# known-front rule allows: JUMP_MIN_DIST - JUMP_STANDOFF).
const JUMP_MIN_HOP: float = 1500.0


# Returns true on the cadence ticks a bot should re-decide. Gated purely on the
# sim tick so every lockstep peer agrees.
static func should_decide(sim_tick: int) -> bool:
	return sim_tick > 0 and (sim_tick % DECIDE_CADENCE) == 0


# Decide commands for ALL bot-owned carriers this cadence-tick.
#
# Args (all canonical sim state):
#   units            : the live unit collection (Dictionary id->unit or Array).
#   bot_owner_ids    : Array[int] of owner_peer_ids whose commanders are bots.
#   sim_tick         : TacticalView._sim_tick (search sweep phase, SimRandom key part).
#   match_seed       : NetManager.match_seed (SimRandom key part).
#   nearest_enemy_fn : Callable(from: Vector2, target_team: int, max_dist: float) -> unit-or-null.
#                      Fog-free (wraps _nearest_in_range); only answers "is any
#                      enemy alive at all", never where to go.
#   visible_fn       : Callable(team: int) -> Array of the opposing units side
#                      `team` can see (TacticalView._vis_units_for — sim state).
#                      Invalid → every live enemy counts as seen (tests).
#   score_fn         : Callable(wing, candidate, d2: float) -> float, lower is
#                      better (TacticalView._target_score). Invalid → d2, with
#                      any wing weighted ×0.5 (the default airframe arm).
#   known_fn         : Callable(team: int) -> Array of contact Dictionaries
#                      {id, pos, type, is_carrier, is_wing, visible, age}: what
#                      side `team` sees plus its last-known memory
#                      (TacticalView._bot_known_enemies). Invalid → the seen
#                      units as visible contacts (no memory).
#
# Returns Array[CommandData] in a DETERMINISTIC order (sorted by owner id, then
# unit id) so apply order is identical on every client.
static func decide(units, bot_owner_ids: Array, sim_tick: int,
		match_seed: int, nearest_enemy_fn: Callable,
		visible_fn: Callable = Callable(), score_fn: Callable = Callable(),
		known_fn: Callable = Callable()) -> Array:
	var cmds: Array = []
	if bot_owner_ids.is_empty():
		return cmds

	var all_units: Array = _as_unit_list(units)

	# Deterministic owner iteration order.
	var owners: Array = bot_owner_ids.duplicate()
	owners.sort()

	# What a side sees / knows is the same for every bot on it: build it once
	# per team per decide().
	var seen_by_team: Dictionary = {}
	var contacts_by_team: Dictionary = {}
	for owner_id: int in owners:
		var carrier = _carrier_of(all_units, owner_id)
		if carrier == null:
			continue
		var team: int = carrier.team
		if not seen_by_team.has(team):
			var enemy_team: int = _enemy_team_of(team)
			var seen: Array = _seen_enemies(all_units, team, enemy_team, visible_fn)
			seen_by_team[team] = seen
			contacts_by_team[team] = _contacts(all_units, team, seen, known_fn)
		cmds.append_array(_decide_for_carrier(
			all_units, carrier, owner_id, sim_tick, match_seed, nearest_enemy_fn,
			seen_by_team[team], contacts_by_team[team], score_fn))
	return cmds


# ── Per-carrier decision ────────────────────────────────────────────────────

static func _decide_for_carrier(all_units: Array, carrier, owner_id: int,
		sim_tick: int, _match_seed: int, nearest_enemy_fn: Callable,
		seen: Array, contacts: Array, score_fn: Callable) -> Array:
	var out: Array = []
	var enemy_team: int = _enemy_team_of(carrier.team)

	# Fog-free "is the battle still on" check: is there any enemy at all? It
	# only gates orders; it never tells the bot where the enemy is.
	var have_enemy: bool = false
	if nearest_enemy_fn.is_valid():
		have_enemy = nearest_enemy_fn.call(carrier.position, enemy_team, ENEMY_SEARCH_RANGE) != null
	else:
		have_enemy = _enemy_centroid(all_units, enemy_team) != Vector2.INF

	# The enemy front: the nearest known enemy combat unit, else a known enemy
	# carrier, else (nothing known) a search point on the enemy's side.
	var front: Dictionary = _enemy_front(contacts, carrier)
	var searching: bool = front.is_empty()
	var front_pos: Vector2 = Vector2.INF
	if not searching:
		front_pos = front["pos"]
	elif have_enemy:
		front_pos = search_point(carrier, enemy_team, sim_tick)

	# 1) Owned wing leaders, in id order for deterministic command ordering.
	var leaders: Array = _owned_wing_leaders(all_units, owner_id)
	for lead in leaders:
		if lead.docked:
			# Reserve / docked wing that has finished its dock cycle → launch it.
			if _wing_ready_to_launch(all_units, lead.wing_idx, owner_id):
				out.append(CommandDataScript.launch_wing(lead.id))
			continue
		if not have_enemy or lead.order == ORDER_RECALL:
			continue
		out.append_array(_wing_orders(all_units, lead, carrier, front_pos, seen,
			contacts, score_fn))

	# 2) Carrier standoff / retreat.
	if front_pos != Vector2.INF:
		out.append_array(_carrier_orders(carrier, enemy_team, contacts, front_pos))

	# 3) In-system jump toward the enemy when it is far and the drive is ready.
	var jump = _jump_command(carrier, front_pos, searching)
	if jump != null:
		out.append(jump)

	return out


# Orders for one airborne wing leader: strike a visible target, keep chasing a
# target that just slipped out of sight, or advance to the rally point.
static func _wing_orders(all_units: Array, lead, carrier, front_pos: Vector2,
		seen: Array, contacts: Array, score_fn: Callable) -> Array:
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
	# chase while its LAST-KNOWN point is close (STRIKE flies there). Its true
	# position is not the side's to know.
	if cur != null:
		var lost: Dictionary = _contact_by_id(contacts, cur.id)
		if not lost.is_empty() \
				and lead.position.distance_to(lost["pos"]) <= LOST_TARGET_KEEP:
			return out
	if front_pos == Vector2.INF:
		return out
	var rally: Vector2 = rally_point(carrier, front_pos)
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
# enemy front (or search point), short of the front itself.
static func rally_point(carrier, front_pos: Vector2) -> Vector2:
	var to_f: Vector2 = front_pos - carrier.position
	var dist: float = to_f.length()
	if dist < 1.0:
		return carrier.position
	var lead: float = RALLY_LEAD_TRANSIT if dist > JUMP_MIN_DIST else RALLY_LEAD
	return carrier.position + to_f / dist * minf(lead, maxf(dist - RALLY_SHORT, 0.0))


# Where to look when the side knows of no enemy at all: the enemy's deployment
# edge (team 1 deploys on the right, team 0 on the left — see
# TacticalView._carrier_spawn_anchor). Far from that edge, its middle; once
# within SEARCH_SWEEP_X of it, a point that sweeps between SEARCH_SWEEP_LO and
# SEARCH_SWEEP_HI of the map height, switching every SEARCH_SWEEP_TICKS. A pure
# function of the carrier's position, its enemy team and the sim tick.
static func search_point(carrier, enemy_team: int, sim_tick: int) -> Vector2:
	var edge_x: float = WORLD_W - SEARCH_EDGE_INSET if enemy_team == 1 else SEARCH_EDGE_INSET
	if absf(carrier.position.x - edge_x) > SEARCH_SWEEP_X:
		return Vector2(edge_x, WORLD_H * 0.5)
	var phase: int = (maxi(sim_tick, 0) / SEARCH_SWEEP_TICKS) % 2
	return Vector2(edge_x, WORLD_H * (SEARCH_SWEEP_LO if phase == 0 else SEARCH_SWEEP_HI))


# Carrier waypoint commands: retreat from a close known enemy capital, advance
# to the standoff, or stop inside the hold band.
static func _carrier_orders(carrier, enemy_team: int, contacts: Array,
		front_pos: Vector2) -> Array:
	var out: Array = []
	var dest: Vector2 = Vector2.INF
	var threat: Dictionary = _nearest_capital_contact(contacts, carrier)
	if not threat.is_empty() \
			and carrier.position.distance_to(threat["pos"]) < CARRIER_RETREAT_RANGE:
		dest = retreat_point(carrier.position, threat["pos"], enemy_team)
	else:
		var to_f: Vector2 = front_pos - carrier.position
		var dist: float = to_f.length()
		if dist > CARRIER_STANDOFF + CARRIER_HOLD_FAR:
			dest = carrier.position + to_f / dist * (dist - CARRIER_STANDOFF)
	if dest == Vector2.INF:
		# Inside the band: stop (no waypoint lets the auto-broadside take over).
		if not carrier.waypoints.is_empty():
			out.append(CommandDataScript.clear_waypoints(carrier.id))
		return out
	dest = dest.clamp(_world_lo(), _world_hi())
	var queued: Vector2 = carrier.waypoints.back() if not carrier.waypoints.is_empty() else Vector2.INF
	if queued == Vector2.INF or queued.distance_to(dest) > CARRIER_REPATH:
		if not carrier.waypoints.is_empty():
			out.append(CommandDataScript.clear_waypoints(carrier.id))
		out.append(CommandDataScript.add_waypoint(carrier.id, dest))
	return out


# Where a carrier at `from` backs off to from a capital at `threat_pos`:
# CARRIER_STANDOFF from it, straight away. If that point is past the world edge,
# the carrier SLIDES along the edge instead of stopping against it: the blocked
# axis is clamped and the full retreat distance goes along the free axis, in
# the direction the retreat already leaned. Head-on into a wall (no lean), or
# boxed into a corner, it slides toward the map centre on that axis; in a corner
# along the axis the threat is LESS offset on, which crosses the threat's line
# of approach instead of running toward it. Pure geometry — deterministic.
static func retreat_point(from: Vector2, threat_pos: Vector2, enemy_team: int) -> Vector2:
	var away: Vector2 = from - threat_pos
	if away.length() < 1.0:
		away = Vector2.LEFT if enemy_team == 1 else Vector2.RIGHT
	var dir: Vector2 = away.normalized()
	var dest: Vector2 = threat_pos + dir * CARRIER_STANDOFF
	var lo: Vector2 = _world_lo()
	var hi: Vector2 = _world_hi()
	var bx: bool = dest.x < lo.x or dest.x > hi.x
	var by: bool = dest.y < lo.y or dest.y > hi.y
	if not bx and not by:
		return dest
	var step: float = maxf(from.distance_to(dest), CARRIER_REPATH * 2.0)
	var axis: int        # 0: slide along x, 1: slide along y
	if bx and not by:
		axis = 1
	elif by and not bx:
		axis = 0
	else:
		axis = 0 if absf(away.x) <= absf(away.y) else 1
	var lean: float = dir.x if axis == 0 else dir.y
	var s: float
	if absf(lean) >= SLIDE_MIN_LEAN and not (bx and by):
		s = signf(lean)
	else:
		var room: float = (WORLD_W * 0.5 - from.x) if axis == 0 else (WORLD_H * 0.5 - from.y)
		s = 1.0 if room >= 0.0 else -1.0
	var out: Vector2 = dest.clamp(lo, hi)
	if axis == 0:
		out.x = clampf(from.x + s * step, lo.x, hi.x)
	else:
		out.y = clampf(from.y + s * step, lo.y, hi.y)
	return out


static func _world_lo() -> Vector2:
	return Vector2(WORLD_MARGIN, WORLD_MARGIN)


static func _world_hi() -> Vector2:
	return Vector2(WORLD_W - WORLD_MARGIN, WORLD_H - WORLD_MARGIN)


# CARRIER_JUMP toward the enemy front (or, searching, toward the search point),
# or null. Reads only sim state (the carrier's channel/cooldown timers and the
# side's contacts), so every lockstep peer emits the same command on the same
# tick. _begin_insys_jump rejects a jump that is channeling or cooling down;
# checking here too keeps the bot from re-issuing a dead command every cadence.
# A blind (search) jump lands SEARCH_JUMP_STANDOFF short of the point.
static func _jump_command(carrier, front_pos: Vector2, searching: bool = false):
	if front_pos == Vector2.INF:
		return null
	if carrier.insys_jump_remaining > 0.0 or carrier.insys_jump_cooldown > 0.0:
		return null
	var to_c: Vector2 = front_pos - carrier.position
	var dist: float = to_c.length()
	if not searching and dist < JUMP_MIN_DIST:
		return null
	var hop: float = minf(dist - (SEARCH_JUMP_STANDOFF if searching else JUMP_STANDOFF),
		JUMP_RANGE)
	if hop < JUMP_MIN_HOP:
		return null
	return CommandDataScript.carrier_jump(carrier.id, carrier.position + to_c / dist * hop)

# ── Canonical-state helpers (deterministic) ───────────────────────────────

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
# Keyed on the OWNER, not the team: a wing belongs to one commander's carrier,
# and a teammate's craft must never hold it back (or count for it). wing_idx is
# already unique per side (TacticalView._peer_wing_offset strides each owner by
# PEER_WING_STRIDE), so this matches the sim's (team, wing_idx) key whenever
# that offset holds, and stays right if it ever doesn't.
static func _wing_ready_to_launch(all_units: Array, wing_idx: int, owner_id: int) -> bool:
	var any: bool = false
	for u in all_units:
		if not u.is_wing or u.wing_idx != wing_idx or u.owner_peer_id != owner_id \
				or u.hull <= 0.0:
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


# Contacts: COMBAT contact = a wing or escort capital — anything that fights,
# but not a carrier (nor transports / props).
static func _is_combat_contact(c: Dictionary) -> bool:
	if bool(c["is_carrier"]):
		return false
	return bool(c["is_wing"]) or CAPITAL_TYPES.has(String(c["type"]))


static func _is_capital_contact(c: Dictionary) -> bool:
	return bool(c["is_carrier"]) or CAPITAL_TYPES.has(String(c["type"]))


# A live unit as a visible contact (same shape as TacticalView._bot_known_enemies).
static func _contact_of(u) -> Dictionary:
	return {"id": u.id, "pos": u.position, "type": u.unit_type,
		"is_carrier": u.is_carrier, "is_wing": u.is_wing, "visible": true, "age": 0.0}


# What side `team` knows of its enemies: known_fn's contacts (visible + last-
# known memory), or the seen units without one. Stale memory is dropped — a
# last-known contact older than LAST_KNOWN_MAX_AGE, or one with a live friendly
# carrier / wing leader within LAST_KNOWN_CLEAR_R that still can't see it
# ("checked, empty"). Sorted by id so every consumer's tie-breaks are stable.
static func _contacts(all_units: Array, team: int, seen: Array,
		known_fn: Callable) -> Array:
	var raw: Array = []
	if known_fn.is_valid():
		raw = known_fn.call(team)
	else:
		for u in seen:
			raw.append(_contact_of(u))
	var friends: Array = []
	var friends_built: bool = false
	var clear2: float = LAST_KNOWN_CLEAR_R * LAST_KNOWN_CLEAR_R
	var out: Array = []
	for c: Dictionary in raw:
		if not bool(c.get("visible", true)):
			if float(c.get("age", 0.0)) > LAST_KNOWN_MAX_AGE:
				continue
			if not friends_built:
				friends_built = true
				# Carriers and wing leaders only — followers fly on their leader.
				for u in all_units:
					if u.team == team and u.hull > 0.0 and not u.docked \
							and (u.is_carrier or (u.is_wing and u.craft_idx == 0)):
						friends.append(u.position)
			var pos: Vector2 = c["pos"]
			var checked: bool = false
			for fp: Vector2 in friends:
				if fp.distance_squared_to(pos) <= clear2:
					checked = true
					break
			if checked:
				continue
		out.append(c)
	out.sort_custom(func(a, b): return int(a["id"]) < int(b["id"]))
	return out


static func _contact_by_id(contacts: Array, id: int) -> Dictionary:
	for c: Dictionary in contacts:
		if int(c["id"]) == id:
			return c
	return {}


# The enemy front for `carrier`: the nearest known enemy combat contact, or the
# nearest known enemy carrier when no combat contact is known. {} if neither.
# Contacts are id-sorted, so the strict < keeps the lower id on a tie.
static func _enemy_front(contacts: Array, carrier) -> Dictionary:
	var best: Dictionary = {}
	var best_d2: float = INF
	for c: Dictionary in contacts:
		if not _is_combat_contact(c):
			continue
		var d2: float = carrier.position.distance_squared_to(c["pos"])
		if d2 < best_d2:
			best_d2 = d2
			best = c
	if not best.is_empty():
		return best
	for c: Dictionary in contacts:
		if not bool(c["is_carrier"]):
			continue
		var d2: float = carrier.position.distance_squared_to(c["pos"])
		if d2 < best_d2:
			best_d2 = d2
			best = c
	return best


# Nearest known enemy capital contact (escort capital or carrier). {} if none.
static func _nearest_capital_contact(contacts: Array, carrier) -> Dictionary:
	var best: Dictionary = {}
	var best_d2: float = INF
	for c: Dictionary in contacts:
		if not _is_capital_contact(c):
			continue
		var d2: float = carrier.position.distance_squared_to(c["pos"])
		if d2 < best_d2:
			best_d2 = d2
			best = c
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
