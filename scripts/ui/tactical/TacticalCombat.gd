extends RefCounted

# Wing engagement, target preferences and survival checks.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Sole-survivor predicate: true if `wing` is the only living craft of its
# wing_idx on its team. Enemy small-craft wings always launch as a flight of
# 5 (`craft_n := 5` in _new_enemy_wing), so the "launched with >= 3" gate
# from the plan is trivially satisfied — we just need a one-pass live count.
func _wing_is_last_survivor(wing: TV.TUnit) -> bool:
	var live := 0
	for u: TV.TUnit in tv._units.values():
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
func _count_visible_attackers(wing: TV.TUnit) -> int:
	var n := 0
	for u: TV.TUnit in tv._units.values():
		if u.team == wing.team or u.hull <= 0.0 or u.docked:
			continue
		if u.target_id == wing.id or u.strike_target_id == wing.id:
			n += 1
	return n


func _attack_pick_target(wing: TV.TUnit) -> TV.TUnit:
	var tgt: TV.TUnit = null
	if wing.unit_type == "BOMBER":
		tgt = tv._bomber_pick_capital(wing.position, wing.team)
	if tgt == null:
		tgt = tv._sensors._nearest_visible_enemy(wing.position, Balance.ATTACK_PREFER_TYPES, wing.team)
	if tgt == null:
		tgt = tv._sensors._nearest_visible_enemy(wing.position, [], wing.team)
	return tgt
