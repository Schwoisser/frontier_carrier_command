extends "res://scripts/data/factions/FactionBase.gd"

# Cave Cats (CAT) — ambush brawlers. Spec: specs/factions.md §1.2.
#
# Fast, short-sighted, thin-hulled craft that hit hard at knife range. Almost no
# guided weapons: small craft carry guns only and the Maul swaps torpedoes for
# unguided rockets.
#
# DATA   — DEFAULTS / HULLS below: every number of the eight hulls.
# TRAITS — the hooks at the bottom: pounce, blood scent, rockets, weak point
#          defence, no PD curtain, no Long Lance Salvo, engagement postures.
#
# Per-craft trait state (u.fstate, hashed):
#   "pounce"       float  seconds of pounce boost left
#   "pounce_cd"    float  seconds until this craft may pounce again
#   "pounce_speed" float  the craft's speed before the boost (restored after)
#   "scent"        int    blood-scent kills banked since the craft last docked

const Factions = preload("res://scripts/data/Factions.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")

const ID: int = Factions.Id.CAVE_CATS

# ── Trait numbers (spec §1.2, first-pass) ───────────────────────────────────

# Fastest small craft.
const SMALL_CRAFT_SPEED_MUL: float = 1.15
const SMALL_CRAFT_TURN_MUL: float = 1.10
# Claws — every cannon of the faction.
const CLAW_DAMAGE_MUL: float = 1.35
const CLAW_RANGE_MUL: float = 0.75
# Thin hulls, short sensors — every ship.
const HULL_MUL: float = 0.80
const DETECT_MUL: float = 0.80
# Dark-sight — every ship reveals cloaked units inside this range.
const DARK_SIGHT_RANGE: float = 450.0
# Pounce — small craft only. A craft commits while it is between the two ranges
# from its target: never from inside MIN (the spec's gate), and not from beyond
# MAX, where the 2.5 s would burn out long before it reached gun range.
const POUNCE_MIN_RANGE: float = 600.0
const POUNCE_MAX_RANGE: float = 750.0
const POUNCE_SPEED_MUL: float = 1.5
const POUNCE_DAMAGE_MUL: float = 1.5
const POUNCE_DURATION: float = 2.5
const POUNCE_COOLDOWN: float = 12.0     # counted from the start of the pounce
# Blood scent — per wing, until the craft docks.
const BLOOD_SCENT_PER_KILL: float = 0.08
const BLOOD_SCENT_MAX: float = 0.40
# Weak point defence — capital fire against small craft, and the intercept
# chance of any point-defence bubble a Cave Cats hull projects.
const PD_FIRE_MUL: float = 0.6
# Rockets — the Maul's (and the Fang's single) unguided capital-killer.
const ROCKET_RANGE: float = 320.0
const ROCKET_SPEED: float = 420.0
const ROCKET_TTL: float = 1.4
const ROCKET_CD: float = 3.0
const ROCKET_DAMAGE_MUL: float = 1.1
const ROCKET_BIAS_CAPITAL: float = 1.6
# Hull-specific stat multipliers that the spec only words ("faster than a
# Federation carrier", "fast raider", brawlers that have to close).
const DEN_SHIP_SPEED_MUL: float = 1.30
const DEN_SHIP_ACCEL_MUL: float = 1.20
const PROWLER_SPEED_MUL: float = 1.20
const PROWLER_ACCEL_MUL: float = 1.20
const BRAWLER_SPEED_MUL: float = 1.10
# The Pride Ship circles its target beam-on, just inside the reach of its
# broadside: the ring and the break-away distance are fractions of the longest
# beam gun it mounts, so an armory variant that changes the reach moves the ring.
const PRIDE_SHIP_RING_FRAC: float = 0.90
const PRIDE_SHIP_BREAK_FRAC: float = 0.40

