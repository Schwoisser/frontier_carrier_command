extends RefCounted

# TacticalCombat — extracted from TacticalView.gd (pure structural move).
# All sim state stays on the view; this helper reads and writes it through
# `tv`. Code is moved verbatim apart from the tv. / TV. prefixes, so RNG draw
# order, iteration order and float expression order are unchanged.

const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const Weapons = preload("res://scripts/data/Weapons.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")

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
	var trigger_r2 := TV.ENEMY_LAUNCH_TRIGGER_RANGE * TV.ENEMY_LAUNCH_TRIGGER_RANGE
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
		parent.launch_cooldown = TV.ENEMY_LAUNCH_INTERVAL
		return
	# Launch one ready wing — find a leader (craft_idx == 0) whose entire
	# flight is docked + rearmed, then launch the whole flight together.
	for u: TUnit in tv._units.values():
		if u.team == 1 and u.is_wing and u.craft_idx == 0 \
				and u.parent_id == parent.id \
				and u.docked and u.hull > 0.0 and u.dock_timer <= 0.0:
			_launch_enemy_wing(u)
			parent.launch_cooldown = TV.ENEMY_LAUNCH_INTERVAL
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
	parent.focus_broker_cd = TV.FOCUS_BROKER_INTERVAL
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
		if int(attackers[fid]) < TV.FOCUS_BROKER_MIN_ATTACKERS:
			continue
		var f: TUnit = tv._units[fid]
		if f.hull >= TV.FOCUS_BROKER_HULL_MAX:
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
		parent.focus_locked_until = tv._mission_time + TV.FOCUS_BROKER_LOCK
		# Visual tell — pulse-ring the new focus blip for one short frame so
		# the player can see the coordination decision land.
		var pick: TUnit = tv._units[best_id]
		pick.focus_pulse_until = tv._mission_time + TV.FOCUS_PULSE_DURATION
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
			c.turn_rate = c.turn_rate / TV.FIGHTER_SPLITS_TURN_MUL
		c.fighter_tail_timer = 0.0
		tv._reset_weapon_cooldowns(c)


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
		var nearest := tv._tc_move._nearest_in_range(
			parent.position, 0, TV.ENEMY_LAUNCH_TRIGGER_RANGE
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
		tv._try_passive_split_s(wing, delta)

	# RTB trigger — OR'd named gates. Reads as a checklist:
	#   RTB_HULL_LOW       hull at or below ENEMY_WING_RTB_HULL (legacy 0.30)
	#   RTB_DRY            every weapon counter spent (_wing_is_dry)
	#   RTB_LAST_OF_WING   sole survivor of a wing that launched >= 3 craft
	#   RTB_OUTNUMBERED    >= 3 visible enemy attackers AND hull < 0.55
	#   RTB_PARENT_RECALL  parent carrier hull < 0.40 (carrier panics)
	var dry := tv._wing_is_dry(wing)
	var rtb_hull_low      := wing.hull <= TV.ENEMY_WING_RTB_HULL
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
		var panic_centroid: Vector2 = _enemy_missile_centroid(wing.position, TV.PANIC_SCAN_RADIUS)
		if panic_centroid != Vector2.INF:
			wing.panic_until = tv._mission_time + TV.PANIC_DURATION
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
				wing.lost_contact_until = tv._mission_time + TV.LOST_CONTACT_TIMEOUT
				wing.formation_compress_until = tv._mission_time + TV.LOST_CONTACT_TIMEOUT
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
		var picked := _pick_enemy_wing_target(wing)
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
			focus_mul = TV.FOCUS_BROKER_WEIGHT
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
			tv._consume_carrier_ammo_on_dock(follower)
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
	var tgt: TUnit = _follower_pick_target(follower, leader)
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
		return tv._nearest_visible_enemy(follower.position, [], follower.team)
	return _pick_enemy_wing_target(follower)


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


# The target a wing on ATTACK engages, or null. Bombers prefer the heaviest
# visible capital — torpedoes are wasted on screen targets. Everyone else takes
# the nearest visible escort capital (NPC or a commander's capital wing, see
# _ATTACK_PREFER_TYPES), then the nearest visible enemy of any kind.
func _attack_pick_target(wing: TUnit) -> TUnit:
	var tgt: TUnit = null
	if wing.unit_type == "BOMBER":
		tgt = _bomber_pick_capital(wing.position, wing.team)
	if tgt == null:
		tgt = tv._nearest_visible_enemy(wing.position, TV._ATTACK_PREFER_TYPES, wing.team)
	if tgt == null:
		tgt = tv._nearest_visible_enemy(wing.position, [], wing.team)
	return tgt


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
		tv._try_passive_siege(wing)
	# Destroyer passive Long Lance Salvo — opportunistic auto-trigger on heavy
	# capital targets in arc + range with all 4 tubes off cooldown. Doesn't
	# consume the move; the kite profile drives positioning.
	if wing.unit_type == "DESTROYER":
		tv._try_passive_long_lance(wing, target)
	# Frigate passive Point-Defense Surge — saturation/swarm trigger; checks
	# global state (projectiles + visible enemies), not the engagement target.
	if wing.unit_type == "FRIGATE":
		tv._try_passive_pd_surge(wing)
	# Stealth Fighter passive Dagger Run — pop cloak inside the approach
	# window when committing to a capital target. The existing pursuit then
	# closes under cloak; the torpedo + missile fire when range allows.
	if wing.unit_type == "RECON":
		tv._try_stealth_dagger_cloak(wing, target)
	# Gunship passive Flak Cloud — saturation-driven; checks global state
	# (visible enemies + inbound missiles), not the engagement target. Trigger
	# fires whenever the swarm/missile gate trips, regardless of whether
	# pursuit or anchored screen drives positioning.
	if wing.unit_type == "GUNSHIP":
		tv._try_passive_flak_cloud(wing)
	# Per-airframe profile dispatch. Default is the legacy "fly through" pursuit
	# (small perpendicular bias so the target stays inside the narrow fore arc
	# for most of each pass). Strike-class airframes register kite profiles.
	var profile: Dictionary = TV.ENGAGE_PROFILE.get(wing.unit_type, {})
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
	if not tv._stance_on(leader, "AUTO-SALVO"):
		return true
	if wing.torpedoes <= 0:
		return true
	var commit_r: float = _bomber_torpedo_range(wing) * TV.BOMBER_COMMIT_RANGE_FRAC
	if d > commit_r:
		return true
	# Inside commit range — fire the wing-wide salvo and stamp every craft
	# into EGRESS. Salvo handler aborts cleanly if no craft can land any
	# torpedo (no charge spent).
	tv._try_fire_torpedo_salvo_for(leader)
	if leader.salvo_charges > 0:
		# Salvo aborted (no in-arc target); stay in APPROACH for next frame.
		return true
	var dir_unit: Vector2 = (to_target / d) if d > 0.5 else Vector2.RIGHT.rotated(wing.facing)
	# Bank 120° off the engagement vector; flight parity decides which side.
	var sign: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	var egress_dir: Vector2 = dir_unit.rotated(TV.BOMBER_EGRESS_TURN * sign) * -1.0
	for c: TUnit in tv._wing_craft(wing.wing_idx, wing.team):
		c.bomber_run_phase    = 1
		c.bomber_egress_until = tv._mission_time + TV.BOMBER_EGRESS_DURATION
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
		wing.extend_until = tv._mission_time + TV.HF_EXTEND_DURATION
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
	if d <= TV.HF_DIVE_TRIGGER_RANGE:
		return false
	tv._try_fire_dive_boost_for(leader)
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


func _update_weapons(delta: float) -> void:
	# Per-tick weapon pass: decrement cooldowns, then fire whatever is eligible.
	#
	# Shape matters here — this is the single most expensive phase in the sim
	# (~57% of a contested 168-hull tick before this was restructured). The old
	# version called _find_target_for_weapon per HARDPOINT, and each call walked
	# the spatial-hash buckets from scratch and re-applied the hull / dock / fog
	# / cloak filters to every candidate. A unit with 5 hardpoints therefore paid
	# 5 grid walks and 5x the candidate filtering per tick, for 5 answers drawn
	# from almost the same candidate set.
	#
	# Now the expensive, WEAPON-INDEPENDENT work happens once per attacker:
	# gather the opposing units within its longest effective weapon range,
	# filtered for hull / dock / fog / cloak, with distances precomputed. Each
	# hardpoint then only applies what is genuinely per-weapon — its own range,
	# its arc, and the torpedo capital-only rule — against that small list.
	for attacker: TUnit in tv._units.values():
		if attacker.hull <= 0.0 or attacker.docked:
			continue
		if attacker.weapons.is_empty():
			continue

		# With no live, undocked opposing unit in the sector the gather below
		# returns nothing (it bails on an empty grid, and the fog list is a
		# subset of the grid's members), so nothing can fire: tick cooldowns
		# only. The grid is not rebuilt inside this pass. Quiet sectors and the
		# hub skip every can_fire / range call this way.
		var opp_empty: bool = (tv._grid_t1 if attacker.team == 0 else tv._grid_t0).is_empty()

		# Pass 1 — tick cooldowns and work out whether anything can fire at all,
		# plus the widest effective reach on the unit (siege / broadside stretch
		# individual weapons, so this is computed per tick). Each ready
		# hardpoint's reach is kept in _wrng for pass 3: siege_until and
		# broadside_until are only written in the command / movement phases and
		# _mission_time does not move during this pass, so it cannot change.
		var ws: Array = attacker.weapons
		var nw: int = ws.size()
		if _wrng.size() < nw:
			_wrng.resize(nw)
		var any_ready := false
		var max_rng := 0.0
		for wi: int in nw:
			var w: Dictionary = ws[wi]
			_wrng[wi] = -1.0
			var cd: float = float(w["cd"])
			if cd > 0.0:
				cd = maxf(0.0, cd - delta)
				w["cd"] = cd
				if cd > 0.0:
					continue
			if opp_empty:
				continue
			if not _weapon_can_fire(attacker, w):
				continue
			any_ready = true
			var r: float = _effective_weapon_range(attacker, w)
			_wrng[wi] = r
			max_rng = maxf(max_rng, r)
		if not any_ready:
			continue

		# Pass 2 — one broad-phase gather for the whole unit.
		_gather_weapon_candidates(attacker, max_rng)
		if _wcand_n == 0:
			continue

		# Pass 3 — per-hardpoint narrow phase over the gathered set. can_fire
		# stays LIVE: an earlier hardpoint's shot this pass can drain the shared
		# ammo / missile / torpedo counter.
		for wi: int in nw:
			var w: Dictionary = ws[wi]
			if float(w["cd"]) > 0.0:
				continue
			if not _weapon_can_fire(attacker, w):
				continue
			var r: float = _wrng[wi]
			if r < 0.0:
				r = _effective_weapon_range(attacker, w)
			var tgt := _pick_target_from_candidates(attacker, w, r)
			if tgt == null:
				continue
			_fire_weapon(attacker, w, tgt)


# A weapon's reach this tick, including the two posture multipliers that stretch
# it. Shared by the broad-phase sizing and the narrow-phase range test so the
# two can never disagree about how far a hardpoint actually reaches.
func _effective_weapon_range(attacker: TUnit, w: Dictionary) -> float:
	var rng: float = float(w["range"])
	if attacker.siege_until > tv._mission_time:
		rng *= TV.CAP_SIEGE_RANGE_MUL
	if tv._tc_move._broadside_buff_active(attacker, w):
		rng *= TV.BROADSIDE_RANGE_MUL
	return rng


# ── Weapon broad-phase scratch buffers ──────────────────────────────────────
# Reused across every attacker every tick instead of allocating a fresh Array
# per unit (168 units x 30 ticks/s = 5k allocations/s otherwise). _wcand_n is
# the live length; entries past it are stale and must not be read.
var _wcand: Array[TUnit] = []
var _wcand_d2: PackedFloat32Array = PackedFloat32Array()
var _wcand_n: int = 0
# Pass-1 effective range per hardpoint index of the current attacker (-1 = not
# computed). Float64 so the reused value is the exact one pass 1 computed.
var _wrng: PackedFloat64Array = PackedFloat64Array()
# Shared default for read-only bucket lookups (grid.get(key, _NO_UNITS)): a
# miss no longer allocates a fresh Array. Never append to it.
var _NO_UNITS: Array = []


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


func _weapon_can_fire(unit: TUnit, w: Dictionary) -> bool:
	var ord_kind: String = String(w.get("ordnance", "none"))
	if unit.traits != null:   # HOOK shot_ordnance
		ord_kind = unit.traits.shot_ordnance(tv, unit, w, ord_kind)
	match ord_kind:
		"ammo":     return unit.ammo > 0
		"missile":  return unit.missiles > 0
		"torpedo":  return unit.torpedoes > 0
		"none":     return true
	return false


func _find_target_for_weapon(attacker: TUnit, w: Dictionary) -> TUnit:
	var rng: float   = float(w["range"])
	# Cruiser Siege Mode extends every weapon's effective reach.
	if attacker.siege_until > tv._mission_time:
		rng *= TV.CAP_SIEGE_RANGE_MUL
	# Player Carrier Auto-Broadside — beam cannons reach further while the
	# posture is active and a beam threat is locked.
	if tv._tc_move._broadside_buff_active(attacker, w):
		rng *= TV.BROADSIDE_RANGE_MUL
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


func _fire_weapon(attacker: TUnit, w: Dictionary, target: TUnit) -> void:
	# Frigate Point-Defense Surge: shorter cooldown for the duration of the
	# active window — applied at fire time so subsequent shots cycle faster.
	var cd_next: float = float(w["cd_max"])
	if attacker.surge_until > tv._mission_time:
		cd_next *= TV.CAP_SURGE_CD_MUL
	if attacker.siege_until > tv._mission_time:
		cd_next *= TV.CAP_SIEGE_CD_MUL
	# Player Carrier Auto-Broadside — beam cannons reload faster.
	if tv._tc_move._broadside_buff_active(attacker, w):
		cd_next *= TV.BROADSIDE_CD_MUL
	w["cd"] = cd_next
	# Cloak decloak-on-fire — firing any weapon while cloaked stamps a brief
	# decloak window. After CLOAK_DECLOAK_DURATION the unit re-cloaks (provided
	# cloak_until hasn't already expired). Only stamp if the unit was actually
	# cloaked at the moment of fire — don't expose a unit that wasn't hidden.
	# Applies to player Stealth Fighter (unit_type == "RECON") and to enemy
	# frigates with Phantom Veil active (unit_type == "frigate", team == 1).
	if attacker.cloak_until > tv._mission_time \
			and (attacker.unit_type == "RECON" \
				or (attacker.unit_type == "frigate" and attacker.team == 1)):
		attacker.cloak_decloak_until = tv._mission_time + TV.CLOAK_DECLOAK_DURATION
	# Drain ordnance counter (cannons declare "none" when uncapped, e.g. capitals)
	var ord_kind: String = String(w.get("ordnance", "none"))
	if attacker.traits != null:   # HOOK shot_ordnance
		ord_kind = attacker.traits.shot_ordnance(tv, attacker, w, ord_kind)
	match ord_kind:
		"ammo":    attacker.ammo = maxi(0, attacker.ammo - 1)
		"missile": attacker.missiles = maxi(0, attacker.missiles - 1)
		"torpedo": attacker.torpedoes = maxi(0, attacker.torpedoes - 1)
	# WINCHESTER trigger (player wings only — enemy wings handle dry/RTB in
	# _move_enemy_wing using ai_state, not WingOrder). Aggregated at the wing
	# level: only fires when every live craft of the wing is dry, then RECALL
	# is routed through the leader so followers fall back into formation.
	if attacker.is_wing and not attacker.ai_controlled \
			and tv._wing_all_dry(attacker.wing_idx, attacker.team):
		var lead: TUnit = tv._wing_leader(attacker.wing_idx, attacker.team)
		if lead != null and lead.order != TV.WingOrder.RECALL:
			tv._assign_order(lead, TV.WingOrder.RECALL)
			tv._notif("%s — WINCHESTER, RTB" % tv._hull_label(attacker), 3.0)
	# Branch on weapon kind
	var shot: String = String(w["kind"])
	if attacker.traits != null:   # HOOK shot_kind ("" = the faction resolved it)
		shot = attacker.traits.shot_kind(tv, attacker, w, target, shot)
	match shot:
		"cannon":
			_apply_cannon_damage(attacker, w, target)
		"missile":
			_spawn_projectile(attacker, w, target, "missile", Weapons.MISSILE_SPEED, Weapons.MISSILE_TTL)
		"torpedo":
			_spawn_projectile(attacker, w, target, "torpedo", Weapons.TORPEDO_SPEED, Weapons.TORPEDO_TTL)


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


# Returns the damage-bias multiplier appropriate to the target's class.
func _bias_for_target(w: Dictionary, target: TUnit) -> float:
	if _is_capital_target(target):
		return float(w.get("bias_capital", 1.0))
	# Wing-class (small craft) target
	if target.is_wing:
		return float(w.get("bias_fighter", 1.0))
	return 1.0


func _skill_mult(attacker: TUnit) -> float:
	var wd: WingData = tv._wing_data_for(attacker)
	if wd != null and wd.pilot and wd.pilot.is_available():
		return wd.pilot.skill_level / 3.0
	return 1.0


# Roll damage given attacker stats, weapon multipliers, and a defender.
# Defense is *not* a damage subtractor — it gates hit chance only (cannons miss
# more, missiles/torpedoes "dodge" at impact). Once a hit is registered, the
# damage rolled here lands in full.
func _roll_damage(attacker: TUnit, w: Dictionary, defender: TUnit, roll_key: int) -> float:
	var dmul: float = float(w.get("damage_mul", 1.0))
	# Cruiser Siege Mode boosts every damage roll while anchored.
	if attacker.siege_until > tv._mission_time:
		dmul *= TV.CAP_SIEGE_DAMAGE_MUL
	# Player Carrier Auto-Broadside — beam cannons hit harder while anchored.
	if tv._tc_move._broadside_buff_active(attacker, w):
		dmul *= TV.BROADSIDE_DAMAGE_MUL
	var bias: float = _bias_for_target(w, defender)
	# Deterministic roll (multiplayer Phase 1, Agent #3) — replaces global randf().
	# roll_key is built by the caller from already-synchronized state (tick + ids)
	# so every lockstep peer rolls the same value; preserves the variable-damage feel.
	var roll: float = SimRand.randf_key(roll_key)
	var att_roll: float = roll * attacker.attack_power * _skill_mult(attacker) * dmul * bias
	if attacker.traits != null:   # HOOK outgoing_damage
		return attacker.traits.outgoing_damage(tv, attacker, w, defender,
			att_roll * TV.DAMAGE_SCALE)
	return att_roll * TV.DAMAGE_SCALE


func _apply_cannon_damage(attacker: TUnit, w: Dictionary, defender: TUnit) -> void:
	var muzzle := _hardpoint_world(attacker, w)
	# Per-variant FX overlay — heavier mounts and role tints. Stock / unmapped
	# variants fall through to side-coloured 1.0 px tracers. The tracer stores
	# the shooter's team and variant; its colour is picked at draw time
	# (_tracer_color), never here in the sim.
	var variant_id: String = String(w.get("variant_id", ""))
	var fx: Dictionary = tv._variant_fx(variant_id)
	var slot_class: String = String(w.get("slot_class", ""))
	var base_w: float = float(TV._CANNON_BASE_WIDTH.get(slot_class, 1.0))
	var width: float = base_w * float(fx.get("width_mul", 1.0))
	# Per-shot accuracy roll. Cannons only — missiles/torpedoes do their own
	# proximity + evasion roll in _advance_projectiles. The defender's defense
	# stat (= evasion) subtracts from base hit chance scaled by EVASION_SCALE,
	# so small / agile targets are harder to hit and capitals are easy. VETERAN
	# pilot perk lifts the base. Floor + ceiling preserve residual randomness.
	var evasion: float = defender.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(tv, attacker, w, defender, evasion)
	var hit_chance: float = clampf(
		TV.CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * TV.EVASION_SCALE,
		TV.CANNON_HIT_MIN, TV.CANNON_HIT_MAX
	)
	# Deterministic per-shot rolls (multiplayer Phase 1, Agent #3). Key on already-
	# synchronized state: sim tick, attacker id, hardpoint index, defender id. The
	# hardpoint index disambiguates simultaneous shots from one attacker the same
	# tick; per-purpose salts keep hit / miss-jitter / crit on independent streams.
	# _hp_index matches the dict by IDENTITY. (Array.find compares Dictionaries
	# by content, so two identical twin mounts used to share one index and roll
	# identical hits and damage.)
	var hp_index: int = _hp_index(attacker, w)
	var base_key: int = SimRand.mix([tv._sim_tick, attacker.id, hp_index, defender.id])
	if not SimRand.chance(SimRand.mix([base_key, TV._SALT_CANNON_HIT]), hit_chance):
		# Miss — tracer flies past the target along the muzzle→target vector,
		# overshooting by CANNON_MISS_OVERSHOOT with a small lateral jitter so
		# the near-miss reads visually. No damage, no flash, no hit sound.
		var dir: Vector2 = defender.position - muzzle
		var dist: float = dir.length()
		var fwd: Vector2 = (dir / dist) if dist > 0.001 else Vector2.RIGHT
		var perp: Vector2 = Vector2(-fwd.y, fwd.x)
		var lateral: float = SimRand.randf_range_key(
			SimRand.mix([base_key, TV._SALT_CANNON_MISS]),
			-TV.CANNON_MISS_LATERAL, TV.CANNON_MISS_LATERAL)
		var miss_to: Vector2 = muzzle + fwd * (dist * TV.CANNON_MISS_OVERSHOOT) + perp * lateral
		tv._tracers.append({
			"from": muzzle, "to": miss_to,
			"ttl": Weapons.TRACER_LIFE, "life": Weapons.TRACER_LIFE,
			"team": attacker.team, "variant_id": variant_id, "width": width,
			"faction": attacker.faction,   # render look only
			# Render only (muzzle flash on the painted gun); never read by the sim.
			"src": attacker.id, "hp": tv._hp_local(attacker, muzzle),
		})
		return
	# Hit — roll damage, draw tracer to target, apply.
	var dmg := _roll_damage(attacker, w, defender, SimRand.mix([base_key, TV._SALT_CANNON_DMG]))
	# ACE_PILOT perk — flat crit chance on cannon hits.
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, TV._SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	tv._tracers.append({
		"from": muzzle, "to": defender.position,
		"ttl": Weapons.TRACER_LIFE, "life": Weapons.TRACER_LIFE,
		"team": attacker.team, "variant_id": variant_id, "width": width,
		"faction": attacker.faction,   # render look only
		# Render only (muzzle flash on the painted gun); never read by the sim.
		"src": attacker.id, "hp": tv._hp_local(attacker, muzzle),
	})
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg)


