class_name WingCombat
extends RefCounted

# ---------------------------------------------------------------------------
# WingCombat — per-airframe signature abilities and the steering /
# engagement integrator (RefactorPlan Phase 4, step 8).
#
#     const WingCombat = preload("res://scripts/sim/WingCombat.gd")
#
# Two clusters that only make sense together: the eighteen `try_fire_*` /
# `try_passive_*` ability handlers (docs/wing-abilities.md) and the movement
# layer that drives them (`engage_target` dispatches into nine of the hooks
# below). Both halves were moved out of TacticalView BYTE-FOR-BYTE — the only
# edits are the mechanical ones listed under TRANSFORMS. No behaviour change
# is intended, and the golden determinism fixture is the gate that says so.
#
# NOT PURE — unlike scripts/sim/UnitFactory.gd. Every function takes the
# TacticalView as `view` (untyped, the pattern FactionBase.gd:69-71
# documents) and reaches back through it for shared sim state and for the
# combat/query helpers that have not moved yet:
#
#   state      _units, _mission_time, _pings, _hazards, _primary_id,
#              _scout_seen_capitals, _visible_enemy_ids
#   calls out  _fire_weapon, _weapon_can_fire, _find_target_for_weapon,
#              _in_arc, _wing_craft, _wing_leader, _is_capital,
#              _is_capital_target, _max_weapon_range, _stance_on,
#              _nearest_visible_enemy, _bucket_unit_candidates,
#              _enemy_projectiles_near, _inbound_projectiles_near,
#              _visible_to, _notif, queue_redraw
#   consts     read off the view (`view.PING_DURATION`, `view.ENGAGE_PROFILE`,
#              `view.WingOrder`) rather than duplicated here — the same
#              instance-const access scripts/data/factions/Litany.gd already
#              uses for `view.SIM_DT`.
#
# TacticalView keeps one-line forwarders for every name with a caller outside
# this module, so not one call site — in the view, the faction files or the
# test suites — changed.
#
# TRANSFORMS applied to the moved bodies, and nothing else:
#   1. `func _name(` → `static func name(view, ` (leading underscore dropped,
#      `view` prepended).
#   2. calls between moved functions lose the underscore and gain `view` as
#      the first argument.
#   3. every other `_identifier` → `view._identifier`.
#   4. every TacticalView const → `view.CONST`; `WingOrder.` →
#      `view.WingOrder.`; `queue_redraw()` → `view.queue_redraw()`.
#   5. `self` (the two `wing.traits` hook arguments) → `view`.
#   6. ONE `:=` annotated explicitly — `var tgt := view._find_target_for_weapon`
#      cannot infer through an untyped receiver, so it is spelled
#      `var tgt: TUnit =`, which is that function's declared return type.
# Comment text was left untouched, which is why the inverse of the six rules
# above reproduces the original bytes exactly.
#
# DETERMINISM. `steer_toward` is the float-integration core of the whole sim
# (velocity ramp, turn-rate clamp, `speed_mul`, `delta` accumulation) and
# `try_passive_split_s` accumulates `fighter_tail_timer` by `delta`. The
# ORDER of the float operations in both is sim state: reordering a term, or
# swapping `clamp` for `clampf`, moves every unit's trajectory from tick 1.
# Do not tidy either one.
# ---------------------------------------------------------------------------

const TUnit = preload("res://scripts/sim/TUnit.gd")


# ---------------------------------------------------------------------------
# Signature abilities — docs/wing-abilities.md
# ---------------------------------------------------------------------------

# Scout active sensor ping. Spends one ping_charges on the selected Scout and
# spawns a _pings entry centred on the leader's position; any enemy inside
# PING_RADIUS will be force-revealed for PING_DURATION seconds. Wing-level
# ability — single ping per activation regardless of craft count (5 pings
# would clutter the map and the radius is much larger than formation spread).
static func try_fire_scout_ping_for(view, u: TUnit) -> void:
	if u == null or u.unit_type != "SCOUT" or u.docked or u.hull <= 0.0:
		return
	if u.ping_charges <= 0:
		return
	u.ping_charges -= 1
	# Record WHOSE ping this is: it reveals the opposing side, which in PvP is
	# team 0 for a team-1 Scout. Without the team the reveal always landed in
	# team 0's visibility set and a team-1 Scout burned its one charge per
	# sortie for nothing (Agent #5).
	view._pings.append({"pos": u.position, "team": u.team,
		"ttl": view.PING_DURATION, "life": view.PING_DURATION})
	if SoundManager:
		SoundManager.scan_complete()
	view.queue_redraw()


# Scout passive ping triggers. Three OR'd gates, all consume the wing's single
# ping_charges (first to fire wins). Caller passes the SCOUT wing leader.
# AUTO-PING stance gates auto-fire (default ON; flip via [V] to hold).
static func try_passive_scout_ping(view, scout: TUnit) -> void:
	if scout == null or scout.ai_controlled or not scout.is_wing:
		return
	# Charges live on the wing leader (craft_idx == 0). Followers would bail at
	# `ping_charges <= 0` anyway; gate up-front to skip the visibility scan
	# entirely for the four followers in a 5-craft flight.
	if scout.craft_idx != 0:
		return
	if scout.unit_type != "SCOUT" or scout.hull <= 0.0 or scout.docked:
		return
	if scout.ping_charges <= 0:
		return
	if not view._stance_on(scout, "AUTO-PING"):
		return
	# Trigger A — first-contact with an enemy capital not previously seen.
	# A capital inside the scout's detect_range that isn't in the ledger
	# trips the ping, then is added to the ledger so it never re-fires.
	var dr2: float = scout.detect_range * scout.detect_range
	for eid: int in view._visible_enemy_ids:
		if not (eid in view._units):
			continue
		var u: TUnit = view._units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		if not view._is_capital_target(u):
			continue
		if view._scout_seen_capitals.has(u.id):
			continue
		if scout.position.distance_squared_to(u.position) > dr2:
			continue
		view._scout_seen_capitals[u.id] = true
		try_fire_scout_ping_for(view, scout)
		return
	# Trigger B — RECON sweep arrival at a fresh patrol_center.
	if scout.order == view.WingOrder.RECON:
		var dest: Vector2 = scout.patrol_center
		if dest != scout.scout_recon_pinged_for \
				and scout.position.distance_to(dest) <= view.SCOUT_RECON_ARRIVE_DIST:
			scout.scout_recon_pinged_for = dest
			try_fire_scout_ping_for(view, scout)
			return
	# Trigger C — forced retreat from a SCOUT_SAFE_DIST breach. Paint the
	# threat as a parting gift before turning tail. Only fires while on
	# RECON order (the order that triggers the safe-distance retreat).
	if scout.order == view.WingOrder.RECON:
		var sd2: float = view.SCOUT_SAFE_DIST * view.SCOUT_SAFE_DIST
		for eid2: int in view._visible_enemy_ids:
			if not (eid2 in view._units):
				continue
			var e: TUnit = view._units[eid2]
			if e.hull <= 0.0 or e.docked:
				continue
			if scout.position.distance_squared_to(e.position) <= sd2:
				try_fire_scout_ping_for(view, scout)
				return


