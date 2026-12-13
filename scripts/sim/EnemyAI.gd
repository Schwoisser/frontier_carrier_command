class_name EnemyAI
extends RefCounted

# ---------------------------------------------------------------------------
# EnemyAI — the enemy / NPC movement and targeting brain (RefactorPlan
# Phase 4, step 14).
#
#     const EnemyAI = preload("res://scripts/sim/EnemyAI.gd")
#
# Eighteen functions, in four groups:
#
#   * CAPITALS — `capital_ai_step` (the ai_state machine), `move_npc_capital`,
#     `nearest_in_range`.
#   * SINGLE HULLS — `move_enemy`, the per-unit steering override for
#     primaries, runners, transports and ambushers.
#   * CARRIER HANGARS — `tick_enemy_hangar`, `launch_enemy_wing`,
#     `launch_enemy_alpha_strike`, and the focus broker `tick_enemy_focus`.
#   * ENEMY WINGS — `move_enemy_wing`, `pick_enemy_wing_target`, `visible_to`,
#     `target_score`, `bomber_target_weight`, `bomber_pick_capital`,
#     `enemy_wing_rtb`, `enemy_wing_loiter`, `move_follower`,
#     `follower_pick_target`.
#
# WHY THIS STEP CAME LAST. The state seam was always cheap — five members —
# but the CALL seam is 35 functions wide, and that is the whole reason the
# plan sequenced this after steps 6-12. Those 35 are no longer a tangle of
# TacticalView internals: `_update_weapons` and `_apply_damage` are
# CombatResolution's, `_carrier_standoff_drift` is CarrierAuto's,
# `_try_passive_split_s` is WingCombat's, `_svg_pt` is BlipVisuals'. They are
# reached through the view's forwarders, so this module does not preload its
# siblings; the view stays the one hub.
# NOT yet moved, despite sitting next to that list: `_move_wing` is still a
# 194-line TacticalView method (the PLAYER wing steering loop), called from
# `move_follower`. It is the player-side mirror of `move_enemy_wing` and a
# candidate for WingCombat later; do not assume it has moved.
#
# Moved out of TacticalView BYTE-FOR-BYTE — the only edits are the mechanical
# ones listed under TRANSFORMS. No behaviour change is intended, and the
# golden determinism fixture (tests/fixtures/determinism_golden.json) is the
# gate that says so.
#
# NOT PURE — every one of the eighteen takes the TacticalView as `view`
# (untyped, the pattern FactionBase.gd:69-71 documents). Not one qualified as
# a leaf, which is itself the measurement: this cluster is steering, and
# steering reads the world.
#
#   state      _units, _sim_tick, _mission_time, _visible_enemy_ids,
#              _visible_friendly_ids
#   consts     read off the view (`view.FOCUS_BROKER_*`, `view.PANIC_*`,
#              `view.ENEMY_LAUNCH_*`, `view._SALT_ENEMY_LAUNCH`, …) rather
#              than duplicated here — no const moved.
#
# FOUR DIRECT `_visible_*_ids` READS, carried over verbatim. CLAUDE.md
# § Multiplayer says side-indexed sim data is read through `_vis_set_for`,
# and seven sites in this file do. The four that do not:
#   * `visible_to` IS a correct side selector — it branches on `wing.team` and
#     returns the matching set. It is a hand-rolled duplicate of
#     `_vis_set_for`, not a side-0 hard-code; collapsing the two is a cleanup,
#     not a fix.
#   * `move_follower`'s read is guarded by `follower.team == 1` on the same
#     condition, so it is correct for the side it runs on.
#   * `move_enemy_wing`'s two reads are NOT guarded. They are correct only
#     while every caller passes a team-1 wing, which both callers
#     (`move_enemy`, `move_follower`) do today — so this is a latent
#     assumption, not a live bug, and PvP enemy wings would expose it.
# All four are reproduced byte-for-byte: an extraction that also changes
# behaviour cannot be proven inert. Routing `move_enemy_wing` through
# `view._vis_set_for(wing.team)` is a separate, testable change.
#
# TacticalView keeps a one-line forwarder for every moved name. All eighteen
# stay reachable as `view._name`, which is what
# tests/unit/TestEnemyAI.gd:_test_function_surface asserts by name — that
# suite (244 assertions, landed in baa9742 specifically to gate this step)
# drives every entry point through the view.
#
# TRANSFORMS applied to the moved bodies, and nothing else:
#   1. `func _name(` → `static func name(view, `.
#   2. calls between moved functions lose the underscore and gain `view` as
#      the first argument, QUALIFIED as `EnemyAI.name(...)` — see the
#      `rotate_toward` incident in docs/conventions.md § Reflection on
#      scripts. `visible_to` and `target_score` are the names here most
#      likely to collide with a future Godot global.
#   3. every other `_identifier` → `view._identifier`, including the
#      `_UPPER_CASE` const `_SALT_ENEMY_LAUNCH`.
#   4. every TacticalView const → `view.CONST`, and `WingOrder.` →
#      `view.WingOrder.`.
#   5. `queue_redraw()` → `view.queue_redraw()` (one site, in
#      `tick_enemy_focus`) — it is the view's Node2D method, not the module's.
# Top-level `var` / `const` declarations that sit between two moved functions
# were NOT moved — they stay on the view and are read as `view.X`. Comment
# text was left untouched, so inverting rules 1-4 reproduces the original
# bytes exactly — that was verified mechanically, and the diff between the
# raw transform and this file is exactly rule 5 plus TEN `:=` annotations,
# each spelled with the callee's own declared return type:
#   closest / tgt         TUnit   (_nearest_team_unit)
#   dry                   bool    (_wing_is_dry)
#   rtb_last_of_wing      bool    (_wing_is_last_survivor)
#   trigger_r2            float   (ENEMY_LAUNCH_TRIGGER_RANGE squared)
#   rtb_hull_low, rtb_outnumbered, parent_alive, rtb_parent_recall,
#   should_rtb            bool    (comparisons / boolean algebra)
# `:=` cannot infer through an untyped receiver — the same cause as
# CarrierAuto's `trigger_r2` and CombatResolution's `muzzle`. Two further
# `var tgt: TUnit =` sites in `capital_ai_step` and `move_follower` were
# ALREADY annotated in TacticalView and are untouched.
#
# DETERMINISM — three hazards, all load-bearing:
#   * `tick_enemy_focus` brokers a shared target lock across the whole enemy
#     side on an interval. It walks `_units` in insertion order and the lock
#     it writes is read by every wing later in the same tick, so both the walk
#     order and the broker's position in the tick are observable.
#   * `launch_enemy_wing` keys its roll off `_SALT_ENEMY_LAUNCH` and
#     `_sim_tick`, never off a launch counter — a peer that skipped a launch
#     must still roll the same next one.
#   * `pick_enemy_wing_target` scores candidates and breaks ties on `_units`
#     order with a strict `<`. Both are part of the contract.
# ---------------------------------------------------------------------------

