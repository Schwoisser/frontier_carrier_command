extends Node2D

const MissionBadge = preload("res://scripts/ui/MissionBadge.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")

# =============================================================================
#  TacticalView — real-time RTS combat layer
#  Zoomable / free-pan camera. All drawing via _draw() primitives.
# =============================================================================

# ---------------------------------------------------------------------------
# World
# ---------------------------------------------------------------------------
const WORLD_W := 7000.0
const WORLD_H := 5000.0

# ---------------------------------------------------------------------------
# Camera
# ---------------------------------------------------------------------------
const ZOOM_MIN  := 0.22
const ZOOM_MAX  := 2.8
const PAN_SPEED := 480.0
const HALF_W    := 640.0
const HALF_H    := 360.0

var cam_pos  := Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
var cam_zoom := 0.45
var _drag_active       := false
var _drag_screen_start := Vector2.ZERO
var _drag_cam_start    := Vector2.ZERO
var _held_keys: Dictionary = {}

# ---------------------------------------------------------------------------
# Palette
# ---------------------------------------------------------------------------
const C_BG       := Color(0.03, 0.05, 0.08)
const C_GRID     := Color(0.07, 0.11, 0.09, 0.30)
const C_FRIENDLY := Color(0.20, 0.90, 0.45)
const C_ENEMY    := Color(0.90, 0.22, 0.22)
const C_TEXT     := Color(0.65, 0.88, 0.75)
const C_DIM      := Color(0.32, 0.50, 0.40)
const C_ACCENT   := Color(0.22, 0.92, 0.48)
const C_WARN     := Color(0.92, 0.82, 0.12)
const C_DANGER   := Color(0.92, 0.22, 0.22)
const C_SELECT   := Color(1.00, 1.00, 0.50)
const C_WP       := Color(0.20, 0.55, 0.35, 0.75)
const C_HUD_BG   := Color(0.03, 0.06, 0.05, 0.90)
const C_HUD_BDR  := Color(0.14, 0.26, 0.20)
const C_PRIMARY  := Color(1.00, 0.70, 0.10)    # primary target accent
const C_FLASH     := Color(1.00, 0.55, 0.10, 0.75)
const C_TRANSPORT := Color(0.38, 0.72, 1.00)

const DOCK_RANGE := 45.0

# ---------------------------------------------------------------------------
# Unit stat tables
#   ENEMY_STATS [speed, attack_power, defense, attack_range,
#                detect_range, patrol_radius, accel, turn_rate]
#   WING_STATS  [speed, attack_power_base, defense, attack_range,
#                accel, turn_rate]
# accel  — units/s² that velocity ramps toward facing*speed
# turn_rate — radians/s cap on |Δfacing| per second
# ---------------------------------------------------------------------------
const ENEMY_STATS := {
	"carrier":   [  0.0, 0.90, 0.85, 180.0,   0.0,  10.0,   0.0, 0.15 ],
	"cruiser":   [ 35.0, 0.80, 0.65, 220.0, 320.0, 100.0,  20.0, 0.30 ],
	"destroyer": [ 75.0, 0.60, 0.40, 155.0, 420.0, 220.0,  80.0, 0.55 ],
	"frigate":   [100.0, 0.40, 0.25, 110.0, 460.0, 350.0, 150.0, 0.85 ],
}
const WING_STATS := {
	"SCOUT":         [230.0, 0.25, 0.20,  90.0, 700.0, 4.00 ],
	"FIGHTER":       [175.0, 0.55, 0.30, 120.0, 500.0, 3.50 ],
	"HEAVY_FIGHTER": [145.0, 0.72, 0.38, 140.0, 380.0, 3.00 ],
	"BOMBER":        [115.0, 1.30, 0.18, 105.0, 220.0, 1.80 ],
	"GUNSHIP":       [105.0, 0.65, 0.52, 130.0, 220.0, 2.20 ],
	"SHUTTLE":       [135.0, 0.10, 0.20,  60.0, 280.0, 2.50 ],
	"RECON":         [260.0, 0.28, 0.18, 100.0, 700.0, 4.00 ],
	"FRIGATE":       [ 90.0, 0.55, 0.40, 155.0,  60.0, 0.70 ],
	"DESTROYER":     [ 70.0, 0.72, 0.58, 175.0,  40.0, 0.50 ],
	"CRUISER":       [ 45.0, 1.10, 0.76, 205.0,  25.0, 0.35 ],
}

# Safe distance for RECON wings on SCOUT order (just above max enemy detect range)
const SCOUT_SAFE_DIST := 520.0

# ESCORT order: any visible enemy within this radius of the carrier is engaged
const ESCORT_THREAT_RANGE := 600.0

const DAMAGE_SCALE       := 0.08
const REARM_TIME         := 12.0  # base dock time (ordnance reload at full health)
const REPAIR_TIME_SCALE  := 48.0  # extra seconds added per 100 % damage taken

# ── Firing arcs (radians, half-angle from arc_center) ────────────────────
# Forward cannons use a narrow 25° cone (12.5° half), missiles a slightly
# wider 35° cone, capital fore/aft turrets 60° (30° half), broadsides 90°.
const ARC_NARROW   := 0.21817   # 12.5° — forward cannon half
const ARC_MISSILE  := 0.30543   # 17.5° — missile launcher half
const ARC_QUARTER  := 0.52360   # 30°   — capital fore/aft half
const ARC_BROAD    := 0.78540   # 45°   — capital broadside half
const ARC_REAR     := 1.57080   # 90°   — wing rear turret half (180° total)
const ARC_OMNI     := 3.15      # ≥ π   — turret has no blind spot

# Projectile motion
const MISSILE_SPEED  := 380.0
const MISSILE_TURN   := 3.0       # rad/s homing turn-rate cap
const MISSILE_TTL    := 1.8
const MISSILE_HIT_R  := 14.0
const TORPEDO_SPEED  := 230.0
const TORPEDO_TTL    := 3.0
const TORPEDO_HIT_R  := 16.0
const TRACER_LIFE    := 0.10

# Ordnance loads  [missiles, ammo, torpedoes]  — 0 = not carried
const WING_ORDNANCE: Dictionary = {
	"SCOUT":         [4,  12,  0],
	"FIGHTER":       [8,  20,  0],
	"HEAVY_FIGHTER": [10, 24,  0],
	"BOMBER":        [0,  16, 6],
	"GUNSHIP":       [0,  36,  0],
	"SHUTTLE":       [0,   0,  0],
	"RECON":         [6,  14,  0],
	"FRIGATE":       [0,   0,  0],   # capital — no WINCHESTER tracking
	"DESTROYER":     [0,   0,  0],
	"CRUISER":       [0,   0,  0],
}

# ---------------------------------------------------------------------------
# Hardpoint table — per unit_type, an array of weapon definitions.
# Each weapon dict (defaults filled by _make_weapons_for):
#   kind:         "cannon" (hitscan) | "missile" | "torpedo"
#   ordnance:     "ammo" | "missile" | "torpedo" | "none" (capital — never depletes)
#   arc_center:   radians offset from forward (0=fore, PI=aft, ±PI/2 = port/star)
#   arc_half:     half-angle in radians; >= PI is treated as omni
#   range:        max engagement distance (world units)
#   cd_max:       reload time in seconds
#   damage_mul:   multiplier on attacker.attack_power roll (default 1.0)
#   bias_capital: extra damage_mul vs capital-class targets (default 1.0)
#   bias_fighter: extra damage_mul vs fighter-class targets (default 1.0)
#   hp_x, hp_y:   SVG-space hardpoint anchor (for muzzle flash; default 0,0)
# ---------------------------------------------------------------------------
const WEAPONS_TABLE: Dictionary = {
	# ── Player wings ───────────────────────────────────────────────────────
	"SCOUT": [
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 110.0, "cd_max": 0.45, "damage_mul": 0.55, "hp_y": -3.0},
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 220.0, "cd_max": 3.5,  "damage_mul": 1.0,  "hp_y": -3.0},
	],
	"FIGHTER": [
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 130.0, "cd_max": 0.45, "damage_mul": 0.6, "hp_y": -4.0},
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 230.0, "cd_max": 3.0,  "damage_mul": 1.0, "hp_y": -4.0},
	],
	"HEAVY_FIGHTER": [
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 150.0, "cd_max": 0.40, "damage_mul": 0.7, "hp_y": -5.0},
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 240.0, "cd_max": 2.8,  "damage_mul": 1.0, "hp_y": -5.0},
		# Rear turret — light defensive cannon, 180° rear arc
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI,  "arc_half": ARC_REAR,    "range": 120.0, "cd_max": 0.7,  "damage_mul": 0.4, "hp_y":  4.0},
	],
	"BOMBER": [
		# Heavy forward cannon — anti-capital bias (penetrates armor)
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 170.0, "cd_max": 0.7,  "damage_mul": 0.85, "bias_capital": 1.6, "hp_y": -6.0},
		# Torpedo — long range, heavy, narrow arc
		{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0, "arc_half": 0.17453,     "range": 280.0, "cd_max": 5.5,  "damage_mul": 1.0,  "bias_capital": 1.3, "hp_y": -6.0},
		# Rear turret — light, anti-fighter bias
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI,  "arc_half": ARC_REAR,    "range": 110.0, "cd_max": 0.65, "damage_mul": 0.35, "bias_fighter": 1.5, "hp_y":  6.0},
	],
	"GUNSHIP": [
		# 4 omni turrets at corners — covers any direction
		{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 130.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x":  4.0, "hp_y": -2.0},
		{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 130.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x": -4.0, "hp_y": -2.0},
		{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 130.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x":  4.0, "hp_y":  2.0},
		{"kind": "cannon", "ordnance": "ammo", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 130.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x": -4.0, "hp_y":  2.0},
	],
	"SHUTTLE": [],
	"RECON": [
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 110.0, "cd_max": 0.55, "damage_mul": 0.55, "hp_y": -3.0},
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 200.0, "cd_max": 4.0,  "damage_mul": 1.0,  "hp_y": -3.0},
	],
	# ── Player capital wings (fore/aft, broadside blind on Frigate) ───────
	"FRIGATE": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_BROAD, "range": 155.0, "cd_max": 0.9, "damage_mul": 0.7, "hp_y": -8.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,  "arc_half": ARC_BROAD, "range": 130.0, "cd_max": 1.0, "damage_mul": 0.5, "hp_y":  8.0},
	],
	"DESTROYER": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 175.0, "cd_max": 0.85, "damage_mul": 0.55, "hp_y": -10.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,   "arc_half": ARC_BROAD,   "range": 175.0, "cd_max": 0.85, "damage_mul": 0.45, "hp_x":  6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2,  "arc_half": ARC_BROAD,   "range": 175.0, "cd_max": 0.85, "damage_mul": 0.45, "hp_x": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,     "arc_half": ARC_QUARTER, "range": 175.0, "cd_max": 1.0,  "damage_mul": 0.4,  "hp_y":  10.0},
	],
	"CRUISER": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 205.0, "cd_max": 1.0, "damage_mul": 0.55, "hp_y": -14.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 205.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_y":  14.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 205.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x": -8.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 205.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x": -8.0, "hp_y":  6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_BROAD,   "range": 205.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x":  8.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_BROAD,   "range": 205.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x":  8.0, "hp_y":  6.0},
	],
	# ── Enemy capitals (lowercase keys match unit_type) ───────────────────
	"frigate": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_BROAD, "range": 110.0, "cd_max": 0.9, "damage_mul": 0.65, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,  "arc_half": ARC_BROAD, "range":  95.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_y":  6.0},
	],
	"destroyer": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 155.0, "cd_max": 0.85, "damage_mul": 0.55, "hp_y": -8.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_BROAD,   "range": 155.0, "cd_max": 0.85, "damage_mul": 0.45, "hp_x":  5.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 155.0, "cd_max": 0.85, "damage_mul": 0.45, "hp_x": -5.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 155.0, "cd_max": 1.0,  "damage_mul": 0.4,  "hp_y":  8.0},
	],
	"cruiser": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 220.0, "cd_max": 1.0, "damage_mul": 0.55, "hp_y": -12.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 220.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_y":  12.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 220.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x": -8.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 220.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x": -8.0, "hp_y":  6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_BROAD,   "range": 220.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x":  8.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_BROAD,   "range": 220.0, "cd_max": 1.0, "damage_mul": 0.5,  "hp_x":  8.0, "hp_y":  6.0},
	],
	"carrier": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 180.0, "cd_max": 1.5, "damage_mul": 0.6, "hp_y": -14.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 180.0, "cd_max": 1.5, "damage_mul": 0.6, "hp_y":  14.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_QUARTER, "range": 180.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_x": -10.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_QUARTER, "range": 180.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_x":  10.0},
	],
	# Player carrier — keyed separately to differentiate from enemy "carrier"
	"PLAYER_CARRIER": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 160.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_y": -14.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 160.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_y":  14.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_QUARTER, "range": 160.0, "cd_max": 1.5, "damage_mul": 0.4, "hp_x": -10.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_QUARTER, "range": 160.0, "cd_max": 1.5, "damage_mul": 0.4, "hp_x":  10.0},
	],
	# Defense station — 4 omni point-defense turrets (no rotation, fortified)
	"station": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 180.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x":  6.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 180.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x": -6.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 180.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x":  6.0, "hp_y":  6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 180.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x": -6.0, "hp_y":  6.0},
	],
	"transport": [],
}

# Carrier reload costs per full wing resupply (fraction of carrier stores)
const RELOAD_ROCKETS     := 0.05
const RELOAD_MUNITIONS   := 0.03
const RELOAD_TORPS       := 0.06
const FUEL_COST_RTB      := 0.01

# ---------------------------------------------------------------------------
# Wing orders
# ---------------------------------------------------------------------------
enum WingOrder { ESCORT, INTERCEPT, STRIKE, PATROL, RTB, SCOUT, WAYPOINT }
const ORDER_LABELS := ["ESCORT", "INTERCEPT", "STRIKE", "PATROL", "RTB", "SCOUT"]

# ---------------------------------------------------------------------------
# Inner unit class
# ---------------------------------------------------------------------------
class TUnit:
	var id: int = 0
	var team: int = 0          # 0 friendly / 1 enemy
	var unit_type: String = "" # "carrier","cruiser","destroyer","frigate" or wing key
	var is_wing: bool = false
	var is_carrier: bool = false
	var is_primary_target: bool = false

	var position: Vector2 = Vector2.ZERO
	var facing: float = 0.0    # radians

	# Physics
	var velocity: Vector2 = Vector2.ZERO
	var accel: float = 600.0   # units/s²
	var turn_rate: float = 3.0 # rad/s

	var hull: float = 1.0
	var speed: float = 60.0
	var attack_power: float = 0.5
	var defense: float = 0.30
	var attack_range: float = 120.0
	var detect_range: float = 400.0

	# Wing-specific
	var wing_idx: int = -1
	var order: int = 0         # WingOrder value
	var strike_target_id: int = -1
	var docked: bool = false      # RTB complete
	var dock_timer: float = 0.0   # seconds remaining before relaunch allowed
	var repair_rate: float = 0.0  # hull per second restored while docked
	var kills: int = 0
	var initial_hull: float = 1.0

	# Ordnance — depleted per attack; 0 on irrelevant types
	var missiles:   int = 0   # scout, fighter, heavy_fighter
	var ammo:       int = 0   # scout, fighter, heavy_fighter, gunship, bomber
	var torpedoes:  int = 0   # bomber
	var max_missiles:  int = 0
	var max_ammo:      int = 0
	var max_torpedoes: int = 0

	# Carrier-specific
	var waypoints: Array = []  # Array[Vector2]

	# Enemy AI
	var ai_state: String = "patrol"
	var patrol_center: Vector2 = Vector2.ZERO
	var patrol_radius: float = 100.0
	var patrol_angle: float = 0.0
	var target_id: int = -1

	# Special roles
	var is_station:      bool    = false
	var is_escort_target: bool   = false
	var destination:     Vector2 = Vector2.ZERO
	var is_stealth:      bool    = false
	# Friendly (team 0) NPC capital ship from the sector's friendly_fleet —
	# used by BATTLE missions. Patrol/pursue/attack the same way enemies do
	# but seeks team-1 targets.
	var is_npc_capital:  bool    = false

	# Hardpoints — populated from WEAPONS_TABLE on spawn / relaunch
	var weapons: Array = []   # Array[Dictionary] — see WEAPONS_TABLE for shape

	# Trail (scouts + fighters)
	var trail: Array = []
	const TRAIL_MAX := 14

	func push_trail() -> void:
		trail.append(position)
		if trail.size() > TRAIL_MAX:
			trail.pop_front()

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _units: Dictionary = {}     # id → TUnit
var _next_id := 0
var _carrier_id      := -1
var _carrier_prev_hull := 1.0   # previous-frame hull, used to detect new damage
var _scramble_cooldown := 0.0   # suppresses duplicate scramble notifications
var _primary_id      := -1
var _selected_id     := -1      # selected wing id

var _pulse        := 0.0
var _paused       := false
var _mission_time := 0.0    # seconds since mission start (paused with _paused)

# Fog of war — last known position of each enemy (id → {pos, facing, type})
var _last_known: Dictionary = {}

# Hit flash records {pos, ttl}
var _flashes: Array = []
var _explosions: Array = []   # [{pos, ttl, life, scale, capital, debris[]}]
var _jump_flashes: Array = [] # [{pos, ttl, life}] — F8 jump-in flash

# Map hazards — nebulas (sensor obscurer, both teams) and asteroid fields
# (impassable to capitals, traversable by small craft). Mission-only state.
# Schema:
#   Nebula:        {kind: "nebula",   center: Vector2, radius: float, blobs: Array}
#                  blobs := [{off: Vector2, r: float}]  (overlapping circle union)
#   AsteroidField: {kind: "asteroid", center: Vector2, radius: float, rocks: Array}
#                  rocks := [{off: Vector2, r: float}]  (individual asteroid blips)
var _hazards: Array = []
const NEBULA_SENSOR_MULT  := 0.5     # detect range multiplier inside any nebula
const ASTEROID_PUSH_MARGIN := 24.0   # extra repulsion buffer outside the field rim

# Enemy capital ships destroyed during this mission (per class). Reported back
# to WarStateManager via GameManager.return_to_base on RTB so the sector's
# enemy_fleet decrements directly.
var _enemy_killed_by_class: Dictionary = {
	"frigates":   0,
	"destroyers": 0,
	"cruisers":   0,
	"carriers":   0,
}
const _ENEMY_TYPE_TO_CLASS := {
	"frigate":   "frigates",
	"destroyer": "destroyers",
	"cruiser":   "cruisers",
	"carrier":   "carriers",
}

# Friendly NPC capital losses during BATTLE missions — reported back via
# GameManager so the sector's friendly_fleet decrements like enemy kills do.
var _friendly_killed_by_class: Dictionary = {
	"frigates":   0,
	"destroyers": 0,
	"cruisers":   0,
	"carriers":   0,
}

# Cannon tracers — short fading lines from shooter to target at fire-time.
# Each: {from: Vector2, to: Vector2, ttl: float, life: float, col: Color}
var _tracers: Array = []

# Simulated projectiles (missiles / torpedoes). Each:
# {kind: "missile"|"torpedo", pos, vel, target_id, team, ttl, life,
#  attacker_id, damage_mul, bias_capital, bias_fighter, attack_power, defense_seed}
var _projectiles: Array = []

# Full-screen red vignette when carrier takes damage
var _carrier_hit_flash: float = 0.0

# Mission outcome
var _mission_state := "active"  # "active" | "success" | "failure"
var _end_timer     := 0.0
var _end_label     := ""

var _mission: MissionData = null

# HUD order-button rects (set during _draw)
var _order_btn_rects: Array = []   # Array[Rect2], indexed by WingOrder
var _order_btn_hover := -1

# ---------------------------------------------------------------------------
# Mission-specific state
# ---------------------------------------------------------------------------
var _station_id  := -1
var _escort_id   := -1
var _escort_dest := Vector2.ZERO

# DEFEND waves
var _wave_data:         Array  = []
var _wave_num:          int    = 0
var _wave_timer:        float  = 0.0
var _all_waves_spawned: bool   = false
const WAVE_INTERVAL := 28.0

# RECON scan zone
var _scan_center:   Vector2 = Vector2.ZERO
var _scan_radius:   float   = 200.0
var _scan_progress: float   = 0.0
var _scan_done:     bool    = false
const SCAN_DURATION := 5.0

# Encounter / jump points
var _jump_points: Array = []   # Array[Vector2]
var _encounter_timer: float = 0.0

# General notification (wave incoming, encounter, etc.)
var _notif_msg: String = ""
var _notif_ttl: float  = 0.0

# ---------------------------------------------------------------------------
# Resupply state
var _resupply_called  := false
var _resupply_done    := false
var _transport_id     := -1
var _btn_resupply     := Rect2()
var _resupply_hover   := false
var _resupply_msg     := ""
var _resupply_msg_ttl := 0.0

# Inspected enemy (right-click info tooltip)
var _inspect_id := -1

# §16 Order rosette — opened by right-clicking on a selected friendly wing
var _rosette_open    := false
var _rosette_center  := Vector2.ZERO   # screen-space anchor
var _rosette_wing_id := -1
var _rosette_hover   := -1             # slice index, or -1 for none
var _rosette_cursor  := Vector2.ZERO   # last cursor position (screen)

# Fog of war — enemy IDs currently detected by a friendly unit
var _visible_enemy_ids: Dictionary = {}

# Hangar panel — docked wing rows and launch button for selected docked wing
var _hangar_row_rects: Dictionary = {}   # unit_id → Rect2
var _hangar_hover_id:  int        = -1
var _btn_launch_wing   := Rect2()
var _launch_wing_hover := false

# Minimap rect
const MM_X := 1110.0
const MM_Y :=  590.0
const MM_W :=  162.0
const MM_H :=  122.0

# ---------------------------------------------------------------------------
# _ready
# ---------------------------------------------------------------------------

func _ready() -> void:
	_mission = GameManager.current_mission
	if _mission == null:
		_mission = MissionGenerator.generate_mission()
	_spawn_all()
	# Center camera on carrier
	if _carrier_id in _units:
		cam_pos = _units[_carrier_id].position
	# Auto-select first wing
	for u in _units.values():
		if u.is_wing and not u.docked:
			_selected_id = u.id
			break
	set_process_input(true)


# ---------------------------------------------------------------------------
# _process
# ---------------------------------------------------------------------------

