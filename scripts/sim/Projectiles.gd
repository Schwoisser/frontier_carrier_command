class_name Projectiles
extends RefCounted

# ---------------------------------------------------------------------------
# Projectiles — the projectile lifecycle (RefactorPlan Phase 4, step 12a).
#
#     const Projectiles = preload("res://scripts/sim/Projectiles.gd")
#
# Everything from muzzle to impact, and nothing else:
#
#   * SPAWN — `spawn_projectile` (homing missiles / torpedoes) and
#     `spawn_bolt` (the hitscan-with-travel-time bolt), sharing the
#     `hardpoint_world` muzzle solve, the `lead_intercept` aim solve and the
#     `hp_index` roll key.
#   * FLIGHT — `advance_projectiles`, the per-tick integrator, plus
#     `bolt_step`'s swept-segment hit test.
#   * QUERY — `enemy_projectiles_near` / `inbound_projectiles_near` over the
#     two bucket caches `advance_projectiles` rebuilds, via the shared
#     `projectiles_near_bucket` scan.
#   * IMPACT — `apply_projectile_impact` and its `roll_damage_synthetic`
#     damage roll.
#
# Damage RESOLUTION itself is deliberately NOT here: impact calls back through
# `view._apply_damage(...)`, which step 12b moves to CombatResolution. That
# keeps this module's job legible — "get the shot to the target" — and is why
# the two halves were split rather than extracted as one 950-line blob.
#
# Moved out of TacticalView BYTE-FOR-BYTE — the only edits are the mechanical
# ones listed under TRANSFORMS. No behaviour change is intended, and the
# golden determinism fixture (tests/fixtures/determinism_golden.json) is the
# gate that says so.
#
# NOT PURE — most functions take the TacticalView as `view` (untyped, the
# pattern FactionBase.gd:69-71 documents) and reach back through it:
#
#   state      _projectiles, _proj_next_id, _enemy_proj_bucket,
#              _friendly_proj_bucket, _units, _sim_tick, _mission_time
#   calls out  _apply_damage, _roll_damage, _hp_local, _missile_lock_broken,
#              _spawn_impact_explosion, _torpedo_hit_radius, _svg_pt
#   consts     read off the view (`view.DAMAGE_SCALE`, `view.CANNON_HIT_*`,
#              `view.EVASION_SCALE`, `view.BOLT_OVERFLY`, `view.PD_BUBBLE_*`,
#              `view.SIM_DT`) rather than duplicated here — no const moved,
#              so no alias was needed.
#
# TWO functions are pure and take NO `view`, because an unused parameter
# warns: `hp_index` and `lead_intercept`. The view keeps forwarders for both
# anyway — `_hp_index` in particular is reached as `view._hp_index(u, w)` by
# tests/unit/TestDeterminism.gd:232.
# `projectiles_near_bucket` LOOKS pure and is not: it reads the view's
# `_GRID_BUCKET` ring size. It kept its `view` for that one const.
#
# `_svg_pt` stays a view hop on purpose even though `BlipVisuals.svg_pt` is
# its real home: `hardpoint_world` feeds a projectile's SPAWN POSITION, which
# lockstep hashes, so docs/conventions.md pins it to exactly one definition.
#
# TacticalView keeps a one-line forwarder for every moved name, so not one
# call site changed — including the four reached from outside the engine:
#   `view._spawn_bolt`          Litany.gd:462, FactionBase.gd:190 (plasma bolt)
#   `view._hardpoint_world`     Lyceum.gd:340 (beam FX origin)
#   `view._enemy_projectiles_near`   CarrierAuto.gd:274, WingCombat.gd:417/549
#   `view._inbound_projectiles_near` WingCombat.gd:594
# plus `_spawn_projectile` / `_advance_projectiles` / `_hp_index`, which six
# test suites drive directly.
#
# TRANSFORMS applied to the moved bodies, and nothing else:
#   1. `func _name(` → `static func name(view, ` (leading underscore dropped,
#      `view` prepended). EXCEPTION: the three pure functions above take no
#      `view`.
#   2. calls between moved functions lose the underscore and gain `view` as
#      the first argument, QUALIFIED as `Projectiles.name(...)` — see the
#      `rotate_toward` incident in docs/conventions.md § Reflection on
#      scripts. None of the twelve names shadows a Godot global today; the
#      qualification keeps it that way if one ever does.
#   3. every other `_identifier` → `view._identifier`.
#   4. every TacticalView const → `view.CONST`. This includes the
#      underscore-prefixed RNG salts `_SALT_CANNON_DMG`, `_SALT_ACE_CRIT`,
#      `_SALT_PD_INTERCEPT`, `_SALT_PROJ_DMG`, `_SALT_PROJ_EVADE` and the
#      spatial-hash cell size `_GRID_BUCKET` — a `_UPPER_CASE` const does not
#      look like the `_lower_case` members rule 3 catches, and GDScript only
#      reports the first one, so they surface one parse error at a time.
#   5. the two faction-trait hooks pass the view, so their first argument
#      `self` → `view`: `target_evasion` (in `spawn_bolt`) and
#      `pd_intercept_chance` (in `advance_projectiles`).
#   6. ONE `:=` annotated explicitly — `var dmg := view._roll_damage(...)`
#      cannot infer `float` through an untyped receiver, so it is spelled
#      `var dmg: float =` (same cause as CarrierAuto's `trigger_r2`).
# Comment text was left untouched, which is why the inverse of rules 1-4
# above, plus the three hand-listed edits, reproduces the original bytes
# exactly. `const BOLT_OVERFLY` sits between two moved functions in
# TacticalView and STAYS there — the module reads it as `view.BOLT_OVERFLY`.
#
# DETERMINISM — three hazards, all load-bearing:
#   * Roll keys are built from `_sim_tick`, unit ids and `hp_index` (the
#     hardpoint ordinal), never from iteration position. `hp_index` matching
#     a weapon by identity is what TestDeterminism:232 asserts; changing how
#     it matches desyncs two peers whose weapon arrays differ in order.
#   * `_proj_next_id` is the per-projectile roll salt. It must advance exactly
#     once per spawn, on every peer, in the same order — so spawn order is
#     observable, not just spawn count.
#   * `advance_projectiles` mutates `_projectiles` while walking it and
#     rebuilds both bucket caches in the SAME pass. The buckets are read later
#     in the tick by the reactive passives (PD curtain, Frigate Surge, Split-S)
#     — so the rebuild's position within the tick is part of the contract.
# ---------------------------------------------------------------------------

