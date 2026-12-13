class_name CombatResolution
extends RefCounted

# ---------------------------------------------------------------------------
# CombatResolution — resolve a shot (RefactorPlan Phase 4, step 12b).
#
#     const CombatResolution = preload("res://scripts/sim/CombatResolution.gd")
#
# The other half of the step-12 split. scripts/sim/Projectiles.gd owns the
# flight of a thing already fired; this module owns everything from "does this
# hardpoint have a target" to "the defender's hull is lower now":
#
#   * TICK — `update_weapons`, the per-unit hardpoint pass (cooldowns, arcs,
#     target acquisition, trigger pull).
#   * ACQUIRE — `effective_weapon_range`, `gather_weapon_candidates`,
#     `push_weapon_candidate`, `pick_target_from_candidates`, `in_arc`,
#     `weapon_can_fire`, `find_target_for_weapon`.
#   * FIRE — `fire_weapon`, which either spawns a projectile (handing off to
#     Projectiles) or resolves a cannon hit immediately.
#   * RESOLVE — `is_capital_target`, `bias_for_target`, `skill_mult`,
#     `roll_damage`, `apply_cannon_damage`, `apply_damage`.
#
# WHERE THE DEATH PATH WENT: `apply_damage` stops at
# `view._on_unit_killed(attacker, defender)`. That callback — war ledger,
# mission bookkeeping, explosion FX, hangar burn-down — stays on the view by
# design; splitting it out first (commit 6e6b5ab) is what dropped this
# module's `apply_damage` seam from 15 shared members to 5. It is a view
# method, never a module static, and step 16 is expected to take a further
# bite out of it when MissionState lands.
#
# Moved out of TacticalView BYTE-FOR-BYTE — the only edits are the mechanical
# ones listed under TRANSFORMS. No behaviour change is intended, and the
# golden determinism fixture (tests/fixtures/determinism_golden.json) is the
# gate that says so.
#
# NOT PURE. Most functions take the TacticalView as `view` (untyped, the
# pattern FactionBase.gd:69-71 documents) and reach back through it:
#
#   state      _units, _sim_tick, _mission, _mission_time, _tracers, _flashes,
#              _carrier_hit_flash, _relieve_relief_reached, _grid_t0, _grid_t1
#   scratch    _wcand, _wcand_d2, _wcand_n, _wrng — the candidate buffers.
#              They STAY on the view rather than becoming module statics:
#              static mutable state would be shared across TacticalView
#              instances and is exactly the kind of unsynchronized state
#              CLAUDE.md § Multiplayer forbids on a sim path.
#   calls out  _on_unit_killed, _spawn_projectile, _hardpoint_world, _hp_index,
#              _hp_local, _advance_projectiles, _rebuild_unit_grid,
#              _update_visibility, _vis_set_for, _vis_units_for,
#              _broadside_buff_active, _trigger_phantom_veil,
#              _trigger_strike_escape, _check_mission, _move_enemy_wing,
#              _assign_order, _wing_leader, _wing_data_for, _wing_all_dry,
#              _hull_label, _tracer_color, _variant_fx, _notif
#   consts     read off the view (`view.DAMAGE_SCALE`, `view.CANNON_*`,
#              `view.BROADSIDE_*`, `view.CAP_SIEGE_*`, the `_SALT_*` RNG salts)
#              rather than duplicated here — no const moved.
#
# THREE functions are pure and take NO `view`, because an unused parameter
# warns: `in_arc`, `is_capital_target`, `bias_for_target`. The view keeps
# forwarders for all three — `_is_capital_target` in particular has five
# callers.
# `weapon_can_fire` LOOKS pure and is not: its only use of the view is as the
# bare first argument to the `shot_ordnance` trait hook, which a scan for
# `view.` members does not see. A hook argument is a view dependency.
#
# `_broadside_buff_active` is CarrierAuto's, not this module's: see that
# file's OWNERSHIP note. It is called here through the view forwarder, which
# is the unchanged call site step 10 promised step 12 it would inherit.
#
# TacticalView keeps a one-line forwarder for every moved name, so not one
# call site changed — including the test suites that drive `_apply_damage`
# directly (TestFactionLitany, TestFactionLyceum, TestFactionCaveCats,
# TestInsysJump) and `_update_weapons` / `_find_target_for_weapon`
# (TestWeapons, TestAbstractCombat).
#
# TRANSFORMS applied to the moved bodies, and nothing else:
#   1. `func _name(` → `static func name(view, ` (leading underscore dropped,
#      `view` prepended). EXCEPTION: the four pure functions above.
#   2. calls between moved functions lose the underscore and gain `view` as
#      the first argument, QUALIFIED as `CombatResolution.name(...)` — see the
#      `rotate_toward` incident in docs/conventions.md § Reflection on
#      scripts. `in_arc` and `skill_mult` are the two names here shaped like a
#      plausible future Godot global; the qualification is what keeps them
#      safe.
#   3. every other `_identifier` → `view._identifier`.
#   4. every TacticalView const → `view.CONST`, INCLUDING the underscore-
#      prefixed ones (`_SALT_CANNON_HIT`, `_SALT_CANNON_MISS`,
#      `_SALT_CANNON_DMG`, `_SALT_ACE_CRIT`, `_CANNON_BASE_WIDTH`,
#      `_GRID_BUCKET`, `_NO_UNITS`), which rule 3 does not catch.
#   5. `self` → `view` at the six faction-trait hook sites (`shot_ordnance`
#      ×2, `shot_kind`, `outgoing_damage`, `incoming_damage`, `on_kill`).
#   6. `WingOrder.` → `view.WingOrder.` (the enum is TacticalView's), matching
#      WingCombat.gd's rule 4.
#   7. ONE `:=` annotated explicitly — `var muzzle := view._hardpoint_world(…)`
#      cannot infer `Vector2` through an untyped receiver, so it is spelled
#      `var muzzle: Vector2 =`.
# Top-level `var` / `const` declarations that happened to sit between two
# moved functions were NOT moved — they stay on the view and are read as
# `view.X`. Comment text was left untouched, which is why the inverse of
# rules 1-6 above, plus the one annotation, reproduces the original bytes exactly.
#
# DETERMINISM — three hazards, all load-bearing:
#   * `gather_weapon_candidates` fills `_wcand` from the spatial hash in
#     bucket-ring order and `pick_target_from_candidates` breaks ties with a
#     strict `<`. Both the ring order and the strictness are observable: two
#     peers that walk the buckets differently pick different targets from an
#     identical unit set.
#   * Every roll key is built from `_sim_tick`, unit ids and the hardpoint
#     ordinal `_hp_index` — never from a candidate's position in `_wcand`,
#     which is a scratch buffer reused within the tick.
#   * `update_weapons` ticks cooldowns and fires in the SAME pass, so a unit
#     earlier in `_units` can kill a later one before it ever fires. Dictionary
#     insertion order is the firing order; it is part of the contract.
# ---------------------------------------------------------------------------