# Heavy Fighter Dive Boost. Spends one dive_charges on the leader and stamps
# dive_until + speed_mul on every live craft of the wing — the whole flight
# accelerates together. Expiry handled at the top of _process per craft.
static func try_fire_dive_boost_for(view, u: TUnit) -> void:
	if u == null or u.unit_type != "HEAVY_FIGHTER" or u.docked or u.hull <= 0.0:
		return
	if u.dive_charges <= 0 or u.speed_mul > 1.0:
		return
	u.dive_charges -= 1
	for c: TUnit in view._wing_craft(u.wing_idx, u.team):
		c.speed_mul  = view.DIVE_MULT
		c.dive_until = view._mission_time + view.DIVE_DURATION
	if SoundManager:
		SoundManager.jump_tone()
	view.queue_redraw()


# Torpedo Salvo shared handler. Spends one salvo_charges on the leader and
# fans the salvo across every live craft of the wing — each craft picks its
# own torpedo target and force-fires its bays, bypassing per-hp cooldowns.
# Bombers drain `torpedoes` per hardpoint; capitals have ordnance: "none".
# Aborts (no charge spent) if no craft of the wing can land any torpedo.
static func try_fire_torpedo_salvo_for(view, leader: TUnit) -> void:
	if leader.salvo_charges <= 0:
		return
	var craft: Array = view._wing_craft(leader.wing_idx, leader.team)
	var total_fired := 0
	for c: TUnit in craft:
		if c.docked or c.hull <= 0.0:
			continue
		if c.unit_type == "BOMBER" and c.torpedoes <= 0:
			continue
		var tgt: TUnit = null
		for w: Dictionary in c.weapons:
			if String(w.get("kind", "")) != "torpedo":
				continue
			tgt = view._find_target_for_weapon(c, w)
			if tgt != null:
				break
		if tgt == null:
			continue
		for w: Dictionary in c.weapons:
			if String(w.get("kind", "")) != "torpedo":
				continue
			if c.unit_type == "BOMBER" and c.torpedoes <= 0:
				break
			if not view._in_arc(c.facing, c.position, tgt.position,
					float(w["arc_center"]), float(w["arc_half"])):
				continue
			w["cd"] = 0.0
			view._fire_weapon(c, w, tgt)
			total_fired += 1
	if total_fired == 0:
		return
	leader.salvo_charges -= 1
	if SoundManager:
		SoundManager.wave_alarm()
	view.queue_redraw()


# Gunship Flak Cloud. Spends one flak_charges on the leader and fans the
# force-fire across every live craft of the wing — each craft empties its
# own cannon + missile hardpoints at any in-arc target, bypassing per-hp
# cooldowns. Each fired weapon still drains its ordnance via _fire_weapon.
# Aborts (no charge spent) if no craft of the wing has any in-range target.
static func try_fire_flak_cloud_for(view, u: TUnit) -> void:
	if u == null or u.unit_type != "GUNSHIP" or u.docked or u.hull <= 0.0:
		return
	if u.flak_charges <= 0:
		return
	var total_fired := 0
	for c: TUnit in view._wing_craft(u.wing_idx, u.team):
		if c.docked or c.hull <= 0.0:
			continue
		for w: Dictionary in c.weapons:
			if not view._weapon_can_fire(c, w):
				continue
			var tgt: TUnit = view._find_target_for_weapon(c, w)
			if tgt == null:
				continue
			w["cd"] = 0.0
			view._fire_weapon(c, w, tgt)
			total_fired += 1
	if total_fired == 0:
		return
	u.flak_charges -= 1
	if SoundManager:
		SoundManager.wave_alarm()
	view.queue_redraw()


# Stealth Fighter Cloak. Spends one cloak_charges on the leader and stamps
# cloak_until on every live craft of the wing — the whole flight cloaks
# together. Decloak-on-fire stays per-craft (one craft firing exposes only
# itself for 1 s).
static func try_fire_cloak_for(view, u: TUnit) -> void:
	if u == null or u.unit_type != "RECON" or u.docked or u.hull <= 0.0:
		return
	if u.cloak_charges <= 0 or u.cloak_until > view._mission_time:
		return
	u.cloak_charges -= 1
	for c: TUnit in view._wing_craft(u.wing_idx, u.team):
		c.cloak_until = view._mission_time + view.CLOAK_DURATION
	if SoundManager:
		SoundManager.jump_tone()
	view.queue_redraw()


