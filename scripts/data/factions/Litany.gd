extends "res://scripts/data/factions/FactionBase.gd"

# Litany (LIT) — shielded host. Spec: specs/factions.md §1.4 (work package F3).
#
# Slow, heavy ships behind Aegis shields. Every gun throws a plasma bolt: a
# travelling shot that hits hard, hardest against capitals, and that an agile
# target can fly out from under. The host fights best near its capitals (zeal)
# and loses heart when a carrier or a Basilica dies (rout).
#
# DATA   — HULLS below: every number of the eight hulls.
# TRAITS — the hooks at the bottom: Aegis shields, plasma bolts and plasma
#          torpedoes, zeal, rout; plus the placeholder silhouettes and the
#          shield / rout cues.
#
# Per-unit trait state (u.fstate, hashed):
#   "sh_max"   float  shield capacity, as a fraction of the unit's hull points
#   "sh"       float  shield points left (0 .. sh_max)
#   "sh_wait"  int    sim ticks before the shield may recharge
#   "zeal"     bool   small craft only: inside zeal range of a friendly anchor
#   "rout"     int    small craft only: sim ticks of rout left (absent = none)
#
# All numbers are first-pass targets from the spec; balance is a later package.

const Factions = preload("res://scripts/data/Factions.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")

# ── Trait numbers (spec §1.4) ───────────────────────────────────────────────

# Aegis shields. Hull is normalized 0..1 per unit, so a shield "worth 35 % of
# its hull" holds 0.35 in the same units — after the hull multiplier, like hull.
const SHIELD_FRAC: float = 0.35             # small craft
const SHIELD_FRAC_CAPITAL: float = 0.50     # capitals and the carrier
const SHIELD_RECHARGE_DELAY: float = 4.0    # s without damage before it recharges
const SHIELD_RECHARGE_TIME: float = 6.0     # s for an empty shield to refill
const SHIELD_BROKEN_DELAY: float = 10.0     # s a broken shield stays down
const SHIELD_ORDNANCE_MUL: float = 1.5      # missiles and torpedoes against shields

# Plasma. Every cannon fires a bolt and every torpedo is a plasma torpedo; both
# take the plasma damage rule. Missiles are ordinary missiles.
const PLASMA_DAMAGE_MUL: float = 1.4
const PLASMA_CAPITAL_MUL: float = 1.25      # on top, against capitals
# Bolt flight. Slow next to a hitscan shot, a little faster than a missile:
# 0.7 s to cross a fighter's gun range, over 2 s to cross a cruiser's. A target
# that changes course in that time is no longer where the bolt was aimed.
const BOLT_SPEED: float = 420.0

# Massive capitals.
const CAPITAL_HULL_MUL: float = 1.25

# Zeal — small craft near a friendly Litany capital or carrier.
const ZEAL_RANGE: float = 900.0
const ZEAL_ATTACK_BONUS: float = 0.15

# Rout — small craft near a dying Litany carrier or cruiser.
const ROUT_RANGE: float = 1500.0
const ROUT_ATTACK_PENALTY: float = 0.25
const ROUT_DURATION: float = 20.0

# Slow small craft.
const SMALL_CRAFT_SPEED_MUL: float = 0.90

# Acolyte — cheap, weak, shielded.
const ACOLYTE_COST_MUL: float = 0.75
const ACOLYTE_ATTACK_MUL: float = 0.85

# Hull-specific multipliers the spec only words ("heaviest carrier", "the
# anchor of the fleet", "picket").
const RELIQUARY_SPEED_MUL: float = 0.90
const BASILICA_SPEED_MUL: float = 0.90
const VOTARY_DETECT_MUL: float = 1.10