const TRAITS: Dictionary = {
	"small_craft_speed_mul": SMALL_CRAFT_SPEED_MUL,
	"small_craft_turn_mul": SMALL_CRAFT_TURN_MUL,
	"claw_damage_mul": CLAW_DAMAGE_MUL,
	"claw_range_mul": CLAW_RANGE_MUL,
	"hull_mul": HULL_MUL,
	"detect_mul": DETECT_MUL,
	"dark_sight_range": DARK_SIGHT_RANGE,
	"pounce_min_range": POUNCE_MIN_RANGE,
	"pounce_max_range": POUNCE_MAX_RANGE,
	"pounce_speed_mul": POUNCE_SPEED_MUL,
	"pounce_damage_mul": POUNCE_DAMAGE_MUL,
	"pounce_duration": POUNCE_DURATION,
	"pounce_cooldown": POUNCE_COOLDOWN,
	"blood_scent_per_kill": BLOOD_SCENT_PER_KILL,
	"blood_scent_max": BLOOD_SCENT_MAX,
	"pd_fire_mul": PD_FIRE_MUL,
	"rocket_range": ROCKET_RANGE,
	"rocket_speed": ROCKET_SPEED,
	"rocket_ttl": ROCKET_TTL,
	"rocket_cd": ROCKET_CD,
	"rocket_damage_mul": ROCKET_DAMAGE_MUL,
	"rocket_bias_capital": ROCKET_BIAS_CAPITAL,
	"den_ship_speed_mul": DEN_SHIP_SPEED_MUL,
	"den_ship_accel_mul": DEN_SHIP_ACCEL_MUL,
	"prowler_speed_mul": PROWLER_SPEED_MUL,
	"prowler_accel_mul": PROWLER_ACCEL_MUL,
	"brawler_speed_mul": BRAWLER_SPEED_MUL,
	"pride_ship_ring_frac": PRIDE_SHIP_RING_FRAC,
	"pride_ship_break_frac": PRIDE_SHIP_BREAK_FRAC,
}

# fstate keys.
const K_POUNCE: String = "pounce"
const K_POUNCE_CD: String = "pounce_cd"
const K_POUNCE_SPEED: String = "pounce_speed"
const K_SCENT: String = "scent"

# Wing types that pounce.
const POUNCERS: Array = ["SCOUT", "FIGHTER", "HEAVY_FIGHTER", "BOMBER"]

# ── Hull data ───────────────────────────────────────────────────────────────

# Under every hull: thin hull, short sensors, claws on every cannon, dark-sight.
# Cannon ranges in the lists below are written at Federation scale; the claw
# multiplier shortens them.
const DEFAULTS: Dictionary = {
	"hull_mul": HULL_MUL,
	"stat_mul": {"detect_range": DETECT_MUL},
	"weapon_mul": {"cannon": {"damage_mul": CLAW_DAMAGE_MUL, "range": CLAW_RANGE_MUL}},
	"cloak_reveal_range": DARK_SIGHT_RANGE,
}

const _SMALL_STATS: Dictionary = {
	"speed": SMALL_CRAFT_SPEED_MUL, "turn_rate": SMALL_CRAFT_TURN_MUL}

# Weak point defence: capital guns and racks do less to small craft.
const _WEAK_PD: Dictionary = {
	"cannon": {"bias_fighter": PD_FIRE_MUL},
	"missile": {"bias_fighter": PD_FIRE_MUL},
}

# An unguided rocket pod. It is a "torpedo" to the sim (capital targets only,
# drains the torpedo pool, fires in the bomber salvo, can be shot down by point
# defence), but shot_kind() launches it fast, short-lived and with no homing.
# This one (the Fang's) sits on the Fang's painted nose gun.
const _ROCKET: Dictionary = {
	"kind": "torpedo", "ordnance": "torpedo", "rocket": true,
	"arc_center": 0.0, "arc_half": Weapons.ARC_NARROW,
	"range": ROCKET_RANGE, "cd_max": ROCKET_CD,
	"damage_mul": ROCKET_DAMAGE_MUL, "bias_capital": ROCKET_BIAS_CAPITAL,
	"torpedo_turn_mul": 0.0, "hp_y": -18.0,
}
# The Maul's pods sit on its two painted bow guns, two pods each.
const _ROCKET_PORT: Dictionary = {
	"kind": "torpedo", "ordnance": "torpedo", "rocket": true,
	"arc_center": 0.0, "arc_half": Weapons.ARC_NARROW,
	"range": ROCKET_RANGE, "cd_max": ROCKET_CD,
	"damage_mul": ROCKET_DAMAGE_MUL, "bias_capital": ROCKET_BIAS_CAPITAL,
	"torpedo_turn_mul": 0.0, "hp_x": -10.0, "hp_y": -16.0,
}
const _ROCKET_STBD: Dictionary = {
	"kind": "torpedo", "ordnance": "torpedo", "rocket": true,
	"arc_center": 0.0, "arc_half": Weapons.ARC_NARROW,
	"range": ROCKET_RANGE, "cd_max": ROCKET_CD,
	"damage_mul": ROCKET_DAMAGE_MUL, "bias_capital": ROCKET_BIAS_CAPITAL,
	"torpedo_turn_mul": 0.0, "hp_x": 10.0, "hp_y": -16.0,
}