const TUnit = preload("res://scripts/sim/TUnit.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const Projectiles = preload("res://scripts/sim/Projectiles.gd")



static func update_weapons(view, delta: float) -> void:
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
	for attacker: TUnit in view._units.values():
		if attacker.hull <= 0.0 or attacker.docked:
			continue
		if attacker.weapons.is_empty():
			continue

		# With no live, undocked opposing unit in the sector the gather below
		# returns nothing (it bails on an empty grid, and the fog list is a
		# subset of the grid's members), so nothing can fire: tick cooldowns
		# only. The grid is not rebuilt inside this pass. Quiet sectors and the
		# hub skip every can_fire / range call this way.
		var opp_empty: bool = (view._grid_t1 if attacker.team == 0 else view._grid_t0).is_empty()

		# Pass 1 — tick cooldowns and work out whether anything can fire at all,
		# plus the widest effective reach on the unit (siege / broadside stretch
		# individual weapons, so this is computed per tick). Each ready
		# hardpoint's reach is kept in _wrng for pass 3: siege_until and
		# broadside_until are only written in the command / movement phases and
		# _mission_time does not move during this pass, so it cannot change.
		var ws: Array = attacker.weapons
		var nw: int = ws.size()
		if view._wrng.size() < nw:
			view._wrng.resize(nw)
		var any_ready := false
		var max_rng := 0.0
		for wi: int in nw:
			var w: Dictionary = ws[wi]
			view._wrng[wi] = -1.0
			var cd: float = float(w["cd"])
			if cd > 0.0:
				cd = maxf(0.0, cd - delta)
				w["cd"] = cd
				if cd > 0.0:
					continue
			if opp_empty:
				continue
			if not CombatResolution.weapon_can_fire(view, attacker, w):
				continue
			any_ready = true
			var r: float = CombatResolution.effective_weapon_range(view, attacker, w)
			view._wrng[wi] = r
			max_rng = maxf(max_rng, r)
		if not any_ready:
			continue

		# Pass 2 — one broad-phase gather for the whole unit.
		CombatResolution.gather_weapon_candidates(view, attacker, max_rng)
		if view._wcand_n == 0:
			continue

		# Pass 3 — per-hardpoint narrow phase over the gathered set. can_fire
		# stays LIVE: an earlier hardpoint's shot this pass can drain the shared
		# ammo / missile / torpedo counter.
		for wi: int in nw:
			var w: Dictionary = ws[wi]
			if float(w["cd"]) > 0.0:
				continue
			if not CombatResolution.weapon_can_fire(view, attacker, w):
				continue
			var r: float = view._wrng[wi]
			if r < 0.0:
				r = CombatResolution.effective_weapon_range(view, attacker, w)
			var tgt := CombatResolution.pick_target_from_candidates(view, attacker, w, r)
			if tgt == null:
				continue
			CombatResolution.fire_weapon(view, attacker, w, tgt)


static func effective_weapon_range(view, attacker: TUnit, w: Dictionary) -> float:
	var rng: float = float(w["range"])
	if attacker.siege_until > view._mission_time:
		rng *= view.CAP_SIEGE_RANGE_MUL
	if view._broadside_buff_active(attacker, w):
		rng *= view.BROADSIDE_RANGE_MUL
	return rng


static func gather_weapon_candidates(view, attacker: TUnit, max_rng: float) -> void:
	view._wcand_n = 0
	if max_rng <= 0.0:
		return
	var att_team: int = attacker.team
	var grid: Dictionary = view._grid_t1 if att_team == 0 else view._grid_t0
	if grid.is_empty():
		return
	# Human-commanded units fight through fog of war; AI units (enemies and NPC
	# allies) see everything. Gated on CONTROL, not side: in PvP a human fleet
	# sits on team 1 and must still be fog-limited, or that player shoots
	# through the dark. The set consulted is the ATTACKER's side's.
	var fog_filter: bool = not attacker.ai_controlled and not attacker.is_npc_capital
	var ap := attacker.position
	var max_r2 := max_rng * max_rng

	if fog_filter:
		# A fog-limited attacker can only ever shoot what its SIDE can see, and
		# _update_visibility already built exactly that list — hull/dock
		# filtered, ids resolved. Walking it is strictly less work than walking
		# the spatial hash and then re-testing fog membership per candidate
		# (one Dictionary lookup per candidate, ~14k a tick at match scale).
		for cand: TUnit in view._vis_units_for(att_team):
			# Cloak is rechecked rather than inherited: a Stealth Fighter can
			# pop cloak during the AI pass, after visibility was computed.
			if cand.cloak_until > view._mission_time \
					and cand.cloak_decloak_until <= view._mission_time:
				continue
			var d2v: float = ap.distance_squared_to(cand.position)
			if d2v > max_r2:
				continue
			CombatResolution.push_weapon_candidate(view, cand, d2v)
		return

	# AI attackers (enemies, NPC allies) see through fog, so there is no
	# prebuilt list to reuse — fall back to the spatial hash, which bounds the
	# scan by weapon reach instead of by what anyone can see.
	var radius_buckets: int = int(ceil(max_rng / float(view._GRID_BUCKET))) + 1
	var cx: int = floori(ap.x / float(view._GRID_BUCKET))
	var cy: int = floori(ap.y / float(view._GRID_BUCKET))
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), view._NO_UNITS)
			for cand: TUnit in bucket:
				# hull/dock pre-filtered by _rebuild_unit_grid; recheck guards
				# against same-tick deaths/docks between rebuild and query.
				if cand.hull <= 0.0 or cand.docked:
					continue
				if cand.cloak_until > view._mission_time \
						and cand.cloak_decloak_until <= view._mission_time:
					continue
				var d2: float = ap.distance_squared_to(cand.position)
				if d2 > max_r2:
					continue
				CombatResolution.push_weapon_candidate(view, cand, d2)