# Frigate Point-Defense Surge. Spends one surge_charges on the selected Frigate
# and sets surge_until = _mission_time + CAP_SURGE_DURATION. While active every
# cooldown is multiplied by CAP_SURGE_CD_MUL (≈2.5× RPM); the omni missile rack
# also force-fires immediately at the best in-range target. Capitals don't RTB
# so charges only refresh on mission spawn (or via Crash Reload perk).
static func try_fire_pd_surge_for(view, u: TUnit) -> void:
	if u == null or not u.is_wing or u.unit_type != "FRIGATE" or u.hull <= 0.0:
		return
	if u.surge_charges <= 0 or u.surge_until > view._mission_time:
		return
	u.surge_charges -= 1
	u.surge_until   = view._mission_time + view.CAP_SURGE_DURATION
	# Force-fire the omni missile rack(s) at any in-range target ignoring cd
	for w_dict in u.weapons:
		if w_dict["kind"] != "missile":
			continue
		var tgt: TUnit = view._find_target_for_weapon(u, w_dict)
		if tgt == null:
			continue
		w_dict["cd"] = 0.0
		view._fire_weapon(u, w_dict, tgt)
	if SoundManager:
		SoundManager.wave_alarm()
	view.queue_redraw()


# Cruiser Siege Mode. Spends one siege_charges on the selected Cruiser and
# anchors it for CAP_SIEGE_DURATION seconds; while active, _steer_toward
# skips motion, _find_target_for_weapon scales every weapon's range by
# CAP_SIEGE_RANGE_MUL, _roll_damage scales damage by CAP_SIEGE_DAMAGE_MUL,
# and _fire_weapon scales fresh cooldowns by CAP_SIEGE_CD_MUL. Capitals
# don't RTB so charges only refresh on mission spawn.
static func try_fire_siege_mode_for(view, u: TUnit) -> void:
	if u == null or not u.is_wing or u.unit_type != "CRUISER" or u.hull <= 0.0:
		return
	if u.siege_charges <= 0 or u.siege_until > view._mission_time:
		return
	# Siege anchors the cruiser, but _apply_hazard_pushback would still drift it
	# inside an asteroid field — breaking the anchor promise. Block activation
	# when standing in a field; the player must clear the hazard before
	# committing siege. No charge consumed on block.
	for h in view._hazards:
		if String(h["kind"]) != "asteroid":
			continue
		var hc: Vector2 = h["center"]
		var hr: float   = float(h["radius"])
		if (u.position - hc).length() < hr:
			view._notif("SIEGE BLOCKED — CLEAR ASTEROID FIELD", 2.5)
			if SoundManager:
				SoundManager.failure()
			return
	u.siege_charges -= 1
	u.siege_until   = view._mission_time + view.CAP_SIEGE_DURATION
	# Bleed velocity to zero so the anchor is instantaneous.
	u.velocity = Vector2.ZERO
	if SoundManager:
		SoundManager.wave_alarm()
	view.queue_redraw()


# Cruiser passive Siege Mode trigger. Counts visible capital targets (and the
# primary mission target) inside the siege envelope; commits the 8s anchored
# bombardment when the count reaches CRUISER_SIEGE_TARGET_THRESHOLD. The
# AUTO-SIEGE stance gates the auto-fire (default ON; flip via [V] to suppress).
# _try_fire_siege_mode_for handles the asteroid-field block — an aborted call
# does not consume the charge.
static func try_passive_siege(view, cruiser: TUnit) -> void:
	if cruiser == null or cruiser.ai_controlled or not cruiser.is_wing:
		return
	if cruiser.unit_type != "CRUISER" or cruiser.hull <= 0.0:
		return
	if cruiser.siege_charges <= 0 or cruiser.siege_until > view._mission_time:
		return
	if not view._stance_on(cruiser, "AUTO-SIEGE"):
		return
	var siege_range: float = view._max_weapon_range(cruiser) * view.CAP_SIEGE_RANGE_MUL
	var sr2: float = siege_range * siege_range
	var n := 0
	for eid: int in view._visible_enemy_ids:
		if not (eid in view._units):
			continue
		var u: TUnit = view._units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		var counts: bool = view._is_capital(u) or u.id == view._primary_id
		if not counts:
			continue
		if cruiser.position.distance_squared_to(u.position) <= sr2:
			n += 1
			if n >= view.CRUISER_SIEGE_TARGET_THRESHOLD:
				break
	if n >= view.CRUISER_SIEGE_TARGET_THRESHOLD:
		try_fire_siege_mode_for(view, cruiser)


# Destroyer passive Long Lance Salvo trigger. Auto-fires the 4-tube alpha when:
#   - target is a heavy capital (cruiser / carrier / support_carrier — frigates
#     and destroyers don't deserve a 4-tube salvo).
#   - all torpedo tubes are off cooldown (the alpha lands on one frame).
#   - at least one tube has the target in arc + range.
#   - salvo charge available; AUTO-SALVO stance on (default ON).
# _try_fire_torpedo_salvo_for handles the per-tube fan-out and charge spend.
static func try_passive_long_lance(view, destroyer: TUnit, target: TUnit) -> void:
	if destroyer == null or destroyer.ai_controlled or not destroyer.is_wing:
		return
	if destroyer.unit_type != "DESTROYER" or destroyer.hull <= 0.0:
		return
	if destroyer.salvo_charges <= 0:
		return
	if not view._stance_on(destroyer, "AUTO-SALVO"):
		return
	if target == null or target.hull <= 0.0:
		return
	# Heavy capital only — cruiser-or-heavier on either team-0 NPC or team-1 enemy.
	var heavy: bool = target.is_carrier \
		or target.unit_type == "cruiser" or target.unit_type == "CRUISER"
	if not heavy:
		return
	var any_in_arc := false
	var to_t: float = (target.position - destroyer.position).angle()
	var rel: float = wrapf(to_t - destroyer.facing, -PI, PI)
	var d: float = destroyer.position.distance_to(target.position)
	for w: Dictionary in destroyer.weapons:
		if String(w.get("kind", "")) != "torpedo":
			continue
		# All tubes must be off cooldown — the alpha is one frame, not a drip.
		if float(w.get("cd", 0.0)) > 0.0:
			return
		if d > float(w.get("range", 0.0)):
			continue
		var arc_c: float = float(w.get("arc_center", 0.0))
		var arc_h: float = float(w.get("arc_half", PI))
		if absf(wrapf(rel - arc_c, -PI, PI)) <= arc_h:
			any_in_arc = true
	if not any_in_arc:
		return
	try_fire_torpedo_salvo_for(view, destroyer)


