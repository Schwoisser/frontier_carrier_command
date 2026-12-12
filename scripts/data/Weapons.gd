extends RefCounted

# =============================================================================
#  Weapons — single source of truth for all weapon, ordnance, mod, and perk
#  data. Imported by TacticalView (combat) and LoadoutScreen (armory UI).
#
#  Adding a new airframe? Touch points:
#    1. WEAPONS_TABLE   — hardpoints (kind / arc / range / cd / damage)
#    2. WING_SLOT_CLASS — parallel slot-class array for the armory UI
#    3. WING_SLOT_LABEL — parallel display label per slot (same length!)
#    4. WING_ORDNANCE   — magazine sizes [missiles, ammo, torpedoes]
#    5. WEAPON_VARIANTS — variants for any new slot_class
#
#  Ordnance counters consumed by hardpoints: "ammo" | "missile" | "torpedo"
#  | "none" (capital — never depletes carrier stores).
# =============================================================================


# ── Firing arcs (radians, half-angle from arc_center) ────────────────────
# Forward cannons use a narrow 25° cone (12.5° half), missiles a slightly
# wider 35° cone, capital fore/aft turrets 60° (30° half), broadsides 90°.
const ARC_NARROW   := 0.21817   # 12.5° — forward cannon half
const ARC_MISSILE  := 0.30543   # 17.5° — missile launcher half
const ARC_QUARTER  := 0.52360   # 30°   — capital fore/aft half
const ARC_BROAD    := 0.78540   # 45°   — capital broadside half
const ARC_REAR     := 1.57080   # 90°   — wing rear turret half (180° total)
const ARC_OMNI     := 3.15      # ≥ π   — turret has no blind spot
const ARC_TORP_NARROW := 0.17453   # 10°   — small-craft torpedo bay narrow arc (~10° half-angle)


# ── Projectile motion ────────────────────────────────────────────────────
const MISSILE_SPEED  := 380.0
const MISSILE_TURN   := 3.0       # rad/s homing turn-rate cap
const MISSILE_TTL    := 5.4       # tripled to keep up with ×3 missile ranges
const MISSILE_HIT_R  := 14.0
const TORPEDO_SPEED  := 230.0
const TORPEDO_TTL    := 12.0      # 4× to cover new capital-torpedo 1280 range
const TORPEDO_HIT_R  := 16.0
# Slight homing on every torpedo. Loose enough that small craft can dodge and
# evasive frigates still slip wide shots, tight enough that the spawn-time lead
# solution sticks vs anything sluggish. Variants scale via `torpedo_turn_mul`:
# heavy = sluggish (anti-large), agile = chases small fast capitals.
const TORPEDO_TURN   := 0.7
const TRACER_LIFE    := 0.10