const TRAITS: Dictionary = {
	"shield_frac": SHIELD_FRAC,
	"shield_frac_capital": SHIELD_FRAC_CAPITAL,
	"shield_recharge_delay": SHIELD_RECHARGE_DELAY,
	"shield_recharge_time": SHIELD_RECHARGE_TIME,
	"shield_broken_delay": SHIELD_BROKEN_DELAY,
	"shield_ordnance_mul": SHIELD_ORDNANCE_MUL,
	"plasma_damage_mul": PLASMA_DAMAGE_MUL,
	"plasma_capital_mul": PLASMA_CAPITAL_MUL,
	"bolt_speed": BOLT_SPEED,
	"capital_hull_mul": CAPITAL_HULL_MUL,
	"zeal_range": ZEAL_RANGE,
	"zeal_attack_bonus": ZEAL_ATTACK_BONUS,
	"rout_range": ROUT_RANGE,
	"rout_attack_penalty": ROUT_ATTACK_PENALTY,
	"rout_duration": ROUT_DURATION,
	"small_craft_speed_mul": SMALL_CRAFT_SPEED_MUL,
	"acolyte_cost_mul": ACOLYTE_COST_MUL,
	"acolyte_attack_mul": ACOLYTE_ATTACK_MUL,
	"reliquary_speed_mul": RELIQUARY_SPEED_MUL,
	"basilica_speed_mul": BASILICA_SPEED_MUL,
	"votary_detect_mul": VOTARY_DETECT_MUL,
}

# fstate keys.
const K_SHIELD: String = "sh"
const K_SHIELD_MAX: String = "sh_max"
const K_SHIELD_WAIT: String = "sh_wait"
const K_ZEAL: String = "zeal"
const K_ROUT: String = "rout"

# Unit types that are a capital or a carrier: the bigger shield, a zeal anchor.
const _CAPITAL_TYPES: Dictionary = {
	"CARRIER": true, "PLAYER_CARRIER": true, "carrier": true, "support_carrier": true,
	"FRIGATE": true, "DESTROYER": true, "CRUISER": true,
	"frigate": true, "destroyer": true, "cruiser": true,
}
# Unit types whose death routs the small craft around them.
const _ROUT_TYPES: Dictionary = {
	"CARRIER": true, "PLAYER_CARRIER": true, "carrier": true, "support_carrier": true,
	"CRUISER": true, "cruiser": true,
}

# ── Hardpoints ──────────────────────────────────────────────────────────────
# Rows are in Weapons.WEAPONS_TABLE shape. A "cannon" row fires a plasma bolt
# and a "torpedo" row a plasma torpedo (see shot_kind); the kinds stay the
# Federation's so targeting, arcs, ordnance and the armory treat them as usual.

# Votary — picket scout. Twin light casters, no missile rack.
const W_VOTARY: Array = [
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 250.0, "cd_max": 0.45, "damage_mul": 0.45, "hp_x": 0.0, "hp_y": -12.0},
	{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 250.0, "cd_max": 0.45, "damage_mul": 0.45, "hp_x": 0.0, "hp_y": -12.0},
]
const S_VOTARY: Array = ["L_CANNON", "L_CANNON"]

# Acolyte — line fighter. Two prong casters, one light nose caster, one small
# missile rack: its only answer to a target that will not hold still.
const W_ACOLYTE: Array = [
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -2.0, "hp_y": -13.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 2.0, "hp_y": -13.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW,  "range": 260.0, "cd_max": 0.35, "damage_mul": 0.45, "hp_x": -2.0, "hp_y": -13.5},
	{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": Weapons.ARC_MISSILE, "range": 690.0, "cd_max": 3.5,  "damage_mul": 1.0, "hp_x": 0.0, "hp_y": -13.5},
]
const S_ACOLYTE: Array = ["M_CANNON", "M_CANNON", "L_CANNON", "MISSILE"]

# Penitent — plasma striker. Four prong casters, two heavy lances for capitals,
# one plasma torpedo, one tail caster. No missiles.
const W_PENITENT: Array = [
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.60, "damage_mul": 0.65, "hp_x": 0.0, "hp_y": -3.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.60, "damage_mul": 0.65, "hp_x": 0.0, "hp_y": -3.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.60, "damage_mul": 0.65, "hp_x": 0.0, "hp_y": -3.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.60, "damage_mul": 0.65, "hp_x": 0.0, "hp_y": -3.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 380.0, "cd_max": 0.80, "damage_mul": 0.90, "bias_capital": 1.4, "hp_x": 0.0, "hp_y": -3.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 380.0, "cd_max": 0.80, "damage_mul": 0.90, "bias_capital": 1.4, "hp_x": 0.0, "hp_y": -3.5},
	{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0, "arc_half": Weapons.ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0, "damage_mul": 1.8, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -3.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI,  "arc_half": Weapons.ARC_REAR,   "range": 240.0, "cd_max": 0.70, "damage_mul": 0.40, "hp_x": 0.0, "hp_y": -3.5},
]
const S_PENITENT: Array = [
	"M_CANNON", "M_CANNON", "M_CANNON", "M_CANNON", "H_CANNON", "H_CANNON",
	"TORPEDO", "L_CANNON"]