# `kind` is the weapon kind that landed the hit ("cannon" / "missile" /
# "torpedo") — read only by the incoming_damage faction hook.
func _apply_damage(attacker: TUnit, defender: TUnit, dmg: float,
		kind: String = "cannon") -> void:
	# HUNTER perk — +30% damage when the target is a capital ship.
	if attacker.perk_hunter and _is_capital_target(defender):
		dmg *= 1.30
	# VETERAN_CREW (capital captain perk) — first hit each mission deals 0.
	if defender.perk_veteran_crew and not defender.perk_veteran_crew_used:
		defender.perk_veteran_crew_used = true
		dmg = 0.0
	# Per-defender incoming damage scalar (e.g. fortified DEFEND station).
	dmg *= defender.hull_damage_mul
	# RELIEVE pre-arrival shield (Mechanism A): allied NPC capitals take reduced
	# damage until the carrier reaches the relief, so the wounded line (esp. the
	# 25%-hull critical ally) survives the short approach instead of evaporating
	# on the first frame. Lifts the instant relief is reached.
	if defender.is_npc_capital and not tv._relieve_relief_reached \
			and tv._mission and tv._mission.mission_type == MissionData.MissionType.RELIEVE:
		dmg *= TV.RELIEVE_PRE_ARRIVAL_DR
	if defender.traits != null:   # HOOK incoming_damage
		dmg = defender.traits.incoming_damage(tv, attacker, defender, dmg, kind)
	defender.hull -= dmg
	# Any hit counts as being under fire, also one a shield or VETERAN_CREW
	# absorbed in full: CARRIER_JUMP_FIRE_GRACE must not let a shielded carrier
	# jump out while it is being shot.
	defender.last_damaged_mission_time = tv._mission_time
	tv._flashes.append({"pos": defender.position, "ttl": 0.28})
	if defender.is_carrier and defender.team == 0:
		tv._carrier_hit_flash = maxf(tv._carrier_hit_flash, 0.45)
		SoundManager.combat_hit()
	# Enemy Frigate Phantom Veil — passive hull trigger. When a live enemy
	# frigate's hull first crosses below PHANTOM_VEIL_THRESHOLD, cloak it for
	# a survival reflex / re-engage window. Once per life — phantom_veil_used
	# latches forever after.
	if defender.team == 1 and defender.unit_type == "frigate" \
			and not defender.phantom_veil_used \
			and defender.hull > 0.0 and defender.hull < TV.PHANTOM_VEIL_THRESHOLD:
		_trigger_phantom_veil(defender)
	# STRIKE primary escape threshold — when the primary's hull first crosses
	# below STRIKE_ESCAPE_HULL, it breaks contact and sprints for the far edge.
	# Latched on strike_runner so it only triggers once per mission; the
	# WITHDRAWING posture sets strike_runner at spawn so this is a no-op for
	# that case (the WITHDRAW fail boundary in _check_mission handles a clean
	# escape from full hull). REPAIRING resets speed to its class default since
	# the posture had pinned it to 0.
	if defender.team == 1 and defender.is_primary_target \
			and not defender.strike_runner \
			and tv._mission and tv._mission.mission_type == MissionData.MissionType.STRIKE \
			and defender.hull > 0.0 and defender.hull < TV.STRIKE_ESCAPE_HULL:
		_trigger_strike_escape(defender)
	if defender.hull <= 0.0:
		defender.hull = 0.0
		attacker.kills += 1
		_spawn_explosion(defender)
		if attacker.traits != null:   # HOOK on_kill
			attacker.traits.on_kill(tv, attacker, defender)
		if defender.traits != null:   # HOOK on_death
			defender.traits.on_death(tv, defender, attacker)
		# INTERCEPT: count probes killed forward (deep half of the map) — gates
		# the tier-3 reinforcement bonus toward forward-deploying, not camping.
		if defender.team == 1 and tv._mission \
				and tv._mission.mission_type == MissionData.MissionType.INTERCEPT \
				and defender.position.x > TV.WORLD_W * 0.5:
			tv._intercept_forward_kills += 1
		if defender.team == 1 and TV._ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			var k: String = TV._ENEMY_TYPE_TO_CLASS[defender.unit_type]
			tv._enemy_killed_by_class[k] = int(tv._enemy_killed_by_class[k]) + 1
			# Stream the same one-class delta to the current sector (Part 4).
			tv._pending_war_kills[k] = int(tv._pending_war_kills.get(k, 0)) + 1
		elif defender.is_npc_capital and TV._ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			# Same lowercase keys (frigate / destroyer / cruiser / carrier)
			# regardless of team — sector friendly_fleet uses the same schema.
			var k: String = TV._ENEMY_TYPE_TO_CLASS[defender.unit_type]
			tv._friendly_killed_by_class[k] = int(tv._friendly_killed_by_class[k]) + 1
			# Stream the same one-class delta to the current sector (Part 4).
			tv._pending_war_losses[k] = int(tv._pending_war_losses.get(k, 0)) + 1
		# Carrier-class enemy down: any wings still in its hangar burn with it.
		if defender.team == 1 and TV.ENEMY_HANGAR_COMPOSITION.has(defender.unit_type):
			for child: TUnit in tv._units.values():
				if child.team == 1 and child.is_wing \
						and child.parent_id == defender.id and child.docked \
						and child.hull > 0.0:
					child.hull = 0.0
					_spawn_explosion(child)
					if child.traits != null:   # HOOK on_death
						child.traits.on_death(tv, child, attacker)
		print("[Tactical] %s destroyed (team %d, primary=%s)" % [
			defender.unit_type, defender.team,
			str(defender.is_primary_target)
		])