const TUnit = preload("res://scripts/sim/TUnit.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")



static func spawn_projectile(view, attacker: TUnit, w: Dictionary, target: TUnit,
		kind: String, speed: float, ttl: float) -> Dictionary:
	var muzzle := Projectiles.hardpoint_world(view, attacker, w)
	# Lead aim — solve intercept time so torpedoes (and missiles' initial vector)
	# point at where the target will be, not where it is now. In-flight homing
	# corrects from there.
	var lead_pt := Projectiles.lead_intercept(muzzle, speed, target.position, target.velocity)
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
	var pid: int = view._proj_next_id
	view._proj_next_id += 1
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
		"hp": view._hp_local(attacker, muzzle),
	}
	view._projectiles.append(proj)
	return proj


static func hp_index(attacker: TUnit, w: Dictionary) -> int:
	var ws: Array = attacker.weapons
	for i: int in ws.size():
		if is_same(ws[i], w):
			return i
	return -1


static func spawn_bolt(view, attacker: TUnit, w: Dictionary, target: TUnit, speed: float) -> Dictionary:
	var hp_index: int = Projectiles.hp_index(attacker, w)
	var base_key: int = SimRand.mix([view._sim_tick, attacker.id, hp_index, target.id])
	var dmg: float = view._roll_damage(attacker, w, target,
		SimRand.mix([base_key, view._SALT_CANNON_DMG]))
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, view._SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	var evasion: float = target.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(view, attacker, w, target, evasion)
	var muzzle := Projectiles.hardpoint_world(view, attacker, w)
	var lead := Projectiles.lead_intercept(muzzle, speed, target.position, target.velocity)
	var ttl: float = muzzle.distance_to(lead) / speed * view.BOLT_OVERFLY + view.SIM_DT * 2.0
	var p: Dictionary = Projectiles.spawn_projectile(view, attacker, w, target, "bolt", speed, ttl)
	p["dmg"] = dmg
	p["hit_chance"] = clampf(
		view.CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * view.EVASION_SCALE,
		view.CANNON_HIT_MIN, view.CANNON_HIT_MAX)
	return p