# Censer — plasma torpedo bomber. Two forward casters, four torpedo tubes, a
# tail caster and one on each flank.
const W_CENSER: Array = [
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0,       "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 0.0, "hp_y": -11.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0,       "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 0.0, "hp_y": -11.5},
	{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0,       "arc_half": Weapons.ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0, "damage_mul": 1.6, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -11.5},
	{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0,       "arc_half": Weapons.ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0, "damage_mul": 1.6, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -11.5},
	{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0,       "arc_half": Weapons.ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0, "damage_mul": 1.6, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -11.5},
	{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0,       "arc_half": Weapons.ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0, "damage_mul": 1.6, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -11.5},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI,        "arc_half": Weapons.ARC_REAR,   "range": 240.0, "cd_max": 0.70, "damage_mul": 0.40, "hp_y": 5.0},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,  "range": 240.0, "cd_max": 0.70, "damage_mul": 0.40, "hp_x": -4.0, "hp_y": 1.0},
	{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,  "range": 240.0, "cd_max": 0.70, "damage_mul": 0.40, "hp_x":  4.0, "hp_y": 1.0},
]
const S_CENSER: Array = [
	"M_CANNON", "M_CANNON", "TORPEDO", "TORPEDO", "TORPEDO", "TORPEDO",
	"L_CANNON", "L_CANNON", "L_CANNON"]

# Verger — escort frigate. A fore caster, one on each flank, and a quick AA
# missile rack, because bolts alone do not keep fighters off a convoy. No stern
# gun.
const W_VERGER: Array = [
	{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 620.0, "cd_max": 0.90, "damage_mul": 0.55, "bias_fighter": 1.3, "hp_x": -13.5, "hp_y": 6.0},
	{"kind": "cannon",  "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,   "range": 560.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": -13.5, "hp_y": 6.0},
	{"kind": "cannon",  "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,   "range": 560.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": 13.5, "hp_y": 6.0},
	{"kind": "missile", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_OMNI,    "range": 660.0, "cd_max": 3.5,  "damage_mul": 1.0,  "bias_fighter": 1.5, "hp_x": 13.5, "hp_y": 6.0},
]
const S_VERGER: Array = [
	"CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT", "CAP_MISSILE"]

# Deacon — plasma battery destroyer. Fore and aft casters, two flank casters,
# a two-gun heavy battery forward, and two plasma torpedo tubes.
const W_DEACON: Array = [
	{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 700.0,  "cd_max": 0.85, "damage_mul": 0.55, "hp_x": 6.5, "hp_y": -19.0},
	{"kind": "cannon",  "ordnance": "none", "arc_center": PI,        "arc_half": Weapons.ARC_QUARTER, "range": 700.0,  "cd_max": 1.00, "damage_mul": 0.50, "hp_x": -6.5, "hp_y": 7.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,   "range": 580.0,  "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": -6.5, "hp_y": 7.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,   "range": 580.0,  "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": 6.5, "hp_y": 7.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 900.0,  "cd_max": 1.30, "damage_mul": 0.80, "bias_capital": 1.3, "hp_x": -6.5, "hp_y": -19.0},
	{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 900.0,  "cd_max": 1.30, "damage_mul": 0.80, "bias_capital": 1.3, "hp_x": 6.5, "hp_y": -19.0},
	{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 1280.0, "cd_max": 6.0,  "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": -6.5, "hp_y": -19.0},
	{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 1280.0, "cd_max": 6.0,  "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": 6.5, "hp_y": -19.0},
]
const S_DEACON: Array = [
	"CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM", "CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT",
	"CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY", "CAP_TORPEDO_LR", "CAP_TORPEDO_LR"]