func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)

	# Camera pan from held keys (allowed while paused)
	var pd := _pan_dir()
	if pd != Vector2.ZERO:
		cam_pos += pd * PAN_SPEED * delta / cam_zoom

	if _paused:
		queue_redraw()
		return

	if _mission_state == "active":
		_mission_time += delta

	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked:
			continue
		if unit.team == 0:
			_move_friendly(unit, delta)
		else:
			_move_enemy(unit, delta)
		unit.push_trail()

	_apply_separation(delta)

	_update_weapons(delta)
	_advance_projectiles(delta)

	# Decay tracers
	_tracers = _tracers.filter(func(tr): return tr.ttl > 0.0)
	for tr in _tracers:
		tr.ttl -= delta

	# Decay flashes
	_flashes = _flashes.filter(func(f): return f.ttl > 0.0)
	for f in _flashes:
		f.ttl -= delta

	# Decay explosions
	_explosions = _explosions.filter(func(e): return e.ttl > 0.0)
	for e in _explosions:
		e.ttl -= delta

	# Decay jump-in flashes (F8 — ~6-frame ≈ 0.10 s)
	_jump_flashes = _jump_flashes.filter(func(j): return j.ttl > 0.0)
	for j in _jump_flashes:
		j.ttl -= delta

	# Decay carrier hit flash
	if _carrier_hit_flash > 0.0:
		_carrier_hit_flash = maxf(0.0, _carrier_hit_flash - delta * 1.8)

	# DEFEND wave timer
	if not _all_waves_spawned and not _wave_data.is_empty():
		_wave_timer -= delta
		if _wave_timer <= 0.0:
			_wave_timer = WAVE_INTERVAL
			_spawn_next_wave()

	# RECON scan progress
	if _scan_center != Vector2.ZERO and not _scan_done:
		var in_zone := false
		for u in _units.values():
			if u.team == 0 and u.is_wing and not u.docked and u.hull > 0.0:
				if u.position.distance_to(_scan_center) <= _scan_radius:
					in_zone = true
					break
		if in_zone:
			_scan_progress = minf(_scan_progress + delta, SCAN_DURATION)
			if _scan_progress >= SCAN_DURATION:
				_scan_done = true
				_notif("SCAN COMPLETE", 3.0)
		else:
			_scan_progress = maxf(0.0, _scan_progress - delta * 0.4)

	# Stealth encounter timer
	if _jump_points.size() > 0 and _mission_state == "active":
		_encounter_timer -= delta
		if _encounter_timer <= 0.0:
			_encounter_timer = 180.0
			if randf() < 0.03:
				_maybe_stealth_encounter()

	# Notification timer
	if _notif_ttl > 0.0:
		_notif_ttl -= delta

	# Resupply dock check
	if _transport_id in _units and _carrier_id in _units:
		var tr: TUnit = _units[_transport_id]
		if tr.hull > 0.0 and not _resupply_done:
			if _units[_carrier_id].position.distance_to(tr.position) <= DOCK_RANGE:
				_do_resupply()
		elif tr.hull <= 0.0 and not _resupply_done:
			_resupply_msg     = "TRANSPORT DESTROYED"
			_resupply_msg_ttl = 3.0

	if _resupply_msg_ttl > 0.0:
		_resupply_msg_ttl -= delta

	# Tick rearm timers and repair hull for docked wings
	for unit: TUnit in _units.values():
		if unit.is_wing and unit.docked and unit.hull > 0.0 and unit.dock_timer > 0.0:
			unit.dock_timer = maxf(0.0, unit.dock_timer - delta)
			unit.hull = minf(1.0, unit.hull + unit.repair_rate * delta)

	# Auto-scramble: if the carrier just took damage, launch every ready wing
	if _scramble_cooldown > 0.0:
		_scramble_cooldown = maxf(0.0, _scramble_cooldown - delta)
	if _carrier_id in _units and _mission_state == "active":
		var ch: float = (_units[_carrier_id] as TUnit).hull
		if ch < _carrier_prev_hull - 0.0001:
			_scramble_ready_wings()
		_carrier_prev_hull = ch

	if _mission_state == "active":
		_check_mission()
	elif _mission_state in ["success", "failure"]:
		_end_timer -= delta
		if _end_timer <= 0.0:
			_finish()

	_update_visibility()
	queue_redraw()


# ---------------------------------------------------------------------------
# Fog of war
# ---------------------------------------------------------------------------

func _update_visibility() -> void:
	_visible_enemy_ids.clear()
	# Primary target is always revealed (mission objective)
	if _primary_id in _units:
		_visible_enemy_ids[_primary_id] = true
	for enemy: TUnit in _units.values():
		if enemy.team != 1 or enemy.hull <= 0.0:
			continue
		if _visible_enemy_ids.has(enemy.id):
			continue
		var enemy_in_neb := _in_nebula(enemy.position)
		for friendly: TUnit in _units.values():
			if friendly.team != 0 or friendly.hull <= 0.0 or friendly.docked:
				continue
			if friendly.detect_range <= 0.0:
				continue
			# Nebulas obscure both ways: half sensor range if either party is
			# inside the cloud.
			var eff_range: float = friendly.detect_range
			if enemy_in_neb or _in_nebula(friendly.position):
				eff_range *= NEBULA_SENSOR_MULT
			if friendly.position.distance_to(enemy.position) <= eff_range:
				_visible_enemy_ids[enemy.id] = true
				break
	# Update last-known positions for all currently visible enemies
	for id: int in _visible_enemy_ids:
		if id in _units:
			var u: TUnit = _units[id]
			_last_known[id] = {
				"pos": u.position,
				"facing": u.facing,
				"type": u.unit_type,
				"last_seen": _mission_time,
			}
	# Prune last-known entries for dead enemies
	for id: int in _last_known.keys():
		if id in _units and (_units[id] as TUnit).hull <= 0.0:
			_last_known.erase(id)


# ---------------------------------------------------------------------------
# _draw
# ---------------------------------------------------------------------------

func _draw() -> void:
	_draw_world()
	_draw_hud()


func _draw_world() -> void:
	# Background
	draw_rect(Rect2(0, 0, 1280, 720), C_BG)
	_draw_grid()

	# Map hazards (drawn early so units render on top)
	_draw_hazards()

	# Scan zone
	if _scan_center != Vector2.ZERO:
		_draw_scan_zone()

	# Escort destination marker
	if _escort_dest != Vector2.ZERO:
		var dsp := w2s(_escort_dest)
		if _on_screen(dsp, 40.0):
			draw_arc(dsp, 18.0, 0.0, TAU, 24, Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.55), 1.2)
			draw_arc(dsp, 6.0,  0.0, TAU, 12, C_ACCENT, 1.5)
			draw_string(ThemeDB.fallback_font, dsp + Vector2(10, 4),
				"EXIT", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# Jump point indicators
	for jp in _jump_points:
		var jps := w2s(jp)
		if _on_screen(jps, 20.0):
			draw_arc(jps, 10.0, 0.0, TAU, 12,
				Color(C_ENEMY.r, C_ENEMY.g, C_ENEMY.b, 0.35 + abs(sin(_pulse)) * 0.25), 1.0)
			draw_string(ThemeDB.fallback_font, jps + Vector2(12, 4),
				"JP", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

	# Station hull bar in world space
	if _station_id in _units:
		var st: TUnit = _units[_station_id]
		if st.hull > 0.0:
			var ssp := w2s(st.position)
			_draw_hull_bar(ssp.x - 24, ssp.y - 30, 48, 5, st.hull, _pct_col(st.hull))

	# Carrier waypoints
	if _carrier_id in _units:
		_draw_waypoints(_units[_carrier_id])

	# Wing waypoints (selected wing only)
	if _selected_id in _units:
		var sw: TUnit = _units[_selected_id]
		if sw.is_wing and not sw.waypoints.is_empty():
			_draw_wing_waypoints(sw)

	# Unit range rings for selected wing
	if _selected_id in _units:
		var su: TUnit = _units[_selected_id]
		if su.is_wing and not su.docked:
			var rsp := w2s(su.position)
			draw_arc(rsp, su.attack_range * cam_zoom, 0.0, TAU, 48,
				Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.18), 1.0)

	# Primary target range ring (always visible)
	if _primary_id in _units:
		var pt: TUnit = _units[_primary_id]
		if pt.hull > 0.0:
			var psp := w2s(pt.position)
			draw_arc(psp, pt.attack_range * cam_zoom, 0.0, TAU, 48,
				Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, 0.15), 1.0)

	# Detection radius rings for friendly units (§06 F6: outer disk + ring,
	# inner ring at ~55% radius, all at low alpha)
	for unit: TUnit in _units.values():
		if unit.team != 0 or unit.hull <= 0.0 or unit.docked or unit.detect_range <= 0.0:
			continue
		var dsp := w2s(unit.position)
		var r_out: float = unit.detect_range * cam_zoom
		var r_in:  float = r_out * 0.556       # 20/36 from F6 spec
		# Faint disk fill (8% accent), drawn as a 64-segment filled poly
		var disk_pts := PackedVector2Array()
		for i in 64:
			var a: float = (TAU * float(i)) / 64.0
			disk_pts.append(dsp + Vector2(cos(a), sin(a)) * r_out)
		draw_colored_polygon(disk_pts,
			Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.05))
		# Outer rim (40% alpha)
		draw_arc(dsp, r_out, 0.0, TAU, 48,
			Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.18), 0.8)
		# Inner ring (40% alpha, thin)
		draw_arc(dsp, r_in, 0.0, TAU, 36,
			Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.14), 0.6)

	# Trails — F1 6-dot fade: nose-anchored dots sized 1.0→0.4, opacity 1→0.16,
	# first 3 in unit colour and last 3 dimmed.
	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked:
			continue
		if unit.team == 1 and not _visible_enemy_ids.has(unit.id):
			continue
		if unit.trail.size() >= 2 and (unit.is_wing or unit.unit_type == "frigate"):
			var col := C_FRIENDLY if unit.team == 0 else C_ENEMY
			var dim := Color(col.r * 0.55, col.g * 0.55, col.b * 0.55)
			var n_trail: int = unit.trail.size()
			for k in 6:
				# Sample from newest (back of array) toward older
				var idx: int = n_trail - 1 - k * 2
				if idx < 0:
					break
				var p := w2s(unit.trail[idx])
				var r: float = 1.0 - k * 0.12
				var op: float = 1.0 - k * 0.14
				var c: Color = col if k < 3 else dim
				draw_circle(p, r, Color(c.r, c.g, c.b, op))

	# Jump-in flashes — F8: white core line + accent flanks, ≈92 px tall
	for j in _jump_flashes:
		var jp := w2s(j.pos)
		var t: float = clampf(j.ttl / j.life, 0.0, 1.0)        # 1 → 0
		var half: float = 46.0
		draw_line(jp + Vector2(0, -half), jp + Vector2(0,  half),
			Color(1, 1, 1, t), 2.0)
		draw_line(jp + Vector2(0, -half), jp + Vector2(0,  half),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.6 * t), 1.0)
		draw_line(jp + Vector2(-2, -half), jp + Vector2(-2,  half),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.3 * t), 0.4)
		draw_line(jp + Vector2( 2, -half), jp + Vector2( 2,  half),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.3 * t), 0.4)

	# Units
	for unit: TUnit in _units.values():
		if unit.docked:
			continue
		if unit.team == 1 and not _visible_enemy_ids.has(unit.id):
			continue
		_draw_unit(unit)

	# Ghost blips for enemies last seen but currently out of fog-of-war detection
	for id: int in _last_known:
		if _visible_enemy_ids.has(id):
			continue   # currently visible — already drawn above
		var lk: Dictionary = _last_known[id]
		var ghost_sp := w2s(lk["pos"] as Vector2)
		if not _on_screen(ghost_sp, 24.0):
			continue
		var ghost_col := Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.45)
		match lk["type"] as String:
			"carrier":   _blip_enemy_carrier(ghost_sp, ghost_col)
			"cruiser":   _blip_cruiser(ghost_sp, ghost_col)
			"destroyer": _blip_destroyer(ghost_sp, ghost_col)
			"frigate":   _blip_frigate(ghost_sp, ghost_col, false)
			_:           _blip_cruiser(ghost_sp, ghost_col)
		# §06 F7 — dashed-diamond tracking bracket around ghost
		var bracket: Array = [
			Vector2(0, -32), Vector2(32, 0), Vector2(0, 32), Vector2(-32, 0)
		]
		_svg_dashed_poly(ghost_sp, _CAP_FWD, _CAP_PERP, bracket,
			Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.5), 1.2, 3.0, 3.0)
		# "?" marker beside ghost + "LAST KNOWN T-MM:SS" sublabel (§11)
		var dim_col := Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.65)
		draw_string(ThemeDB.fallback_font, ghost_sp + Vector2(14, -10),
			"?", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, dim_col)
		var since: float = _mission_time - float(lk.get("last_seen", _mission_time))
		var lk_lbl := "LAST KNOWN T-%02d:%02d" % [int(since / 60.0), int(since) % 60]
		draw_string(ThemeDB.fallback_font, ghost_sp + Vector2(-32, 26),
			lk_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.55))

	# Projectiles — missiles (dot + 6-dot fading trail) and torpedoes (wave-line)
	for p: Dictionary in _projectiles:
		var psp := w2s(p["pos"] as Vector2)
		var pcol: Color = C_FRIENDLY if int(p["team"]) == 0 else C_ENEMY
		var pdim := Color(pcol.r * 0.55, pcol.g * 0.55, pcol.b * 0.55)
		var vel: Vector2 = p["vel"]
		var back := -vel.normalized()
		if String(p["kind"]) == "missile":
			# 6-dot trail behind, sized 1.0→0.4, opacity 1→0.16; first 3 in unit
			# colour, last 3 dimmed (mirrors unit trail look from SPRITES.md F1)
			for k in 6:
				var tr_p := psp + back * (4.0 + k * 5.0) * cam_zoom
				var r: float = 1.0 - k * 0.12
				var op: float = 1.0 - k * 0.14
				var c: Color = pcol if k < 3 else pdim
				draw_circle(tr_p, r, Color(c.r, c.g, c.b, op))
			draw_circle(psp, 1.6, pcol)
		else:
			# Torpedo: 2 px solid line, slight wave (SPRITES.md F2)
			var tail := psp + back * 14.0 * cam_zoom
			draw_line(tail, psp, pcol, 2.0)
			# Tiny wave kink — perpendicular jitter at midpoint
			var perp := Vector2(-back.y, back.x)
			var mid := (tail + psp) * 0.5 + perp * sin(_pulse * 4.0) * 1.5
			draw_line(tail, mid, Color(pcol.r, pcol.g, pcol.b, 0.6), 1.4)
			draw_line(mid, psp, Color(pcol.r, pcol.g, pcol.b, 0.6), 1.4)

	# Cannon tracers — short fading line shooter→target
	for tr: Dictionary in _tracers:
		var t_alpha: float = clampf(float(tr["ttl"]) / float(tr["life"]), 0.0, 1.0)
		var tc: Color = tr["col"]
		draw_line(w2s(tr["from"] as Vector2), w2s(tr["to"] as Vector2),
			Color(tc.r, tc.g, tc.b, t_alpha), 1.0)

	# Hit flashes — F3 burst: cross + diagonals + bright center
	for f in _flashes:
		var sp := w2s(f.pos)
		var alpha := clampf(f.ttl / 0.28, 0.0, 1.0)
		var col := Color(C_FLASH.r, C_FLASH.g, C_FLASH.b, alpha)
		var diag := Color(C_FLASH.r, C_FLASH.g, C_FLASH.b, alpha * 0.5)
		draw_line(sp + Vector2(0, -6), sp + Vector2(0,  6), col, 1.4)
		draw_line(sp + Vector2(-6, 0), sp + Vector2( 6, 0), col, 1.4)
		draw_line(sp + Vector2(-4, -4), sp + Vector2( 4, 4), diag, 1.4)
		draw_line(sp + Vector2( 4, -4), sp + Vector2(-4, 4), diag, 1.4)
		draw_circle(sp, 1.0, Color(1, 1, 1, alpha))

	# Unit-death explosions — geometry mirrors SVG §6 F4/F5 with progression
	# scaling t in [0,1] over the explosion's lifetime.
	# F4 small  : ACC r=14 @0.4 sw=0.8 / WARN r=9 @0.7 sw=1.0 / cream r=4 fill
	# F5 capital: ACC r=36 @0.25 sw=0.6 / ACC r=28 @0.4 sw=0.8 / WARN r=20 @0.6
	#             sw=1.0 / amber r=12 @0.85 sw=1.4 / cream r=6 fill + 6 debris
	var C_F_AMBER := Color(1.0, 0.70, 0.23)          # #FFB23A inner ring
	var C_F_CREAM := Color(1.0, 0.92, 0.63)          # #FFEAA0 core
	for e in _explosions:
		var sp := w2s(e.pos)
		var t: float = 1.0 - clampf(e.ttl / e.life, 0.0, 1.0)   # 0 → 1
		var fade: float = 1.0 - t
		var s: float = e.scale                                  # ring radius factor
		if e.capital:
			draw_arc(sp, 36.0 * s * t, 0.0, TAU, 32,
				Color(0.22, 0.92, 0.48, 0.25 * fade), 0.6)
			draw_arc(sp, 28.0 * s * t, 0.0, TAU, 28,
				Color(0.22, 0.92, 0.48, 0.40 * fade), 0.8)
			draw_arc(sp, 20.0 * s * t, 0.0, TAU, 24,
				Color(0.92, 0.82, 0.12, 0.60 * fade), 1.0)
			draw_arc(sp, 12.0 * s * t, 0.0, TAU, 20,
				Color(C_F_AMBER.r, C_F_AMBER.g, C_F_AMBER.b, 0.85 * fade), 1.4)
			var core_r5: float = 6.0 * s * (1.0 - t * 0.4)
			draw_circle(sp, core_r5, Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))
			for d in e.debris:
				var dp: Vector2 = d
				draw_circle(sp + dp * t, 1.0,
					Color(0.92, 0.82, 0.12, fade))
		else:
			draw_arc(sp, 14.0 * s * t, 0.0, TAU, 24,
				Color(0.22, 0.92, 0.48, 0.40 * fade), 0.8)
			draw_arc(sp, 9.0 * s * t, 0.0, TAU, 20,
				Color(0.92, 0.82, 0.12, 0.70 * fade), 1.0)
			var core_r4: float = 4.0 * s * (1.0 - t * 0.4)
			draw_circle(sp, core_r4, Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))

	# Carrier hit vignette (full-screen red tint)
	if _carrier_hit_flash > 0.0:
		var fa := clampf(_carrier_hit_flash * 0.55, 0.0, 0.38)
		draw_rect(Rect2(0, 0, 1280, 720), Color(0.85, 0.04, 0.04, fa))