static func push_weapon_candidate(view, cand: TUnit, d2: float) -> void:
	if view._wcand_n < view._wcand.size():
		view._wcand[view._wcand_n] = cand
		view._wcand_d2[view._wcand_n] = d2
	else:
		view._wcand.append(cand)
		view._wcand_d2.append(d2)
	view._wcand_n += 1


static func pick_target_from_candidates(view, attacker: TUnit, w: Dictionary, rng: float) -> TUnit:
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
	for i in view._wcand_n:
		var d2: float = view._wcand_d2[i]
		if d2 > rng2 or d2 >= best_d2:
			continue
		var cand: TUnit = view._wcand[i]
		# The gather ran before ANY of this unit's hardpoints fired, and cannons
		# resolve instantly — so an earlier hardpoint may already have killed
		# this candidate. The old per-hardpoint search re-walked the grid and
		# picked that up for free; the shared candidate list has to recheck.
		if cand.hull <= 0.0 or cand.docked:
			continue
		if capital_only and not CombatResolution.is_capital_target(cand):
			continue
		if not CombatResolution.in_arc(af, ap, cand.position, arc_c, arc_h):
			continue
		best_d2 = d2
		best = cand
	return best


static func in_arc(facing: float, from_pos: Vector2, target_pos: Vector2,
		arc_center: float, arc_half: float) -> bool:
	if arc_half >= PI:
		return true
	var diff := target_pos - from_pos
	if diff.length_squared() < 0.001:
		return true
	var rel := wrapf(diff.angle() - facing - arc_center, -PI, PI)
	return absf(rel) <= arc_half