# Basilica — the anchor. Two shoulder casters and one great lance forward, a
# caster on each flank and one astern, one capital missile rack.
const W_BASILICA: Array = [
	{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 880.0, "cd_max": 1.10, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": -6.5, "hp_y": -76.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 880.0, "cd_max": 1.10, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": 6.5, "hp_y": -76.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 960.0, "cd_max": 1.60, "damage_mul": 1.00, "bias_capital": 1.4, "hp_x": -6.5, "hp_y": -76.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": -53.5, "hp_y": 5.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": 53.5, "hp_y": 5.5},
	{"kind": "cannon",  "ordnance": "none", "arc_center": PI,        "arc_half": Weapons.ARC_QUARTER, "range": 700.0, "cd_max": 1.00, "damage_mul": 0.50, "hp_x": 53.5, "hp_y": 5.5},
	{"kind": "missile", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_OMNI,    "range": 780.0, "cd_max": 5.0,  "damage_mul": 1.10, "bias_capital": 1.3, "hp_x": -53.5, "hp_y": 5.5},
]
const S_BASILICA: Array = [
	"CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY", "CAP_CANNON_MEDIUM",
	"CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM", "CAP_MISSILE"]

# Reliquary — the heaviest carrier. Fore and aft casters and two on each beam
# (the Federation carrier has one), for a commander's carrier and an NPC one
# alike. A support carrier keeps the Federation battery.
const W_RELIQUARY: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 680.0, "cd_max": 1.5, "damage_mul": 0.55, "hp_x": -9.0, "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI,        "arc_half": Weapons.ARC_QUARTER, "range": 680.0, "cd_max": 1.5, "damage_mul": 0.55, "hp_x": 9.0, "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_QUARTER, "range": 680.0, "cd_max": 1.6, "damage_mul": 0.40, "hp_x": -9.0, "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_QUARTER, "range": 680.0, "cd_max": 1.6, "damage_mul": 0.40, "hp_x": -9.0, "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_QUARTER, "range": 680.0, "cd_max": 1.6, "damage_mul": 0.40, "hp_x": 9.0, "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_QUARTER, "range": 680.0, "cd_max": 1.6, "damage_mul": 0.40, "hp_x": 9.0, "hp_y": -91.0},
]

# The Federation support carrier's guns (range, cooldown, damage) moved onto the
# Reliquary's two painted bow guns, so a Litany support carrier fires from its
# own sprite's guns.
const W_RELIQUARY_SUPPORT: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 800.0, "cd_max": 1.4, "damage_mul": 0.45, "hp_x": -9.0, "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI,        "arc_half": Weapons.ARC_QUARTER, "range": 800.0, "cd_max": 1.4, "damage_mul": 0.4,  "hp_x": 9.0,  "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,   "range": 800.0, "cd_max": 1.4, "damage_mul": 0.4,  "hp_x": -9.0, "hp_y": -91.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,   "range": 800.0, "cd_max": 1.4, "damage_mul": 0.4,  "hp_x": 9.0,  "hp_y": -91.0},
]

# ── Hulls ───────────────────────────────────────────────────────────────────

const HULLS: Dictionary = {
	"CARRIER": {
		"stat_mul": {"speed": RELIQUARY_SPEED_MUL},
		"hull_mul": CAPITAL_HULL_MUL,
		"weapons": {"PLAYER_CARRIER": W_RELIQUARY, "carrier": W_RELIQUARY, "support_carrier": W_RELIQUARY_SUPPORT},
	},
	"SCOUT": {
		"stat_mul": {"speed": SMALL_CRAFT_SPEED_MUL, "detect_range": VOTARY_DETECT_MUL},
		"weapons": W_VOTARY,
		"slot_classes": S_VOTARY,
		"ordnance": [0, 20, 0],
	},
	"FIGHTER": {
		"stat_mul": {"speed": SMALL_CRAFT_SPEED_MUL, "attack_power": ACOLYTE_ATTACK_MUL},
		"weapons": W_ACOLYTE,
		"slot_classes": S_ACOLYTE,
		"ordnance": [4, 44, 0],
		"cost_mul": ACOLYTE_COST_MUL,
	},
	"HEAVY_FIGHTER": {
		"stat_mul": {"speed": SMALL_CRAFT_SPEED_MUL},
		"weapons": W_PENITENT,
		"slot_classes": S_PENITENT,
		"ordnance": [0, 80, 2],
	},
	"BOMBER": {
		"stat_mul": {"speed": SMALL_CRAFT_SPEED_MUL},
		"weapons": W_CENSER,
		"slot_classes": S_CENSER,
		"ordnance": [0, 40, 8],
	},
	"FRIGATE": {
		"hull_mul": CAPITAL_HULL_MUL,
		"weapons": W_VERGER,
		"slot_classes": S_VERGER,
	},
	"DESTROYER": {
		"hull_mul": CAPITAL_HULL_MUL,
		"weapons": W_DEACON,
		"slot_classes": S_DEACON,
	},
	"CRUISER": {
		"stat_mul": {"speed": BASILICA_SPEED_MUL},
		"hull_mul": CAPITAL_HULL_MUL,
		"weapons": W_BASILICA,
		"slot_classes": S_BASILICA,
	},
}