const TUnit = preload("res://scripts/sim/TUnit.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")



static func capital_ai_step(view, unit: TUnit, delta: float, enemy_team: int) -> void:
	if unit.speed < 1.0:
		var idle_tgt := EnemyAI.nearest_in_range(view, unit.position, enemy_team, unit.attack_range * 2.0)
		if idle_tgt:
			var desired := (idle_tgt.position - unit.position).angle()
			unit.facing = view._rotate_toward(unit.facing, desired, unit.turn_rate * delta)
		return

	# Fleet Carrier — Standoff Drift. Orient fore toward the hull-weighted
	# centroid of player units inside CARRIER_DRIFT_TRIGGER_RANGE, then drift
	# directly away from it. Falls back to the standard state machine when
	# nothing is close enough to threaten arc geometry.
	if unit.unit_type == "carrier" and enemy_team == 0:
		if view._carrier_standoff_drift(unit, delta):
			return

	match unit.ai_state:
		"probe":
			# INTERCEPT-only: head for the waypoint stamped on `destination`,
			# ignore the player unless one wanders into detect_range. If a
			# friendly is detected, flip aggressive so the probe defends itself
			# (and keeps engaging if it survives — won't fall back to "probe").
			# Reaching the waypoint counts as an escape and despawns the unit.
			view._steer_toward(unit, unit.destination, delta)
			if unit.position.distance_to(unit.destination) < view.INTERCEPT_ESCAPE_DIST:
				view._intercept_frigate_escape(unit)
				return
			var seen := EnemyAI.nearest_in_range(view, unit.position, enemy_team, unit.detect_range)
			if seen:
				view._make_aggressive(unit)
				unit.target_id = seen.id
				unit.ai_state = "pursue"

		"patrol":
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 3000.0), TAU)
			var dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			view._steer_toward(unit, dest, delta)
			var tgt := EnemyAI.nearest_in_range(view, unit.position, enemy_team, unit.detect_range)
			if tgt:
				unit.ai_state = "pursue"
				unit.target_id = tgt.id

		"ambush":
			# SWEEP nebula ambush — destroyer hides in a gas cloud and orbits
			# its anchor (patrol_center is the nebula's centre). Detect range
			# is already halved by NEBULA_SENSOR_MULT for any in-cloud check
			# in _update_visibility, so the ambusher only acquires once a
			# friendly closes inside that compressed bubble. Once acquired,
			# flips to the standard aggressive state machine.
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 4000.0), TAU)
			var lurk_dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			view._steer_toward(unit, lurk_dest, delta)
			# Acquire at a felt range (floor ≥ SWEEP_AMBUSH_ACQUIRE), not knife
			# distance, so the spring reads on the 8x map and survives large
			# per-frame steps under time-acceleration.
			var acq := maxf(unit.detect_range, view.SWEEP_AMBUSH_ACQUIRE)
			var seen := EnemyAI.nearest_in_range(view, unit.position, enemy_team, acq)
			if seen:
				# Spring the whole nest at once: wake every co-nebula ambusher so
				# the trap reads as one dramatic beat, not a staggered trickle.
				view._wake_co_nebula_ambushers(unit, seen.id)

		"hunt":
			# Repath every SEARCH_REPATH_INTERVAL toward the nearest opposing
			# unit. Waypoint is committed between repaths so a fast wing can't
			# outrun a constantly-recomputed search vector.
			if unit.search_repath_timer <= 0.0:
				var closest: TUnit = view._nearest_team_unit(unit.position, enemy_team)
				unit.search_waypoint = closest.position if closest else view._scan_nodes_centroid()
				unit.search_repath_timer = view.SEARCH_REPATH_INTERVAL
			unit.search_repath_timer -= delta
			view._steer_toward(unit, unit.search_waypoint, delta)
			var seen := EnemyAI.nearest_in_range(view, unit.position, enemy_team, unit.detect_range)
			if seen:
				unit.ai_state = "pursue"
				unit.target_id = seen.id

		"advance":
			# Close the distance toward the nearest opposing unit, no range
			# cap. Flips to pursue once a target enters detect range.
			var seen := EnemyAI.nearest_in_range(view, unit.position, enemy_team, unit.detect_range)
			if seen:
				unit.ai_state = "pursue"
				unit.target_id = seen.id
			else:
				var tgt: TUnit = view._nearest_team_unit(unit.position, enemy_team)
				if tgt:
					view._steer_toward(unit, tgt.position, delta)

		"pursue":
			var tgt: TUnit = view._units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				var nxt := EnemyAI.nearest_in_range(view, unit.position, enemy_team, unit.detect_range)
				if nxt == null:
					unit.ai_state = "advance" if unit.is_aggressive else "patrol"
					unit.target_id = -1
				else:
					unit.target_id = nxt.id
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist <= unit.attack_range * 0.85:
				unit.ai_state = "attack"
			elif dist > unit.detect_range * 1.6:
				unit.ai_state = "advance" if unit.is_aggressive else "patrol"
				unit.target_id = -1
			else:
				view._steer_toward(unit, tgt.position, delta)

		"attack":
			var tgt: TUnit = view._units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				var nxt := EnemyAI.nearest_in_range(view, unit.position, enemy_team, unit.detect_range)
				if nxt == null:
					unit.ai_state = "advance" if unit.is_aggressive else "patrol"
					unit.target_id = -1
				else:
					unit.target_id = nxt.id
					unit.ai_state = "pursue"
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist > unit.attack_range * 1.15:
				unit.ai_state = "pursue"
			else:
				var side := 1.0 if (unit.id % 2 == 0) else -1.0
				view._steer_toward(unit, view._pursuit_aim_point(unit, tgt, side), delta)