# Whisker — light interceptor. Twin nose guns, no missile rack.
const _WHISKER: Array = [
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 230.0, "cd_max": 0.40, "damage_mul": 0.45, "bias_fighter": 1.2, "hp_x": 0.0, "hp_y": -12.5},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 230.0, "cd_max": 0.40, "damage_mul": 0.45, "bias_fighter": 1.2, "hp_x": 0.0, "hp_y": -12.5},
]

# Claw — dogfighter. The Federation four-gun battery without the missile rack.
const _CLAW: Array = [
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 260.0, "cd_max": 0.35, "damage_mul": 0.45, "hp_x": -1.5, "hp_y": -14.5},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 260.0, "cd_max": 0.35, "damage_mul": 0.45, "hp_x": 1.5, "hp_y": -14.5},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -1.5, "hp_y": -14.5},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 1.5, "hp_y": -14.5},
]

# Fang — pounce striker. Six forward guns, one rocket pod, twin tail guns.
const _FANG: Array = [
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -2.5, "hp_y": -12.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 2.5, "hp_y": -12.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -2.5, "hp_y": -12.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 2.5, "hp_y": -12.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 350.0, "cd_max": 0.70, "damage_mul": 0.85, "bias_capital": 1.4, "hp_x": 0.0, "hp_y": -18.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 350.0, "cd_max": 0.70, "damage_mul": 0.85, "bias_capital": 1.4, "hp_x": 0.0, "hp_y": -18.0},
	_ROCKET,
	{"kind": "cannon", "ordnance": "ammo", "arc_center": PI, "arc_half": Weapons.ARC_REAR, "range": 240.0, "cd_max": 0.7, "damage_mul": 0.4, "hp_x": -2.0, "hp_y": 4.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": PI, "arc_half": Weapons.ARC_REAR, "range": 240.0, "cd_max": 0.7, "damage_mul": 0.4, "hp_x":  2.0, "hp_y": 4.0},
]

# Maul — rocket gunboat. Four forward guns, four rocket pods, three turrets.
const _MAUL: Array = [
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -10.0, "hp_y": -16.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 10.0, "hp_y": -16.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -10.0, "hp_y": -16.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 10.0, "hp_y": -16.0},
	_ROCKET_PORT, _ROCKET_STBD, _ROCKET_PORT, _ROCKET_STBD,
	{"kind": "cannon", "ordnance": "ammo", "arc_center": PI, "arc_half": Weapons.ARC_REAR, "range": 240.0, "cd_max": 0.7, "damage_mul": 0.4, "hp_x": 0.0, "hp_y": 5.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": -PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 240.0, "cd_max": 0.7, "damage_mul": 0.4, "hp_x": -10.0, "hp_y": -16.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center":  PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 240.0, "cd_max": 0.7, "damage_mul": 0.4, "hp_x": 10.0, "hp_y": -16.0},
]

