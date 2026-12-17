extends RefCounted

# Projectile launch, interception, flight, impacts and the inbound ordnance grid.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const Weapons = preload("res://scripts/data/Weapons.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Returns the new projectile so a caller can tag it (see _spawn_bolt).
func _spawn_projectile(attacker: TUnit, w: Dictionary, target: TUnit,
		kind: String, speed: float, ttl: float) -> Dictionary:
	var muzzle := tv._weapons._hardpoint_world(attacker, w)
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
		"hp": tv._effects.hardpoint_offset(attacker, muzzle),
	}
	tv._projectiles.append(proj)
	return proj


# Fire `w` as a bolt: an unguided travelling shot (projectile kind "bolt") that
# a faction's shot_kind hook can use in place of the instant cannon hit. Aimed
# at where the target will be if it holds its course. Damage and hit chance
# are rolled here, at the muzzle, exactly as a cannon shot computes them; the
# hit itself is decided when the bolt arrives (_bolt_step). A bolt is not a
# missile or a torpedo: point defence, interceptors, homing and the inbound-
# ordnance scans never see it.
func _spawn_bolt(attacker: TUnit, w: Dictionary, target: TUnit, speed: float) -> Dictionary:
	var hp_index: int = tv._weapons._hp_index(attacker, w)
	var base_key: int = SimRand.mix([tv._sim_tick, attacker.id, hp_index, target.id])
	var dmg: float = tv._damage._roll_damage(attacker, w, target,
		SimRand.mix([base_key, TV._SALT_CANNON_DMG]))
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, TV._SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	var evasion: float = target.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(tv, attacker, w, target, evasion)
	var muzzle := tv._weapons._hardpoint_world(attacker, w)
	var lead := _lead_intercept(muzzle, speed, target.position, target.velocity)
	var ttl: float = muzzle.distance_to(lead) / speed * Balance.BOLT_OVERFLY + TV.SIM_DT * 2.0
	var p: Dictionary = _spawn_projectile(attacker, w, target, "bolt", speed, ttl)
	p["dmg"] = dmg
	p["hit_chance"] = clampf(
		Balance.CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * Balance.EVASION_SCALE,
		Balance.CANNON_HIT_MIN, Balance.CANNON_HIT_MAX)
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
		tv._damage._apply_damage(attacker, tgt, dmg)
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
							> Balance.PD_BUBBLE_RADIUS * Balance.PD_BUBBLE_RADIUS:
						continue
					# Deterministic per-tick intercept roll (Agent #3). Key on the
					# sim tick + projectile id so the compounding per-tick rolls stay
					# reproducible across lockstep peers.
					var pd_key: int = SimRand.mix([
						tv._sim_tick, int(p.get("pid", 0)), pdc.id, TV._SALT_PD_INTERCEPT])
					var pd_pct: float = Balance.PD_BUBBLE_INTERCEPT_PCT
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
				if t.hull > 0.0 and not t.docked and not tv._abilities._missile_lock_broken(t):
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
			if tgt.hull > 0.0 and not tgt.docked and not tv._abilities._missile_lock_broken(tgt) \
					and pos.distance_to(tgt.position) <= hit_r:
				# Evasion roll — defense subtracts from the impact chance.
				# Small / agile craft (high defense) often jink the warhead;
				# capitals (low defense) almost never dodge. Failed roll
				# consumes the projectile harmlessly. Deterministic (Agent #3):
				# keyed on the sim tick + projectile id + target id.
				var evade_key: int = SimRand.mix([
					tv._sim_tick, int(p.get("pid", 0)), tgt.id, TV._SALT_PROJ_EVADE])
				if SimRand.chance(evade_key, tgt.defense * Balance.EVASION_SCALE):
					tv._projectiles.remove_at(i)
					i -= 1
					continue
				# Impact-tier explosion — fires on landing regardless of damage
				# (VETERAN_CREW absorb still spawns the burst; the *impact*
				# happened, the *damage* didn't). Missiles get a compact pop;
				# torpedoes get a punchier burst with light debris.
				tv._effects._spawn_impact_explosion(pos, String(p["kind"]))
				tv._damage._apply_projectile_impact(p, tgt)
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
	if hits.size() < Balance.PANIC_MISSILE_THRESHOLD:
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
	if n < Balance.PANIC_MISSILE_THRESHOLD:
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
