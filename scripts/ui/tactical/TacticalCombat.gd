extends RefCounted

# Carrier hangars, wing manoeuvres and engagement behaviour.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const SimRand = preload("res://scripts/net/SimRandom.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func _tick_enemy_hangar(parent: TUnit, delta: float) -> void:
	if parent.hull <= 0.0:
		return
	parent.launch_cooldown = maxf(0.0, parent.launch_cooldown - delta)
	if parent.launch_cooldown > 0.0:
		return
	# Trigger: any live, undocked friendly within range.
	var trigger_r2 := Balance.ENEMY_LAUNCH_TRIGGER_RANGE * Balance.ENEMY_LAUNCH_TRIGGER_RANGE
	var any_close := false
	for u: TUnit in tv._units.values():
		if u.team != 0 or u.hull <= 0.0 or u.docked:
			continue
		if u.position.distance_squared_to(parent.position) <= trigger_r2:
			any_close = true
			break
	if not any_close:
		return
	# Fleet Carrier — Alpha Strike Launch. The first time the trigger fires,
	# the carrier launches every ready wing simultaneously and stamps a shared
	# strike target (player carrier preferred, otherwise the closest threat
	# that just tripped the trigger) on every bomber/HF leader. After the
	# alpha, fall back to the standard ENEMY_LAUNCH_INTERVAL trickle.
	if parent.unit_type == "carrier" and not parent.first_wave_fired:
		_launch_enemy_alpha_strike(parent)
		parent.first_wave_fired = true
		parent.launch_cooldown = Balance.ENEMY_LAUNCH_INTERVAL
		return
	# Launch one ready wing — find a leader (craft_idx == 0) whose entire
	# flight is docked + rearmed, then launch the whole flight together.
	for u: TUnit in tv._units.values():
		if u.team == 1 and u.is_wing and u.craft_idx == 0 \
				and u.parent_id == parent.id \
				and u.docked and u.hull > 0.0 and u.dock_timer <= 0.0:
			_launch_enemy_wing(u)
			parent.launch_cooldown = Balance.ENEMY_LAUNCH_INTERVAL
			return


# Pick one wounded, hard-pressed friendly wing every FOCUS_BROKER_INTERVAL
# seconds. While `focus_locked_until` is in the future, the previous pick
# stays — hysteresis to keep airborne wings from thrashing as attacker counts
# shift frame-to-frame. The pick is a soft preference (FOCUS_BROKER_WEIGHT
# applied in _target_score) — Fighter Wingman Cover still wins for fighters
# peeling to defend a Bomber, so the broker steers without overriding.
func _tick_enemy_focus(parent: TUnit, delta: float) -> void:
	if parent.hull <= 0.0:
		return
	parent.focus_broker_cd = maxf(0.0, parent.focus_broker_cd - delta)
	# Drop a stale lock if the target died or vanished — lets the next refresh
	# pick fresh meat rather than re-evaluating against a corpse.
	if parent.focus_target_id != -1:
		if not (parent.focus_target_id in tv._units):
			parent.focus_target_id = -1
			parent.focus_locked_until = -1.0
		else:
			var ft: TUnit = tv._units[parent.focus_target_id]
			if ft.team != 0 or ft.hull <= 0.0 or ft.docked:
				parent.focus_target_id = -1
				parent.focus_locked_until = -1.0
	if parent.focus_broker_cd > 0.0:
		return
	parent.focus_broker_cd = Balance.FOCUS_BROKER_INTERVAL
	# Hysteresis — don't flip the pick while the lock window is open.
	if tv._mission_time < parent.focus_locked_until and parent.focus_target_id != -1:
		return
	# Walk this carrier's airborne wings and tally attacker counts per target.
	# Only count wings that are alive, undocked, and engaging team-0 visible
	# units — the broker should only consider targets that enemies can actually
	# pile on.
	var attackers: Dictionary = {}   # friendly id → int count
	for u: TUnit in tv._units.values():
		if not (u.team == 1 and u.is_wing and not u.docked and u.hull > 0.0):
			continue
		if u.parent_id != parent.id:
			continue
		if u.target_id == -1 or not (u.target_id in tv._units):
			continue
		var t: TUnit = tv._units[u.target_id]
		if t.team != 0 or t.hull <= 0.0 or t.docked:
			continue
		attackers[t.id] = int(attackers.get(t.id, 0)) + 1
	# Score candidates: must satisfy attacker threshold AND hull cap. Tie-break
	# lowest hull (finish-the-wreck preference).
	var best_id: int = -1
	var best_hull: float = INF
	for fid in attackers:
		if int(attackers[fid]) < Balance.FOCUS_BROKER_MIN_ATTACKERS:
			continue
		var f: TUnit = tv._units[fid]
		if f.hull >= Balance.FOCUS_BROKER_HULL_MAX:
			continue
		if f.hull < best_hull:
			best_hull = f.hull
			best_id = fid
	if best_id == -1:
		# No eligible target — clear the focus so wings don't keep pulling on
		# yesterday's pick.
		parent.focus_target_id = -1
		return
	if best_id != parent.focus_target_id:
		parent.focus_target_id = best_id
		parent.focus_locked_until = tv._mission_time + Balance.FOCUS_BROKER_LOCK
		# Visual tell — pulse-ring the new focus blip for one short frame so
		# the player can see the coordination decision land.
		var pick: TUnit = tv._units[best_id]
		pick.focus_pulse_until = tv._mission_time + Balance.FOCUS_PULSE_DURATION
		tv.queue_redraw()


