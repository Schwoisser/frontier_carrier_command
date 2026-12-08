extends RefCounted

## Wing-as-flight helpers: per-wing craft queries over _wing_index.
## Moved out of TacticalView.gd (pure structural refactor). All state stays
## on the view: this helper reads and writes it through `tv`.

const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# ---------------------------------------------------------------------------
# Wing-as-flight helpers — small-craft wings spawn as N craft per WingData
# (FIXED_CRAFT). craft_idx 0 = leader (runs the order machine), >0 = follower
# (formation flight + opportunistic engage). Capitals stay single-craft.
# ---------------------------------------------------------------------------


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


# Initialise per-airframe signature-ability charge counters. Charges live on
# the wing leader (craft_idx == 0) only; followers stay at 0. Hotkey routing
# resolves through _selected_wing_leader, and leader promotion on death does
# NOT copy charges — so the originally-loaded leader is the sole carrier of
# the wing's once-per-sortie ability.
func _init_ability_charges(u: TV.TUnit, type_key: String) -> void:
	if u.craft_idx != 0:
		return
	match type_key:
		"SCOUT":          u.ping_charges  = 1
		"FIGHTER":        u.splits_charges = 1
		"HEAVY_FIGHTER":  u.dive_charges  = 1
		"BOMBER":         u.salvo_charges = 1
		"GUNSHIP":        u.flak_charges  = 1
		"RECON":          u.cloak_charges = 1
		"FRIGATE":        u.surge_charges = 1
		"DESTROYER":      u.salvo_charges = 1
		"CRUISER":        u.siege_charges = 1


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