# Prowler — fast raider. Twin bow guns, a stern gun and one short AA rack (the
# faction's "almost" in "almost no guided weapons"). The rack is no longer
# ranged than the bow guns, so the hull closes to gun range.
const _PROWLER: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_QUARTER, "range": 620.0, "cd_max": 0.9, "damage_mul": 0.55, "bias_fighter": 1.3, "hp_x": -7.5, "hp_y": -11.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_QUARTER, "range": 620.0, "cd_max": 0.9, "damage_mul": 0.55, "bias_fighter": 1.3, "hp_x": 7.5, "hp_y": -11.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI, "arc_half": Weapons.ARC_QUARTER, "range": 560.0, "cd_max": 1.0, "damage_mul": 0.45, "bias_fighter": 1.3, "hp_x": -7.5, "hp_y": 0.0},
	{"kind": "missile", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_OMNI, "range": 460.0, "cd_max": 4.0, "damage_mul": 1.0, "bias_fighter": 1.5, "hp_x": 7.5, "hp_y": 0.0},
]

# Ravager — gun brawler. Twin fixed bow guns and three turrets that bear all
# round, so it keeps firing in a turning fight at point-blank. No torpedo tubes.
const _RAVAGER: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_QUARTER, "range": 700.0, "cd_max": 0.85, "damage_mul": 0.60, "bias_capital": 1.2, "hp_x": -23.5, "hp_y": -41.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_QUARTER, "range": 700.0, "cd_max": 0.85, "damage_mul": 0.60, "bias_capital": 1.2, "hp_x": 23.5, "hp_y": -41.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_OMNI, "range": 700.0, "cd_max": 0.85, "damage_mul": 0.50, "hp_x": -22.0, "hp_y": -34.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_OMNI, "range": 700.0, "cd_max": 0.85, "damage_mul": 0.50, "hp_x": 22.0, "hp_y": -34.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_OMNI, "range": 700.0, "cd_max": 0.85, "damage_mul": 0.50, "hp_x": -20.5, "hp_y": -24.5},
]

# Pride Ship — broadside brawler. Three heavy guns on each beam, a medium gun
# fore and aft, no missile racks.
const _PRIDE_SHIP: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": -20.5, "hp_y": -26.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": -20.5, "hp_y": -7.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": -20.5, "hp_y": 11.5},
	{"kind": "cannon", "ordnance": "none", "arc_center":  PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": 20.5, "hp_y": -26.5},
	{"kind": "cannon", "ordnance": "none", "arc_center":  PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": 20.5, "hp_y": -7.5},
	{"kind": "cannon", "ordnance": "none", "arc_center":  PI / 2, "arc_half": Weapons.ARC_BROAD, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": 20.5, "hp_y": 11.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_QUARTER, "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": -20.5, "hp_y": -17.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI, "arc_half": Weapons.ARC_QUARTER, "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": 20.5, "hp_y": 21.0},
]

# Den Ship — forward-heavy carrier. Twin bow guns, a light gun on each beam,
# nothing aft. Used for the commander carrier, the NPC carrier and the support
# carrier alike.
const _DEN_SHIP: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_QUARTER, "range": 720.0, "cd_max": 1.3, "damage_mul": 0.65, "hp_x": -26.5, "hp_y": -92.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_QUARTER, "range": 720.0, "cd_max": 1.3, "damage_mul": 0.65, "hp_x": 26.5, "hp_y": -92.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2, "arc_half": Weapons.ARC_QUARTER, "range": 640.0, "cd_max": 1.5, "damage_mul": 0.35, "hp_x": -26.5, "hp_y": -92.5},
	{"kind": "cannon", "ordnance": "none", "arc_center":  PI / 2, "arc_half": Weapons.ARC_QUARTER, "range": 640.0, "cd_max": 1.5, "damage_mul": 0.35, "hp_x": 26.5, "hp_y": -92.5},
]