# Frigate passive Point-Defense Surge trigger. Two saturation conditions, OR'd:
#   A. enemy missile saturation — at least FRIGATE_SURGE_MISSILE_THRESHOLD enemy
#      missiles tracking any friendly capital sit within
#      FRIGATE_SURGE_MISSILE_RADIUS px of the frigate (interceptable distance).
#   B. fighter swarm — at least FRIGATE_SURGE_FIGHTER_THRESHOLD enemy fighters
#      or HFs sit within FRIGATE_SURGE_FIGHTER_RADIUS px.
# AUTO-SURGE stance gates the auto-fire (default ON; flip via [V] to hold).
static func try_passive_pd_surge(view, frigate: TUnit) -> void:
	if frigate == null or frigate.ai_controlled or not frigate.is_wing:
		return
	if frigate.unit_type != "FRIGATE" or frigate.hull <= 0.0:
		return
	if frigate.surge_charges <= 0 or frigate.surge_until > view._mission_time:
		return
	if not view._stance_on(frigate, "AUTO-SURGE"):
		return
	# Trigger A — count inbound missiles on friendly capitals near this frigate.
	var mr2: float = view.FRIGATE_SURGE_MISSILE_RADIUS * view.FRIGATE_SURGE_MISSILE_RADIUS
	var inbound: int = 0
	for p: Dictionary in view._enemy_projectiles_near(frigate.position, view.FRIGATE_SURGE_MISSILE_RADIUS):
		if String(p["kind"]) != "missile":
			continue
		var pos: Vector2 = p["pos"]
		if frigate.position.distance_squared_to(pos) > mr2:
			continue
		var tid: int = int(p.get("target_id", -1))
		if not (tid in view._units):
			continue
		var tgt: TUnit = view._units[tid]
		if tgt.team != frigate.team:
			continue
		var is_cap: bool = tgt.is_carrier or tgt.is_npc_capital \
			or tgt.unit_type == "FRIGATE" \
			or tgt.unit_type == "DESTROYER" \
			or tgt.unit_type == "CRUISER"
		if not is_cap:
			continue
		inbound += 1
		if inbound >= view.FRIGATE_SURGE_MISSILE_THRESHOLD:
			try_fire_pd_surge_for(view, frigate)
			return
	# Trigger B — fighter pack inside intercept radius.
	var fr2: float = view.FRIGATE_SURGE_FIGHTER_RADIUS * view.FRIGATE_SURGE_FIGHTER_RADIUS
	var n_fighters: int = 0
	for eid: int in view._visible_enemy_ids:
		if not (eid in view._units):
			continue
		var u: TUnit = view._units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		if u.unit_type != "FIGHTER" and u.unit_type != "HEAVY_FIGHTER":
			continue
		if frigate.position.distance_squared_to(u.position) <= fr2:
			n_fighters += 1
			if n_fighters >= view.FRIGATE_SURGE_FIGHTER_THRESHOLD:
				try_fire_pd_surge_for(view, frigate)
				return


# Frigate picket destination — slot FRIGATE_PICKET_DISTANCE px ahead of the
# carrier along the nearest-visible-enemy vector. Falls back to carrier facing
# when nothing is visible. Used by the FRIGATE ESCORT branch in place of the
# default trail offset.
static func frigate_picket_dest(view, carrier: TUnit) -> Vector2:
	var pick: TUnit = view._nearest_visible_enemy(carrier.position, [], carrier.team)
	var dir: Vector2
	if pick != null:
		dir = (pick.position - carrier.position).normalized()
	else:
		dir = Vector2.RIGHT.rotated(carrier.facing)
	return carrier.position + dir * view.FRIGATE_PICKET_DISTANCE


# Stealth Fighter passive Dagger Run — pop cloak when an engaged capital
# target sits inside the approach window (700–1200 px). The existing pursuit
# closes under cloak; weapon AI commits the torpedo + missile when range
# permits, and the per-shot 1s decloak window stays per-craft. AUTO-CLOAK
# stance gates the auto-fire (default ON; flip via [V] to hold the charge).
static func try_stealth_dagger_cloak(view, wing: TUnit, target: TUnit) -> void:
	if wing == null or not wing.is_wing:
		return
	# Skip for followers — charges live on the leader and the cloak stamp
	# fans out to every craft via _try_fire_cloak_for. Running this for each
	# follower forces a leader lookup + capital test + range test that would
	# bail at `cloak_charges <= 0` anyway.
	if wing.craft_idx != 0:
		return
	if wing.unit_type != "RECON" or wing.hull <= 0.0:
		return
	if target == null or target.hull <= 0.0:
		return
	if not view._is_capital(target):
		return
	if not view._stance_on(wing, "AUTO-CLOAK"):
		return
	var leader: TUnit = wing
	if leader.cloak_charges <= 0:
		return
	if leader.cloak_until > view._mission_time:
		return
	var d: float = wing.position.distance_to(target.position)
	if d < view.STEALTH_CLOAK_TRIGGER_MIN or d > view.STEALTH_CLOAK_TRIGGER_MAX:
		return
	try_fire_cloak_for(view, leader)