static func weapon_can_fire(view, unit: TUnit, w: Dictionary) -> bool:
	var ord_kind: String = String(w.get("ordnance", "none"))
	if unit.traits != null:   # HOOK shot_ordnance
		ord_kind = unit.traits.shot_ordnance(view, unit, w, ord_kind)
	match ord_kind:
		"ammo":     return unit.ammo > 0
		"missile":  return unit.missiles > 0
		"torpedo":  return unit.torpedoes > 0
		"none":     return true
	return false


static func find_target_for_weapon(view, attacker: TUnit, w: Dictionary) -> TUnit:
	var rng: float   = float(w["range"])
	# Cruiser Siege Mode extends every weapon's effective reach.
	if attacker.siege_until > view._mission_time:
		rng *= view.CAP_SIEGE_RANGE_MUL
	# Player Carrier Auto-Broadside — beam cannons reach further while the
	# posture is active and a beam threat is locked.
	if view._broadside_buff_active(attacker, w):
		rng *= view.BROADSIDE_RANGE_MUL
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
	var fog_set: Dictionary = view._vis_set_for(att_team)
	# Torpedoes are anti-capital ordnance — never spend one on a small-craft
	# target (frigate or larger only).
	var capital_only: bool = String(w.get("kind", "")) == "torpedo"
	# Query the opposite-team bucket grid (rebuilt per-frame in _update_visibility,
	# pre-filtered to live + undocked). Replaces the prior _units.values() walk;
	# at 90+ units × 6 weapons/unit this was the dominant per-frame cost.
	var target_team: int = 1 if att_team == 0 else 0
	var grid: Dictionary = view._grid_t1 if target_team == 1 else view._grid_t0
	if grid.is_empty():
		return null
	var radius_buckets: int = int(ceil(rng / float(view._GRID_BUCKET))) + 1
	var cx: int = floori(ap.x / float(view._GRID_BUCKET))
	var cy: int = floori(ap.y / float(view._GRID_BUCKET))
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
				if cand.cloak_until > view._mission_time \
						and cand.cloak_decloak_until <= view._mission_time:
					continue
				if capital_only and not CombatResolution.is_capital_target(cand):
					continue
				var d2: float = ap.distance_squared_to(cand.position)
				if d2 > rng2:
					continue
				if d2 >= best_d2:
					continue
				if not CombatResolution.in_arc(af, ap, cand.position, arc_c, arc_h):
					continue
				best_d2 = d2
				best = cand
	return best