# Enemy Frigate Phantom Veil — passive once-per-life cloak triggered when the
# frigate's hull crosses PHANTOM_VEIL_THRESHOLD downward. Reuses cloak_until /
# speed_mul so the existing visibility / target-acquisition / homing-lock-drop
# / drawing hooks all light up automatically — see _update_visibility,
# _pick_enemy_wing_target, _find_target_for_weapon, _advance_projectiles, and
# _draw_unit. Speed boost expiry is folded into the existing dive-expiry guard
# at the top of _process (any unit whose speed_mul > 1.0 with a cloak_until in
# the past has its speed_mul cleared).
func _trigger_phantom_veil(u: TUnit) -> void:
	u.phantom_veil_used   = true
	u.cloak_until         = tv._mission_time + TV.PHANTOM_VEIL_DURATION
	u.cloak_decloak_until = 0.0
	u.speed_mul           = TV.PHANTOM_VEIL_SPEED_MUL
	# Re-use dive_until as the speed_mul reset deadline. The top-of-_process
	# guard clears speed_mul whenever _mission_time catches up to dive_until,
	# so this cleanly expires the boost when the cloak does.
	u.dive_until          = u.cloak_until
	tv._notif("PHANTOM VEIL — FRIGATE CLOAKED", 2.0)
	SoundManager.wave_alarm()