static func nearest_in_range(view, from: Vector2, team: int, max_dist: float) -> TUnit:
	return view._nearest_friendly_in_range(from, max_dist) if team == 0 \
			else view._nearest_enemy_to_pos(from, max_dist)


static func move_npc_capital(view, unit: TUnit, delta: float) -> void:
	EnemyAI.capital_ai_step(view, unit, delta, 1)


static func move_enemy(view, unit: TUnit, delta: float) -> void:
	# Carrier-class enemies tick their launch cadence regardless of speed.
	if view.ENEMY_HANGAR_COMPOSITION.has(unit.unit_type):
		EnemyAI.tick_enemy_hangar(view, unit, delta)
		# Focus broker — one pick per carrier, refreshed at FOCUS_BROKER_INTERVAL
		# cadence with FOCUS_BROKER_LOCK hysteresis. Airborne wings of this
		# carrier soft-bias their target score toward parent.focus_target_id.
		EnemyAI.tick_enemy_focus(view, unit, delta)

	# Enemy small-craft branch off to a separate AI — they're launched from a
	# parent carrier, target friendlies, and RTB to refit when low. Wings fly
	# as flights: leader runs the state machine, followers fly formation.
	if unit.is_wing:
		if unit.craft_idx > 0:
			EnemyAI.move_follower(view, unit, delta)
		else:
			EnemyAI.move_enemy_wing(view, unit, delta)
		return

	# LOGISTIC_STRIKE convoy — enemy transports run on a fixed waypoint toward
	# their jump-out destination. They never engage; the danger is them
	# *escaping*, not fighting back.
	if unit.unit_type == "transport":
		view._steer_toward(unit, unit.destination, delta)
		if unit.position.distance_to(unit.destination) < 80.0:
			view._logistic_transport_escape(unit)
		return

	# STRIKE primary running for the jump-out — overrides _capital_ai_step.
	# Triggered by either the WITHDRAWING posture (set at spawn) or the
	# escape-threshold breakaway (hull < STRIKE_ESCAPE_HULL, latched in
	# _apply_damage). Either way, the primary stops engaging and steers
	# straight for strike_jump_out.
	if unit.is_primary_target and unit.strike_runner:
		view._steer_toward(unit, unit.strike_jump_out, delta)
		return

	EnemyAI.capital_ai_step(view, unit, delta, 0)