const HULLS: Dictionary = {
	"CARRIER": {
		"stat_mul": {"speed": DEN_SHIP_SPEED_MUL, "accel": DEN_SHIP_ACCEL_MUL,
			"turn_rate": SMALL_CRAFT_TURN_MUL},
		"weapons": _DEN_SHIP,
		"weapon_mul": _WEAK_PD,
	},
	"SCOUT": {
		"stat_mul": _SMALL_STATS,
		"weapons": _WHISKER,
		"ordnance": [0, 24, 0],
		"slot_classes": ["L_CANNON", "L_CANNON"],
	},
	"FIGHTER": {
		"stat_mul": _SMALL_STATS,
		"weapons": _CLAW,
		"ordnance": [0, 60, 0],
		"slot_classes": ["L_CANNON", "L_CANNON", "M_CANNON", "M_CANNON"],
	},
	"HEAVY_FIGHTER": {
		"stat_mul": _SMALL_STATS,
		"weapons": _FANG,
		"ordnance": [0, 96, 2],
		"slot_classes": ["M_CANNON", "M_CANNON", "M_CANNON", "M_CANNON",
			"H_CANNON", "H_CANNON", "TORPEDO", "L_CANNON", "L_CANNON"],
	},
	"BOMBER": {
		"stat_mul": _SMALL_STATS,
		"weapons": _MAUL,
		"ordnance": [0, 56, 12],
		"slot_classes": ["M_CANNON", "M_CANNON", "M_CANNON", "M_CANNON",
			"TORPEDO", "TORPEDO", "TORPEDO", "TORPEDO",
			"L_CANNON", "L_CANNON", "L_CANNON"],
	},
	"FRIGATE": {
		"stat_mul": {"speed": PROWLER_SPEED_MUL, "accel": PROWLER_ACCEL_MUL,
			"turn_rate": SMALL_CRAFT_TURN_MUL},
		"weapons": _PROWLER,
		"weapon_mul": _WEAK_PD,
		"slot_classes": ["CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT",
			"CAP_MISSILE"],
	},
	"DESTROYER": {
		"stat_mul": {"speed": BRAWLER_SPEED_MUL},
		"weapons": _RAVAGER,
		"weapon_mul": _WEAK_PD,
		"slot_classes": ["CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM",
			"CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM"],
	},
	"CRUISER": {
		"stat_mul": {"speed": BRAWLER_SPEED_MUL},
		"weapons": _PRIDE_SHIP,
		"weapon_mul": _WEAK_PD,
		"slot_classes": ["CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY",
			"CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY",
			"CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM"],
	},
}

# How a commander's Cave Cats hull closes on its target, where the Federation
# posture of the role does not fit (see TacticalView.ENGAGE_PROFILE). An empty
# profile is plain pursuit: fly through the target and come around.
#   Whisker    — a gun interceptor, not a stand-off spotter.
#   Ravager    — has no torpedo lane to hold; it brawls.
#   Pride Ship — circles beam-on inside broadside range (see engage_profile).
const ENGAGE: Dictionary = {
	"SCOUT": {},
	"DESTROYER": {},
}


func faction_id() -> int:
	return ID


func hulls() -> Dictionary:
	return HULLS


func defaults() -> Dictionary:
	return DEFAULTS


func trait_constants() -> Dictionary:
	return TRAITS


# ── Sim hooks ───────────────────────────────────────────────────────────────

# No PD curtain on a Den Ship; no Long Lance Salvo on a Ravager (it has no
# tubes — this also clears the charge a Crash Reload captain would add).
func on_spawn(_view, u: TUnitScript) -> void:
	if u.is_carrier:
		u.pd_bubble_charges = 0
	if u.unit_type == "DESTROYER":
		u.salvo_charges = 0


# Run down the pounce boost and its cooldown.
func on_tick(view, dt: float) -> void:
	for u in view._units.values():
		if u.faction != ID or u.fstate.is_empty():
			continue
		var fs: Dictionary = u.fstate
		if fs.has(K_POUNCE):
			var left: float = float(fs[K_POUNCE]) - dt
			if left > 0.0:
				fs[K_POUNCE] = left
			else:
				u.speed = float(fs.get(K_POUNCE_SPEED, u.speed))
				fs.erase(K_POUNCE)
				fs.erase(K_POUNCE_SPEED)
		if fs.has(K_POUNCE_CD):
			var cd: float = float(fs[K_POUNCE_CD]) - dt
			if cd > 0.0:
				fs[K_POUNCE_CD] = cd
			else:
				fs.erase(K_POUNCE_CD)


# Pounce. A small craft that is engaging a target and is off cooldown starts a
# pounce once it is inside the commit window (MIN < distance <= MAX). When a
# wing leader pounces, each of its craft that is ready and still beyond MIN
# joins, so the flight stays together.
func on_engage(view, u: TUnitScript, target: TUnitScript) -> void:
	if not POUNCERS.has(u.unit_type):
		return
	if not _try_pounce(view, u, target, POUNCE_MAX_RANGE):
		return
	if u.craft_idx == 0:
		for c in view._wing_craft(u.wing_idx, u.team):
			if c != u:
				_try_pounce(view, c, target, INF)