func _draw_hud() -> void:
	var font := ThemeDB.fallback_font

	# ── Top status bar (two rows, 44 px total) ────────────────────────────
	# Layout per SPRITES.md §7: left grid (mission/target row + resbar row),
	# right RESUPPLY panel with danger-tint left border.
	draw_rect(Rect2(0, 0, 1280, 44), C_HUD_BG)
	draw_line(Vector2(0, 44), Vector2(1280, 44), C_HUD_BDR, 1.0)

	# Mission badge (left edge, vertically centered across both rows)
	if _mission:
		MissionBadge.draw(self, Vector2(22, 22),
			_mission.mission_type, _mission.threat_level, 0.55)

	# Row 1 — mission type → primary target name + inline hp bar
	var mt_label: String = _mission.type_label() if _mission else "TACTICAL"
	draw_string(font, Vector2(46, 16), mt_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)
	var arrow_x := 46.0 + float(mt_label.length()) * 7.5
	draw_string(font, Vector2(arrow_x, 16), "→",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_DIM)

	var target_x := arrow_x + 14.0
	if _primary_id in _units:
		var pt: TUnit = _units[_primary_id]
		var pt_name: String = WarStateManager.sectors[_mission.target_sector_idx].sector_name \
			if _mission else "TARGET"
		var ut := pt.unit_type.to_upper() if pt.unit_type != "" else "TARGET"
		var t_label := "%s · \"%s\"" % [ut, pt_name.to_upper()]
		draw_string(font, Vector2(target_x, 16), t_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DANGER)
		# Inline mini hp bar (matches .resbar .track 120×8, scaled to 70×6)
		var ihp_x := target_x + float(t_label.length()) * 6.6
		_draw_resbar_track(ihp_x, 11, 70, 6, pt.hull, C_DANGER)

	# Zoom indicator (row 1 far right of left zone)
	draw_string(font, Vector2(880, 16), "ZOOM %.1fx" % cam_zoom,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# Row 2 — carrier resbar trio: HULL · FUEL · AMMO
	if _carrier_id in _units:
		var ch: float = (_units[_carrier_id] as TUnit).hull
		_draw_resbar(font, 46, 28, "HULL", ch, _pct_col(ch))
		_draw_resbar(font, 290, 28, "FUEL", GameManager.fuel, _pct_col(GameManager.fuel))
		_draw_resbar(font, 534, 28, "AMMO", GameManager.munitions, _pct_col(GameManager.munitions))

	# ── CALL RESUPPLY panel (right, danger-tint per SVG topbar .right) ────
	var can_resupply := _can_call_resupply()
	_btn_resupply = Rect2(960, 0, 320, 44)
	var rb_bg: Color
	var rb_bdr: Color
	var rb_txt: Color
	if can_resupply:
		# Ready: accent green chrome
		rb_bg = Color(0.04, 0.16, 0.10) if _resupply_hover else Color(0.02, 0.10, 0.06)
		rb_bdr = C_ACCENT
		rb_txt = C_ACCENT
	elif _resupply_called and not _resupply_done:
		# In transit: warn amber
		rb_bg = Color(0.10, 0.08, 0.02)
		rb_bdr = C_WARN
		rb_txt = C_WARN
	else:
		# Disabled: danger-fill red panel
		rb_bg = Color(0.12, 0.03, 0.03)
		rb_bdr = Color(0.60, 0.20, 0.20)
		rb_txt = Color(0.92, 0.22, 0.22)
	draw_rect(_btn_resupply, rb_bg)
	# Left edge accent stripe
	draw_line(Vector2(_btn_resupply.position.x, 0),
		Vector2(_btn_resupply.position.x, 44), rb_bdr, 2.0)
	# Bracket-style label per SVG "[ RESUPPLY ]"
	var rb_label := "[ RESUPPLY ▶ ]" if can_resupply \
		else ("[ IN TRANSIT ]" if (_resupply_called and not _resupply_done) \
		else "[ NO SUPPLY ROUTE ]")
	var rb_label_w := float(rb_label.length()) * 6.2
	draw_string(font, Vector2(_btn_resupply.position.x + (320 - rb_label_w) * 0.5, 27),
		rb_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, rb_txt)

	# Resupply notification
	if _resupply_msg_ttl > 0.0:
		var alpha := clampf(_resupply_msg_ttl, 0.0, 1.0)
		var msg_col := C_TRANSPORT if _resupply_msg.begins_with("RESUPPLY") \
			else C_DANGER
		draw_string(font, Vector2(640 - _resupply_msg.length() * 4, 66),
			_resupply_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
			Color(msg_col.r, msg_col.g, msg_col.b, alpha))

	# General notification (wave incoming, stealth encounter, etc.) — §11 chip:
	# accent-bordered chrome slab with left-stripe and centered warn text.
	if _notif_ttl > 0.0:
		var n_alpha := clampf(_notif_ttl, 0.0, 1.0)
		var n_size := font.get_string_size(_notif_msg,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13)
		var n_w := n_size.x + 36.0
		var n_x := 640.0 - n_w * 0.5
		draw_rect(Rect2(n_x, 76, n_w, 22),
			Color(0.04, 0.06, 0.10, 0.85 * n_alpha))
		draw_rect(Rect2(n_x, 76, n_w, 22),
			Color(C_WARN.r, C_WARN.g, C_WARN.b, n_alpha), false, 1.0)
		draw_line(Vector2(n_x, 76), Vector2(n_x, 98),
			Color(C_WARN.r, C_WARN.g, C_WARN.b, n_alpha), 2.0)
		draw_string(font, Vector2(n_x + 18, 92),
			_notif_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
			Color(C_WARN.r, C_WARN.g, C_WARN.b, n_alpha))

	# RECON — scan progress bar below top bar (only during RECON missions)
	if _scan_center != Vector2.ZERO:
		draw_string(font, Vector2(8, 62), "SCAN:", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
		_draw_hull_bar(52, 52, 110, 8, _scan_progress / SCAN_DURATION, C_ACCENT)
		if _scan_done:
			draw_string(font, Vector2(168, 62), "DONE", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)

	# DEFEND — wave counter below top bar (only during DEFEND missions)
	if not _wave_data.is_empty():
		var w_txt := "WAVE %d/%d" % [mini(_wave_num, _wave_data.size()), _wave_data.size()]
		draw_string(font, Vector2(8, 62), w_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 10,
			C_WARN if not _all_waves_spawned else C_DIM)

	# ── Wings panel (persistent top-left) ────────────────────────────────
	_draw_hangar_panel(font)

	# ── §16 Order rosette ─────────────────────────────────────────────────
	if _rosette_open and _rosette_wing_id in _units:
		_draw_rosette(font, _units[_rosette_wing_id] as TUnit)

	# ── PAUSED indicator ── small chip above the bottom bar; no screen dim
	if _paused:
		var letters := ["—", " ", "P", "A", "U", "S", "E", "D", " ", "—"]
		var step := 9.0
		var lbl_w := step * float(letters.size() - 1) + 8.0
		var lbl_x := 640.0 - lbl_w * 0.5
		var chip_y := 624.0
		draw_rect(Rect2(lbl_x - 12, chip_y, lbl_w + 24, 20),
			Color(0.03, 0.06, 0.04, 0.85))
		draw_rect(Rect2(lbl_x - 12, chip_y, lbl_w + 24, 20),
			C_ACCENT, false, 1.0)
		for i in letters.size():
			draw_string(font, Vector2(lbl_x + float(i) * step, chip_y + 14),
				letters[i], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)

	# ── §11 status readouts: SECTOR (BL) · MISSION TIMER (BR) ─────────────
	# Drawn above the wing-order panel band so they remain visible.
	_draw_engagement_readouts(font)

	# ── Wing order panel (bottom, shown when wing selected) ───────────────
	_order_btn_rects.clear()
	_btn_launch_wing = Rect2()
	if _selected_id in _units:
		var su: TUnit = _units[_selected_id]
		if su.is_wing and not su.docked:
			_draw_wing_panel(su, font)
		elif su.is_wing and su.docked:
			_draw_docked_wing_panel(su, font)

	# ── Mission state overlay ─────────────────────────────────────────────
	if _mission_state != "active":
		var bg_col := Color(0.0, 0.28, 0.10, 0.82) if _mission_state == "success" \
			else Color(0.28, 0.0, 0.0, 0.82)
		draw_rect(Rect2(340, 290, 600, 80), bg_col)
		draw_rect(Rect2(340, 290, 600, 80), C_HUD_BDR, false, 1.5)
		var oc := C_ACCENT if _mission_state == "success" else C_DANGER
		draw_string(font, Vector2(640 - _end_label.length() * 5, 340),
			_end_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, oc)

	# ── Enemy inspect tooltip ───────────────────────────────────────────
	if _inspect_id in _units:
		_draw_inspect_tooltip(_units[_inspect_id] as TUnit, font)

	# ── Minimap ───────────────────────────────────────────────────────────
	_draw_minimap(font)


func _draw_wing_panel(su: TUnit, font: Font) -> void:
	var panel_h := 72.0
	var panel_y := 720.0 - panel_h
	draw_rect(Rect2(0, panel_y, 1280, panel_h), C_HUD_BG)
	draw_line(Vector2(0, panel_y), Vector2(1280, panel_y), C_HUD_BDR, 1.0)

	# Wing info
	var wdata: WingData = null
	if su.wing_idx >= 0 and su.wing_idx < GameManager.wings.size():
		wdata = GameManager.wings[su.wing_idx]
	var wing_label := wdata.type_label() if wdata else su.unit_type
	var pilot_label := ("'%s' Sk%d" % [wdata.pilot.callsign, wdata.pilot.skill_level]) \
		if (wdata and wdata.pilot) else "NO PILOT"
	# §08 portrait at left edge
	if wdata and wdata.pilot:
		PilotPortrait.draw(self, Vector2(8, panel_y + 8), wdata.pilot, 0.75)
	draw_string(font, Vector2(40, panel_y + 18), wing_label.to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_FRIENDLY)
	draw_string(font, Vector2(40, panel_y + 34), pilot_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	_draw_hull_bar(8, panel_y + 42, 120, 8, su.hull, _pct_col(su.hull))
	draw_string(font, Vector2(8, panel_y + 60), "K:%d" % su.kills,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)

	# Ordnance readout
	_draw_ordnance_row(font, su, 136.0, panel_y + 8.0)
	if _wing_is_dry(su):
		draw_string(font, Vector2(136.0, panel_y + 60), "WINCHESTER",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DANGER)

	# Order buttons
	var btn_w    := 100.0
	var btn_h    := 52.0
	var btn_gap  := 4.0
	var total_w  := (btn_w + btn_gap) * 6.0 - btn_gap
	var start_x  := (1280.0 - total_w) * 0.5

	for i in 6:
		var bx := start_x + i * (btn_w + btn_gap)
		var br := Rect2(bx, panel_y + 8, btn_w, btn_h)
		_order_btn_rects.append(br)

		var is_current := su.order == i
		var is_hover   := _order_btn_hover == i
		var bg := Color(0.08, 0.35, 0.18) if is_current \
			else (Color(0.06, 0.18, 0.10) if is_hover else Color(0.03, 0.09, 0.06))
		draw_rect(br, bg)
		draw_rect(br, C_ACCENT if is_current else C_HUD_BDR, false, 1.0)

		var lx: float = bx + (btn_w - float((ORDER_LABELS[i] as String).length()) * 5.5) * 0.5
		draw_string(font, Vector2(lx, panel_y + 40),
			ORDER_LABELS[i], HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
			C_ACCENT if is_current else C_TEXT)
		# Click handler applied via _handle_left_click, but allow keyboard shortcut hint
		draw_string(font, Vector2(bx + btn_w - 14, panel_y + 18),
			str(i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)


# Ordnance row drawn inside the wing panel for the selected wing.
func _draw_ordnance_row(font: Font, wing: TUnit, x: float, y: float) -> void:
	if wing.max_missiles == 0 and wing.max_ammo == 0 and wing.max_torpedoes == 0:
		return   # shuttle / no weapons
	const BAR_W := 52.0
	const BAR_H := 7.0
	const GAP   := 6.0
	var cx := x
	if wing.max_missiles > 0:
		var pct := float(wing.missiles) / float(wing.max_missiles)
		draw_string(font, Vector2(cx, y + 11), "MSL", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		_draw_hull_bar(cx, y + 14, BAR_W, BAR_H, pct,
			C_DANGER if wing.missiles == 0 else C_ACCENT)
		draw_string(font, Vector2(cx, y + 30), "%d" % wing.missiles,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
			C_DANGER if wing.missiles == 0 else C_DIM)
		cx += BAR_W + GAP
	if wing.max_torpedoes > 0:
		var pct := float(wing.torpedoes) / float(wing.max_torpedoes)
		draw_string(font, Vector2(cx, y + 11), "TORP", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		_draw_hull_bar(cx, y + 14, BAR_W, BAR_H, pct,
			C_DANGER if wing.torpedoes == 0 else C_PRIMARY)
		draw_string(font, Vector2(cx, y + 30), "%d" % wing.torpedoes,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
			C_DANGER if wing.torpedoes == 0 else C_DIM)
		cx += BAR_W + GAP
	if wing.max_ammo > 0:
		var pct := float(wing.ammo) / float(wing.max_ammo)
		draw_string(font, Vector2(cx, y + 11), "AMMO", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		_draw_hull_bar(cx, y + 14, BAR_W, BAR_H, pct,
			C_DANGER if wing.ammo == 0 else C_WARN)
		draw_string(font, Vector2(cx, y + 30), "%d" % wing.ammo,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
			C_DANGER if wing.ammo == 0 else C_DIM)


# Persistent left panel — always shows all wings with HP and status.
func _draw_hangar_panel(font: Font) -> void:
	# Roster panel per SPRITES.md §7: 200×32 rows — sprite cell, bay-code +
	# type ident, hp pill, order/status code on the right. The carrier sits at
	# the top of the panel as its own selectable row.
	_hangar_row_rects.clear()
	var all_wings: Array = []
	for unit: TUnit in _units.values():
		if unit.is_wing and unit.hull > 0.0:
			all_wings.append(unit)
	all_wings.sort_custom(func(a: TUnit, b: TUnit) -> bool: return a.wing_idx < b.wing_idx)

	var carrier: TUnit = _units[_carrier_id] if _carrier_id in _units else null
	var row_count := all_wings.size() + (1 if carrier != null else 0)
	if row_count == 0:
		return

	const ROW_H   := 32.0
	const ROW_GAP := 4.0
	const PANEL_W := 224.0
	const PAD     := 6.0
	var panel_h   := PAD + row_count * (ROW_H + ROW_GAP)
	var px        := 0.0
	var py        := 44.0   # below top status bar

	# Frame
	draw_rect(Rect2(px, py, PANEL_W, panel_h), C_HUD_BG)
	draw_line(Vector2(px + PANEL_W, py), Vector2(px + PANEL_W, py + panel_h),
		C_HUD_BDR, 1.0)

	var ry := py + PAD

	# Carrier row (always at top)
	if carrier != null:
		var crow := Rect2(px, ry, PANEL_W, ROW_H)
		_hangar_row_rects[carrier.id] = crow
		var c_sel := carrier.id == _selected_id
		var c_hov := carrier.id == _hangar_hover_id
		var crow_bg: Color
		if c_sel:
			crow_bg = Color(0.06, 0.22, 0.12)
		elif c_hov:
			crow_bg = Color(0.05, 0.15, 0.09)
		else:
			crow_bg = Color(0.04, 0.10, 0.07)
		draw_rect(crow, crow_bg)
		draw_rect(crow, C_HUD_BDR, false, 1.0)
		if c_sel:
			draw_rect(crow, C_ACCENT, false, 1.0)
		# Carrier icon — small square+cross (matches enemy_carrier convention)
		var c_center := Vector2(px + 16.0, ry + 16.0)
		draw_rect(Rect2(c_center.x - 7.0, c_center.y - 5.0, 14.0, 10.0),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.18))
		draw_rect(Rect2(c_center.x - 7.0, c_center.y - 5.0, 14.0, 10.0),
			C_ACCENT, false, 1.2)
		draw_line(c_center + Vector2(-9.0, 0.0), c_center + Vector2(9.0, 0.0),
			C_ACCENT, 0.9)
		draw_line(Vector2(px + 32.0, ry + 4.0), Vector2(px + 32.0, ry + ROW_H - 4.0),
			C_HUD_BDR, 1.0)
		draw_string(font, Vector2(px + 38.0, ry + 14.0), "CV1",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)
		draw_string(font, Vector2(px + 60.0, ry + 14.0), "CARRIER",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
		_draw_resbar_track(px + 38.0, ry + 20.0, 90, 6, carrier.hull,
			_pct_col(carrier.hull))
		var wp_str: String = "WP%d" % carrier.waypoints.size() \
			if carrier.waypoints.size() > 0 else "HOLD"
		var wp_col := C_ACCENT if carrier.waypoints.size() > 0 else C_DIM
		var wpx := px + PANEL_W - 6.0 - float(wp_str.length()) * 6.5
		draw_string(font, Vector2(wpx, ry + 20.0), wp_str,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, wp_col)
		ry += ROW_H + ROW_GAP

	for unit: TUnit in all_wings:
		var row := Rect2(px, ry, PANEL_W, ROW_H)
		_hangar_row_rects[unit.id] = row
		var is_sel := unit.id == _selected_id
		var is_hov := unit.id == _hangar_hover_id

		# Row chrome — selected gets accent border + brighter fill
		var row_bg: Color
		if is_sel:
			row_bg = Color(0.06, 0.22, 0.12)
		elif is_hov:
			row_bg = Color(0.05, 0.15, 0.09)
		else:
			row_bg = Color(0.04, 0.08, 0.06)
		draw_rect(row, row_bg)
		draw_rect(row, C_HUD_BDR, false, 1.0)
		if is_sel:
			draw_rect(row, C_ACCENT, false, 1.0)

		# Sprite cell — wing blip drawn nose-up (facing = -PI/2)
		var sprite_center := Vector2(px + 16.0, ry + 16.0)
		var sprite_col := C_DIM if unit.docked else C_ACCENT
		_blip_wing(sprite_center, -PI * 0.5, unit.unit_type, sprite_col)
		# Cell divider
		draw_line(Vector2(px + 32.0, ry + 4.0), Vector2(px + 32.0, ry + ROW_H - 4.0),
			C_HUD_BDR, 1.0)

		# Bay code + type label (e.g. "B3 Fighter MkII")
		var wdata: WingData = GameManager.wings[unit.wing_idx] \
			if unit.wing_idx >= 0 and unit.wing_idx < GameManager.wings.size() else null
		var bay_code := _bay_code(unit.unit_type, wdata.bay_index if wdata else unit.wing_idx)
		var type_label: String = wdata.type_label() if wdata else unit.unit_type.capitalize()
		var mk_label := _mk_suffix(wdata.model_variant if wdata else 0)

		var ident_x := px + 38.0
		# Bay code in accent
		draw_string(font, Vector2(ident_x, ry + 14.0), bay_code,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)
		# Type + Mk in text/dim
		var name_col := C_DIM if unit.docked else C_TEXT
		draw_string(font, Vector2(ident_x + 22.0, ry + 14.0),
			"%s %s" % [type_label, mk_label],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, name_col)

		# HP pill — 90×6 across lower-left
		_draw_resbar_track(ident_x, ry + 20.0, 90, 6, unit.hull, _pct_col(unit.hull))

		# Right-side status code (3-letter order or rearm)
		var status_str: String
		var status_col: Color
		if unit.docked:
			if unit.dock_timer > 0.0:
				status_str = "%ds" % int(ceil(unit.dock_timer))
				status_col = C_WARN
			else:
				status_str = "RDY"
				status_col = C_ACCENT
		else:
			status_str = _order_code(unit.order)
			status_col = _order_code_col(unit.order)
		var sx := px + PANEL_W - 6.0 - float(status_str.length()) * 6.5
		draw_string(font, Vector2(sx, ry + 20.0), status_str,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, status_col)

		ry += ROW_H + ROW_GAP


# Bay letter derived from wing class — A scouts, B fighters, C bombers, etc.
func _bay_code(wtype: String, bay_index: int) -> String:
	var letter := "W"
	match wtype:
		"SCOUT", "RECON":          letter = "A"
		"FIGHTER", "HEAVY_FIGHTER": letter = "B"
		"BOMBER", "GUNSHIP":       letter = "C"
		"SHUTTLE":                 letter = "S"
		"FRIGATE", "DESTROYER", "CRUISER": letter = "E"
	return "%s%d" % [letter, bay_index + 1]


func _mk_suffix(model_variant: int) -> String:
	match model_variant:
		0: return "MkIII"   # current generation
		1: return "MkII"    # outdated
		2: return "MkI"     # obsolete
	return ""


func _order_code(order: int) -> String:
	match order:
		WingOrder.ESCORT:    return "ESC"
		WingOrder.INTERCEPT: return "ATK"
		WingOrder.STRIKE:    return "STRK"
		WingOrder.PATROL:    return "PTL"
		WingOrder.RTB:       return "RTB"
		WingOrder.SCOUT:     return "REC"
		WingOrder.WAYPOINT:  return "WPT"
	return "---"


func _order_code_col(order: int) -> Color:
	match order:
		WingOrder.STRIKE, WingOrder.INTERCEPT: return C_WARN
		WingOrder.RTB:                          return C_TRANSPORT
		WingOrder.SCOUT:                        return C_ACCENT
	return C_DIM


# Bottom bar shown when the selected wing is docked — wing info, HP, rearm timer, LAUNCH.
func _draw_docked_wing_panel(su: TUnit, font: Font) -> void:
	var panel_h := 72.0
	var panel_y := 720.0 - panel_h
	draw_rect(Rect2(0, panel_y, 1280, panel_h), C_HUD_BG)
	draw_line(Vector2(0, panel_y), Vector2(1280, panel_y), C_HUD_BDR, 1.0)

	var wdata: WingData = GameManager.wings[su.wing_idx] \
		if su.wing_idx >= 0 and su.wing_idx < GameManager.wings.size() else null
	var wing_label  := wdata.type_label() if wdata else su.unit_type
	var pilot_label := ("'%s' Sk%d" % [wdata.pilot.callsign, wdata.pilot.skill_level]) \
		if (wdata and wdata.pilot) else "NO PILOT"
	# §08 portrait at left edge
	if wdata and wdata.pilot:
		PilotPortrait.draw(self, Vector2(8, panel_y + 8), wdata.pilot, 0.75)
	draw_string(font, Vector2(40, panel_y + 18), wing_label.to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_WARN)
	draw_string(font, Vector2(40, panel_y + 34), pilot_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	_draw_hull_bar(8, panel_y + 42, 120, 8, su.hull, _pct_col(su.hull))

	# Rearm section — right of info area
	var ready := su.dock_timer <= 0.0
	if ready:
		# LAUNCH button — pulsing border
		_btn_launch_wing = Rect2(440, panel_y + 10, 400, 50)
		var lbg  := Color(0.12, 0.28, 0.08) if _launch_wing_hover else Color(0.06, 0.16, 0.04)
		var lbdr_a: float = 0.65 + float(abs(sin(_pulse))) * 0.35
		draw_rect(_btn_launch_wing, lbg)
		draw_rect(_btn_launch_wing, Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, lbdr_a), false, 1.5)
		var lbl := "[ LAUNCH ]"
		var lx  := 440.0 + 200.0 - float(lbl.length()) * 5.0
		draw_string(font, Vector2(lx, panel_y + 41), lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 15, C_ACCENT)
	else:
		# Rearming — timer and progress bar, no clickable button
		_btn_launch_wing = Rect2()
		var pct := 1.0 - (su.dock_timer / REARM_TIME)
		draw_rect(Rect2(440, panel_y + 10, 400, 50), Color(0.04, 0.06, 0.04))
		draw_rect(Rect2(440, panel_y + 10, 400, 50), C_HUD_BDR, false, 1.0)
		_draw_hull_bar(452, panel_y + 38, 376, 10, pct, C_WARN)
		var secs := int(ceil(su.dock_timer))
		var rearm_lbl := "REARMING — %ds" % secs
		var rlx := 640.0 - float(rearm_lbl.length()) * 4.5
		draw_string(font, Vector2(rlx, panel_y + 28), rearm_lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_WARN)


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	# Scroll zoom
	if event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				cam_zoom = minf(ZOOM_MAX, cam_zoom * 1.12)
				queue_redraw()
			MOUSE_BUTTON_WHEEL_DOWN:
				cam_zoom = maxf(ZOOM_MIN, cam_zoom / 1.12)
				queue_redraw()
			MOUSE_BUTTON_RIGHT:
				if event.pressed:
					var _hit := _unit_at_any_team(s2w(event.position))
					if _hit != null and _hit.is_wing and _hit.team == 0 \
							and not _hit.docked:
						# §16: open order rosette on the wing
						_selected_id      = _hit.id
						_rosette_open     = true
						_rosette_wing_id  = _hit.id
						_rosette_center   = event.position
						_rosette_cursor   = event.position
						_rosette_hover    = -1
						queue_redraw()
					elif _hit != null:
						_inspect_id = _hit.id if _inspect_id != _hit.id else -1
						queue_redraw()
					elif not _try_delete_waypoint(event.position):
						_inspect_id = -1
						_drag_active       = true
						_drag_screen_start = event.position
						_drag_cam_start    = cam_pos
				else:
					_drag_active = false
					if _rosette_open:
						# Release: issue highlighted order if any, then close.
						if _rosette_hover >= 0 \
								and _rosette_wing_id in _units \
								and _units[_rosette_wing_id].is_wing:
							_assign_order(_units[_rosette_wing_id], _rosette_hover)
							SoundManager.wing_order()
						_rosette_open    = false
						_rosette_wing_id = -1
						_rosette_hover   = -1
						queue_redraw()
			MOUSE_BUTTON_LEFT:
				if event.pressed:
					_handle_left_click(event.position)

	if event is InputEventMouseMotion:
		if _rosette_open:
			_rosette_cursor = event.position
			_rosette_hover  = _rosette_slice_at(event.position)
			queue_redraw()
		elif _drag_active:
			var delta: Vector2 = event.position - _drag_screen_start
			cam_pos = _drag_cam_start - delta / cam_zoom
			queue_redraw()
		else:
			# Resupply button hover
			var prev_rs := _resupply_hover
			_resupply_hover = _btn_resupply.has_point(event.position)
			# Order button hover
			var prev := _order_btn_hover
			_order_btn_hover = -1
			for i in _order_btn_rects.size():
				if _order_btn_rects[i].has_point(event.position):
					_order_btn_hover = i
					break
			# Hangar row hover
			var prev_hh := _hangar_hover_id
			_hangar_hover_id = -1
			for uid: int in _hangar_row_rects:
				if (_hangar_row_rects[uid] as Rect2).has_point(event.position):
					_hangar_hover_id = uid
					break
			# Launch wing button hover
			var prev_lw := _launch_wing_hover
			_launch_wing_hover = _btn_launch_wing.has_point(event.position)
			if prev != _order_btn_hover or prev_rs != _resupply_hover \
					or prev_hh != _hangar_hover_id or prev_lw != _launch_wing_hover:
				queue_redraw()

	if event is InputEventKey:
		_held_keys[event.keycode] = event.pressed
		if event.pressed:
			match event.keycode:
				KEY_SPACE:
					_paused = not _paused
					queue_redraw()
				KEY_ESCAPE:
					if _rosette_open:
						_rosette_open    = false
						_rosette_wing_id = -1
						_rosette_hover   = -1
					else:
						_selected_id = -1
					queue_redraw()
				KEY_1: _hotkey_order(0)
				KEY_2: _hotkey_order(1)
				KEY_3: _hotkey_order(2)
				KEY_4: _hotkey_order(3)
				KEY_5: _hotkey_order(4)
				KEY_6: _hotkey_order(5)
				# Right-click carrier waypoint clear
				KEY_X:
					if _selected_id in _units and _units[_selected_id].is_wing:
						var xw: TUnit = _units[_selected_id]
						xw.waypoints.clear()
						if xw.order == WingOrder.WAYPOINT:
							xw.order = WingOrder.ESCORT
					elif _carrier_id in _units:
						_units[_carrier_id].waypoints.clear()
					queue_redraw()


func _hotkey_order(order: int) -> void:
	if _selected_id in _units and _units[_selected_id].is_wing:
		_assign_order(_units[_selected_id], order)
		queue_redraw()


func _try_delete_waypoint(screen_pos: Vector2) -> bool:
	var hit_r: float = 14.0 / cam_zoom
	# Check selected wing waypoints first
	if _selected_id in _units:
		var sw: TUnit = _units[_selected_id]
		if sw.is_wing:
			for i in sw.waypoints.size():
				var wp: Vector2 = sw.waypoints[i]
				if w2s(wp).distance_to(screen_pos) <= hit_r * cam_zoom:
					sw.waypoints.remove_at(i)
					if sw.waypoints.is_empty():
						sw.order = WingOrder.ESCORT
					queue_redraw()
					return true
	# Fall back to carrier waypoints
	if not (_carrier_id in _units):
		return false
	var carrier: TUnit = _units[_carrier_id]
	for i in carrier.waypoints.size():
		var wp: Vector2 = carrier.waypoints[i]
		if w2s(wp).distance_to(screen_pos) <= hit_r * cam_zoom:
			carrier.waypoints.remove_at(i)
			queue_redraw()
			return true
	return false


func _handle_left_click(screen_pos: Vector2) -> void:
	# Hangar panel row → select that docked wing
	for uid: int in _hangar_row_rects:
		if (_hangar_row_rects[uid] as Rect2).has_point(screen_pos):
			_selected_id = uid
			queue_redraw()
			return

	# Launch button for selected docked wing
	if _btn_launch_wing.has_point(screen_pos) and _selected_id in _units:
		var dw: TUnit = _units[_selected_id]
		if dw.is_wing and dw.docked:
			_launch_wing(dw)
			queue_redraw()
			return

	# Resupply button
	if _btn_resupply.has_point(screen_pos) and _can_call_resupply():
		_call_resupply()
		queue_redraw()
		return

	# Check order buttons first
	for i in _order_btn_rects.size():
		if _order_btn_rects[i].has_point(screen_pos):
			if _selected_id in _units:
				_assign_order(_units[_selected_id], i)
			queue_redraw()
			return

	var world_pos := s2w(screen_pos)

	# Click on enemy → set as strike target for selected wing
	var clicked_enemy := _unit_at(world_pos, 1)
	if clicked_enemy != null and _selected_id in _units:
		var su: TUnit = _units[_selected_id]
		if su.is_wing:
			su.waypoints.clear()
			su.order = WingOrder.STRIKE
			su.strike_target_id = clicked_enemy.id
			queue_redraw()
			return

	# Click on friendly wing or carrier → select it
	var clicked_friendly := _unit_at(world_pos, 0)
	if clicked_friendly != null and (clicked_friendly.is_wing or clicked_friendly.is_carrier):
		_selected_id = clicked_friendly.id
		queue_redraw()
		return

	# Click on world → wing waypoint if wing selected, else carrier waypoint
	if _selected_id in _units:
		var sel: TUnit = _units[_selected_id]
		if sel.is_wing and not sel.docked:
			sel.waypoints.append(world_pos)
			sel.order = WingOrder.WAYPOINT
			queue_redraw()
			return
	if _carrier_id in _units:
		var carrier: TUnit = _units[_carrier_id]
		carrier.waypoints.append(world_pos)
		queue_redraw()


# ---------------------------------------------------------------------------
# Spawn
# ---------------------------------------------------------------------------

func _spawn_all() -> void:
	_spawn_carrier()
	_spawn_wings()
	_setup_jump_points()
	_spawn_hazards()
	_encounter_timer = 180.0

	var fleet := _mission.enemy_fleet_snapshot if _mission \
		else {"cruisers": 1, "destroyers": 2, "frigates": 2}
	var mtype: MissionData.MissionType = _mission.mission_type if _mission else MissionData.MissionType.STRIKE

	match mtype:
		MissionData.MissionType.STRIKE, MissionData.MissionType.CARRIER_STRIKE:
			_spawn_enemy_fleet(fleet)
		MissionData.MissionType.INTERCEPT:
			_spawn_intercept(fleet)
		MissionData.MissionType.SWEEP:
			_spawn_sweep(fleet)
		MissionData.MissionType.DEFEND:
			_spawn_defend()
		MissionData.MissionType.RECON:
			_spawn_recon(fleet)
		MissionData.MissionType.ESCORT:
			_spawn_escort(false)
		MissionData.MissionType.ESCORT_RESUPPLY:
			_spawn_escort(true)
		MissionData.MissionType.BATTLE:
			_spawn_battle()
		_:
			_spawn_enemy_fleet(fleet)


func _spawn_carrier() -> void:
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	u.team = 0
	u.unit_type = "carrier"
	u.is_carrier = true
	u.position = Vector2(500.0, WORLD_H * 0.5)
	u.facing = 0.0
	u.hull = GameManager.carrier_hull_pct
	u.speed = 35.0
	u.accel = 18.0
	u.turn_rate = 0.32
	u.attack_power = 0.45
	u.defense = 0.75
	u.attack_range = 160.0
	u.detect_range = 280.0
	u.initial_hull = u.hull
	_populate_weapons(u)
	_units[u.id] = u
	_carrier_id = u.id


func _spawn_wings() -> void:
	var carrier: TUnit = _units[_carrier_id]
	var deploy  := GameManager.deployed_wing_indices
	var reserve := GameManager.reserve_wing_indices
	# Fall back to all operational wings if loadout was never set
	if deploy.is_empty() and reserve.is_empty():
		for i in GameManager.wings.size():
			if (GameManager.wings[i] as WingData).is_operational():
				deploy.append(i)
	var all_indices: Array = []
	for i: int in deploy:  all_indices.append([i, false])
	for i: int in reserve: all_indices.append([i, true])
	var slot := 0
	for entry in all_indices:
		var i: int      = entry[0]
		var start_docked: bool = entry[1]
		var wdata: WingData = GameManager.wings[i]
		if not wdata.is_operational():
			continue
		var type_key: String = WingData.WingType.keys()[wdata.wing_type]
		var stats: Array = WING_STATS.get(type_key, WING_STATS["FIGHTER"])

		var u := TUnit.new()
		u.id = _next_id; _next_id += 1
		u.team = 0
		u.unit_type = type_key
		u.is_wing = true
		u.wing_idx = i
		u.order = WingOrder.ESCORT
		u.docked = start_docked
		u.position = carrier.position + Vector2(
			randf_range(-60, -20),
			(slot - all_indices.size() * 0.5) * 70.0
		)
		slot += 1
		u.facing = 0.0
		u.hull = 1.0
		u.initial_hull = 1.0
		u.speed = stats[0]
		var strength := float(wdata.craft_count) / float(maxi(wdata.max_craft, 1))
		u.attack_power = stats[1] * strength
		u.defense = stats[2]
		u.attack_range = stats[3]
		u.accel = stats[4]
		u.turn_rate = stats[5]
		u.detect_range = 680.0 if type_key == "RECON" else 500.0
		var ord: Array = WING_ORDNANCE.get(type_key, [0, 0, 0])
		u.missiles   = ord[0]; u.max_missiles   = ord[0]
		u.ammo       = ord[1]; u.max_ammo       = ord[1]
		u.torpedoes  = ord[2]; u.max_torpedoes  = ord[2]
		_populate_weapons(u)
		_units[u.id] = u


func _scramble_ready_wings() -> void:
	var launched := 0
	for unit: TUnit in _units.values():
		if unit.is_wing and unit.docked and unit.hull > 0.0 and unit.dock_timer <= 0.0:
			_launch_wing(unit)
			launched += 1
	if launched > 0 and _scramble_cooldown <= 0.0:
		_notif("CARRIER UNDER ATTACK — SCRAMBLE", 3.0)
		_scramble_cooldown = 8.0


func _launch_wing(wing: TUnit) -> void:
	if wing.dock_timer > 0.0:
		return   # still rearming
	if not (_carrier_id in _units):
		return
	var carrier: TUnit = _units[_carrier_id]
	wing.docked   = false
	wing.position = carrier.position + Vector2(
		randf_range(-80.0, -20.0), randf_range(-50.0, 50.0)
	)
	wing.facing   = 0.0
	wing.velocity = Vector2.ZERO
	wing.order    = WingOrder.ESCORT
	wing.strike_target_id = -1
	# Rearm on relaunch
	wing.missiles  = wing.max_missiles
	wing.ammo      = wing.max_ammo
	wing.torpedoes = wing.max_torpedoes
	_reset_weapon_cooldowns(wing)
	print("[Tactical] Wing %s launched from hangar." % wing.unit_type)


func _spawn_enemy_fleet(fleet: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(_mission.target_sector_idx if _mission else 42))
	var cx := WORLD_W - 600.0
	var cy := WORLD_H * 0.5
	var primary_set := false

	for entry in [
		["carriers",   cx + 150.0, cy,          120.0],
		["cruisers",   cx,         cy,           180.0],
		["destroyers", cx - 300.0, cy,           280.0],
		["frigates",   cx - 550.0, cy,           400.0],
	]:
		var count: int = fleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * 200.0 + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
			var u := _new_enemy(entry[0].rstrip("s"), pos, rng)
			if not primary_set:
				u.is_primary_target = true
				_primary_id = u.id
				primary_set = true

	# Guaranteed primary target fallback
	if not primary_set:
		var u := _new_enemy("cruiser", Vector2(cx, cy), rng)
		u.is_primary_target = true
		_primary_id = u.id


func _new_enemy(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TUnit:
	var stats: Array = ENEMY_STATS.get(type, ENEMY_STATS["frigate"])
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	u.team = 1
	u.unit_type = type
	u.position = pos
	u.facing = PI
	u.hull = 1.0
	u.speed = stats[0]
	u.attack_power = stats[1]
	u.defense = stats[2]
	u.attack_range = stats[3]
	u.detect_range = stats[4]
	u.patrol_center = pos
	u.patrol_radius = stats[5]
	u.accel = stats[6]
	u.turn_rate = stats[7]
	u.patrol_angle = rng.randf() * TAU
	u.ai_state = "patrol"
	_populate_weapons(u)
	_units[u.id] = u
	return u


# ---------------------------------------------------------------------------
# Movement
# ---------------------------------------------------------------------------

func _move_friendly(unit: TUnit, delta: float) -> void:
	if unit.is_carrier:
		_move_carrier(unit, delta)
	elif unit.is_wing:
		_move_wing(unit, delta)
	elif unit.is_npc_capital:
		_move_npc_capital(unit, delta)
	elif unit.unit_type == "transport" and _carrier_id in _units:
		_steer_toward(unit, _units[_carrier_id].position, delta)
	elif unit.is_escort_target and unit.hull > 0.0:
		_steer_toward(unit, unit.destination, delta)


# Mirror of _move_enemy for team-0 NPC capital ships in BATTLE missions.
# Uses the same patrol → pursue → attack state machine, but searches enemy
# units (team 1) for targets via _nearest_enemy_to_pos.
func _move_npc_capital(unit: TUnit, delta: float) -> void:
	if unit.speed < 1.0:
		var tgt := _nearest_enemy_to_pos(unit.position, unit.attack_range * 2.0)
		if tgt:
			var desired := (tgt.position - unit.position).angle()
			unit.facing = _rotate_toward(unit.facing, desired, unit.turn_rate * delta)
		return

	match unit.ai_state:
		"patrol":
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 3000.0), TAU)
			var dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			_steer_toward(unit, dest, delta)
			var tgt := _nearest_enemy_to_pos(unit.position, unit.detect_range)
			if tgt:
				unit.ai_state = "pursue"
				unit.target_id = tgt.id

		"pursue":
			var tgt: TUnit = _units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0:
				# Re-acquire — there may be other targets in range (BATTLE mode).
				var nxt := _nearest_enemy_to_pos(unit.position, unit.detect_range)
				if nxt == null:
					unit.ai_state = "patrol"
					unit.target_id = -1
				else:
					unit.target_id = nxt.id
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist <= unit.attack_range * 0.85:
				unit.ai_state = "attack"
			elif dist > unit.detect_range * 1.6:
				unit.ai_state = "patrol"
				unit.target_id = -1
			else:
				_steer_toward(unit, tgt.position, delta)

		"attack":
			var tgt: TUnit = _units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0:
				var nxt := _nearest_enemy_to_pos(unit.position, unit.detect_range)
				if nxt == null:
					unit.ai_state = "patrol"
					unit.target_id = -1
				else:
					unit.target_id = nxt.id
					unit.ai_state = "pursue"
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist > unit.attack_range * 1.15:
				unit.ai_state = "pursue"
			else:
				var side := 1.0 if (unit.id % 2 == 0) else -1.0
				_steer_toward(unit, _pursuit_aim_point(unit, tgt, side), delta)


func _move_carrier(carrier: TUnit, delta: float) -> void:
	if carrier.waypoints.is_empty():
		# No waypoint — coast to a stop instead of drifting forever.
		carrier.velocity = carrier.velocity.move_toward(Vector2.ZERO, carrier.accel * delta)
		carrier.position += carrier.velocity * delta
		return
	var target: Vector2 = carrier.waypoints[0]
	var diff := target - carrier.position
	var dist := diff.length()
	if dist < 30.0:
		carrier.waypoints.pop_front()
		return
	var desired_heading := diff.angle()
	carrier.facing = _rotate_toward(carrier.facing, desired_heading, carrier.turn_rate * delta)
	# Pivot-then-thrust: scale forward thrust by how aligned facing is with the
	# waypoint heading. When pointing 90°+ off target the carrier pivots almost
	# in place instead of sailing past in a wide circle.
	var heading_err := absf(wrapf(desired_heading - carrier.facing, -PI, PI))
	var align := clampf(cos(heading_err), 0.0, 1.0)
	# Ease off thrust as we close the last few hundred units so we don't overshoot.
	var slow := clampf(dist / 200.0, 0.25, 1.0)
	var thrust_dir := Vector2.RIGHT.rotated(carrier.facing)
	var desired_vel := thrust_dir * carrier.speed * align * slow
	carrier.velocity = carrier.velocity.move_toward(desired_vel, carrier.accel * delta)
	carrier.position += carrier.velocity * delta


func _move_wing(wing: TUnit, delta: float) -> void:
	if wing.docked:
		return
	match wing.order:
		WingOrder.ESCORT:
			if _carrier_id in _units:
				var carrier: TUnit = _units[_carrier_id]
				var threat: TUnit = _nearest_enemy_to_carrier(carrier, ESCORT_THREAT_RANGE)
				if threat != null:
					_engage_target(wing, threat, delta)
				else:
					var slot_offset := Vector2(
						-90.0 - wing.wing_idx * 30.0,
						(wing.wing_idx - 1.5) * 65.0
					)
					var dest := carrier.position + slot_offset
					if wing.position.distance_to(dest) > 15.0:
						_steer_toward(wing, dest, delta)
					else:
						wing.facing = _rotate_toward(wing.facing, carrier.facing,
							wing.turn_rate * delta)

		WingOrder.INTERCEPT:
			var tgt := _nearest_visible_enemy(wing.position, ["destroyer", "frigate"])
			if tgt == null:
				tgt = _nearest_visible_enemy(wing.position, [])
			if tgt:
				_engage_target(wing, tgt, delta)
			else:
				# No visible target — head to nearest last-known position
				var lk := _nearest_last_known_pos(wing.position, ["destroyer", "frigate"])
				if lk == Vector2.ZERO:
					lk = _nearest_last_known_pos(wing.position, [])
				if lk != Vector2.ZERO:
					if wing.position.distance_to(lk) > 80.0:
						_steer_toward(wing, lk, delta)
					else:
						# Arrived at last-known — orbit/search
						wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
						_steer_toward(wing,
							lk + Vector2(cos(wing.patrol_angle), sin(wing.patrol_angle)) * 140.0,
							delta)

		WingOrder.STRIKE:
			var tgt_id := wing.strike_target_id if wing.strike_target_id != -1 else _primary_id
			if tgt_id in _units and (_units[tgt_id] as TUnit).hull > 0.0:
				if _visible_enemy_ids.has(tgt_id):
					_engage_target(wing, _units[tgt_id], delta)
				elif _last_known.has(tgt_id):
					# Target in fog — head to last known position
					var lk_pos: Vector2 = _last_known[tgt_id]["pos"] as Vector2
					if wing.position.distance_to(lk_pos) > 80.0:
						_steer_toward(wing, lk_pos, delta)
					else:
						# At last-known, orbit/search until target reappears
						wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
						_steer_toward(wing,
							lk_pos + Vector2(cos(wing.patrol_angle), sin(wing.patrol_angle)) * 140.0,
							delta)
				else:
					# Never seen — hold escort
					wing.order = WingOrder.ESCORT
			else:
				wing.strike_target_id = -1
				wing.order = WingOrder.ESCORT

		WingOrder.PATROL:
			# Lazy orbit around current patrol center (set at order assignment)
			wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
			var dest := wing.patrol_center + Vector2(
				cos(wing.patrol_angle), sin(wing.patrol_angle)
			) * 180.0
			_steer_toward(wing, dest, delta)

		WingOrder.SCOUT:
			# Wide sweep; RECON wings retreat when spotted enemy gets too close
			wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.4, TAU)
			var sweep_dest := wing.patrol_center + Vector2(
				cos(wing.patrol_angle), sin(wing.patrol_angle)
			) * 400.0
			_steer_toward(wing, sweep_dest, delta)
			if wing.unit_type == "RECON":
				for eid: int in _visible_enemy_ids:
					if not (eid in _units):
						continue
					var enemy: TUnit = _units[eid]
					if enemy.hull > 0.0 and wing.position.distance_to(enemy.position) < SCOUT_SAFE_DIST:
						var away := (wing.position - enemy.position).normalized()
						_steer_toward(wing, wing.position + away * 300.0, delta)
						break

		WingOrder.WAYPOINT:
			if wing.waypoints.is_empty():
				wing.order = WingOrder.ESCORT
			else:
				var wp_target: Vector2 = wing.waypoints[0]
				if wing.position.distance_to(wp_target) < 18.0:
					wing.waypoints.pop_front()
					if wing.waypoints.is_empty():
						wing.order = WingOrder.ESCORT
				else:
					_steer_toward(wing, wp_target, delta)

		WingOrder.RTB:
			if _carrier_id in _units:
				var carrier: TUnit = _units[_carrier_id]
				if wing.position.distance_to(carrier.position) < 40.0:
					var damage := 1.0 - wing.hull
					wing.docked      = true
					wing.dock_timer  = REARM_TIME + damage * REPAIR_TIME_SCALE
					wing.repair_rate = damage / wing.dock_timer if wing.dock_timer > 0.0 else 0.0
					_consume_carrier_ammo_on_dock(wing)
					print("[Tactical] Wing %s RTB — docked, %.0fs rearm." % [wing.unit_type, wing.dock_timer])
				else:
					_steer_toward(wing, carrier.position, delta)


func _move_enemy(unit: TUnit, delta: float) -> void:
	if unit.speed < 1.0:
		# Stationary (carrier) — slowly track nearest threat with hull rotation.
		var tgt := _nearest_friendly_in_range(unit.position, unit.attack_range * 2.0)
		if tgt:
			var desired := (tgt.position - unit.position).angle()
			unit.facing = _rotate_toward(unit.facing, desired, unit.turn_rate * delta)
		return

	match unit.ai_state:
		"patrol":
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 3000.0), TAU)
			var dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			_steer_toward(unit, dest, delta)
			var tgt := _nearest_friendly_in_range(unit.position, unit.detect_range)
			if tgt:
				unit.ai_state = "pursue"
				unit.target_id = tgt.id

		"pursue":
			var tgt: TUnit = _units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				unit.ai_state = "patrol"
				unit.target_id = -1
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist <= unit.attack_range * 0.85:
				unit.ai_state = "attack"
			elif dist > unit.detect_range * 1.6:
				unit.ai_state = "patrol"
				unit.target_id = -1
			else:
				_steer_toward(unit, tgt.position, delta)

		"attack":
			var tgt: TUnit = _units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				unit.ai_state = "patrol"
				unit.target_id = -1
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist > unit.attack_range * 1.15:
				unit.ai_state = "pursue"
			else:
				# Lead-pursuit pass — aim through the target with a small
				# perpendicular offset. Side alternates by id parity so a
				# squad doesn't stack on the same approach line.
				var side := 1.0 if (unit.id % 2 == 0) else -1.0
				_steer_toward(unit, _pursuit_aim_point(unit, tgt, side), delta)


func _steer_toward(unit: TUnit, dest: Vector2, delta: float) -> void:
	# Stationary units (stations, idle escort targets) never move.
	if unit.speed <= 0.0 and unit.accel <= 0.0:
		return
	var diff := dest - unit.position
	var dist := diff.length()
	if dist < 0.5:
		# At destination — bleed velocity toward zero, integrate.
		unit.velocity = unit.velocity.move_toward(Vector2.ZERO, unit.accel * delta)
		unit.position += unit.velocity * delta
		return
	var desired_heading := diff.angle()
	unit.facing = _rotate_toward(unit.facing, desired_heading, unit.turn_rate * delta)
	# Thrust along current facing — momentum lags the heading so the unit banks
	# through the turn instead of snapping.
	var thrust_dir := Vector2.RIGHT.rotated(unit.facing)
	var desired_vel := thrust_dir * unit.speed
	unit.velocity = unit.velocity.move_toward(desired_vel, unit.accel * delta)
	unit.position += unit.velocity * delta


func _rotate_toward(current: float, target: float, max_step: float) -> float:
	var diff := wrapf(target - current, -PI, PI)
	if absf(diff) <= max_step:
		return target
	return current + signf(diff) * max_step


func _orbit_target(wing: TUnit, target: TUnit, radius: float, ang_speed: float, delta: float) -> void:
	var ang := (wing.position - target.position).angle()
	ang += delta * ang_speed
	var dest := target.position + Vector2(cos(ang), sin(ang)) * radius
	_steer_toward(wing, dest, delta)


func _engage_target(wing: TUnit, target: TUnit, delta: float) -> void:
	# Lead-pursuit with a small perpendicular bias so the wing flies *through*
	# the target's vicinity (keeping it inside the narrow fore cannon arc for
	# most of each pass) rather than orbiting at 90° aspect where the target
	# never enters the forward cone.
	var dir := 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	_steer_toward(wing, _pursuit_aim_point(wing, target, dir), delta)


# Compute a pursuit aim point: target's predicted position plus a perpendicular
# offset that grows as the attacker closes in, so the attacker arcs past
# instead of ramming. `side` is +1 / -1 — flights alternate so they don't stack.
func _pursuit_aim_point(attacker: TUnit, target: TUnit, side: float) -> Vector2:
	var to_target := target.position - attacker.position
	var d := to_target.length()
	# Lead by where the target will be when our shots get there. Cheap linear
	# predictor — fine for slow capitals and other small craft.
	var lead_t := clampf(d / 600.0, 0.0, 0.4)
	var aim := target.position + target.velocity * lead_t
	if d < 0.5:
		return aim
	# Offset shrinks at long range (max time-on-target through the fore cone)
	# and grows close in so the attacker breaks past rather than colliding.
	var offset_dist := clampf(70.0 - d * 0.35, 14.0, 55.0)
	var perp := Vector2(-to_target.y, to_target.x) / d
	return aim + perp * offset_dist * side


func _best_cannon_range(unit: TUnit) -> float:
	var r := 0.0
	for w in unit.weapons:
		if w.get("kind", "") == "cannon":
			r = maxf(r, float(w.get("range", 0.0)))
	if r <= 0.0:
		return 120.0
	return r


func _separation_radius(u: TUnit) -> float:
	if u.is_carrier:
		return 60.0
	if u.team == 1 and u.unit_type == "carrier":
		return 60.0
	if u.is_npc_capital and u.unit_type == "carrier":
		return 60.0
	if u.is_station:
		return 28.0
	if u.is_escort_target or u.unit_type == "transport":
		return 28.0
	if u.is_wing:
		match u.unit_type:
			"FRIGATE", "DESTROYER", "CRUISER":
				return 32.0
			_:
				return 18.0
	# Enemy non-carrier capitals
	return 32.0


func _apply_separation(delta: float) -> void:
	# O(N²) soft repulsion. N is small (live unit count rarely exceeds ~40).
	var movers: Array = []
	for u: TUnit in _units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		movers.append(u)
	for a: TUnit in movers:
		if a.speed <= 0.0:
			continue
		var ra := _separation_radius(a)
		var nudge := Vector2.ZERO
		for b: TUnit in movers:
			if b == a:
				continue
			var off := a.position - b.position
			var d := off.length()
			var min_d := ra + _separation_radius(b)
			if d > 0.01 and d < min_d:
				nudge += off.normalized() * (min_d - d)
		# Asteroid fields repel capitals only; small craft fly through freely.
		if _is_capital(a):
			for h in _hazards:
				if String(h["kind"]) != "asteroid":
					continue
				var hc: Vector2 = h["center"]
				var hr: float   = float(h["radius"]) + ASTEROID_PUSH_MARGIN
				var off2 := a.position - hc
				var d2 := off2.length()
				if d2 > 0.01 and d2 < hr:
					nudge += off2.normalized() * (hr - d2) * 1.6
		if nudge != Vector2.ZERO:
			var max_push := a.speed * 0.6
			a.velocity += nudge.limit_length(max_push * delta * 4.0)


# ---------------------------------------------------------------------------
# Combat
# ---------------------------------------------------------------------------

func _update_weapons(delta: float) -> void:
	# Per-frame weapon tick: decrement cooldowns, fire eligible weapons.
	for attacker: TUnit in _units.values():
		if attacker.hull <= 0.0 or attacker.docked:
			continue
		if attacker.weapons.is_empty():
			continue
		for w: Dictionary in attacker.weapons:
			if w["cd"] > 0.0:
				w["cd"] = maxf(0.0, w["cd"] - delta)
			if w["cd"] > 0.0:
				continue
			if not _weapon_can_fire(attacker, w):
				continue
			var tgt := _find_target_for_weapon(attacker, w)
			if tgt == null:
				continue
			_fire_weapon(attacker, w, tgt)


# In-arc test. arc_center is offset from forward (0=fore, PI=aft, ±PI/2=side).
# arc_half is half the cone width; >= PI is treated as omni (always true).
func _in_arc(facing: float, from_pos: Vector2, target_pos: Vector2,
		arc_center: float, arc_half: float) -> bool:
	if arc_half >= PI:
		return true
	var diff := target_pos - from_pos
	if diff.length_squared() < 0.001:
		return true
	var rel := wrapf(diff.angle() - facing - arc_center, -PI, PI)
	return absf(rel) <= arc_half


func _weapon_can_fire(unit: TUnit, w: Dictionary) -> bool:
	match String(w.get("ordnance", "none")):
		"ammo":     return unit.ammo > 0
		"missile":  return unit.missiles > 0
		"torpedo":  return unit.torpedoes > 0
		"none":     return true
	return false


func _find_target_for_weapon(attacker: TUnit, w: Dictionary) -> TUnit:
	var range: float = float(w["range"])
	var arc_c: float = float(w["arc_center"])
	var arc_h: float = float(w["arc_half"])
	var best: TUnit = null
	var best_d: float = range + 1.0
	for cand: TUnit in _units.values():
		if cand.team == attacker.team or cand.hull <= 0.0 or cand.docked:
			continue
		# Friendly attackers (carrier + wings) are restricted to fog-visible
		# enemies; NPC capitals and enemies always "see" all opponents.
		if attacker.team == 0 and not attacker.is_npc_capital \
				and cand.team == 1 \
				and not _visible_enemy_ids.has(cand.id):
			continue
		var d: float = attacker.position.distance_to(cand.position)
		if d > range:
			continue
		if not _in_arc(attacker.facing, attacker.position, cand.position, arc_c, arc_h):
			continue
		if d < best_d:
			best_d = d
			best = cand
	return best


func _fire_weapon(attacker: TUnit, w: Dictionary, target: TUnit) -> void:
	w["cd"] = float(w["cd_max"])
	# Drain ordnance counter
	match String(w.get("ordnance", "none")):
		"ammo":    attacker.ammo = maxi(0, attacker.ammo - 1)
		"missile": attacker.missiles = maxi(0, attacker.missiles - 1)
		"torpedo": attacker.torpedoes = maxi(0, attacker.torpedoes - 1)
	# WINCHESTER trigger (wings only, after the drain)
	if attacker.is_wing and _wing_is_dry(attacker):
		_assign_order(attacker, WingOrder.RTB)
		_notif("%s — WINCHESTER, RTB" % attacker.unit_type.to_upper(), 3.0)
	# Branch on weapon kind
	match String(w["kind"]):
		"cannon":
			_apply_cannon_damage(attacker, w, target)
		"missile":
			_spawn_projectile(attacker, w, target, "missile", MISSILE_SPEED, MISSILE_TTL)
		"torpedo":
			_spawn_projectile(attacker, w, target, "torpedo", TORPEDO_SPEED, TORPEDO_TTL)


# Returns the damage-bias multiplier appropriate to the target's class.
func _bias_for_target(w: Dictionary, target: TUnit) -> float:
	var capital_target := target.is_carrier or target.is_station \
		or target.unit_type == "carrier" \
		or target.unit_type == "cruiser" \
		or target.unit_type == "destroyer" \
		or target.unit_type == "frigate" \
		or target.unit_type == "CRUISER" \
		or target.unit_type == "DESTROYER" \
		or target.unit_type == "FRIGATE"
	if capital_target:
		return float(w.get("bias_capital", 1.0))
	# Wing-class (small craft) target
	if target.is_wing:
		return float(w.get("bias_fighter", 1.0))
	return 1.0


func _skill_mult(attacker: TUnit) -> float:
	if attacker.is_wing and attacker.wing_idx >= 0 \
			and attacker.wing_idx < GameManager.wings.size():
		var wd: WingData = GameManager.wings[attacker.wing_idx]
		if wd.pilot and wd.pilot.is_available():
			return wd.pilot.skill_level / 3.0
	return 1.0


# Roll damage given attacker stats, weapon multipliers, and a defender. Pure;
# returns 0 if defense beats attack.
func _roll_damage(attacker: TUnit, w: Dictionary, defender: TUnit) -> float:
	var dmul: float = float(w.get("damage_mul", 1.0))
	var bias: float = _bias_for_target(w, defender)
	var att_roll: float = randf() * attacker.attack_power * _skill_mult(attacker) * dmul * bias
	var def_roll: float = randf() * defender.defense
	return maxf(0.0, att_roll - def_roll) * DAMAGE_SCALE


func _apply_cannon_damage(attacker: TUnit, w: Dictionary, defender: TUnit) -> void:
	var dmg := _roll_damage(attacker, w, defender)
	# Tracer always renders, even on a glancing miss
	var muzzle := _hardpoint_world(attacker, w)
	var col: Color = C_FRIENDLY if attacker.team == 0 else C_ENEMY
	_tracers.append({
		"from": muzzle, "to": defender.position,
		"ttl": TRACER_LIFE, "life": TRACER_LIFE, "col": col,
	})
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg)


func _apply_damage(attacker: TUnit, defender: TUnit, dmg: float) -> void:
	defender.hull -= dmg
	_flashes.append({"pos": defender.position, "ttl": 0.28})
	if defender.is_carrier and defender.team == 0:
		_carrier_hit_flash = maxf(_carrier_hit_flash, 0.45)
		SoundManager.combat_hit()
	if defender.hull <= 0.0:
		defender.hull = 0.0
		attacker.kills += 1
		_spawn_explosion(defender)
		if defender.team == 1 and _ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			var k: String = _ENEMY_TYPE_TO_CLASS[defender.unit_type]
			_enemy_killed_by_class[k] = int(_enemy_killed_by_class[k]) + 1
		elif defender.is_npc_capital and _ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			# Same lowercase keys (frigate / destroyer / cruiser / carrier)
			# regardless of team — sector friendly_fleet uses the same schema.
			var k: String = _ENEMY_TYPE_TO_CLASS[defender.unit_type]
			_friendly_killed_by_class[k] = int(_friendly_killed_by_class[k]) + 1
		print("[Tactical] %s destroyed (team %d, primary=%s)" % [
			defender.unit_type, defender.team,
			str(defender.is_primary_target)
		])


func _spawn_projectile(attacker: TUnit, w: Dictionary, target: TUnit,
		kind: String, speed: float, ttl: float) -> void:
	var muzzle := _hardpoint_world(attacker, w)
	var aim := (target.position - muzzle)
	if aim.length_squared() < 0.001:
		aim = Vector2(cos(attacker.facing), sin(attacker.facing))
	var vel: Vector2 = aim.normalized() * speed
	_projectiles.append({
		"kind": kind,
		"pos": muzzle,
		"vel": vel,
		"speed": speed,
		"target_id": target.id,
		"attacker_id": attacker.id,
		"team": attacker.team,
		"ttl": ttl, "life": ttl,
		"damage_mul": float(w.get("damage_mul", 1.0)),
		"bias_capital": float(w.get("bias_capital", 1.0)),
		"bias_fighter": float(w.get("bias_fighter", 1.0)),
	})


func _advance_projectiles(delta: float) -> void:
	if _projectiles.is_empty():
		return
	var alive: Array = []
	for p: Dictionary in _projectiles:
		p["ttl"] = float(p["ttl"]) - delta
		if p["ttl"] <= 0.0:
			continue
		var pos: Vector2 = p["pos"]
		var vel: Vector2 = p["vel"]
		var speed: float = float(p["speed"])
		# Missiles home weakly toward live target; torpedoes fly straight
		if String(p["kind"]) == "missile":
			var tid: int = int(p["target_id"])
			if tid in _units:
				var t: TUnit = _units[tid]
				if t.hull > 0.0 and not t.docked:
					var desired := (t.position - pos).normalized() * speed
					var cur_a := vel.angle()
					var des_a := desired.angle()
					var d_a := wrapf(des_a - cur_a, -PI, PI)
					var max_step: float = MISSILE_TURN * delta
					var step: float = clampf(d_a, -max_step, max_step)
					vel = vel.rotated(step)
		pos += vel * delta
		p["pos"] = pos
		p["vel"] = vel
		# Impact check
		var tid2: int = int(p["target_id"])
		var hit_r: float = MISSILE_HIT_R if String(p["kind"]) == "missile" else TORPEDO_HIT_R
		if tid2 in _units:
			var tgt: TUnit = _units[tid2]
			if tgt.hull > 0.0 and not tgt.docked \
					and pos.distance_to(tgt.position) <= hit_r:
				_apply_projectile_impact(p, tgt)
				continue
		alive.append(p)
	_projectiles = alive


func _apply_projectile_impact(p: Dictionary, defender: TUnit) -> void:
	var attacker_id: int = int(p["attacker_id"])
	if not (attacker_id in _units):
		# Attacker died mid-flight — still resolve, but skill_mult will be 1.0
		var fake := TUnit.new()
		fake.attack_power = 1.0
		fake.team = int(p["team"])
		_apply_damage(fake, defender, _roll_damage_synthetic(p, defender))
		return
	var attacker: TUnit = _units[attacker_id]
	# Synthesize a weapon dict for the bias/dmul lookup
	var fake_w := {
		"damage_mul": float(p["damage_mul"]),
		"bias_capital": float(p["bias_capital"]),
		"bias_fighter": float(p["bias_fighter"]),
	}
	var dmg := _roll_damage(attacker, fake_w, defender)
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg)


func _roll_damage_synthetic(p: Dictionary, defender: TUnit) -> float:
	# Fallback when the attacker no longer exists. Use stored multipliers
	# against a baseline 1.0 attack_power so something still gets applied.
	var dmul: float = float(p["damage_mul"])
	var bias: float = 1.0
	var capital_target := defender.is_carrier or defender.is_station \
		or defender.unit_type in ["carrier", "cruiser", "destroyer", "frigate"]
	if capital_target:
		bias = float(p["bias_capital"])
	elif defender.is_wing:
		bias = float(p["bias_fighter"])
	var att_roll: float = randf() * 1.0 * dmul * bias
	var def_roll: float = randf() * defender.defense
	return maxf(0.0, att_roll - def_roll) * DAMAGE_SCALE


# World-space hardpoint position for tracer/projectile spawn.
func _hardpoint_world(unit: TUnit, w: Dictionary) -> Vector2:
	var fwd  := Vector2(cos(unit.facing), sin(unit.facing))
	var perp := Vector2(-sin(unit.facing), cos(unit.facing))
	var hx: float = float(w.get("hp_x", 0.0))
	var hy: float = float(w.get("hp_y", 0.0))
	return _svg_pt(unit.position, fwd, perp, hx, hy)


func _spawn_explosion(unit: TUnit) -> void:
	# Geometry mirrors SVG §6 F4/F5 — radii are baked into _draw_world(); the
	# `scale` factor converts SVG units → in-game pixels (≈2×, as elsewhere).
	var capital := unit.is_carrier or unit.unit_type == "carrier" \
		or unit.unit_type == "cruiser" or unit.unit_type == "destroyer"
	var life: float = 0.85 if capital else 0.55
	var scale: float = 1.7 if capital else 1.5
	var debris: Array = []
	if capital:
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for i in 6:
			var a: float = rng.randf() * TAU
			# SVG F5 debris sit between r≈30–40 (outside outermost ring); scale
			# matches ring radii so debris drift past the ACC@0.25 ring tip.
			var d: float = scale * (32.0 + rng.randf() * 10.0)
			debris.append(Vector2(cos(a), sin(a)) * d)
	_explosions.append({
		"pos": unit.position,
		"ttl": life,
		"life": life,
		"scale": scale,
		"capital": capital,
		"debris": debris,
	})


func _jump_in(pos: Vector2) -> void:
	# F8 spec ≈ 6 frames at 60 fps → 0.10 s; runs until decayed by _process.
	_jump_flashes.append({"pos": pos, "ttl": 0.10, "life": 0.10})


# Build a fresh weapons array from WEAPONS_TABLE — duplicates the templates
# so each unit gets its own cooldown state.
func _make_weapons_for(table_key: String) -> Array:
	var entries: Array = WEAPONS_TABLE.get(table_key, [])
	var result: Array = []
	for e: Dictionary in entries:
		var w := e.duplicate()
		w["cd"] = 0.0
		if not w.has("damage_mul"):   w["damage_mul"]   = 1.0
		if not w.has("bias_capital"): w["bias_capital"] = 1.0
		if not w.has("bias_fighter"): w["bias_fighter"] = 1.0
		if not w.has("hp_x"):         w["hp_x"]         = 0.0
		if not w.has("hp_y"):         w["hp_y"]         = 0.0
		result.append(w)
	return result


func _populate_weapons(u: TUnit) -> void:
	var key: String = "PLAYER_CARRIER" if (u.is_carrier and u.team == 0) else u.unit_type
	u.weapons = _make_weapons_for(key)


# Reset every weapon's cooldown to 0 (called on wing relaunch).
func _reset_weapon_cooldowns(u: TUnit) -> void:
	for w: Dictionary in u.weapons:
		w["cd"] = 0.0


func _wing_is_dry(wing: TUnit) -> bool:
	# A wing is dry when no weapon can fire — every ordnance counter the
	# wing's hardpoints depend on is at 0. Shuttles / capital wings have
	# only "none"-ordnance weapons (or no weapons), and are never dry.
	if wing.weapons.is_empty():
		return false
	for w: Dictionary in wing.weapons:
		if _weapon_can_fire(wing, w):
			return false
	return true


# ---------------------------------------------------------------------------
# Mission check
# ---------------------------------------------------------------------------

func _end_mission(label: String, success: bool) -> void:
	_mission_state = "success" if success else "failure"
	_end_label     = label
	_end_timer     = 2.8
	print("[Tactical] %s" % label)
	if success:
		SoundManager.success()
	else:
		SoundManager.failure()


func _check_mission() -> void:
	# Universal failure: carrier destroyed
	if _carrier_id in _units and _units[_carrier_id].hull <= 0.0:
		_end_mission("CARRIER DESTROYED", false)
		return

	var mtype: MissionData.MissionType = _mission.mission_type if _mission else MissionData.MissionType.STRIKE
	match mtype:

		MissionData.MissionType.STRIKE, MissionData.MissionType.CARRIER_STRIKE:
			if _primary_id in _units and _units[_primary_id].hull <= 0.0:
				_end_mission("PRIMARY TARGET DESTROYED", true)

		MissionData.MissionType.INTERCEPT:
			if _all_enemies_dead():
				_end_mission("ALL CONTACTS NEUTRALISED", true)

		MissionData.MissionType.SWEEP:
			if _all_type_dead("destroyer"):
				_end_mission("SECTOR CLEARED", true)

		MissionData.MissionType.DEFEND:
			if _station_id in _units and _units[_station_id].hull <= 0.0:
				_end_mission("STATION DESTROYED", false)
			elif _all_waves_spawned and _all_enemies_dead():
				_end_mission("STATION DEFENDED", true)

		MissionData.MissionType.RECON:
			if _scan_done:
				_end_mission("SCAN COMPLETE", true)

		MissionData.MissionType.BATTLE:
			if _all_enemies_dead():
				_end_mission("ENEMY FLEET DESTROYED", true)

		MissionData.MissionType.ESCORT, MissionData.MissionType.ESCORT_RESUPPLY:
			if _escort_id in _units:
				var et: TUnit = _units[_escort_id]
				if et.hull <= 0.0:
					_end_mission("ESCORT TARGET DESTROYED", false)
				elif et.position.distance_to(et.destination) < 70.0:
					_end_mission("ESCORT SUCCESSFUL", true)


func _finish() -> void:
	# ── 1. Snapshot sector control before war ticks ───────────────────────
	var ctrl_before: Array[int] = []
	var tier_before := WarStateManager.supply_tier
	for s in WarStateManager.sectors:
		ctrl_before.append(s.control)

	# ── 2. Collect wing / pilot reports and apply results ─────────────────
	var pilot_reports: Array = []
	var wing_reports:  Array = []

	for unit: TUnit in _units.values():
		if not unit.is_wing or unit.wing_idx < 0:
			continue
		var wd: WingData = GameManager.wings[unit.wing_idx]
		var hull_lost: float = unit.initial_hull - unit.hull
		var craft_lost := wd.craft_count if unit.hull <= 0.0 \
			else int(hull_lost * float(wd.max_craft))
		var pilot_kia     := unit.hull <= 0.0
		var pilot_wounded := (not pilot_kia) and hull_lost > 0.45
		var xp := unit.kills * 12 + (20 if _mission_state == "success" else 5)

		pilot_reports.append({
			"wing_type":  wd.type_label(),
			"pilot_name": wd.pilot.pilot_name if wd.pilot else "—",
			"callsign":   wd.pilot.callsign   if wd.pilot else "—",
			"kills":      unit.kills,
			"kia":        pilot_kia,
			"wounded":    pilot_wounded,
			"hull_pct":   unit.hull,
		})
		wing_reports.append({
			"wing_type":  wd.type_label(),
			"craft_lost": craft_lost,
			"model":      wd.model_label(),
		})
		GameManager.apply_wing_result(unit.wing_idx, craft_lost,
			pilot_kia, pilot_wounded, unit.kills, xp)

	# ── 3. Score ──────────────────────────────────────────────────────────
	var score_gained := 0
	if _mission_state == "success":
		score_gained = 100 * (_mission.difficulty if _mission else 1)
		GameManager.add_score(score_gained)
		GameManager.missions_succeeded += 1

	# ── 4. War ticks + full repair ────────────────────────────────────────
	var final_hull := clampf(
		_units[_carrier_id].hull if _carrier_id in _units else 0.2,
		0.05, 1.0
	)
	var sector_idx: int = _mission.target_sector_idx if _mission else -1
	GameManager.return_to_base(final_hull, sector_idx,
		_enemy_killed_by_class.duplicate(),
		_friendly_killed_by_class.duplicate())   # also sets hull → 1.0

	# ── 5. Diff sector changes ────────────────────────────────────────────
	var sector_changes: Array = []
	for i in WarStateManager.sectors.size():
		if ctrl_before[i] != WarStateManager.sectors[i].control:
			sector_changes.append({
				"name": WarStateManager.sectors[i].sector_name,
				"from": ctrl_before[i],
				"to":   WarStateManager.sectors[i].control,
			})

	# ── 6. Write debrief data ─────────────────────────────────────────────
	GameManager.debrief_data = {
		"mission_type":    _mission.type_label() if _mission else "UNKNOWN",
		"sector_name":     WarStateManager.sectors[_mission.target_sector_idx].sector_name \
			if _mission else "—",
		"outcome":         _mission_state,
		"score_gained":    score_gained,
		"total_score":     GameManager.score,
		"pilot_reports":   pilot_reports,
		"wing_reports":    wing_reports,
		"sector_changes":  sector_changes,
		"supply_tier":     WarStateManager.supply_tier,
		"supply_tier_before": tier_before,
		"war_ticks":       WarStateManager.war_tick_count,
		"enemy_killed":    _enemy_killed_by_class.duplicate(),
		"friendly_killed": _friendly_killed_by_class.duplicate(),
	}

	get_node("/root/Main").go_to(GameManager.State.DEBRIEF)


# ---------------------------------------------------------------------------
# Drawing — world helpers
# ---------------------------------------------------------------------------

func _draw_grid() -> void:
	const GRID_STEP := 200.0
	var start := s2w(Vector2.ZERO)
	var end   := s2w(Vector2(1280, 720))
	var x: float = ceil(start.x / GRID_STEP) * GRID_STEP
	while x < end.x:
		var y: float = ceil(start.y / GRID_STEP) * GRID_STEP
		while y < end.y:
			var sp := w2s(Vector2(x, y))
			draw_circle(sp, 1.2, C_GRID)
			y += GRID_STEP
		x += GRID_STEP


func _draw_hazards() -> void:
	# Nebulas first (gas clouds), then asteroid fields on top.
	for h in _hazards:
		var kind: String = h["kind"]
		var center: Vector2 = h["center"]
		var radius: float   = h["radius"]
		var csp := w2s(center)
		# Cull hazards whose bounding circle is fully off-screen.
		if csp.x + radius * cam_zoom < -40.0 or csp.x - radius * cam_zoom > 1320.0:
			continue
		if csp.y + radius * cam_zoom < -40.0 or csp.y - radius * cam_zoom > 760.0:
			continue
		if kind == "nebula":
			_draw_nebula(h)
		elif kind == "asteroid":
			_draw_asteroid_field(h)


func _draw_nebula(h: Dictionary) -> void:
	var center: Vector2 = h["center"]
	# Soft greenish-purple gas — three layered hues so it reads as gas, not fog.
	var fill_a := Color(0.18, 0.42, 0.55, 0.10)
	var fill_b := Color(0.32, 0.18, 0.50, 0.08)
	var rim    := Color(0.45, 0.78, 0.92, 0.55)
	for b in h["blobs"]:
		var bp: Vector2 = center + (b["off"] as Vector2)
		var br: float = float(b["r"])
		var bsp := w2s(bp)
		var sr := br * cam_zoom
		# Two filled passes for layered colour
		draw_circle(bsp, sr,        fill_a)
		draw_circle(bsp, sr * 0.70, fill_b)
	# Dashed rim along each blob's perimeter (subtle — keeps "gas not fortress")
	for b in h["blobs"]:
		var bp: Vector2 = center + (b["off"] as Vector2)
		var br: float = float(b["r"])
		var bsp := w2s(bp)
		var sr := br * cam_zoom
		var dash_n := 36
		for k in dash_n:
			if k % 2 == 1:
				continue
			var a0 := TAU * float(k) / float(dash_n)
			var a1 := TAU * float(k + 1) / float(dash_n)
			draw_arc(bsp, sr, a0, a1, 4, rim, 1.0)


func _draw_asteroid_field(h: Dictionary) -> void:
	var center: Vector2 = h["center"]
	var radius: float   = h["radius"]
	var csp := w2s(center)
	# Faint dashed boundary so the player can see the no-go zone for capitals.
	var rim := Color(0.52, 0.42, 0.28, 0.55)
	var dash_n := 64
	for k in dash_n:
		if k % 2 == 1:
			continue
		var a0 := TAU * float(k) / float(dash_n)
		var a1 := TAU * float(k + 1) / float(dash_n)
		draw_arc(csp, radius * cam_zoom, a0, a1, 3, rim, 1.0)
	# Individual asteroid blips — flat ochre dots
	var rock_col      := Color(0.70, 0.58, 0.38, 0.95)
	var rock_dim      := Color(0.50, 0.42, 0.28, 0.85)
	for r in h["rocks"]:
		var rp: Vector2 = center + (r["off"] as Vector2)
		var rsp := w2s(rp)
		# Skip rocks well outside the screen
		if rsp.x < -8.0 or rsp.x > 1288.0 or rsp.y < -8.0 or rsp.y > 728.0:
			continue
		var rad: float = float(r["r"]) * cam_zoom
		draw_circle(rsp, rad, rock_col)
		# Tiny shadow dot offset by 1 px gives the field a textured look
		draw_circle(rsp + Vector2(0.6, 0.6), maxf(0.5, rad * 0.55), rock_dim)
	# Centre tag
	if cam_zoom >= 0.4:
		draw_string(ThemeDB.fallback_font, csp + Vector2(-22, -radius * cam_zoom - 6),
			"AST FIELD", HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(rim.r, rim.g, rim.b, 0.75))


func _draw_waypoints(carrier: TUnit) -> void:
	if carrier.waypoints.is_empty():
		return
	var prev := w2s(carrier.position)
	for wp in carrier.waypoints:
		var sp := w2s(wp)
		draw_line(prev, sp, Color(C_WP.r, C_WP.g, C_WP.b, 0.45), 1.0)
		draw_arc(sp, 5.0, 0.0, TAU, 12, C_WP, 1.0)
		draw_arc(sp, 2.0, 0.0, TAU, 8, C_WP, 1.2)
		prev = sp


func _draw_wing_waypoints(wing: TUnit) -> void:
	var c_wing_wp := Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.65)
	var prev := w2s(wing.position)
	for wp in wing.waypoints:
		var sp := w2s(wp)
		draw_line(prev, sp, Color(c_wing_wp.r, c_wing_wp.g, c_wing_wp.b, 0.40), 1.0)
		draw_arc(sp, 5.0, 0.0, TAU, 12, c_wing_wp, 1.0)
		draw_arc(sp, 2.0, 0.0, TAU, 8, c_wing_wp, 1.2)
		prev = sp