func _launch_enemy_wing(wing: TUnit) -> void:
	if not (wing.parent_id in tv._units):
		return
	var parent: TUnit = tv._units[wing.parent_id]
	if parent.hull <= 0.0:
		return
	# Multi-craft enemy wings: launch every live, docked craft of the wing as
	# a flight. Followers spawn at formation-slot offsets so the wing exits the
	# hangar in formation.
	var craft: Array = []
	for u: TUnit in tv._units.values():
		if u.team == 1 and u.is_wing and u.wing_idx == wing.wing_idx \
				and u.hull > 0.0 and u.docked:
			craft.append(u)
	craft.sort_custom(func(a: TUnit, b: TUnit) -> bool: return a.craft_idx < b.craft_idx)
	var fwd := Vector2(cos(parent.facing), sin(parent.facing))
	var perp := Vector2(-fwd.y, fwd.x)
	for c: TUnit in craft:
		c.docked = false
		var foff: Vector2 = tv._formation_offset(c.craft_idx)
		# Deterministic launch scatter (Agent #7) — was a bare randf_range pair,
		# which desynced every enemy hangar launch on tick one.
		var elk: int = SimRand.mix([TV._SALT_ENEMY_LAUNCH, tv._sim_tick, c.id])
		c.position = parent.position \
				+ fwd * (SimRand.randf_range_key(elk, 40.0, 90.0) - foff.y) \
				+ perp * (SimRand.randf_range_key(
					SimRand.mix([elk, 1]), -50.0, 50.0) + foff.x)
		c.facing   = parent.facing
		c.velocity = Vector2.ZERO
		c.target_id = -1
		c.ai_state = "patrol"
		c.missiles  = c.max_missiles
		c.ammo      = c.max_ammo
		c.torpedoes = c.max_torpedoes
		c.bomber_run_phase    = 0
		c.bomber_egress_until = -1.0
		c.bomber_egress_dir   = Vector2.ZERO
		c.hf_dive_armed = false
		c.extend_until  = -1.0
		c.extend_dir    = Vector2.ZERO
		# Fighter Split-S — drop any active boost from the prior sortie so the
		# relaunched flight starts at baseline turn_rate / speed_mul.
		if c.splits_until > 0.0:
			c.splits_until = -1.0
			c.speed_mul = 1.0
			c.turn_rate = c.turn_rate / Balance.FIGHTER_SPLITS_TURN_MUL
		c.fighter_tail_timer = 0.0
		tv._factions._reset_weapon_cooldowns(c)