# Gunship passive Flak Cloud trigger. Two saturation conditions, OR'd:
#   A. enemy swarm — count visible team-1 units inside GUNSHIP_FLAK_ENEMY_RADIUS
#      of the gunship; trigger at >= GUNSHIP_FLAK_ENEMY_THRESHOLD.
#   B. inbound missile — any enemy missile inside GUNSHIP_FLAK_MISSILE_RADIUS of
#      the gunship or its current protectee triggers immediately.
# AUTO-FLAK stance gates auto-fire (default ON; flip via [V] to hold).
static func try_passive_flak_cloud(view, gunship: TUnit) -> void:
	if gunship == null or gunship.ai_controlled or not gunship.is_wing:
		return
	# Charges live on the wing leader. Skip the projectile scan + visibility
	# walk for the four followers in a 5-craft flight (they'd bail at
	# `flak_charges <= 0` anyway).
	if gunship.craft_idx != 0:
		return
	if gunship.unit_type != "GUNSHIP" or gunship.hull <= 0.0 or gunship.docked:
		return
	if gunship.flak_charges <= 0:
		return
	if not view._stance_on(gunship, "AUTO-FLAK"):
		return
	# Trigger A — enemy swarm inside flak radius.
	var er2: float = view.GUNSHIP_FLAK_ENEMY_RADIUS * view.GUNSHIP_FLAK_ENEMY_RADIUS
	var n_enemies: int = 0
	for eid: int in view._visible_enemy_ids:
		if not (eid in view._units):
			continue
		var u: TUnit = view._units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		if gunship.position.distance_squared_to(u.position) <= er2:
			n_enemies += 1
			if n_enemies >= view.GUNSHIP_FLAK_ENEMY_THRESHOLD:
				try_fire_flak_cloud_for(view, gunship)
				return
	# Trigger B — inbound missile near the gunship or its protectee.
	var protectee: TUnit = gunship_protectee(view, gunship)
	var mr2: float = view.GUNSHIP_FLAK_MISSILE_RADIUS * view.GUNSHIP_FLAK_MISSILE_RADIUS
	# Query around the larger of (gunship, protectee) — when a protectee exists
	# we widen the search to cover both anchors with one bucket scan.
	var scan_radius: float = view.GUNSHIP_FLAK_MISSILE_RADIUS
	var scan_anchor: Vector2 = gunship.position
	if protectee != null:
		var split: float = gunship.position.distance_to(protectee.position) * 0.5
		scan_anchor = (gunship.position + protectee.position) * 0.5
		scan_radius = view.GUNSHIP_FLAK_MISSILE_RADIUS + split
	for p: Dictionary in view._enemy_projectiles_near(scan_anchor, scan_radius):
		if String(p["kind"]) != "missile":
			continue
		var pos: Vector2 = p["pos"]
		if gunship.position.distance_squared_to(pos) <= mr2:
			try_fire_flak_cloud_for(view, gunship)
			return
		if protectee != null and protectee.position.distance_squared_to(pos) <= mr2:
			try_fire_flak_cloud_for(view, gunship)
			return


# Fighter passive Split-S evasion trigger. Two trigger gates, OR'd. Runs on
# the wing leader (charges live there); the leader scans every live craft of
# the wing for threats, and on fire stamps the speed/turn boost on every
# craft. AUTO-SPLITS stance gates auto-fire (default ON; flip via [V] to hold).
static func try_passive_split_s(view, wing: TUnit, delta: float) -> void:
	if wing == null or not wing.is_wing:
		return
	# Skip for followers — charges live on the leader, the leader scans every
	# craft for threats, and on fire the stamp fans out to all craft. Running
	# this for each follower would re-scan all projectiles + visible enemies
	# 5× per frame.
	if wing.craft_idx != 0:
		return
	if wing.unit_type != "FIGHTER" or wing.hull <= 0.0 or wing.docked:
		return
	var leader: TUnit = wing
	if leader.splits_charges <= 0:
		return
	if leader.splits_until > view._mission_time:
		return
	# Hysteresis: don't re-fire while the cooldown window is open. Prevents
	# strobing on a wing under sustained missile fire.
	if leader.splits_cooldown_until > view._mission_time:
		return
	if not view._stance_on(wing, "AUTO-SPLITS"):
		return
	var craft: Array = view._wing_craft(wing.wing_idx, wing.team)
	# Trigger A — inbound missile homing on any craft inside trip radius.
	var mr2: float = view.FIGHTER_SPLITS_MISSILE_RADIUS * view.FIGHTER_SPLITS_MISSILE_RADIUS
	# Use the leader as the bucket scan anchor; followers in formation are
	# always within ~150 px (V-wedge) of the leader, and FIGHTER_SPLITS_MISSILE_RADIUS
	# (250 px) + leader-to-follower offset fits comfortably in the bucket ring.
	var split_scan: float = view.FIGHTER_SPLITS_MISSILE_RADIUS + 200.0
	for p: Dictionary in view._inbound_projectiles_near(wing.team, leader.position, split_scan):
		if String(p["kind"]) != "missile":
			continue
		var tid: int = int(p.get("target_id", -1))
		var hit: bool = false
		for c: TUnit in craft:
			if c.hull <= 0.0 or c.docked:
				continue
			if tid != c.id:
				continue
			if c.position.distance_squared_to(p["pos"]) <= mr2:
				hit = true
				break
		if hit:
			fire_split_s(view, leader)
			return
	# Trigger B — sustained tail-chase. Any craft of the wing with an enemy
	# small craft inside its rear arc and FIGHTER_SPLITS_TAIL_RANGE px ticks
	# the wing-level fighter_tail_timer (stored on the leader). Once the
	# accumulated time crosses FIGHTER_SPLITS_TAIL_S, the whole wing reflexes.
	var tr2: float = view.FIGHTER_SPLITS_TAIL_RANGE * view.FIGHTER_SPLITS_TAIL_RANGE
	var any_chaser: bool = false
	var visible: Dictionary = view._visible_to(wing)
	for c2: TUnit in craft:
		if c2.hull <= 0.0 or c2.docked:
			continue
		var rear_facing: float = wrapf(c2.facing + PI, -PI, PI)
		for eid: int in visible:
			if not (eid in view._units):
				continue
			var u: TUnit = view._units[eid]
			if u.hull <= 0.0 or u.docked or not u.is_wing:
				continue
			if c2.position.distance_squared_to(u.position) > tr2:
				continue
			var to_chaser: float = (u.position - c2.position).angle()
			var arc_d: float = absf(wrapf(to_chaser - rear_facing, -PI, PI))
			if arc_d <= view.FIGHTER_REAR_ARC_HALF:
				any_chaser = true
				break
		if any_chaser:
			break
	if any_chaser:
		leader.fighter_tail_timer += delta
		if leader.fighter_tail_timer >= view.FIGHTER_SPLITS_TAIL_S:
			fire_split_s(view, leader)
			return
	else:
		leader.fighter_tail_timer = maxf(0.0, leader.fighter_tail_timer - delta)