# ── Ordnance loads  [missiles, ammo, torpedoes]  — 0 = not carried ───────
const WING_ORDNANCE: Dictionary = {
	"SCOUT":         [8,  16,  0],
	"FIGHTER":       [6,  48,  0],
	"HEAVY_FIGHTER": [6,  80,  1],
	"BOMBER":        [0,  56, 8],
	"GUNSHIP":       [8,  64,  0],
	"SHUTTLE":       [0,   0,  0],
	"RECON":         [4,  24,  1],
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
#   hp_x, hp_y:   hardpoint anchor in hull-local units: x right (starboard)
#                 positive, y nose negative (default 0,0). The sim spawns tracers
#                 and projectiles there (TacticalView._hardpoint_world, world =
#                 hp * _SVG_S = hp * 0.5). See HULL_LENGTH below for the scale.
# ---------------------------------------------------------------------------

# Sim length of each hull in the same hull-local units as hp_x / hp_y, keyed by
# roster role (FactionHulls.role_of) or, for hulls no faction rosters, by unit
# type. Read it through FactionHulls.hull_length(unit_type).
#
# Hardpoints sit on the guns painted on each faction's sprite. They were copied
# by hand from assets/sprites/ships/<faction>/mounts.json (render data the sim
# never reads): a painted gun at normalized canvas coords (nx, ny) became
#   hp = n / ShipVisuals.SPRITE_FILL * HULL_LENGTH[role]       (SPRITE_FILL 0.88)
# So `hp / HULL_LENGTH` is the hardpoint's offset as a fraction of the hull's
# length, and a renderer places a muzzle flash at
#   (hp / HULL_LENGTH) * drawn hull length in px
# on the drawn sprite (ShipVisuals.length_px), whatever the class or zoom. Every
# carrier key (PLAYER_CARRIER, carrier, support_carrier) shares one length, as
# all of them draw the same faction carrier image.
const HULL_LENGTH: Dictionary = {
	"SCOUT": 26.0, "FIGHTER": 30.0, "HEAVY_FIGHTER": 36.0, "BOMBER": 38.0,
	"GUNSHIP": 38.0, "RECON": 34.0,
	"FRIGATE": 96.0, "DESTROYER": 128.0, "CRUISER": 168.0, "CARRIER": 200.0,
	# No faction sprite paints their guns; their hardpoints predate the sprites.
	"SHUTTLE": 26.0, "transport": 40.0, "station": 128.0,
}

const WEAPONS_TABLE: Dictionary = {
	# ── Player wings ───────────────────────────────────────────────────────
	# Scout — twin nose cannons (Wing Commander Arrow loadout) + 1 missile rack.
	# Sensor-focused: speed and detect_range are the real weapons; the guns
	# exist to fend off a fighter on the way home, the missiles for opportunity
	# strikes on capital pickets the Scout flushes out.
	"SCOUT": [
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 230.0, "cd_max": 0.40, "damage_mul": 0.45, "hp_x": -2.0, "hp_y": -3.0},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 230.0, "cd_max": 0.40, "damage_mul": 0.45, "hp_x":  2.0, "hp_y": -3.0},
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 660.0, "cd_max": 3.5,  "damage_mul": 1.0,  "hp_y": -3.0},
	],
	# Fighter — Hellcat / Wing Commander Hellcat lineage. Four-cannon fixed
	# forward battery (paired wing-root lights + paired inner mediums) plus
	# one belly missile rack. Lights cycle fast and burn through ammo, mediums
	# carry the damage; large 48-rd magazine lets it stay in a turning fight.
	"FIGHTER": [
		# Outer wing-root pair — light, high RPM
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 260.0, "cd_max": 0.35, "damage_mul": 0.45, "hp_x": -5.5, "hp_y": -4.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 260.0, "cd_max": 0.35, "damage_mul": 0.45, "hp_x": 5.5, "hp_y": -4.5},
		# Inner nose pair — medium, longer reach and higher per-shot damage
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -5.5, "hp_y": -4.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 5.5, "hp_y": -4.5},
		# Belly missile rack
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 690.0, "cd_max": 3.0,  "damage_mul": 1.0, "hp_x": 0.0, "hp_y": -4.5},
	],
	# Heavy Fighter — P-47 Thunderbolt / WC Thunderbolt VII. Massive forward
	# battery (4× wing-mounted M-cannon + 2× nose H-cannon), belly missile +
	# torpedo for opportunity strikes, twin rear L-cannons in a tail turret.
	# Pair with Dive Boost (B) for boom-and-zoom passes — committed strike
	# unit, not a turn fighter.
	"HEAVY_FIGHTER": [
		# 4× wing-mounted medium cannons — primary forward battery
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -12.5, "hp_y": 7.0},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 12.5, "hp_y": 7.0},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -7.5, "hp_y": -7.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 7.5, "hp_y": -7.5},
		# 2× nose heavy cannons — anti-capital bunker-busters
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 350.0, "cd_max": 0.70, "damage_mul": 0.85, "bias_capital": 1.4, "hp_x": -7.5, "hp_y": -7.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 350.0, "cd_max": 0.70, "damage_mul": 0.85, "bias_capital": 1.4, "hp_x": 7.5, "hp_y": -7.5},
		# Belly missile rack
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 720.0, "cd_max": 2.8,  "damage_mul": 1.0, "hp_x": 0.0, "hp_y": -7.5},
		# Single hardpoint torpedo — anti-capital opportunity strike
		{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0, "arc_half": ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0,  "damage_mul": 1.8, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -7.5},
		# Twin tail turret — paired light defensive cannons, 180° rear arc
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI,  "arc_half": ARC_REAR,    "range": 240.0, "cd_max": 0.7,  "damage_mul": 0.4, "hp_x": -12.5, "hp_y": 7.0},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI,  "arc_half": ARC_REAR,    "range": 240.0, "cd_max": 0.7,  "damage_mul": 0.4, "hp_x": 12.5, "hp_y": 7.0},
	],
	# Bomber — Broadsword (WC2) lineage. Slow, tough torpedo truck. Mass-driver
	# array for sustained forward fire, a triple torpedo bay for the signature
	# salvo, and a turret ring (rear + port + starboard) so flankers pay. No
	# missiles — the Broadsword is a pure cannon-and-torpedo platform; pair
	# Torpedo Salvo (T) with a committed run for cruiser/carrier killshots.
	"BOMBER": [
		# 4× wing-mounted medium cannons — sustained mass-driver array
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0,    "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -4.5, "hp_y": -16.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0,    "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 4.5, "hp_y": -16.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0,    "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": -4.5, "hp_y": -16.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0,    "arc_half": ARC_NARROW,  "range": 300.0, "cd_max": 0.55, "damage_mul": 0.65, "hp_x": 4.5, "hp_y": -16.5},
		# 3× torpedo bay — triple throw is the signature; Torpedo Salvo (T) fires all three
		{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0,    "arc_half": ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0,  "damage_mul": 1.8, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -16.5},
		{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0,    "arc_half": ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0,  "damage_mul": 1.8, "bias_capital": 1.6, "hp_x": -4.5, "hp_y": -16.5},
		{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0,    "arc_half": ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0,  "damage_mul": 1.8, "bias_capital": 1.6, "hp_x": 4.5, "hp_y": -16.5},
		# Rear turret — 180° aft coverage
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": PI,     "arc_half": ARC_REAR,    "range": 240.0, "cd_max": 0.7,  "damage_mul": 0.4, "hp_x":  0.0, "hp_y":  5.0},
		# Port + starboard side turrets — broadside flank cover
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": -PI/2,  "arc_half": ARC_BROAD,   "range": 240.0, "cd_max": 0.7,  "damage_mul": 0.4, "hp_x": -4.5, "hp_y": -16.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center":  PI/2,  "arc_half": ARC_BROAD,   "range": 240.0, "cd_max": 0.7,  "damage_mul": 0.4, "hp_x": 4.5, "hp_y": -16.5},
	],
	# Gunship — Flying Fortress lineage (B-17 / TBF Avenger turret philosophy,
	# WC Sabre's all-around coverage). Pure omni platform: 4× M-cannon corner
	# turrets + 2× omni missile racks. No fixed forward arc — Gunship doesn't
	# aim, it projects. Pair Flak Cloud (F) with the carrier's ESCORT lane to
	# pop a 360° defensive burst when a swarm closes.
	"GUNSHIP": [
		# 4 omni cannon turrets at corners — covers any direction
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 260.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x": 9.0, "hp_y": -10.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 260.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x": -9.0, "hp_y": -10.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 260.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x": 10.5, "hp_y": 1.5},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 260.0, "cd_max": 0.55, "damage_mul": 0.5, "hp_x": -10.5, "hp_y": 1.5},
		# 2× omni missile racks — defensive interception, picks any target in any quadrant
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 660.0, "cd_max": 3.2,  "damage_mul": 1.0, "hp_x": 10.5, "hp_y": 1.5},
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 660.0, "cd_max": 3.2,  "damage_mul": 1.0, "hp_x": -10.5, "hp_y": 1.5},
	],
	"SHUTTLE": [],
	# Stealth Fighter — Excalibur lineage (WC3 cloaked Confed flagship). Light
	# forward battery (twin nose L-cannon) + a missile rack for self-defense,
	# and a single torpedo for the cloaked strike. The 4s Cloak (C) lets it
	# close to torpedo range on stragglers, dump the bite, and break contact.
	"RECON": [
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 260.0, "cd_max": 0.45, "damage_mul": 0.50, "hp_x": -2.0, "hp_y": -3.0},
		{"kind": "cannon",  "ordnance": "ammo",    "arc_center": 0.0, "arc_half": ARC_NARROW,  "range": 260.0, "cd_max": 0.45, "damage_mul": 0.50, "hp_x":  2.0, "hp_y": -3.0},
		{"kind": "missile", "ordnance": "missile", "arc_center": 0.0, "arc_half": ARC_MISSILE, "range": 660.0, "cd_max": 3.5,  "damage_mul": 1.0,  "hp_y": -3.0},
		{"kind": "torpedo", "ordnance": "torpedo", "arc_center": 0.0, "arc_half": ARC_TORP_NARROW, "range": 780.0, "cd_max": 8.0,  "damage_mul": 1.8,  "bias_capital": 1.6, "hp_y": -4.0},
	],
	# ── Player capital wings ──────────────────────────────────────────────
	# Frigate — Fletcher-class / WC Venture-class lineage. Fast picket, anti-
	# fighter screen. Fore/aft cannons (ARC_QUARTER) + port AA sponson (ARC_BROAD)
	# + omni AA missile rack. Starboard remains a deliberate weak hole. Active:
	# Point-Defense Surge (G) — 5 s window, all CDs ×0.4, missile force-fires.
	"FRIGATE": [
		# Fore cannon — anti-fighter biased
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 620.0, "cd_max": 0.9,  "damage_mul": 0.55, "bias_fighter": 1.3, "hp_x": 4.5, "hp_y": 0.0},
		# Aft cannon — anti-fighter biased
		{"kind": "cannon",  "ordnance": "none", "arc_center": PI,     "arc_half": ARC_QUARTER, "range": 560.0, "cd_max": 1.0,  "damage_mul": 0.45, "bias_fighter": 1.3, "hp_x": 4.5, "hp_y": 0.0},
		# Port AA sponson — broad arc, anti-fighter
		{"kind": "cannon",  "ordnance": "none", "arc_center": -PI/2,  "arc_half": ARC_BROAD,   "range": 560.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": -4.5, "hp_y": 0.0},
		# Omni AA missile rack — flak salvo, screens any quadrant
		{"kind": "missile", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_OMNI,    "range": 660.0, "cd_max": 4.0,  "damage_mul": 1.0,  "bias_fighter": 1.5, "hp_x": 0.0, "hp_y": 0.0},
	],
	# Player Destroyer — Shimakaze / Kilrathi Ralari lineage. Long-range torpedo
	# platform: 2 medium cannons (fore/aft main battery), 2 light cannons (port/
	# stbd AA secondaries), and 4 long-range torpedo tubes forward. Active:
	# Long Lance Salvo (T) — force-fires every torpedo tube at primary target.
	"DESTROYER": [
		# Fore main battery — medium cannon
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 700.0, "cd_max": 0.85, "damage_mul": 0.55, "hp_x": -9.5, "hp_y": -42.0},
		# Aft main battery — medium cannon
		{"kind": "cannon",  "ordnance": "none", "arc_center": PI,     "arc_half": ARC_QUARTER, "range": 700.0, "cd_max": 1.0,  "damage_mul": 0.50, "hp_x": 9.5, "hp_y": 23.5},
		# Port AA secondary — light cannon, anti-fighter biased
		{"kind": "cannon",  "ordnance": "none", "arc_center": -PI/2,  "arc_half": ARC_BROAD,   "range": 580.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": -9.5, "hp_y": 23.5},
		# Stbd AA secondary — light cannon, anti-fighter biased
		{"kind": "cannon",  "ordnance": "none", "arc_center":  PI/2,  "arc_half": ARC_BROAD,   "range": 580.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": 9.5, "hp_y": -42.0},
		# Forward torpedo tube 1 — long range, capital biased
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": -9.5, "hp_y": -42.0},
		# Forward torpedo tube 2
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": 9.5, "hp_y": -42.0},
		# Forward torpedo tube 3
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": -9.5, "hp_y": -42.0},
		# Forward torpedo tube 4
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": 9.5, "hp_y": -42.0},
	],
	# Player Cruiser — Plunkett-class avenger / Iowa-class battleship lineage.
	# Heavy bombardment platform: 3 fore heavy cannons (main battery), 2 medium
	# broadside cannons, 2 omni capital missile racks. Active: Siege Mode (Y) —
	# 8 s anchored, +40% range, +50% damage, ×0.6 cooldowns.
	"CRUISER": [
		# Fore heavy turret (port shoulder)
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": -15.5, "hp_y": -55.5},
		# Fore heavy turret (stbd shoulder)
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": 15.5, "hp_y": -55.5},
		# Fore heavy turret (centerline prow)
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.70, "bias_capital": 1.3, "hp_x": 19.0, "hp_y": -22.0},
		# Port broadside — medium cannon
		{"kind": "cannon",  "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": -19.0, "hp_y": -22.0},
		# Stbd broadside — medium cannon
		{"kind": "cannon",  "ordnance": "none", "arc_center":  PI/2, "arc_half": ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": 19.0, "hp_y": 26.0},
		# Capital missile rack 1 — omni, capital-biased
		{"kind": "missile", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_OMNI,    "range": 780.0, "cd_max": 5.0, "damage_mul": 1.10, "bias_capital": 1.3, "hp_x": -19.0, "hp_y": 26.0},
		# Capital missile rack 2 — omni, capital-biased
		{"kind": "missile", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_OMNI,    "range": 780.0, "cd_max": 5.0, "damage_mul": 1.10, "bias_capital": 1.3, "hp_x": 19.0, "hp_y": 26.0},
	],
	# ── Enemy capitals (lowercase keys match unit_type) ───────────────────
	# Mirror the player capital loadouts so encounters are role-symmetric;
	# enemies stay a tier weaker via lower ENEMY_STATS atk/def, not via
	# stripped-down hardpoints. Active abilities (Surge / Long Lance / Siege)
	# remain player-only — that's the player's edge.
	"frigate": [
		# Anti-fighter screen — mirrors FRIGATE
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 620.0, "cd_max": 0.9,  "damage_mul": 0.55, "bias_fighter": 1.3, "hp_x": 4.5, "hp_y": 0.0},
		{"kind": "cannon",  "ordnance": "none", "arc_center": PI,     "arc_half": ARC_QUARTER, "range": 560.0, "cd_max": 1.0,  "damage_mul": 0.45, "bias_fighter": 1.3, "hp_x": 4.5, "hp_y": 0.0},
		{"kind": "cannon",  "ordnance": "none", "arc_center": -PI/2,  "arc_half": ARC_BROAD,   "range": 560.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": -4.5, "hp_y": 0.0},
		{"kind": "missile", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_OMNI,    "range": 660.0, "cd_max": 4.0,  "damage_mul": 1.0,  "bias_fighter": 1.5, "hp_x": 0.0, "hp_y": 0.0},
	],
	"destroyer": [
		# Long-range torpedo platform — mirrors DESTROYER
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 700.0, "cd_max": 0.85, "damage_mul": 0.55, "hp_x": -9.5, "hp_y": -42.0},
		{"kind": "cannon",  "ordnance": "none", "arc_center": PI,     "arc_half": ARC_QUARTER, "range": 700.0, "cd_max": 1.0,  "damage_mul": 0.50, "hp_x": 9.5, "hp_y": 23.5},
		{"kind": "cannon",  "ordnance": "none", "arc_center": -PI/2,  "arc_half": ARC_BROAD,   "range": 580.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": -9.5, "hp_y": 23.5},
		{"kind": "cannon",  "ordnance": "none", "arc_center":  PI/2,  "arc_half": ARC_BROAD,   "range": 580.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": 9.5, "hp_y": -42.0},
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": -9.5, "hp_y": -42.0},
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": 9.5, "hp_y": -42.0},
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": -9.5, "hp_y": -42.0},
		{"kind": "torpedo", "ordnance": "none", "arc_center": 0.0,    "arc_half": ARC_QUARTER, "range": 1280.0, "cd_max": 6.0, "damage_mul": 1.6,  "bias_capital": 1.6, "hp_x": 9.5, "hp_y": -42.0},
	],
	"cruiser": [
		# Heavy bombardment battleship — mirrors CRUISER
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": -15.5, "hp_y": -55.5},
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.65, "bias_capital": 1.2, "hp_x": 15.5, "hp_y": -55.5},
		{"kind": "cannon",  "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 880.0, "cd_max": 1.1, "damage_mul": 0.70, "bias_capital": 1.3, "hp_x": 19.0, "hp_y": -22.0},
		{"kind": "cannon",  "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": -19.0, "hp_y": -22.0},
		{"kind": "cannon",  "ordnance": "none", "arc_center":  PI/2, "arc_half": ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.50, "hp_x": 19.0, "hp_y": 26.0},
		{"kind": "missile", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_OMNI,    "range": 780.0, "cd_max": 5.0, "damage_mul": 1.10, "bias_capital": 1.3, "hp_x": -19.0, "hp_y": 26.0},
		{"kind": "missile", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_OMNI,    "range": 780.0, "cd_max": 5.0, "damage_mul": 1.10, "bias_capital": 1.3, "hp_x": 19.0, "hp_y": 26.0},
	],
	"carrier": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 720.0, "cd_max": 1.5, "damage_mul": 0.6, "hp_x": -22.5, "hp_y": -47.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 720.0, "cd_max": 1.5, "damage_mul": 0.6, "hp_x": 38.5, "hp_y": 61.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_QUARTER, "range": 720.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_x": -27.5, "hp_y": -95.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_QUARTER, "range": 720.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_x": 27.5, "hp_y": -95.5},
	],
	# Support carrier — lighter than fleet carrier: fore + aft + 2 broadsides,
	# all 30° half-arcs and lower damage. The stern hangar slit is decorative
	# in Phase 1; wing-launching is Phase 2.
	"support_carrier": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 800.0, "cd_max": 1.4, "damage_mul": 0.45, "hp_x": -22.5, "hp_y": -47.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 800.0, "cd_max": 1.4, "damage_mul": 0.4, "hp_x": 38.5, "hp_y": 61.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_BROAD,   "range": 800.0, "cd_max": 1.4, "damage_mul": 0.4, "hp_x": -27.5, "hp_y": -95.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_BROAD,   "range": 800.0, "cd_max": 1.4, "damage_mul": 0.4, "hp_x": 27.5, "hp_y": -95.5},
	],
	# Player carrier — keyed separately to differentiate from enemy "carrier"
	"PLAYER_CARRIER": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,   "arc_half": ARC_QUARTER, "range": 640.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_x": -22.5, "hp_y": -47.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI,    "arc_half": ARC_QUARTER, "range": 640.0, "cd_max": 1.5, "damage_mul": 0.5, "hp_x": 38.5, "hp_y": 61.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": -PI/2, "arc_half": ARC_QUARTER, "range": 640.0, "cd_max": 1.5, "damage_mul": 0.4, "hp_x": -27.5, "hp_y": -95.5},
		{"kind": "cannon", "ordnance": "none", "arc_center": PI/2,  "arc_half": ARC_QUARTER, "range": 640.0, "cd_max": 1.5, "damage_mul": 0.4, "hp_x": 27.5, "hp_y": -95.5},
	],
	# Defense station — 4 omni point-defense turrets (no rotation, fortified)
	"station": [
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 720.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x":  6.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 720.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x": -6.0, "hp_y": -6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 720.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x":  6.0, "hp_y":  6.0},
		{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": ARC_OMNI, "range": 720.0, "cd_max": 0.9, "damage_mul": 0.5, "hp_x": -6.0, "hp_y":  6.0},
	],
	"transport": [],
}