# Fleet Carrier alpha-strike — launch every ready wing in one frame and stamp
# a shared strike_target_id on bomber/HF leaders so the package commits as one
# coordinated push. Fighter-class wings keep their own picker (escort role,
# fall through to standard `_pick_enemy_wing_target`). Called once per parent
# carrier from `_tick_enemy_hangar`; subsequent launches use the standard path.
func _launch_enemy_alpha_strike(parent: TUnit) -> void:
	# Resolve the strike anchor — prefer the player carrier; fall back to the
	# nearest team-0 unit that tripped the trigger if the carrier is gone.
	# Prefer the NEAREST hostile carrier (Agent #5) — in multiplayer there are
	# several, and hard-coding the local one would make every client's AI commit
	# to a different target. Single-player has exactly one, unchanged.
	var anchor_id := -1
	var anchor_d2 := INF
	for pc: TUnit in tv._units.values():
		if not pc.is_carrier or pc.ai_controlled or pc.hull <= 0.0:
			continue
		if pc.team == parent.team:
			continue
		var d2 := parent.position.distance_squared_to(pc.position)
		if d2 < anchor_d2:
			anchor_d2 = d2
			anchor_id = pc.id
	if anchor_id == -1:
		var nearest := tv._sensors.nearest_in_range(
			parent.position, 0, Balance.ENEMY_LAUNCH_TRIGGER_RANGE
		)
		if nearest:
			anchor_id = nearest.id
	# Walk every ready leader of this hangar and launch in one frame. Stamp
	# strike_target_id on bomber/HF leaders only — fighters stay flexible.
	for u: TUnit in tv._units.values():
		if u.team != 1 or not u.is_wing or u.craft_idx != 0:
			continue
		if u.parent_id != parent.id or not u.docked:
			continue
		if u.hull <= 0.0 or u.dock_timer > 0.0:
			continue
		_launch_enemy_wing(u)
		if anchor_id != -1 and (u.unit_type == "BOMBER" or u.unit_type == "HEAVY_FIGHTER"):
			# Override the launched flight's target acquisition so the strike
			# commits even if the anchor sits outside detect_range. Stamping
			# both strike_target_id (record) and target_id (live engagement)
			# on every craft skips the standard `_pick_enemy_wing_target` gate.
			for c: TUnit in tv._units.values():
				if c.team == 1 and c.is_wing and c.wing_idx == u.wing_idx:
					c.strike_target_id = anchor_id
					c.target_id = anchor_id


