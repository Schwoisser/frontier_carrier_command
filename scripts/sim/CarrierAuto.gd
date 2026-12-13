class_name CarrierAuto
extends RefCounted

# ---------------------------------------------------------------------------
# CarrierAuto — the carrier auto-behaviour cluster (RefactorPlan Phase 4,
# step 10a).
#
#     const CarrierAuto = preload("res://scripts/sim/CarrierAuto.gd")
#
# Three behaviours that share one shape — a per-tick scan that overrides the
# default movement/firing path for a carrier-class hull:
#
#   * Fleet Carrier Standoff Drift (enemy side) — `carrier_standoff_drift`
#     plus its `player_cluster_centroid` helper.
#   * Player carrier Auto-Broadside posture — `carrier_broadside_threat`,
#     `try_carrier_broadside`, and the two firing-site leaves
#     `is_broadside_slot` / `broadside_buff_active`.
#   * Player carrier Auto-PD-Curtain — `try_carrier_pd_curtain`.
#
# `move_carrier` (the player carrier's waypoint integrator) comes along
# because it is the single caller of the latter two. See docs/combat-units.md
# § Player Carrier (Auto Behaviors) and § Fleet Carrier for the rules.
#
# Moved out of TacticalView BYTE-FOR-BYTE — the only edits are the mechanical
# ones listed under TRANSFORMS. No behaviour change is intended, and the
# golden determinism fixture (tests/fixtures/determinism_golden.json) is the
# gate that says so.
#
# NOT PURE — unlike scripts/sim/UnitFactory.gd. Every function except the
# leaf `is_broadside_slot` takes the TacticalView as `view` (untyped, the
# pattern FactionBase.gd:69-71 documents) and reaches back through it:
#
#   state      _units, _projectiles, _mission_time
#   calls out  _bucket_unit_candidates, _enemy_projectiles_near,
#              _vis_set_for, _is_capital, _rotate_toward, _notif
#   consts     read off the view (`view.BROADSIDE_TRIGGER_RANGE`,
#              `view.PD_BUBBLE_*`, `view.CARRIER_DRIFT_*`) rather than
#              duplicated here — no const moved, so no alias was needed.
#
# `_vis_set_for(carrier.team)` is how the fog filter stays side-relative;
# `_visible_enemy_ids` is never touched directly (CLAUDE.md § Multiplayer).
#
# TacticalView keeps a one-line forwarder for every name with a caller
# outside this module, so not one call site changed — including
# `_broadside_buff_active`, which `_update_weapons` calls from four places
# (`TacticalView.gd` range / cooldown / damage / fire sites).
#
# OWNERSHIP of `_broadside_buff_active`: it is a leaf shared with the
# not-yet-extracted CombatResolution (step 12). The single definition lives
# HERE, with the view keeping the `_broadside_buff_active` forwarder, because
# the predicate is part of the broadside posture this module owns — it is
# meaningless without `try_carrier_broadside`, which stamps the
# `broadside_until` it reads. Step 12 inherits an unchanged call site and
# must NOT re-define it; if CombatResolution wants to skip the view hop it
# should call `CarrierAuto.broadside_buff_active(view, …)` directly.
#
# TRANSFORMS applied to the moved bodies, and nothing else:
#   1. `func _name(` → `static func name(view, ` (leading underscore dropped,
#      `view` prepended). EXCEPTION: `is_broadside_slot` reads no view state,
#      so it takes no `view` (an unused parameter would warn).
#   2. calls between moved functions lose the underscore and gain `view` as
#      the first argument, QUALIFIED as `CarrierAuto.name(...)` — see the
#      `rotate_toward` incident in docs/conventions.md § Reflection on
#      scripts. None of the eight names shadows a Godot global today; the
#      qualification keeps it that way if one ever does.
#   3. every other `_identifier` → `view._identifier`.
#   4. every TacticalView const → `view.CONST`.
#   5. ONE `:=` annotated explicitly — `var trigger_r2 := PD_BUBBLE_TRIGGER_RANGE
#      * PD_BUBBLE_TRIGGER_RANGE` cannot infer `float` through an untyped
#      receiver, so it is spelled `var trigger_r2: float =`.
# Comment text was left untouched, which is why the inverse of the five rules
# above reproduces the original bytes exactly.
#
# DETERMINISM — two hazards, both load-bearing:
#   * `carrier_broadside_threat` and `player_cluster_centroid` MEMOISE on
#     `bs_threat_cache_until` / `pcc_cache_until` compared against
#     `view._mission_time`, which the sim accumulates by `+= SIM_DT`. The
#     0.2 s TTL is sim-visible: warming a cache one tick earlier or later can
#     change which threat is chosen. The call ORDER out of `move_carrier`
#     (pd-curtain, then broadside → threat) and out of `_capital_ai_step`
#     (standoff drift → centroid) is therefore part of the contract. Do not
#     reorder, and do not "helpfully" pre-warm either cache.
#   * `carrier_broadside_threat`'s scoring walk breaks ties closest-first on
#     top of a heaviest-first class weight, over `_bucket_unit_candidates`
#     order. Both the `<` (strict) comparison and the bucket order are
#     observable.
# ---------------------------------------------------------------------------