func _draw_unit(unit: TUnit) -> void:
	var sp  := w2s(unit.position)
	if not _on_screen(sp, 30.0):
		return
	var col := C_FRIENDLY if unit.team == 0 else C_ENEMY
	if unit.is_primary_target:
		col = C_PRIMARY

	# Hull bar above unit
	_draw_hull_bar(sp.x - 14, sp.y - 20, 28, 4, unit.hull,
		_pct_col(unit.hull) if unit.team == 0 else col.darkened(0.2))

	# Selection ring
	if unit.id == _selected_id:
		draw_arc(sp, 18.0 + abs(sin(_pulse)) * 2.0, 0.0, TAU, 32, C_SELECT, 1.5)

	# Primary target pulse ring
	if unit.is_primary_target and unit.hull > 0.0:
		var pr: float = 22.0 + float(abs(sin(_pulse * 1.5))) * 4.0
		draw_arc(sp, pr, 0.0, TAU, 32, Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, 0.55), 1.2)

	# Shape dispatch
	if unit.unit_type == "transport":
		_blip_transport(sp)
		return
	if unit.is_station:
		_blip_station(sp, col)
		return
	if unit.is_escort_target:
		_blip_transport(sp)   # same visual, friendly colour already correct
		return
	if unit.is_carrier:
		_blip_player_carrier(sp, col, unit.hull, GameManager.carrier_class)
		# §11 floating callsign + hull readout above the carrier blip
		var cls_lbl: String = ["ESCORT", "FLEET", "SUPER"][int(GameManager.carrier_class)]
		var lbl := "CV · %s · HULL %d%%" % [cls_lbl, int(round(unit.hull * 100.0))]
		draw_string(ThemeDB.fallback_font, sp + Vector2(-44, -30),
			lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.85))
	elif unit.team == 1 or unit.is_npc_capital:
		match unit.unit_type:
			"carrier":   _blip_enemy_carrier(sp, col)
			"cruiser":   _blip_cruiser(sp, col)
			"destroyer": _blip_destroyer(sp, col)
			"frigate":   _blip_frigate(sp, col, unit.is_stealth)
			_:           _blip_cruiser(sp, col)
	else:
		_blip_wing(sp, unit.facing, unit.unit_type, col)

	# Dead unit mark
	if unit.hull <= 0.0:
		draw_line(sp + Vector2(-7, -7), sp + Vector2(7,  7), C_DIM, 1.5)
		draw_line(sp + Vector2( 7, -7), sp + Vector2(-7, 7), C_DIM, 1.5)