func _move_enemy_wing(wing: TUnit, delta: float) -> void:
	if wing.docked:
		return

	# Reactive passives mirror the player side. The trigger helpers are now
	# team-symmetric (read `_visible_to(wing)` and the symmetric projectile
	# bucket) and gate on airframe + charges, so enemy fighters reflex Split-S
	# under missile fire or sustained tail-chase exactly like the player.
	# Charges are granted in `_apply_enemy_wing_perks` on the supply-tier ladder.
	if wing.unit_type == "FIGHTER":
		tv._abilities._try_passive_split_s(wing, delta)

	# RTB trigger — OR'd named gates. Reads as a checklist:
	#   RTB_HULL_LOW       hull at or below ENEMY_WING_RTB_HULL (legacy 0.30)
	#   RTB_DRY            every weapon counter spent (_wing_is_dry)
	#   RTB_LAST_OF_WING   sole survivor of a wing that launched >= 3 craft
	#   RTB_OUTNUMBERED    >= 3 visible enemy attackers AND hull < 0.55
	#   RTB_PARENT_RECALL  parent carrier hull < 0.40 (carrier panics)
	var dry := tv._wing_is_dry(wing)
	var rtb_hull_low      := wing.hull <= Balance.ENEMY_WING_RTB_HULL
	var rtb_dry           := dry
	var rtb_last_of_wing  := _wing_is_last_survivor(wing)
	var rtb_outnumbered   := wing.hull < 0.55 and _count_visible_attackers(wing) >= 3
	var parent_alive := wing.parent_id != -1 and wing.parent_id in tv._units \
			and (tv._units[wing.parent_id] as TUnit).hull > 0.0
	var rtb_parent_recall := parent_alive \
			and (tv._units[wing.parent_id] as TUnit).hull < 0.40
	var should_rtb := rtb_hull_low or rtb_dry or rtb_last_of_wing \
			or rtb_outnumbered or rtb_parent_recall
	if should_rtb and parent_alive and wing.ai_state != "rtb":
		wing.ai_state = "rtb"
		# Earned kill-confirm chip: the player whittled an enemy wing down to
		# one craft. Once per wing (parent.lost_contact_chip_seen reuse would
		# collide — separate latch on the wing leader).
		if rtb_last_of_wing and not wing.wing_broken_chip_seen:
			wing.wing_broken_chip_seen = true
			tv._notif("Enemy wing broken", 2.0)
	# Panic Break — short-lived reflex when missile saturation pushes a fighter
	# below half hull AND no Split-S charge is available. Separate from RTB:
	# wing keeps target, doesn't dock, just breaks away from the projectile
	# centroid for PANIC_DURATION s. Explicit exit by timer.
	if wing.unit_type == "FIGHTER" and wing.panic_until < tv._mission_time \
			and wing.splits_charges <= 0 and wing.hull < 0.5:
		# _enemy_missile_centroid returns Vector2.INF when fewer than
		# PANIC_MISSILE_THRESHOLD inbound missiles are inside the scan ring.
		var panic_centroid: Vector2 = tv._ordnance._enemy_missile_centroid(wing.position, Balance.PANIC_SCAN_RADIUS)
		if panic_centroid != Vector2.INF:
			wing.panic_until = tv._mission_time + Balance.PANIC_DURATION
			var away := wing.position - panic_centroid
			if away.length_squared() > 0.01:
				wing.panic_away_dir = away.normalized()
			else:
				wing.panic_away_dir = Vector2.RIGHT.rotated(wing.facing + PI)

	# Drop any dead / docked target reference.
	if wing.target_id in tv._units:
		var t: TUnit = tv._units[wing.target_id]
		if t.hull <= 0.0 or t.docked or t.team != 0:
			wing.target_id = -1
			wing.strike_target_id = -1
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0

	# Lost-contact reflex. With enemies now fog-gated, an alpha-strike anchor or
	# previously-acquired target may sit outside _visible_friendly_ids if the
	# player kites out of sensor range. Stamp a LOST_CONTACT_TIMEOUT countdown
	# on the first invisible frame; on expiry, drop the strike anchor and let
	# the wing return to patrol around its parent. Reacquiring (target visible
	# again) clears the timer.
	if wing.target_id != -1:
		if tv._visible_friendly_ids.has(wing.target_id):
			# Reacquired — drop any pending lost-contact window.
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0
		else:
			if wing.lost_contact_until < 0.0:
				wing.lost_contact_until = tv._mission_time + Balance.LOST_CONTACT_TIMEOUT
				wing.formation_compress_until = tv._mission_time + Balance.LOST_CONTACT_TIMEOUT
				# Fire the chip once per parent wave so a 5-wing strike package
				# generates a single notification, not five.
				if wing.parent_id in tv._units:
					var parent: TUnit = tv._units[wing.parent_id]
					if not parent.lost_contact_chip_seen:
						parent.lost_contact_chip_seen = true
						tv._notif("Enemy strike lost contact", 2.0)
			elif tv._mission_time >= wing.lost_contact_until:
				wing.target_id        = -1
				wing.strike_target_id = -1
				wing.lost_contact_until = -1.0
				wing.formation_compress_until = -1.0

	# Refresh / acquire target while not RTBing.
	if wing.ai_state != "rtb" and wing.target_id == -1:
		var picked := tv._targeting._pick_enemy_wing_target(wing)
		if picked:
			wing.target_id = picked.id
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0

	if wing.ai_state == "rtb":
		_enemy_wing_rtb(wing, delta)
		return

	# Panic Break override — steer along the cached away-vector for the rest of
	# the panic window. Skips both engage and loiter so the break is uninterrupted;
	# weapon AI in _update_weapons still gets to fire in arc on the original
	# target during the break. Explicit exit by timer (panic_until expiry).
	if wing.panic_until > tv._mission_time and wing.panic_away_dir != Vector2.ZERO:
		var dest := wing.position + wing.panic_away_dir * 400.0
		_steer_toward(wing, dest, delta)
		return

	if wing.target_id in tv._units:
		_engage_target(wing, tv._units[wing.target_id], delta)
		return

	# No target — loiter near parent (or current position if feral).
	_enemy_wing_loiter(wing, delta)


func _enemy_wing_rtb(wing: TUnit, delta: float) -> void:
	if wing.parent_id == -1 or not (wing.parent_id in tv._units):
		# Parent gone — go feral, fight on with whatever ordnance remains.
		wing.parent_id = -1
		wing.ai_state = "patrol"
		return
	var parent: TUnit = tv._units[wing.parent_id]
	if parent.hull <= 0.0:
		wing.parent_id = -1
		wing.ai_state = "patrol"
		return
	if wing.position.distance_to(parent.position) < 40.0:
		var damage := 1.0 - wing.hull
		wing.docked      = true
		wing.dock_timer  = tv._dock_time(wing, damage)
		wing.dock_total  = wing.dock_timer
		wing.repair_rate = damage / wing.dock_timer if wing.dock_timer > 0.0 else 0.0
	else:
		_steer_toward(wing, parent.position, delta)