static func fire_weapon(view, attacker: TUnit, w: Dictionary, target: TUnit) -> void:
	# Frigate Point-Defense Surge: shorter cooldown for the duration of the
	# active window — applied at fire time so subsequent shots cycle faster.
	var cd_next: float = float(w["cd_max"])
	if attacker.surge_until > view._mission_time:
		cd_next *= view.CAP_SURGE_CD_MUL
	if attacker.siege_until > view._mission_time:
		cd_next *= view.CAP_SIEGE_CD_MUL
	# Player Carrier Auto-Broadside — beam cannons reload faster.
	if view._broadside_buff_active(attacker, w):
		cd_next *= view.BROADSIDE_CD_MUL
	w["cd"] = cd_next
	# Cloak decloak-on-fire — firing any weapon while cloaked stamps a brief
	# decloak window. After CLOAK_DECLOAK_DURATION the unit re-cloaks (provided
	# cloak_until hasn't already expired). Only stamp if the unit was actually
	# cloaked at the moment of fire — don't expose a unit that wasn't hidden.
	# Applies to player Stealth Fighter (unit_type == "RECON") and to enemy
	# frigates with Phantom Veil active (unit_type == "frigate", team == 1).
	if attacker.cloak_until > view._mission_time \
			and (attacker.unit_type == "RECON" \
				or (attacker.unit_type == "frigate" and attacker.team == 1)):
		attacker.cloak_decloak_until = view._mission_time + view.CLOAK_DECLOAK_DURATION
	# Drain ordnance counter (cannons declare "none" when uncapped, e.g. capitals)
	var ord_kind: String = String(w.get("ordnance", "none"))
	if attacker.traits != null:   # HOOK shot_ordnance
		ord_kind = attacker.traits.shot_ordnance(view, attacker, w, ord_kind)
	match ord_kind:
		"ammo":    attacker.ammo = maxi(0, attacker.ammo - 1)
		"missile": attacker.missiles = maxi(0, attacker.missiles - 1)
		"torpedo": attacker.torpedoes = maxi(0, attacker.torpedoes - 1)
	# WINCHESTER trigger (player wings only — enemy wings handle dry/RTB in
	# _move_enemy_wing using ai_state, not WingOrder). Aggregated at the wing
	# level: only fires when every live craft of the wing is dry, then RECALL
	# is routed through the leader so followers fall back into formation.
	if attacker.is_wing and not attacker.ai_controlled \
			and view._wing_all_dry(attacker.wing_idx, attacker.team):
		var lead: TUnit = view._wing_leader(attacker.wing_idx, attacker.team)
		if lead != null and lead.order != view.WingOrder.RECALL:
			view._assign_order(lead, view.WingOrder.RECALL)
			view._notif("%s — WINCHESTER, RTB" % view._hull_label(attacker), 3.0)
	# Branch on weapon kind
	var shot: String = String(w["kind"])
	if attacker.traits != null:   # HOOK shot_kind ("" = the faction resolved it)
		shot = attacker.traits.shot_kind(view, attacker, w, target, shot)
	match shot:
		"cannon":
			CombatResolution.apply_cannon_damage(view, attacker, w, target)
		"missile":
			view._spawn_projectile(attacker, w, target, "missile", Weapons.MISSILE_SPEED, Weapons.MISSILE_TTL)
		"torpedo":
			view._spawn_projectile(attacker, w, target, "torpedo", Weapons.TORPEDO_SPEED, Weapons.TORPEDO_TTL)


static func is_capital_target(target: TUnit) -> bool:
	return target.is_carrier or target.is_station or target.is_npc_capital \
		or target.unit_type == "carrier" \
		or target.unit_type == "support_carrier" \
		or target.unit_type == "cruiser" \
		or target.unit_type == "destroyer" \
		or target.unit_type == "frigate" \
		or target.unit_type == "CRUISER" \
		or target.unit_type == "DESTROYER" \
		or target.unit_type == "FRIGATE"


static func bias_for_target(w: Dictionary, target: TUnit) -> float:
	if CombatResolution.is_capital_target(target):
		return float(w.get("bias_capital", 1.0))
	# Wing-class (small craft) target
	if target.is_wing:
		return float(w.get("bias_fighter", 1.0))
	return 1.0