static func tick_enemy_hangar(view, parent: TUnit, delta: float) -> void:
	if parent.hull <= 0.0:
		return
	parent.launch_cooldown = maxf(0.0, parent.launch_cooldown - delta)
	if parent.launch_cooldown > 0.0:
		return
	# Trigger: any live, undocked friendly within range.
	var trigger_r2: float = view.ENEMY_LAUNCH_TRIGGER_RANGE * view.ENEMY_LAUNCH_TRIGGER_RANGE
	var any_close := false
	for u: TUnit in view._units.values():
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
		EnemyAI.launch_enemy_alpha_strike(view, parent)
		parent.first_wave_fired = true
		parent.launch_cooldown = view.ENEMY_LAUNCH_INTERVAL
		return
	# Launch one ready wing — find a leader (craft_idx == 0) whose entire
	# flight is docked + rearmed, then launch the whole flight together.
	for u: TUnit in view._units.values():
		if u.team == 1 and u.is_wing and u.craft_idx == 0 \
				and u.parent_id == parent.id \
				and u.docked and u.hull > 0.0 and u.dock_timer <= 0.0:
			EnemyAI.launch_enemy_wing(view, u)
			parent.launch_cooldown = view.ENEMY_LAUNCH_INTERVAL
			return


static func tick_enemy_focus(view, parent: TUnit, delta: float) -> void:
	if parent.hull <= 0.0:
		return
	parent.focus_broker_cd = maxf(0.0, parent.focus_broker_cd - delta)
	# Drop a stale lock if the target died or vanished — lets the next refresh
	# pick fresh meat rather than re-evaluating against a corpse.
	if parent.focus_target_id != -1:
		if not (parent.focus_target_id in view._units):
			parent.focus_target_id = -1
			parent.focus_locked_until = -1.0
		else:
			var ft: TUnit = view._units[parent.focus_target_id]
			if ft.team != 0 or ft.hull <= 0.0 or ft.docked:
				parent.focus_target_id = -1
				parent.focus_locked_until = -1.0
	if parent.focus_broker_cd > 0.0:
		return
	parent.focus_broker_cd = view.FOCUS_BROKER_INTERVAL
	# Hysteresis — don't flip the pick while the lock window is open.
	if view._mission_time < parent.focus_locked_until and parent.focus_target_id != -1:
		return
	# Walk this carrier's airborne wings and tally attacker counts per target.
	# Only count wings that are alive, undocked, and engaging team-0 visible
	# units — the broker should only consider targets that enemies can actually
	# pile on.
	var attackers: Dictionary = {}   # friendly id → int count
	for u: TUnit in view._units.values():
		if not (u.team == 1 and u.is_wing and not u.docked and u.hull > 0.0):
			continue
		if u.parent_id != parent.id:
			continue
		if u.target_id == -1 or not (u.target_id in view._units):
			continue
		var t: TUnit = view._units[u.target_id]
		if t.team != 0 or t.hull <= 0.0 or t.docked:
			continue
		attackers[t.id] = int(attackers.get(t.id, 0)) + 1
	# Score candidates: must satisfy attacker threshold AND hull cap. Tie-break
	# lowest hull (finish-the-wreck preference).
	var best_id: int = -1
	var best_hull: float = INF
	for fid in attackers:
		if int(attackers[fid]) < view.FOCUS_BROKER_MIN_ATTACKERS:
			continue
		var f: TUnit = view._units[fid]
		if f.hull >= view.FOCUS_BROKER_HULL_MAX:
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
		parent.focus_locked_until = view._mission_time + view.FOCUS_BROKER_LOCK
		# Visual tell — pulse-ring the new focus blip for one short frame so
		# the player can see the coordination decision land.
		var pick: TUnit = view._units[best_id]
		pick.focus_pulse_until = view._mission_time + view.FOCUS_PULSE_DURATION
		view.queue_redraw()