# ---------------------------------------------------------------------------
# Wing armory — hardpoint slot classes, weapon variants, mods, perks.
#
# WING_SLOT_CLASS: parallel to WEAPONS_TABLE entries. One slot_class per
# hardpoint, in the same order. Each player wing's hardpoints have a fixed
# class; players choose which *variant* fills the slot. Enemy units don't
# use this (their weapons come straight from WEAPONS_TABLE without overrides).
# ---------------------------------------------------------------------------
const WING_SLOT_CLASS: Dictionary = {
	"SCOUT":         ["L_CANNON", "L_CANNON", "MISSILE"],
	"FIGHTER":       ["L_CANNON", "L_CANNON", "M_CANNON", "M_CANNON", "MISSILE"],
	"HEAVY_FIGHTER": ["M_CANNON", "M_CANNON", "M_CANNON", "M_CANNON", "H_CANNON", "H_CANNON", "MISSILE", "TORPEDO", "L_CANNON", "L_CANNON"],
	"BOMBER":        ["M_CANNON", "M_CANNON", "M_CANNON", "M_CANNON", "TORPEDO", "TORPEDO", "TORPEDO", "L_CANNON", "L_CANNON", "L_CANNON"],
	"GUNSHIP":       ["M_CANNON", "M_CANNON", "M_CANNON", "M_CANNON", "MISSILE", "MISSILE"],
	"SHUTTLE":       [],
	"RECON":         ["L_CANNON", "L_CANNON", "MISSILE", "TORPEDO"],
	# Capital escorts use CAP_* classes (heavier mounts than wing classes)
	"FRIGATE":       ["CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT", "CAP_MISSILE"],
	"DESTROYER":     ["CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM", "CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT", "CAP_TORPEDO_LR", "CAP_TORPEDO_LR", "CAP_TORPEDO_LR", "CAP_TORPEDO_LR"],
	"CRUISER":       ["CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY", "CAP_CANNON_HEAVY", "CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM", "CAP_MISSILE", "CAP_MISSILE"],
}