# STRIKE primary breakaway — triggered by _apply_damage when the primary's
# hull first crosses below STRIKE_ESCAPE_HULL. Latches strike_runner so the
# AI override in _move_enemy steers the primary at strike_jump_out instead of
# engaging. Restores a non-zero base speed (the REPAIRING posture had pinned
# it to 0) by re-reading ENEMY_STATS, then stamps the WITHDRAW speed buff.
func _trigger_strike_escape(u: TUnit) -> void:
	u.strike_runner = true
	u.strike_crippled = true
	# Re-seed speed from ENEMY_STATS so a previously-anchored REPAIRING primary
	# can move again. Posture-set fields like strike_jump_out are already
	# initialised at spawn.
	var stats: Array = tv._npc_stats(u.unit_type, u.faction, "cruiser")
	u.speed = float(stats[0])
	u.speed_mul = TV.STRIKE_WITHDRAW_SPEED_MUL
	# Ensure the runner exit point sits dead ahead on the far edge regardless
	# of how far the primary has drifted from spawn. y-clamp keeps it inside
	# the world so steering is sane.
	u.strike_jump_out = Vector2(TV.WORLD_W - TV.STRIKE_JUMP_OUT_X,
		clampf(u.position.y, 285.0, TV.WORLD_H - 285.0))
	tv._notif("PRIMARY BREAKING CONTACT — INTERCEPT", 2.5)
	SoundManager.wave_alarm()