const DEFAULTS: Dictionary = {}


func faction_id() -> int:
	return Factions.Id.LITANY


func hulls() -> Dictionary:
	return HULLS


func defaults() -> Dictionary:
	return DEFAULTS


func trait_constants() -> Dictionary:
	return TRAITS


# ── Helpers ─────────────────────────────────────────────────────────────────

# A capital or a carrier: the bigger shield, and what zeal gathers around.
static func is_anchor(u) -> bool:
	return u.is_carrier or _CAPITAL_TYPES.has(u.unit_type)


# Small craft: what zeal lifts and rout breaks.
static func is_small_craft(u) -> bool:
	return u.is_wing and not _CAPITAL_TYPES.has(u.unit_type)


static func _ticks(view, seconds: float) -> int:
	return int(round(seconds / float(view.SIM_DT)))


# Shield points left, as a fraction of the unit's full shield (0..1).
static func shield_fraction(u) -> float:
	var cap: float = u.fstate.get(K_SHIELD_MAX, 0.0)
	if cap <= 0.0:
		return 0.0
	var sh: float = u.fstate.get(K_SHIELD, 0.0)
	return clampf(sh / cap, 0.0, 1.0)


# ── Sim hooks ───────────────────────────────────────────────────────────────

# Aegis: every ship starts with a full shield.
func on_spawn(_view, u: TUnitScript) -> void:
	var cap: float = SHIELD_FRAC_CAPITAL if is_anchor(u) else SHIELD_FRAC
	u.fstate[K_SHIELD_MAX] = cap
	u.fstate[K_SHIELD] = cap
	u.fstate[K_SHIELD_WAIT] = 0


# Shield recharge, zeal and the rout countdown. One pass collects the faction's
# live units, a second updates them; every result is a pure function of unit
# positions and each unit's own state, so the order of the passes cannot matter.
func on_tick(view, dt: float) -> void:
	var mine: Array = []
	var anchors: Array = []
	for u in view._units.values():
		if u.traits != self or u.hull <= 0.0:
			continue
		mine.append(u)
		if is_anchor(u):
			anchors.append(u)
	var zeal_r2: float = ZEAL_RANGE * ZEAL_RANGE
	for u in mine:
		var fs: Dictionary = u.fstate
		# Shield: wait out the delay, then refill at capacity / RECHARGE_TIME.
		var cap: float = fs.get(K_SHIELD_MAX, 0.0)
		var sh: float = fs.get(K_SHIELD, 0.0)
		if sh < cap:
			var wait: int = fs.get(K_SHIELD_WAIT, 0)
			if wait > 0:
				fs[K_SHIELD_WAIT] = wait - 1
			else:
				fs[K_SHIELD] = minf(cap, sh + cap * dt / SHIELD_RECHARGE_TIME)
		if not is_small_craft(u):
			continue
		# Rout runs out.
		if fs.has(K_ROUT):
			var left: int = int(fs[K_ROUT]) - 1
			if left > 0:
				fs[K_ROUT] = left
			else:
				fs.erase(K_ROUT)
		# Zeal: a live friendly anchor inside range. A docked craft has none.
		var zeal: bool = false
		if not u.docked:
			for a in anchors:
				if a.team == u.team \
						and a.position.distance_squared_to(u.position) <= zeal_r2:
					zeal = true
					break
		fs[K_ZEAL] = zeal