# Wing blip shapes
#
# All silhouettes mirror the SVG sprite sheet (Frontier Carrier Command
# Sprites.html). SVG convention: nose points up (-y), +x is right of nose.
# SVG units are 2× the in-game pixel size, so we render at scale 0.5.

const _SVG_S := 0.5


# Map an SVG point into world space at center sp, given facing and forward/perp
# basis vectors. SVG -y → +fwd; SVG +x → +perp.
func _svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2,
		sx: float, sy: float) -> Vector2:
	return sp + perp * (sx * _SVG_S) - fwd * (sy * _SVG_S)


# Stroke a closed polygon defined by SVG points. Optional translucent fill.
func _svg_poly(sp: Vector2, fwd: Vector2, perp: Vector2,
		svg_pts: Array, col: Color, stroke_w: float, fill: Color = Color(0,0,0,0)) -> void:
	var pts := PackedVector2Array()
	for p in svg_pts:
		var v: Vector2 = p
		pts.append(_svg_pt(sp, fwd, perp, v.x, v.y))
	if fill.a > 0.0:
		draw_colored_polygon(pts, fill)
	pts.append(pts[0])
	draw_polyline(pts, col, stroke_w)


# Stroke a single line between two SVG points.
func _svg_line(sp: Vector2, fwd: Vector2, perp: Vector2,
		ax: float, ay: float, bx: float, by: float,
		col: Color, w: float) -> void:
	draw_line(
		_svg_pt(sp, fwd, perp, ax, ay),
		_svg_pt(sp, fwd, perp, bx, by),
		col, w)