# Returns the new projectile so a caller can tag it (see _spawn_bolt).
func _spawn_projectile(attacker: TUnit, w: Dictionary, target: TUnit,
		kind: String, speed: float, ttl: float) -> Dictionary:
	var muzzle := _hardpoint_world(attacker, w)
	# Lead aim — solve intercept time so torpedoes (and missiles' initial vector)
	# point at where the target will be, not where it is now. In-flight homing
	# corrects from there.
	var lead_pt := _lead_intercept(muzzle, speed, target.position, target.velocity)
	var aim := lead_pt - muzzle
	if aim.length_squared() < 0.001:
		aim = Vector2(cos(attacker.facing), sin(attacker.facing))
	var vel: Vector2 = aim.normalized() * speed
	# Per-projectile homing turn rate. Missiles use MISSILE_TURN (with DEAD_EYE
	# bake-in); torpedoes use TORPEDO_TURN scaled by the variant's torpedo_turn_mul.
	var turn_rate: float = 0.0
	if kind == "missile":
		turn_rate = Weapons.MISSILE_TURN
		if attacker.perk_dead_eye:
			turn_rate *= 1.5
	elif kind == "torpedo":
		turn_rate = Weapons.TORPEDO_TURN * float(w.get("torpedo_turn_mul", 1.0))
	# Deterministic per-projectile id — keys the impact damage / evasion rolls so
	# they stay reproducible across lockstep peers (see _SALT_PROJ_* / _proj_next_id).
	var pid: int = tv._proj_next_id
	tv._proj_next_id += 1
	var proj: Dictionary = {
		"kind": kind,
		"pid": pid,
		"pos": muzzle,
		"vel": vel,
		"speed": speed,
		"target_id": target.id,
		"attacker_id": attacker.id,
		"team": attacker.team,
		"ttl": ttl, "life": ttl,
		"damage_mul": float(w.get("damage_mul", 1.0)),
		"bias_capital": float(w.get("bias_capital", 1.0)),
		"bias_fighter": float(w.get("bias_fighter", 1.0)),
		"homing_turn": turn_rate,
		"variant_id": String(w.get("variant_id", "")),
		# Render look only (which sprite / muzzle flash) — the sim never reads
		# it and compute_state_hash does not fold it.
		"faction": attacker.faction,
		"hp": tv._hp_local(attacker, muzzle),
	}
	tv._projectiles.append(proj)
	return proj


# Index of hardpoint `w` in attacker.weapons, matched by reference (is_same),
# or -1 when `w` is not one of the unit's own hardpoint dicts. Every caller
# passes the dict it got by iterating attacker.weapons, and hardpoints are
# mutated in place, never re-inserted, so the index is stable for the unit's
# lifetime. Not Array.find: that compares Dictionaries by CONTENT and returns
# the first content-equal twin.
func _hp_index(attacker: TUnit, w: Dictionary) -> int:
	var ws: Array = attacker.weapons
	for i: int in ws.size():
		if is_same(ws[i], w):
			return i
	return -1