const TUnit = preload("res://scripts/sim/TUnit.gd")


# ---------------------------------------------------------------------------
# Fleet Carrier Standoff Drift — docs/combat-units.md § Enemy Roster
# ---------------------------------------------------------------------------

# Hull-weighted centroid of team-0 units inside `radius` of `from`. Returns
# Vector2.INF if no qualifying unit was found. Used by the Fleet Carrier's
# Standoff Drift so its drift vector reflects the densest threat mass, not
# just the nearest single blip.
static func player_cluster_centroid(view, from: Vector2, radius: float) -> Vector2:
	# Bucket-narrow to team-0 candidates inside `radius`; the helper already
	# applies hull/dock filters and the radius distance check.
	var sum := Vector2.ZERO
	var weight := 0.0
	for u: TUnit in view._bucket_unit_candidates(from, 0, radius):
		var w := maxf(0.05, u.hull)
		sum += u.position * w
		weight += w
	if weight <= 0.0:
		return Vector2.INF
	return sum / weight


# Fleet Carrier Standoff Drift — orient fore toward the hull-weighted centroid
# of team-0 units inside CARRIER_DRIFT_TRIGGER_RANGE and drift directly away
# from it. Returns true if drift took over the tick (caller should skip the
# default state machine), false to fall back to the standard patrol/pursue.
static func carrier_standoff_drift(view, unit: TUnit, delta: float) -> bool:
	# Carriers crawl (≤14 px/s); recomputing the player-cluster centroid every
	# frame is wasteful when the result barely moves. Cache for 0.2 s.
	var centroid: Vector2
	if unit.pcc_cache_until > view._mission_time:
		centroid = unit.pcc_cache_value
	else:
		centroid = CarrierAuto.player_cluster_centroid(
			view, unit.position, view.CARRIER_DRIFT_TRIGGER_RANGE
		)
		unit.pcc_cache_value = centroid
		unit.pcc_cache_until = view._mission_time + 0.2
	if centroid == Vector2.INF:
		return false
	var to_threat := centroid - unit.position
	var dist := to_threat.length()
	if dist < 0.001:
		return false
	# Face fore toward the cluster — keeps the strongest forward arc on the
	# axis of pressure and rotates the diagonal blind spots off it.
	var face_desired := to_threat.angle()
	unit.facing = view._rotate_toward(unit.facing, face_desired, unit.turn_rate * delta)
	# Drift directly away from the cluster. Inside CARRIER_DRIFT_MIN_DIST push
	# at full speed; beyond that, ease off to half so the carrier doesn't
	# disengage entirely from the brawl it just oriented on.
	var away := -to_threat / dist
	var push_mul := 1.0 if dist < view.CARRIER_DRIFT_MIN_DIST else 0.5
	var desired_v := away * unit.speed * push_mul
	var dv := desired_v - unit.velocity
	var max_dv := unit.accel * delta
	if dv.length() > max_dv:
		dv = dv.normalized() * max_dv
	unit.velocity += dv
	unit.position += unit.velocity * delta
	# Suppress the fall-through state machine; the carrier is committed to
	# drift until the cluster leaves the trigger ring.
	unit.ai_state = "patrol"
	unit.target_id = -1
	return true


# ---------------------------------------------------------------------------
# Player carrier — Auto-Broadside posture, Auto-PD-Curtain, and the waypoint
# integrator that drives both. docs/combat-units.md § Player Carrier.
# ---------------------------------------------------------------------------