func _enemy_wing_loiter(wing: TUnit, delta: float) -> void:
	var center: Vector2 = wing.position
	if wing.parent_id != -1 and wing.parent_id in tv._units:
		center = (tv._units[wing.parent_id] as TUnit).position
	wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
	var dest := center + Vector2(
		cos(wing.patrol_angle), sin(wing.patrol_angle)
	) * 280.0
	_steer_toward(wing, dest, delta)


func _move_follower(follower: TUnit, delta: float) -> void:
	if follower.docked:
		return
	# Promote to leader if no live leader exists. _wing_leader handles the
	# in-place craft_idx swap; the next frame this unit takes the leader path.
	var leader: TUnit = tv._wing_leader(follower.wing_idx, follower.team)
	if leader == null or leader.id == follower.id:
		# Either we just got promoted, or there is no leader at all. Either
		# way, fall back to the leader path so this craft can run orders.
		# Control picks the state machine, not side (a team-1 human/bot wing).
		if not follower.ai_controlled:
			tv._tc_move._move_wing(follower, delta)
		else:
			_move_enemy_wing(follower, delta)
		return

	# Leader is RECALLing — follower also seeks the carrier dock. Each craft
	# docks individually when it enters the dock zone (see RECALL handler).
	if not follower.ai_controlled and leader.order == TV.WingOrder.RECALL \
			and tv._carrier_for(follower) != null:
		var carrier: TUnit = tv._carrier_for(follower)
		if follower.position.distance_to(carrier.position) < 40.0:
			var damage := 1.0 - follower.hull
			follower.docked      = true
			follower.dock_timer  = tv._dock_time(follower, damage)
			follower.dock_total  = follower.dock_timer
			follower.repair_rate = damage / follower.dock_timer if follower.dock_timer > 0.0 else 0.0
			tv._logistics._consume_carrier_ammo_on_dock(follower)
		else:
			_steer_toward(follower, carrier.position, delta)
		return

	# Enemy follower whose leader is in RTB: head to parent carrier.
	if follower.team == 1 and leader.ai_state == "rtb" \
			and follower.parent_id != -1 and follower.parent_id in tv._units:
		var parent: TUnit = tv._units[follower.parent_id]
		if follower.position.distance_to(parent.position) < 40.0:
			var damage := 1.0 - follower.hull
			follower.docked      = true
			follower.dock_timer  = tv._dock_time(follower, damage)
			follower.dock_total  = follower.dock_timer
			follower.repair_rate = damage / follower.dock_timer if follower.dock_timer > 0.0 else 0.0
		else:
			_steer_toward(follower, parent.position, delta)
		return

	# Opportunistic engagement — each craft picks its own target every frame.
	# When a target is within range and arc, break formation to engage; when
	# nothing is in reach, fly the formation slot relative to the leader.
	var tgt: TUnit = tv._targeting._follower_pick_target(follower, leader)
	if tgt != null:
		_engage_target(follower, tgt, delta)
		return

	# Default: formation slot. Place follower at leader.position +
	# perp*sx - fwd*sy in leader-local space, exactly mirroring _svg_pt.
	var fwd  := Vector2(cos(leader.facing), sin(leader.facing))
	var perp := Vector2(-sin(leader.facing), cos(leader.facing))
	var foff: Vector2 = tv._formation_offset(follower.craft_idx)
	# Lost-contact tells: compress the wedge while leader.formation_compress_until
	# is in the future. Visual cue that the wing has lost sensor on its target.
	if leader.formation_compress_until > tv._mission_time:
		foff *= 0.55
	var dest := leader.position + perp * foff.x - fwd * foff.y
	_steer_toward(follower, dest, delta)


func _steer_toward(unit: TUnit, dest: Vector2, delta: float) -> void:
	# Stationary units (stations, idle escort targets) never move.
	if unit.speed <= 0.0 and unit.accel <= 0.0:
		return
	# Cruiser Siege Mode anchors the unit in place — bleed velocity but skip
	# both rotation and translation.
	if unit.siege_until > tv._mission_time:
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
	unit.facing = _rotate_toward(unit.facing, desired_heading, unit.turn_rate * delta)
	# Thrust along current facing — momentum lags the heading so the unit banks
	# through the turn instead of snapping.
	var thrust_dir := Vector2.RIGHT.rotated(unit.facing)
	var desired_vel := thrust_dir * unit.speed * unit.speed_mul
	unit.velocity = unit.velocity.move_toward(desired_vel, unit.accel * delta)
	unit.position += unit.velocity * delta