# Fire `w` as a bolt: an unguided travelling shot (projectile kind "bolt") that
# a faction's shot_kind hook can use in place of the instant cannon hit. Aimed
# at where the target will be if it holds its course. Damage and hit chance
# are rolled here, at the muzzle, exactly as a cannon shot computes them; the
# hit itself is decided when the bolt arrives (_bolt_step). A bolt is not a
# missile or a torpedo: point defence, interceptors, homing and the inbound-
# ordnance scans never see it.
func _spawn_bolt(attacker: TUnit, w: Dictionary, target: TUnit, speed: float) -> Dictionary:
	var hp_index: int = _hp_index(attacker, w)
	var base_key: int = SimRand.mix([tv._sim_tick, attacker.id, hp_index, target.id])
	var dmg: float = _roll_damage(attacker, w, target,
		SimRand.mix([base_key, TV._SALT_CANNON_DMG]))
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, TV._SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	var evasion: float = target.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(tv, attacker, w, target, evasion)
	var muzzle := _hardpoint_world(attacker, w)
	var lead := _lead_intercept(muzzle, speed, target.position, target.velocity)
	var ttl: float = muzzle.distance_to(lead) / speed * TV.BOLT_OVERFLY + TV.SIM_DT * 2.0
	var p: Dictionary = _spawn_projectile(attacker, w, target, "bolt", speed, ttl)
	p["dmg"] = dmg
	p["hit_chance"] = clampf(
		TV.CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * TV.EVASION_SCALE,
		TV.CANNON_HIT_MIN, TV.CANNON_HIT_MAX)
	return p


# One sim step of a bolt that flew from `from` to `to`. Returns true when the
# bolt is spent: its path crossed its target, and it either hit or the target
# jinked it (the cannon hit roll, made on arrival). A bolt whose target is no
# longer where it was aimed flies on until its ttl runs out; it never hits
# anything but its target.
func _bolt_step(p: Dictionary, from: Vector2, to: Vector2) -> bool:
	var tid: int = int(p["target_id"])
	if not (tid in tv._units):
		return false
	var tgt: TUnit = tv._units[tid]
	if tgt.hull <= 0.0 or tgt.docked:
		return false
	var hit_r: float = _torpedo_hit_radius(tgt)
	var near: Vector2 = Geometry2D.get_closest_point_to_segment(tgt.position, from, to)
	if near.distance_squared_to(tgt.position) > hit_r * hit_r:
		return false
	var hit_key: int = SimRand.mix([tv._sim_tick, int(p["pid"]), tgt.id, TV._SALT_PROJ_EVADE])
	if not SimRand.chance(hit_key, float(p["hit_chance"])):
		return true
	var dmg: float = float(p["dmg"])
	if dmg > 0.001:
		var attacker: TUnit = tv._units.get(int(p["attacker_id"]))
		if attacker == null:
			# The shooter died while the bolt was in flight: a stand-in takes
			# the kill credit. The damage was rolled at the muzzle.
			attacker = TUnit.new()
			attacker.team = int(p["team"])
		_apply_damage(attacker, tgt, dmg)
	return true


# Closed-form intercept: where to aim a constant-speed projectile so it reaches
# a target moving at constant velocity. Returns the predicted impact point, or
# the target's current position if no real positive intercept exists (e.g. the
# target is faster than the projectile and running away).
func _lead_intercept(start: Vector2, proj_speed: float,
		t_pos: Vector2, t_vel: Vector2) -> Vector2:
	var to_t := t_pos - start
	var a := t_vel.length_squared() - proj_speed * proj_speed
	var b := 2.0 * to_t.dot(t_vel)
	var c := to_t.length_squared()
	var t_intercept := -1.0
	if absf(a) < 0.0001:
		if absf(b) > 0.0001:
			t_intercept = -c / b
	else:
		var disc := b * b - 4.0 * a * c
		if disc >= 0.0:
			var sq := sqrt(disc)
			var t1 := (-b - sq) / (2.0 * a)
			var t2 := (-b + sq) / (2.0 * a)
			if t1 > 0.0 and (t2 <= 0.0 or t1 < t2):
				t_intercept = t1
			elif t2 > 0.0:
				t_intercept = t2
	if t_intercept <= 0.0:
		return t_pos
	return t_pos + t_vel * t_intercept