# True when the weapon's arc_center is within ~3° of port (-π/2) or starboard
# (+π/2). Used by the broadside-buff hooks to single out the two beam cannons
# without depending on their array index, which differs by hull class.
static func is_broadside_slot(w: Dictionary) -> bool:
	var ac: float = float(w.get("arc_center", 0.0))
	return absf(absf(ac) - PI / 2.0) < 0.05


# True iff the attacker is the player carrier mid-broadside-posture and the
# weapon being evaluated is one of its beam slots. Mirrors the Cruiser siege
# conditional pattern used at the firing/range/damage sites.
static func broadside_buff_active(view, attacker: TUnit, w: Dictionary) -> bool:
	# Player-commanded carriers only — which in PvP includes a human carrier on
	# team 1, so this gates on control rather than side (Agent #5).
	if attacker.ai_controlled or not attacker.is_carrier:
		return false
	if attacker.broadside_until <= view._mission_time:
		return false
	return CarrierAuto.is_broadside_slot(w)


# Locate the heaviest enemy capital inside BROADSIDE_TRIGGER_RANGE that the
# carrier can actually fight (visible to the player team via fog). Ties break
# closest-first. Returns null if nothing qualifies.
static func carrier_broadside_threat(view, carrier: TUnit) -> TUnit:
	# Cache for 0.2 s — carrier velocity ≤14 px/s vs 720 px envelope. If the
	# cached threat dies / docks / leaves visibility we drop it and refresh.
	if carrier.bs_threat_cache_until > view._mission_time:
		var cached_id := carrier.bs_threat_cache_id
		if cached_id == -1:
			return null
		var cached: TUnit = view._units.get(cached_id)
		if cached != null and cached.hull > 0.0 and not cached.docked \
				and view._vis_set_for(carrier.team).has(cached_id):
			return cached
		# stale — fall through and rescan
	# Bucket-narrow on cache miss — team-1 candidates inside
	# BROADSIDE_TRIGGER_RANGE. The helper applies hull/dock + radius checks; we
	# keep the capital-class + fog (`_visible_enemy_ids`) filters here.
	var best: TUnit = null
	var best_score := INF
	# Side-relative (a team-1 human or bot carrier broadsides team-0 capitals).
	var seen: Dictionary = view._vis_set_for(carrier.team)
	var foe_team: int = 1 if carrier.team == 0 else 0
	for u: TUnit in view._bucket_unit_candidates(carrier.position, foe_team, view.BROADSIDE_TRIGGER_RANGE):
		if not view._is_capital(u):
			continue
		if not seen.has(u.id):
			continue
		var d2 := carrier.position.distance_squared_to(u.position)
		# Heaviest first, then nearest. Class weights mirror the bomber's
		# capital-preference table: carrier 1 (best target), frigate 5.
		var w_class := 5
		match u.unit_type:
			"carrier":         w_class = 1
			"support_carrier": w_class = 2
			"cruiser":         w_class = 3
			"destroyer":       w_class = 4
			"frigate":         w_class = 5
		var score := float(w_class) * 1e6 + d2
		if score < best_score:
			best_score = score
			best = u
	carrier.bs_threat_cache_id = best.id if best != null else -1
	carrier.bs_threat_cache_until = view._mission_time + 0.2
	return best


# Auto-Broadside posture — when the carrier is anchored and a heavy enemy
# capital sits in the broadside envelope, rotate to put the threat on the
# closer beam (port or starboard) and renew `broadside_until`. Returns true
# if the broadside heading override took the tick (caller should skip the
# default coast-to-stop), false to fall back to the default behaviour.
static func try_carrier_broadside(view, carrier: TUnit, delta: float) -> bool:
	var threat := CarrierAuto.carrier_broadside_threat(view, carrier)
	if threat == null:
		carrier.broadside_target_id = -1
		return false
	carrier.broadside_target_id = threat.id
	carrier.broadside_until = view._mission_time + view.BROADSIDE_RENEW_TTL
	# Pick the closer beam — whichever side requires less rotation. desired
	# heading puts the threat at +PI/2 (starboard) or -PI/2 (port) in carrier-
	# local space, i.e. carrier's facing is perpendicular to the threat axis.
	var to_threat := (threat.position - carrier.position).angle()
	var port_face := wrapf(to_threat + PI / 2.0, -PI, PI)
	var stbd_face := wrapf(to_threat - PI / 2.0, -PI, PI)
	var err_p := absf(wrapf(port_face - carrier.facing, -PI, PI))
	var err_s := absf(wrapf(stbd_face - carrier.facing, -PI, PI))
	var desired := port_face if err_p <= err_s else stbd_face
	carrier.facing = view._rotate_toward(carrier.facing, desired, carrier.turn_rate * delta)
	# Hold position — broadside posture is anchored. Coast to a stop the same
	# way the no-waypoint default does.
	carrier.velocity = carrier.velocity.move_toward(Vector2.ZERO, carrier.accel * delta)
	carrier.position += carrier.velocity * delta
	return true