func _try_pounce(view, c, target, max_range: float) -> bool:
	if c.docked or c.hull <= 0.0 or c.fstate.has(K_POUNCE_CD):
		return false
	var d2: float = c.position.distance_squared_to(target.position)
	if d2 <= POUNCE_MIN_RANGE * POUNCE_MIN_RANGE or d2 > max_range * max_range:
		return false
	c.fstate[K_POUNCE] = POUNCE_DURATION
	c.fstate[K_POUNCE_CD] = POUNCE_COOLDOWN
	c.fstate[K_POUNCE_SPEED] = float(c.speed)
	c.speed = float(c.speed) * POUNCE_SPEED_MUL
	_pounce_cue(view, c)
	return true


# Cosmetic only: two raked streaks behind the craft, in the view's tracer list
# (never read by the sim, not part of the state hash).
func _pounce_cue(view, c) -> void:
	var fwd: Vector2 = Vector2.RIGHT.rotated(c.facing)
	var perp: Vector2 = Vector2(-fwd.y, fwd.x)
	for side: float in [-1.0, 1.0]:
		view._tracers.append({
			"from": c.position + perp * (4.0 * side),
			"to": c.position - fwd * 30.0 + perp * (11.0 * side),
			"ttl": 0.45, "life": 0.45,
			"col": Color(1.0, 0.78, 0.30), "width": 1.6,
		})


# Pounce and blood scent both scale what the craft deals. A rocket carries its
# pounce bonus from the moment it was launched (see shot_kind), so the bonus is
# not applied a second time when it lands.
func outgoing_damage(_view, attacker: TUnitScript, w: Dictionary,
		_defender: TUnitScript, dmg: float) -> float:
	var fs: Dictionary = attacker.fstate
	if fs.is_empty():
		return dmg
	if fs.has(K_POUNCE) and String(w.get("kind", "")) != "torpedo":
		dmg *= POUNCE_DAMAGE_MUL
	if fs.has(K_SCENT):
		dmg *= 1.0 + scent_bonus(int(fs[K_SCENT]))
	return dmg


# Attack bonus of a craft with `kills` blood-scent kills banked.
func scent_bonus(kills: int) -> float:
	return minf(float(kills) * BLOOD_SCENT_PER_KILL, BLOOD_SCENT_MAX)


# Blood scent: a kill by any craft of a wing counts for every flying craft of
# that wing.
func on_kill(view, attacker: TUnitScript, _victim: TUnitScript) -> void:
	if not attacker.is_wing:
		return
	for c in view._wing_craft(attacker.wing_idx, attacker.team):
		if c.docked or c.faction != ID:
			continue
		var kills: int = int(c.fstate.get(K_SCENT, 0))
		if scent_bonus(kills) < BLOOD_SCENT_MAX:
			c.fstate[K_SCENT] = kills + 1


# Docking washes the scent off.
func dock_time(_view, u: TUnitScript, seconds: float) -> float:
	u.fstate.erase(K_SCENT)
	return seconds


# A rocket pod launches a fast, short-lived, unguided round (its row carries
# torpedo_turn_mul 0, so it never homes). A rocket launched during a pounce
# keeps the pounce damage however late it lands. Everything else resolves as
# usual.
func shot_kind(view, attacker: TUnitScript, w: Dictionary,
		target: TUnitScript, kind: String) -> String:
	if not w.get("rocket", false):
		return kind
	var shot: Dictionary = w
	if attacker.fstate.has(K_POUNCE):
		shot = w.duplicate()
		shot["damage_mul"] = float(w.get("damage_mul", 1.0)) * POUNCE_DAMAGE_MUL
	view._spawn_projectile(attacker, shot, target, "torpedo", ROCKET_SPEED, ROCKET_TTL)
	return ""