func _advance_projectiles(delta: float) -> void:
	if tv._projectiles.is_empty():
		return
	# Player Carrier PD curtain — every active bubble rolls a per-tick
	# intercept against any enemy missile/torpedo inside its radius. Resolved
	# before homing/impact so an intercepted projectile costs no more cycles.
	# Every carrier with a live bubble protects its own hull (Agent #5) — in
	# multiplayer each player has their own one-per-match charge. Single-player
	# collapses to the one carrier, unchanged.
	var pd_carriers: Array = []
	for pdc: TUnit in tv._units.values():
		if pdc.is_carrier and pdc.hull > 0.0 and pdc.pd_bubble_until > tv._mission_time:
			pd_carriers.append(pdc)
	# Reverse-iterate so `remove_at(i)` doesn't disturb the indices of
	# unprocessed projectiles. Avoids the per-frame `var alive = []` + N
	# appends + reassignment that the previous pass paid every frame
	# (hundreds of in-flight rounds → measurable allocation churn).
	var i: int = tv._projectiles.size() - 1
	while i >= 0:
		var p: Dictionary = tv._projectiles[i]
		p["ttl"] = float(p["ttl"]) - delta
		if p["ttl"] <= 0.0:
			tv._projectiles.remove_at(i)
			i -= 1
			continue
		# PD intercept roll. A bubble only engages ordnance fired by the OTHER
		# side (Agent #5 — in PvP "enemy" is relative to the carrier being
		# protected, not a hard-coded team 1). Carriers are walked in id order so
		# overlapping bubbles resolve identically on every client.
		var pd_killed := false
		if not pd_carriers.is_empty():
			var pkind := String(p.get("kind", ""))
			if pkind == "missile" or pkind == "torpedo":
				var ppos: Vector2 = p["pos"]
				var pteam_p: int = int(p.get("team", 0))
				for pdc: TUnit in pd_carriers:
					if pdc.team == pteam_p:
						continue
					if ppos.distance_squared_to(pdc.position) \
							> TV.PD_BUBBLE_RADIUS * TV.PD_BUBBLE_RADIUS:
						continue
					# Deterministic per-tick intercept roll (Agent #3). Key on the
					# sim tick + projectile id so the compounding per-tick rolls stay
					# reproducible across lockstep peers.
					var pd_key: int = SimRand.mix([
						tv._sim_tick, int(p.get("pid", 0)), pdc.id, TV._SALT_PD_INTERCEPT])
					var pd_pct: float = TV.PD_BUBBLE_INTERCEPT_PCT
					if pdc.traits != null:   # HOOK pd_intercept_chance
						pd_pct = pdc.traits.pd_intercept_chance(tv, pdc, p, pd_pct)
					if SimRand.chance(pd_key, pd_pct):
						pd_killed = true
						break
		if pd_killed:
			tv._projectiles.remove_at(i)
			i -= 1
			continue
		var pos: Vector2 = p["pos"]
		var vel: Vector2 = p["vel"]
		var speed: float = float(p["speed"])
		# Missiles and torpedoes both home toward a live target (torpedoes
		# turn slowly — TORPEDO_TURN × variant mul). Cloaked Stealth Fighters
		# break the lock; the projectile flies straight from then on.
		var p_kind := String(p["kind"])
		var turn_rate: float = float(p.get("homing_turn", 0.0))
		if turn_rate > 0.0 and (p_kind == "missile" or p_kind == "torpedo"):
			var tid: int = int(p["target_id"])
			if tid in tv._units:
				var t: TUnit = tv._units[tid]
				if t.hull > 0.0 and not t.docked and not tv._missile_lock_broken(t):
					# Lead-correcting homing — chase the predicted impact point,
					# not the current position, so the curve stays tight and
					# wide shots converge instead of trailing.
					var aim_pt := _lead_intercept(pos, speed, t.position, t.velocity)
					var desired := (aim_pt - pos).normalized() * speed
					var cur_a := vel.angle()
					var des_a := desired.angle()
					var d_a := wrapf(des_a - cur_a, -PI, PI)
					var max_step: float = turn_rate * delta
					var step: float = clampf(d_a, -max_step, max_step)
					vel = vel.rotated(step)
		pos += vel * delta
		p["pos"] = pos
		p["vel"] = vel
		if p_kind == "bolt":
			# Unguided bolt: its own swept arrival test and hit roll.
			if _bolt_step(p, pos - vel * delta, pos):
				tv._projectiles.remove_at(i)
			i -= 1
			continue
		# Impact check
		var tid2: int = int(p["target_id"])
		if tid2 in tv._units:
			var tgt: TUnit = tv._units[tid2]
			var hit_r: float
			if String(p["kind"]) == "missile":
				hit_r = Weapons.MISSILE_HIT_R
			else:
				# Torpedoes' effective hit radius scales with the target's
				# physical size — capitals are easy targets, small craft aren't.
				hit_r = _torpedo_hit_radius(tgt)
			if tgt.hull > 0.0 and not tgt.docked and not tv._missile_lock_broken(tgt) \
					and pos.distance_to(tgt.position) <= hit_r:
				# Evasion roll — defense subtracts from the impact chance.
				# Small / agile craft (high defense) often jink the warhead;
				# capitals (low defense) almost never dodge. Failed roll
				# consumes the projectile harmlessly. Deterministic (Agent #3):
				# keyed on the sim tick + projectile id + target id.
				var evade_key: int = SimRand.mix([
					tv._sim_tick, int(p.get("pid", 0)), tgt.id, TV._SALT_PROJ_EVADE])
				if SimRand.chance(evade_key, tgt.defense * TV.EVASION_SCALE):
					tv._projectiles.remove_at(i)
					i -= 1
					continue
				# Impact-tier explosion — fires on landing regardless of damage
				# (VETERAN_CREW absorb still spawns the burst; the *impact*
				# happened, the *damage* didn't). Missiles get a compact pop;
				# torpedoes get a punchier burst with light debris.
				_spawn_impact_explosion(pos, String(p["kind"]))
				_apply_projectile_impact(p, tgt)
				tv._projectiles.remove_at(i)
				i -= 1
				continue
		i -= 1

	# Rebuild the inbound projectile bucket caches. PD/Surge/Flak/Split-S
	# saturation scans now query the 3×3 ring around their position instead of
	# walking the full _projectiles list per call. Both team buckets built in
	# one pass — enemy reactive passives (Split-S on enemy fighters) scan the
	# friendly bucket symmetrically.
	tv._enemy_proj_bucket.clear()
	tv._friendly_proj_bucket.clear()
	for proj: Dictionary in tv._projectiles:
		var pteam: int = int(proj.get("team", -1))
		if pteam != 0 and pteam != 1:
			continue
		var k: String = String(proj.get("kind", ""))
		if k != "missile" and k != "torpedo":
			continue
		var pp: Vector2 = proj["pos"]
		var key := Vector2i(
			floori(pp.x / float(TV._GRID_BUCKET)),
			floori(pp.y / float(TV._GRID_BUCKET))
		)
		var bucket: Dictionary = tv._enemy_proj_bucket if pteam == 1 else tv._friendly_proj_bucket
		var arr: Array = bucket.get(key, [])
		arr.append(proj)
		bucket[key] = arr


# Walk the bucket ring around `from` for inbound enemy missiles+torpedoes.
# Returns an Array of projectile dicts to scan. `radius` sets the ring size in
# world pixels — the caller still does the precise per-projectile distance check.
func _enemy_projectiles_near(from: Vector2, radius: float) -> Array:
	return _projectiles_near_bucket(tv._enemy_proj_bucket, from, radius)


# Symmetric helper: returns inbound projectiles targeting the observer team
# (opposite-team missiles/torpedoes). Use this in reactive triggers that may
# run on either team — e.g. Split-S on enemy fighters.
func _inbound_projectiles_near(observer_team: int, from: Vector2, radius: float) -> Array:
	var bucket: Dictionary = tv._enemy_proj_bucket if observer_team == 0 else tv._friendly_proj_bucket
	return _projectiles_near_bucket(bucket, from, radius)


func _projectiles_near_bucket(bucket: Dictionary, from: Vector2, radius: float) -> Array:
	var out: Array = []
	if bucket.is_empty():
		return out
	var ring := int(ceil(radius / float(TV._GRID_BUCKET))) + 1
	var cx := floori(from.x / float(TV._GRID_BUCKET))
	var cy := floori(from.y / float(TV._GRID_BUCKET))
	for dy in range(-ring, ring + 1):
		for dx in range(-ring, ring + 1):
			var arr: Array = bucket.get(Vector2i(cx + dx, cy + dy), [])
			for p: Dictionary in arr:
				out.append(p)
	return out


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


# Returns the average position of inbound missile/torpedo projectiles
# (opposite team to wing) inside `radius` of `from`, but only if at least
# PANIC_MISSILE_THRESHOLD are present. Returns Vector2.INF as the "no
# qualifying centroid" sentinel — caller checks `!= Vector2.INF`.
func _enemy_missile_centroid(from: Vector2, radius: float) -> Vector2:
	# Friendly fighters scan the enemy bucket; enemy fighters scan the
	# friendly bucket. Callers of this helper are wing-AI so they pass
	# wing.position; we infer the observer team from the calling context by
	# checking both buckets and biasing to whichever has the closer cluster.
	# Simpler path: this helper is only called by enemy fighters today, so
	# walk the friendly bucket directly.
	var hits: Array = _projectiles_near_bucket(tv._friendly_proj_bucket, from, radius)
	if hits.size() < TV.PANIC_MISSILE_THRESHOLD:
		return Vector2.INF
	var sum := Vector2.ZERO
	var n := 0
	var r2 := radius * radius
	for p: Dictionary in hits:
		var pp: Vector2 = p["pos"]
		if pp.distance_squared_to(from) > r2:
			continue
		sum += pp
		n += 1
	if n < TV.PANIC_MISSILE_THRESHOLD:
		return Vector2.INF
	return sum / float(n)