static func skill_mult(view, attacker: TUnit) -> float:
	var wd: WingData = view._wing_data_for(attacker)
	if wd != null and wd.pilot and wd.pilot.is_available():
		return wd.pilot.skill_level / 3.0
	return 1.0


static func roll_damage(view, attacker: TUnit, w: Dictionary, defender: TUnit, roll_key: int) -> float:
	var dmul: float = float(w.get("damage_mul", 1.0))
	# Cruiser Siege Mode boosts every damage roll while anchored.
	if attacker.siege_until > view._mission_time:
		dmul *= view.CAP_SIEGE_DAMAGE_MUL
	# Player Carrier Auto-Broadside — beam cannons hit harder while anchored.
	if view._broadside_buff_active(attacker, w):
		dmul *= view.BROADSIDE_DAMAGE_MUL
	var bias: float = CombatResolution.bias_for_target(w, defender)
	# Deterministic roll (multiplayer Phase 1, Agent #3) — replaces global randf().
	# roll_key is built by the caller from already-synchronized state (tick + ids)
	# so every lockstep peer rolls the same value; preserves the variable-damage feel.
	var roll: float = SimRand.randf_key(roll_key)
	var att_roll: float = roll * attacker.attack_power * CombatResolution.skill_mult(view, attacker) * dmul * bias
	if attacker.traits != null:   # HOOK outgoing_damage
		return attacker.traits.outgoing_damage(view, attacker, w, defender,
			att_roll * view.DAMAGE_SCALE)
	return att_roll * view.DAMAGE_SCALE


static func apply_cannon_damage(view, attacker: TUnit, w: Dictionary, defender: TUnit) -> void:
	var muzzle: Vector2 = view._hardpoint_world(attacker, w)
	# Per-variant FX overlay — heavier mounts and role tints. Stock / unmapped
	# variants fall through to side-coloured 1.0 px tracers. The tracer stores
	# the shooter's team and variant; its colour is picked at draw time
	# (_tracer_color), never here in the sim.
	var variant_id: String = String(w.get("variant_id", ""))
	var fx: Dictionary = view._variant_fx(variant_id)
	var slot_class: String = String(w.get("slot_class", ""))
	var base_w: float = float(view._CANNON_BASE_WIDTH.get(slot_class, 1.0))
	var width: float = base_w * float(fx.get("width_mul", 1.0))
	# Per-shot accuracy roll. Cannons only — missiles/torpedoes do their own
	# proximity + evasion roll in _advance_projectiles. The defender's defense
	# stat (= evasion) subtracts from base hit chance scaled by EVASION_SCALE,
	# so small / agile targets are harder to hit and capitals are easy. VETERAN
	# pilot perk lifts the base. Floor + ceiling preserve residual randomness.
	var evasion: float = defender.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(view, attacker, w, defender, evasion)
	var hit_chance: float = clampf(
		view.CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * view.EVASION_SCALE,
		view.CANNON_HIT_MIN, view.CANNON_HIT_MAX
	)
	# Deterministic per-shot rolls (multiplayer Phase 1, Agent #3). Key on already-
	# synchronized state: sim tick, attacker id, hardpoint index, defender id. The
	# hardpoint index disambiguates simultaneous shots from one attacker the same
	# tick; per-purpose salts keep hit / miss-jitter / crit on independent streams.
	# _hp_index matches the dict by IDENTITY. (Array.find compares Dictionaries
	# by content, so two identical twin mounts used to share one index and roll
	# identical hits and damage.)
	var hp_index: int = view._hp_index(attacker, w)
	var base_key: int = SimRand.mix([view._sim_tick, attacker.id, hp_index, defender.id])
	if not SimRand.chance(SimRand.mix([base_key, view._SALT_CANNON_HIT]), hit_chance):
		# Miss — tracer flies past the target along the muzzle→target vector,
		# overshooting by CANNON_MISS_OVERSHOOT with a small lateral jitter so
		# the near-miss reads visually. No damage, no flash, no hit sound.
		var dir: Vector2 = defender.position - muzzle
		var dist: float = dir.length()
		var fwd: Vector2 = (dir / dist) if dist > 0.001 else Vector2.RIGHT
		var perp: Vector2 = Vector2(-fwd.y, fwd.x)
		var lateral: float = SimRand.randf_range_key(
			SimRand.mix([base_key, view._SALT_CANNON_MISS]),
			-view.CANNON_MISS_LATERAL, view.CANNON_MISS_LATERAL)
		var miss_to: Vector2 = muzzle + fwd * (dist * view.CANNON_MISS_OVERSHOOT) + perp * lateral
		view._tracers.append({
			"from": muzzle, "to": miss_to,
			"ttl": Weapons.TRACER_LIFE, "life": Weapons.TRACER_LIFE,
			"team": attacker.team, "variant_id": variant_id, "width": width,
			"faction": attacker.faction,   # render look only
			# Render only (muzzle flash on the painted gun); never read by the sim.
			"src": attacker.id, "hp": view._hp_local(attacker, muzzle),
		})
		return
	# Hit — roll damage, draw tracer to target, apply.
	var dmg := CombatResolution.roll_damage(view, attacker, w, defender, SimRand.mix([base_key, view._SALT_CANNON_DMG]))
	# ACE_PILOT perk — flat crit chance on cannon hits.
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, view._SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	view._tracers.append({
		"from": muzzle, "to": defender.position,
		"ttl": Weapons.TRACER_LIFE, "life": Weapons.TRACER_LIFE,
		"team": attacker.team, "variant_id": variant_id, "width": width,
		"faction": attacker.faction,   # render look only
		# Render only (muzzle flash on the painted gun); never read by the sim.
		"src": attacker.id, "hp": view._hp_local(attacker, muzzle),
	})
	if dmg > 0.001:
		CombatResolution.apply_damage(view, attacker, defender, dmg)


