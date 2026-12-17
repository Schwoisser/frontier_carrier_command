extends RefCounted

# Tick hardpoints in mount order. Each shot can consume ordnance shared by later mounts.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const Weapons = preload("res://scripts/data/Weapons.gd")

var tv: TV
# Pass-1 effective range per hardpoint index of the current attacker (-1 = not
# computed). Float64 so the reused value is the exact one pass 1 computed.
var _wrng: PackedFloat64Array = PackedFloat64Array()


func _init(view: TV) -> void:
	tv = view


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
			var r: float = tv._targeting._effective_weapon_range(attacker, w)
			_wrng[wi] = r
			max_rng = maxf(max_rng, r)
		if not any_ready:
			continue

		# Pass 2 — one broad-phase gather for the whole unit.
		tv._targeting._gather_weapon_candidates(attacker, max_rng)
		if not tv._targeting.has_candidates():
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
				r = tv._targeting._effective_weapon_range(attacker, w)
			var tgt := tv._targeting._pick_target_from_candidates(attacker, w, r)
			if tgt == null:
				continue
			_fire_weapon(attacker, w, tgt)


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


func _fire_weapon(attacker: TUnit, w: Dictionary, target: TUnit) -> void:
	# Frigate Point-Defense Surge: shorter cooldown for the duration of the
	# active window — applied at fire time so subsequent shots cycle faster.
	var cd_next: float = float(w["cd_max"])
	if attacker.surge_until > tv._mission_time:
		cd_next *= Balance.CAP_SURGE_CD_MUL
	if attacker.siege_until > tv._mission_time:
		cd_next *= Balance.CAP_SIEGE_CD_MUL
	# Player Carrier Auto-Broadside — beam cannons reload faster.
	if tv._tc_move._broadside_buff_active(attacker, w):
		cd_next *= Balance.BROADSIDE_CD_MUL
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
		attacker.cloak_decloak_until = tv._mission_time + Balance.CLOAK_DECLOAK_DURATION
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
			tv._commands._assign_order(lead, TV.WingOrder.RECALL)
			tv._notif("%s — WINCHESTER, RTB" % tv._hull_label(attacker), 3.0)
	# Branch on weapon kind
	var shot: String = String(w["kind"])
	if attacker.traits != null:   # HOOK shot_kind ("" = the faction resolved it)
		shot = attacker.traits.shot_kind(tv, attacker, w, target, shot)
	match shot:
		"cannon":
			tv._damage._apply_cannon_damage(attacker, w, target)
		"missile":
			tv._ordnance._spawn_projectile(attacker, w, target, "missile", Weapons.MISSILE_SPEED, Weapons.MISSILE_TTL)
		"torpedo":
			tv._ordnance._spawn_projectile(attacker, w, target, "torpedo", Weapons.TORPEDO_SPEED, Weapons.TORPEDO_TTL)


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


# World-space hardpoint position for tracer/projectile spawn.
func _hardpoint_world(unit: TUnit, w: Dictionary) -> Vector2:
	var fwd  := Vector2(cos(unit.facing), sin(unit.facing))
	var perp := Vector2(-sin(unit.facing), cos(unit.facing))
	var hx: float = float(w.get("hp_x", 0.0))
	var hy: float = float(w.get("hp_y", 0.0))
	return tv._svg_pt(unit.position, fwd, perp, hx, hy)
