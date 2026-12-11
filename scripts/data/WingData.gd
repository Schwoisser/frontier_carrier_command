class_name WingData
extends Resource

const Factions = preload("res://scripts/data/Factions.gd")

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

# Fixed craft count per airframe. Small craft fly as flights of 5; capitals are
# single hulls. There is no per-wing capacity upgrade — refill in the shop is
# the only way to restore losses.
const FIXED_CRAFT: Dictionary = {
	WingType.SCOUT:        5,
	WingType.FIGHTER:      5,
	WingType.HEAVY_FIGHTER: 5,
	WingType.BOMBER:       5,
	WingType.GUNSHIP:      5,
	WingType.SHUTTLE:      5,
	WingType.RECON:        5,
	WingType.FRIGATE:      1,
	WingType.DESTROYER:    1,
	WingType.CRUISER:      1,
}

@export var wing_type: WingType = WingType.FIGHTER
@export var pilot: PilotData = null
@export var craft_count: int = 5       # current operational craft
@export var max_craft: int = 5         # airframe-fixed cap; matches FIXED_CRAFT[wing_type]
@export var bay_index: int = 0         # which bay slot on the carrier (0-based)

# Factions.Id of the hull (specs/factions.md §3). Stamped when the wing is
# built or bought, from its commander's faction; persisted. It decides the
# wing's name, numbers, weapons and traits — the role stays `wing_type`.
@export var faction: int = 0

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

# ── Per-mission flags (NOT persisted) ──────────────────────────────────────
# Iron Gut (rank-5 pilot perk) consumes one wing-loss-into-WOUNDED downgrade
# per mission. Lives on WingData so the flag survives RTB+relaunch (TUnit
# fields are preserved across relaunch today, but anchoring the flag here
# makes the per-mission lifecycle explicit and decouples it from the TUnit).
# Reset to false at mission spawn in TacticalView._spawn_wings(); never
# serialised by SaveManager — Iron Gut is per-mission, not campaign-state.
var mission_iron_gut_used: bool = false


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


func replenish(replacement_rate: float) -> void:
	# Called at base; replacement_rate 0.0–1.0 scales how many craft are restored
	var possible := max_craft - craft_count
	var restored := int(possible * replacement_rate)
	craft_count = mini(max_craft, craft_count + restored)


func is_operational() -> bool:
	return craft_count > 0 and pilot != null and pilot.is_available()


# Roster role key of the airframe ("HEAVY_FIGHTER") — the key of WING_STATS,
# Weapons.* and Factions rosters.
func role_key() -> String:
	return String(WingType.keys()[wing_type])


# Wing tag letter, grouped by role: A scouts, B fighters, C bombers, S shuttles,
# E capitals. Keyed on the WingType ENUM, never on a display string — type_label()
# returns the faction's hull name ("Claw", "Lancet", "Acolyte"), which no English
# string table can match, and matching one is what made every non-Federation wing
# tag as "W" in the debrief.
const TAG_LETTER: Dictionary = {
	WingType.SCOUT:         "A",
	WingType.RECON:         "A",
	WingType.FIGHTER:       "B",
	WingType.HEAVY_FIGHTER: "B",
	WingType.BOMBER:        "C",
	WingType.GUNSHIP:       "C",
	WingType.SHUTTLE:       "S",
	WingType.FRIGATE:       "E",
	WingType.DESTROYER:     "E",
	WingType.CRUISER:       "E",
}


# The wing's tag as the player reads it — the SAME string in the tactical hangar
# panel and in the debrief roster. Both used to compute it separately, with two
# different letter schemes, so a bomber was "C3" in combat and "D4" afterwards.
func tag() -> String:
	return "%s%d" % [String(TAG_LETTER.get(wing_type, "W")), bay_index + 1]


# The hull's name as the player reads it: its faction's name for the role
# ("Fighter" for the Federation, "Claw" for the Cave Cats).
func type_label() -> String:
	if wing_type == WingType.SHUTTLE:
		return "Shuttle"   # no faction rosters a shuttle
	return Factions.hull_name(faction, role_key())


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
