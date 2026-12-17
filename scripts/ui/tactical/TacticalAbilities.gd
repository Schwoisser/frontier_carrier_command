extends RefCounted

# Wing stances, automatic ability triggers and timed combat boosts.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Expire any active speed boost whose burn window has elapsed. Used by
# the Heavy Fighter Dive Boost and the enemy Frigate Phantom Veil — both
# stash their reset deadline in dive_until.
func _tick_ability_decay() -> void:
	for unit: TV.TUnit in tv._units.values():
		if unit.speed_mul > 1.0 and unit.dive_until > 0.0 and tv._mission_time >= unit.dive_until:
			unit.speed_mul = 1.0
			unit.dive_until = -1.0
		# Fighter Split-S decay — restore baseline speed and turn_rate when the
		# 2.5 s window expires. Stamped by _try_passive_split_s.
		if unit.splits_until > 0.0 and tv._mission_time >= unit.splits_until:
			unit.splits_until = -1.0
			unit.speed_mul = 1.0
			unit.turn_rate = unit.turn_rate / Balance.FIGHTER_SPLITS_TURN_MUL


# Per-wing stance helpers. Stances default to ON — passive AI triggers read
# `_stance_on(unit, "AUTO-SALVO")` and bail when the player has flipped it off.
# Per-unit agents register their stance keys at spawn (or first use); the
# inspect tooltip auto-renders any registered key.
func _stance_on(unit: TV.TUnit, key: String) -> bool:
	return bool(unit.stance.get(key, true))


func _stance_toggle(unit: TV.TUnit, key: String) -> void:
	unit.stance[key] = not _stance_on(unit, key)
	tv.queue_redraw()