func _blip_wing(sp: Vector2, facing: float, wtype: String, col: Color) -> void:
	var fwd  := Vector2(cos(facing), sin(facing))
	var perp := Vector2(-sin(facing), cos(facing))
	var fill_30 := Color(col.r, col.g, col.b, 0.30)
	var fill_10 := Color(col.r, col.g, col.b, 0.10)

	match wtype:
		"SCOUT":
			# 6-dot fading tail behind nose, then center dot, then nose tick
			for i in 6:
				var p := _svg_pt(sp, fwd, perp, 0.0, 4.0 + float(i) * 3.5)
				var r: float = (1.6 - float(i) * 0.18) * _SVG_S
				var a: float = 0.85 - float(i) * 0.13
				draw_circle(p, r, Color(col.r, col.g, col.b, a))
			draw_circle(sp, 2.6 * _SVG_S, col)
			_svg_line(sp, fwd, perp, 0, -3, 0, -6, col, 0.8)

		"FIGHTER":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -12), Vector2(10, 8), Vector2(-10, 8)
			], col, 1.2)
			_svg_line(sp, fwd, perp, 0, -12, 0, -16, col, 1.0)

		"HEAVY_FIGHTER":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -15), Vector2(12, 11), Vector2(-12, 11)
			], col, 1.2)
			_svg_line(sp, fwd, perp, -12, 11, -18, 11, col, 1.2)
			_svg_line(sp, fwd, perp,  12, 11,  18, 11, col, 1.2)
			_svg_line(sp, fwd, perp, 0, -15, 0, -19, col, 1.0)

		"BOMBER":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -10), Vector2(16, 10), Vector2(-16, 10)
			], col, 1.2, fill_30)
			# Cockpit detail
			_svg_line(sp, fwd, perp, -6, -7, 6, -7,
				Color(col.r, col.g, col.b, 0.6), 0.8)
			_svg_line(sp, fwd, perp, 0, -10, 0, -14, col, 1.0)

		"GUNSHIP":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -12), Vector2(12, 0), Vector2(0, 12), Vector2(-12, 0)
			], col, 1.2)
			# Outward ticks at each diamond vertex
			_svg_line(sp, fwd, perp, 0, -12, 0, -17, col, 1.0)
			_svg_line(sp, fwd, perp, 0,  12, 0,  17, col, 1.0)
			_svg_line(sp, fwd, perp, -12, 0, -17, 0, col, 1.0)
			_svg_line(sp, fwd, perp,  12, 0,  17, 0, col, 1.0)

		"SHUTTLE":
			# Rounded square (approximated as a plain rect at this scale)
			_svg_poly(sp, fwd, perp, [
				Vector2(-10, -10), Vector2(10, -10),
				Vector2(10, 10),   Vector2(-10, 10)
			], col, 1.2)
			# Faint horizontal bisect
			_svg_line(sp, fwd, perp, -6, 0, 6, 0,
				Color(col.r, col.g, col.b, 0.5), 0.6)

		"RECON":
			_svg_line(sp, fwd, perp, 0, -12, 0, 12, col, 1.2)
			_svg_line(sp, fwd, perp, -12, 0, 12, 0, col, 1.2)
			draw_circle(sp, 1.8 * _SVG_S, col)

		"FRIGATE":
			# Elongated hex hull, central spine, hardpoint pips, engine bloom
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -20), Vector2(7, -13), Vector2(7, 13),
				Vector2(0,  20), Vector2(-7, 13), Vector2(-7, -13)
			], col, 1.4, fill_10)
			_svg_line(sp, fwd, perp, 0, -17, 0, 17, col, 1.0)
			_svg_line(sp, fwd, perp, 0, -20, 0, -25, col, 1.0)
			_svg_line(sp, fwd, perp,  7, 0,  10, 0, col, 0.9)
			_svg_line(sp, fwd, perp, -7, 0, -10, 0, col, 0.9)
			draw_circle(_svg_pt(sp, fwd, perp,  2.5, 18), 1.2 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp, -2.5, 18), 1.2 * _SVG_S * 2.0, col)

		"DESTROYER":
			# Chamfered octagon hull, spine, deck divider, 4 turret pips, bridge
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -28), Vector2(8, -22), Vector2(11, -12),
				Vector2(11,  12), Vector2(8,  22), Vector2(0,  28),
				Vector2(-8,  22), Vector2(-11, 12), Vector2(-11, -12),
				Vector2(-8, -22)
			], col, 1.6, fill_10)
			_svg_line(sp, fwd, perp, 0, -25, 0, 25, col, 1.0)
			_svg_line(sp, fwd, perp, -11, 0, 11, 0, col, 0.9)
			_svg_line(sp, fwd, perp, 0, -28, 0, -34, col, 1.0)
			draw_circle(_svg_pt(sp, fwd, perp,  6, -12), 1.6 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp, -6, -12), 1.6 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp,  6,  12), 1.6 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp, -6,  12), 1.6 * _SVG_S * 2.0, col)
			_svg_poly(sp, fwd, perp, [
				Vector2(-2, -3), Vector2(2, -3),
				Vector2(2,  3),  Vector2(-2, 3)
			], col, 0.8, col)

		"CRUISER":
			# Long chamfered octagon, thick spine, 2 deck dividers,
			# 6 turret pips, bridge bar — apex friendly escort
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -38), Vector2(10, -30), Vector2(15, -18),
				Vector2(15,  18), Vector2(10,  30), Vector2(0,  38),
				Vector2(-10, 30), Vector2(-15, 18), Vector2(-15, -18),
				Vector2(-10, -30)
			], col, 1.6, fill_10)
			_svg_line(sp, fwd, perp, 0, -34, 0, 34, col, 1.4)
			_svg_line(sp, fwd, perp, -15, -12, 15, -12, col, 0.9)
			_svg_line(sp, fwd, perp, -15,  12, 15,  12, col, 0.9)
			_svg_line(sp, fwd, perp, 0, -38, 0, -44, col, 1.2)
			draw_circle(_svg_pt(sp, fwd, perp,  8, -22), 1.8 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp, -8, -22), 1.8 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp,  8,   0), 1.8 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp, -8,   0), 1.8 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp,  8,  22), 1.8 * _SVG_S * 2.0, col)
			draw_circle(_svg_pt(sp, fwd, perp, -8,  22), 1.8 * _SVG_S * 2.0, col)
			_svg_poly(sp, fwd, perp, [
				Vector2(-3, -5), Vector2(3, -5),
				Vector2(3,  5),  Vector2(-3, 5)
			], col, 0.8, col)

		_:
			draw_circle(sp, 5.0, col)


# Capital ship blips
#
# Geometry mirrors the SVG sprite sheet. Capital ships use a fixed orientation
# (no facing rotation) — fwd/perp are world-aligned.

const _CAP_FWD  := Vector2(0, -1)   # SVG -y → world up
const _CAP_PERP := Vector2(1,  0)   # SVG +x → world right


# Stroke a single edge between two SVG points with a dash pattern.
# dash_on/dash_off are SVG units (matches stroke-dasharray="N M").
func _svg_dashed_edge(sp: Vector2, fwd: Vector2, perp: Vector2,
		ax: float, ay: float, bx: float, by: float,
		col: Color, w: float, dash_on: float, dash_off: float) -> void:
	var a := _svg_pt(sp, fwd, perp, ax, ay)
	var b := _svg_pt(sp, fwd, perp, bx, by)
	var total := a.distance_to(b)
	if total <= 0.0:
		return
	var dir := (b - a) / total
	var step: float = (dash_on + dash_off) * _SVG_S
	var on_len: float = dash_on * _SVG_S
	var t: float = 0.0
	while t < total:
		var seg_end: float = minf(t + on_len, total)
		draw_line(a + dir * t, a + dir * seg_end, col, w)
		t += step


# Stroke the perimeter of a polygon with a dash pattern (SVG units).
func _svg_dashed_poly(sp: Vector2, fwd: Vector2, perp: Vector2,
		svg_pts: Array, col: Color, w: float,
		dash_on: float, dash_off: float) -> void:
	var n: int = svg_pts.size()
	for i in n:
		var a: Vector2 = svg_pts[i]
		var b: Vector2 = svg_pts[(i + 1) % n]
		_svg_dashed_edge(sp, fwd, perp, a.x, a.y, b.x, b.y, col, w, dash_on, dash_off)


# Player carrier — sized by class (Escort / Fleet / Super), with deck lines,
# dock notches, optional superstructure / antenna, hull-damage cracks, and
# venting flicker dots.
func _blip_player_carrier(sp: Vector2, col: Color, hull: float, class_idx: int) -> void:
	var fwd  := _CAP_FWD
	var perp := _CAP_PERP

	# Class config: width × height in SVG units, deck line count, notch count
	var cfg: Array
	match class_idx:
		1:  cfg = [100.0, 56.0, 1, 6, true,  false]   # Fleet
		2:  cfg = [128.0, 68.0, 2, 8, true,  true]    # Super
		_:  cfg = [72.0,  44.0, 1, 4, false, false]   # Escort

	var w: float = cfg[0]
	var h: float = cfg[1]
	var decks: int = cfg[2]
	var notches: int = cfg[3]
	var supr: bool = cfg[4]
	var antenna: bool = cfg[5]

	var fill_12 := Color(col.r, col.g, col.b, 0.12 * col.a)

	# Hull rectangle
	_svg_poly(sp, fwd, perp, [
		Vector2(-w * 0.5, -h * 0.5), Vector2( w * 0.5, -h * 0.5),
		Vector2( w * 0.5,  h * 0.5), Vector2(-w * 0.5,  h * 0.5),
	], col, 1.4, fill_12)

	# Deck lines — horizontal strips inset 2 SVG units from each edge
	for i in decks:
		var y: float = -h * 0.5 + float(i + 1) * (h / float(decks + 1))
		_svg_line(sp, fwd, perp, -w * 0.5 + 2.0, y, w * 0.5 - 2.0, y, col, 0.9)

	# Dock notches — short ticks projecting from the top edge
	for i in notches:
		var x: float = -w * 0.5 + float(i + 1) * (w / float(notches + 1))
		_svg_line(sp, fwd, perp, x, -h * 0.5, x, -h * 0.5 + 4.0, col, 1.0)

	# Superstructure block
	if supr:
		var supr_col := Color(col.r, col.g, col.b, 0.5 * col.a)
		_svg_poly(sp, fwd, perp, [
			Vector2(w * 0.5 - 12.0, h * 0.5 - 2.0),
			Vector2(w * 0.5 - 2.0,  h * 0.5 - 2.0),
			Vector2(w * 0.5 - 2.0,  h * 0.5 + 4.0),
			Vector2(w * 0.5 - 12.0, h * 0.5 + 4.0),
		], col, 0.6, supr_col)

	# Antenna mast (Supercarrier only)
	if antenna:
		_svg_line(sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5,
			-w * 0.5 + 4.0, -h * 0.5 - 8.0, col, 0.8)
		_svg_line(sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5 - 8.0,
			-w * 0.5 + 1.0, -h * 0.5 - 10.0, col, 0.8)
		_svg_line(sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5 - 8.0,
			-w * 0.5 + 7.0, -h * 0.5 - 10.0, col, 0.8)

	# Hull-damage cracks (red zigzags, hull < 0.6)
	if hull < 0.6:
		var crack_col := C_ENEMY
		var p0 := _svg_pt(sp, fwd, perp, -w * 0.5 +  6.0,  0.0)
		var p1 := _svg_pt(sp, fwd, perp, -w * 0.5 + 10.0, -3.0)
		var p2 := _svg_pt(sp, fwd, perp, -w * 0.5 + 14.0,  2.0)
		var p3 := _svg_pt(sp, fwd, perp, -w * 0.5 + 18.0, -2.0)
		draw_polyline(PackedVector2Array([p0, p1, p2, p3]), crack_col, 1.0)
		var q0 := _svg_pt(sp, fwd, perp, 0.0, -h * 0.5 + 4.0)
		var q1 := _svg_pt(sp, fwd, perp, 4.0, -h * 0.5 + 8.0)
		var q2 := _svg_pt(sp, fwd, perp, -2.0, -h * 0.5 + 12.0)
		draw_polyline(PackedVector2Array([q0, q1, q2]), crack_col, 1.0)

	# Venting flicker dots (hull < 0.3)
	if hull < 0.3:
		var flick: float = 0.4 + 0.6 * float(abs(sin(_pulse * 3.5 + sp.x * 0.01)))
		var dot := Color(C_ENEMY.r, C_ENEMY.g, C_ENEMY.b, flick)
		draw_circle(_svg_pt(sp, fwd, perp,  w * 0.5 - 4.0, -3.0), 1.0 * _SVG_S * 2.0, dot)
		draw_circle(_svg_pt(sp, fwd, perp, -w * 0.5 + 4.0,  6.0), 1.0 * _SVG_S * 2.0, dot)
		draw_circle(_svg_pt(sp, fwd, perp,  0.0, h * 0.5 - 2.0),  1.0 * _SVG_S * 2.0, dot)