func _rotate_toward(current: float, target: float, max_step: float) -> float:
	var diff := wrapf(target - current, -PI, PI)
	if absf(diff) <= max_step:
		return target
	return current + signf(diff) * max_step


func _orbit_target(wing: TUnit, target: TUnit, radius: float, ang_speed: float, delta: float) -> void:
	var ang := (wing.position - target.position).angle()
	ang += delta * ang_speed
	var dest := target.position + Vector2(cos(ang), sin(ang)) * radius
	_steer_toward(wing, dest, delta)


func _engage_target(wing: TUnit, target: TUnit, delta: float) -> void:
	if wing.traits != null:   # HOOK on_engage
		wing.traits.on_engage(tv, wing, target)
	# Bomber-specific: torpedo bombing run on capital targets supersedes the
	# generic dispatch. _try_bombing_run returns true if it consumed the move
	# (APPROACH or EGRESS phase); false falls through (non-capital target,
	# torpedoes dry, or charge spent — bomber reverts to standard pursuit).
	if wing.unit_type == "BOMBER" and _try_bombing_run(wing, target, delta):
		return
	# Heavy Fighter passive Dive Strike. _try_hf_dive_strike returns true if it
	# consumed the move (commit dive, mid-dive run, or post-dive extend); false
	# falls through to standard pursuit (no dive charge, non-capital target,
	# inside trigger range, or extend already done).
	if wing.unit_type == "HEAVY_FIGHTER" and _try_hf_dive_strike(wing, target, delta):
		return
	# Cruiser passive Siege Mode — opportunistic auto-trigger before movement
	# dispatch. Doesn't consume the move (siege only changes state); standoff
	# kite profile still drives positioning.
	if wing.unit_type == "CRUISER":
		tv._abilities._try_passive_siege(wing)
	# Destroyer passive Long Lance Salvo — opportunistic auto-trigger on heavy
	# capital targets in arc + range with all 4 tubes off cooldown. Doesn't
	# consume the move; the kite profile drives positioning.
	if wing.unit_type == "DESTROYER":
		tv._abilities._try_passive_long_lance(wing, target)
	# Frigate passive Point-Defense Surge — saturation/swarm trigger; checks
	# global state (projectiles + visible enemies), not the engagement target.
	if wing.unit_type == "FRIGATE":
		tv._abilities._try_passive_pd_surge(wing)
	# Stealth Fighter passive Dagger Run — pop cloak inside the approach
	# window when committing to a capital target. The existing pursuit then
	# closes under cloak; the torpedo + missile fire when range allows.
	if wing.unit_type == "RECON":
		tv._abilities._try_stealth_dagger_cloak(wing, target)
	# Gunship passive Flak Cloud — saturation-driven; checks global state
	# (visible enemies + inbound missiles), not the engagement target. Trigger
	# fires whenever the swarm/missile gate trips, regardless of whether
	# pursuit or anchored screen drives positioning.
	if wing.unit_type == "GUNSHIP":
		tv._abilities._try_passive_flak_cloud(wing)
	# Per-airframe profile dispatch. Default is the legacy "fly through" pursuit
	# (small perpendicular bias so the target stays inside the narrow fore arc
	# for most of each pass). Strike-class airframes register kite profiles.
	var profile: Dictionary = Balance.ENGAGE_PROFILE.get(wing.unit_type, {})
	if wing.traits != null:   # HOOK engage_profile
		profile = wing.traits.engage_profile(tv, wing, target, profile)
	var kind: String = String(profile.get("kind", "pursuit"))
	match kind:
		"kite":
			_engage_kite(wing, target, profile, delta)
		_:
			_engage_pursuit(wing, target, delta)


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
func _try_bombing_run(wing: TUnit, target: TUnit, delta: float) -> bool:
	if not tv._is_capital(target):
		return false
	if wing.bomber_run_phase == 1:
		# EGRESS — bank away at the locked direction until duration expires.
		if tv._mission_time < wing.bomber_egress_until:
			var dest: Vector2 = wing.position + wing.bomber_egress_dir * 480.0
			_steer_toward(wing, dest, delta)
			return true
		# Egress done — back to APPROACH.
		wing.bomber_run_phase = 0
		wing.bomber_egress_until = -1.0
	# APPROACH — fly straight at the target.
	var to_target: Vector2 = target.position - wing.position
	var d: float = to_target.length()
	_steer_toward(wing, target.position, delta)
	# Commit gate: per-craft torpedo readiness, leader charge, AUTO-SALVO stance.
	var leader: TUnit = tv._wing_leader(wing.wing_idx, wing.team)
	if leader == null:
		return true
	if leader.salvo_charges <= 0:
		return true
	if not tv._abilities._stance_on(leader, "AUTO-SALVO"):
		return true
	if wing.torpedoes <= 0:
		return true
	var commit_r: float = _bomber_torpedo_range(wing) * Balance.BOMBER_COMMIT_RANGE_FRAC
	if d > commit_r:
		return true
	# Inside commit range — fire the wing-wide salvo and stamp every craft
	# into EGRESS. Salvo handler aborts cleanly if no craft can land any
	# torpedo (no charge spent).
	tv._abilities._try_fire_torpedo_salvo_for(leader)
	if leader.salvo_charges > 0:
		# Salvo aborted (no in-arc target); stay in APPROACH for next frame.
		return true
	var dir_unit: Vector2 = (to_target / d) if d > 0.5 else Vector2.RIGHT.rotated(wing.facing)
	# Bank 120° off the engagement vector; flight parity decides which side.
	var sign: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	var egress_dir: Vector2 = dir_unit.rotated(Balance.BOMBER_EGRESS_TURN * sign) * -1.0
	for c: TUnit in tv._wing_craft(wing.wing_idx, wing.team):
		c.bomber_run_phase    = 1
		c.bomber_egress_until = tv._mission_time + Balance.BOMBER_EGRESS_DURATION
		c.bomber_egress_dir   = egress_dir
	return true