# Auto-PD-Curtain trigger scan. Counts inbound enemy missiles and torpedoes
# whose target is the carrier and that sit inside PD_BUBBLE_TRIGGER_RANGE.
# Once the threshold is crossed, consumes a charge and stamps the bubble.
static func try_carrier_pd_curtain(view, carrier: TUnit) -> void:
	if carrier.pd_bubble_charges <= 0:
		return
	if carrier.pd_bubble_until > view._mission_time:
		return
	if view._projectiles.is_empty():
		return
	var trigger_r2: float = view.PD_BUBBLE_TRIGGER_RANGE * view.PD_BUBBLE_TRIGGER_RANGE
	var missiles := 0
	var torps := 0
	for p: Dictionary in view._enemy_projectiles_near(carrier.position, view.PD_BUBBLE_TRIGGER_RANGE):
		if int(p.get("target_id", -1)) != carrier.id:
			continue
		if Vector2(p["pos"]).distance_squared_to(carrier.position) > trigger_r2:
			continue
		match String(p["kind"]):
			"missile": missiles += 1
			"torpedo": torps += 1
	if missiles >= view.PD_BUBBLE_TRIGGER_MISSILES or torps >= view.PD_BUBBLE_TRIGGER_TORPS:
		carrier.pd_bubble_charges -= 1
		carrier.pd_bubble_until = view._mission_time + view.PD_BUBBLE_DURATION
		view._notif("PD CURTAIN ENGAGED", 2.5)


static func move_carrier(view, carrier: TUnit, delta: float) -> void:
	# PD curtain auto-fire — order-agnostic. Triggers on projectile saturation
	# regardless of waypoint state.
	CarrierAuto.try_carrier_pd_curtain(view, carrier)
	if carrier.waypoints.is_empty():
		# Auto-Broadside posture override. With no waypoint and a heavy enemy
		# capital in the broadside envelope, the carrier rotates to put the
		# threat on its beam. Falls through to the default coast-to-stop when
		# nothing qualifies.
		if CarrierAuto.try_carrier_broadside(view, carrier, delta):
			return
		carrier.broadside_target_id = -1
		# No waypoint — coast to a stop instead of drifting forever.
		carrier.velocity = carrier.velocity.move_toward(Vector2.ZERO, carrier.accel * delta)
		carrier.position += carrier.velocity * delta
		return
	# Issuing a waypoint cancels the broadside posture. Renewing only happens
	# inside the no-waypoint branch above.
	carrier.broadside_target_id = -1
	var target: Vector2 = carrier.waypoints[0]
	var diff := target - carrier.position
	var dist := diff.length()
	if dist < 30.0:
		carrier.waypoints.pop_front()
		return
	var desired_heading := diff.angle()
	carrier.facing = view._rotate_toward(carrier.facing, desired_heading, carrier.turn_rate * delta)
	# Pivot-then-thrust: scale forward thrust by how aligned facing is with the
	# waypoint heading. When pointing 90°+ off target the carrier pivots almost
	# in place instead of sailing past in a wide circle.
	var heading_err := absf(wrapf(desired_heading - carrier.facing, -PI, PI))
	var align := clampf(cos(heading_err), 0.0, 1.0)
	# Ease off thrust as we close the last few hundred units so we don't overshoot.
	var slow := clampf(dist / 200.0, 0.25, 1.0)
	var thrust_dir := Vector2.RIGHT.rotated(carrier.facing)
	var desired_vel := thrust_dir * carrier.speed * align * slow
	carrier.velocity = carrier.velocity.move_toward(desired_vel, carrier.accel * delta)
	carrier.position += carrier.velocity * delta