# Stamp Split-S state on every live craft of the FIGHTER wing. Decrements the
# leader's charge; resets the tail timer. Decay back to baseline runs in the
# global tick loop (speed_mul + turn_rate restored when splits_until expires).
static func fire_split_s(view, leader: TUnit) -> void:
	leader.splits_charges -= 1
	leader.fighter_tail_timer = 0.0
	leader.splits_cooldown_until = view._mission_time + view.FIGHTER_SPLITS_DURATION + view.FIGHTER_SPLITS_COOLDOWN
	for c: TUnit in view._wing_craft(leader.wing_idx, leader.team):
		if c.hull <= 0.0:
			continue
		c.splits_until = view._mission_time + view.FIGHTER_SPLITS_DURATION
		c.speed_mul = view.FIGHTER_SPLITS_SPEED_MUL
		c.turn_rate = c.turn_rate * view.FIGHTER_SPLITS_TURN_MUL
	if SoundManager:
		SoundManager.wave_alarm()
	view.queue_redraw()


# True when an in-flight missile/torpedo should drop its lock on this unit:
# active cloak (not in the post-shot decloak window) OR active Fighter Split-S.
static func missile_lock_broken(view, u: TUnit) -> bool:
	if u.cloak_until > view._mission_time and u.cloak_decloak_until <= view._mission_time:
		return true
	if u.splits_until > view._mission_time:
		return true
	return false


# Gunship protectee picker. Returns the nearest valid friendly inside
# GUNSHIP_SCREEN_RADIUS. Eligible: player carrier, NPC capital, Bomber wing,
# Heavy Fighter wing. Returns null when no protectee is in range — the gunship
# falls through to standard escort/engage behaviour.
static func gunship_protectee(view, gunship: TUnit) -> TUnit:
	# Bucket-narrow to same-team candidates inside GUNSHIP_SCREEN_RADIUS. The
	# helper applies hull/dock + radius checks; we keep the eligibility filter
	# (carrier / NPC capital / Bomber / Heavy Fighter) and closest-pick logic.
	var best: TUnit = null
	var best_d2: float = INF
	for u: TUnit in view._bucket_unit_candidates(gunship.position, gunship.team, view.GUNSHIP_SCREEN_RADIUS):
		if u == gunship:
			continue
		var eligible: bool = u.is_carrier or u.is_npc_capital \
			or (u.is_wing and (u.unit_type == "BOMBER" or u.unit_type == "HEAVY_FIGHTER"))
		if not eligible:
			continue
		var d2: float = gunship.position.distance_squared_to(u.position)
		if d2 < best_d2:
			best = u
			best_d2 = d2
	return best


# ---------------------------------------------------------------------------
# Steering and engagement — docs/combat.md § Movement Physics
#
# `steer_toward` is the float-integration core of the whole sim: velocity
# ramp, turn-rate clamp, `speed_mul`, `delta` accumulation. Every unit on
# both sides runs through it every tick, so the ORDER of its float operations
# is sim state. `engage_target` is the dispatcher that fires nine of the
# ability hooks above before handing positioning to the kite/pursuit profile.
# ---------------------------------------------------------------------------

static func steer_toward(view, unit: TUnit, dest: Vector2, delta: float) -> void:
	# Stationary units (stations, idle escort targets) never move.
	if unit.speed <= 0.0 and unit.accel <= 0.0:
		return
	# Cruiser Siege Mode anchors the unit in place — bleed velocity but skip
	# both rotation and translation.
	if unit.siege_until > view._mission_time:
		unit.velocity = unit.velocity.move_toward(Vector2.ZERO, unit.accel * delta)
		unit.position += unit.velocity * delta
		return
	var diff := dest - unit.position
	var dist := diff.length()
	if dist < 0.5:
		# At destination — bleed velocity toward zero, integrate.
		unit.velocity = unit.velocity.move_toward(Vector2.ZERO, unit.accel * delta)
		unit.position += unit.velocity * delta
		return
	var desired_heading := diff.angle()
	# QUALIFIED deliberately: Godot 4.4+ has a BUILT-IN global rotate_toward(from,
	# to, delta), so an unqualified call here resolves to that 3-arg function
	# instead of this module's static and fails to parse.
	unit.facing = WingCombat.rotate_toward(view, unit.facing, desired_heading,
		unit.turn_rate * delta)
	# Thrust along current facing — momentum lags the heading so the unit banks
	# through the turn instead of snapping.
	var thrust_dir := Vector2.RIGHT.rotated(unit.facing)
	var desired_vel := thrust_dir * unit.speed * unit.speed_mul
	unit.velocity = unit.velocity.move_toward(desired_vel, unit.accel * delta)
	unit.position += unit.velocity * delta


static func rotate_toward(view, current: float, target: float, max_step: float) -> float:
	var diff := wrapf(target - current, -PI, PI)
	if absf(diff) <= max_step:
		return target
	return current + signf(diff) * max_step


