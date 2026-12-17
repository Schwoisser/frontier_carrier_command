extends RefCounted

## Wing-as-flight helpers: per-wing craft queries over _wing_index.

const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Live craft of a wing on the given team. For player wings pass team=0 +
# wing_idx; for enemy carrier-launched wings the (parent_id, wing_idx) pair
# is unique per spawn — wing_idx is set to the parent_id so this lookup
# stays a single key. Returns leader-then-followers in unspecified order;
# callers should pull the leader explicitly via _wing_leader().
# Register a freshly-spawned wing craft (or capital) into _wing_index so the
# O(1) lookup in _wing_craft / _wing_leader can find it. Called from the two
# spawn sites that mint wing TUnits: _spawn_player_craft and _new_enemy_wing.
# Player wings use wing_idx >= 0; enemy wings use unique negative wing_idx
# (assigned in _new_enemy_wing). Capitals share the same path.
func _register_wing_craft(u: TV.TUnit) -> void:
	if not u.is_wing:
		return
	var key := Vector2i(u.team, u.wing_idx)
	var arr: Array = tv._wing_index.get(key, [])
	arr.append(u)
	tv._wing_index[key] = arr


# Mean hull across all live craft of the wing. 0.0 if the wing is wiped.
func _wing_mean_hull(wing_idx: int, team: int) -> float:
	var craft: Array = tv._wing_craft(wing_idx, team)
	if craft.is_empty():
		return 0.0
	var sum := 0.0
	for c: TV.TUnit in craft:
		sum += c.hull
	return sum / float(craft.size())


# Max dock_timer across docked craft of the wing — used as the rearm progress
# anchor when the panel needs to show "wing not yet ready". 0.0 if no docked
# craft remain.
func _wing_max_dock_timer(wing_idx: int, team: int) -> float:
	var craft: Array = tv._wing_craft(wing_idx, team)
	var hi := 0.0
	for c: TV.TUnit in craft:
		if c.docked and c.dock_timer > hi:
			hi = c.dock_timer
	return hi


# Max dock_total across docked craft of the wing — paired with
# _wing_max_dock_timer to drive the rearm progress bar with the correct
# divisor (a damaged wing's dock cycle is longer than REARM_TIME).
func _wing_max_dock_total(wing_idx: int, team: int) -> float:
	var craft: Array = tv._wing_craft(wing_idx, team)
	var hi := 0.0
	for c: TV.TUnit in craft:
		if c.docked and c.dock_total > hi:
			hi = c.dock_total
	return hi


# True iff every live craft of the wing is docked AND finished its dock cycle.
# Used by the LAUNCH button gate so a partial-RTB wing can't relaunch piecemeal.
func _wing_all_ready_to_launch(wing_idx: int, team: int) -> bool:
	var craft: Array = tv._wing_craft(wing_idx, team)
	if craft.is_empty():
		return false
	for c: TV.TUnit in craft:
		if not c.docked or c.dock_timer > 0.0:
			return false
	return true


# True iff every live craft of the wing is dry (no weapon can fire). Used by
# the WINCHESTER auto-RTB.
func _wing_all_dry(wing_idx: int, team: int) -> bool:
	var craft: Array = tv._wing_craft(wing_idx, team)
	if craft.is_empty():
		return false
	for c: TV.TUnit in craft:
		if not tv._wing_is_dry(c):
			return false
	return true