# Enemy carrier — boss silhouette: 32-unit square + bold cross.
func _blip_enemy_carrier(sp: Vector2, col: Color) -> void:
	var fwd := _CAP_FWD
	var perp := _CAP_PERP
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(-16, -16), Vector2(16, -16),
		Vector2(16,  16),  Vector2(-16, 16),
	], col, 1.6, fill_20)
	_svg_line(sp, fwd, perp, -16, 0, 16, 0, col, 1.4)
	_svg_line(sp, fwd, perp, 0, -16, 0, 16, col, 1.4)


# Enemy cruiser — boxy fortress rectangle 44×64 SVG with bulkhead lines,
# central crosshair, and 4 corner pips suggesting heavy turret mounts.
func _blip_cruiser(sp: Vector2, col: Color) -> void:
	var fwd := _CAP_FWD
	var perp := _CAP_PERP
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(-22, -32), Vector2(22, -32),
		Vector2( 22,  32), Vector2(-22, 32),
	], col, 1.6, fill_20)
	# Bulkhead dividers — fore / mid / aft compartments
	_svg_line(sp, fwd, perp, -22, -12, 22, -12, col, 1.0)
	_svg_line(sp, fwd, perp, -22,  12, 22,  12, col, 1.0)
	# Central crosshair
	_svg_line(sp, fwd, perp, -5, 0, 5, 0, col, 1.0)
	_svg_line(sp, fwd, perp, 0, -5, 0, 5, col, 1.0)
	# 4 corner turret pips
	_svg_poly(sp, fwd, perp, [
		Vector2(-17, -27), Vector2(-13, -27),
		Vector2(-13, -23), Vector2(-17, -23),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 13, -27), Vector2( 17, -27),
		Vector2( 17, -23), Vector2( 13, -23),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-17,  23), Vector2(-13,  23),
		Vector2(-13,  27), Vector2(-17,  27),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 13,  23), Vector2( 17,  23),
		Vector2( 17,  27), Vector2( 13,  27),
	], col, 0.8, col)


# Enemy destroyer — elongated 56×26 SVG diamond with central crosshair and
# two amidships turret pips.
func _blip_destroyer(sp: Vector2, col: Color) -> void:
	var fwd := _CAP_FWD
	var perp := _CAP_PERP
	var fill_18 := Color(col.r, col.g, col.b, 0.18 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -28), Vector2(13, 0),
		Vector2(0,  28), Vector2(-13, 0),
	], col, 1.5, fill_18)
	_svg_line(sp, fwd, perp, -7, 0, 7, 0, col, 1.0)
	_svg_line(sp, fwd, perp, 0, -7, 0, 7, col, 1.0)
	_svg_poly(sp, fwd, perp, [
		Vector2( 5, -1.5), Vector2( 8, -1.5),
		Vector2( 8,  1.5), Vector2( 5,  1.5),
	], col, 0.6, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-8, -1.5), Vector2(-5, -1.5),
		Vector2(-5,  1.5), Vector2(-8,  1.5),
	], col, 0.6, col)


# Enemy frigate — elongated 40×18 SVG dashed diamond with inner crosshair.
# Stealth mode: visibility cycles in and out of phase, so the silhouette
# flickers between fully visible and gone.
func _blip_frigate(sp: Vector2, col: Color, stealth: bool = false) -> void:
	var fwd := _CAP_FWD
	var perp := _CAP_PERP
	var diamond := [
		Vector2(0, -20), Vector2(9, 0),
		Vector2(0,  20), Vector2(-9, 0),
	]
	if stealth:
		var stealth_phase: float = float(sin(_pulse * 0.65 + sp.y * 0.004))
		if stealth_phase < -0.25:
			return   # off-phase — invisible
		var flicker: float = float(abs(sin(_pulse * 2.4 + sp.x * 0.007))) \
			* (0.5 + stealth_phase * 0.5)
		var fc := Color(col.r, col.g, col.b, 0.20 + flicker * 0.55)
		_svg_dashed_poly(sp, fwd, perp, diamond, fc, 1.2, 3.0, 3.0)
		_svg_line(sp, fwd, perp, -3, 0, 3, 0, fc, 0.9)
		_svg_line(sp, fwd, perp, 0, -3, 0, 3, fc, 0.9)
		return
	_svg_dashed_poly(sp, fwd, perp, diamond, col, 1.4, 3.0, 3.0)
	_svg_line(sp, fwd, perp, -3, 0, 3, 0, col, 0.9)
	_svg_line(sp, fwd, perp, 0, -3, 0, 3, col, 0.9)


func _blip_transport(sp: Vector2) -> void:
	var sz := 9.0
	# Hollow square (shuttle-style)
	draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		Color(C_TRANSPORT.r, C_TRANSPORT.g, C_TRANSPORT.b, 0.25))
	draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		C_TRANSPORT, false, 1.4)
	# Centre dot
	draw_circle(sp, 2.0, C_TRANSPORT)
	# "S" label
	draw_string(ThemeDB.fallback_font, sp + Vector2(8, 4),
		"SUPPLY", HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
		Color(C_TRANSPORT.r, C_TRANSPORT.g, C_TRANSPORT.b, 0.85))


# ---------------------------------------------------------------------------
# HUD helpers
# ---------------------------------------------------------------------------

func _draw_inspect_tooltip(unit: TUnit, font: Font) -> void:
	var sp  := w2s(unit.position)
	var tx  := clampf(sp.x + 14.0, 4.0, 1180.0)
	var ty  := clampf(sp.y - 54.0, 4.0, 660.0)
	var accent: Color = C_FRIENDLY if unit.team == 0 else C_ENEMY

	var type_lbl: String = unit.unit_type.to_upper()
	var hull_pct := int(unit.hull * 100.0)
	var role_lbl: String
	match unit.unit_type:
		"carrier":   role_lbl = "CARRIER  — heavy, slow, high hull"
		"cruiser":   role_lbl = "CRUISER  — long range, heavy guns"
		"destroyer": role_lbl = "DESTROYER — anti-fighter, flak"
		"frigate":   role_lbl = "FRIGATE  — fast, stealth capable"
		_:           role_lbl = type_lbl

	var lines: Array = [
		"[ %s ]" % type_lbl,
		"HULL   %d%%" % hull_pct,
		"ATK    %.2f  DEF %.2f" % [unit.attack_power, unit.defense],
		"RANGE  %.0f" % unit.attack_range,
		role_lbl,
	]

	# Friendly-specific fields
	if unit.team == 0 and unit.is_wing:
		var order_lbl: String = "WAYPOINT" if unit.order == WingOrder.WAYPOINT \
			else (ORDER_LABELS[unit.order] if unit.order < ORDER_LABELS.size() else "?")
		lines.append("ORDER  %s" % order_lbl)
		lines.append("KILLS  %d" % unit.kills)
		if unit.wing_idx >= 0 and unit.wing_idx < GameManager.wings.size():
			var wd: WingData = GameManager.wings[unit.wing_idx]
			lines.append("CRAFT  %d/%d" % [wd.craft_count, wd.max_craft])
			if wd.pilot:
				lines.append("PILOT  '%s' Sk%d" % [wd.pilot.callsign, wd.pilot.skill_level])
		if unit.max_missiles > 0:
			lines.append("MSL    %d/%d" % [unit.missiles, unit.max_missiles])
		if unit.max_torpedoes > 0:
			lines.append("TORP   %d/%d" % [unit.torpedoes, unit.max_torpedoes])
		if unit.max_ammo > 0:
			lines.append("AMMO   %d/%d" % [unit.ammo, unit.max_ammo])
		if _wing_is_dry(unit):
			lines.append("WINCHESTER — RTB")

	# Enemy-specific flags
	if unit.is_stealth:
		lines.append("STEALTH CAPABLE")
	if unit.is_primary_target:
		lines.append("PRIMARY TARGET")

	var pad  := 6.0
	var lh   := 14.0
	var bw   := 178.0
	var bh   := pad * 2.0 + lines.size() * lh
	var bx := clampf(tx, 4.0, 1280.0 - bw - 4.0)
	var by := clampf(ty, 4.0, 720.0 - bh - 4.0)

	draw_rect(Rect2(bx, by, bw, bh), Color(0.02, 0.06, 0.04, 0.92))
	draw_rect(Rect2(bx, by, bw, bh), accent, false, 1.0)
	draw_line(Vector2(bx, by + lh + pad * 1.5),
		Vector2(bx + bw, by + lh + pad * 1.5), accent, 0.8)

	for i in lines.size():
		var col := accent if i == 0 else C_TEXT
		draw_string(font, Vector2(bx + pad, by + pad + lh * (i + 1) - 2.0),
			lines[i], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)

	draw_circle(sp, 3.5, accent)


func _draw_hull_bar(x: float, y: float, w: float, h: float,
		pct: float, col: Color) -> void:
	draw_rect(Rect2(x, y, w, h), Color(0.08, 0.12, 0.08))
	draw_rect(Rect2(x, y, w * clampf(pct, 0.0, 1.0), h), col)
	draw_rect(Rect2(x, y, w, h), C_HUD_BDR, false, 0.8)


# Resbar per SPRITES.md §7: deep-bg track, 1 px grid border, color-coded fill.
func _draw_resbar_track(x: float, y: float, w: float, h: float,
		pct: float, col: Color) -> void:
	draw_rect(Rect2(x, y, w, h), Color(0.02, 0.04, 0.03))
	draw_rect(Rect2(x, y, w * clampf(pct, 0.0, 1.0), h), col)
	draw_rect(Rect2(x, y, w, h), C_HUD_BDR, false, 1.0)