static func apply_damage(view, attacker: TUnit, defender: TUnit, dmg: float,
		kind: String = "cannon") -> void:
	# HUNTER perk — +30% damage when the target is a capital ship.
	if attacker.perk_hunter and CombatResolution.is_capital_target(defender):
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
	if defender.is_npc_capital and not view._relieve_relief_reached \
			and view._mission and view._mission.mission_type == MissionData.MissionType.RELIEVE:
		dmg *= view.RELIEVE_PRE_ARRIVAL_DR
	if defender.traits != null:   # HOOK incoming_damage
		dmg = defender.traits.incoming_damage(view, attacker, defender, dmg, kind)
	defender.hull -= dmg
	# Any hit counts as being under fire, also one a shield or VETERAN_CREW
	# absorbed in full: CARRIER_JUMP_FIRE_GRACE must not let a shielded carrier
	# jump out while it is being shot.
	defender.last_damaged_mission_time = view._mission_time
	view._flashes.append({"pos": defender.position, "ttl": 0.28})
	if defender.is_carrier and defender.team == 0:
		view._carrier_hit_flash = maxf(view._carrier_hit_flash, 0.45)
		SoundManager.combat_hit()
	# Enemy Frigate Phantom Veil — passive hull trigger. When a live enemy
	# frigate's hull first crosses below PHANTOM_VEIL_THRESHOLD, cloak it for
	# a survival reflex / re-engage window. Once per life — phantom_veil_used
	# latches forever after.
	if defender.team == 1 and defender.unit_type == "frigate" \
			and not defender.phantom_veil_used \
			and defender.hull > 0.0 and defender.hull < view.PHANTOM_VEIL_THRESHOLD:
		view._trigger_phantom_veil(defender)
	# STRIKE primary escape threshold — when the primary's hull first crosses
	# below STRIKE_ESCAPE_HULL, it breaks contact and sprints for the far edge.
	# Latched on strike_runner so it only triggers once per mission; the
	# WITHDRAWING posture sets strike_runner at spawn so this is a no-op for
	# that case (the WITHDRAW fail boundary in _check_mission handles a clean
	# escape from full hull). REPAIRING resets speed to its class default since
	# the posture had pinned it to 0.
	if defender.team == 1 and defender.is_primary_target \
			and not defender.strike_runner \
			and view._mission and view._mission.mission_type == MissionData.MissionType.STRIKE \
			and defender.hull > 0.0 and defender.hull < view.STRIKE_ESCAPE_HULL:
		view._trigger_strike_escape(defender)
	if defender.hull <= 0.0:
		view._on_unit_killed(attacker, defender)