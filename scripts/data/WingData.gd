class_name WingData
extends Resource

enum WingType { SCOUT, FIGHTER, HEAVY_FIGHTER, BOMBER, GUNSHIP, SHUTTLE, RECON, FRIGATE, DESTROYER, CRUISER }

# Bay slots consumed by each wing type (capitals fly alongside the carrier and
# don't consume hangar bays — see ESCORT_SLOTS).
const BAY_SLOTS: Dictionary = {
	WingType.SCOUT:        1,
	WingType.FIGHTER:      1,
	WingType.HEAVY_FIGHTER: 2,
	WingType.BOMBER:       2,
	WingType.GUNSHIP:      2,
	WingType.SHUTTLE:      1,
	WingType.RECON:        1,
	WingType.FRIGATE:      0,
	WingType.DESTROYER:    0,
	WingType.CRUISER:      0,
}

# Escort slots consumed by capital wings (separate budget from bays).
const ESCORT_SLOTS: Dictionary = {
	WingType.FRIGATE:      1,
	WingType.DESTROYER:    2,
	WingType.CRUISER:      3,
}

# Starting craft count range [min, max]
const STARTING_CRAFT: Dictionary = {
	WingType.SCOUT:        [2, 3],
	WingType.FIGHTER:      [3, 5],
	WingType.HEAVY_FIGHTER: [2, 4],
	WingType.BOMBER:       [2, 3],
	WingType.GUNSHIP:      [2, 4],
	WingType.SHUTTLE:      [1, 2],
	WingType.RECON:        [2, 3],
	WingType.FRIGATE:      [1, 1],
	WingType.DESTROYER:    [1, 1],
	WingType.CRUISER:      [1, 1],
}

@export var wing_type: WingType = WingType.FIGHTER
@export var pilot: PilotData = null
@export var craft_count: int = 3       # current operational craft
@export var max_craft: int = 3         # cap; shrinks permanently with heavy losses
@export var bay_index: int = 0         # which bay slot on the carrier (0-based)

# 0 = current, 1 = outdated, 2 = obsolete
@export var model_variant: int = 0

# ── Armory ─────────────────────────────────────────────────────────────────
# weapon_choices: one variant id per hardpoint, indexing into WEAPON_VARIANTS
#   in scripts/data/Weapons.gd (e.g. ["RAILGUN","CLUSTER","HEAVY","AUTO_CANNON"]).
#   Empty array = use stock variant for every slot. _populate_weapons() reads
#   this and applies stat overrides on the base WEAPONS_TABLE entry.
# mods: 0–2 ids from MOD_DEFS (scripts/data/Weapons.gd). Reusable; the same mod can
#   be unequipped and re-slotted on a different wing. Capped at MAX_MOD_SLOTS.
@export var weapon_choices: Array = []
@export var mods: Array           = []

const MAX_MOD_SLOTS := 2


func is_capital() -> bool:
	return wing_type == WingType.FRIGATE \
		or wing_type == WingType.DESTROYER \
		or wing_type == WingType.CRUISER


func bay_slots_used() -> int:
	return BAY_SLOTS.get(wing_type, 1)


func escort_slots_used() -> int:
	return ESCORT_SLOTS.get(wing_type, 0)


func stats_modifier() -> float:
	match model_variant:
		0: return 1.0
		1: return 0.8
		2: return 0.6
	return 1.0


func apply_losses(lost: int) -> void:
	craft_count = maxi(0, craft_count - lost)
	# Permanent cap reduction for severe losses
	if lost >= 2:
		max_craft = maxi(1, max_craft - 1)


func replenish(replacement_rate: float) -> void:
	# Called at base; replacement_rate 0.0–1.0 scales how many craft are restored
	var possible := max_craft - craft_count
	var restored := int(possible * replacement_rate)
	craft_count = mini(max_craft, craft_count + restored)


func is_operational() -> bool:
	return craft_count > 0 and pilot != null and pilot.is_available()


func type_label() -> String:
	match wing_type:
		WingType.SCOUT:         return "Scout"
		WingType.FIGHTER:       return "Fighter"
		WingType.HEAVY_FIGHTER: return "Heavy Fighter"
		WingType.BOMBER:        return "Bomber"
		WingType.GUNSHIP:       return "Gunship"
		WingType.SHUTTLE:       return "Shuttle"
		WingType.RECON:         return "Stealth Fighter"
		WingType.FRIGATE:       return "Frigate"
		WingType.DESTROYER:     return "Destroyer"
		WingType.CRUISER:       return "Cruiser"
	return "Unknown"


func model_label() -> String:
	match model_variant:
		0: return "Current"
		1: return "Outdated"
		2: return "Obsolete"
	return "Unknown"


func summary() -> String:
	var pilot_str := pilot.callsign if pilot else "NO PILOT"
	return "[Bay %d] %s (%s) %d/%d craft — pilot: %s" % [
		bay_index, type_label(), model_label(),
		craft_count, max_craft, pilot_str
	]