# Full resbar row: [LABEL][120 × 8 track][pct%]
func _draw_resbar(font: Font, x: float, y: float, label: String,
		pct: float, col: Color) -> void:
	draw_string(font, Vector2(x, y + 8), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
	var tx := x + 38.0
	_draw_resbar_track(tx, y + 1, 120, 8, pct, col)
	draw_string(font, Vector2(tx + 124, y + 8),
		"%d%%" % int(round(pct * 100.0)),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)


# Order rosette geometry (§16)
const ROSETTE_R_OUT := 92.0
const ROSETTE_R_IN  := 32.0
const ROSETTE_SLICES := 6
const ROSETTE_LABELS := ["ESCORT", "ATTACK", "STRIKE",
	"PATROL", "RECALL", "RECON"]


func _rosette_slice_angle(i: int) -> float:
	# Slice 0 sits at top (-π/2). Increases CW.
	return -PI * 0.5 + (float(i) / float(ROSETTE_SLICES)) * TAU


func _rosette_slice_at(screen_pos: Vector2) -> int:
	var d: Vector2 = screen_pos - _rosette_center
	var dist: float = d.length()
	if dist < ROSETTE_R_IN or dist > ROSETTE_R_OUT + 22.0:
		return -1
	var ang: float = atan2(d.y, d.x)
	# Snap angle into [-π/2, 3π/2] so slice 0 (top) is the first range
	var rel: float = fposmod(ang - (-PI * 0.5 - PI / float(ROSETTE_SLICES)), TAU)
	return int(rel / (TAU / float(ROSETTE_SLICES))) % ROSETTE_SLICES


func _draw_rosette(font: Font, wing: TUnit) -> void:
	var c := _rosette_center
	# Backdrop dim ring + crosshairs (mirrors §16 grid)
	draw_arc(c, ROSETTE_R_OUT + 18.0, 0.0, TAU, 64,
		Color(0.14, 0.26, 0.20, 0.55), 0.6)
	draw_line(c + Vector2(-ROSETTE_R_OUT - 28.0, 0),
		c + Vector2(ROSETTE_R_OUT + 28.0, 0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)
	draw_line(c + Vector2(0, -ROSETTE_R_OUT - 28.0),
		c + Vector2(0,  ROSETTE_R_OUT + 28.0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)

	var step: float = TAU / float(ROSETTE_SLICES)

	# Slice donut wedges
	for i in ROSETTE_SLICES:
		var a0: float = _rosette_slice_angle(i) - step * 0.5
		var a1: float = _rosette_slice_angle(i) + step * 0.5
		var pts := PackedVector2Array()
		# Outer arc forward
		var n_arc := 10
		for k in range(n_arc + 1):
			var t: float = float(k) / float(n_arc)
			var ang: float = lerp(a0, a1, t)
			pts.append(c + Vector2(cos(ang), sin(ang)) * ROSETTE_R_OUT)
		# Inner arc back
		for k in range(n_arc + 1):
			var t: float = float(k) / float(n_arc)
			var ang: float = lerp(a1, a0, t)
			pts.append(c + Vector2(cos(ang), sin(ang)) * ROSETTE_R_IN)
		var hi: bool = (i == _rosette_hover)
		var fill: Color = Color(0.10, 0.38, 0.22, 0.65) if hi \
			else Color(0.06, 0.22, 0.12, 0.55)
		draw_colored_polygon(pts, fill)
		pts.append(pts[0])
		draw_polyline(pts, C_ACCENT, 1.0)

		# Glyph at radial midpoint
		var mid_a: float = _rosette_slice_angle(i)
		var mid_r: float = (ROSETTE_R_OUT + ROSETTE_R_IN) * 0.5
		var gp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * mid_r
		_rosette_glyph(gp, i)

		# Outer label
		var lp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (ROSETTE_R_OUT + 14.0)
		var lab: String = ROSETTE_LABELS[i]
		var l_size := font.get_string_size(lab,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
		var l_col: Color = Color(0.28, 1.0, 0.55) if hi else C_FRIENDLY
		draw_string(font, lp - Vector2(l_size.x * 0.5, -3.5),
			lab, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, l_col)

		# Inner key digit
		var kp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (ROSETTE_R_IN + 12.0)
		draw_string(font, kp + Vector2(-3, 4),
			"%d" % (i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# Center hub: bay tag + class
	draw_circle(c, ROSETTE_R_IN, Color(0.04, 0.06, 0.10, 0.95))
	draw_arc(c, ROSETTE_R_IN, 0.0, TAU, 48, C_ACCENT, 1.4)
	var bay_lbl := "B%d" % (wing.wing_idx + 1)
	var bay_size := font.get_string_size(bay_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, c + Vector2(-bay_size.x * 0.5, -2),
		bay_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)
	var cls_lbl := wing.unit_type.to_upper()
	var cls_size := font.get_string_size(cls_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	draw_string(font, c + Vector2(-cls_size.x * 0.5, 12),
		cls_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_FRIENDLY)


func _rosette_glyph(p: Vector2, slice_idx: int) -> void:
	# Compact silhouettes per §16 — drawn relative to point p.
	match slice_idx:
		0:   # ESCORT — shield
			var pts := PackedVector2Array([
				p + Vector2( 0, -7),
				p + Vector2( 6, -3),
				p + Vector2( 6,  4),
				p + Vector2( 0,  8),
				p + Vector2(-6,  4),
				p + Vector2(-6, -3),
			])
			pts.append(pts[0])
			draw_polyline(pts, C_ACCENT, 1.2)
		1:   # ATTACK — solid triangle
			var pts := PackedVector2Array([
				p + Vector2( 0, -7),
				p + Vector2( 6,  5),
				p + Vector2(-6,  5),
			])
			draw_colored_polygon(pts, C_ACCENT)
		2:   # STRIKE — circle + crosshair line
			draw_arc(p, 6.0, 0.0, TAU, 24, C_ACCENT, 1.2)
			draw_line(p + Vector2(0, -9), p + Vector2(0, 6), C_ACCENT, 1.2)
		3:   # PATROL — dashed circle + center dot
			var seg := 12
			for k in seg:
				if k % 2 == 0:
					var a0: float = float(k) / float(seg) * TAU
					var a1: float = float(k + 1) / float(seg) * TAU
					draw_line(
						p + Vector2(cos(a0), sin(a0)) * 6.0,
						p + Vector2(cos(a1), sin(a1)) * 6.0,
						C_ACCENT, 1.0)
			draw_circle(p, 1.4, C_ACCENT)
		4:   # RECALL — chevron + downstroke
			draw_line(p + Vector2(-6, -4), p + Vector2(0, 2), C_ACCENT, 1.4)
			draw_line(p + Vector2(0, 2), p + Vector2(6, -4), C_ACCENT, 1.4)
			draw_line(p + Vector2(0, 2), p + Vector2(0, 9), C_ACCENT, 1.4)
		5:   # RECON — cross + center dot
			draw_line(p + Vector2(0, -7), p + Vector2(0, 7), C_ACCENT, 1.2)
			draw_line(p + Vector2(-7, 0), p + Vector2(7, 0), C_ACCENT, 1.2)
			draw_circle(p, 1.4, C_ACCENT)


func _draw_engagement_readouts(font: Font) -> void:
	# §11: bottom-left "SECTOR ID · NAME" / bottom-right "T+MM:SS · TICK NNNN".
	# Sits in the 12-px gap directly above the wing-order panel (y=648).
	const Y := 638.0
	# Sector readout (bottom-left)
	if _mission != null:
		var sector: SectorData = WarStateManager.sectors[_mission.target_sector_idx]
		var sector_label: String = "SECTOR %d-%s · %s" % [
			_mission.target_sector_idx,
			char(int("A".unicode_at(0)) + (_mission.target_sector_idx % 7)),
			sector.sector_name.to_upper(),
		]
		draw_string(font, Vector2(20, Y), sector_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	# Mission timer (bottom-right)
	var mm: int = int(_mission_time / 60.0)
	var ss: int = int(_mission_time) % 60
	var tick: int = WarStateManager.war_tick_count
	var timer_label := "T+%02d:%02d · TICK %d" % [mm, ss, tick]
	var t_size := font.get_string_size(timer_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
	draw_string(font, Vector2(1280.0 - 20.0 - t_size.x, Y), timer_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)


func _draw_minimap(font: Font) -> void:
	draw_rect(Rect2(MM_X - 1, MM_Y - 1, MM_W + 2, MM_H + 2), C_HUD_BDR)
	draw_rect(Rect2(MM_X, MM_Y, MM_W, MM_H), C_HUD_BG)

	# Hazards beneath units
	for h in _hazards:
		var hc: Vector2 = h["center"]
		var hr: float   = h["radius"]
		var mx := MM_X + (hc.x / WORLD_W) * MM_W
		var my := MM_Y + (hc.y / WORLD_H) * MM_H
		var mr := (hr / WORLD_W) * MM_W
		if String(h["kind"]) == "nebula":
			draw_circle(Vector2(mx, my), mr, Color(0.45, 0.78, 0.92, 0.18))
		else:
			draw_circle(Vector2(mx, my), mr, Color(0.70, 0.58, 0.38, 0.30))
			draw_arc(Vector2(mx, my), mr, 0.0, TAU, 16,
				Color(0.70, 0.58, 0.38, 0.65), 0.6)

	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked:
			continue
		if unit.team == 1 and not _visible_enemy_ids.has(unit.id):
			continue
		var mx := MM_X + (unit.position.x / WORLD_W) * MM_W
		var my := MM_Y + (unit.position.y / WORLD_H) * MM_H
		var col := C_FRIENDLY if unit.team == 0 else C_ENEMY
		if unit.is_primary_target:
			col = C_PRIMARY
		var r := 3.0 if unit.is_carrier else (2.5 if not unit.is_wing else 1.8)
		draw_circle(Vector2(mx, my), r, col)

	# Viewport rect on minimap
	var vt := s2w(Vector2(0, 28))
	var vb := s2w(Vector2(1280, 648))
	var vx  := MM_X + (vt.x / WORLD_W) * MM_W
	var vy  := MM_Y + (vt.y / WORLD_H) * MM_H
	var vw  := ((vb.x - vt.x) / WORLD_W) * MM_W
	var vh  := ((vb.y - vt.y) / WORLD_H) * MM_H
	draw_rect(Rect2(vx, vy, vw, vh), Color(1, 1, 1, 0.18), false, 0.8)

	draw_string(font, Vector2(MM_X + 2, MM_Y - 3), "MAP",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)


# ---------------------------------------------------------------------------
# Queries
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Resupply
# ---------------------------------------------------------------------------

func _can_call_resupply() -> bool:
	if _resupply_called:
		return false
	if _mission == null:
		return false
	var target: SectorData = WarStateManager.sectors[_mission.target_sector_idx]
	return target.has_friendly_adjacent(WarStateManager.sectors)


func _call_resupply() -> void:
	_resupply_called = true
	var spawn_pos := Vector2(40.0, randf_range(WORLD_H * 0.25, WORLD_H * 0.75))

	# Spawn transport unit
	var t := TUnit.new()
	t.id = _next_id; _next_id += 1
	t.team = 0
	t.unit_type = "transport"
	t.position = spawn_pos
	t.facing = 0.0
	t.hull = 1.0
	t.speed = 110.0
	t.accel = 80.0
	t.turn_rate = 1.0
	t.attack_power = 0.0
	t.defense = 0.20
	t.attack_range = 0.0
	t.detect_range = 0.0
	_units[t.id] = t
	_transport_id = t.id
	_jump_in(spawn_pos)
	print("[Tactical] Resupply transport inbound.")

	_maybe_spawn_interceptor(spawn_pos)


func _maybe_spawn_interceptor(spawn_pos: Vector2) -> void:
	if _mission == null:
		return
	var target: SectorData = WarStateManager.sectors[_mission.target_sector_idx]
	if target.control != SectorData.SectorControl.CONTESTED:
		return
	if randf() > 0.55:
		return

	var itype := "frigate" if randf() < 0.6 else "destroyer"
	var offset := Vector2(randf_range(-80, 80), randf_range(-80, 80))
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var interceptor := _new_enemy(itype, spawn_pos + offset, rng)
	interceptor.ai_state = "pursue"
	interceptor.target_id = _transport_id
	_jump_in(spawn_pos + offset)
	print("[Tactical] Interceptor launched: %s" % itype)


func _do_resupply() -> void:
	_resupply_done = true
	GameManager.resupply(
		1.0 - GameManager.fuel,
		1.0 - GameManager.rockets,
		1.0 - GameManager.torpedoes,
		1.0 - GameManager.munitions
	)
	if _transport_id in _units:
		_units.erase(_transport_id)
	_transport_id = -1
	_resupply_msg     = "RESUPPLY COMPLETE"
	_resupply_msg_ttl = 3.0
	print("[Tactical] Resupply complete — all resources restored.")


# ---------------------------------------------------------------------------

func _assign_order(unit: TUnit, order: int) -> void:
	SoundManager.wing_order()
	unit.waypoints.clear()
	unit.order = order
	match order:
		WingOrder.STRIKE:
			unit.strike_target_id = _primary_id
		WingOrder.PATROL:
			unit.patrol_center = unit.position
			unit.patrol_angle  = randf() * TAU
		WingOrder.RTB:
			unit.strike_target_id = -1
		WingOrder.SCOUT:
			unit.patrol_center = unit.position
			unit.patrol_angle  = randf() * TAU


func _consume_carrier_ammo_on_dock(wing: TUnit) -> void:
	if wing.max_missiles == 0 and wing.max_ammo == 0 and wing.max_torpedoes == 0:
		return   # capital ship or shuttle — no carrier stores consumed
	var m_frac := float(wing.max_missiles  - wing.missiles)  / float(maxi(wing.max_missiles,  1))
	var a_frac := float(wing.max_ammo      - wing.ammo)      / float(maxi(wing.max_ammo,      1))
	var t_frac := float(wing.max_torpedoes - wing.torpedoes) / float(maxi(wing.max_torpedoes, 1))
	GameManager.consume_resources(
		FUEL_COST_RTB,
		m_frac * RELOAD_ROCKETS,
		t_frac * RELOAD_TORPS,
		a_frac * RELOAD_MUNITIONS
	)


func _nearest_enemy_to_carrier(carrier: TUnit, max_range: float) -> TUnit:
	var best: TUnit = null
	var best_d := max_range
	for u in _units.values():
		if u.team != 1 or u.hull <= 0.0 or not _visible_enemy_ids.has(u.id):
			continue
		var d := carrier.position.distance_to(u.position)
		if d < best_d:
			best_d = d
			best = u
	return best


func _nearest_visible_enemy(from: Vector2, prefer_types: Array) -> TUnit:
	var best: TUnit = null
	var best_d := INF
	for u in _units.values():
		if u.team != 1 or u.hull <= 0.0 or not _visible_enemy_ids.has(u.id):
			continue
		if prefer_types.size() > 0 and not prefer_types.has(u.unit_type):
			continue
		var d := from.distance_to(u.position)
		if d < best_d:
			best_d = d
			best = u
	return best


func _nearest_last_known_pos(from: Vector2, prefer_types: Array) -> Vector2:
	var best_pos := Vector2.ZERO
	var best_d   := INF
	for id: int in _last_known:
		if id in _units and (_units[id] as TUnit).hull <= 0.0:
			continue
		var lk: Dictionary = _last_known[id]
		if prefer_types.size() > 0 and not prefer_types.has(lk["type"] as String):
			continue
		var d := from.distance_to(lk["pos"] as Vector2)
		if d < best_d:
			best_d = d
			best_pos = lk["pos"] as Vector2
	return best_pos


func _find_targets_in_range(attacker: TUnit) -> Array:
	var result: Array = []
	for u in _units.values():
		if u.team == attacker.team or u.hull <= 0.0 or u.docked:
			continue
		if attacker.position.distance_to(u.position) <= attacker.attack_range:
			result.append(u)
	return result


func _nearest_enemy_in_range(from: Vector2, max_dist: float, prefer_types: Array) -> TUnit:
	var best: TUnit = null
	var best_d := max_dist + 1.0
	for u in _units.values():
		if u.team != 1 or u.hull <= 0.0:
			continue
		var d := from.distance_to(u.position)
		if d > max_dist:
			continue
		if prefer_types.size() > 0 and not prefer_types.has(u.unit_type):
			continue
		if d < best_d:
			best_d = d
			best = u
	return best


func _nearest_enemy_to_pos(from: Vector2, max_dist: float) -> TUnit:
	# Mirror of _nearest_friendly_in_range for team-0 NPC capitals — finds the
	# closest live team-1 unit within range. Ignores fog (NPC capitals don't
	# share the player's sensor restrictions).
	var best: TUnit = null
	var best_d := max_dist + 1.0
	for u: TUnit in _units.values():
		if u.team != 1 or u.hull <= 0.0 or u.docked:
			continue
		var d := from.distance_to(u.position)
		if d < best_d:
			best_d = d
			best = u
	return best


func _nearest_friendly_in_range(from: Vector2, max_dist: float) -> TUnit:
	var best: TUnit = null
	var best_d := max_dist + 1.0
	for u in _units.values():
		if u.team != 0 or u.hull <= 0.0 or u.docked:
			continue
		var d := from.distance_to(u.position)
		if d < best_d:
			best_d = d
			best = u
	return best


func _unit_at(world_pos: Vector2, team: int) -> TUnit:
	var hit_r := 24.0 / cam_zoom
	for u in _units.values():
		if u.team != team or u.hull <= 0.0 or u.docked:
			continue
		if u.position.distance_to(world_pos) <= hit_r:
			return u
	return null


# ---------------------------------------------------------------------------
# Utilities
# ---------------------------------------------------------------------------

func w2s(world_pos: Vector2) -> Vector2:
	return (world_pos - cam_pos) * cam_zoom + Vector2(HALF_W, HALF_H)


func s2w(screen_pos: Vector2) -> Vector2:
	return (screen_pos - Vector2(HALF_W, HALF_H)) / cam_zoom + cam_pos


func _on_screen(sp: Vector2, margin: float) -> bool:
	return sp.x > -margin and sp.x < 1280.0 + margin \
		and sp.y > -margin and sp.y < 720.0 + margin


func _unit_at_any_team(world_pos: Vector2) -> TUnit:
	var hit_r: float = 24.0 / cam_zoom
	var best: TUnit = null
	var best_d: float = hit_r + 1.0
	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked:
			continue
		if unit.team == 1 and not _visible_enemy_ids.has(unit.id):
			continue
		var d: float = world_pos.distance_to(unit.position)
		if d < best_d:
			best_d = d
			best   = unit
	return best


func _pan_dir() -> Vector2:
	var d := Vector2.ZERO
	if _held_keys.get(KEY_W, false) or _held_keys.get(KEY_UP, false):    d.y -= 1.0
	if _held_keys.get(KEY_S, false) or _held_keys.get(KEY_DOWN, false):  d.y += 1.0
	if _held_keys.get(KEY_A, false) or _held_keys.get(KEY_LEFT, false):  d.x -= 1.0
	if _held_keys.get(KEY_D, false) or _held_keys.get(KEY_RIGHT, false): d.x += 1.0
	return d.normalized()


func _pct_col(pct: float) -> Color:
	if pct > 0.6: return C_ACCENT
	if pct > 0.3: return C_WARN
	return C_DANGER


# ---------------------------------------------------------------------------
# Mission spawn helpers
# ---------------------------------------------------------------------------

func _setup_jump_points() -> void:
	# 2–3 jump points on the right (enemy) edge
	var count := randi_range(2, 3)
	for i in count:
		var y := WORLD_H * (float(i + 1) / float(count + 1))
		_jump_points.append(Vector2(WORLD_W - 80.0, y))


# ---------------------------------------------------------------------------
# Hazards (nebulas + asteroid fields)
# ---------------------------------------------------------------------------

func _spawn_hazards() -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	# Carrier corridor (left ~1200 px) is hazard-free so the carrier never
	# spawns inside one. Right edge is also clear so jump-points read clean.
	var x_min := 1300.0
	var x_max := WORLD_W - 400.0
	var y_min := 400.0
	var y_max := WORLD_H - 400.0

	var nebula_count := rng.randi_range(2, 4)
	for _i in nebula_count:
		var center := Vector2(rng.randf_range(x_min, x_max), rng.randf_range(y_min, y_max))
		if not _hazard_spot_clear(center, 700.0):
			continue
		var radius := rng.randf_range(420.0, 720.0)
		var blobs: Array = []
		var blob_n := rng.randi_range(5, 9)
		for _b in blob_n:
			var off := Vector2(cos(rng.randf() * TAU), sin(rng.randf() * TAU)) \
				* rng.randf_range(0.0, radius * 0.55)
			var r := rng.randf_range(radius * 0.45, radius * 0.85)
			blobs.append({"off": off, "r": r})
		_hazards.append({
			"kind": "nebula",
			"center": center,
			"radius": radius,
			"blobs": blobs,
		})

	var field_count := rng.randi_range(1, 3)
	for _i in field_count:
		var center := Vector2(rng.randf_range(x_min, x_max), rng.randf_range(y_min, y_max))
		if not _hazard_spot_clear(center, 600.0):
			continue
		var radius := rng.randf_range(260.0, 460.0)
		var rocks: Array = []
		var rock_n := int(radius * 0.18)
		for _r in rock_n:
			# Bias toward edges for visual density
			var ang := rng.randf() * TAU
			var dist := sqrt(rng.randf()) * radius
			rocks.append({
				"off": Vector2(cos(ang), sin(ang)) * dist,
				"r":   rng.randf_range(1.4, 3.6),
			})
		_hazards.append({
			"kind": "asteroid",
			"center": center,
			"radius": radius,
			"rocks": rocks,
		})


func _hazard_spot_clear(center: Vector2, min_sep: float) -> bool:
	for h in _hazards:
		var hc: Vector2 = h["center"]
		var hr: float   = h["radius"]
		if center.distance_to(hc) < min_sep + hr:
			return false
	return true


func _in_nebula(pos: Vector2) -> bool:
	for h in _hazards:
		if String(h["kind"]) != "nebula":
			continue
		var c: Vector2 = h["center"]
		# Outer sphere check first; then per-blob for the irregular silhouette.
		if pos.distance_squared_to(c) > pow(float(h["radius"]) * 1.05, 2.0):
			continue
		for b in h["blobs"]:
			if pos.distance_squared_to(c + (b["off"] as Vector2)) < pow(float(b["r"]), 2.0):
				return true
	return false


func _is_capital(u: TUnit) -> bool:
	if u.is_carrier:
		return true
	if u.team == 1 and (u.unit_type == "carrier" or u.unit_type == "cruiser"
			or u.unit_type == "destroyer" or u.unit_type == "frigate"):
		return true
	if u.is_npc_capital:
		return true
	if u.is_wing and (u.unit_type == "FRIGATE" or u.unit_type == "DESTROYER"
			or u.unit_type == "CRUISER"):
		return true
	return false


func _spawn_intercept(fleet: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var cx := WORLD_W * 0.65
	var cy := WORLD_H * 0.5
	var frigates   := maxi(fleet.get("frigates", 0), 2)
	var destroyers: int = fleet.get("destroyers", 0)
	for i in frigates:
		var spread := (float(i) - float(frigates - 1) * 0.5) * 180.0
		var pos := Vector2(cx + rng.randf_range(-300, 300), cy + spread + rng.randf_range(-40, 40))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		var u := _new_enemy("frigate", pos, rng)
		if _primary_id == -1:
			u.is_primary_target = true
			_primary_id = u.id
	for i in destroyers:
		var spread := (float(i) - float(destroyers - 1) * 0.5) * 200.0
		var pos := Vector2(cx + rng.randf_range(-200, 200), cy + spread + rng.randf_range(-40, 40))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		_new_enemy("destroyer", pos, rng)
	if _primary_id == -1:
		var u := _new_enemy("frigate", Vector2(cx, cy), rng)
		u.is_primary_target = true
		_primary_id = u.id


func _spawn_sweep(fleet: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var cx := WORLD_W * 0.65
	var cy := WORLD_H * 0.5
	var destroyers: int = maxi(int(fleet.get("destroyers", 0)), 2)
	var frigates: int = int(fleet.get("frigates", 0))
	for i in destroyers:
		var spread := (float(i) - float(destroyers - 1) * 0.5) * 200.0
		var pos := Vector2(cx + rng.randf_range(-250, 250), cy + spread + rng.randf_range(-30, 30))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		var u := _new_enemy("destroyer", pos, rng)
		if _primary_id == -1:
			u.is_primary_target = true
			_primary_id = u.id
	for i in frigates:
		var spread := (float(i) - float(frigates - 1) * 0.5) * 160.0
		var pos := Vector2(cx + rng.randf_range(-200, 200), cy + spread + rng.randf_range(-30, 30))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		_new_enemy("frigate", pos, rng)
	if _primary_id == -1:
		var u := _new_enemy("destroyer", Vector2(cx, cy), rng)
		u.is_primary_target = true
		_primary_id = u.id


func _spawn_defend() -> void:
	# Stationary space station at sector centre
	var st := TUnit.new()
	st.id = _next_id; _next_id += 1
	st.team = 0
	st.unit_type = "station"
	st.is_station = true
	st.position = Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
	st.hull = 1.0
	st.initial_hull = 1.0
	st.speed = 0.0
	st.accel = 0.0
	st.turn_rate = 0.0
	st.attack_power = 0.55
	st.defense = 0.60
	st.attack_range = 180.0
	st.detect_range = 0.0
	_populate_weapons(st)
	_units[st.id] = st
	_station_id = st.id
	# Wave definitions — three escalating waves
	_wave_data = [
		{"frigates": 2, "destroyers": 1},
		{"frigates": 3, "destroyers": 2},
		{"frigates": 2, "destroyers": 2, "cruisers": 1},
	]
	_wave_num = 0
	_wave_timer = 6.0   # First wave after 6 s


func _spawn_recon(fleet: Dictionary) -> void:
	_scan_center = Vector2(WORLD_W * 0.60, WORLD_H * 0.5)
	_scan_radius  = 200.0
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var cx := _scan_center.x
	var cy := _scan_center.y
	# Stealth frigates patrolling the scan zone
	var frigates: int = maxi(int(fleet.get("frigates", 0)), 1)
	for i in frigates:
		var spread := (float(i) - float(frigates - 1) * 0.5) * 200.0
		var pos := Vector2(cx + rng.randf_range(-350, 350), cy + spread + rng.randf_range(-60, 60))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		var u := _new_enemy("frigate", pos, rng)
		u.is_stealth = true
	for i in fleet.get("destroyers", 0):
		var pos := Vector2(cx + rng.randf_range(-200, 200), cy + rng.randf_range(-200, 200))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		_new_enemy("destroyer", pos, rng)


func _spawn_battle() -> void:
	# Fleet-on-fleet engagement. Enemies anchor on the right side (their usual
	# spawn corridor); friendly NPC capitals from the sector's friendly_fleet
	# stage in a forward line ahead of the carrier. The carrier and player
	# wings fly in from the left as normal.
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(_mission.target_sector_idx if _mission else 7))

	# Enemy side — same layout as _spawn_enemy_fleet, primary = first capital.
	var efleet := _mission.enemy_fleet_snapshot if _mission \
		else {"cruisers": 1, "destroyers": 2, "frigates": 2}
	var ex := WORLD_W - 600.0
	var ey := WORLD_H * 0.5
	var primary_set := false
	for entry in [
		["carriers",   ex + 150.0, ey, 120.0],
		["cruisers",   ex,         ey, 180.0],
		["destroyers", ex - 300.0, ey, 280.0],
		["frigates",   ex - 550.0, ey, 400.0],
	]:
		var count: int = efleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * 200.0 + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
			var u := _new_enemy(entry[0].rstrip("s"), pos, rng)
			u.ai_state = "pursue"   # already actively engaged
			if not primary_set:
				u.is_primary_target = true
				_primary_id = u.id
				primary_set = true
	if not primary_set:
		var u := _new_enemy("cruiser", Vector2(ex, ey), rng)
		u.is_primary_target = true
		_primary_id = u.id

	# Friendly NPC line — staged ahead of carrier corridor (x ~1700 onwards).
	var ffleet: Dictionary = _mission.friendly_fleet_snapshot if _mission else {}
	var fx := 1900.0
	var fy := WORLD_H * 0.5
	for entry in [
		["carriers",   fx - 150.0, fy, 120.0],
		["cruisers",   fx,         fy, 180.0],
		["destroyers", fx + 250.0, fy, 240.0],
		["frigates",   fx + 500.0, fy, 320.0],
	]:
		var count: int = ffleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * 200.0 + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
			_new_npc_friendly(entry[0].rstrip("s"), pos, rng)


func _new_npc_friendly(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TUnit:
	# Mirrors _new_enemy but team 0 with is_npc_capital = true. Same stat table
	# (ENEMY_STATS) — capital ships of either side share the same tuning.
	var stats: Array = ENEMY_STATS.get(type, ENEMY_STATS["frigate"])
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	u.team = 0
	u.unit_type = type
	u.is_npc_capital = true
	u.position = pos
	u.facing = 0.0   # face the enemy line
	u.hull = 1.0
	u.initial_hull = 1.0
	u.speed = stats[0]
	u.attack_power = stats[1]
	u.defense = stats[2]
	u.attack_range = stats[3]
	u.detect_range = stats[4]
	u.patrol_center = pos
	u.patrol_radius = stats[5]
	u.accel = stats[6]
	u.turn_rate = stats[7]
	u.patrol_angle = rng.randf() * TAU
	u.ai_state = "pursue"   # active battle — already looking for targets
	_populate_weapons(u)
	_units[u.id] = u
	return u


func _spawn_escort(is_resupply: bool) -> void:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var start_pos := Vector2(620.0, WORLD_H * 0.5 + rng.randf_range(-100, 100))
	var dest_pos  := Vector2(WORLD_W - 120.0, WORLD_H * 0.5 + rng.randf_range(-80, 80))
	_escort_dest = dest_pos

	var et := TUnit.new()
	et.id = _next_id; _next_id += 1
	et.team = 0
	et.unit_type = "transport"
	et.is_escort_target = true
	et.position = start_pos
	et.destination = dest_pos
	et.hull = 1.0
	et.initial_hull = 1.0
	et.speed = 95.0 if is_resupply else 110.0
	et.accel = 60.0
	et.turn_rate = 0.8
	et.attack_power = 0.0
	et.defense = 0.15
	et.attack_range = 0.0
	et.detect_range = 0.0
	_units[et.id] = et
	_escort_id = et.id

	# Blocking enemies along the route
	var blocks := 2 if is_resupply else 1
	for i in blocks + 1:
		var t := float(i + 1) / float(blocks + 2)
		var ex: float = lerp(start_pos.x, dest_pos.x, t)
		var pos := Vector2(ex, WORLD_H * 0.5 + rng.randf_range(-220, 220))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		_new_enemy("destroyer" if i == 0 else "frigate", pos, rng)
	# Intercept frigates near destination
	for _i in randi_range(2, 3):
		var pos := Vector2(
			dest_pos.x + rng.randf_range(-400, -80),
			dest_pos.y + rng.randf_range(-300, 300)
		)
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		_new_enemy("frigate", pos, rng)


# ---------------------------------------------------------------------------
# Wave / encounter helpers
# ---------------------------------------------------------------------------

func _spawn_next_wave() -> void:
	if _wave_num >= _wave_data.size():
		_all_waves_spawned = true
		return
	var wave: Dictionary = _wave_data[_wave_num]
	_wave_num += 1
	_notif("WAVE %d INCOMING" % _wave_num, 4.0)

	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var origin: Vector2
	if _jump_points.size() > 0:
		origin = _jump_points[randi() % _jump_points.size()]
	else:
		origin = Vector2(WORLD_W - 80.0, randf_range(WORLD_H * 0.2, WORLD_H * 0.8))

	for entry in [["cruisers", "cruiser"], ["destroyers", "destroyer"], ["frigates", "frigate"]]:
		var count: int = wave.get(entry[0], 0)
		for i in count:
			var spread := (float(i) - float(count - 1) * 0.5) * 150.0
			var pos := (origin + Vector2(rng.randf_range(-60, 60), spread)).clamp(
				Vector2(80, 80), Vector2(WORLD_W - 80, WORLD_H - 80))
			var u := _new_enemy(entry[1], pos, rng)
			_jump_in(pos)
			if _station_id in _units:
				u.ai_state = "pursue"
				u.target_id = _station_id

	if _wave_num >= _wave_data.size():
		_all_waves_spawned = true


func _maybe_stealth_encounter() -> void:
	if _jump_points.is_empty():
		return
	var jp: Vector2 = _jump_points[randi() % _jump_points.size()]
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	_notif("UNIDENTIFIED CONTACT", 3.0)
	for _i in randi_range(1, 2):
		var offset := Vector2(rng.randf_range(-50, 50), rng.randf_range(-50, 50))
		var u := _new_enemy("frigate", jp + offset, rng)
		u.is_stealth = true
		_jump_in(jp + offset)


# ---------------------------------------------------------------------------
# Mission query helpers
# ---------------------------------------------------------------------------

func _all_enemies_dead() -> bool:
	for u in _units.values():
		if u.team == 1 and u.hull > 0.0:
			return false
	return true


func _all_type_dead(type: String) -> bool:
	for u in _units.values():
		if u.team == 1 and u.unit_type == type and u.hull > 0.0:
			return false
	return true


func _notif(msg: String, ttl: float) -> void:
	_notif_msg = msg
	_notif_ttl = ttl
	if msg.begins_with("WAVE") or msg.begins_with("UNIDENTIFIED"):
		SoundManager.wave_alarm()
	elif msg.begins_with("SCAN COMPLETE"):
		SoundManager.scan_complete()


# ---------------------------------------------------------------------------
# Station blip
# ---------------------------------------------------------------------------

func _blip_station(sp: Vector2, col: Color) -> void:
	# Outer hexagonal ring
	draw_arc(sp, 16.0, 0.0, TAU, 6, col, 1.8)
	# Inner ring
	draw_arc(sp, 8.0, 0.0, TAU, 6, col.darkened(0.3), 1.2)
	# Crosshairs
	draw_line(sp + Vector2(-12, 0), sp + Vector2(12, 0), col, 1.0)
	draw_line(sp + Vector2(0, -12), sp + Vector2(0, 12), col, 1.0)
	# Label
	draw_string(ThemeDB.fallback_font, sp + Vector2(18, 4),
		"STN", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, col)


# ---------------------------------------------------------------------------
# Scan zone overlay
# ---------------------------------------------------------------------------

func _draw_scan_zone() -> void:
	var ssp := w2s(_scan_center)
	var sr  := _scan_radius * cam_zoom
	# Ambient ring
	draw_arc(ssp, sr, 0.0, TAU, 48,
		Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.12), 1.0)
	# Progress arc
	if _scan_progress > 0.0:
		var pct := _scan_progress / SCAN_DURATION
		draw_arc(ssp, sr, -PI * 0.5, -PI * 0.5 + pct * TAU, 48,
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.55 + abs(sin(_pulse)) * 0.2), 2.0)
	# Center dot
	draw_arc(ssp, 5.0, 0.0, TAU, 12, C_ACCENT, 1.5)
	# Label
	if _on_screen(ssp, sr + 20.0):
		draw_string(ThemeDB.fallback_font, ssp + Vector2(sr + 4, 4),
			"SCAN ZONE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