static func launch_enemy_wing(view, wing: TUnit) -> void:
	if not (wing.parent_id in view._units):
		return
	var parent: TUnit = view._units[wing.parent_id]
	if parent.hull <= 0.0:
		return
	# Multi-craft enemy wings: launch every live, docked craft of the wing as
	# a flight. Followers spawn at formation-slot offsets so the wing exits the
	# hangar in formation.
	var craft: Array = []
	for u: TUnit in view._units.values():
		if u.team == 1 and u.is_wing and u.wing_idx == wing.wing_idx \
				and u.hull > 0.0 and u.docked:
			craft.append(u)
	craft.sort_custom(func(a: TUnit, b: TUnit) -> bool: return a.craft_idx < b.craft_idx)
	var fwd := Vector2(cos(parent.facing), sin(parent.facing))
	var perp := Vector2(-fwd.y, fwd.x)
	for c: TUnit in craft:
		c.docked = false
		var foff: Vector2 = view._formation_offset(c.craft_idx)
		# Deterministic launch scatter (Agent #7) — was a bare randf_range pair,
		# which desynced every enemy hangar launch on tick one.
		var elk: int = SimRand.mix([view._SALT_ENEMY_LAUNCH, view._sim_tick, c.id])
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
			c.turn_rate = c.turn_rate / view.FIGHTER_SPLITS_TURN_MUL
		c.fighter_tail_timer = 0.0
		view._reset_weapon_cooldowns(c)


static func launch_enemy_alpha_strike(view, parent: TUnit) -> void:
	# Resolve the strike anchor — prefer the player carrier; fall back to the
	# nearest team-0 unit that tripped the trigger if the carrier is gone.
	# Prefer the NEAREST hostile carrier (Agent #5) — in multiplayer there are
	# several, and hard-coding the local one would make every client's AI commit
	# to a different target. Single-player has exactly one, unchanged.
	var anchor_id := -1
	var anchor_d2 := INF
	for pc: TUnit in view._units.values():
		if not pc.is_carrier or pc.ai_controlled or pc.hull <= 0.0:
			continue
		if pc.team == parent.team:
			continue
		var d2 := parent.position.distance_squared_to(pc.position)
		if d2 < anchor_d2:
			anchor_d2 = d2
			anchor_id = pc.id
	if anchor_id == -1:
		var nearest := EnemyAI.nearest_in_range(view, 
			parent.position, 0, view.ENEMY_LAUNCH_TRIGGER_RANGE
		)
		if nearest:
			anchor_id = nearest.id
	# Walk every ready leader of this hangar and launch in one frame. Stamp
	# strike_target_id on bomber/HF leaders only — fighters stay flexible.
	for u: TUnit in view._units.values():
		if u.team != 1 or not u.is_wing or u.craft_idx != 0:
			continue
		if u.parent_id != parent.id or not u.docked:
			continue
		if u.hull <= 0.0 or u.dock_timer > 0.0:
			continue
		EnemyAI.launch_enemy_wing(view, u)
		if anchor_id != -1 and (u.unit_type == "BOMBER" or u.unit_type == "HEAVY_FIGHTER"):
			# Override the launched flight's target acquisition so the strike
			# commits even if the anchor sits outside detect_range. Stamping
			# both strike_target_id (record) and target_id (live engagement)
			# on every craft skips the standard `_pick_enemy_wing_target` gate.
			for c: TUnit in view._units.values():
				if c.team == 1 and c.is_wing and c.wing_idx == u.wing_idx:
					c.strike_target_id = anchor_id
					c.target_id = anchor_id