# Plasma, then zeal and rout. A bolt is rolled as the cannon that fired it, a
# plasma torpedo as a torpedo; a missile is an ordinary missile.
func outgoing_damage(view, attacker: TUnitScript, w: Dictionary,
		defender: TUnitScript, dmg: float) -> float:
	var kind: String = String(w.get("kind", ""))
	if kind == "cannon" or kind == "torpedo":
		dmg *= PLASMA_DAMAGE_MUL
		if view._is_capital_target(defender):
			dmg *= PLASMA_CAPITAL_MUL
	var fs: Dictionary = attacker.fstate
	if fs.get(K_ZEAL, false):
		dmg *= 1.0 + ZEAL_ATTACK_BONUS
	if fs.has(K_ROUT):
		dmg *= 1.0 - ROUT_ATTACK_PENALTY
	return dmg


# Aegis: the shield takes the hit first. Missiles and torpedoes burn it 1.5×
# as fast; what a breaking shield could not hold reaches the hull at the
# ordinary rate. Any damage restarts the recharge delay; a break locks the
# shield down for longer.
func incoming_damage(view, _attacker: TUnitScript, defender: TUnitScript,
		dmg: float, kind: String) -> float:
	if dmg <= 0.0:
		return dmg
	var fs: Dictionary = defender.fstate
	var cap: float = fs.get(K_SHIELD_MAX, 0.0)
	if cap <= 0.0:
		return dmg
	var wait: int = fs.get(K_SHIELD_WAIT, 0)
	fs[K_SHIELD_WAIT] = maxi(wait, _ticks(view, SHIELD_RECHARGE_DELAY))
	var sh: float = fs.get(K_SHIELD, 0.0)
	if sh <= 0.0:
		return dmg
	var mul: float = SHIELD_ORDNANCE_MUL \
		if (kind == "missile" or kind == "torpedo") else 1.0
	var drain: float = dmg * mul
	if drain < sh:
		fs[K_SHIELD] = sh - drain
		return 0.0
	fs[K_SHIELD] = 0.0
	fs[K_SHIELD_WAIT] = _ticks(view, SHIELD_BROKEN_DELAY)
	return (drain - sh) / mul


# Rout: a carrier or a Basilica died. Litany small craft of its side inside
# range lose heart; a craft sitting in a hangar saw nothing. A second death
# restarts the clock, it does not stack.
func on_death(view, victim: TUnitScript, _attacker: TUnitScript) -> void:
	if not (victim.is_carrier or _ROUT_TYPES.has(victim.unit_type)):
		return
	var r2: float = ROUT_RANGE * ROUT_RANGE
	var ticks: int = _ticks(view, ROUT_DURATION)
	for u in view._units.values():
		if u.traits != self or u.team != victim.team or u.hull <= 0.0:
			continue
		if u.docked or not is_small_craft(u):
			continue
		if u.position.distance_squared_to(victim.position) <= r2:
			u.fstate[K_ROUT] = ticks


# A craft that docks comes back out with a full shield.
func dock_time(_view, u: TUnitScript, seconds: float) -> float:
	var cap: float = u.fstate.get(K_SHIELD_MAX, 0.0)
	if cap > 0.0:
		u.fstate[K_SHIELD] = cap
		u.fstate[K_SHIELD_WAIT] = 0
	return seconds


# Plasma: a cannon fires a bolt — a travelling shot the view resolves on
# arrival (TacticalView._spawn_bolt) — and a torpedo is launched as a plasma
# torpedo: an ordinary guided torpedo to the sim, so point defence and
# interceptors engage it like any other, with its own look.
func shot_kind(view, attacker: TUnitScript, w: Dictionary,
		target: TUnitScript, kind: String) -> String:
	if kind == "cannon":
		view._spawn_bolt(attacker, w, target, BOLT_SPEED)
		return ""
	if kind == "torpedo":
		var p: Dictionary = view._spawn_projectile(attacker, w, target, "torpedo",
			Weapons.TORPEDO_SPEED, Weapons.TORPEDO_TTL)
		p["look"] = "plasma"
		return ""
	return kind


# ── Render hooks (never write sim state below this line) ────────────────────