static func bolt_step(view, p: Dictionary, from: Vector2, to: Vector2) -> bool:
	var tid: int = int(p["target_id"])
	if not (tid in view._units):
		return false
	var tgt: TUnit = view._units[tid]
	if tgt.hull <= 0.0 or tgt.docked:
		return false
	var hit_r: float = view._torpedo_hit_radius(tgt)
	var near: Vector2 = Geometry2D.get_closest_point_to_segment(tgt.position, from, to)
	if near.distance_squared_to(tgt.position) > hit_r * hit_r:
		return false
	var hit_key: int = SimRand.mix([view._sim_tick, int(p["pid"]), tgt.id, view._SALT_PROJ_EVADE])
	if not SimRand.chance(hit_key, float(p["hit_chance"])):
		return true
	var dmg: float = float(p["dmg"])
	if dmg > 0.001:
		var attacker: TUnit = view._units.get(int(p["attacker_id"]))
		if attacker == null:
			# The shooter died while the bolt was in flight: a stand-in takes
			# the kill credit. The damage was rolled at the muzzle.
			attacker = TUnit.new()
			attacker.team = int(p["team"])
		view._apply_damage(attacker, tgt, dmg)
	return true


static func lead_intercept(start: Vector2, proj_speed: float,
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


static func advance_projectiles(view, delta: float) -> void:
	if view._projectiles.is_empty():
		return
	# Player Carrier PD curtain — every active bubble rolls a per-tick
	# intercept against any enemy missile/torpedo inside its radius. Resolved
	# before homing/impact so an intercepted projectile costs no more cycles.
	# Every carrier with a live bubble protects its own hull (Agent #5) — in
	# multiplayer each player has their own one-per-match charge. Single-player
	# collapses to the one carrier, unchanged.
	var pd_carriers: Array = []
	for pdc: TUnit in view._units.values():
		if pdc.is_carrier and pdc.hull > 0.0 and pdc.pd_bubble_until > view._mission_time:
			pd_carriers.append(pdc)
	# Reverse-iterate so `remove_at(i)` doesn't disturb the indices of
	# unprocessed projectiles. Avoids the per-frame `var alive = []` + N
	# appends + reassignment that the previous pass paid every frame
	# (hundreds of in-flight rounds → measurable allocation churn).
	var i: int = view._projectiles.size() - 1
	while i >= 0:
		var p: Dictionary = view._projectiles[i]
		p["ttl"] = float(p["ttl"]) - delta
		if p["ttl"] <= 0.0:
			view._projectiles.remove_at(i)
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
							> view.PD_BUBBLE_RADIUS * view.PD_BUBBLE_RADIUS:
						continue
					# Deterministic per-tick intercept roll (Agent #3). Key on the
					# sim tick + projectile id so the compounding per-tick rolls stay
					# reproducible across lockstep peers.
					var pd_key: int = SimRand.mix([
						view._sim_tick, int(p.get("pid", 0)), pdc.id, view._SALT_PD_INTERCEPT])
					var pd_pct: float = view.PD_BUBBLE_INTERCEPT_PCT
					if pdc.traits != null:   # HOOK pd_intercept_chance
						pd_pct = pdc.traits.pd_intercept_chance(view, pdc, p, pd_pct)
					if SimRand.chance(pd_key, pd_pct):
						pd_killed = true
						break
		if pd_killed:
			view._projectiles.remove_at(i)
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
			if tid in view._units:
				var t: TUnit = view._units[tid]
				if t.hull > 0.0 and not t.docked and not view._missile_lock_broken(t):
					# Lead-correcting homing — chase the predicted impact point,
					# not the current position, so the curve stays tight and
					# wide shots converge instead of trailing.
					var aim_pt := Projectiles.lead_intercept(pos, speed, t.position, t.velocity)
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
			if Projectiles.bolt_step(view, p, pos - vel * delta, pos):
				view._projectiles.remove_at(i)
			i -= 1
			continue
		# Impact check
		var tid2: int = int(p["target_id"])
		if tid2 in view._units:
			var tgt: TUnit = view._units[tid2]
			var hit_r: float
			if String(p["kind"]) == "missile":
				hit_r = Weapons.MISSILE_HIT_R
			else:
				# Torpedoes' effective hit radius scales with the target's
				# physical size — capitals are easy targets, small craft aren't.
				hit_r = view._torpedo_hit_radius(tgt)
			if tgt.hull > 0.0 and not tgt.docked and not view._missile_lock_broken(tgt) \
					and pos.distance_to(tgt.position) <= hit_r:
				# Evasion roll — defense subtracts from the impact chance.
				# Small / agile craft (high defense) often jink the warhead;
				# capitals (low defense) almost never dodge. Failed roll
				# consumes the projectile harmlessly. Deterministic (Agent #3):
				# keyed on the sim tick + projectile id + target id.
				var evade_key: int = SimRand.mix([
					view._sim_tick, int(p.get("pid", 0)), tgt.id, view._SALT_PROJ_EVADE])
				if SimRand.chance(evade_key, tgt.defense * view.EVASION_SCALE):
					view._projectiles.remove_at(i)
					i -= 1
					continue
				# Impact-tier explosion — fires on landing regardless of damage
				# (VETERAN_CREW absorb still spawns the burst; the *impact*
				# happened, the *damage* didn't). Missiles get a compact pop;
				# torpedoes get a punchier burst with light debris.
				view._spawn_impact_explosion(pos, String(p["kind"]))
				Projectiles.apply_projectile_impact(view, p, tgt)
				view._projectiles.remove_at(i)
				i -= 1
				continue
		i -= 1

	# Rebuild the inbound projectile bucket caches. PD/Surge/Flak/Split-S
	# saturation scans now query the 3×3 ring around their position instead of
	# walking the full _projectiles list per call. Both team buckets built in
	# one pass — enemy reactive passives (Split-S on enemy fighters) scan the
	# friendly bucket symmetrically.
	view._enemy_proj_bucket.clear()
	view._friendly_proj_bucket.clear()
	for proj: Dictionary in view._projectiles:
		var pteam: int = int(proj.get("team", -1))
		if pteam != 0 and pteam != 1:
			continue
		var k: String = String(proj.get("kind", ""))
		if k != "missile" and k != "torpedo":
			continue
		var pp: Vector2 = proj["pos"]
		var key := Vector2i(
			floori(pp.x / float(view._GRID_BUCKET)),
			floori(pp.y / float(view._GRID_BUCKET))
		)
		var bucket: Dictionary = view._enemy_proj_bucket if pteam == 1 else view._friendly_proj_bucket
		var arr: Array = bucket.get(key, [])
		arr.append(proj)
		bucket[key] = arr


static func enemy_projectiles_near(view, from: Vector2, radius: float) -> Array:
	return Projectiles.projectiles_near_bucket(view, view._enemy_proj_bucket, from, radius)


static func inbound_projectiles_near(view, observer_team: int, from: Vector2, radius: float) -> Array:
	var bucket: Dictionary = view._enemy_proj_bucket if observer_team == 0 else view._friendly_proj_bucket
	return Projectiles.projectiles_near_bucket(view, bucket, from, radius)


static func projectiles_near_bucket(view, bucket: Dictionary, from: Vector2, radius: float) -> Array:
	var out: Array = []
	if bucket.is_empty():
		return out
	var ring := int(ceil(radius / float(view._GRID_BUCKET))) + 1
	var cx := floori(from.x / float(view._GRID_BUCKET))
	var cy := floori(from.y / float(view._GRID_BUCKET))
	for dy in range(-ring, ring + 1):
		for dx in range(-ring, ring + 1):
			var arr: Array = bucket.get(Vector2i(cx + dx, cy + dy), [])
			for p: Dictionary in arr:
				out.append(p)
	return out


static func apply_projectile_impact(view, p: Dictionary, defender: TUnit) -> void:
	# Deterministic damage-roll key (Agent #3) — projectile id + target id keyed
	# on the impact tick, so the impact damage matches across lockstep peers.
	var dmg_key: int = SimRand.mix([
		view._sim_tick, int(p.get("pid", 0)), defender.id, view._SALT_PROJ_DMG])
	var attacker_id: int = int(p["attacker_id"])
	if not (attacker_id in view._units):
		# Attacker died mid-flight — still resolve, but skill_mult will be 1.0
		var fake := TUnit.new()
		fake.attack_power = 1.0
		fake.team = int(p["team"])
		view._apply_damage(fake, defender, Projectiles.roll_damage_synthetic(view, p, defender, dmg_key),
			String(p["kind"]))
		return
	var attacker: TUnit = view._units[attacker_id]
	# Synthesize a weapon dict for the bias/dmul lookup
	var fake_w := {
		"damage_mul": float(p["damage_mul"]),
		"bias_capital": float(p["bias_capital"]),
		"bias_fighter": float(p["bias_fighter"]),
		"kind": String(p["kind"]),
	}
	var dmg: float = view._roll_damage(attacker, fake_w, defender, dmg_key)
	if dmg > 0.001:
		view._apply_damage(attacker, defender, dmg, String(p["kind"]))


static func roll_damage_synthetic(view, p: Dictionary, defender: TUnit, roll_key: int) -> float:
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
	return att_roll * view.DAMAGE_SCALE


static func hardpoint_world(view, unit: TUnit, w: Dictionary) -> Vector2:
	var fwd  := Vector2(cos(unit.facing), sin(unit.facing))
	var perp := Vector2(-sin(unit.facing), cos(unit.facing))
	var hx: float = float(w.get("hp_x", 0.0))
	var hy: float = float(w.get("hp_y", 0.0))
	return view._svg_pt(unit.position, fwd, perp, hx, hy)