func _torpedo_hit_radius(tgt: TUnit) -> float:
	# Bigger ships → bigger effective hit area. Tuned so torpedoes feel
	# reliable vs the capitals they're meant for, while small craft can
	# still dodge them.
	if tgt.is_carrier or tgt.unit_type == "carrier":
		return 48.0
	if tgt.is_station:
		return 42.0
	match tgt.unit_type:
		"support_carrier":        return 38.0
		"cruiser",   "CRUISER":   return 40.0
		"destroyer", "DESTROYER": return 32.0
		"frigate",   "FRIGATE":   return 26.0
	if tgt.is_escort_target:
		return 30.0
	# Wings / small craft — torpedoes shouldn't reliably hit these.
	return 14.0


func _apply_projectile_impact(p: Dictionary, defender: TUnit) -> void:
	# Deterministic damage-roll key (Agent #3) — projectile id + target id keyed
	# on the impact tick, so the impact damage matches across lockstep peers.
	var dmg_key: int = SimRand.mix([
		tv._sim_tick, int(p.get("pid", 0)), defender.id, TV._SALT_PROJ_DMG])
	var attacker_id: int = int(p["attacker_id"])
	if not (attacker_id in tv._units):
		# Attacker died mid-flight — still resolve, but skill_mult will be 1.0
		var fake := TUnit.new()
		fake.attack_power = 1.0
		fake.team = int(p["team"])
		_apply_damage(fake, defender, _roll_damage_synthetic(p, defender, dmg_key),
			String(p["kind"]))
		return
	var attacker: TUnit = tv._units[attacker_id]
	# Synthesize a weapon dict for the bias/dmul lookup
	var fake_w := {
		"damage_mul": float(p["damage_mul"]),
		"bias_capital": float(p["bias_capital"]),
		"bias_fighter": float(p["bias_fighter"]),
		"kind": String(p["kind"]),
	}
	var dmg := _roll_damage(attacker, fake_w, defender, dmg_key)
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg, String(p["kind"]))


func _roll_damage_synthetic(p: Dictionary, defender: TUnit, roll_key: int) -> float:
	# Fallback when the attacker no longer exists. Use stored multipliers
	# against a baseline 1.0 attack_power so something still gets applied.
	var dmul: float = float(p["damage_mul"])
	var bias: float = 1.0
	var capital_target := defender.is_carrier or defender.is_station \
		or defender.unit_type in [
			"carrier", "support_carrier", "cruiser", "destroyer", "frigate"
		]
	if capital_target:
		bias = float(p["bias_capital"])
	elif defender.is_wing:
		bias = float(p["bias_fighter"])
	# Deterministic roll (Agent #3) — same projectile-keyed stream as the live path.
	var att_roll: float = SimRand.randf_key(roll_key) * 1.0 * dmul * bias
	return att_roll * TV.DAMAGE_SCALE


# World-space hardpoint position for tracer/projectile spawn.
func _hardpoint_world(unit: TUnit, w: Dictionary) -> Vector2:
	var fwd  := Vector2(cos(unit.facing), sin(unit.facing))
	var perp := Vector2(-sin(unit.facing), cos(unit.facing))
	var hx: float = float(w.get("hp_x", 0.0))
	var hy: float = float(w.get("hp_y", 0.0))
	return tv._svg_pt(unit.position, fwd, perp, hx, hy)


# Impact-tier explosion for missile/torpedo hits. Smaller and shorter than the
# unit-death tiers; no debris on missile, light debris on torpedo. `kind` is
# "missile" or "torpedo".
func _spawn_impact_explosion(pos: Vector2, kind: String) -> void:
	var life: float
	var scale: float
	var debris: Array = []
	if kind == "torpedo":
		life = 0.50
		scale = 1.10
		# Light debris — 3 short arcs. Smaller spread than a capital kill.
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for i in 3:
			var a: float = rng.randf() * TAU
			var d: float = scale * (16.0 + rng.randf() * 6.0)
			debris.append(Vector2(cos(a), sin(a)) * d)
	else:
		life = 0.30
		scale = 0.85
	tv._explosions.append({
		"pos": pos,
		"ttl": life,
		"life": life,
		"scale": scale,
		"capital": false,
		"debris": debris,
		"kind": kind,    # "missile" / "torpedo" routes to impact-tier rendering
		"rot": fposmod(pos.x * 0.013 + pos.y * 0.029, TAU),   # sprite spin
	})


func _spawn_explosion(unit: TUnit) -> void:
	# Geometry mirrors SVG §6 F4/F5 — radii are baked into _draw_world(); the
	# `scale` factor converts SVG units → in-game pixels (≈2×, as elsewhere).
	var capital := unit.is_carrier or unit.unit_type == "carrier" \
		or unit.unit_type == "support_carrier" \
		or unit.unit_type == "cruiser" or unit.unit_type == "destroyer"
	# Lives long enough for the explosion sprite frames to play out (render
	# only — nothing in the sim waits on _explosions).
	var life: float = 1.30 if capital else 0.70
	var scale: float = 1.7 if capital else 1.5
	var debris: Array = []
	if capital:
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for i in 6:
			var a: float = rng.randf() * TAU
			# SVG F5 debris sit between r≈30–40 (outside outermost ring); scale
			# matches ring radii so debris drift past the ACC@0.25 ring tip.
			var d: float = scale * (32.0 + rng.randf() * 10.0)
			debris.append(Vector2(cos(a), sin(a)) * d)
	tv._explosions.append({
		"pos": unit.position,
		"ttl": life,
		"life": life,
		"scale": scale,
		"capital": capital,
		"debris": debris,
		"kind": "death",
		# Sprite flipbook: on-screen size from the hull's draw length, and a
		# fixed spin so neighbouring kills don't look stamped.
		"size": ShipVisuals.drawn_length(
			"CARRIER" if unit.is_carrier else unit.unit_type,
			int(GameManager.carrier_class)) * (1.35 if capital else 2.0),
		"rot": fposmod(float(unit.id) * 1.37, TAU),
	})


func _jump_in(pos: Vector2) -> void:
	# F8 spec ≈ 6 frames at 60 fps → 0.10 s; runs until decayed by _process.
	tv._jump_flashes.append({"pos": pos, "ttl": 0.10, "life": 0.10})