# WING_SLOT_LABEL: the armory's display name for each hardpoint of the
# Federation hull — strictly parallel to WING_SLOT_CLASS, one label per slot in
# the same order. It lives here so a slot added to WING_SLOT_CLASS without a
# label is a one-line diff away (and TestWeapons fails the shape check).
#
# Never index this table from the UI: a faction hull may replace the whole slot
# list (FactionHulls.slot_classes), in which case these labels describe slots
# that hull does not have. Go through slot_labels(type_key, classes).
const WING_SLOT_LABEL: Dictionary = {
	"SCOUT":         ["Light Cannon", "Light Cannon", "Missile Rack"],
	"FIGHTER":       ["Light Cannon", "Light Cannon", "Medium Cannon", "Medium Cannon", "Missile Rack"],
	"HEAVY_FIGHTER": ["Medium Cannon", "Medium Cannon", "Medium Cannon", "Medium Cannon", "Heavy Cannon", "Heavy Cannon", "Missile Rack", "Torpedo Bay", "Rear Turret", "Rear Turret"],
	"BOMBER":        ["Medium Cannon", "Medium Cannon", "Medium Cannon", "Medium Cannon", "Torpedo Bay", "Torpedo Bay", "Torpedo Bay", "Rear Turret", "Port Turret", "Stbd Turret"],
	"GUNSHIP":       ["Turret FL", "Turret FR", "Turret RL", "Turret RR", "Missile Rack 1", "Missile Rack 2"],
	"SHUTTLE":       [],
	"RECON":         ["Light Cannon", "Light Cannon", "Missile Rack", "Torpedo Bay"],
	# Capital escorts — labels follow the WEAPONS_TABLE order above
	"FRIGATE":       ["Fore Cannon", "Aft Cannon", "Port AA Sponson", "AA Missile Rack"],
	"DESTROYER":     ["Fore Battery", "Aft Battery", "Port AA Sponson", "Stbd AA Sponson", "Tube 1", "Tube 2", "Tube 3", "Tube 4"],
	"CRUISER":       ["Fore Turret L", "Fore Turret R", "Bow Turret", "Port Broadside", "Stbd Broadside", "Missile Rack 1", "Missile Rack 2"],
}