# Shield and rout cues around a unit. The ring is the shield: a full circle
# when full, an arc as long as what is left, four ticks when it is down, and
# pulsing while it recharges.
func draw_status(view, u: TUnitScript, sp: Vector2) -> void:
	if u.hull <= 0.0:
		return
	var fs: Dictionary = u.fstate
	var cap: float = fs.get(K_SHIELD_MAX, 0.0)
	if cap > 0.0:
		var col: Color = view._side_color(u)
		var r: float = _ring_radius(u)
		var frac: float = shield_fraction(u)
		var wait: int = fs.get(K_SHIELD_WAIT, 0)
		if frac <= 0.0:
			for k in 4:
				var a: float = PI * 0.25 + float(k) * PI * 0.5
				var d: Vector2 = Vector2(cos(a), sin(a))
				view.draw_line(sp + d * (r - 2.0), sp + d * (r + 2.0),
					Color(col.r, col.g, col.b, 0.45), 1.0)
		elif frac >= 1.0:
			view.draw_arc(sp, r, 0.0, TAU, 28, Color(col.r, col.g, col.b, 0.30), 1.0)
		else:
			var alpha: float = 0.60
			if wait <= 0:
				alpha = 0.45 + 0.30 * absf(sin(float(view._pulse) * 3.0))
			view.draw_arc(sp, r, -PI * 0.5, -PI * 0.5 + TAU * frac, 28,
				Color(col.r, col.g, col.b, alpha), 1.4)
	if fs.has(K_ROUT):
		# Rout: a broken chevron under the hull bar.
		var warn: Color = view.C_DANGER
		var top: Vector2 = sp + Vector2(0.0, -26.0)
		view.draw_line(top + Vector2(-5.0, -4.0), top, warn, 1.4)
		view.draw_line(top + Vector2(5.0, -4.0), top, warn, 1.4)


# Shield, zeal and rout for the inspect panel, right under the hull line.
func inspect_lines(view, u: TUnitScript) -> Array:
	var fs: Dictionary = u.fstate
	var lines: Array = []
	var cap: float = fs.get(K_SHIELD_MAX, 0.0)
	if cap > 0.0:
		var frac: float = shield_fraction(u)
		var wait: int = fs.get(K_SHIELD_WAIT, 0)
		if frac <= 0.0:
			lines.append("SHIELD  DOWN %ds" % int(ceil(float(wait) * float(view.SIM_DT))))
		else:
			lines.append("SHIELD  %d%%" % int(round(frac * 100.0)))
	if fs.get(K_ZEAL, false):
		lines.append("ZEAL  +%d%% ATK" % int(round(ZEAL_ATTACK_BONUS * 100.0)))
	if fs.has(K_ROUT):
		lines.append("ROUT  -%d%% ATK %ds" % [int(round(ROUT_ATTACK_PENALTY * 100.0)),
			int(ceil(float(int(fs[K_ROUT])) * float(view.SIM_DT)))])
	return lines


static func _ring_radius(u) -> float:
	if u.is_carrier:
		return 40.0
	match String(u.unit_type):
		"carrier":                  return 40.0
		"support_carrier":          return 32.0
		"cruiser", "CRUISER":       return 32.0
		"destroyer", "DESTROYER":   return 26.0
		"frigate", "FRIGATE":       return 21.0
	return 12.0