static func move_enemy_wing(view, wing: TUnit, delta: float) -> void:
	if wing.docked:
		return

	# Reactive passives mirror the player side. The trigger helpers are now
	# team-symmetric (read `_visible_to(wing)` and the symmetric projectile
	# bucket) and gate on airframe + charges, so enemy fighters reflex Split-S
	# under missile fire or sustained tail-chase exactly like the player.
	# Charges are granted in `_apply_enemy_wing_perks` on the supply-tier ladder.
	if wing.unit_type == "FIGHTER":
		view._try_passive_split_s(wing, delta)

	# RTB trigger — OR'd named gates. Reads as a checklist:
	#   RTB_HULL_LOW       hull at or below ENEMY_WING_RTB_HULL (legacy 0.30)
	#   RTB_DRY            every weapon counter spent (_wing_is_dry)
	#   RTB_LAST_OF_WING   sole survivor of a wing that launched >= 3 craft
	#   RTB_OUTNUMBERED    >= 3 visible enemy attackers AND hull < 0.55
	#   RTB_PARENT_RECALL  parent carrier hull < 0.40 (carrier panics)
	var dry: bool = view._wing_is_dry(wing)
	var rtb_hull_low: bool = wing.hull <= view.ENEMY_WING_RTB_HULL
	var rtb_dry           := dry
	var rtb_last_of_wing: bool = view._wing_is_last_survivor(wing)
	var rtb_outnumbered: bool = wing.hull < 0.55 and view._count_visible_attackers(wing) >= 3
	var parent_alive: bool = wing.parent_id != -1 and wing.parent_id in view._units \
			and (view._units[wing.parent_id] as TUnit).hull > 0.0
	var rtb_parent_recall: bool = parent_alive \
			and (view._units[wing.parent_id] as TUnit).hull < 0.40
	var should_rtb: bool = rtb_hull_low or rtb_dry or rtb_last_of_wing \
			or rtb_outnumbered or rtb_parent_recall
	if should_rtb and parent_alive and wing.ai_state != "rtb":
		wing.ai_state = "rtb"
		# Earned kill-confirm chip: the player whittled an enemy wing down to
		# one craft. Once per wing (parent.lost_contact_chip_seen reuse would
		# collide — separate latch on the wing leader).
		if rtb_last_of_wing and not wing.wing_broken_chip_seen:
			wing.wing_broken_chip_seen = true
			view._notif("Enemy wing broken", 2.0)
	# Panic Break — short-lived reflex when missile saturation pushes a fighter
	# below half hull AND no Split-S charge is available. Separate from RTB:
	# wing keeps target, doesn't dock, just breaks away from the projectile
	# centroid for PANIC_DURATION s. Explicit exit by timer.
	if wing.unit_type == "FIGHTER" and wing.panic_until < view._mission_time \
			and wing.splits_charges <= 0 and wing.hull < 0.5:
		# _enemy_missile_centroid returns Vector2.INF when fewer than
		# PANIC_MISSILE_THRESHOLD inbound missiles are inside the scan ring.
		var panic_centroid: Vector2 = view._enemy_missile_centroid(wing.position, view.PANIC_SCAN_RADIUS)
		if panic_centroid != Vector2.INF:
			wing.panic_until = view._mission_time + view.PANIC_DURATION
			var away := wing.position - panic_centroid
			if away.length_squared() > 0.01:
				wing.panic_away_dir = away.normalized()
			else:
				wing.panic_away_dir = Vector2.RIGHT.rotated(wing.facing + PI)

	# Drop any dead / docked target reference.
	if wing.target_id in view._units:
		var t: TUnit = view._units[wing.target_id]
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
		if view._visible_friendly_ids.has(wing.target_id):
			# Reacquired — drop any pending lost-contact window.
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0
		else:
			if wing.lost_contact_until < 0.0:
				wing.lost_contact_until = view._mission_time + view.LOST_CONTACT_TIMEOUT
				wing.formation_compress_until = view._mission_time + view.LOST_CONTACT_TIMEOUT
				# Fire the chip once per parent wave so a 5-wing strike package
				# generates a single notification, not five.
				if wing.parent_id in view._units:
					var parent: TUnit = view._units[wing.parent_id]
					if not parent.lost_contact_chip_seen:
						parent.lost_contact_chip_seen = true
						view._notif("Enemy strike lost contact", 2.0)
			elif view._mission_time >= wing.lost_contact_until:
				wing.target_id        = -1
				wing.strike_target_id = -1
				wing.lost_contact_until = -1.0
				wing.formation_compress_until = -1.0

	# Refresh / acquire target while not RTBing.
	if wing.ai_state != "rtb" and wing.target_id == -1:
		var picked := EnemyAI.pick_enemy_wing_target(view, wing)
		if picked:
			wing.target_id = picked.id
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0

	if wing.ai_state == "rtb":
		EnemyAI.enemy_wing_rtb(view, wing, delta)
		return

	# Panic Break override — steer along the cached away-vector for the rest of
	# the panic window. Skips both engage and loiter so the break is uninterrupted;
	# weapon AI in _update_weapons still gets to fire in arc on the original
	# target during the break. Explicit exit by timer (panic_until expiry).
	if wing.panic_until > view._mission_time and wing.panic_away_dir != Vector2.ZERO:
		var dest := wing.position + wing.panic_away_dir * 400.0
		view._steer_toward(wing, dest, delta)
		return

	if wing.target_id in view._units:
		view._engage_target(wing, view._units[wing.target_id], delta)
		return

	# No target — loiter near parent (or current position if feral).
	EnemyAI.enemy_wing_loiter(view, wing, delta)