static func engage_target(view, wing: TUnit, target: TUnit, delta: float) -> void:
	if wing.traits != null:   # HOOK on_engage
		wing.traits.on_engage(view, wing, target)
	# Bomber-specific: torpedo bombing run on capital targets supersedes the
	# generic dispatch. _try_bombing_run returns true if it consumed the move
	# (APPROACH or EGRESS phase); false falls through (non-capital target,
	# torpedoes dry, or charge spent — bomber reverts to standard pursuit).
	if wing.unit_type == "BOMBER" and try_bombing_run(view, wing, target, delta):
		return
	# Heavy Fighter passive Dive Strike. _try_hf_dive_strike returns true if it
	# consumed the move (commit dive, mid-dive run, or post-dive extend); false
	# falls through to standard pursuit (no dive charge, non-capital target,
	# inside trigger range, or extend already done).
	if wing.unit_type == "HEAVY_FIGHTER" and try_hf_dive_strike(view, wing, target, delta):
		return
	# Cruiser passive Siege Mode — opportunistic auto-trigger before movement
	# dispatch. Doesn't consume the move (siege only changes state); standoff
	# kite profile still drives positioning.
	if wing.unit_type == "CRUISER":
		try_passive_siege(view, wing)
	# Destroyer passive Long Lance Salvo — opportunistic auto-trigger on heavy
	# capital targets in arc + range with all 4 tubes off cooldown. Doesn't
	# consume the move; the kite profile drives positioning.
	if wing.unit_type == "DESTROYER":
		try_passive_long_lance(view, wing, target)
	# Frigate passive Point-Defense Surge — saturation/swarm trigger; checks
	# global state (projectiles + visible enemies), not the engagement target.
	if wing.unit_type == "FRIGATE":
		try_passive_pd_surge(view, wing)
	# Stealth Fighter passive Dagger Run — pop cloak inside the approach
	# window when committing to a capital target. The existing pursuit then
	# closes under cloak; the torpedo + missile fire when range allows.
	if wing.unit_type == "RECON":
		try_stealth_dagger_cloak(view, wing, target)
	# Gunship passive Flak Cloud — saturation-driven; checks global state
	# (visible enemies + inbound missiles), not the engagement target. Trigger
	# fires whenever the swarm/missile gate trips, regardless of whether
	# pursuit or anchored screen drives positioning.
	if wing.unit_type == "GUNSHIP":
		try_passive_flak_cloud(view, wing)
	# Per-airframe profile dispatch. Default is the legacy "fly through" pursuit
	# (small perpendicular bias so the target stays inside the narrow fore arc
	# for most of each pass). Strike-class airframes register kite profiles.
	var profile: Dictionary = view.ENGAGE_PROFILE.get(wing.unit_type, {})
	if wing.traits != null:   # HOOK engage_profile
		profile = wing.traits.engage_profile(view, wing, target, profile)
	var kind: String = String(profile.get("kind", "pursuit"))
	match kind:
		"kite":
			engage_kite(view, wing, target, profile, delta)
		_:
			engage_pursuit(view, wing, target, delta)


# Bomber bombing-run phase machine (Proposal #1, replaces [T] hotkey).
#
# APPROACH: fly straight at the capital target. On entry inside
# BOMBER_COMMIT_RANGE_FRAC × torpedo range AND with the leader's salvo charge
# still loaded AND with at least one torpedo on each surviving craft, fire the
# wing-wide salvo via _try_fire_torpedo_salvo_for and stamp every craft into
# EGRESS for BOMBER_EGRESS_DURATION s. Direction is the right-hand
# perpendicular of the engagement vector (bank away).
#
# EGRESS: steer 120° off the engagement vector at full speed for the duration,
# then drop back to APPROACH and re-engage.
#
# Returns false (caller falls through to standard pursuit/kite) if the target
# isn't a capital, the bomber's charge is gone, or torpedoes are dry — in any
# of those cases the bomber should still hold the line with cannons rather
# than disengaging. AUTO-SALVO stance off also disables the auto-fire (the
# bomber stays in APPROACH and rams cannons, never committing the salvo).
static func try_bombing_run(view, wing: TUnit, target: TUnit, delta: float) -> bool:
	if not view._is_capital(target):
		return false
	if wing.bomber_run_phase == 1:
		# EGRESS — bank away at the locked direction until duration expires.
		if view._mission_time < wing.bomber_egress_until:
			var dest: Vector2 = wing.position + wing.bomber_egress_dir * 480.0
			steer_toward(view, wing, dest, delta)
			return true
		# Egress done — back to APPROACH.
		wing.bomber_run_phase = 0
		wing.bomber_egress_until = -1.0
	# APPROACH — fly straight at the target.
	var to_target: Vector2 = target.position - wing.position
	var d: float = to_target.length()
	steer_toward(view, wing, target.position, delta)
	# Commit gate: per-craft torpedo readiness, leader charge, AUTO-SALVO stance.
	var leader: TUnit = view._wing_leader(wing.wing_idx, wing.team)
	if leader == null:
		return true
	if leader.salvo_charges <= 0:
		return true
	if not view._stance_on(leader, "AUTO-SALVO"):
		return true
	if wing.torpedoes <= 0:
		return true
	var commit_r: float = bomber_torpedo_range(view, wing) * view.BOMBER_COMMIT_RANGE_FRAC
	if d > commit_r:
		return true
	# Inside commit range — fire the wing-wide salvo and stamp every craft
	# into EGRESS. Salvo handler aborts cleanly if no craft can land any
	# torpedo (no charge spent).
	try_fire_torpedo_salvo_for(view, leader)
	if leader.salvo_charges > 0:
		# Salvo aborted (no in-arc target); stay in APPROACH for next frame.
		return true
	var dir_unit: Vector2 = (to_target / d) if d > 0.5 else Vector2.RIGHT.rotated(wing.facing)
	# Bank 120° off the engagement vector; flight parity decides which side.
	var sign: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	var egress_dir: Vector2 = dir_unit.rotated(view.BOMBER_EGRESS_TURN * sign) * -1.0
	for c: TUnit in view._wing_craft(wing.wing_idx, wing.team):
		c.bomber_run_phase    = 1
		c.bomber_egress_until = view._mission_time + view.BOMBER_EGRESS_DURATION
		c.bomber_egress_dir   = egress_dir
	return true


# Max torpedo range across the bomber's loaded torpedo hardpoints. Falls back
# to 780 (stock Bomber torpedo range) if no torpedo hardpoint is present, so
# the commit gate stays sane for variant overlays that drop range below stock.
static func bomber_torpedo_range(view, wing: TUnit) -> float:
	var r := 0.0
	for w: Dictionary in wing.weapons:
		if String(w.get("kind", "")) != "torpedo":
			continue
		r = maxf(r, float(w.get("range", 0.0)))
	return r if r > 0.0 else 780.0