# Placeholder silhouettes: arches, spires and tuning-fork prongs. A few strokes
# per role in the side colour, until the sprites land. `x` runs along the
# heading, `y` to starboard, in screen pixels.
func draw_placeholder(canvas, role: String, pos: Vector2, facing: float,
		col: Color, _carrier_class: int) -> bool:
	var fwd: Vector2 = Vector2(cos(facing), sin(facing))
	var perp: Vector2 = Vector2(-fwd.y, fwd.x)
	match role:
		"scout":
			# Votary: one spire with a short crossbar.
			_stroke(canvas, pos, fwd, perp, [Vector2(-6, 0), Vector2(7, 0)], col, 1.4)
			_stroke(canvas, pos, fwd, perp, [Vector2(-3, -3), Vector2(-3, 3)], col, 1.2)
		"fighter":
			# Acolyte: a tuning fork.
			_fork(canvas, pos, fwd, perp, 1.0, false, col)
		"heavy_fighter":
			# Penitent: a tuning fork with a centre spire.
			_fork(canvas, pos, fwd, perp, 1.25, true, col)
		"bomber":
			# Censer: an arch, crown forward, with a spire through it.
			_arch(canvas, pos, facing, fwd, 6.0, 5.0, col, 1.4)
			_stroke(canvas, pos, fwd, perp, [Vector2(-5, 0), Vector2(8, 0)], col, 1.2)
		"frigate":
			# Verger: an arch on a spire.
			_arch(canvas, pos, facing, fwd, 9.0, 9.0, col, 1.6)
			_stroke(canvas, pos, fwd, perp, [Vector2(-9, 0), Vector2(15, 0)], col, 1.4)
		"destroyer":
			# Deacon: a long tuning fork closed by an arch astern.
			_fork(canvas, pos, fwd, perp, 2.4, false, col)
			_arch(canvas, pos - fwd * 6.0, facing + PI, -fwd, 7.0, 0.0, col, 1.6)
		"cruiser":
			# Basilica: two nested arches and a tall spire.
			_arch(canvas, pos, facing, fwd, 14.0, 16.0, col, 1.8)
			_arch(canvas, pos, facing, fwd, 8.0, 16.0, col, 1.2)
			_stroke(canvas, pos, fwd, perp, [Vector2(-16, 0), Vector2(26, 0)], col, 1.6)
		"carrier", "carrier_escort", "carrier_super", "support_carrier":
			# Reliquary: a wide arch, an inner arch and three spires.
			var s: float = 1.0
			match role:
				"carrier_escort":  s = 0.85
				"carrier_super":   s = 1.2
				"support_carrier": s = 0.75
			_arch(canvas, pos, facing, fwd, 18.0 * s, 22.0 * s, col, 2.0)
			_arch(canvas, pos, facing, fwd, 10.0 * s, 22.0 * s, col, 1.3)
			_stroke(canvas, pos, fwd, perp,
				[Vector2(-22, 0) * s, Vector2(32, 0) * s], col, 1.8)
			_stroke(canvas, pos, fwd, perp,
				[Vector2(-22, -18) * s, Vector2(6, -18) * s], col, 1.3)
			_stroke(canvas, pos, fwd, perp,
				[Vector2(-22, 18) * s, Vector2(6, 18) * s], col, 1.3)
		_:
			return false
	return true


static func _stroke(canvas, pos: Vector2, fwd: Vector2, perp: Vector2,
		pts: Array, col: Color, width: float) -> void:
	var line: PackedVector2Array = PackedVector2Array()
	for p in pts:
		var v: Vector2 = p
		line.append(pos + fwd * v.x + perp * v.y)
	canvas.draw_polyline(line, col, width)


# Two prongs forward from a crossbar, a handle astern; `spire` adds a longer
# centre prong.
static func _fork(canvas, pos: Vector2, fwd: Vector2, perp: Vector2,
		s: float, spire: bool, col: Color) -> void:
	_stroke(canvas, pos, fwd, perp, [
		Vector2(7, -3) * s, Vector2(-2, -3) * s, Vector2(-2, 3) * s, Vector2(7, 3) * s],
		col, 1.4)
	_stroke(canvas, pos, fwd, perp, [Vector2(-2, 0) * s, Vector2(-7, 0) * s], col, 1.4)
	if spire:
		_stroke(canvas, pos, fwd, perp, [Vector2(-2, 0) * s, Vector2(9, 0) * s], col, 1.2)


# A half circle of radius `r` with its crown toward `facing`, standing on two
# legs of length `legs` that run astern.
static func _arch(canvas, pos: Vector2, facing: float, fwd: Vector2,
		r: float, legs: float, col: Color, width: float) -> void:
	canvas.draw_arc(pos, r, facing - PI * 0.5, facing + PI * 0.5, 14, col, width)
	if legs > 0.0:
		var perp: Vector2 = Vector2(-fwd.y, fwd.x)
		canvas.draw_line(pos - perp * r, pos - perp * r - fwd * legs, col, width)
		canvas.draw_line(pos + perp * r, pos + perp * r - fwd * legs, col, width)