# SLOT_CLASS_LABEL: what one slot class is called when there is no hand-written
# label for the slot — the case for every faction hull that brings its own
# slot_classes list (Cave Cats, Lyceum, Litany). slot_labels() derives a full
# label list from the hull's actual classes, so a faction layout can never show
# the Federation's labels (or a "Slot N" placeholder).
const SLOT_CLASS_LABEL: Dictionary = {
	"L_CANNON":          "Light Cannon",
	"M_CANNON":          "Medium Cannon",
	"H_CANNON":          "Heavy Cannon",
	"MISSILE":           "Missile Rack",
	"TORPEDO":           "Torpedo Bay",
	"CAP_CANNON_LIGHT":  "Light Battery",
	"CAP_CANNON_MEDIUM": "Medium Battery",
	"CAP_CANNON_HEAVY":  "Heavy Battery",
	"CAP_MISSILE":       "Missile Rack",
	"CAP_TORPEDO_LR":    "Torpedo Tube",
}

# WEAPON_VARIANTS: slot_class → list of variant dicts. Each variant overlays
# multiplicative tweaks on the base hardpoint stats from WEAPONS_TABLE.
# Stock variant is always index 0 (cost = 0, all multipliers = 1.0).
#   id            unique key (referenced by WingData.weapon_choices)
#   name / desc   shown in the armory UI
#   cost          score points to equip (one-time on apply)
#   range_mul     scales the weapon's range
#   cd_mul        scales the weapon's cd_max (lower = faster RPM)
#   damage_mul    scales the weapon's damage_mul
#   bias_capital_mul / bias_fighter_mul   optional, default 1.0
#   torpedo_turn_mul  optional, default 1.0 — scales TORPEDO_TURN at spawn
const WEAPON_VARIANTS: Dictionary = {
	"L_CANNON": [
		{"id": "AUTO_CANNON", "name": "Auto-Cannon", "desc": "Stock light repeater. Reliable.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "GATLING",     "name": "Gatling",     "desc": "High RPM, lower per-shot damage.",
			"cost": 140, "range_mul": 0.9,  "cd_mul": 0.55, "damage_mul": 0.65},
		{"id": "AP_LASER",    "name": "AP-Laser",    "desc": "Slow, hard-hitting, penetrates armour.",
			"cost": 200, "range_mul": 1.05, "cd_mul": 1.6,  "damage_mul": 1.45,
			"bias_capital_mul": 1.3},
	],
	"M_CANNON": [
		{"id": "ROTARY",  "name": "Rotary Repeater", "desc": "Stock medium repeater. Balanced.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "RAILGUN", "name": "Railgun",         "desc": "Long range, slow cycle, AP slug.",
			"cost": 220, "range_mul": 1.4,  "cd_mul": 1.7,  "damage_mul": 1.3,
			"bias_capital_mul": 1.2},
		{"id": "PLASMA",  "name": "Plasma Lance",    "desc": "Devastating up close, falls off fast.",
			"cost": 280, "range_mul": 0.65, "cd_mul": 0.95, "damage_mul": 1.65},
	],
	"H_CANNON": [
		{"id": "SIEGE",       "name": "Siege Cannon", "desc": "Stock heavy mount. Anti-capital.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "MASS_DRIVER", "name": "Mass Driver",  "desc": "Extreme range kinetic slug.",
			"cost": 300, "range_mul": 1.45, "cd_mul": 1.3,  "damage_mul": 1.1},
		{"id": "FUSION",      "name": "Fusion Cannon","desc": "Higher damage, shorter range.",
			"cost": 360, "range_mul": 0.85, "cd_mul": 1.25, "damage_mul": 1.5,
			"bias_capital_mul": 1.15},
	],
	"MISSILE": [
		{"id": "STD_MISSILE", "name": "Standard Missile", "desc": "Stock homing missile.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "LR_MISSILE",  "name": "Long-Range Missile", "desc": "+range, slower reload.",
			"cost": 180, "range_mul": 1.45, "cd_mul": 1.25, "damage_mul": 1.0},
		{"id": "CLUSTER",     "name": "Cluster Missile",  "desc": "Higher damage, shorter range.",
			"cost": 240, "range_mul": 0.8,  "cd_mul": 1.1,  "damage_mul": 1.5},
	],
	"TORPEDO": [
		{"id": "HEAVY_TORP",  "name": "Heavy Torpedo",  "desc": "Stock anti-capital torpedo. Slight guidance.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0,
			"torpedo_turn_mul": 1.0},
		{"id": "PLASMA_TORP", "name": "Plasma Torpedo", "desc": "Heavy yield, sluggish tracker. Hits large capitals hardest.",
			"cost": 320, "range_mul": 0.75, "cd_mul": 1.05, "damage_mul": 1.35,
			"bias_capital_mul": 1.1, "torpedo_turn_mul": 0.5},
		{"id": "RAPID_TORP",  "name": "Pursuit Torpedo", "desc": "Fast cycle, agile homer. Chases smaller capitals.",
			"cost": 260, "range_mul": 1.0,  "cd_mul": 0.55, "damage_mul": 0.7,
			"torpedo_turn_mul": 2.2},
	],
	# ── Capital classes (Frigate / Destroyer / Cruiser turrets + racks) ──
	"CAP_CANNON_LIGHT": [
		{"id": "AA_REPEATER",  "name": "AA Repeater",   "desc": "Stock anti-fighter mount.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "LB_DUAL",      "name": "Long-Barrel Dual", "desc": "Reach trades for cycle time.",
			"cost": 220, "range_mul": 1.30, "cd_mul": 1.40, "damage_mul": 1.10},
		{"id": "FLAK_BURST",   "name": "Flak Burst",    "desc": "Tighter range, faster, anti-fighter biased.",
			"cost": 280, "range_mul": 0.85, "cd_mul": 0.70, "damage_mul": 0.85,
			"bias_fighter_mul": 1.4},
	],
	"CAP_CANNON_MEDIUM": [
		{"id": "MK_IV",        "name": "Mark IV Battery","desc": "Stock balanced capital cannon.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "LR_RAILGUN",   "name": "Long-Range Railgun","desc": "Heavy reach kinetic slug.",
			"cost": 300, "range_mul": 1.30, "cd_mul": 1.50, "damage_mul": 1.20,
			"bias_capital_mul": 1.15},
		{"id": "PLASMA_BAT",   "name": "Plasma Battery","desc": "Devastating up close, falls off.",
			"cost": 360, "range_mul": 0.70, "cd_mul": 1.10, "damage_mul": 1.60},
	],
	"CAP_CANNON_HEAVY": [
		{"id": "MK_VI",        "name": "Mark VI Siege", "desc": "Stock heavy siege battery.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "SPINAL_MOUNT", "name": "Spinal Mount",  "desc": "Anti-capital extreme range.",
			"cost": 420, "range_mul": 1.40, "cd_mul": 1.70, "damage_mul": 1.40,
			"bias_capital_mul": 1.30},
		{"id": "HVY_PLASMA",   "name": "Heavy Plasma",  "desc": "Brutal up close, shorter reach.",
			"cost": 480, "range_mul": 0.75, "cd_mul": 1.25, "damage_mul": 1.65},
	],
	"CAP_MISSILE": [
		{"id": "CAP_STD",      "name": "Capital Missile",  "desc": "Stock capital homer.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0},
		{"id": "CAP_LR",       "name": "Long-Range Missile","desc": "Reach trades for cycle time.",
			"cost": 260, "range_mul": 1.45, "cd_mul": 1.30, "damage_mul": 1.0},
		{"id": "CAP_CLUSTER",  "name": "Capital Cluster",  "desc": "Heavier salvo, shorter range.",
			"cost": 320, "range_mul": 0.85, "cd_mul": 1.10, "damage_mul": 1.50},
	],
	"CAP_TORPEDO_LR": [
		{"id": "CAP_TORP",     "name": "Capital Torpedo",  "desc": "Stock long-range capital torp. Slight guidance.",
			"cost": 0,   "range_mul": 1.0,  "cd_mul": 1.0,  "damage_mul": 1.0,
			"torpedo_turn_mul": 1.0},
		{"id": "CAP_TORP_LR",  "name": "Long Lance Heavy", "desc": "Extreme reach, sluggish tracker. Devastates large capitals.",
			"cost": 380, "range_mul": 1.50, "cd_mul": 1.30, "damage_mul": 1.20,
			"bias_capital_mul": 1.10, "torpedo_turn_mul": 0.4},
		{"id": "CAP_PLASMA_T", "name": "Pursuit Torpedo",  "desc": "Fast tracker, lighter warhead. Chases smaller capitals.",
			"cost": 440, "range_mul": 0.95, "cd_mul": 0.95, "damage_mul": 0.90,
			"torpedo_turn_mul": 2.2},
	],
}

# MOD_DEFS: frame mods, bought once at the shop into GameManager.owned_mods,
# then freely slotted on wings (max 2 per wing). Effects applied at spawn in
# _apply_wing_mods.
const MOD_DEFS: Dictionary = {
	"ARMOR_PLATING": {"name": "Armor Plating", "desc": "+25% defense · −10% speed",   "cost": 140},
	"AVIONICS":      {"name": "Avionics Pkg",  "desc": "+20% turn rate · +15% sensor","cost": 140},
	"AMMO_STORE":    {"name": "Ammo Store",    "desc": "+30% magazine on all ordnance","cost": 180},
	"AUTOLOADER":    {"name": "Autoloader",    "desc": "−25% cooldown on all weapons","cost": 200},
	"TARGETING_AI":  {"name": "Targeting AI",  "desc": "+20% accuracy vs small craft","cost": 160},
	"ECM_SUITE":     {"name": "ECM Suite",     "desc": "+15% defense (jammers)",      "cost": 220},
	"THRUSTERS":     {"name": "Thrusters",     "desc": "+20% speed · −10% defense",   "cost": 140},
}

# PERK_DEFS: pilot-bound perks earned via PilotData.perk_picks_available.
# `rank_req` gates picks — slots themselves come from perk_slots() (1 below
# rank 4, 2 at rank 4+).
const PERK_DEFS: Dictionary = {
	"ACE_PILOT":    {"name": "Ace Pilot",    "desc": "15% crit chance (+50% damage)",         "rank_req": 1},
	"DEAD_EYE":     {"name": "Dead-Eye",     "desc": "+50% missile homing turn rate",          "rank_req": 1},
	"TURN_FIGHTER": {"name": "Turn-Fighter", "desc": "+25% turn rate (dogfight specialist)",   "rank_req": 1},
	"HUNTER":       {"name": "Hunter",       "desc": "+30% damage vs capital ships",           "rank_req": 4},
	"IRON_GUT":     {"name": "Iron Gut",     "desc": "Survive 1 wing loss this mission as WOUNDED", "rank_req": 5},
	"VETERAN":      {"name": "Veteran",      "desc": "+15% cannon hit chance (cannons only)", "rank_req": 5},
}

# Crit roll for ACE_PILOT — 15% chance, +50% damage.
const ACE_CRIT_CHANCE := 0.15
const ACE_CRIT_BONUS  := 1.5


# CAPITAL_PERK_DEFS: captain-bound perks earned via PilotData.perk_picks_available
# on capital wings (FRIGATE / DESTROYER / CRUISER). Mirrors PERK_DEFS plumbing
# but routed through is_capital(). Slots/picks ladder is identical to pilots.
const CAPITAL_PERK_DEFS: Dictionary = {
	"DAMAGE_CONTROL":  {"name": "Damage Control",  "desc": "Wing self-repairs +0.4 hull/sec while airborne",  "rank_req": 1},
	"GUNNERY_OFFICER": {"name": "Gunnery Officer", "desc": "+10% cannon damage",                    "rank_req": 1},
	"SENSOR_OFFICER":  {"name": "Sensor Officer",  "desc": "+25% detect range",                     "rank_req": 1},
	"CRASH_RELOAD":    {"name": "Crash Reload",    "desc": "+1 charge to airframe signature ability", "rank_req": 3},
	"VETERAN_CREW":    {"name": "Veteran Crew",    "desc": "First hit each mission deals 0 damage", "rank_req": 4},
	"STEADY_HAND":     {"name": "Steady Hand",     "desc": "+20% range on all weapons",             "rank_req": 5},
}

# Damage Control passive (capital perk) — applied anywhere airborne, no carrier proximity gate
const CAP_REPAIR_RATE       := 0.4    # hull units per second

# Capital captain rank ladder (parallel to pilot rank labels)
const CAPITAL_RANK_LABELS: PackedStringArray = [
	"Ensign", "Lieutenant", "Lt. Commander", "Commander", "Captain",
]


# ── Carrier reload costs per full wing resupply (fraction of carrier stores)
const RELOAD_ROCKETS     := 0.05
const RELOAD_MUNITIONS   := 0.03
const RELOAD_TORPS       := 0.06
const FUEL_COST_RTB      := 0.01


# ---------------------------------------------------------------------------
# Hardpoint labels — the armory's one lookup.
# ---------------------------------------------------------------------------

# The authored Federation labels for a role, repeats numbered. Entry point for
# the Federation layout only — `FactionHulls.slot_labels(faction, type_key)` is
# what the UI calls, and it decides which of the two paths a hull takes.
#
# Deliberately NOT keyed on the slot-class list: two faction hulls (the Cave
# Cats Prowler and the Litany Verger) carry a class list byte-identical to the
# Federation frigate but mount those guns on different ARCS, so matching on
# classes handed them "Aft Cannon" for a bow gun and "Port AA Sponson" for a
# starboard one. Classes do not determine geometry; only the hull does.
static func federation_slot_labels(type_key: String) -> Array:
	return number_repeats(WING_SLOT_LABEL.get(type_key, []))


# One label per slot class, for a hull that declares its own layout.
static func derived_slot_labels(classes: Array) -> Array:
	var out: Array = []
	for c in classes:
		var k: String = String(c)
		out.append(String(SLOT_CLASS_LABEL.get(k, k.capitalize())))
	return number_repeats(out)


# Number the entries of any label list that repeat ("Medium Cannon 1",
# "Medium Cannon 2") so hardpoint rows stay tellable apart. Applied to the
# authored table too — the Federation Heavy Fighter has four consecutive
# "Medium Cannon" rows and the Bomber three "Torpedo Bay", which read as one
# undifferentiated block without this.
static func number_repeats(labels: Array) -> Array:
	var totals: Dictionary = {}
	for l in labels:
		var k: String = String(l)
		totals[k] = int(totals.get(k, 0)) + 1
	var seen: Dictionary = {}
	var out: Array = []
	for l in labels:
		var k: String = String(l)
		var n: int = int(seen.get(k, 0)) + 1
		seen[k] = n
		out.append(k if int(totals[k]) < 2 else "%s %d" % [k, n])
	return out
