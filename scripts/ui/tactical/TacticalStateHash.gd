extends RefCounted

# Lockstep peers compare the same fields in the same order. Keep presentation
# state out of the inputs, and preserve the quantization when adding fields.
const SimRand = preload("res://scripts/net/SimRandom.gd")
const TUnit = preload("res://scripts/sim/TUnit.gd")


static func compute(sim_tick: int, mission_time: float, next_id: int, units: Dictionary,
		proj_next_id: int, projectiles: Array) -> int:
	var ids: Array = units.keys()
	ids.sort()
	# Quantize facing to 1/1000 rad brackets so float jitter below sim relevance
	# doesn't trip a false desync, mirroring the position/hull quantization.
	# mission_time is folded because it is NOT derivable from sim_tick (it
	# restarts at 0 on sector arrival), and every `*_until > mission_time` gate
	# in the sim reads it; next_id catches a spawn/despawn pair that leaves the
	# surviving id set identical.
	var h: int = SimRand.mix([
		sim_tick, int(round(mission_time * 100.0)), next_id, ids.size()])
	for uid: int in ids:
		var u: TUnit = units[uid] as TUnit
		if u == null:
			continue
		h = SimRand.mix([
			h,
			u.id,
			u.team,
			int(round(u.position.x)),
			int(round(u.position.y)),
			int(round(u.hull * 1000.0)),
			int(round(u.facing * 1000.0)),
			# Carrier in-system jump channel / cooldown (Agent #6) are sim state:
			# a client that disagrees about when a fleet teleports has desynced
			# even while every position still matches, so they must be hashed.
			int(round(u.insys_jump_remaining * 100.0)),
			int(round(u.insys_jump_cooldown * 100.0)),
			# craft_idx picks which branch of the wing state machine a craft
			# runs (_move_friendly / _move_enemy) and gates every passive
			# ability, and _wing_leader PROMOTES it in place. Any caller that
			# promotes off a per-client path — a draw pass, an input handler —
			# advances one client's sim a tick early. Unhashed, that surfaces
			# several ticks later as an unexplained position mismatch; hashed,
			# the harness points at the tick it happened.
			int(u.craft_idx),
			# Order / target / AI branch. `order` picks the _move_friendly
			# branch, `ai_state` the _move_enemy one, and the two target ids are
			# what every weapon and steering decision keys off. A dropped
			# SET_ORDER command or a target picked from a differently-ordered
			# candidate list is invisible for as long as both choices happen to
			# steer the same way.
			int(u.order),
			u.target_id,
			u.strike_target_id,
			u.ai_state.hash(),
			# Dock / rearm. A docked craft is out of the sim entirely, and
			# dock_timer decides the exact tick it comes back — a one-tick
			# disagreement there puts a whole wing in a different place later.
			# 1/100 s: a sim step is 1/30 s ≈ 3.3 brackets, so a real one-tick
			# gap is unmistakable while identical arithmetic never straddles one.
			1 if u.docked else 0,
			int(round(u.dock_timer * 100.0)),
			# Magazines. Already ints — no quantization needed. A client that
			# thinks a bomber still has a torpedo keeps firing one that the
			# others have spent.
			u.missiles,
			u.ammo,
			u.torpedoes,
			# Kill attribution feeds pilot XP at debrief, i.e. PERSISTENT
			# campaign state that never shows up in any position.
			u.kills,
			_weapon_cd_fold(u),
			_ability_charge_fold(u),
			_ability_state_fold(u, mission_time),
			# Enemy carrier wave scheduling. The spawn itself changes ids.size()
			# and so trips the hash anyway — folding the countdown moves the
			# failure back to the tick the countdown diverged.
			int(round(u.launch_cooldown * 100.0)),
		])
		# Faction and per-unit trait state. Folded only when there is any, so an
		# all-Federation game adds no faction fold to the unit loop.
		if u.faction != 0 or not u.fstate.is_empty():
			h = SimRand.mix([h, u.faction, _fstate_hash(u.fstate)])
		# Queued movement orders. Only the head waypoint steers this tick, so a
		# divergent QUEUE stays invisible until the head is consumed — seconds
		# later. Guarded: the units that carry no waypoint pay nothing.
		if not u.waypoints.is_empty():
			var wp0: Vector2 = u.waypoints[0]
			h = SimRand.mix([
				h, u.waypoints.size(), int(round(wp0.x)), int(round(wp0.y))])
		# Per-wing stance toggles (AUTO-SALVO / AUTO-SIEGE / …). Set only by the
		# STANCE_TOGGLE command, so a dropped one is real sim divergence that
		# would otherwise only show the next time the gated ability declines to
		# fire. Guarded — the dict is empty until the player toggles something.
		if not u.stance.is_empty():
			h = SimRand.mix([h, _fstate_hash(u.stance)])
	# Projectiles in flight are sim state too: a missile, torpedo or bolt that
	# disagrees between peers decides later damage. Folded in list order (the
	# list is built and pruned identically on every peer), position rounded to
	# whole px like the units.
	h = SimRand.mix([h, proj_next_id, projectiles.size()])
	for p: Dictionary in projectiles:
		var ppos: Vector2 = p["pos"]
		h = SimRand.mix([
			h,
			int(p["pid"]),
			String(p["kind"]).hash(),
			int(p["target_id"]),
			int(round(ppos.x)),
			int(round(ppos.y)),
		])
	return h