static func pick_enemy_wing_target(view, wing: TUnit) -> TUnit:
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
	for u: TUnit in view._vis_units_for(wing.team):
		var d2 := wp.distance_squared_to(u.position)
		if d2 > dr2:
			continue
		if not (u.is_wing or u.is_carrier or u.is_npc_capital or u.is_station):
			continue
		# Cloak skip is redundant with the visibility set (cloaked units are
		# excluded from it), but kept defensively.
		if u.cloak_until > view._mission_time and u.cloak_decloak_until <= view._mission_time:
			continue
		var score := EnemyAI.target_score(view, wing, u, d2)
		if score < best_score:
			best_score = score
			best = u
	return best


static func visible_to(view, wing: TUnit) -> Dictionary:
	if wing.team == 0:
		return view._visible_enemy_ids
	return view._visible_friendly_ids


static func target_score(view, wing: TUnit, candidate: TUnit, base_d2: float) -> float:
	var capital: bool = candidate.is_carrier or candidate.is_npc_capital or candidate.is_station
	# Focus broker — soft preference applied across every airframe arm. The
	# parent carrier's _tick_enemy_focus stamps focus_target_id on the most-
	# shot-at wounded friendly; matching candidates get the FOCUS_BROKER_WEIGHT
	# (< 1.0) multiplier. Stays compatible with the Fighter Wingman Cover
	# weight (×0.225) so fighters can still peel to cover a wingmate.
	var focus_mul: float = 1.0
	if wing.team == 1 and wing.parent_id in view._units:
		var parent: TUnit = view._units[wing.parent_id]
		if parent.focus_target_id == candidate.id and candidate.id != -1:
			focus_mul = view.FOCUS_BROKER_WEIGHT
	match wing.unit_type:
		"BOMBER":
			# Bombers prefer heaviest capital first (hangar > line > screen),
			# then small craft last. _bomber_target_weight encodes the ladder.
			# Clamp the weight floor at 0.40 — the raw 0.20 carrier weight pulled
			# bombers across the 19,800-px map for a distant carrier even when a
			# closer cruiser was on offer. Flooring carrier/support_carrier/cruiser
			# to the same 0.40 makes distance the tiebreaker among heavy capitals;
			# destroyer (0.55), frigate (0.85), small craft (1.0) keep their gap.
			return base_d2 * maxf(EnemyAI.bomber_target_weight(view, candidate), 0.40) * focus_mul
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
				if ctid in view._units:
					var ct: TUnit = view._units[ctid]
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


static func bomber_target_weight(view, target: TUnit) -> float:
	if target.is_carrier:
		if target.unit_type == "carrier":
			return 0.20
		return 0.25                                  # support_carrier
	match target.unit_type:
		"cruiser",   "CRUISER":   return 0.35
		"destroyer", "DESTROYER": return 0.55
		"frigate",   "FRIGATE":   return 0.85
		_: return 1.0


static func bomber_pick_capital(view, from: Vector2, team: int = 0) -> TUnit:
	var best: TUnit = null
	var best_score := INF
	# Pre-resolved, hull/dock-filtered array for this side (see _vis_units_for)
	# instead of re-resolving every visible id to a unit on each call.
	for u: TUnit in view._vis_units_for(team):
		if not view._is_capital(u):
			continue
		var w: float = EnemyAI.bomber_target_weight(view, u)
		if w >= 1.0:
			continue                                  # not a capital tier
		var d2: float = from.distance_squared_to(u.position)
		var s: float = d2 * w
		if s < best_score:
			best_score = s
			best = u
	return best


static func enemy_wing_rtb(view, wing: TUnit, delta: float) -> void:
	if wing.parent_id == -1 or not (wing.parent_id in view._units):
		# Parent gone — go feral, fight on with whatever ordnance remains.
		wing.parent_id = -1
		wing.ai_state = "patrol"
		return
	var parent: TUnit = view._units[wing.parent_id]
	if parent.hull <= 0.0:
		wing.parent_id = -1
		wing.ai_state = "patrol"
		return
	if wing.position.distance_to(parent.position) < 40.0:
		var damage := 1.0 - wing.hull
		wing.docked      = true
		wing.dock_timer  = view._dock_time(wing, damage)
		wing.dock_total  = wing.dock_timer
		wing.repair_rate = damage / wing.dock_timer if wing.dock_timer > 0.0 else 0.0
	else:
		view._steer_toward(wing, parent.position, delta)


static func enemy_wing_loiter(view, wing: TUnit, delta: float) -> void:
	var center: Vector2 = wing.position
	if wing.parent_id != -1 and wing.parent_id in view._units:
		center = (view._units[wing.parent_id] as TUnit).position
	wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
	var dest := center + Vector2(
		cos(wing.patrol_angle), sin(wing.patrol_angle)
	) * 280.0
	view._steer_toward(wing, dest, delta)