# Weak point defence: a bubble projected by a Cave Cats hull stops less.
func pd_intercept_chance(_view, _defender: TUnitScript, _projectile: Dictionary,
		chance: float) -> float:
	return chance * PD_FIRE_MUL


func engage_profile(_view, u: TUnitScript, _target: TUnitScript,
		profile: Dictionary) -> Dictionary:
	if u.unit_type == "CRUISER":
		var reach: float = _beam_reach(u)
		if reach > 0.0:
			return {"kind": "kite", "kite_range": reach * PRIDE_SHIP_RING_FRAC,
				"break_dist": reach * PRIDE_SHIP_BREAK_FRAC}
		return profile
	return ENGAGE.get(u.unit_type, profile)


# Range of the longest gun `u` mounts on either beam (0 = it has none).
func _beam_reach(u) -> float:
	var reach := 0.0
	for w: Dictionary in u.weapons:
		if absf(absf(float(w["arc_center"])) - PI / 2.0) < 0.01:
			reach = maxf(reach, float(w["range"]))
	return reach


# ── Render hook ─────────────────────────────────────────────────────────────
# Stand-in silhouettes until the sprites of specs/sprite-assets.md exist:
# crescents with forward-raked prongs, a swept dart for the two light hulls.
# Points are (forward, right) in px at scale 1.

const _CRESCENT: Array = [
	Vector2(7.0, -5.0), Vector2(1.0, -6.5), Vector2(-5.0, -3.5), Vector2(-6.5, 0.0),
	Vector2(-5.0, 3.5), Vector2(1.0, 6.5), Vector2(7.0, 5.0), Vector2(0.5, 3.0),
	Vector2(-2.0, 0.0), Vector2(0.5, -3.0),
]
const _DART: Array = [
	Vector2(8.0, 0.0), Vector2(-3.0, -2.5), Vector2(-7.0, -6.0), Vector2(-4.0, 0.0),
	Vector2(-7.0, 6.0), Vector2(-3.0, 2.5),
]

# role → [outline, scale, mark]. mark: 0 none, 1 centre spine, 2 cross bar,
# 3 a second crescent inside the first.
const _PLACEHOLDERS: Dictionary = {
	"scout":           [_DART, 0.9, 0],
	"fighter":         [_CRESCENT, 0.9, 0],
	"heavy_fighter":   [_CRESCENT, 1.15, 1],
	"bomber":          [_CRESCENT, 1.4, 2],
	"frigate":         [_DART, 2.8, 1],
	"destroyer":       [_CRESCENT, 3.4, 1],
	"cruiser":         [_CRESCENT, 4.4, 3],
	"carrier_escort":  [_CRESCENT, 5.0, 2],
	"carrier":         [_CRESCENT, 6.0, 2],
	"carrier_super":   [_CRESCENT, 7.2, 3],
	"support_carrier": [_CRESCENT, 4.6, 2],
}


func draw_placeholder(canvas, role: String, pos: Vector2, facing: float,
		col: Color, _carrier_class: int) -> bool:
	if not _PLACEHOLDERS.has(role):
		return false
	var spec: Array = _PLACEHOLDERS[role]
	var scale: float = spec[1]
	var fwd: Vector2 = Vector2.RIGHT.rotated(facing) * scale
	var perp: Vector2 = Vector2(-fwd.y, fwd.x)
	var width: float = 1.2 if scale < 2.0 else 1.6
	canvas.draw_polyline(_outline(spec[0], pos, fwd, perp, 1.0), col, width)
	match int(spec[2]):
		1:
			canvas.draw_line(pos - fwd * 2.0, pos + fwd * 6.0, col, width)
		2:
			canvas.draw_line(pos - fwd * 3.5 - perp * 4.0, pos - fwd * 3.5 + perp * 4.0,
				col, width)
		3:
			canvas.draw_polyline(_outline(spec[0], pos - fwd * 1.5, fwd, perp, 0.55),
				col, width * 0.8)
	return true


# A closed outline in canvas space.
func _outline(shape: Array, pos: Vector2, fwd: Vector2, perp: Vector2,
		k: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for p: Vector2 in shape:
		pts.append(pos + (fwd * p.x + perp * p.y) * k)
	pts.append(pts[0])
	return pts