static func _weapon_cd_fold(u: TUnit) -> int:
	var ws: Array = u.weapons
	var acc: int = ws.size()
	for i in ws.size():
		var w: Dictionary = ws[i]
		acc += (i + 1) * int(round(float(w.get("cd", 0.0)) * 100.0))
	return acc


static func _ability_charge_fold(u: TUnit) -> int:
	return (u.ping_charges & 7) \
		| ((u.dive_charges & 7) << 3) \
		| ((u.salvo_charges & 7) << 6) \
		| ((u.flak_charges & 7) << 9) \
		| ((u.splits_charges & 7) << 12) \
		| ((u.cloak_charges & 7) << 15) \
		| ((u.surge_charges & 7) << 18) \
		| ((u.siege_charges & 7) << 21) \
		| ((u.pd_bubble_charges & 7) << 24)


static func _ability_state_fold(u: TUnit, mission_time: float) -> int:
	var t: float = mission_time
	var b: int = 0
	if u.cloak_until > t:                b |= 1 << 0
	if u.cloak_decloak_until > t:        b |= 1 << 1
	if u.dive_until > t:                 b |= 1 << 2
	if u.extend_until > t:               b |= 1 << 3
	if u.splits_until > t:               b |= 1 << 4
	if u.splits_cooldown_until > t:      b |= 1 << 5
	if u.surge_until > t:                b |= 1 << 6
	if u.siege_until > t:                b |= 1 << 7
	if u.broadside_until > t:            b |= 1 << 8
	if u.pd_bubble_until > t:            b |= 1 << 9
	if u.panic_until > t:                b |= 1 << 10
	if u.jump_out_until > t:             b |= 1 << 11
	if u.lost_contact_until > t:         b |= 1 << 12
	if u.formation_compress_until > t:   b |= 1 << 13
	if u.bomber_egress_until > t:        b |= 1 << 14
	if u.hf_dive_armed:                  b |= 1 << 15
	if u.strike_runner:                  b |= 1 << 16
	if u.strike_crippled:                b |= 1 << 17
	if u.strike_armed_runner:            b |= 1 << 18
	if u.strike_repair_armed:            b |= 1 << 19
	if u.phantom_veil_used:              b |= 1 << 20
	if u.jump_out_threshold_triggered:   b |= 1 << 21
	if u.perk_veteran_crew_used:         b |= 1 << 22
	if u.first_wave_fired:               b |= 1 << 23
	return b | ((u.bomber_run_phase & 3) << 24)


static func _fstate_hash(fstate: Dictionary) -> int:
	if fstate.is_empty():
		return 0
	var keys: Array = fstate.keys()
	keys.sort()
	var h: int = keys.size()
	for k in keys:
		var v: Variant = fstate[k]
		var q: int = 0
		if v is bool:
			q = 1 if v else 0
		elif v is int:
			q = v
		elif v is float:
			q = int(round(float(v) * 1000.0))
		else:
			q = String(str(v)).hash()
		h = SimRand.mix([h, String(k).hash(), q])
	return h