# Max torpedo range across the bomber's loaded torpedo hardpoints. Falls back
# to 780 (stock Bomber torpedo range) if no torpedo hardpoint is present, so
# the commit gate stays sane for variant overlays that drop range below stock.
func _bomber_torpedo_range(wing: TUnit) -> float:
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
func _try_hf_dive_strike(wing: TUnit, target: TUnit, delta: float) -> bool:
	# EXTEND phase — suppress targeting and bank away.
	if tv._mission_time < wing.extend_until:
		var dest_e: Vector2 = wing.position + wing.extend_dir * 480.0
		_steer_toward(wing, dest_e, delta)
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
		wing.extend_until = tv._mission_time + Balance.HF_EXTEND_DURATION
		wing.hf_dive_armed = false
		var dest_x: Vector2 = wing.position + perp * 480.0
		_steer_toward(wing, dest_x, delta)
		return true
	# Mid-dive: straight run at the target.
	if wing.speed_mul > 1.0:
		_steer_toward(wing, target.position, delta)
		return true
	# APPROACH: try to commit a dive on capital targets at stand-off range.
	if not tv._is_capital(target):
		return false
	var leader: TUnit = tv._wing_leader(wing.wing_idx, wing.team)
	if leader == null or leader.dive_charges <= 0:
		return false
	var d: float = wing.position.distance_to(target.position)
	if d <= Balance.HF_DIVE_TRIGGER_RANGE:
		return false
	tv._abilities._try_fire_dive_boost_for(leader)
	if leader.dive_charges > 0:
		# Dive failed to commit (e.g. already boosted). Fall through.
		return false
	# Latch extend-armed on every craft so each one schedules its own climb-out
	# when ITS dive expires (per-craft, since followers may peel off the leader
	# in formation).
	for c: TUnit in tv._wing_craft(wing.wing_idx, wing.team):
		c.hf_dive_armed = true
	_steer_toward(wing, target.position, delta)
	return true


func _engage_pursuit(wing: TUnit, target: TUnit, delta: float) -> void:
	var dir := 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	_steer_toward(wing, _pursuit_aim_point(wing, target, dir), delta)