# Heavy Fighter passive Dive Strike state machine.
#   Phase EXTEND (extend_until > _mission_time): fly extend_dir; suppresses
#     normal pursuit so the HF separates from the target before reacquiring.
#   Phase DIVE (speed_mul > 1.0): fly straight at target; weapons fire under
#     normal arc rules. On expiry the per-craft hf_dive_armed flag rolls into
#     EXTEND with extend_dir banked perpendicular off the engagement vector.
#   Phase APPROACH (default): if leader has a dive charge, target is capital,
#     and distance > HF_DIVE_TRIGGER_RANGE, fire DIVE_BOOST and arm extend.
# Returns true if it consumed the move; false to fall through to standard
# pursuit (no charge available and no active phase).
static func try_hf_dive_strike(view, wing: TUnit, target: TUnit, delta: float) -> bool:
	# EXTEND phase — suppress targeting and bank away.
	if view._mission_time < wing.extend_until:
		var dest_e: Vector2 = wing.position + wing.extend_dir * 480.0
		steer_toward(view, wing, dest_e, delta)
		return true
	# Dive just expired this frame — arm extend with a perpendicular bank off
	# the engagement vector. wing_idx parity splits the wing onto opposite
	# climb-out sides so a 5-craft flight doesn't stack on one curve.
	if wing.hf_dive_armed and wing.speed_mul <= 1.0:
		var to_t: Vector2 = target.position - wing.position
		var d_t: float = to_t.length()
		var fwd: Vector2 = (to_t / d_t) if d_t > 0.5 else Vector2.RIGHT.rotated(wing.facing)
		var sgn: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
		var perp: Vector2 = Vector2(-fwd.y, fwd.x) * sgn
		wing.extend_dir   = perp
		wing.extend_until = view._mission_time + view.HF_EXTEND_DURATION
		wing.hf_dive_armed = false
		var dest_x: Vector2 = wing.position + perp * 480.0
		steer_toward(view, wing, dest_x, delta)
		return true
	# Mid-dive: straight run at the target.
	if wing.speed_mul > 1.0:
		steer_toward(view, wing, target.position, delta)
		return true
	# APPROACH: try to commit a dive on capital targets at stand-off range.
	if not view._is_capital(target):
		return false
	var leader: TUnit = view._wing_leader(wing.wing_idx, wing.team)
	if leader == null or leader.dive_charges <= 0:
		return false
	var d: float = wing.position.distance_to(target.position)
	if d <= view.HF_DIVE_TRIGGER_RANGE:
		return false
	try_fire_dive_boost_for(view, leader)
	if leader.dive_charges > 0:
		# Dive failed to commit (e.g. already boosted). Fall through.
		return false
	# Latch extend-armed on every craft so each one schedules its own climb-out
	# when ITS dive expires (per-craft, since followers may peel off the leader
	# in formation).
	for c: TUnit in view._wing_craft(wing.wing_idx, wing.team):
		c.hf_dive_armed = true
	steer_toward(view, wing, target.position, delta)
	return true


static func engage_pursuit(view, wing: TUnit, target: TUnit, delta: float) -> void:
	var dir := 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	steer_toward(view, wing, pursuit_aim_point(view, wing, target, dir), delta)


# Kite engagement: hold around `kite_range` from the target. If we're closer
# than `break_dist`, break perpendicular at full speed to extend back out
# before re-engaging. Outside `kite_range × 1.1`, close to range. Within the
# kite ring, drift parallel to the target so the fore arc stays on it.
static func engage_kite(view, wing: TUnit, target: TUnit, profile: Dictionary, delta: float) -> void:
	var kite_r: float   = float(profile.get("kite_range", 600.0))
	var break_r: float  = float(profile.get("break_dist", kite_r * 0.55))
	var to_target: Vector2 = target.position - wing.position
	var d: float = to_target.length()
	if d < 0.5:
		engage_pursuit(view, wing, target, delta)
		return
	var dir: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	if d < break_r:
		# Too close — break perpendicular to extend out, no firing geometry.
		var perp: Vector2 = Vector2(-to_target.y, to_target.x) / d
		var dest: Vector2 = wing.position + perp * dir * 240.0 - (to_target / d) * 220.0
		steer_toward(view, wing, dest, delta)
		return
	if d > kite_r * 1.1:
		# Too far — close on the lead aim point at full speed.
		var lead_t: float = clampf(d / 600.0, 0.0, 0.4)
		var aim: Vector2 = target.position + target.velocity * lead_t
		steer_toward(view, wing, aim, delta)
		return
	# In the kite ring — orbit slowly so the fore arc stays on the target.
	var perp: Vector2 = Vector2(-to_target.y, to_target.x) / d
	var orbit_pt: Vector2 = target.position - (to_target / d) * kite_r + perp * dir * 40.0
	steer_toward(view, wing, orbit_pt, delta)


# Compute a pursuit aim point: target's predicted position plus a perpendicular
# offset that grows as the attacker closes in, so the attacker arcs past
# instead of ramming. `side` is +1 / -1 — flights alternate so they don't stack.
static func pursuit_aim_point(view, attacker: TUnit, target: TUnit, side: float) -> Vector2:
	var to_target := target.position - attacker.position
	var d := to_target.length()
	# Lead by where the target will be when our shots get there. Cheap linear
	# predictor — fine for slow capitals and other small craft.
	var lead_t := clampf(d / 600.0, 0.0, 0.4)
	var aim := target.position + target.velocity * lead_t
	if d < 0.5:
		return aim
	# Offset shrinks at long range (max time-on-target through the fore cone)
	# and grows close in so the attacker breaks past rather than colliding.
	var offset_dist := clampf(70.0 - d * 0.35, 14.0, 55.0)
	var perp := Vector2(-to_target.y, to_target.x) / d
	return aim + perp * offset_dist * side