static func move_follower(view, follower: TUnit, delta: float) -> void:
	if follower.docked:
		return
	# Promote to leader if no live leader exists. _wing_leader handles the
	# in-place craft_idx swap; the next frame this unit takes the leader path.
	var leader: TUnit = view._wing_leader(follower.wing_idx, follower.team)
	if leader == null or leader.id == follower.id:
		# Either we just got promoted, or there is no leader at all. Either
		# way, fall back to the leader path so this craft can run orders.
		# Control picks the state machine, not side (a team-1 human/bot wing).
		if not follower.ai_controlled:
			view._move_wing(follower, delta)
		else:
			EnemyAI.move_enemy_wing(view, follower, delta)
		return

	# Leader is RECALLing — follower also seeks the carrier dock. Each craft
	# docks individually when it enters the dock zone (see RECALL handler).
	if not follower.ai_controlled and leader.order == view.WingOrder.RECALL \
			and view._carrier_for(follower) != null:
		var carrier: TUnit = view._carrier_for(follower)
		if follower.position.distance_to(carrier.position) < 40.0:
			var damage := 1.0 - follower.hull
			follower.docked      = true
			follower.dock_timer  = view._dock_time(follower, damage)
			follower.dock_total  = follower.dock_timer
			follower.repair_rate = damage / follower.dock_timer if follower.dock_timer > 0.0 else 0.0
			view._consume_carrier_ammo_on_dock(follower)
		else:
			view._steer_toward(follower, carrier.position, delta)
		return

	# Enemy follower whose leader is in RTB: head to parent carrier.
	if follower.team == 1 and leader.ai_state == "rtb" \
			and follower.parent_id != -1 and follower.parent_id in view._units:
		var parent: TUnit = view._units[follower.parent_id]
		if follower.position.distance_to(parent.position) < 40.0:
			var damage := 1.0 - follower.hull
			follower.docked      = true
			follower.dock_timer  = view._dock_time(follower, damage)
			follower.dock_total  = follower.dock_timer
			follower.repair_rate = damage / follower.dock_timer if follower.dock_timer > 0.0 else 0.0
		else:
			view._steer_toward(follower, parent.position, delta)
		return

	# Opportunistic engagement — each craft picks its own target every frame.
	# When a target is within range and arc, break formation to engage; when
	# nothing is in reach, fly the formation slot relative to the leader.
	var tgt: TUnit = EnemyAI.follower_pick_target(view, follower, leader)
	if tgt != null:
		view._engage_target(follower, tgt, delta)
		return

	# Default: formation slot. Place follower at leader.position +
	# perp*sx - fwd*sy in leader-local space, exactly mirroring _svg_pt.
	var fwd  := Vector2(cos(leader.facing), sin(leader.facing))
	var perp := Vector2(-sin(leader.facing), cos(leader.facing))
	var foff: Vector2 = view._formation_offset(follower.craft_idx)
	# Lost-contact tells: compress the wedge while leader.formation_compress_until
	# is in the future. Visual cue that the wing has lost sensor on its target.
	if leader.formation_compress_until > view._mission_time:
		foff *= 0.55
	var dest := leader.position + perp * foff.x - fwd * foff.y
	view._steer_toward(follower, dest, delta)


static func follower_pick_target(view, follower: TUnit, leader: TUnit) -> TUnit:
	var dr2: float = follower.detect_range * follower.detect_range
	# Player-commanded leaders' STRIKE order: prefer the strike target if their
	# side can see it. Control, not side: a team-1 human or bot wing strikes too.
	if not follower.ai_controlled:
		if leader.order == view.WingOrder.STRIKE and leader.strike_target_id in view._units:
			var st: TUnit = view._units[leader.strike_target_id]
			if st.hull > 0.0 and not st.docked \
					and view._vis_set_for(follower.team).has(st.id) \
					and follower.position.distance_squared_to(st.position) <= dr2:
				return st
	# Enemy leader pursuing a target: same preference, but fog-gated.
	# The leader may be holding a target_id that is no longer visible to any
	# enemy sensor (lost-contact window). Followers don't inherit a target the
	# enemy collectively can't see.
	if follower.team == 1 and leader.target_id in view._units:
		var lt: TUnit = view._units[leader.target_id]
		if lt.hull > 0.0 and not lt.docked \
				and view._visible_friendly_ids.has(lt.id) \
				and follower.position.distance_squared_to(lt.position) <= dr2:
			return lt
	# Fall through: a human-commanded craft takes the nearest opponent its own
	# side can see; an AI craft runs the scored picker (which also range-gates
	# on its detect_range).
	if not follower.ai_controlled:
		return view._nearest_visible_enemy(follower.position, [], follower.team)
	return EnemyAI.pick_enemy_wing_target(view, follower)