# Kite engagement: hold around `kite_range` from the target. If we're closer
# than `break_dist`, break perpendicular at full speed to extend back out
# before re-engaging. Outside `kite_range × 1.1`, close to range. Within the
# kite ring, drift parallel to the target so the fore arc stays on it.
func _engage_kite(wing: TUnit, target: TUnit, profile: Dictionary, delta: float) -> void:
	var kite_r: float   = float(profile.get("kite_range", 600.0))
	var break_r: float  = float(profile.get("break_dist", kite_r * 0.55))
	var to_target: Vector2 = target.position - wing.position
	var d: float = to_target.length()
	if d < 0.5:
		_engage_pursuit(wing, target, delta)
		return
	var dir: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	if d < break_r:
		# Too close — break perpendicular to extend out, no firing geometry.
		var perp: Vector2 = Vector2(-to_target.y, to_target.x) / d
		var dest: Vector2 = wing.position + perp * dir * 240.0 - (to_target / d) * 220.0
		_steer_toward(wing, dest, delta)
		return
	if d > kite_r * 1.1:
		# Too far — close on the lead aim point at full speed.
		var lead_t: float = clampf(d / 600.0, 0.0, 0.4)
		var aim: Vector2 = target.position + target.velocity * lead_t
		_steer_toward(wing, aim, delta)
		return
	# In the kite ring — orbit slowly so the fore arc stays on the target.
	var perp: Vector2 = Vector2(-to_target.y, to_target.x) / d
	var orbit_pt: Vector2 = target.position - (to_target / d) * kite_r + perp * dir * 40.0
	_steer_toward(wing, orbit_pt, delta)


# Compute a pursuit aim point: target's predicted position plus a perpendicular
# offset that grows as the attacker closes in, so the attacker arcs past
# instead of ramming. `side` is +1 / -1 — flights alternate so they don't stack.
func _pursuit_aim_point(attacker: TUnit, target: TUnit, side: float) -> Vector2:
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


func _best_cannon_range(unit: TUnit) -> float:
	var r := 0.0
	for w in unit.weapons:
		if w.get("kind", "") == "cannon":
			r = maxf(r, float(w.get("range", 0.0)))
	if r <= 0.0:
		return 120.0
	return r


# Sole-survivor predicate: true if `wing` is the only living craft of its
# wing_idx on its team. Enemy small-craft wings always launch as a flight of
# 5 (`craft_n := 5` in _new_enemy_wing), so the "launched with >= 3" gate
# from the plan is trivially satisfied — we just need a one-pass live count.
func _wing_is_last_survivor(wing: TUnit) -> bool:
	var live := 0
	for u: TUnit in tv._units.values():
		if u.team != wing.team or not u.is_wing or u.wing_idx != wing.wing_idx:
			continue
		if u.hull > 0.0 and not u.docked:
			live += 1
			if live > 1:
				return false
	return live == 1


# Counts opposing-team visible units currently engaging `wing` — i.e. their
# target_id (or strike_target_id) points at wing.id. Used by the RTB
# outnumbered gate. Cheap: walks _units once, no spatial query.
func _count_visible_attackers(wing: TUnit) -> int:
	var n := 0
	for u: TUnit in tv._units.values():
		if u.team == wing.team or u.hull <= 0.0 or u.docked:
			continue
		if u.target_id == wing.id or u.strike_target_id == wing.id:
			n += 1
	return n


# Direct combat entry points used by the replay and faction harnesses.
func _attack_pick_target(wing: TUnit) -> TUnit:
	return tv._targeting._attack_pick_target(wing)


func _in_arc(facing: float, from_pos: Vector2, target_pos: Vector2,
		arc_center: float, arc_half: float) -> bool:
	return tv._targeting._in_arc(facing, from_pos, target_pos, arc_center, arc_half)


func _hp_index(attacker: TUnit, w: Dictionary) -> int:
	return tv._weapons._hp_index(attacker, w)


func _apply_cannon_damage(attacker: TUnit, w: Dictionary, defender: TUnit) -> void:
	tv._damage._apply_cannon_damage(attacker, w, defender)


func _apply_damage(attacker: TUnit, defender: TUnit, dmg: float,
		kind: String = "cannon") -> void:
	tv._damage._apply_damage(attacker, defender, dmg, kind)


func _roll_damage(attacker: TUnit, w: Dictionary, defender: TUnit, roll_key: int) -> float:
	return tv._damage._roll_damage(attacker, w, defender, roll_key)


func _torpedo_hit_radius(tgt: TUnit) -> float:
	return tv._ordnance._torpedo_hit_radius(tgt)
