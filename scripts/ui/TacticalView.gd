extends Node2D

const MissionBadge = preload("res://scripts/ui/MissionBadge.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const FxVisuals = preload("res://scripts/render/FxVisuals.gd")
const SpaceBackdrop = preload("res://scripts/render/SpaceBackdrop.gd")
const MainNav = preload("res://scripts/ui/MainNav.gd")
const SectorGraph = preload("res://scripts/data/SectorGraph.gd")
const Pal = preload("res://scripts/render/TacticalPalette.gd")
# Seconds a missile / torpedo / bolt shows a launch flash at its muzzle.
const PROJ_MUZZLE_TIME: float = 0.08
const BattleResultScript = preload("res://scripts/net/BattleResult.gd")
const TacticalBotControllerScript = preload("res://scripts/sim/TacticalBotController.gd")
const SectorSimDriverScript = preload("res://scripts/sim/SectorSimDriver.gd")

# Emitted once per BattleResult this sector hands to the strategic layer
# (_write_battle_result) — battle end, or settlement when the last human leaves.
signal battle_result_written(result)

# =============================================================================
#  TacticalView — real-time RTS combat layer
#  Zoomable / free-pan camera. All drawing via _draw() primitives.
# =============================================================================

# ---------------------------------------------------------------------------
# World
# ---------------------------------------------------------------------------
const WORLD_W := 19800.0
const WORLD_H := 14140.0

# ---------------------------------------------------------------------------
# Camera
# ---------------------------------------------------------------------------
const ZOOM_MIN  := 0.045
const ZOOM_MAX  := 2.8
# Below this zoom, per-unit ornamental draws (detection rings, trails, tracers,
# hit flashes, missile trails, asteroid rocks) are skipped — they collapse to
# pixel noise at strategic zoom and dominate the draw cost on big BATTLE maps.
const LOW_ZOOM_GATE := 0.10
const PAN_SPEED := 480.0
const HALF_W    := 640.0
const HALF_H    := 360.0

var cam_pos  := Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
var cam_zoom := 0.16
var _drag_active       := false
var _drag_screen_start := Vector2.ZERO
var _drag_cam_start    := Vector2.ZERO
var _minimap_dragging  := false
var _held_keys: Dictionary = {}

# ---------------------------------------------------------------------------
# Palette
# ---------------------------------------------------------------------------
const C_BG       := Color(0.03, 0.05, 0.08)
const C_GRID     := Color(0.07, 0.11, 0.09, 0.30)
const C_FRIENDLY := Color(0.20, 0.90, 0.45)
const C_ENEMY    := Color(0.90, 0.22, 0.22)
# Teammate hulls in a co-op / 2v2 / 4v4 match — same SIDE as you, but owned by
# another peer, so not yours to order. A cooler green than C_FRIENDLY: close
# enough to read as "with me", separate enough to read as "not mine". Only ever
# appears in multiplayer. (Agent #5 — see docs/rendering.md § Colors.)
const C_ALLY     := Color(0.28, 0.76, 0.72)
const C_TEXT     := Color(0.65, 0.88, 0.75)
# Unified onto the palette's canonical dim (owner decision, 2026-12-12).
# This LIFTS secondary HUD text slightly: the HUD's old 0.32/0.50/0.40 was
# the last declarer of a third C_DIM value.
const C_DIM      = Pal.C_DIM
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
# UI elevation + intel tokens (UI pass). Two neutral fill tiers so panel
# hierarchy reads from fill steps (not 3–6% brightness deltas), plus an intel
# cyan that formalises the ad-hoc scan/info colour. See `Frontier Carrier
# Command UI.html` § Palette.
const C_PANEL    := Color(0.039, 0.086, 0.125)  # panel fill, elevation tier 1
const C_PANEL_HI := Color(0.071, 0.133, 0.184)  # raised / selected fill, tier 2
const C_INTEL    := Color(0.310, 0.769, 0.878)  # scan / intel / info cyan
# Galactic background — rare colour accents on the procedural starfield. Heavily
# desaturated so they read as "hint of colour against the radar dark", not vivid
# space art. See `Frontier Carrier Command Background.html` for the mockup.
const C_GALAXY_WARM := Color(0.55, 0.36, 0.16, 0.22)
const C_GALAXY_COOL := Color(0.28, 0.22, 0.46, 0.22)

# ---------------------------------------------------------------------------
# Weapon FX (variant differentiation)
# Visual data lives here, NOT in Weapons.gd — combat designer's source of truth
# stays free of color/width concerns. Three roles cluster the 30 variants:
#   HEAVY — slow, hard-hitting. Warm tint (blend toward C_FLASH), bigger head,
#           shorter brighter trail, thicker tracer.
#   LONG  — long-range / precision. Same team hue brighter, longer thinner
#           trail, thinner sharper tracer.
#   RAPID — high RPM / agile. Lifted toward white, smaller head, shorter trail,
#           wider tracer (spread-burst feel).
# Stock variants get no entry — fall through to team-coloured defaults.
# ---------------------------------------------------------------------------
const _VARIANT_ROLE: Dictionary = {
	# Small-craft cannons / ordnance
	"AP_LASER":    "heavy",
	"GATLING":     "rapid",
	"RAILGUN":     "long",
	"PLASMA":      "heavy",
	"MASS_DRIVER": "long",
	"FUSION":      "heavy",
	"LR_MISSILE":  "long",
	"CLUSTER":     "heavy",
	"PLASMA_TORP": "heavy",
	"RAPID_TORP":  "rapid",
	# Capital classes
	"LB_DUAL":      "long",
	"FLAK_BURST":   "rapid",
	"LR_RAILGUN":   "long",
	"PLASMA_BAT":   "heavy",
	"SPINAL_MOUNT": "long",
	"HVY_PLASMA":   "heavy",
	"CAP_LR":       "long",
	"CAP_CLUSTER":  "heavy",
	"CAP_TORP_LR":  "long",
	"CAP_PLASMA_T": "rapid",
}

# Role overlays — applied on top of team color + base sizes.
const _FX_HEAVY: Dictionary = {
	"head_mul": 1.45, "trail_mul": 0.65, "trail_alpha_mul": 1.35,
	"width_mul": 1.45, "tint_blend": 0.40,   # blend toward C_FLASH
}
const _FX_LONG: Dictionary = {
	"head_mul": 0.90, "trail_mul": 1.50, "trail_alpha_mul": 0.80,
	"width_mul": 0.80, "tint_blend": 0.00,   # team hue, just brighter (handled in helper)
}
const _FX_RAPID: Dictionary = {
	"head_mul": 0.85, "trail_mul": 0.70, "trail_alpha_mul": 1.10,
	"width_mul": 1.30, "tint_blend": 0.30,   # blend toward white
}

# Cannon base tracer width by slot class. Heavier mounts read thicker without
# needing a variant lookup; the variant role overlay layers on top.
const _CANNON_BASE_WIDTH: Dictionary = {
	"L_CANNON":          1.0,
	"M_CANNON":          1.3,
	"H_CANNON":          1.6,
	"CAP_CANNON_LIGHT":  1.4,
	"CAP_CANNON_MEDIUM": 1.8,
	"CAP_CANNON_HEAVY":  2.2,
}

const DOCK_RANGE := 45.0

# ---------------------------------------------------------------------------
# Unit stat tables
#   ENEMY_STATS [speed, attack_power, defense, attack_range,
#                detect_range, patrol_radius, accel, turn_rate]
#   WING_STATS  [speed, attack_power_base, defense, attack_range,
#                accel, turn_rate, detect_range]
# accel  — units/s² that velocity ramps toward facing*speed
# turn_rate — radians/s cap on |Δfacing| per second
# detect_range — fog-of-war reveal radius (also drives ESCORT/ATTACK spotting)
# ---------------------------------------------------------------------------
const ENEMY_STATS := {
	# defense = evasion (0–1). Bigger silhouette → lower value (easier to hit).
	# Capital classes mirror player WING_STATS for the matching airframe — see
	# docs/combat-units.md § Enemy Capitals (parity by class; asymmetry comes from
	# captain perks / lack of player-only abilities, not stat tiers).
	"carrier":         [ 14.0, 0.90, 0.05, 180.0,   0.0,  10.0,   8.0, 0.15 ],
	"support_carrier": [ 17.6, 0.65, 0.10, 200.0,   0.0,  60.0,  14.0, 0.20 ],
	"cruiser":         [ 32.0, 1.10, 0.08, 220.0, 500.0, 100.0,  22.0, 0.35 ],
	"destroyer":       [ 72.0, 0.72, 0.15, 175.0, 500.0, 220.0,  55.0, 0.55 ],
	"frigate":         [ 92.0, 0.55, 0.25, 155.0, 620.0, 350.0,  80.0, 0.90 ],
}
const WING_STATS := {
	# defense = evasion (0–1). Smaller / more agile → higher value (harder to hit).
	"SCOUT":         [260.0, 0.25, 0.65,  90.0, 800.0, 4.00, 1000.0 ],
	"FIGHTER":       [175.0, 0.55, 0.50, 120.0, 500.0, 3.70,  500.0 ],
	"HEAVY_FIGHTER": [145.0, 0.72, 0.40, 140.0, 380.0, 3.00,  500.0 ],
	"BOMBER":        [120.0, 1.30, 0.30, 105.0, 300.0, 2.00,  500.0 ],
	"GUNSHIP":       [100.0, 0.65, 0.32, 130.0, 220.0, 2.20,  500.0 ],
	"SHUTTLE":       [135.0, 0.10, 0.40,  60.0, 280.0, 2.50,  500.0 ],
	"RECON":         [270.0, 0.45, 0.60, 130.0, 720.0, 4.20,  800.0 ],
	"FRIGATE":       [ 92.0, 0.55, 0.25, 155.0,  80.0, 0.90,  620.0 ],
	"DESTROYER":     [ 72.0, 0.72, 0.15, 175.0,  55.0, 0.55,  500.0 ],
	"CRUISER":       [ 32.0, 1.10, 0.08, 220.0,  22.0, 0.35,  500.0 ],
}

# Carrier-launched enemy small-craft tuning — applied to FIGHTER /
# HEAVY_FIGHTER / BOMBER spawned via _new_enemy_wing. Enemy fighters
# share player airframes (same WING_STATS / WEAPONS_TABLE / WING_ORDNANCE),
# but their attack_power and defense are knocked down at spawn so a player
# wing of equal craft count + a perked pilot consistently wins parity.
const ENEMY_WING_ATK_MUL := 0.85
const ENEMY_WING_DEF_MUL := 0.95

# Per-airframe engagement profile. _engage_target dispatches on this map; any
# unit_type not listed falls back to the legacy lead-pursuit "fly through"
# behavior in _engage_pursuit. Per-unit agents populate their entries here.
#
# Profile shape:
#   { "kind": "pursuit" } — fly through with a perpendicular bias (default).
#   { "kind": "kite", "kite_range": float, "break_dist": float } — orbit at
#     kite_range; if the attacker is closer than break_dist, break perpendicular
#     to extend back out before re-engaging.
const ENGAGE_PROFILE: Dictionary = {
	# Cruiser standoff posture — kite at 0.95 × longest cannon range (CAP_CANNON_HEAVY
	# = 880 px → 836 px) instead of charging into brawling distance. Outside this
	# ring the cruiser closes; inside break_dist (just over half the kite range)
	# it backs off perpendicular. Held the cruiser inside siege envelope reach
	# (1.4× = 1232 px) so the auto-siege trigger can find capital density.
	"CRUISER": {"kind": "kite", "kite_range": 836.0, "break_dist": 460.0},
	# Destroyer torpedo lane — kite at 1100 px (just inside its 1280 px torpedo
	# range), break out perpendicular under 600 px so the destroyer doesn't
	# slip into cannon brawl distance where its long-lance salvo is wasted.
	"DESTROYER": {"kind": "kite", "kite_range": 1100.0, "break_dist": 600.0},
	# Scout standoff — orbit at 0.85 × detect_range (1000 → 850 px), well
	# outside cannon (260) and missile (660) range. Cannon is last-resort
	# defensive. Break perpendicular under 500 px so a chaser closing inside
	# the safety bubble pushes the Scout out before it gets caught.
	"SCOUT": {"kind": "kite", "kite_range": 850.0, "break_dist": 500.0},
}

# Formation slots for small-craft wings flying as a flight of N. Slot 0 is the
# leader; followers steer to leader.position + perp*sx - fwd*sy each frame
# while the wing isn't directly engaging a target. Tunable; tighter is more
# readable on the radar but more visually crowded at default zoom.
const _FORMATION_V: Array = [
	Vector2(  0.0,   0.0),    # leader
	Vector2(-22.0,  20.0),    # near-left
	Vector2( 22.0,  20.0),    # near-right
	Vector2(-44.0,  40.0),    # outer-left trailer
	Vector2( 44.0,  40.0),    # outer-right trailer
]

# Standoff a SCOUT / RECON airframe holds on RECON order: it breaks away from
# any VISIBLE enemy closer than this. "Safe" means outside every enemy sensor
# envelope, so the value is bracketed by two live tables, not picked freely:
#
#   floor — max(ENEMY_STATS[*][4]) = the frigate picket at 620. Enemy detect
#     range IS aggro range (docs/combat.md § Fog of War), so a standoff below it
#     parks the scout inside the picket's acquisition radius; at 520 it did.
#   ceiling — min(WING_STATS["RECON"/"SCOUT"][6]) = RECON's own 800 px sensors.
#     The retreat only triggers on enemies in the side's visibility set, so a
#     standoff at or past the airframe's own detect range makes it flee the
#     instant anything appears and never observe at all.
#
# 700 sits inside that 620..800 window with the margin weighted toward the
# ceiling: the 100 px of sensor headroom is a hard functional requirement (no
# sight, no retreat), while the 80 px over the picket is a soft buffer — ample,
# since a frigate closes at 92 px/s against a 270 px/s scout that re-evaluates
# every sim tick. TestFogOfWar pins both sides of the bracket off the tables.
const SCOUT_SAFE_DIST := 700.0

# ESCORT order: any visible enemy within this radius of the carrier is engaged
const ESCORT_THREAT_RANGE := 600.0

# Bomber bombing-run state machine (replaces [T] hotkey). Engaging a capital
# target with torpedoes loaded, the bomber flies straight in (APPROACH); on
# entry inside BOMBER_COMMIT_RANGE_FRAC × torpedo range it auto-fires its
# torpedo salvo and enters EGRESS for BOMBER_EGRESS_DURATION s, banking 120°
# off the engagement vector to extend before re-entering APPROACH.
const BOMBER_COMMIT_RANGE_FRAC := 0.85
const BOMBER_EGRESS_DURATION   := 4.0
const BOMBER_EGRESS_TURN       := PI * (2.0 / 3.0)   # 120°

const DAMAGE_SCALE       := 0.10
# Defense → evasion model. `defender.defense` is a 0–1 evasion stat: larger
# ships have lower values, smaller / more agile craft have higher values. It
# only affects hit chance — never damage. EVASION_SCALE caps how much defense
# can subtract from the base hit chance (a defense of 1.0 would knock the hit
# chance down by EVASION_SCALE points).
const EVASION_SCALE      := 0.6
const CANNON_HIT_MIN     := 0.10  # never below 10% — even hopeless shots have a chance
const CANNON_HIT_MAX     := 0.99
# Cannon accuracy — every cannon shot rolls to hit, with the defender's defense
# subtracted as evasion. Misses still draw a tracer that flies past the target.
# Missiles / torpedoes proximity-impact and roll evasion at the moment of impact;
# see _advance_projectiles. VETERAN pilot perk adds a flat bonus on top.
const CANNON_HIT_BASE    := 0.75
const CANNON_MISS_OVERSHOOT := 1.4   # extend muzzle→target by this factor on a miss
const CANNON_MISS_LATERAL   := 15.0  # ± px perpendicular jitter at the miss point
const REARM_TIME         := 12.0  # base dock time (ordnance reload at full health)
const REPAIR_TIME_SCALE  := 48.0  # extra seconds added per 100 % damage taken

# Enemy carrier-class hangar rosters (Phase 2 — wing-launching).
# Bay-respecting (Fighter = 1 bay, Heavy Fighter = 2, Bomber = 2). Anchored on
# the 2:1:1 (Fighter : Heavy Fighter : Bomber) ratio:
# carrier         → 6 bays  (2 F + 1 HF + 1 B = 2 + 2 + 2)
# support_carrier → 4 bays  (2 F + 1 HF       = 2 + 2; no bomber room)
const ENEMY_HANGAR_COMPOSITION: Dictionary = {
	"carrier": [
		["FIGHTER", 2], ["HEAVY_FIGHTER", 1], ["BOMBER", 1],
	],
	"support_carrier": [
		["FIGHTER", 2], ["HEAVY_FIGHTER", 1],
	],
}
# Seconds between launches from the same hangar; staggers the wave.
const ENEMY_LAUNCH_INTERVAL := 3.0
# Hull threshold below which an enemy wing breaks off and RTBs to its parent.
const ENEMY_WING_RTB_HULL := 0.30
# Mean wing hull at or below this triggers an auto-RECALL for player wings —
# mirrors WINCHESTER as the only other auto-RECALL path. Threshold matches
# the wings-panel HP bar so the player can predict the trigger from on-screen
# state. Small-craft only; capitals are gated out at the trigger site.
const PLAYER_WING_RTB_HULL := 0.25
# Lost-contact timeout (seconds). When an enemy wing's target falls out of
# _visible_friendly_ids, stamp lost_contact_until = _mission_time + this. On
# expiry the wing clears its strike anchor and returns to patrol-around-parent.
const LOST_CONTACT_TIMEOUT := 5.0
# Focus broker — the enemy carrier picks one wounded friendly wing every
# FOCUS_BROKER_INTERVAL seconds and soft-biases its airborne wings toward it
# via _target_score. FOCUS_BROKER_LOCK is the minimum gap before another flip
# (hysteresis — without it the broker would thrash on frame-to-frame attacker
# counts).
const FOCUS_BROKER_INTERVAL  := 1.5
const FOCUS_BROKER_LOCK      := 4.0
# Eligibility gates for focus picks. Need both — too few attackers and the
# focus is noise; too healthy and there's nothing to finish.
const FOCUS_BROKER_MIN_ATTACKERS := 2
const FOCUS_BROKER_HULL_MAX      := 0.7
# Soft weight applied to candidates whose id matches the parent carrier's
# focus_target_id. < 1.0 makes the focus target more attractive; > 1.0 less.
const FOCUS_BROKER_WEIGHT    := 0.7
# How long the new focus target's blip pulses on a flip — one short frame's
# worth of "the broker just picked you". Read by the unit-draw path.
const FOCUS_PULSE_DURATION   := 0.6

# Panic Break — reflex separate from RTB. When missile saturation puts a
# fighter below half hull and no Split-S charge is available, the wing
# breaks perpendicular-ish away from the projectile centroid for a short
# window. Explicit exit by timer; the wing then reacquires normally.
const PANIC_SCAN_RADIUS       := 220.0
const PANIC_MISSILE_THRESHOLD := 3
const PANIC_DURATION          := 2.0

# Fleet Carrier standoff drift — the carrier slides away from the densest
# (hull-weighted) cluster of player units inside CARRIER_DRIFT_TRIGGER_RANGE,
# orienting fore toward the cluster centroid. Keeps the diagonal blind spots
# off the threat axis and pulls the brawl back into the carrier's gun arcs.
const CARRIER_DRIFT_TRIGGER_RANGE := 1900.0  # ~ attack_range × 1.05 + buffer
const CARRIER_DRIFT_MIN_DIST      := 1500.0  # below this distance, push harder

# Player Carrier — Auto-Broadside posture. While anchored (no waypoint) the
# carrier rotates to put a heavy enemy capital on its beam, then buffs the
# port/starboard cannons. Only port and starboard slots get the buff (arc
# centred at ±π/2); fore/aft slots are unaffected.
const BROADSIDE_TRIGGER_RANGE := 720.0   # max broadside cannon range
const BROADSIDE_RANGE_MUL     := 1.2
const BROADSIDE_CD_MUL        := 0.7
const BROADSIDE_DAMAGE_MUL    := 1.3
# `broadside_until` is renewed every tick the threat persists; the posture
# auto-cancels this many seconds after the last renewal (target died, slipped
# arc, or new waypoint issued).
const BROADSIDE_RENEW_TTL     := 0.5

# Player Carrier — Auto-PD-Curtain. Once-per-mission defensive bubble. Trips
# when ≥ PD_BUBBLE_TRIGGER_MISSILES enemy missiles or ≥ PD_BUBBLE_TRIGGER_TORPS
# enemy torpedoes are tracking the carrier within PD_BUBBLE_TRIGGER_RANGE.
# While the bubble is up every enemy projectile inside PD_BUBBLE_RADIUS rolls
# PD_BUBBLE_INTERCEPT_PCT per `_advance_projectiles` tick to be neutralised.
const PD_BUBBLE_RADIUS           := 600.0
const PD_BUBBLE_DURATION         := 5.0
const PD_BUBBLE_TRIGGER_RANGE    := 800.0
const PD_BUBBLE_TRIGGER_MISSILES := 4
const PD_BUBBLE_TRIGGER_TORPS    := 1
const PD_BUBBLE_INTERCEPT_PCT    := 0.6

# ---------------------------------------------------------------------------
# Wing orders
# ---------------------------------------------------------------------------
enum WingOrder { ESCORT, ATTACK, STRIKE, PATROL, RECALL, RECON, WAYPOINT }
const ORDER_LABELS := ["ESCORT", "ATTACK", "STRIKE", "PATROL", "RECALL", "RECON"]

# ---------------------------------------------------------------------------
# Inner unit class
# ---------------------------------------------------------------------------
class TUnit:
	var id: int = 0
	var team: int = 0          # team slot. SP: 0 friendly / 1 enemy. MP: 0..3 player
							   # teams; AI-controlled enemy team uses the highest slot.
	# Owning network peer for command authority — "may this peer order this unit?".
	# 0 == local/single-player (no authority check). Set at spawn to the controlling
	# player's peer_id; AI/NPC/enemy units stay 0 and are driven by deterministic AI,
	# not player commands. See scripts/net/CommandData.gd.
	var owner_peer_id: int = 0
	# Who drives this unit's movement each tick: the player order state machine
	# (_move_friendly) or the deterministic AI (_move_enemy). In single-player the
	# split is exactly team 0 vs team 1; in multiplayer a HUMAN carrier can sit on
	# team 1 (PvP), so the dispatch must key off control, not side. NPC allies and
	# mission props are AI-controlled on either side. (Agent #5.)
	var ai_controlled: bool = true
	# Index into the OWNING player's wings roster. `wing_idx` is the grouping id
	# and must be unique per side across players (it keys _wing_index), so in a
	# multiplayer match each peer's wings are offset by PEER_WING_STRIDE —
	# `roster_idx` is the un-offset index used to look the WingData back up.
	# Single-player: wing_idx == roster_idx (stride 0). Enemy wings: -1.
	var roster_idx: int = -1
	# Carrier In-System Jump (Agent #6). SIM state — ticked in whole SIM_DT steps,
	# folded into the lockstep state hash, identical on every client. Only the
	# carrier TUnit uses these.
	#   insys_jump_remaining > 0 → channel running (uninterruptible; only death
	#   cancels it). insys_jump_cooldown > 0 → ability recharging.
	var insys_jump_remaining: float = -1.0
	var insys_jump_cooldown: float = 0.0
	var insys_jump_dest: Vector2 = Vector2.ZERO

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
	# Per-unit incoming damage multiplier. Set <1.0 to act as effective extra
	# hull (Critical-DEFEND station fortification: 1.0 / 1.3 ≈ 0.77 → +30%
	# effective hull). Default 1.0 leaves existing units untouched.
	var hull_damage_mul: float = 1.0
	# Faction (specs/factions.md §4). `faction` is synchronized state stamped at
	# spawn. `traits` is the faction's hook handler — null for the Federation, so
	# a hook call site costs one null check. `fstate` is per-unit trait state
	# (String key → int / float / bool) and is folded into compute_state_hash.
	# `cloak_reveal_range` > 0 lets this hull see cloaked enemies inside it.
	var faction: int = 0
	var traits: RefCounted = null
	var fstate: Dictionary = {}
	var cloak_reveal_range: float = 0.0
	var speed: float = 60.0
	var attack_power: float = 0.5
	var defense: float = 0.30
	var attack_range: float = 120.0
	var detect_range: float = 400.0

	# Wing-specific
	var wing_idx: int = -1
	# Craft index within a wing formation. craft_idx == 0 → leader (runs the
	# wing-order state machine); craft_idx > 0 → follower (flies formation
	# around leader, engages opportunistically). Single-hull wings (capitals)
	# default to 0 and behave like leaders. Set at spawn / hangar launch.
	var craft_idx: int = 0
	var order: int = 0         # WingOrder value
	var strike_target_id: int = -1
	var docked: bool = false      # RTB complete
	var dock_timer: float = 0.0   # seconds remaining before relaunch allowed
	# Initial value of dock_timer at the moment the craft docked. Used by the
	# rearm progress bar so a damaged wing's bar fills proportionally to its
	# full repair-scaled dock time, not the base REARM_TIME.
	var dock_total: float = 0.0
	var repair_rate: float = 0.0  # hull per second restored while docked
	var kills: int = 0
	var initial_hull: float = 1.0

	# Enemy carrier-launched wings: id of the parent carrier unit; -1 once feral
	# (parent died). For enemy carriers themselves: countdown to next launch.
	var parent_id: int = -1
	var launch_cooldown: float = 0.0
	# Fleet Carrier alpha-strike one-shot. Latches true after the first launch
	# trigger fires every ready wing simultaneously; subsequent launches fall
	# back to the standard ENEMY_LAUNCH_INTERVAL trickle.
	var first_wave_fired: bool = false

	# Player Carrier — Auto-Broadside posture. While `broadside_until` is in
	# the future, port/starboard cannons fire under buffed range/cd/damage so
	# long as the threat stays in beam arc. Renewed each tick that the carrier
	# is anchored (no waypoint) and a heavy enemy capital sits in the broadside
	# envelope. Mission-only.
	var broadside_until:     float = -1.0
	var broadside_target_id: int   = -1
	# Memoization for _carrier_broadside_threat / _player_cluster_centroid —
	# carriers move slowly (≤14 px/s), so a 0.2 s cache drifts at most ~3 px,
	# negligible vs 720/1900 px trigger envelopes. Mission-only.
	var bs_threat_cache_until: float = -1.0
	var bs_threat_cache_id:    int   = -1
	var pcc_cache_until:       float = -1.0
	var pcc_cache_value:       Vector2 = Vector2.INF

	# Player Carrier — Auto-PD-Curtain. One-shot defensive bubble that auto-
	# deploys when missile/torpedo saturation crosses a threshold. While
	# `pd_bubble_until` is in the future every enemy projectile inside
	# PD_BUBBLE_RADIUS rolls a per-tick intercept. Mission-only.
	var pd_bubble_charges: int   = 0
	var pd_bubble_until:   float = -1.0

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
	# Hunter state (RECON missions): committed waypoint plus repath countdown
	var search_waypoint:    Vector2 = Vector2.ZERO
	var search_repath_timer: float  = 0.0
	# BATTLE missions: when true, units fall back to "advance" instead of
	# "patrol" after losing a target — keeps both fleets pushing forward.
	var is_aggressive: bool = false

	# Special roles
	var is_station:      bool    = false
	var is_escort_target: bool   = false
	var destination:     Vector2 = Vector2.ZERO
	var is_stealth:      bool    = false
	# Friendly (team 0) NPC capital ship from the sector's friendly_fleet —
	# used by BATTLE missions. Patrol/pursue/attack the same way enemies do
	# but seeks team-1 targets.
	var is_npc_capital:  bool    = false
	# LOGISTIC_STRIKE transport variant tag. "PLAIN" (archetype 0), or one of
	# "HEAVY" / "FAST" / "ARMED" / "DECOY" for archetypes 1+. Decoys identical
	# to PLAIN visually but worth nothing — destroying one does NOT count
	# toward the convoy tally and yields no debit/score contribution.
	var variant:         String  = ""
	var is_decoy:        bool    = false
	# RELIEVE missions designate one ally as the "critical" ship — spawns at
	# 25% hull as the urgent triage focus.
	var is_critical_ally: bool   = false

	# Lazy-baked per-unit constants. Both depend purely on flags / unit_type
	# (set at spawn, never mutated), so we compute once on first read and reuse.
	# Sentinels: int < 0 means "not computed", float < 0 means same.
	var capital_cached:    int   = -1   # 0=false, 1=true

	# Hardpoints — populated from Weapons.WEAPONS_TABLE on spawn / relaunch, then
	# overlaid with WingData.weapon_choices variants in _populate_weapons.
	var weapons: Array = []   # Array[Dictionary] — see Weapons.WEAPONS_TABLE for shape

	# ── Pilot perks (baked at spawn from WingData.pilot.perks) ───────────
	# Per-mission flags so combat hooks don't re-read GameManager.wings each
	# frame. perk_*_used track one-shot perks that have already triggered.
	var perk_ace_pilot:    bool = false
	var perk_dead_eye:     bool = false
	var perk_turn_fighter: bool = false
	var perk_hunter:       bool = false
	var perk_iron_gut:     bool = false
	var perk_veteran:      bool = false
	# Iron Gut "used" flag lives on WingData.mission_iron_gut_used so it
	# survives RTB+relaunch (the TUnit persists too, but the WingData anchor
	# makes the per-mission lifecycle explicit). Reset at mission spawn.
	# Flat additive cannon hit-chance bonus, on top of CANNON_HIT_BASE. Set by
	# perks (VETERAN: +0.15). Runtime-only — not persisted; reset on spawn.
	var cannon_hit_bonus:  float = 0.0

	# Capital captain perks (baked at spawn from wing.pilot.perks when is_captain).
	var perk_damage_control: bool = false
	var perk_veteran_crew:   bool = false

	# Scout active sensor ping — one charge per sortie. Spent via KEY_P; spawns
	# a _pings entry that briefly reveals every enemy inside PING_RADIUS.
	var ping_charges: int = 0

	# Heavy Fighter Dive Boost — one charge per sortie. Spent via KEY_B; sets
	# speed_mul = DIVE_MULT until _mission_time exceeds dive_until. speed_mul
	# is consumed inside _steer_toward to scale desired velocity.
	var dive_charges: int = 0
	var dive_until:   float = -1.0
	var speed_mul:    float = 1.0

	# Heavy Fighter Dive Strike — climb-out extend after the dive expires.
	# hf_dive_armed latches when a dive starts (per-craft) and is consumed when
	# the dive ends to spawn an HF_EXTEND_DURATION extend, banking perpendicular
	# to the engagement vector before re-acquiring. extend_dir is the world-space
	# unit vector to fly during the climb-out window.
	var hf_dive_armed: bool    = false
	var extend_until:  float   = -1.0
	var extend_dir:    Vector2 = Vector2.ZERO

	# Bomber Torpedo Salvo — one charge per sortie. Spent via KEY_T; force-fires
	# every torpedo hardpoint at the bomber's current target, bypassing per-hp
	# cooldowns. Each fired torpedo still consumes one from u.torpedoes.
	var salvo_charges: int = 0

	# Bomber bombing-run phase machine (replaces [T] hotkey). 0 = APPROACH (fly
	# straight at capital target); 1 = EGRESS (bank 120° off vector for
	# BOMBER_EGRESS_DURATION s after salvo). Per-craft so each bomber transitions
	# independently when *it* commits. Reset on launch and on order change.
	var bomber_run_phase:    int   = 0
	var bomber_egress_until: float = -1.0
	var bomber_egress_dir:   Vector2 = Vector2.ZERO

	# Gunship Flak Cloud — one charge per sortie. Spent via KEY_F; force-fires
	# every cannon and missile hardpoint at any in-range enemy in any quadrant
	# (Gunship hardpoints are all omni). Bypasses cooldowns; ordnance still
	# drains normally.
	var flak_charges: int = 0

	# Scout RECON-arrival ping latch. Records the patrol_center the Scout has
	# already pinged on RECON arrival. When the order is reissued to a new
	# point, the latch flips and the next arrival rearms the trigger (still
	# gated by ping_charges, so at most one ping per sortie regardless).
	var scout_recon_pinged_for: Vector2 = Vector2.INF

	# Fighter passive Split-S — one charge per sortie. AI auto-fires when a
	# missile-lock or sustained tail-chase trips the trigger. While active
	# (splits_until > _mission_time) turn_rate × FIGHTER_SPLITS_TURN_MUL,
	# speed_mul × FIGHTER_SPLITS_SPEED_MUL, and any missile homing on the craft
	# drops its lock (handled in _advance_projectiles via cloak path).
	var splits_charges: int = 0
	var splits_until:   float = -1.0
	# Hysteresis: minimum gap between consecutive Split-S fires on the same
	# wing. Without this, a fighter under sustained missile fire would strobe
	# Split-S every frame the missile gate trips after the previous boost
	# decays.
	var splits_cooldown_until: float = -1.0
	# Tail-chase debounce — accumulates seconds an enemy small craft has been
	# in the rear arc inside FIGHTER_SPLITS_TAIL_RANGE. Ticked in the FIGHTER
	# AI hook; reset to 0 when the chaser breaks off.
	var fighter_tail_timer: float = 0.0

	# Stealth Fighter Cloak — one charge per sortie. Spent via KEY_C; sets
	# cloak_until = _mission_time + CLOAK_DURATION. While cloaked the wing is
	# skipped by enemy target acquisition and in-flight missiles stop homing
	# on it (they fly straight). Weapons still fire through cloak — but firing
	# any weapon decloaks for CLOAK_DECLOAK_DURATION seconds (cloak_decloak_until
	# stamp) before re-cloaking, so committed alpha-strikes briefly expose the
	# hull. The composite "currently cloaked" check is:
	#   cloak_until > _mission_time AND cloak_decloak_until <= _mission_time
	var cloak_charges:        int   = 0
	var cloak_until:          float = -1.0
	var cloak_decloak_until:  float = 0.0

	# Enemy Frigate Phantom Veil — set true the first (and only) time the
	# frigate's hull crosses below PHANTOM_VEIL_THRESHOLD. Mission-only state.
	var phantom_veil_used:    bool  = false

	# Enemy wing lost-contact reflex. Stamped the first frame an enemy wing's
	# target_id (or strike_target_id) falls out of _visible_friendly_ids. On
	# expiry the wing clears its strike anchor and returns to patrol-around-
	# parent. Reset on reacquire. Mission-only.
	var lost_contact_until:     float = -1.0
	# Formation compression timer. While in the future, follower slot offsets
	# scale down (tighter wedge) — visual tell that the wing has lost contact
	# and is consolidating. Mission-only.
	var formation_compress_until: float = -1.0
	# Once-per-parent latch so the "Enemy strike lost contact" chip fires at
	# most once per wave (per parent carrier). Set on the parent TUnit.
	var lost_contact_chip_seen: bool  = false
	# Focus broker (set on the parent enemy carrier). The most-shot-at wounded
	# friendly wing — airborne enemy wings of this carrier soft-prefer this
	# target in _target_score. Refreshed at FOCUS_BROKER_INTERVAL cadence with
	# FOCUS_BROKER_LOCK seconds of hysteresis so the broker doesn't thrash.
	var focus_target_id:    int   = -1
	var focus_locked_until: float = -1.0
	var focus_broker_cd:    float = 0.0
	# Frame-level pulse stamp for the focus target — when the broker flips its
	# pick this is set on the NEW target so the renderer can pulse-ring it for
	# one frame as a visual tell of the coordination decision.
	var focus_pulse_until:  float = -1.0
	# Panic Break — short reflex when missile saturation pushes a fighter under
	# half hull with no Split-S to spend. While panic_until > _mission_time the
	# wing steers along panic_away_dir instead of pursuing.
	var panic_until:           float   = -1.0
	var panic_away_dir:        Vector2 = Vector2.ZERO
	# Once-per-wing latch for the "Enemy wing broken" chip (sole-survivor RTB).
	var wing_broken_chip_seen: bool    = false

	# CARRIER_STRIKE — primary enemy carrier "jumping out" timer.
	var jump_out_threshold_triggered: bool  = false
	var jump_out_until:               float = -1.0
	# _mission_time of the last damage taken — drives the CARRIER_STRIKE jump-out
	# freeze (the countdown holds while the carrier is under sustained fire).
	var last_damaged_mission_time:    float = -100.0
	# STRIKE posture state — only meaningful on the primary target of a STRIKE
	# mission. strike_posture mirrors MissionData.archetype (0 ADVANCE,
	# 1 REPAIRING, 2 WITHDRAWING). strike_jump_out is the world-space exit
	# point. strike_runner latches once hull crosses STRIKE_ESCAPE_HULL.
	# strike_crippled latches the first time the primary drops below
	# STRIKE_ESCAPE_HULL — partial success vs outright fail (WITHDRAWING).
	var strike_posture:       int   = 0
	var strike_jump_out:      Vector2 = Vector2.ZERO
	var strike_runner:        bool  = false
	var strike_crippled:      bool  = false
	# WITHDRAWING posture: armed but not yet running — holds station until a
	# player unit closes within STRIKE_CONTACT_RADIUS, then latches strike_runner.
	var strike_armed_runner:  bool  = false
	# REPAIRING posture: self-repair deferred until first contact.
	var strike_repair_armed:  bool  = false

	# Frigate Point-Defense Surge — capital ability. Spent via KEY_G; sets
	# surge_until = _mission_time + CAP_SURGE_DURATION. While active every
	# hardpoint cooldown is multiplied by CAP_SURGE_CD_MUL (faster RPM) and
	# the omni missile rack force-fires. Charges refresh on mission spawn
	# only — capitals don't RTB/relaunch.
	var surge_charges: int = 0
	var surge_until:   float = -1.0

	# Cruiser Siege Mode — capital ability. Spent via KEY_Y; sets
	# siege_until = _mission_time + CAP_SIEGE_DURATION. While active the
	# cruiser is anchored (no movement), every cannon range is multiplied by
	# CAP_SIEGE_RANGE_MUL, damage by CAP_SIEGE_DAMAGE_MUL, and cooldowns by
	# CAP_SIEGE_CD_MUL. One charge per mission.
	var siege_charges: int = 0
	var siege_until:   float = -1.0
	# Captain perk runtime flags (capital wings)
	var perk_veteran_crew_used:   bool = false   # one-time damage absorb consumed

	# Per-wing stance toggles (AUTO-SALVO / AUTO-SIEGE / HOLD-GROUND etc).
	# Maps a UPPERCASE stance label → bool. Default ON when key missing — code
	# should read via _stance_on(unit, "AUTO_SALVO"). Agents register their
	# stances at spawn (e.g. unit.stance["AUTO-SALVO"] = true). Tooltip iterates
	# the dict; toggle UI is per-airframe (cycle-key, click-line, etc).
	# Mission-only — not persisted.
	var stance: Dictionary = {}
	# Round-robin index for the [V] cycle hotkey across registered stance keys.
	var stance_cursor: int = 0

	# Trail (scouts + fighters)
	var trail: Array = []
	const TRAIL_MAX := 14

	func push_trail() -> void:
		trail.append(position)
		if trail.size() > TRAIL_MAX:
			trail.pop_front()

	# Drop the motion history. Used after a teleport (carrier in-system jump) so
	# the trail doesn't draw a map-long streak between origin and destination.
	func clear_trail() -> void:
		trail.clear()

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _units: Dictionary = {}     # id → TUnit
# Wing index: Vector2i(team, wing_idx) → Array[TUnit]. Replaces O(N) walks of
# _units.values() in _wing_craft / _wing_leader (called 4–6× per leader per
# frame by every passive trigger). Populated on craft spawn; mission boundary
# clears naturally because TacticalView re-instantiates per mission. Read
# path filters hull > 0.0 (≤5 craft per array, trivial cost). Capitals
# register too — single-craft array.
var _wing_index: Dictionary = {}
var _next_id := 0
# Enemy wings live in a separate wing_idx namespace from player wings. Player
# wings use indices >= 0 (matching GameManager.wings); enemy wings use unique
# negative indices starting at -2 so leader/follower grouping (_wing_craft)
# can find them while _finish's `wing_idx >= 0` filter still excludes them.
var _enemy_next_wing_idx := -2
var _carrier_id      := -1
# ── Multiplayer: N carriers, two sides (Agent #5) ──────────────────────────
# Every match mode NetManager offers is TWO-sided (1v1/2v2/4v4 = two human
# teams; coop = humans on team 0 vs the AI on team 1), so the sim keeps its
# binary team axis as the HOSTILITY axis and distinguishes players within a side
# by owner_peer_id. `_carrier_id` stays the LOCAL player's carrier — every HUD /
# camera / overlay call site that means "my carrier" is unchanged. `_carrier_ids`
# is the peer_id → carrier-unit-id registry the sim uses when a unit needs ITS
# OWN carrier (escort slot, RTB, dock, hangar anchor).
var _carrier_ids: Dictionary = {}   # peer_id (int) -> carrier unit id (int)
# Factions (other than the Federation) that have spawned a unit in this view,
# ascending id — the on_tick / on_visibility hook order. Never shrinks: a hook
# must be a no-op when none of its units is left.
var _active_factions: Array = []
# Units spawned with a cloak_reveal_range. 0 (always, for the Federation) skips
# the reveal pass in _update_visibility.
var _cloak_revealers: int = 0
# The side the LOCAL player is on. Drives rendering, fog and HUD only — never
# sim logic (which must evaluate identically on every client). 0 in single-player
# and for any team-0 peer; 1 for a PvP opponent's client.
var _local_team: int = 0
# Team-elimination result (Agent #5). -1 while the match is live.
var _match_winner_team: int = -1
# Latched once the co-op AI fleet has actually been placed, so the "all AI
# capitals dead" defeat test can't fire on the frame before the spawn (Agent #7).
var _coop_ai_deployed: bool = false
# One-shot latch for the "your carrier is gone but your team fights on" notice
# in a team match. Local UI feedback only — never read by the sim.
var _local_carrier_lost: bool = false

# ── Co-located campaign battle (multi-commander campaign — M2/M3) ─────────
# When the StrategicConductor finds >=2 commanders (>=1 human) in the sector it
# hands a BattleSpec to begin_battle(). The battle reuses the multiplayer
# N-carrier machinery above (_spawn_match_carrier / _spawn_match_wings,
# _carrier_ids, per-peer wing offsets) with the spec's commander list standing in
# for NetManager's roster. Single-player and a networked CAMPAIGN match use it
# alike; only a SKIRMISH (_mp_skirmish) spawns from NetManager's roster instead,
# and only a skirmish drops the campaign furniture (travel JPs, base, strategic map).
# Null / false in every other flow. Runtime-only; not persisted.
var _battle_roster = null   # BattleSpec — untyped for cold-boot class-cache safety
var _battle_active := false
# Roster owners that travelled OUT of this sector mid-battle (§11.4). Their
# carrier and wings are gone and their PlayerState already holds the writeback,
# so the battle's BattleResult must not report them a second time. Their roster
# slot stays (wing offsets must not move); a rejoin clears the mark.
var _departed_owners: Dictionary = {}
# Mid-session arrival placement (_arrival_spawn_pos): minimum gap from any live
# carrier, and how many edge-corridor slots to probe before falling back.
const ARRIVAL_CLEARANCE: float = 900.0
const ARRIVAL_PROBE_STEPS: int = 9

# ── Multiplayer HUD state (Agent #8) ──────────────────────────────────────
# Consecutive frames the lockstep barrier advanced ZERO ticks. The barrier
# stalling for a frame or two is normal jitter; a sustained stall means a peer's
# input hasn't arrived and the player deserves to know why the world froze.
var _lockstep_stall_frames: int = 0
const LOCKSTEP_STALL_FRAMES_WARN: int = 12   # ~0.2 s at 60 fps
# Set when a peer drops or the host vanishes. Sticky — the match cannot recover
# (v1 has no reconnect, spec §8), so the banner stays up until the player leaves.
var _net_lost_msg: String = ""
# Previous-step hull per human commander (pid -> float), used to detect new
# carrier damage for auto-scramble. Keyed by owner so every commander's carrier
# scrambles its OWN wings (§11.9 hazard 3), never "whoever is watching".
var _carrier_prev_hulls: Dictionary = {}
var _scramble_cooldown := 0.0   # suppresses duplicate scramble notifications (local view only)
var _primary_id      := -1
var _selected_id     := -1      # selected wing id

var _pulse        := 0.0
var _paused       := false
var _mission_time := 0.0    # sim seconds since sector arrival; always advances in _sim_step (paused with _paused)
# Mechanism A (contact-gating): _mission_time at which the live mission first
# "went hot" (a team-0 unit reached the engagement). -1 = not yet engaged.
# Wave / reinforcement / fail schedules count from here, not from sector-load,
# so the 8x-map approach cruise doesn't burn the mission's clock. Reset per
# sector load. Session-only, not persisted.
var _mission_engaged_time := -1.0

# Fixed-timestep simulation (multiplayer Phase 0 seam). The sim advances only in
# whole SIM_DT steps; _sim_tick is the canonical tick counter (SimRandom keys,
# lockstep scheduling). Session-only, not persisted. In single-player the
# driver's realtime accumulator advances it (dropping time past the
# spiral-of-death cap, so it is a local free-running clock); under lockstep the
# barrier does, which makes it the shared clock.
const SIM_DT: float = 1.0 / 30.0
var _sim_tick: int = 0

# Sector sim driver (campaign multiplayer §11.2/§11.3, scripts/sim/
# SectorSimDriver.gd). Owns the global tick order over every live sector's
# TacticalView instance: commands → each instance in sector order → strategic
# round. Created lazily by the first instance (which becomes the HOST — visible,
# takes input, pumps the driver from _process); further live sectors are
# hidden sibling instances it spawns. Null until first needed.
var _driver = null   # SectorSimDriver — untyped for cold-boot class-cache safety
# HIDDEN instance: a live sector this client simulates but does not show. It
# draws nothing, takes no input, and emits no notifs / sounds / overlays /
# war-tick chips. FEEDBACK-ONLY, like _local_team — the sim must never branch on
# it, because which sector is hidden differs per client.
var _hidden: bool = false
# Sector a driver-spawned instance boots into (overrides GameManager's current
# sector, which is the LOCAL player's). -1 = the host's normal boot.
var _host_sector_idx: int = -1

# LockstepEngine autoload (multiplayer Phase 1, Agent #2). Null-guarded so SP runs
# (and any build without the autoload) behave exactly as before. When a match is
# active (`_lockstep.active`), the engine — not the local accumulator — drives tick
# advancement via try_advance(); commands route through it for input-delay
# scheduling + broadcast. See scripts/net/LockstepEngine.gd.
@onready var _lockstep: Node = get_node_or_null("/root/LockstepEngine")

# Determinism salts (multiplayer Phase 1, Agent #3). Distinct per-purpose salts
# folded into SimRandom keys so two rolls that share the same (tick, ids) tuple
# (e.g. the cannon hit gate and the damage roll on the same shot) draw from
# independent streams instead of correlating. Arbitrary fixed integers — only
# their distinctness and stability across builds matters for lockstep.
const _SALT_CANNON_HIT: int    = 0x4849_5400      # "HIT"  — cannon hit gate
const _SALT_CANNON_DMG: int    = 0x444D_4700      # "DMG"  — damage roll (cannon)
const _SALT_CANNON_MISS: int   = 0x4D49_5353      # "MISS" — cannon miss lateral jitter
const _SALT_ACE_CRIT: int      = 0x4143_4500      # "ACE"  — ACE crit roll
const _SALT_PROJ_DMG: int      = 0x5044_4D47      # "PDMG" — damage roll (projectile impact)
const _SALT_PROJ_EVADE: int    = 0x4556_4144      # "EVAD" — missile/torpedo evasion
const _SALT_PD_INTERCEPT: int  = 0x5044_4943      # "PDIC" — PD-bubble intercept
const _SALT_STEALTH_ENC: int   = 0x5354_4C48      # "STLH" — stealth-encounter frame roll
const _SALT_PATROL_ANGLE: int  = 0x5054_524C      # "PTRL" — PATROL/RECON patrol_angle
# Agent #5 / #7 salts for the residual non-deterministic sites the Phase-1
# sweep handed to the owning packages (see specs/multiplayer-plan.md §3).
const _SALT_SPAWN_SCATTER: int = 0x5350_574E      # "SPWN" — wing spawn scatter
const _SALT_RESUPPLY: int      = 0x5253_5550      # "RSUP" — resupply transport + interceptor
const _SALT_JUMP_POINTS: int   = 0x4A504E54      # "JPNT" — ambient jump-point count
const _SALT_DEFEND_WAVE: int   = 0x4457_4156      # "DWAV" — DEFEND wave origin / jitter
const _SALT_MISSION_BUILD: int = 0x4D42_4C44      # "MBLD" — mission-builder RNG seeds
const _SALT_ENEMY_LAUNCH: int  = 0x454C_4348      # "ELCH" — enemy hangar launch scatter
const _SALT_STEALTH_PICK: int  = 0x5350_4943      # "SPIC" — stealth-encounter JP pick
const _SALT_BASE_DOCK: int     = 0x4244_4F4B      # "BDOK" — base-dock replacement pilots
# Per-builder salts for the sector-load spawners. These ten used to seed from a
# bare `hash(_mission.target_sector_idx if _mission else <magic int>)`, which
# left out WarStateManager.campaign_seed — so the STRIKE fleet layout, the SWEEP
# ambush, the DEFEND waves and the starfield in sector N were byte-identical in
# every campaign the player ever started, and two of them shared the literal 11
# and so drew correlated streams. _sector_seed() already folds campaign_seed and
# match_seed in; these salts are what keeps the builders on separate streams.
const _SALT_AMBIENT_FLEET: int  = 0x414D_4246     # "AMBF" — ambient sector garrison
const _SALT_ENEMY_FLEET: int    = 0x454E_464C     # "ENFL" — mission enemy fleet (STRIKE &co)
const _SALT_STARFIELD: int      = 0x5354_4152     # "STAR" — backdrop starfield (render only)
const _SALT_SWEEP_AMBUSH: int   = 0x5357_5041     # "SWPA" — SWEEP nebula ambush
const _SALT_DEFEND_BUILD: int   = 0x4446_4E44     # "DFND" — DEFEND layout
const _SALT_BATTLE_BUILD: int   = 0x4254_4C45     # "BTLE" — BATTLE layout
const _SALT_RELIEVE_BUILD: int  = 0x524C_5645     # "RLVE" — RELIEVE layout
const _SALT_RELIEVE_TRIAGE: int = 0x5452_4147     # "TRAG" — RELIEVE triage roll
const _SALT_ESCORT_RESUP: int   = 0x4553_5250     # "ESRP" — ESCORT_RESUPPLY layout
const _SALT_LOGI_STRIKE: int    = 0x4C4F_4749     # "LOGI" — LOGISTIC_STRIKE layout

# Monotonic projectile id, advanced once per spawned missile/torpedo. Spawn order
# is itself a deterministic function of sim state (the _update_weapons walk over
# _units is identically ordered on every client), so this counter — and any
# SimRandom key built from it — is reproducible across lockstep peers. Mission-
# only runtime state; not persisted.
var _proj_next_id: int = 0

# Carrier In-System Jump (multiplayer Phase 1, Agent #6 — REPLACES the movement
# time-acceleration control, which was removed: it cannot exist under lockstep,
# where every client must advance the sim at the identical rate).
#
# The player designates a destination on the tactical map; the carrier spends a
# fixed, UNINTERRUPTIBLE windup and then teleports itself AND every unit it owns
# (wings, escorts — airborne or docked) to the destination, preserving each
# unit's offset relative to the carrier. Taking fire does not pause or cancel the
# channel — only the carrier's death does. The channel is visible to enemies
# (charge ring + countdown chip), so the only counter is to kill the carrier.
#
# All of this is SIM state (TUnit.insys_* below), ticked in whole SIM_DT steps and
# folded into the lockstep state hash — never local UI state. See
# specs/multiplayer-plan.md §4.
const CARRIER_INSYS_JUMP_CHANNEL: float  = 10.0   # uninterruptible windup (s)
const CARRIER_INSYS_JUMP_COOLDOWN: float = 60.0   # per-carrier recharge (s)
# Max jump reach from the carrier's position. A click past this is clamped onto
# the ring rather than rejected, so the ability never silently eats an order.
const CARRIER_INSYS_JUMP_RANGE: float    = 7000.0
# Formation offsets beyond this are collapsed onto the ring, so a wing that was
# halfway across the map doesn't rematerialise an equal distance from the
# destination (which would defeat the point of redeploying as a fleet).
const CARRIER_INSYS_JUMP_GATHER: float   = 900.0

# Fog of war — last known position of each enemy (id → {pos, facing, type})
# Per-SIDE last-known memory. _last_known_by_team[t] maps an OPPOSING unit id ->
# {pos, facing, type, last_seen}. Side-indexed, not client-indexed, so it is
# identical on every peer — wing AI navigates to last-known positions, which
# makes this sim state, not a render cache. Side 0's memory is fed by
# _visible_enemy_ids, side 1's by _visible_friendly_ids.
var _last_known_by_team: Dictionary = {0: {}, 1: {}}

# Per-SIDE array of the opposing units that side can currently see. Rebuilt once
# per tick in _update_visibility, in _units order. The id SETS above stay the
# membership test; this is the iteration surface for the per-craft target
# pickers, which would otherwise each re-resolve every id to a unit.
var _vis_units_by_team: Dictionary = {0: [], 1: []}
# Ghost-blip retention: keep last_known entries for this long after the unit
# dies so the player sees the kill register (gray '?' blip) for a beat before
# it fades. See docs/combat.md § Last-Known Tracking.
const GHOST_LINGER := 1.0

# Hit flash records {pos, ttl}
var _flashes: Array = []
var _explosions: Array = []   # [{pos, ttl, life, scale, capital, debris[]}]
var _jump_flashes: Array = [] # [{pos, ttl, life}] — F8 jump-in flash

# Active sensor pings (Scout ability). Each entry:
#   {pos: Vector2, ttl: float, life: float}
# While ttl > 0: the visual ring expands and any enemy within PING_RADIUS of
# pos is force-added to _visible_enemy_ids, regardless of fog/nebula.
var _pings: Array = []
const PING_RADIUS   := 1500.0
const PING_DURATION := 4.0

# Scout passive Ping — mission-only state. _scout_seen_capitals is the
# first-contact ledger (enemy_id → true) so the Scout pings at most once per
# capital ever. Cleared on _setup_battle / _setup_mission start.
var _scout_seen_capitals: Dictionary = {}
# Distance to RECON patrol_center under which "arrival" fires (the sweep zone
# entered for the first time on a fresh RECON order).
const SCOUT_RECON_ARRIVE_DIST := 500.0

# Heavy Fighter Dive Boost — speed multiplier and burn duration.
const DIVE_MULT     := 1.6
const DIVE_DURATION := 4.0

# Heavy Fighter passive Dive Strike (replaces [B] hotkey). When the HF is
# engaged with a visible capital outside HF_DIVE_TRIGGER_RANGE and a dive
# charge is loaded, the AI auto-fires DIVE_BOOST and commits a straight run.
# When the dive expires while still engaged, hf_dive_armed flips into a
# HF_EXTEND_DURATION-second perpendicular extend (climb-out) before
# reacquiring — separating the alpha-strike from the messy follow-on.
const HF_DIVE_TRIGGER_RANGE := 700.0
const HF_EXTEND_DURATION    := 2.0

# Stealth Fighter Cloak — duration in seconds. While active the wing is
# untargetable by enemy fire and missiles already in flight lose their lock.
# Firing any weapon while cloaked stamps cloak_decloak_until forward by
# CLOAK_DECLOAK_DURATION seconds, exposing the wing during that window before
# it re-cloaks (assuming cloak_until hasn't expired).
const CLOAK_DURATION         := 4.0
const CLOAK_DECLOAK_DURATION := 1.0

# Enemy Frigate Phantom Veil — passive, hull-triggered, once per life.
# When an enemy frigate's hull crosses below PHANTOM_VEIL_THRESHOLD for the
# first time, it cloaks for PHANTOM_VEIL_DURATION seconds and gains a speed
# boost (PHANTOM_VEIL_SPEED_MUL) for the duration. Reuses cloak_until /
# cloak_decloak_until / speed_mul — every existing cloak gate (target
# acquisition, fog visibility, missile homing, drawing) just works.
# Decloak-on-fire applies the same way as the player Stealth Fighter.
const PHANTOM_VEIL_THRESHOLD := 0.40
const PHANTOM_VEIL_DURATION  := 5.0
const PHANTOM_VEIL_SPEED_MUL := 1.4

# CARRIER_STRIKE primary-carrier jump-out timer. When the primary enemy
# carrier first drops below CARRIER_JUMP_THRESHOLD hull, it begins charging
# its hyperspace drive — if not destroyed within CARRIER_JUMP_DURATION
# seconds the mission resolves as partial success (carrier escapes).
const CARRIER_JUMP_THRESHOLD := 0.40
const CARRIER_JUMP_DURATION  := 50.0
# Jump-out countdown freezes while the carrier took damage within this many
# seconds (sustained fire holds the window open — see _tick_carrier_strike_jump_out).
const CARRIER_JUMP_FIRE_GRACE := 1.5

# CARRIER_STRIKE reinforcement-wave schedule — SECONDS AFTER FIRST CONTACT
# (Mechanism A), not seconds after sector-load: on the 8x map the approach
# cruise would otherwise spend both waves before the player engages. At each
# entry, spawn a small enemy reinforcement (1 destroyer + 2 frigates) on a
# flank offset from the player cluster so it threatens the brawl.
const CARRIER_STRIKE_REINFORCEMENT_TIMES: Array[float] = [45.0, 120.0]

# STRIKE mission posture / escape mechanic. See docs/mission-types.md
# § Mission Types #5.
const STRIKE_WITHDRAW_SPEED_MUL  := 1.35  # runner is a real threat once it starts
const STRIKE_ESCAPE_HULL         := 0.25  # kill window isn't razor-thin on the open map
const STRIKE_JUMP_OUT_X          := 285.0   # distance from far edge → escape
# WITHDRAWING / REPAIRING activate on first contact (Mechanism A), not at spawn:
# the runner holds station until a player unit closes within this radius, then
# bolts; the repairer's self-repair likewise starts on contact (so the long
# approach can't heal it to full). The 220 px detect_range is too small to gate on.
const STRIKE_CONTACT_RADIUS      := 2500.0

# Frigate Point-Defense Surge — duration and CD multiplier. While active every
# hardpoint cycles at CAP_SURGE_CD_MUL of base cd_max (lower = faster) and the
# omni missile rack force-fires at any in-range target.
const CAP_SURGE_DURATION := 5.0
const CAP_SURGE_CD_MUL   := 0.4

# Cruiser Siege Mode — anchor in place for CAP_SIEGE_DURATION, with weapon
# range scaled by CAP_SIEGE_RANGE_MUL, damage by CAP_SIEGE_DAMAGE_MUL, and
# cooldowns by CAP_SIEGE_CD_MUL. The cruiser cannot move while sieging.
const CAP_SIEGE_DURATION   := 8.0
const CAP_SIEGE_RANGE_MUL  := 1.4
const CAP_SIEGE_DAMAGE_MUL := 1.5
const CAP_SIEGE_CD_MUL     := 0.6

# Passive Siege Mode auto-trigger — minimum count of capital targets (or the
# primary mission target) inside the siege envelope before the AI commits its
# 8s anchored bombardment window.
const CRUISER_SIEGE_TARGET_THRESHOLD := 2

# Frigate passive Point-Defense Surge auto-trigger thresholds.
#   Trigger A — enemy missile saturation: FRIGATE_SURGE_MISSILE_THRESHOLD
#     enemy missiles tracking any friendly capital sit within
#     FRIGATE_SURGE_MISSILE_RADIUS px of the frigate.
#   Trigger B — fighter swarm: FRIGATE_SURGE_FIGHTER_THRESHOLD enemy
#     fighters/HFs sit within FRIGATE_SURGE_FIGHTER_RADIUS px.
const FRIGATE_SURGE_MISSILE_THRESHOLD := 3
const FRIGATE_SURGE_MISSILE_RADIUS    := 700.0
const FRIGATE_SURGE_FIGHTER_THRESHOLD := 2
const FRIGATE_SURGE_FIGHTER_RADIUS    := 500.0
# Frigate picket — distance ahead of the carrier on the threat-vector slot.
const FRIGATE_PICKET_DISTANCE         := 280.0

# Stealth Fighter passive Dagger Run cloak window — pop cloak when an engaged
# capital target sits between MIN and MAX px (the approach window where cloak
# delivers the most value). Closer than MIN we're already committed; farther
# than MAX wastes most of the 4s duration before the strike lands.
const STEALTH_CLOAK_TRIGGER_MIN := 700.0
const STEALTH_CLOAK_TRIGGER_MAX := 1200.0

# Gunship passive Flak Cloud — saturation triggers. The B-17 gunner pulls his
# own trigger when the swarm closes:
#   A. enemy swarm — at least GUNSHIP_FLAK_ENEMY_THRESHOLD visible enemies
#      (any class) sit within GUNSHIP_FLAK_ENEMY_RADIUS px of the gunship.
#   B. inbound missile — at least one enemy missile sits within
#      GUNSHIP_FLAK_MISSILE_RADIUS px of the gunship or its protectee.
# AUTO-FLAK stance gates the auto-fire (default ON; flip via [V] to hold).
const GUNSHIP_FLAK_ENEMY_THRESHOLD := 3
const GUNSHIP_FLAK_ENEMY_RADIUS    := 500.0
const GUNSHIP_FLAK_MISSILE_RADIUS  := 250.0
# Anchored Screen — when a protectee (player carrier, NPC capital, Bomber,
# Heavy Fighter) sits inside SCREEN_RADIUS, the gunship orbits at ORBIT_RADIUS
# instead of pursuing distant threats. Omni cannons project regardless.
const GUNSHIP_SCREEN_RADIUS        := 400.0
const GUNSHIP_SCREEN_ORBIT_RADIUS  := 180.0

# Fighter passive Split-S — reflex evasion. Two trigger gates:
#   A. missile threat — an enemy missile homing on this craft sits within
#      FIGHTER_SPLITS_MISSILE_RADIUS px.
#   B. tail-chase — an enemy small craft has held the craft inside its rear
#      arc and inside FIGHTER_SPLITS_TAIL_RANGE px for >= FIGHTER_SPLITS_TAIL_S.
# While active the craft gets turn_rate × _TURN_MUL, speed_mul × _SPEED_MUL,
# and any missile tracking the craft drops its lock (cloak_until reuse).
const FIGHTER_SPLITS_DURATION       := 2.5
const FIGHTER_SPLITS_TURN_MUL       := 2.5
const FIGHTER_SPLITS_SPEED_MUL      := 1.25
const FIGHTER_SPLITS_MISSILE_RADIUS := 250.0
const FIGHTER_SPLITS_TAIL_RANGE     := 300.0
const FIGHTER_SPLITS_TAIL_S         := 1.5
# Hysteresis: minimum seconds between Split-S fires on the same wing. Without
# this an enemy fighter under sustained missile fire would strobe Split-S after
# each boost decays.
const FIGHTER_SPLITS_COOLDOWN       := 5.0
const FIGHTER_REAR_ARC_HALF         := PI / 2.0   # 90° rear cone

# Map hazards — nebulas (sensor obscurer, both teams) and asteroid fields
# (impassable to capitals, traversable by small craft). Mission-only state.
# Schema:
#   Nebula:        {kind: "nebula",   center: Vector2, radius: float, blobs: Array}
#                  blobs := [{off: Vector2, r: float}]  (overlapping circle union)
#   AsteroidField: {kind: "asteroid", center: Vector2, radius: float, rocks: Array}
#                  rocks := [{off: Vector2, r: float}]  (individual asteroid blips)
var _hazards: Array = []
var _asteroid_hazards: Array = []   # cached subset of _hazards (kind == "asteroid"); rebuilt at _spawn_hazards

# Galactic background — procedural starfield + galaxies, generated once per
# mission, seeded from target_sector_idx (stable across save/load, varies by
# sector). Mission-only state, not persisted. See
# `Frontier Carrier Command Background.html` for the visual mockup.
# _starfield: 3 parallax layers
#   layer := {p: float, stars: Array[Dictionary]}
#     star := {pos: Vector2, r: float, col: Color, twinkle: float}
#       twinkle phase (0..TAU) is per-star; near-layer stars modulate alpha by
#       _pulse + twinkle, deeper layers ignore it.
# _galaxies: Array of {pos: Vector2, rx: float, ry: float, rot: float, tint: Color}
const _STARFIELD_PARALLAX := [0.15, 0.45, 0.75]
const _STARFIELD_COUNTS   := [80,   120,  80]
const _GALAXY_PARALLAX    := 0.35
var _starfield: Array = []
var _galaxies: Array  = []
var _backdrop: SpaceBackdrop = null   # painted region backdrop, made on first draw

# Spatial hash for nearest-unit queries. Rebuilt every frame in _update_visibility
# from end-of-frame positions, then queried in the next frame's AI step (the same
# 1-frame staleness already accepted by _visible_enemy_ids). Bucket size chosen so
# typical detect_range (500–1000 px) fits inside a 3×3 ring scan.
const _GRID_BUCKET := 1024
var _grid_t0: Dictionary = {}   # team 0  — Vector2i bucket → Array[TUnit]
var _grid_t1: Dictionary = {}   # team 1  — Vector2i bucket → Array[TUnit]

# Bucket cache of inbound enemy missiles + torpedoes (team == 1) for the four
# saturation-scan call sites: _try_passive_flak_cloud, _try_passive_pd_surge,
# _try_carrier_pd_curtain, _try_passive_split_s. Rebuilt at the tail of
# _advance_projectiles each frame.
var _enemy_proj_bucket: Dictionary = {}   # Vector2i → Array[Dictionary]
# Mirror bucket for team-0 (player) missiles + torpedoes. Lets enemy reactive
# passives (Split-S on enemy fighters) scan inbound friendly fire symmetrically
# without walking the full _projectiles list. Rebuilt in the same loop as
# _enemy_proj_bucket.
var _friendly_proj_bucket: Dictionary = {} # Vector2i → Array[Dictionary]

# Lazy capital-ID cache for _apply_hazard_pushback. Capitals (player carrier
# excluded) are the only units that take asteroid pushback. Rebuilding once per
# second is robust against mid-mission spawn waves (DEFEND reinforcements,
# CARRIER_STRIKE jump-ins) without instrumenting every _units[u.id] = u site.
# Dead/erased IDs are filtered at iteration time by the `id in _units` guard.
var _capital_ids: Array[int] = []
var _capital_ids_built_until: float = -1.0

# ---------------------------------------------------------------------------
# Performance profiler — F11 dumps a phase report. Lightweight, always on.
# Each phase keeps a rolling _PERF_WINDOW-frame ring of usec timings and a
# percentile/share summary is printed to the Output panel on dump.
# ---------------------------------------------------------------------------
const _PERF_WINDOW := 120
var _perf_samples: Dictionary = {}  # phase_name (String) -> Array[int] (usec)
var _perf_t0:      Dictionary = {}  # phase_name -> int (start usec)
var _perf_hud_visible: bool = false  # F3 toggles the on-screen perf overlay
const NEBULA_SENSOR_MULT  := 0.5     # detect range multiplier inside any nebula
const ASTEROID_PUSH_MARGIN := 24.0   # extra repulsion buffer outside the field rim

# Enemy capital ships destroyed during this mission (per class). Streamed back
# to WarStateManager (via _flush_pending_kills) so the sector's enemy_fleet
# decrements in real time during the engagement.
var _enemy_killed_by_class: Dictionary = {
	"frigates":         0,
	"destroyers":       0,
	"cruisers":         0,
	"support_carriers": 0,
	"carriers":         0,
}
const _ENEMY_TYPE_TO_CLASS := {
	"frigate":         "frigates",
	"destroyer":       "destroyers",
	"cruiser":         "cruisers",
	"support_carrier": "support_carriers",
	"carrier":         "carriers",
}

# RELIEVE wounded-start critical-ally pick order — heaviest hull first.
# Highest-rank ally in the spawn list is tagged is_critical_ally and starts at
# 25% hull; ties break first-spawned-wins via stable scan order.
const _RELIEVE_CRITICAL_RANK := {
	"carrier":         5,
	"support_carrier": 4,
	"cruiser":         3,
	"destroyer":       2,
	"frigate":         1,
}

# RELIEVE geometry / pacing (Hybrid pull-left + arrival-gated fail clock).
const RELIEVE_ALLY_STANDOFF  := 2200.0  # ally line offset ahead of carrier arrival
const RELIEVE_RELIEF_RANGE   := 2500.0  # carrier-to-ally distance that marks "relief reached"
const RELIEVE_GRACE_SECONDS  := 35.0    # fail clock can't trip before this (sim-time) even if unreached
const RELIEVE_PRE_ARRIVAL_DR := 0.4     # incoming-damage mult on NPC allies until relief reached
# True once the carrier has reached the relief engagement (or the grace elapsed).
# Until then the all-allies-dead fail is suppressed and allies take reduced
# damage, so the 25%-hull critical ally survives the (now short) approach.
var _relieve_relief_reached := false

# Friendly NPC capital losses during BATTLE missions — reported back via
# GameManager so the sector's friendly_fleet decrements like enemy kills do.
var _friendly_killed_by_class: Dictionary = {
	"frigates":         0,
	"destroyers":       0,
	"cruisers":         0,
	"support_carriers": 0,
	"carriers":         0,
}

# Streaming war-feedback ledgers (Part 4, decision #2). Every capital death
# recorded into _enemy_killed_by_class / _friendly_killed_by_class also appends a
# one-class delta here. A WAR_FLUSH_INTERVAL timer in _process flushes these to
# the CURRENT sector via WarStateManager.apply_mission_kills/apply_friendly_losses
# so the occupied sector thins (and can flip) mid-fight, then clears them.
# IMPORTANT: only ACTUAL deaths from _apply_damage append here — escaped/erased
# primaries (CARRIER_STRIKE jump-out, STRIKE escape) are NOT streamed (they
# decrement _enemy_killed_by_class but never appended here, so they never reach
# the war state as a kill).
var _pending_war_kills: Dictionary = {}
var _pending_war_losses: Dictionary = {}
var _war_flush_timer: float = 0.0
const WAR_FLUSH_INTERVAL := 2.0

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
# "active"   — mission objective live; per-type tickers run, _check_mission evals.
# "success"  — objective met; the end-of-mission banner shows, _end_timer counts
#              down to the debrief overlay (combat keeps running underneath).
# "failure"  — objective failed; same banner→debrief path.
# "resolved" — debrief dismissed (Part 8). The mission is OVER but the player
#              stays in the live sector — combat (AI / weapons / projectiles)
#              keeps running while ALL mission-specific tickers hard-stop.
var _mission_state := "active"  # "active" | "success" | "failure" | "resolved"
var _end_timer     := 0.0
var _end_label     := ""
# Banner colour only: did the LOCAL player's side win? _mission_state is the
# mission OWNER's outcome (sim state, identical on every client); in PvP the
# two can differ, so the end banner reads this instead. Never read by the sim.
var _end_local_won := false

var _mission: MissionData = null
# Commander (peer / owner id) whose designated mission `_mission` is (§11.9
# hazard 1). -1 = no designation adopted — _mission_owner_id() then falls back
# to the lowest-id human commander on this map. See _adopt_designated_mission.
var _mission_owner: int = -1

# Persistent-hub flow: the sector whose tactical map is currently loaded. Mirror
# of GameManager.current_sector_idx; authoritative runtime value while playing.
var _current_sector_idx: int = -1

# Ambient sector-spawn policy (Part 4). Decides which side(s) of a sector's
# garrison are painted onto the tactical map from its SectorData fleet dicts.
# AMBIENT_NONE means the active mission mints its own complete composition, so
# the ambient pass is skipped to avoid double-spawning.
enum {
	AMBIENT_FULL,           # both sides present (contested sector)
	AMBIENT_ENEMY_ONLY,     # enemy garrison only (enemy-held sector)
	AMBIENT_FRIENDLY_ONLY,  # allied garrison only (friendly-held sector)
	AMBIENT_NONE,           # mission owns the spawn — skip ambient
}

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
const WAVE_INTERVAL := 45.0   # stretched for the 8x map so the player can rotate the defence
# DEFEND geometry / pacing (Hybrid pull-left + Mechanism A first-wave gate).
const DEFEND_BASTION_AX  := 0.32   # station anchor as a fraction of WORLD_W
const DEFEND_WAVE_CEILING := 45.0  # waves arm by this _mission_time even if the carrier never closes
const DEFEND_WAVE_STANDOFF := 3600.0  # wave jump-in distance from the bastion

# DEFEND depots — 2-3 supply depots scattered near the station. Lose if
# more than half are destroyed (station death is also a fail). Boss wave
# tags one cruiser as the command target — killing it ends the mission
# in a victory immediately.
var _depot_ids: Array[int] = []
var _depot_initial_count: int = 0
var _command_target_id: int = -1

# LOGISTIC_STRIKE — enemy supply convoy crossing the sector. Mission succeeds
# when every transport is destroyed; fails if every transport jumps out. The
# transports (team 1) move in a line toward the right-side jump-out point and
# despawn (counted as escaped) when they reach it.
var _logistic_transport_ids: Array[int] = []
var _logistic_escaped: int = 0

# ESCORT_RESUPPLY — friendly convoy of 3 transports running for the destination
# jump point under hostile screen. Mission resolves into a tiered outcome based
# on how many transports survive. Each transport is tracked individually; on
# reaching the destination it counts as "delivered" (despawn + flash); when
# destroyed in flight it counts as "lost". When delivered + lost == 3 the
# mission ends and outcome_tier on MissionData is set to delivered count.
var _resupply_transport_ids: Array[int] = []
var _resupply_delivered: int = 0
const RESUPPLY_CONVOY_SIZE := 3
const RESUPPLY_LANE_END_FRAC := 0.42   # convoy destination as a fraction of WORLD_W (shortened lane)

# INTERCEPT — enemy frigate probe heading for the friendly border. Each frigate
# spawns with ai_state == "probe" and steers toward a left-edge waypoint while
# ignoring the player; if a friendly enters detect_range it flips aggressive.
# A frigate that crosses the waypoint within INTERCEPT_ESCAPE_DIST counts as
# escaped (despawned, intel leaked). Outcome tier in _check_mission():
#   3 — every probe destroyed, zero escapes (clean sweep, +1 frigate to border)
#   1 — every probe destroyed but some escaped (partial)
#   0 — half or more escaped (failure)
var _intercept_initial: int = 0
var _intercept_escaped: int = 0
var _intercept_border_sector: int = -1
var _intercept_outcome_tier: int = -1
# Probes killed forward (x > WORLD_W*0.5) — gates the tier-3 reinforcement bonus
# so forward-deploying (committing wings to intercept mid-map) is rewarded over
# passively camping the goal line. Reset per sector load.
var _intercept_forward_kills: int = 0
const INTERCEPT_ESCAPE_DIST := 100.0

# RECON scan nodes — array of dicts {center, radius, progress, done}
var _scan_nodes: Array = []
var _scan_done:  bool  = false
const SCAN_NODE_DURATION := 4.0  # per-node hold time; total ≈ 12s serial
const SCAN_NODE_RADIUS   := 200.0
const SEARCH_REPATH_INTERVAL := 8.0  # hunter ai_state repath cadence

# Encounter / jump points
var _jump_points: Array = []   # Array[Vector2]
var _encounter_timer: float = 0.0

# Travel jump points (Part 2) — one per adjacent sector of the current sector,
# placed on the tactical-map edge by strategic bearing. Distinct from
# _jump_points (enemy-wave spawn origins) and the travel jump points (_travel_jps).
# Each entry: {pos: Vector2, neighbor_idx: int}. Mission-only; rebuilt on every
# sector load in _spawn_sector_contents.
var _travel_jps: Array = []
const TRAVEL_JP_RADIUS := 90.0
const JUMP_FUEL_COST := 0.10
var _btn_jump   := Rect2()
var _jump_hover := false
var _jumping: bool = false
# Carrier In-System Jump chip (Agent #6) — occupies the NAV-cluster slot the
# removed TIME-acceleration chip used to hold. Clicking it ARMS the ability; the
# next left-click on empty world space picks the destination and issues the
# networked CARRIER_JUMP command. Esc (or clicking the chip again) disarms.
var _btn_insysjump := Rect2()
var _insysjump_hover := false
# Local UI state only — armed-ness is NOT sim state (each client arms its own
# ability independently; only the issued command crosses the wire).
var _insysjump_armed: bool = false

# ---------------------------------------------------------------------------
# Overlay manager (Part 10). One overlay open at a time. The hosted node is
# parented under a child CanvasLayer (layer 50, below Main's fade layer 100)
# so existing Node2D / Control screens (WarMapDisplay / LoadoutScreen /
# DebriefScreen) draw their own full-screen UI on top of a dim scrim — no
# procedural rewrite (cross-cutting decision #4). Opening forces the sim to
# pause; closing restores the prior pause state. Esc closes; while open, all
# world input (selection / camera / zoom / rosette) is captured.
enum OverlayKind { NONE, STRATEGIC, SHOP, DRYDOCK, DEBRIEF }
var _overlay_kind: int = OverlayKind.NONE
var _overlay_layer: CanvasLayer = null
var _was_paused_before_overlay := false
var _btn_strategic := Rect2()
var _strategic_hover := false

# ---------------------------------------------------------------------------
# Sector base, shop & drydock (Part 6). A sector holds ONE base: the one
# belonging to the side that controls it (§11.9 hazard 7 — side 1 used to have
# none). A commander docks by parking its own carrier within DOCK_RADIUS of
# _base_pos, and only if _base_side is ITS side. Docking heals wings for free
# (replenish_roster_at_base, once per dock per commander via the
# _docked_at_base edge flags); the carrier HULL is repaired only via the
# DRYDOCK action, which costs war ticks (decision #7). SHOP and DRYDOCK context
# buttons enable only while docked.
#
# Both fields are derived in _spawn_sector_base from the sector's control
# value alone — synchronized war state, never _local_team — so every client
# agrees on where (and whose) the base is. The base is NOT a TUnit: it mints no
# id and never enters _units, so it cannot perturb the spawn-order id
# assignment that commands address units by. Keep it that way.
var _base_pos: Vector2 = Vector2.ZERO
# Strategic side owning _base_pos: 0 friendly, 1 enemy, -1 when the sector is
# CONTESTED and neither side has a base here.
var _base_side: int = -1
# Distance in from the owning side's map edge. Mirrored for side 1, so both
# bases sit the same distance outboard of their own carrier arrival lane
# (_carrier_spawn_anchor, 1415) and inside the hazard-free spawn corridor.
const BASE_EDGE_INSET := 900.0
const DOCK_RADIUS := 90.0
# Per-commander dock edge flags: pid -> true while that commander's carrier is
# parked at the base this dock (one free wing replenish per dock, per commander).
var _docked_at_base: Dictionary = {}
var _btn_shop    := Rect2()
var _shop_hover  := false
var _btn_drydock := Rect2()
var _drydock_hover := false

# Jump FX (Part 10) — world-anchored hyperspace burst transient, ticked via
# _decay_ttl_list and drawn in _draw_world. Each entry:
#   {pos: Vector2, ttl: float, life: float, kind: String}  kind="arrival"/"departure"
# Streak geometry mirrors JumpTransition; see _draw_jump_fx.
var _jump_fx: Array = []
const JUMP_FX_LIFE := 0.7

# War-tick feedback chips (Part 10). Each entry:
#   {msg: String, ttl: float, life: float, col: Color}
# Sector control flips are buffered during a tick and flushed into a chip stack
# when war_advanced fires. Capped so a multi-flip tick doesn't flood the HUD.
var _wartick_chips: Array = []
var _wartick_pending_flips: Array = []   # buffered [{idx, control}] within a tick
const WARTICK_CHIP_LIFE := 4.5
const WARTICK_CHIP_MAX_VISIBLE := 6      # buffer cap (oldest discarded past this)
const WARTICK_CHIP_VISIBLE := 4          # on-screen draw cap before "+N MORE" rollup
const WARTICK_FLIP_CHIPS := 3            # explicit per-sector flips before "+N more"

# CARRIER_STRIKE reinforcement progress — index into
# CARRIER_STRIKE_REINFORCEMENT_TIMES; advances each time a wave fires.
# Mission-only; not persisted.
var _carrier_strike_reinforce_idx: int = 0

# General notification (wave incoming, encounter, etc.)
var _notif_msg: String = ""
var _notif_ttl: float  = 0.0

# ---------------------------------------------------------------------------
# Resupply state
# Per-commander supply runs (§11.9 hazard 3): pid -> {"transport": int unit id,
# "done": bool}. One call per commander per sector visit; the transport is
# stamped with the caller's owner id and docks with THAT commander's carrier.
var _resupply_runs: Dictionary = {}
var _btn_resupply     := Rect2()
var _resupply_hover   := false
var _resupply_msg     := ""
var _resupply_msg_ttl := 0.0

# Abandoning a designated mission is a tactical withdrawal — a non-success
# outcome that still grants 50% of the per-kill score (RETREAT_SCORE_MULT). It
# is triggered by jumping out via a normal travel jump point (_begin_jump); the
# old dedicated exit jump node + RETREAT button were removed. `_retreated` flags
# the withdrawal so _resolve_mission_consequences applies the consolation.
var _retreated: bool = false
const RETREAT_SCORE_MULT := 0.5

# Per-class score awarded for capital kills (used on retreat for partial
# credit). Mission-success score is unchanged: 100 * difficulty.
const KILL_SCORE := {
	"frigates":          10,
	"destroyers":        25,
	"cruisers":          60,
	"support_carriers":  80,
	"carriers":         150,
}

# Inspected enemy (right-click info tooltip)
var _inspect_id := -1

# §16 Order rosette — opened by right-clicking on a selected friendly wing
var _rosette_open    := false
var _rosette_center  := Vector2.ZERO   # screen-space anchor
var _rosette_wing_id := -1
var _rosette_hover   := -1             # slice index, or -1 for none

# Fog of war — enemy IDs currently detected by a friendly unit
var _visible_enemy_ids: Dictionary = {}
# Symmetric fog: friendly IDs currently detected by an enemy unit. Built in the
# same pass as _visible_enemy_ids — see _update_visibility. Cloaked friendlies
# (Stealth Fighter) are excluded mirroring the enemy-cloak gate.
var _visible_friendly_ids: Dictionary = {}

# Enemy-AI tuning dictionary, frozen at mission start from the war state's
# supply_tier. Single read site for tier-varying knobs so a future balance
# pass can dial without touching behavior code. Keys today are charge-grant
# counts (the only tier-varying number); RTB thresholds, focus cadence, and
# Split-S cooldown stay as named global consts since they don't currently
# vary by tier. Add keys here when a future knob needs the tier ladder.
var _ai_tuning: Dictionary = {}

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
# Performance profiler helpers (see _PERF_WINDOW above for ring size).
# ---------------------------------------------------------------------------

func _perf_begin(phase: String) -> void:
	_perf_t0[phase] = Time.get_ticks_usec()


func _perf_end(phase: String) -> void:
	var t1: int = Time.get_ticks_usec()
	var dt: int = t1 - int(_perf_t0.get(phase, t1))
	var arr: Array = _perf_samples.get(phase, [])
	arr.append(dt)
	if arr.size() > _PERF_WINDOW:
		arr.pop_front()
	_perf_samples[phase] = arr


func _perf_mean_us(phase: String) -> float:
	var arr: Array = _perf_samples.get(phase, [])
	if arr.is_empty():
		return 0.0
	var sum := 0
	for v in arr:
		sum += int(v)
	return float(sum) / float(arr.size())


func _draw_perf_hud(font: Font) -> void:
	# F3 overlay — fixed bottom-left, two compact lines. Live rolling means.
	# Drawn last in _draw_hud so the overlay's own draw cost is excluded from
	# the draw_hud measurement.
	if not _perf_hud_visible:
		return
	var compute_phases: Array = ["ai_friendly", "ai_enemy", "hazard", "weapons",
		"projectiles", "fog", "dock_repair", "mission"]
	var draw_phases: Array = ["draw_hazards", "draw_units", "draw_ghosts",
		"draw_detect_arcs", "draw_trails", "draw_projectiles", "draw_effects",
		"draw_hud", "draw_minimap"]
	var line1 := "P "
	for ph: String in compute_phases:
		line1 += "%s %.1f " % [ph.substr(0, 4), _perf_mean_us(ph) / 1000.0]
	var line2 := "D "
	for ph: String in draw_phases:
		var tag: String = ph.replace("draw_", "")
		line2 += "%s %.1f " % [tag.substr(0, 4), _perf_mean_us(ph) / 1000.0]
	var total_us: float = _perf_mean_us("process_total") + _perf_mean_us("draw_total")
	var total_ms: float = total_us / 1000.0
	var fps: float = (1000.0 / total_ms) if total_ms > 0.0 else 0.0
	var line3 := "TOT %.2f ms (%.1f fps) units=%d proj=%d zoom=%.3f" \
		% [total_ms, fps, _units.size(), _projectiles.size(), cam_zoom]
	var bg_h: float = 44.0
	var y0: float = 720.0 - bg_h - 6.0
	draw_rect(Rect2(4, y0, 1100, bg_h), Color(0, 0, 0, 0.55))
	draw_string(font, Vector2(8, y0 + 12),  line1, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
	draw_string(font, Vector2(8, y0 + 24),  line2, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
	draw_string(font, Vector2(8, y0 + 38),  line3, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)


func _perf_dump() -> void:
	if _perf_samples.is_empty():
		print("[PERF] no samples yet")
		return
	# Stable phase order: roughly mirroring the per-frame call order.
	var order: Array = [
		"process_total",
		"  ai_friendly",
		"  ai_enemy",
		"  hazard",
		"  weapons",
		"  projectiles",
		"  dock_repair",
		"  mission",
		"  fog",
		"draw_total",
		"  draw_world",
		"    draw_grid",
		"    draw_hazards",
		"    draw_overlays",
		"    draw_detect_arcs",
		"    draw_trails",
		"    draw_units",
		"    draw_ghosts",
		"    draw_projectiles",
		"    draw_effects",
		"  draw_hud",
		"  draw_minimap",
	]
	# Anything sampled but absent from the fixed order is appended rather than
	# dropped. Silently discarding unknown phases makes ad-hoc instrumentation
	# look like it measured nothing, which costs more time than the ordering
	# saves. Extras are prefixed so they read as additions to the tree.
	var known: Dictionary = {}
	for ph: String in order:
		known[ph.strip_edges()] = true
	var extra: Array = []
	for key: String in _perf_samples.keys():
		if not known.has(key):
			extra.append("  * " + key)
	extra.sort()
	order.append_array(extra)

	var total_mean := 0.0
	var rows: Array = []
	for ph: String in order:
		var key: String = ph.strip_edges().trim_prefix("* ")
		if not _perf_samples.has(key):
			continue
		var arr: Array = _perf_samples[key]
		if arr.is_empty():
			continue
		var s: Array = arr.duplicate()
		s.sort()
		var n := s.size()
		var sum := 0
		for v in s:
			sum += int(v)
		var mean := float(sum) / float(n)
		var p50 := int(s[n / 2])
		var p95 := int(s[mini(n - 1, int(n * 0.95))])
		var mx  := int(s[n - 1])
		rows.append([ph, mean, p50, p95, mx])
		# Only top-level rows (no leading spaces) feed the share total — sub-
		# phases nest inside process_total / draw_total and would double-count.
		if not ph.begins_with("  "):
			total_mean += mean
	var n_units: int = _units.size()
	var n_proj: int = _projectiles.size()
	print("\n[PERF] window=%d frames units=%d projectiles=%d zoom=%.3f" \
		% [_PERF_WINDOW, n_units, n_proj, cam_zoom])
	print("  PHASE                  mean    p50    p95    max      %")
	for row in rows:
		var pct: float = 0.0
		if total_mean > 0.0 and not String(row[0]).begins_with("  "):
			pct = (float(row[1]) / total_mean) * 100.0
		var pct_s: String = "%5.1f" % pct if pct > 0.0 else "    -"
		print("  %-22s %5.0f  %5d  %5d  %5d   %s" \
			% [String(row[0]), float(row[1]), int(row[2]), int(row[3]), int(row[4]), pct_s])
	print("  TOTAL mean (process+draw): %.0f us  (60 fps budget = 16667 us)" \
		% total_mean)


# ---------------------------------------------------------------------------
# _ready
# ---------------------------------------------------------------------------

func _ready() -> void:
	# Persistent-hub flow: the carrier boots into its current sector. Adopt the
	# designated mission ONLY when standing in its target sector; otherwise this
	# is an ambient sector and Part 4 (_spawn_sector_fleets) spawns its garrison
	# from the sector's own fleet dicts — _mission stays null.
	_current_sector_idx = GameManager.current_sector_idx
	if _host_sector_idx >= 0:
		_current_sector_idx = _host_sector_idx
	if _current_sector_idx < 0:
		_current_sector_idx = WarStateManager.hq_index()
	_mission = null
	_mission_owner = -1
	# Per-commander pick (§11.9 hazard 1) — see _adopt_designated_mission.
	if not _adopt_designated_mission(_current_sector_idx) \
			and GameManager.current_mission != null:
		# Legacy single-mission entry path (and standalone runs that pre-set it).
		_mission = GameManager.current_mission
		_mission_owner = GameManager.local_peer_id
	# Standalone fallback (no campaign loaded) — keep TacticalView runnable solo.
	if _mission == null and WarStateManager.sectors.is_empty():
		_mission = MissionGenerator.generate_mission()
		_mission_owner = GameManager.local_peer_id
		_current_sector_idx = _mission.target_sector_idx
	_ai_tuning = _enemy_ai_tuning(_enemy_tuning_tier())
	# War-tick feedback (Part 10) — buffer control flips during a tick and flush
	# them into the chip stack when the tick completes.
	if not WarStateManager.sector_control_changed.is_connected(_on_sector_control_changed):
		WarStateManager.sector_control_changed.connect(_on_sector_control_changed)
	if not WarStateManager.war_advanced.is_connected(_on_war_advanced):
		WarStateManager.war_advanced.connect(_on_war_advanced)
	# Net lifecycle (Agent #8) — surface a dropped peer / lost host as a banner
	# instead of letting the match silently freeze at the barrier.
	if not NetManager.peer_dropped.is_connected(_on_net_peer_dropped):
		NetManager.peer_dropped.connect(_on_net_peer_dropped)
	if not NetManager.match_ended.is_connected(_on_net_match_ended):
		NetManager.match_ended.connect(_on_net_match_ended)
	_spawn_all()
	_boot_campaign_instances()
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
	_perf_begin("process_total")
	_pulse = fmod(_pulse + delta * 2.0, TAU)

	# Camera pan from held keys (allowed while paused, but suppressed while an
	# overlay owns the screen — overlays freeze the sim AND the camera).
	if not _overlay_active():
		var pd := _pan_dir()
		if pd != Vector2.ZERO:
			cam_pos += pd * PAN_SPEED * delta / cam_zoom

	# Pause and overlays freeze the sim — but ONLY in single-player. Under
	# lockstep a frozen peer stops reporting to the tick barrier, which freezes
	# the simulation for every other client (they just see WAITING FOR
	# PLAYERS…). Pause and the overlay buttons are already suppressed in a
	# match; this is the backstop that guarantees no future overlay can strand
	# the barrier by accident. Camera / _pulse above still run either way.
	var mp_live: bool = _lockstep != null and _lockstep.active
	if not mp_live and (_paused or _overlay_active()):
		queue_redraw()
		_perf_end("process_total")
		return

	if _lockstep != null and _lockstep.active:
		# Multiplayer: the LockstepEngine gates and drives tick advancement. The
		# local accumulator does NOT step the sim here — the barrier may stall (when
		# a peer's input is missing) and must not be papered over by local stepping.
		# try_advance() applies queued commands in deterministic order + steps the
		# sim for every fully-confirmed tick (capped per call), and exchanges the
		# periodic state hash. drive() first reports the local peer ready for the
		# next ticks so the barrier completes when no local command was issued,
		# and paces advancement to SIM_DT of wall-clock time (not one tick per
		# frame). Track barrier stalls so the HUD can say WHY the world is frozen
		# (Agent #8) — a stalled lockstep looks exactly like a hung game
		# otherwise. One or two stalled frames is ordinary jitter. A frame that
		# simply owes no tick yet (fps > 30) is not a stall.
		# The engine drives the sector driver, not this view, so one confirmed
		# tick steps every live sector (§11.3) and the exchanged hash covers all.
		_lockstep.drive(_get_driver(), delta)
		if _lockstep.is_stalled():
			_lockstep_stall_frames += 1
		else:
			_lockstep_stall_frames = 0
	else:
		# Single-player: the driver's fixed-timestep accumulator (multiplayer Phase
		# 0 seam) — whole SIM_DT steps, capped per frame; render every frame.
		_get_driver().advance_realtime(delta)

	queue_redraw()
	_perf_end("process_total")


# One fixed simulation step. All gameplay mutation lives here so the sim only ever
# advances in whole SIM_DT increments (lockstep requirement). _sim_tick is the
# canonical tick counter consumed by SimRandom keys and the lockstep engine.
func _sim_step() -> void:
	_sim_tick += 1
	var delta := SIM_DT

	# The sector's sim clock. It runs whatever the mission state: the sector
	# persists after its mission resolves and combat goes on, so every
	# `*_until > _mission_time` gate and timed cache must keep expiring (it used
	# to freeze outside "active"). It still restarts at 0 on sector arrival
	# (travel), which is also where a designated mission is adopted, so
	# absolute mission timers (DEFEND_WAVE_CEILING, RELIEVE_GRACE_SECONDS, the
	# T+ readout) still read time since the mission's sector was entered.
	_mission_time += delta

	# The real-time strategic clock (StrategicConductor round every
	# STRATEGIC_TICK_INTERVAL ticks + the co-location sync) runs ONCE per global
	# tick in SectorSimDriver.sim_step_once, after every live sector has stepped
	# — not here, or K live sectors would advance the war K times.

	# Bot-commander decision pass (M4). Runs BEFORE the movement loops so the
	# orders/launches a bot issues this tick take effect this tick. Commands are
	# applied DIRECTLY via _apply_command — NOT submit() — because every lockstep
	# peer runs this identically; broadcasting would double-apply. Cadence is
	# gated purely on _sim_tick (deterministic).
	if TacticalBotControllerScript.should_decide(_sim_tick):
		_run_bot_controllers()

	# Expire any active speed boost whose burn window has elapsed. Used by
	# the Heavy Fighter Dive Boost and the enemy Frigate Phantom Veil — both
	# stash their reset deadline in dive_until.
	for unit: TUnit in _units.values():
		if unit.speed_mul > 1.0 and unit.dive_until > 0.0 and _mission_time >= unit.dive_until:
			unit.speed_mul = 1.0
			unit.dive_until = -1.0
		# Fighter Split-S decay — restore baseline speed and turn_rate when the
		# 2.5 s window expires. Stamped by _try_passive_split_s.
		if unit.splits_until > 0.0 and _mission_time >= unit.splits_until:
			unit.splits_until = -1.0
			unit.speed_mul = 1.0
			unit.turn_rate = unit.turn_rate / FIGHTER_SPLITS_TURN_MUL

	# HOOK on_tick — every faction with a unit in this view, ascending id.
	for f: int in _active_factions:
		FactionHulls.handler(f).on_tick(self, delta)

	# Carrier In-System Jump channel / cooldown (Agent #6). Ticked before movement
	# so a jump that completes this tick teleports BEFORE the fleet steers from
	# its old position — otherwise the arrival formation inherits a stale heading
	# correction computed against the origin.
	_tick_insys_jumps(delta)

	# Side-ordered movement (team 0 then team 1) is preserved exactly — the sim's
	# per-tick ordering is observable, so it must not drift. What changed for
	# multiplayer (Agent #5) is the team-1 branch: a HUMAN carrier can sit on
	# team 1 in PvP and must run the player order state machine, not the enemy
	# AI. Control, not side, picks the state machine. Single-player has no
	# ai_controlled == false unit on team 1, so this is a no-op there.
	_perf_begin("ai_friendly")
	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked or unit.team != 0:
			continue
		_move_friendly(unit, delta)
		unit.push_trail()
	_perf_end("ai_friendly")

	_perf_begin("ai_enemy")
	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked or unit.team != 1:
			continue
		if unit.ai_controlled:
			_move_enemy(unit, delta)
		else:
			_move_friendly(unit, delta)
		unit.push_trail()
	_perf_end("ai_enemy")

	_perf_begin("hazard")
	_apply_hazard_pushback(delta)
	_perf_end("hazard")

	_perf_begin("weapons")
	_update_weapons(delta)
	_perf_end("weapons")
	_perf_begin("projectiles")
	_advance_projectiles(delta)
	_perf_end("projectiles")

	# Streaming war feedback (Part 4): periodically settle capital deaths into the
	# current sector so it thins / flips mid-fight. Runs only while unpaused (we
	# returned early above on _paused).
	_war_flush_timer += delta
	if _war_flush_timer >= WAR_FLUSH_INTERVAL:
		_war_flush_timer = 0.0
		if not _pending_war_kills.is_empty() or not _pending_war_losses.is_empty():
			_flush_pending_kills()

	# Decay timed visual effects — single backwards pass per list,
	# decrement-then-remove to avoid the per-frame .filter() allocation.
	_decay_ttl_list(_tracers, delta)
	_decay_ttl_list(_flashes, delta)
	_decay_ttl_list(_explosions, delta)
	_decay_ttl_list(_jump_flashes, delta)
	_decay_ttl_list(_jump_fx, delta)
	_decay_ttl_list(_pings, delta)
	_decay_ttl_list(_wartick_chips, delta)

	# Decay carrier hit flash
	if _carrier_hit_flash > 0.0:
		_carrier_hit_flash = maxf(0.0, _carrier_hit_flash - delta * 1.8)

	# DEFEND wave timer — mission-only ticker; hard-stops once the mission
	# resolves so a dismissed-debrief player isn't fed fresh DEFEND waves.
	# Mechanism A: the first wave is gated on the carrier reaching the bastion
	# (_mission_engaged_time, set by _mission_contact's station test) so the 8x-map
	# approach doesn't burn waves before the player arrives — with a wall-clock
	# ceiling so a player who never closes is still eventually pressured.
	if _mission_state == "active" and not _all_waves_spawned and not _wave_data.is_empty():
		if _mission_engaged_time >= 0.0 or _mission_time >= DEFEND_WAVE_CEILING:
			_wave_timer -= delta
			if _wave_timer <= 0.0:
				_wave_timer = WAVE_INTERVAL
				_spawn_next_wave()

	# RECON scan progress (multi-node) — mission-only ticker; hard-stops on
	# resolution so nodes can't be scanned after the objective is over.
	if _mission_state == "active" and not _scan_nodes.is_empty() and not _scan_done:
		_update_scan_node_reveals()
		var all_done := true
		for node in _scan_nodes:
			if node["done"]:
				continue
			# Hidden nodes can't be scanned — the 200 px scan radius is small
			# enough that a player would never accidentally roll into one
			# without first surfacing it (Scout sweep / Active Ping).
			if not bool(node.get("revealed", false)):
				all_done = false
				continue
			var in_zone := false
			for u in _units.values():
				if u.team == 0 and u.is_wing and not u.docked and u.hull > 0.0:
					if u.position.distance_to(node["center"]) <= node["radius"]:
						in_zone = true
						break
			if in_zone:
				node["progress"] = minf(node["progress"] + delta, SCAN_NODE_DURATION)
				if node["progress"] >= SCAN_NODE_DURATION:
					node["done"] = true
					_notif("NODE %d/3 SCANNED" % _nodes_done(), 2.5)
			else:
				node["progress"] = maxf(0.0, node["progress"] - delta * 0.4)
			if not node["done"]:
				all_done = false
		if all_done:
			_scan_done = true
			_notif("SCAN COMPLETE", 3.0)

	# Stealth encounter timer
	if _jump_points.size() > 0 and _mission_state == "active":
		_encounter_timer -= delta
		if _encounter_timer <= 0.0:
			_encounter_timer = 180.0
			# Deterministic frame roll (Agent #3) — keyed on the sim tick (+ salt)
			# so the encounter fires on the same tick for every lockstep peer.
			# The sector index keeps two live instances (§11.2) from rolling the
			# same encounter on the same tick (§11.9 hazard 5).
			if SimRand.chance(SimRand.mix([_sim_tick, _SALT_STEALTH_ENC,
					_current_sector_idx]), 0.03):
				_maybe_stealth_encounter()

	# Notification timer
	if _notif_ttl > 0.0:
		_notif_ttl -= delta

	# Base dock (Part 6) — when a human commander's carrier first parks at ITS
	# OWN SIDE's base, replenish THAT commander's WINGS for free (refill
	# craft / replace KIA pilots / model maintenance). The carrier HULL is NOT
	# healed here — drydock-only repair, at the cost of war ticks (decision #7).
	# Edge-flagged per commander so it fires once per dock and rearms when the
	# carrier leaves the dock zone. Every commander on this map, ascending id,
	# keyed off its own carrier (§11.9 hazard 7) — never the viewer's. The gate
	# is side-relative, so this one loop serves both sides' commanders: in a
	# sector either side holds, only that side's humans dock here.
	if _base_pos != Vector2.ZERO or not _docked_at_base.is_empty():
		for dpid: int in _instance_human_ids():
			var at_base_now: bool = _commander_at_friendly_base(dpid)
			var was_docked: bool = bool(_docked_at_base.get(dpid, false))
			if at_base_now and not was_docked:
				_docked_at_base[dpid] = true
				_replenish_commander_at_base(dpid)
			elif not at_base_now and was_docked:
				_docked_at_base.erase(dpid)

	# Resupply dock check — each commander's transport docks with THAT
	# commander's carrier (§11.9 hazard 3), in ascending owner order.
	var run_pids: Array = _resupply_runs.keys()
	run_pids.sort()
	for rpid: int in run_pids:
		var run: Dictionary = _resupply_runs[rpid]
		if bool(run["done"]):
			continue
		var transport: TUnit = _units.get(int(run["transport"])) as TUnit
		var run_carrier: TUnit = _carrier_of(rpid)
		if transport == null or run_carrier == null:
			continue
		if transport.hull > 0.0:
			if run_carrier.position.distance_to(transport.position) <= DOCK_RANGE:
				_do_resupply(rpid)
		elif rpid == GameManager.local_peer_id:
			_resupply_msg     = "TRANSPORT DESTROYED"
			_resupply_msg_ttl = 3.0

	if _resupply_msg_ttl > 0.0:
		_resupply_msg_ttl -= delta

	_perf_begin("dock_repair")
	# Tick rearm timers and repair hull for docked wings
	for unit: TUnit in _units.values():
		if unit.is_wing and unit.docked and unit.hull > 0.0 and unit.dock_timer > 0.0:
			unit.dock_timer = maxf(0.0, unit.dock_timer - delta)
			unit.hull = minf(1.0, unit.hull + unit.repair_rate * delta)

	# DAMAGE_CONTROL captain perk — capital wings self-repair while airborne,
	# no carrier-proximity gate. Skips dead/docked/already-full wings.
	for unit: TUnit in _units.values():
		if not unit.perk_damage_control or unit.hull <= 0.0 or unit.hull >= 1.0:
			continue
		if unit.docked:
			continue
		unit.hull = minf(1.0, unit.hull + Weapons.CAP_REPAIR_RATE * delta)
	_perf_end("dock_repair")

	# Auto-scramble: if a human commander's carrier just took damage, launch
	# every ready wing THAT commander owns (§11.9 hazard 3 — per owner, not per
	# viewer). A combat-survivability reflex (not a mission ticker) — keep it
	# live while the mission is active OR resolved (combat continues in the
	# persistent sector). Bot commanders are driven by TacticalBotController.
	if _scramble_cooldown > 0.0:
		_scramble_cooldown = maxf(0.0, _scramble_cooldown - delta)
	if _can_navigate():
		for spid: int in _instance_human_ids():
			var s_carrier: TUnit = _carrier_of(spid)
			if s_carrier == null:
				continue
			var ch: float = s_carrier.hull
			if ch < float(_carrier_prev_hulls.get(spid, 1.0)) - 0.0001:
				_scramble_ready_wings(spid)
			_carrier_prev_hulls[spid] = ch

	_perf_begin("mission")
	if _mission_state == "active":
		_tick_carrier_strike_reinforcements()
		_check_mission()
	elif _mission_state in ["success", "failure"]:
		_end_timer -= delta
		if _end_timer <= 0.0:
			_resolve_mission()
	# "resolved": mission is over; no mission tickers, but combat keeps running
	# (the live-sector loops above already executed regardless of _mission_state).
	_perf_end("mission")

	_perf_begin("fog")
	_update_visibility()
	_perf_end("fog")




# ---------------------------------------------------------------------------
# Fog of war
# ---------------------------------------------------------------------------

func _update_visibility() -> void:
	if _cloak_revealers > 0:
		_reveal_cloaked()
	_visible_enemy_ids.clear()
	_visible_friendly_ids.clear()
	# Primary target is NOT auto-revealed — players must scout to it like any
	# other enemy. Removes a free-information shortcut and rewards Scout /
	# Stealth Fighter use. See docs/combat.md § Fog of War.

	# Snapshot both teams in one pass and resolve both directions of visibility
	# in a single nested loop — one d² compute per (friendly, enemy) pair feeds
	# both _visible_enemy_ids (friendly sees enemy) and _visible_friendly_ids
	# (enemy sees friendly). Cloaked units on either side are excluded; nebula
	# obscures symmetrically.
	var neb_mult2 := NEBULA_SENSOR_MULT * NEBULA_SENSOR_MULT

	var f_id:      PackedInt32Array  = PackedInt32Array()
	var f_pos:     PackedVector2Array = PackedVector2Array()
	var f_dr2:     PackedFloat32Array = PackedFloat32Array()
	var f_eff2:    PackedFloat32Array = PackedFloat32Array()
	var f_in_neb:  Array[bool]        = []
	var f_cloaked: Array[bool]        = []

	var e_id:      PackedInt32Array  = PackedInt32Array()
	var e_pos:     PackedVector2Array = PackedVector2Array()
	var e_dr2:     PackedFloat32Array = PackedFloat32Array()
	var e_eff2:    PackedFloat32Array = PackedFloat32Array()
	var e_in_neb:  Array[bool]        = []
	var e_cloaked: Array[bool]        = []

	for u: TUnit in _units.values():
		if u.hull <= 0.0:
			continue
		var is_cloaked: bool = u.cloak_until > _mission_time \
				and u.cloak_decloak_until <= _mission_time
		# Units with no detect range (stations, escort targets) contribute 0 —
		# they're seen but don't see. Docked units also contribute 0 sensor
		# (they're inside the parent hull) but can still be "seen" if they
		# weren't already filtered out elsewhere; docked friendlies skip the
		# snapshot entirely since they're inside the carrier.
		var dr2: float = 0.0
		if u.detect_range > 0.0 and not u.docked:
			dr2 = u.detect_range * u.detect_range
		var in_neb: bool = _in_nebula(u.position)
		if u.team == 0:
			if u.docked:
				continue
			f_id.append(u.id)
			f_pos.append(u.position)
			f_dr2.append(dr2)
			f_eff2.append(dr2 * neb_mult2)
			f_in_neb.append(in_neb)
			f_cloaked.append(is_cloaked)
		elif u.team == 1:
			if u.docked:
				continue
			e_id.append(u.id)
			e_pos.append(u.position)
			e_dr2.append(dr2)
			e_eff2.append(dr2 * neb_mult2)
			e_in_neb.append(in_neb)
			e_cloaked.append(is_cloaked)

	var nf := f_id.size()
	var ne := e_id.size()

	# Visibility is a SET membership problem, so a pair stops being interesting
	# the moment both of its directions are settled. Tracking that explicitly
	# turns the hot inner loop from "always compute a distance and do two
	# Dictionary.has() lookups" into "usually skip" — at match scale this loop
	# is 84 x 84 pairs per tick, and in a brawl most units are mutually visible
	# within the first few ticks, so most of that work was re-deriving a known
	# answer. f_seen is a byte array rather than a Dictionary lookup for the
	# same reason.
	var f_seen: PackedByteArray = PackedByteArray()
	f_seen.resize(nf)   # zero-filled
	for ei in ne:
		var ep:        Vector2 = e_pos[ei]
		var e_neb:     bool    = e_in_neb[ei]
		var e_dr2v:    float   = e_dr2[ei]
		var e_eff2v:   float   = e_eff2[ei]
		var e_cloak:   bool    = e_cloaked[ei]
		var e_id_v:    int     = e_id[ei]
		# A cloaked enemy can never be seen; a sensorless one can never see.
		# If both hold there is nothing this enemy can contribute at all.
		var e_done: bool  = e_cloak
		var e_blind: bool = e_dr2v <= 0.0
		if e_done and e_blind:
			continue
		for fi in nf:
			# "Nothing left to learn from this friendly": either it is already
			# visible to the enemy side, or it can never become visible.
			var f_done: bool = e_blind or f_cloaked[fi] or f_seen[fi] == 1
			if e_done and f_done:
				continue
			var d2 := ep.distance_squared_to(f_pos[fi])
			var nebbed: bool = e_neb or f_in_neb[fi]

			# Friendly sees enemy? (gate enemy cloak)
			if not e_done:
				var f_dr2v: float = f_dr2[fi]
				if f_dr2v > 0.0:
					var lim2_f: float = f_eff2[fi] if nebbed else f_dr2v
					if d2 <= lim2_f:
						_visible_enemy_ids[e_id_v] = true
						e_done = true

			# Enemy sees friendly? (gate friendly cloak)
			if not f_done:
				var lim2_e: float = e_eff2v if nebbed else e_dr2v
				if d2 <= lim2_e:
					_visible_friendly_ids[f_id[fi]] = true
					f_seen[fi] = 1

	# Active sensor pings (Scout ability) force-reveal every enemy inside their
	# radius for the duration of the pulse — bypasses fog and nebulas.
	if not _pings.is_empty():
		var ping_r2 := PING_RADIUS * PING_RADIUS
		for ping: Dictionary in _pings:
			var pp: Vector2 = ping.get("pos", Vector2.ZERO)
			var ping_team: int = int(ping.get("team", 0))
			var ping_set: Dictionary = _vis_set_for(ping_team)
			for enemy: TUnit in _units.values():
				if enemy.team == ping_team or enemy.hull <= 0.0:
					continue
				if ping_set.has(enemy.id):
					continue
				if enemy.position.distance_squared_to(pp) <= ping_r2:
					ping_set[enemy.id] = true

	# HOOK on_visibility — both sets are built; a faction may add or remove ids.
	for f: int in _active_factions:
		FactionHulls.handler(f).on_visibility(self)

	# Materialise each side's visible-opponent set as an ARRAY of TUnit, once
	# per tick. Target pickers run per CRAFT (128 followers in a 4v4), and every
	# one of them was walking a Dictionary of ids and resolving each id back to
	# a unit — ~10k redundant Dictionary lookups per tick between
	# _pick_enemy_wing_target and _nearest_visible_enemy. Built by walking
	# _units once, so the array order is _units insertion order: a single
	# canonical order shared by every consumer, which keeps nearest-target
	# tie-breaking stable.
	var vis0: Array[TUnit] = []
	var vis1: Array[TUnit] = []
	for u: TUnit in _units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		if _visible_enemy_ids.has(u.id):
			vis0.append(u)
		elif _visible_friendly_ids.has(u.id):
			vis1.append(u)
	_vis_units_by_team[0] = vis0
	_vis_units_by_team[1] = vis1

	# Update each SIDE's last-known memory from that side's visibility set, then
	# prune. Both tables are maintained whether or not a match is live: in
	# single-player side 1's table is simply never read, and keeping one code
	# path avoids a second behaviour to reason about.
	for team: int in [0, 1]:
		var mem: Dictionary = _last_known_for(team)
		for id: int in _vis_set_for(team):
			var u: TUnit = _units.get(id) as TUnit
			if u != null:
				mem[id] = {
					"pos": u.position,
					"facing": u.facing,
					"type": u.unit_type,
					"faction": u.faction,
					"last_seen": _mission_time,
				}
		# Prune entries for dead-or-erased units. Ghosts persist for
		# GHOST_LINGER seconds after death so the player sees the kill register
		# (gray '?' blip lingers for a beat) before the entry is dropped.
		for id: int in mem.keys():
			var lk: Dictionary = mem[id]
			var u: TUnit = _units.get(id) as TUnit
			var dead := (u == null) or (u.hull <= 0.0)
			if dead:
				if not lk.has("death_seen_at"):
					lk["death_seen_at"] = _mission_time
					mem[id] = lk
				var seen_at: float = float(lk.get("death_seen_at", _mission_time))
				if _mission_time - seen_at >= GHOST_LINGER:
					mem.erase(id)

	_rebuild_unit_grid()


# Cloak reveal (hull data `cloak_reveal_range`). A cloaked unit inside a
# revealing opponent's range is held decloaked until the next visibility pass,
# through the same window that firing while cloaked opens — so every cloak
# check in the sim (fog, target pickers, missile lock) agrees without knowing
# about factions.
func _reveal_cloaked() -> void:
	var hold: float = _mission_time + SIM_DT * 1.5
	for r: TUnit in _units.values():
		if r.cloak_reveal_range <= 0.0 or r.hull <= 0.0 or r.docked:
			continue
		var r2: float = r.cloak_reveal_range * r.cloak_reveal_range
		for o: TUnit in _units.values():
			if o.team == r.team or o.hull <= 0.0 or o.docked \
					or o.cloak_until <= _mission_time or o.cloak_decloak_until >= hold:
				continue
			if o.position.distance_squared_to(r.position) <= r2:
				o.cloak_decloak_until = hold


# Rebuild the per-team spatial hash buckets. Live-and-undocked only — query
# helpers don't have to re-filter on hull/dock. Called once per frame from
# _update_visibility; queries in the next frame's AI run see ≤1-frame stale
# positions, same staleness model as _visible_enemy_ids.
func _rebuild_unit_grid() -> void:
	_grid_t0.clear()
	_grid_t1.clear()
	for u: TUnit in _units.values():
		if u.hull <= 0.0 or u.docked:
			continue
		var key := Vector2i(
			floori(u.position.x / float(_GRID_BUCKET)),
			floori(u.position.y / float(_GRID_BUCKET))
		)
		var grid: Dictionary = _grid_t1 if u.team == 1 else _grid_t0
		var arr: Array = grid.get(key, [])
		arr.append(u)
		grid[key] = arr


# Spatial-hash nearest query. Walks the (max_dist / _GRID_BUCKET + 1)-ring of
# buckets around `from`. fog_visible respects _visible_enemy_ids when team == 1
# (the player's fog rules); team-0 queries ignore it.
func _bucket_nearest(from: Vector2, team: int, max_dist: float, fog_visible: bool) -> TUnit:
	var grid: Dictionary = _grid_t1 if team == 1 else _grid_t0
	if grid.is_empty():
		return null
	var radius_buckets := int(ceil(max_dist / float(_GRID_BUCKET))) + 1
	var cx := floori(from.x / float(_GRID_BUCKET))
	var cy := floori(from.y / float(_GRID_BUCKET))
	var best: TUnit = null
	var best_d2 := max_dist * max_dist
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), [])
			for u: TUnit in bucket:
				# hull/dock pre-filtered by _rebuild_unit_grid; recheck guards
				# against same-frame deaths between rebuild and query.
				if u.hull <= 0.0 or u.docked:
					continue
				if fog_visible and team == 1 and not _visible_enemy_ids.has(u.id):
					continue
				var d2 := from.distance_squared_to(u.position)
				if d2 < best_d2:
					best_d2 = d2
					best = u
	return best


# Bucket-ring candidate sweep — returns every live, undocked team unit inside
# `max_dist` of `from`. Same staleness contract as _bucket_nearest (≤1-frame
# stale positions). Callers do their own per-unit scoring; the bucket walk
# only narrows the candidate set so the scoring loop runs on ~K hits instead
# of all N units.
func _bucket_unit_candidates(from: Vector2, team: int, max_dist: float) -> Array:
	var out: Array = []
	var grid: Dictionary = _grid_t1 if team == 1 else _grid_t0
	if grid.is_empty():
		return out
	var radius_buckets := int(ceil(max_dist / float(_GRID_BUCKET))) + 1
	var cx := floori(from.x / float(_GRID_BUCKET))
	var cy := floori(from.y / float(_GRID_BUCKET))
	var r2 := max_dist * max_dist
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), [])
			for u: TUnit in bucket:
				if u.hull <= 0.0 or u.docked:
					continue
				if from.distance_squared_to(u.position) <= r2:
					out.append(u)
	return out


# ---------------------------------------------------------------------------
# _draw
# ---------------------------------------------------------------------------

func _draw() -> void:
	_perf_begin("draw_total")
	_perf_begin("draw_world")
	_draw_world()
	_perf_end("draw_world")
	_perf_begin("draw_hud")
	_draw_hud()
	_perf_end("draw_hud")
	_perf_end("draw_total")
	# F3 overlay drawn AFTER all timed sections so it doesn't pollute its own
	# numbers. Cost when toggled off: a single bool check.
	if _perf_hud_visible:
		_draw_perf_hud(ThemeDB.fallback_font)


func _draw_world() -> void:
	# Background: the painted region backdrop (a child node drawn behind this
	# one) or, where its art is missing, the flat fill + procedural galaxies.
	_perf_begin("draw_starfield")
	var painted: bool = _backdrop_view()
	if not painted:
		draw_rect(Rect2(0, 0, 1280, 720), C_BG)
	_draw_starfield(painted)
	_perf_end("draw_starfield")
	_perf_begin("draw_grid")
	_draw_grid()
	_perf_end("draw_grid")

	# Map hazards (drawn early so units render on top)
	_perf_begin("draw_hazards")
	_draw_hazards()
	_perf_end("draw_hazards")

	# Mixed world overlays — pings, jump-out ring, scan zones, escort marker,
	# jump points, retreat JP, station hull bar, waypoints, range rings. Wrapped
	# as a single section to flush out the ~15 ms previously unattributed inside
	# draw_world; sub-split if any single overlay dominates.
	_perf_begin("draw_overlays")

	# Active sensor pings — expanding ring + faint reveal disk. Drawn early so
	# blips sit on top.
	if not _pings.is_empty():
		for ping: Dictionary in _pings:
			var pp: Vector2 = ping.get("pos", Vector2.ZERO)
			var pttl: float = ping.get("ttl", 0.0)
			var plife: float = ping.get("life", PING_DURATION)
			if plife <= 0.0:
				continue
			var t: float = clamp(1.0 - pttl / plife, 0.0, 1.0)   # 0 → 1 over life
			var r_ring: float = PING_RADIUS * t * cam_zoom
			var sp: Vector2 = w2s(pp)
			# Expanding wavefront — bright ring fading as it widens
			var ring_a: float = (1.0 - t) * 0.85
			draw_arc(sp, r_ring, 0.0, TAU, 48,
				Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, ring_a), 1.4)
			# Faint reveal disk — full radius, gentle fade
			var disk_r: float = PING_RADIUS * cam_zoom
			draw_arc(sp, disk_r, 0.0, TAU, 56,
				Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.10 * (1.0 - t)), 1.0)

	# CARRIER_STRIKE — jump-out charge ring around the primary enemy carrier
	# while its hyperspace drive is spooling. Pulsing accent ring scales with
	# remaining time (large at start of timer, contracts as the carrier
	# nears jump-out). Reuses C_ACCENT (cyan-green) — see rendering.md palette.
	if _mission != null \
			and _mission.mission_type == MissionData.MissionType.CARRIER_STRIKE \
			and _primary_id in _units:
		var pcar: TUnit = _units[_primary_id] as TUnit
		if pcar.jump_out_threshold_triggered and pcar.jump_out_until > 0.0:
			var remaining: float = maxf(0.0, pcar.jump_out_until - _mission_time)
			var frac: float = clampf(remaining / CARRIER_JUMP_DURATION, 0.0, 1.0)
			var sp_c: Vector2 = w2s(pcar.position)
			# Outer ring contracts from ~180 px world space → ~60 px as the
			# timer expires; alpha pulses with _pulse for a "charging" feel.
			var r_outer: float = (60.0 + 120.0 * frac) * cam_zoom
			var pulse_a: float = 0.55 + absf(sin(_pulse * 1.6)) * 0.35
			draw_arc(sp_c, r_outer, 0.0, TAU, 48,
				Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, pulse_a), 1.6)
			# Inner ring at half radius — steady but slightly dimmer.
			draw_arc(sp_c, r_outer * 0.55, 0.0, TAU, 36,
				Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.35), 1.0)

	# Carrier In-System Jump — charge ring + destination marker for EVERY
	# channeling carrier, friend or foe (Agent #6). The telegraph is deliberate:
	# the channel is uninterruptible, so the only counter is killing the carrier
	# before it lands, and that requires seeing it charge. Cyan accent for your
	# own, danger red for an enemy's. The dashed line to the destination tells
	# the opponent where the fleet is about to appear.
	for ijc: TUnit in _units.values():
		if not ijc.is_carrier or ijc.insys_jump_remaining <= 0.0:
			continue
		if _fog_hidden(ijc):
			continue
		var ij_frac: float = clampf(
			ijc.insys_jump_remaining / CARRIER_INSYS_JUMP_CHANNEL, 0.0, 1.0)
		var ij_sp: Vector2 = w2s(ijc.position)
		# Side-relative, like every other blip: cyan for a carrier on YOUR side
		# (C_ACCENT rather than _side_color's green — the charge ring is an
		# ability tell, not a hull), danger red for the opposition.
		var ij_col: Color = C_ACCENT if _is_friendly_view(ijc) else C_ENEMY
		# Ring CONTRACTS as the jump nears — a filling gauge read inward.
		var ij_r: float = (70.0 + 150.0 * ij_frac) * cam_zoom
		var ij_a: float = 0.55 + absf(sin(_pulse * 2.2)) * 0.35
		draw_arc(ij_sp, ij_r, 0.0, TAU, 48,
			Color(ij_col.r, ij_col.g, ij_col.b, ij_a), 1.8)
		draw_arc(ij_sp, ij_r * 0.5, 0.0, TAU, 32,
			Color(ij_col.r, ij_col.g, ij_col.b, 0.3), 1.0)
		var ij_dsp: Vector2 = w2s(ijc.insys_jump_dest)
		_draw_dashed_line(ij_sp, ij_dsp,
			Color(ij_col.r, ij_col.g, ij_col.b, 0.35), 1.0, 10.0, 8.0)
		draw_arc(ij_dsp, 22.0 * cam_zoom, 0.0, TAU, 24,
			Color(ij_col.r, ij_col.g, ij_col.b, 0.5), 1.2)

	# Armed in-system jump — preview ring at the cursor-clamped destination plus
	# the ability's reach, so the player sees the envelope before committing.
	if _insysjump_armed and _carrier_id in _units:
		var ij_src: TUnit = _units[_carrier_id]
		var ij_ssp: Vector2 = w2s(ij_src.position)
		draw_arc(ij_ssp, CARRIER_INSYS_JUMP_RANGE * cam_zoom, 0.0, TAU, 72,
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.22), 1.0)
		var ij_prev: Vector2 = w2s(_clamp_insys_jump_dest(
			ij_src.position, s2w(get_local_mouse_position())))
		draw_arc(ij_prev, 26.0 * cam_zoom, 0.0, TAU, 28,
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.75), 1.6)
		_draw_dashed_line(ij_ssp, ij_prev,
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.4), 1.0, 10.0, 8.0)

	# Scan zone(s)
	if not _scan_nodes.is_empty():
		_draw_scan_zone()

	# Escort destination marker
	if _escort_dest != Vector2.ZERO:
		var dsp := w2s(_escort_dest)
		if _on_screen(dsp, 40.0):
			draw_arc(dsp, 18.0, 0.0, TAU, 24, Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.55), 1.2)
			draw_arc(dsp, 6.0,  0.0, TAU, 12, C_ACCENT, 1.5)
			draw_string(ThemeDB.fallback_font, dsp + Vector2(10, 4),
				"EXIT", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# NOTE: the old red "JP" rings (drawn from _jump_points) were removed — those
	# were legacy enemy-wave / stealth spawn origins from the pre-persistent-hub
	# system, not player-interactable jump points, so they read as "red circles
	# that do nothing". The functional player jump points are the destination-
	# tinted travel JPs (_travel_jps), drawn below with the JUMP affordance.
	# _jump_points stays as invisible spawn-origin data for ambient stealth
	# encounters (_maybe_stealth_encounter); only the misleading draw is gone.

	# (The dedicated exit/retreat jump node was removed — leaving / abandoning a
	# mission now goes through the normal travel jump points, so there's no
	# separate node to draw.)

	# Friendly base (Part 6) — station blip + dock-zone ring. C_ACCENT when the
	# carrier is in dock range, C_DIM otherwise; a small concentric station glyph
	# marks the dockable point.
	#
	# Drawn only when the base is the VIEWER'S own (_base_side == _local_team).
	# A sector now also holds the other side's base when they control it, but
	# that base is furniture, not a TUnit: it has no hull and cannot be shot, so
	# drawing it would promise an interaction that does not exist. This is a
	# render-only _local_team branch — the gates above it are side-relative sim
	# state and do not read _local_team.
	if _base_pos != Vector2.ZERO and _base_side == _local_team:
		var bsp := w2s(_base_pos)
		if _on_screen(bsp, 80.0):
			var docked: bool = _carrier_at_friendly_base()
			var bpulse: float = 0.45 + abs(sin(_pulse * 1.2)) * 0.35
			var bcol: Color = C_ACCENT if docked else C_DIM
			var bring := Color(bcol.r, bcol.g, bcol.b, bpulse)
			var bfaint := Color(bcol.r, bcol.g, bcol.b, bpulse * 0.45)
			# Dock-zone activation radius (matches DOCK_RADIUS, scales with zoom).
			var dr: float = DOCK_RADIUS * cam_zoom
			draw_arc(bsp, dr, 0.0, TAU, 36, bfaint, 1.0)
			# Station glyph — hexagon ring + inner hub (radar-station read).
			var hex := PackedVector2Array()
			for i in 6:
				var a: float = float(i) / 6.0 * TAU + _pulse * 0.15
				hex.append(bsp + Vector2(cos(a), sin(a)) * 14.0)
			hex.append(hex[0])
			draw_polyline(hex, bring, 1.6)
			draw_arc(bsp, 6.0, 0.0, TAU, 16, bring, 1.4)
			draw_circle(bsp, 1.8, bring)
			# Four docking spokes
			for i in 4:
				var sa: float = float(i) / 4.0 * TAU + PI * 0.25
				var sd := Vector2(cos(sa), sin(sa))
				draw_line(bsp + sd * 7.0, bsp + sd * 13.0, bfaint, 1.2)
			# Label — "FRIENDLY BASE" above, dock prompt below when docked.
			draw_string(ThemeDB.fallback_font, bsp + Vector2(-32, -24),
				"FRIENDLY BASE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, bcol)
			if docked:
				draw_string(ThemeDB.fallback_font, bsp + Vector2(-30, 30),
					"[ DOCKED — SHOP / DRYDOCK ]", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_ACCENT)

	# Travel jump points (Part 2) — one per adjacent sector. Ring tinted by the
	# DESTINATION sector's control color (friendly green / contested amber /
	# enemy red), with the destination sector name. The carrier's parked-on JP
	# highlights with a "[ JUMP READY ]" prompt (mirrors the retreat-zone prompt).
	var on_travel_jp := _carrier_on_travel_jp()
	# Objective routing (Part 3): the next-hop neighbour toward the designated
	# mission target. The travel JP whose neighbor_idx == this hop gets a
	# C_PRIMARY ring + "OBJECTIVE" tag so the player can see which jump advances
	# the mission. -1 when no designation / unreachable.
	var objective_hop := -1
	if GameManager.designated_target_idx >= 0:
		objective_hop = _next_hop_toward(GameManager.designated_target_idx)
		if objective_hop < 0:
			# Fall back to direct adjacency to the designated target.
			objective_hop = GameManager.designated_target_idx
	for jp in _travel_jps:
		var n_idx: int = int(jp["neighbor_idx"])
		var jp_world: Vector2 = jp["pos"]
		var jsp := w2s(jp_world)
		if not _on_screen(jsp, 80.0):
			continue
		var here: bool = (n_idx == on_travel_jp)
		var is_objective: bool = (objective_hop >= 0 and n_idx == objective_hop)
		var dest_col: Color = _sector_control_color(n_idx)
		var pulse: float = 0.45 + abs(sin(_pulse * 1.4)) * 0.35
		var ring_col := Color(dest_col.r, dest_col.g, dest_col.b, pulse if here else pulse * 0.7)
		var faint_col := Color(dest_col.r, dest_col.g, dest_col.b, pulse * 0.40)
		# Activation radius (matches TRAVEL_JP_RADIUS, scales with zoom).
		var tr: float = TRAVEL_JP_RADIUS * cam_zoom
		draw_arc(jsp, tr, 0.0, TAU, 36, faint_col, 1.0)
		# Dashed outer ring (8 dashes), brighter when the carrier is parked here.
		var outer_r: float = 18.0
		for i in 16:
			if i % 2 == 0:
				var a0: float = float(i) / 16.0 * TAU - _pulse * 0.5
				var a1: float = float(i + 1) / 16.0 * TAU - _pulse * 0.5
				draw_arc(jsp, outer_r, a0, a1, 4, ring_col, 1.4)
		# Solid inner ring + centre dot
		draw_arc(jsp, 10.0, 0.0, TAU, 16, ring_col, 1.6)
		draw_circle(jsp, 1.6, ring_col)
		# Three forward chevrons (▸▸▸) pointing out of the sector toward the dest.
		var dir: Vector2 = (jp_world - Vector2(WORLD_W * 0.5, WORLD_H * 0.5))
		if dir.length() < 1.0:
			dir = Vector2.RIGHT
		dir = dir.normalized()
		var perp := Vector2(-dir.y, dir.x)
		for i in 3:
			var base: Vector2 = jsp + dir * (22.0 + float(i) * 6.0)
			var alpha: float = 1.0 - float(i) * 0.28
			var c_col := Color(dest_col.r, dest_col.g, dest_col.b, pulse * alpha)
			draw_line(base, base - dir * 4.0 + perp * 3.0, c_col, 1.4)
			draw_line(base, base - dir * 4.0 - perp * 3.0, c_col, 1.4)
		# Destination sector name label.
		var dest_name := _sector_name_for(n_idx)
		draw_string(ThemeDB.fallback_font, jsp + Vector2(-22, -26),
			dest_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, dest_col)
		if here:
			draw_string(ThemeDB.fallback_font, jsp + Vector2(-22, 32),
				"[ JUMP READY ]", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_ACCENT)
		# Objective highlight — extra orange ring + "OBJECTIVE" tag on the JP that
		# advances the designated mission, drawn on top of the destination ring.
		if is_objective:
			var obj_pulse: float = 0.55 + abs(sin(_pulse * 1.4)) * 0.4
			var obj_col := Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, obj_pulse)
			draw_arc(jsp, 23.0, 0.0, TAU, 36, obj_col, 2.0)
			var obj_lbl := "OBJECTIVE"
			var obj_w := ThemeDB.fallback_font.get_string_size(
				obj_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
			draw_string(ThemeDB.fallback_font, jsp + Vector2(-obj_w * 0.5, -38),
				obj_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, obj_col)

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

	_perf_end("draw_overlays")

	# Detection radius rings for friendly units (§06 F6: outer disk + ring,
	# inner ring at ~55% radius, all at low alpha). Skipped at strategic zoom —
	# rings collapse to noise and the loop is the heaviest per-unit draw.
	_perf_begin("draw_detect_arcs")
	if cam_zoom >= LOW_ZOOM_GATE:
		for unit: TUnit in _units.values():
			if unit.team != _local_team or unit.hull <= 0.0 or unit.docked \
					or unit.detect_range <= 0.0:
				continue
			# Wing followers fly within a few px of the leader; their detect
			# arcs visually stack into one fatter mess. Draw the leader's only.
			if unit.is_wing and unit.craft_idx != 0:
				continue
			var dsp := w2s(unit.position)
			var r_out: float = unit.detect_range * cam_zoom
			# Bounding-box cull: skip when the entire arc bounding rect is off
			# the viewport. Preserves rims that clip the screen edge.
			if dsp.x + r_out < 0.0 or dsp.x - r_out > 1280.0:
				continue
			if dsp.y + r_out < 0.0 or dsp.y - r_out > 720.0:
				continue
			var r_in:  float = r_out * 0.556       # 20/36 from F6 spec
			# Faint disk fill (8% accent): one native filled circle.
			draw_circle(dsp, r_out, Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.05))
			# Outer rim (40% alpha)
			draw_arc(dsp, r_out, 0.0, TAU, 48,
				Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.18), 0.8)
			# Inner ring (40% alpha, thin)
			draw_arc(dsp, r_in, 0.0, TAU, 36,
				Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.14), 0.6)
	_perf_end("draw_detect_arcs")

	# Trails — F1 6-dot fade: nose-anchored dots sized 1.0→0.4, opacity 1→0.16,
	# first 3 in unit colour and last 3 dimmed. Skipped at strategic zoom —
	# six 1 px dots per unit per frame become a single pixel cluster.
	_perf_begin("draw_trails")
	if cam_zoom >= LOW_ZOOM_GATE:
		for unit: TUnit in _units.values():
			if unit.hull <= 0.0 or unit.docked:
				continue
			if _fog_hidden(unit):
				continue
			# Trails are nose-anchored short tails — a 40 px screen-margin cull
			# covers the longest plausible trail span at any zoom we draw at.
			if not _on_screen(w2s(unit.position), 40.0):
				continue
			if unit.trail.size() >= 2 and (unit.is_wing or unit.unit_type == "frigate"):
				var col := _side_color(unit)
				var dim := Color(col.r * 0.55, col.g * 0.55, col.b * 0.55)
				var diving: bool = unit.speed_mul > 1.0
				var trail_scale: float = 1.7 if diving else 1.0
				var cloaked: bool = unit.cloak_until > _mission_time \
					and unit.cloak_decloak_until <= _mission_time
				var trail_alpha_mul: float = 0.30 if cloaked else 1.0
				if cloaked:
					trail_scale *= 0.55
				# Replaces a 6× draw_circle fan-out with one draw_polyline_colors:
				# preserves the F1 newest→oldest alpha fade via per-vertex colors
				# at the cost of the per-dot radius fade (constant width instead).
				var n_trail: int = unit.trail.size()
				var pts := PackedVector2Array()
				var cols := PackedColorArray()
				# A sprite hull's trail is its exhaust: it leaves the engines
				# (mounts.json), the newest stretch in the faction's exhaust
				# colour, then fades into the side colour.
				var trail_e: Dictionary = ShipVisuals.sprite_entry(
					unit.faction, unit.unit_type, 1)
				var sprite_trail: bool = not trail_e.is_empty()
				var exhaust: Color = FxVisuals.engine_look(unit.faction)["glow"]
				for k in 6:
					var idx: int = n_trail - 1 - k * 2
					if idx < 0:
						break
					if k == 0 and sprite_trail:
						pts.append(ShipVisuals.entry_engine_anchor(trail_e,
							w2s(unit.trail[idx]), unit.facing,
							ShipVisuals.scale_for_zoom(float(trail_e["len"]), cam_zoom)))
					else:
						pts.append(w2s(unit.trail[idx]))
					var c: Color = col if k < 3 else dim
					if sprite_trail and k < 2:
						c = exhaust
					if diving:
						c = Color(min(1.0, c.r + 0.30), min(1.0, c.g + 0.20), c.b)
					var op: float = (1.0 - k * 0.14) * trail_alpha_mul
					cols.append(Color(c.r, c.g, c.b, op))
				if pts.size() >= 2:
					draw_polyline_colors(pts, cols, trail_scale)
	_perf_end("draw_trails")

	# Jump-in flashes — F8: white core line + accent flanks, ≈92 px tall
	for j in _jump_flashes:
		var jp := w2s(j.pos)
		var t: float = clampf(j.ttl / j.life, 0.0, 1.0)        # 1 → 0
		var half: float = 46.0
		FxVisuals.draw_jump_flash(self, jp, 30.0 * (1.4 - t * 0.4), t * 0.9)
		draw_line(jp + Vector2(0, -half), jp + Vector2(0,  half),
			Color(1, 1, 1, t), 2.0)
		draw_line(jp + Vector2(0, -half), jp + Vector2(0,  half),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.6 * t), 1.0)
		draw_line(jp + Vector2(-2, -half), jp + Vector2(-2,  half),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.3 * t), 0.4)
		draw_line(jp + Vector2( 2, -half), jp + Vector2( 2,  half),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.3 * t), 0.4)

	# Jump FX — world-anchored hyperspace burst (arrival / departure)
	_draw_jump_fx()

	# Units
	_perf_begin("draw_units")
	for unit: TUnit in _units.values():
		if unit.docked:
			continue
		if _fog_hidden(unit):
			continue
		_draw_unit(unit)
	_perf_end("draw_units")

	# Ghost blips for enemies last seen but currently out of fog-of-war detection
	_perf_begin("draw_ghosts")
	var ghost_mem: Dictionary = _last_known_for(_local_team)
	var ghost_vis: Dictionary = _vis_set_for(_local_team)
	for id: int in ghost_mem:
		if ghost_vis.has(id):
			continue   # currently visible — already drawn above
		var lk: Dictionary = ghost_mem[id]
		var ghost_sp := w2s(lk["pos"] as Vector2)
		if not _on_screen(ghost_sp, 24.0):
			continue
		var ghost_col := Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.45)
		var ghost_facing: float = float(lk.get("facing", -PI * 0.5))
		var lk_type: String = lk["type"] as String
		# A contact that is not one of the known ghost shapes reads as a cruiser.
		var ghost_type: String = lk_type if _GHOST_HULL_TYPES.has(lk_type) else "cruiser"
		var ghost_len: float = ShipVisuals.zoomed_length(ghost_type, 1, cam_zoom)
		ShipVisuals.draw_ship(self, int(lk.get("faction", 0)), ghost_type, 1,
			ghost_sp, ghost_facing, ghost_col, 1.0, "ghost", ghost_len)
		# §06 F7 — dashed-diamond tracking bracket around ghost. It sizes to
		# the drawn hull (32 px at full size), so zoomed out the brackets of a
		# lost fleet shrink with their silhouettes instead of piling up.
		# br_px: the bracket's screen radius; the SVG points are in _SVG_S units.
		var br_px: float = clampf(ghost_len * 0.6 + 3.0, 6.0, 16.0)
		var br: float = br_px / _SVG_S
		var bracket: Array = [
			Vector2(0, -br), Vector2(br, 0), Vector2(0, br), Vector2(-br, 0)
		]
		var small_br: bool = br_px < 11.0
		var dash: float = 2.0 if small_br else 3.0
		_svg_dashed_poly(ghost_sp, _CAP_FWD, _CAP_PERP, bracket,
			Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.5), 1.0 if small_br else 1.2, dash, dash)
		# "?" marker beside ghost + "LAST KNOWN T-MM:SS" sublabel (§11). The
		# sublabel only reads close in; zoomed out the "?" alone marks it.
		var dim_col := Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.65)
		draw_string(ThemeDB.fallback_font, ghost_sp + Vector2(br_px * 0.9, -br_px * 0.6),
			"?", HORIZONTAL_ALIGNMENT_LEFT, -1, 9 if small_br else 12, dim_col)
		if cam_zoom >= GHOST_LABEL_ZOOM:
			var since: float = _mission_time - float(lk.get("last_seen", _mission_time))
			var lk_lbl := "LAST KNOWN T-%02d:%02d" % [int(since / 60.0), int(since) % 60]
			draw_string(ThemeDB.fallback_font, ghost_sp + Vector2(-32, br_px + 10.0),
				lk_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
				Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.55))
	_perf_end("draw_ghosts")

	# Projectiles — missiles (dot + fading trail) and torpedoes (wave-line).
	# Variant role overlays (heavy/long/rapid) scale head size, trail length,
	# trail alpha and apply a tint to the team-coloured base. Stock variants
	# fall through to the default geometry.
	# At strategic zoom we still draw the head dot / line so the player can read
	# in-flight ordnance, but skip the per-projectile trail flourish.
	var draw_proj_flourish: bool = cam_zoom >= LOW_ZOOM_GATE
	_perf_begin("draw_projectiles")
	for p: Dictionary in _projectiles:
		var psp := w2s(p["pos"] as Vector2)
		# Off-screen cull before any per-shot work. The margin covers the
		# head sprite, the trail / tail and the launch flash near the shooter.
		if not _on_screen(psp, PROJ_CULL_MARGIN):
			continue
		var base_pcol: Color = _team_color(int(p["team"]))
		var pfx: Dictionary = _variant_fx(String(p.get("variant_id", "")))
		var pcol: Color = _variant_tint(base_pcol, pfx)
		var pdim := Color(pcol.r * 0.55, pcol.g * 0.55, pcol.b * 0.55)
		var head_mul: float = float(pfx.get("head_mul", 1.0))
		var trail_mul: float = float(pfx.get("trail_mul", 1.0))
		var trail_alpha_mul: float = float(pfx.get("trail_alpha_mul", 1.0))
		var vel: Vector2 = p["vel"]
		var back := -vel.normalized()
		if String(p["kind"]) == "missile":
			# Default 6-dot trail; long-range variants stretch to ~9, heavy
			# compresses to ~4. Per-dot size and alpha curve preserved.
			var dot_count: int = clampi(roundi(6.0 * trail_mul), 3, 10)
			if draw_proj_flourish:
				var step: float = 5.0 if dot_count == 6 else 30.0 / float(dot_count)
				for k in dot_count:
					var tr_p := psp + back * (4.0 + k * step) * cam_zoom
					var r: float = maxf(0.25, 1.0 * head_mul - k * 0.12)
					var op: float = clampf(
						(1.0 - k * 0.14) * trail_alpha_mul, 0.0, 1.0)
					var first_half: int = dot_count / 2
					var c: Color = pcol if k < first_half else pdim
					draw_circle(tr_p, r, Color(c.r, c.g, c.b, op))
			# Side-coloured halo under the faction's missile / rocket sprite.
			draw_circle(psp, 2.6 * head_mul, Color(pcol.r, pcol.g, pcol.b, 0.55))
			if not FxVisuals.draw_projectile(self, p, psp, -back, head_mul):
				draw_circle(psp, 1.6 * head_mul, pcol)
		elif String(p["kind"]) == "bolt":
			# Bolt: a short streak in the side colour under the plasma sprite.
			var bolt_tail := psp + back * maxf(5.0, 9.0 * cam_zoom)
			draw_line(bolt_tail, psp, Color(pcol.r, pcol.g, pcol.b, 0.55), 2.6)
			if not FxVisuals.draw_projectile(self, p, psp, -back, head_mul):
				draw_line((bolt_tail + psp) * 0.5, psp, pcol.lerp(Color.WHITE, 0.6), 1.4)
		else:
			if String(p.get("look", "")) == "plasma":
				# Plasma torpedo: a glowing head on the ordinary torpedo line.
				draw_circle(psp, 3.4, Color(pcol.r, pcol.g, pcol.b, 0.35))
				draw_circle(psp, 1.8, pcol.lerp(Color.WHITE, 0.6))
			# Torpedo: solid line, slight wave. Heavy = thicker + shorter,
			# long = longer + thinner, rapid = shorter brighter.
			var tail_len: float = 14.0 * trail_mul
			var line_w: float = 2.0 * head_mul
			var tail := psp + back * tail_len * cam_zoom
			draw_line(tail, psp, pcol, line_w)
			if draw_proj_flourish:
				# Wave kink — perpendicular jitter at midpoint
				var perp := Vector2(-back.y, back.x)
				var mid := (tail + psp) * 0.5 + perp * sin(_pulse * 4.0) * 1.5
				var wave_alpha: float = clampf(0.6 * trail_alpha_mul, 0.0, 1.0)
				var wave_w: float = 1.4 * head_mul
				draw_line(tail, mid, Color(pcol.r, pcol.g, pcol.b, wave_alpha), wave_w)
				draw_line(mid, psp, Color(pcol.r, pcol.g, pcol.b, wave_alpha), wave_w)
			FxVisuals.draw_projectile(self, p, psp, -back, head_mul)
		# Launch flash at the muzzle for the first moments of flight.
		if draw_proj_flourish:
			var age: float = float(p["life"]) - float(p["ttl"])
			if age < PROJ_MUZZLE_TIME:
				# On the shooter's painted gun (render only).
				FxVisuals.draw_muzzle(self, _muzzle_screen(int(p.get("attacker_id", -1)),
						p.get("hp"), (p["pos"] as Vector2) - vel * age),
					int(p.get("faction", 0)), 7.0 * head_mul * _fx_zoom_mul(),
					1.0 - age / PROJ_MUZZLE_TIME)
	_perf_end("draw_projectiles")

	# Cannon tracers — short fading line shooter→target. Width is per-shot
	# (cannon class × variant role); legacy tracers without a width key fall
	# back to 1 px. Skip the entire pass at strategic zoom.
	_perf_begin("draw_effects")
	if cam_zoom >= LOW_ZOOM_GATE:
		for tr: Dictionary in _tracers:
			# Cull only when both ends sit off the same side of the screen: a
			# beam whose ends are both off-screen can still cross it.
			var tb := w2s(tr["to"] as Vector2)
			if _segment_off_screen(w2s(tr["from"] as Vector2), tb, PROJ_CULL_MARGIN):
				continue
			var t_alpha: float = clampf(float(tr["ttl"]) / float(tr["life"]), 0.0, 1.0)
			var tc: Color = _tracer_color(tr)
			var tw: float = float(tr.get("width", 1.0))
			# The shot leaves the shooter's painted gun (render only).
			var ta := _muzzle_screen(int(tr.get("src", -1)), tr.get("hp"),
				tr["from"] as Vector2)
			if not tr.has("team"):
				# Cosmetic cue (Cave Cats pounce streaks): its own colour, a line.
				draw_line(ta, tb, Color(tc.r, tc.g, tc.b, t_alpha), tw)
				continue
			# The side-coloured line stays under every faction look, so who
			# fired reads at a glance; the faction sprite rides on top.
			var tfac: int = int(tr.get("faction", 0))
			var beam: bool = tr.has("lighten") or tfac == Factions.Id.LYCEUM
			draw_line(ta, tb, Color(tc.r, tc.g, tc.b, t_alpha * (0.55 if beam else 0.45)),
				maxf(1.0, tw * (0.8 if beam else 0.7)))
			if beam:
				FxVisuals.draw_beam(self, ta, tb, tw, t_alpha)
			else:
				FxVisuals.draw_cannon_tracer(self, ta, tb, 1.0 - t_alpha, tw, tfac, t_alpha)
			if t_alpha > 0.45:
				FxVisuals.draw_muzzle(self, ta, tfac, (4.0 + tw * 1.5) * _fx_zoom_mul(),
					(t_alpha - 0.45) / 0.55)

	# Hit flashes — F3 burst: cross + diagonals + bright center. 6 px crosses
	# collapse to a single pixel at low zoom; skip.
	if cam_zoom >= LOW_ZOOM_GATE:
		for f in _flashes:
			var sp := w2s(f.pos)
			if not _on_screen(sp, 10.0):
				continue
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
		# Largest burst: a capital's sprite (~90 px) or its 36 px * scale ring.
		if not _on_screen(sp, maxf(100.0, 40.0 * float(e.scale))):
			continue
		var t: float = 1.0 - clampf(e.ttl / e.life, 0.0, 1.0)   # 0 → 1
		var fade: float = 1.0 - t
		var s: float = e.scale                                  # ring radius factor
		var ekind: String = String(e.get("kind", "death"))
		if _draw_explosion_sprite(e, sp, t, ekind):
			continue
		match ekind:
			"torpedo":
				# Impact-tier torpedo — punchier than missile, smaller than a
				# small-craft death. Two rings + 3 debris arcs.
				draw_arc(sp, 11.0 * s * t, 0.0, TAU, 22,
					Color(0.92, 0.82, 0.12, 0.65 * fade), 1.0)
				draw_arc(sp, 6.5 * s * t, 0.0, TAU, 18,
					Color(C_F_AMBER.r, C_F_AMBER.g, C_F_AMBER.b, 0.85 * fade), 1.2)
				var core_rT: float = 3.0 * s * (1.0 - t * 0.4)
				draw_circle(sp, core_rT,
					Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))
				for d in e.debris:
					var dpT: Vector2 = d
					draw_circle(sp + dpT * t, 0.9,
						Color(0.92, 0.82, 0.12, fade * 0.85))
			"missile":
				# Impact-tier missile — single bright ring + cream core. Fast.
				draw_arc(sp, 7.0 * s * t, 0.0, TAU, 18,
					Color(C_F_AMBER.r, C_F_AMBER.g, C_F_AMBER.b, 0.80 * fade), 1.0)
				var core_rM: float = 2.2 * s * (1.0 - t * 0.4)
				draw_circle(sp, core_rM,
					Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))
			_:
				# Unit-death tier (legacy F4/F5 layout).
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
					draw_circle(sp, core_r5,
						Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))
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
					draw_circle(sp, core_r4,
						Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))

	# Carrier hit vignette (full-screen red tint)
	if _carrier_hit_flash > 0.0:
		var fa := clampf(_carrier_hit_flash * 0.55, 0.0, 0.38)
		draw_rect(Rect2(0, 0, 1280, 720), Color(0.85, 0.04, 0.04, fa))
	_perf_end("draw_effects")


func _draw_hud() -> void:
	var font := ThemeDB.fallback_font

	# ── Top status bar (two rows, 44 px total) ────────────────────────────
	# Layout per SPRITES.md §7: left grid (mission/target row + resbar row),
	# right RESUPPLY panel with danger-tint left border.
	draw_rect(Rect2(0, 0, 1280, 44), C_HUD_BG)
	draw_line(Vector2(0, 44), Vector2(1280, 44), C_HUD_BDR, 1.0)

	# Cluster dividers (UI.html board 1) — thin 1px rules separating the four
	# top-bar clusters: OPS | NAV | TRAVEL | RESUPPLY. Drawn faint so they group
	# without competing with the content. Boundaries sit just inside each gap.
	var div_col := Color(0.10, 0.16, 0.13)
	for dx: float in [392.0, 786.0, 950.0]:
		draw_line(Vector2(dx, 6), Vector2(dx, 38), div_col, 1.0)

	# ── OPS cluster — mission badge · mission tag · target + hull bar ──────
	# Mission badge (left edge, vertically centered across both rows)
	if _mission:
		MissionBadge.draw(self, Vector2(22, 22),
			_mission.mission_type, _mission.threat_level, 0.55)

	# Row 1 — mission type → primary target name + inline hp bar
	var mt_label: String = _mission.type_label() if _mission else "TACTICAL"
	draw_string(font, Vector2(46, 16), mt_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)
	var arrow_x := 46.0 + font.get_string_size(mt_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 6.0
	# Drawn, not a "→" glyph: the default font lacks it, and the system-font
	# fallback costs ~1 ms per call (TestHudGlyphs guards the strings).
	draw_line(Vector2(arrow_x, 12), Vector2(arrow_x + 7.0, 12), C_DIM, 1.0)
	draw_colored_polygon(PackedVector2Array([Vector2(arrow_x + 10.0, 12),
		Vector2(arrow_x + 6.0, 9), Vector2(arrow_x + 6.0, 15)]), C_DIM)

	var target_x := arrow_x + 14.0
	if _primary_id in _units:
		var pt: TUnit = _units[_primary_id]
		var pt_name: String = WarStateManager.sectors[_mission.target_sector_idx].sector_name \
			if _mission else "TARGET"
		var ut: String = _hull_label(pt) if pt.unit_type != "" else "TARGET"
		var t_label := "%s · \"%s\"" % [ut, pt_name.to_upper()]
		draw_string(font, Vector2(target_x, 16), t_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DANGER)
		# Inline mini hp bar — only drawn if it fits inside the OPS cluster
		# (before the divider at x=392), so it never bleeds into NAV.
		var ihp_x := target_x + font.get_string_size(t_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 8.0
		if ihp_x + 70.0 <= 388.0:
			_draw_resbar_track(ihp_x, 11, 70, 6, pt.hull, C_DANGER)

	# ── Context-button cluster (Part 6 / Part 10) — STRATEGIC · SHOP · DRYDOCK
	# share row 1 of the band 540..786 (just left of the JUMP/RETREAT column at
	# x=790; does NOT disturb RESUPPLY). STRATEGIC is always enabled; SHOP and
	# DRYDOCK enable only while the carrier is docked at a friendly base, else
	# they dim with a "DOCK AT BASE" hint. The ZOOM readout drops to row 2.
	var at_base := _carrier_at_friendly_base()

	# STRATEGIC — always enabled. Context buttons share a baseline grid on row 1.
	_btn_strategic = Rect2(402, 2, 82, 20)
	_draw_button_state(font, _btn_strategic, "[ STRATEGIC ]",
		_strategic_hover, false)

	# SHOP — base-gated.
	_btn_shop = Rect2(490, 2, 64, 20)
	_draw_ctx_button(font, _btn_shop, "[ SHOP ]", "DOCK AT BASE",
		at_base, _shop_hover)

	# DRYDOCK — base-gated.
	_btn_drydock = Rect2(560, 2, 76, 20)
	_draw_ctx_button(font, _btn_drydock, "[ DRYDOCK ]", "DOCK AT BASE",
		at_base, _drydock_hover)

	# Zoom indicator — NAV cluster, row 2, beneath the STRATEGIC button.
	draw_string(font, Vector2(430, 40), "ZOOM %.1fx" % cam_zoom,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# Carrier In-System Jump chip — NAV cluster, row 2, right of the ZOOM readout
	# (the slot the removed TIME-acceleration chip held). Four states, each with
	# its own label so the chip alone tells the player what the ability is doing:
	#   CHANNELING  — windup running, counts down (danger tint; uninterruptible)
	#   PICK DEST   — armed, waiting for the destination click (accent)
	#   WARP READY  — charged and idle (accent)
	#   WARP  Ns    — on cooldown (dim, counts down)
	# Width is font-metric driven so the longest label can't overflow the chip.
	var ij_carrier: TUnit = _units.get(_carrier_id) as TUnit
	var ij_label := "WARP  --"
	var ij_col := C_DIM
	var ij_active := false
	if ij_carrier != null:
		if ij_carrier.insys_jump_remaining > 0.0:
			ij_label = "CHANNELING %ds" % int(ceil(ij_carrier.insys_jump_remaining))
			ij_col = C_DANGER
			ij_active = true
		elif _insysjump_armed:
			ij_label = "PICK DEST"
			ij_col = C_ACCENT
			ij_active = true
		elif ij_carrier.insys_jump_cooldown > 0.0:
			ij_label = "WARP  %ds" % int(ceil(ij_carrier.insys_jump_cooldown))
		else:
			ij_label = "WARP READY"
			ij_col = C_ACCENT
			ij_active = true
	var ij_w := font.get_string_size(ij_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x + 16.0
	_btn_insysjump = Rect2(560, 24, ij_w, 18)
	_draw_button_state(font, _btn_insysjump, ij_label, _insysjump_hover,
		ij_active, 9, ij_col)
	# Row 2 — carrier resbar trio: HULL · FUEL · AMMO, compacted into the OPS
	# cluster (x < 392) so they don't collide with the NAV button band.
	if _carrier_id in _units:
		var ch: float = (_units[_carrier_id] as TUnit).hull
		_draw_resbar(font, 12, 28, "HULL", ch, _pct_col(ch))
		_draw_resbar(font, 138, 28, "FUEL", GameManager.fuel, _pct_col(GameManager.fuel))
		_draw_resbar(font, 264, 28, "AMMO", GameManager.munitions, _pct_col(GameManager.munitions))

	# ── JUMP button — sits between resource bars and resupply panel, row 1 of
	# the 790..946 column (RETREAT takes row 2). Active (accent) when the carrier
	# is parked on a travel jump point and there's enough fuel; otherwise dim
	# with a "MOVE TO JUMP POINT" / "LOW FUEL" hint. Mirrors RETREAT chrome.
	var jump_neighbor := _carrier_on_travel_jp()
	var low_fuel := GameManager.fuel < JUMP_FUEL_COST
	var can_jump := jump_neighbor >= 0 and not low_fuel and _can_navigate()
	_btn_jump = Rect2(790, 2, 156, 19)
	if can_jump:
		_draw_button_state(font, _btn_jump, "[ JUMP > ]  -10% FUEL",
			_jump_hover, true)
	else:
		var jp_hint: String = "LOW FUEL" if (jump_neighbor >= 0 and low_fuel) \
			else "MOVE TO JUMP POINT"
		if _mp_skirmish():
			jp_hint = "SKIRMISH — ONE MAP"
		_draw_button_disabled(font, _btn_jump, "JUMP", jp_hint)

	# (RETREAT button removed — abandoning a mission is now just jumping out via
	# a normal travel jump point; see _begin_jump.)

	# ── CALL RESUPPLY panel (right cluster, spans both rows) ──────────────
	# Three states by colour: ready (accent) · in-transit (warn) · gated
	# (danger). Left accent stripe shared with the chip language; secondary
	# line carries the "one call · adjacent friendly sector" rule.
	var can_resupply := _can_call_resupply()
	_btn_resupply = Rect2(960, 0, 320, 44)
	var local_run: Dictionary = _resupply_run(GameManager.local_peer_id)
	var in_transit := not local_run.is_empty() and not bool(local_run["done"])
	var rb_bg: Color
	var rb_bdr: Color
	var rb_txt: Color
	if can_resupply:
		rb_bg = Color(0.05, 0.14, 0.09) if _resupply_hover else C_PANEL_HI
		rb_bdr = C_ACCENT
		rb_txt = C_ACCENT
	elif in_transit:
		rb_bg = Color(0.10, 0.08, 0.02)
		rb_bdr = C_WARN
		rb_txt = C_WARN
	else:
		rb_bg = Color(0.071, 0.027, 0.027)
		rb_bdr = Color(0.55, 0.18, 0.18)
		rb_txt = C_DANGER
	draw_rect(_btn_resupply, rb_bg)
	draw_rect(_btn_resupply, Color(rb_bdr.r, rb_bdr.g, rb_bdr.b, 0.55), false, 1.0)
	# Left edge accent stripe (3px, chip-language)
	draw_rect(Rect2(_btn_resupply.position.x, 0, 3.0, 44.0), rb_bdr)
	# Bracket-style primary label, centred on row 1
	var rb_label := "[ RESUPPLY > ]" if can_resupply \
		else ("[ IN TRANSIT ]" if in_transit else "[ NO SUPPLY ROUTE ]")
	var rb_label_w := font.get_string_size(rb_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
	draw_string(font, Vector2(_btn_resupply.position.x + (320 - rb_label_w) * 0.5, 24),
		rb_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, rb_txt)
	# Secondary rule line
	var rb_sub := "ONE CALL · ADJACENT FRIENDLY SECTOR" if can_resupply \
		else ("INBOUND" if in_transit else "NO ADJACENT FRIENDLY SECTOR")
	var rb_sub_w := font.get_string_size(rb_sub,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	draw_string(font, Vector2(_btn_resupply.position.x + (320 - rb_sub_w) * 0.5, 38),
		rb_sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

	# Resupply notification
	if _resupply_msg_ttl > 0.0:
		var alpha := clampf(_resupply_msg_ttl, 0.0, 1.0)
		var msg_col := C_TRANSPORT if _resupply_msg.begins_with("RESUPPLY") \
			else C_DANGER
		var rm_w := font.get_string_size(_resupply_msg,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		draw_string(font, Vector2(640.0 - rm_w * 0.5, 66),
			_resupply_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
			Color(msg_col.r, msg_col.g, msg_col.b, alpha))

	# CARRIER_STRIKE — jump-out countdown chip. Sits just below the top-bar
	# while the primary enemy carrier is charging its hyperspace drive. Uses
	# C_PRIMARY (orange) to read against the radar palette and match the
	# "primary target" theme. Shows seconds remaining, ticking each frame.
	if _mission != null \
			and _mission.mission_type == MissionData.MissionType.CARRIER_STRIKE \
			and _primary_id in _units:
		var pcar2: TUnit = _units[_primary_id] as TUnit
		if pcar2.jump_out_threshold_triggered and pcar2.jump_out_until > 0.0:
			var remaining_s: float = maxf(0.0, pcar2.jump_out_until - _mission_time)
			var chip_msg := "ENEMY CARRIER JUMPING — %ds" % int(ceil(remaining_s))
			var chip_size := font.get_string_size(chip_msg,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 13)
			var chip_w := chip_size.x + 36.0
			var chip_x := 640.0 - chip_w * 0.5
			var pulse_a := 0.78 + absf(sin(_pulse * 2.4)) * 0.20
			draw_rect(Rect2(chip_x, 50, chip_w, 22),
				Color(0.10, 0.06, 0.02, 0.85))
			draw_rect(Rect2(chip_x, 50, chip_w, 22),
				Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, pulse_a), false, 1.4)
			# 3px left accent stripe (chip language)
			draw_rect(Rect2(chip_x, 50, 3.0, 22),
				Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, pulse_a))
			draw_string(font, Vector2(chip_x + 18, 66),
				chip_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
				Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, pulse_a))

	# General notification (wave incoming, stealth encounter, etc.) — §11 chip:
	# warn-tinted chrome slab with left accent stripe, routed through the shared
	# chip primitive so it matches the war-tick stack.
	if _notif_ttl > 0.0:
		var n_alpha := clampf(_notif_ttl, 0.0, 1.0)
		_draw_chip(font, Vector2(640.0, 76.0), _notif_msg, C_WARN, n_alpha, 12)

	# War-tick feedback chips (Part 10) — flips/advance stacked below the bar.
	_draw_wartick_chips(font)

	# RECON — three node bars below top bar (only during RECON missions).
	# Hidden nodes draw a faint dashed placeholder slot rather than a progress
	# bar — the player can see the slot exists ("3 nodes total") but has no
	# position cue until the node is surfaced.
	if not _scan_nodes.is_empty():
		var nd := _nodes_done()
		var total: int = _scan_nodes.size()
		draw_string(font, Vector2(8, 62), "NODES %d/%d" % [nd, total],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
		var bx := 70
		for i in total:
			var node: Dictionary = _scan_nodes[i]
			if not bool(node.get("revealed", false)):
				draw_rect(Rect2(bx + i * 36, 52, 32, 8),
					Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.35), false, 1.0)
				draw_string(font, Vector2(bx + i * 36 + 12, 60),
					"?", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
				continue
			var pct: float = node["progress"] / SCAN_NODE_DURATION
			var col: Color = C_ACCENT if node["done"] else C_ACCENT
			_draw_hull_bar(bx + i * 36, 52, 32, 8, pct, col)
		if _scan_done:
			draw_string(font, Vector2(bx + total * 36 + 4, 62), "DONE",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)

	# DEFEND — wave counter + depot status below top bar
	if not _wave_data.is_empty():
		var w_txt := "WAVE %d/%d" % [mini(_wave_num, _wave_data.size()), _wave_data.size()]
		draw_string(font, Vector2(8, 62), w_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 10,
			C_WARN if not _all_waves_spawned else C_DIM)
		if _depot_initial_count > 0:
			var lost := _depots_lost()
			var alive := _depot_initial_count - lost
			var d_txt := "DEPOTS %d/%d" % [alive, _depot_initial_count]
			var d_col: Color = C_ACCENT
			if lost > _depot_initial_count / 2:
				d_col = C_DANGER
			elif lost > 0:
				d_col = C_WARN
			draw_string(font, Vector2(80, 62), d_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, d_col)
		if _command_target_id != -1:
			draw_string(font, Vector2(170, 62), "CMD CRUISER",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DANGER)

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
	# Only the brief success/failure flash before the debrief overlay opens —
	# "resolved" (post-debrief, player back in the live sector) shows nothing.
	# Colour is the LOCAL side's result (_end_local_won); _mission_state is the
	# mission owner's, which in PvP is the other side half the time.
	if _mission_state == "success" or _mission_state == "failure":
		var bg_col := Color(0.0, 0.28, 0.10, 0.82) if _end_local_won \
			else Color(0.28, 0.0, 0.0, 0.82)
		draw_rect(Rect2(340, 290, 600, 80), bg_col)
		draw_rect(Rect2(340, 290, 600, 80), C_HUD_BDR, false, 1.5)
		var oc := C_ACCENT if _end_local_won else C_DANGER
		var el_w := font.get_string_size(_end_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 18).x
		draw_string(font, Vector2(640.0 - el_w * 0.5, 340),
			_end_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, oc)

	# ── Enemy inspect tooltip ───────────────────────────────────────────
	if _inspect_id in _units:
		_draw_inspect_tooltip(_units[_inspect_id] as TUnit, font)

	# ── Multiplayer roster / net status (Agent #8) ────────────────────────
	# Drawn before the minimap so the panel's lower edge can run right up to it.
	if _mp_active():
		_draw_mp_panel(font)

	# ── Minimap ───────────────────────────────────────────────────────────
	_perf_begin("draw_minimap")
	_draw_minimap(font)
	_perf_end("draw_minimap")

	# ── Overlay scrim (Part 10) ───────────────────────────────────────────
	# Dims the world + HUD behind an open overlay. The hosted overlay node lives
	# on a child CanvasLayer (layer 50) and draws its opaque UI above this scrim.
	if _overlay_active():
		draw_rect(Rect2(0, 0, 1280, 720),
			Color(C_BG.r, C_BG.g, C_BG.b, 0.82))


# ---------------------------------------------------------------------------
# Multiplayer HUD (Agent #8)
# ---------------------------------------------------------------------------
# One right-edge panel carrying everything a networked match adds: who is in it,
# which side they're on, how their carrier is doing, and whether the simulation
# is actually running. It sits in the empty column above the minimap so nothing
# existing gets de-prioritised. Hidden entirely in single-player.
const MP_PANEL_X: float = 1016.0
const MP_PANEL_Y: float =   52.0
const MP_PANEL_W: float =  256.0
const MP_ROW_H:   float =   30.0

func _draw_mp_panel(font: Font) -> void:
	var nm = NetManager
	var roster: Array = nm.players
	# Header + one row per player + a team divider per side.
	var h: float = 22.0 + float(roster.size()) * MP_ROW_H + 14.0
	draw_rect(Rect2(MP_PANEL_X, MP_PANEL_Y, MP_PANEL_W, h), C_HUD_BG)
	draw_rect(Rect2(MP_PANEL_X, MP_PANEL_Y, MP_PANEL_W, h), C_HUD_BDR, false, 1.0)

	var mode_label: String = String(nm.match_mode).to_upper()
	if nm.is_coop():
		mode_label += " · " + ["RECRUIT", "VETERAN", "ELITE"][_coop_difficulty()]
	draw_string(font, Vector2(MP_PANEL_X + 8, MP_PANEL_Y + 15), mode_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)
	var tick_label := "T %d" % (_lockstep.confirmed_tick if _lockstep != null else _sim_tick)
	var tw := font.get_string_size(tick_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	draw_string(font, Vector2(MP_PANEL_X + MP_PANEL_W - 8 - tw, MP_PANEL_Y + 15),
		tick_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# Live-craft counts for EVERY player in one pass over _units. Drawing them
	# per row meant walking all units once per player — O(players x units) every
	# frame, which at 4v4 is 8 x 168 for a number that fits in one sweep.
	var live_by_peer: Dictionary = {}
	for u: TUnit in _units.values():
		if u.is_wing and not u.ai_controlled and u.hull > 0.0:
			live_by_peer[u.owner_peer_id] = int(live_by_peer.get(u.owner_peer_id, 0)) + 1
	# ENet's connected-peer list is the same for every row; fetch it once rather
	# than letting each row rebuild the array.
	var connected: Array = multiplayer.get_peers() if nm.is_active() else []

	# Players, grouped by side with the local player's side first so your own
	# team reads top-down without hunting for it.
	var y: float = MP_PANEL_Y + 26.0
	for side in [_local_team, 1 - _local_team]:
		for entry in roster:
			if int(entry["team"]) != side:
				continue
			_draw_mp_player_row(font, entry, y,
				int(live_by_peer.get(int(entry["peer_id"]), 0)), connected)
			y += MP_ROW_H

	_draw_net_status(font, MP_PANEL_Y + h + 6.0)


func _draw_mp_player_row(font: Font, entry: Dictionary, y: float,
		live: int, connected: Array) -> void:
	var pid := int(entry["peer_id"])
	var side := int(entry["team"])
	var is_me: bool = pid == GameManager.local_peer_id
	var carrier: TUnit = _units.get(_carrier_ids.get(pid, -1)) as TUnit
	var dead: bool = carrier == null or carrier.hull <= 0.0

	# Side stripe — the same three-way read the blips use, so the panel and the
	# map agree at a glance.
	var stripe: Color = C_ENEMY
	if side == _local_team:
		stripe = C_FRIENDLY if is_me else C_ALLY
	draw_rect(Rect2(MP_PANEL_X + 4, y, 3, MP_ROW_H - 6), stripe)

	# Faction tag, then the name. The tag stays dim: colour means side (the
	# stripe), never faction (specs/factions.md §2).
	var fac_tag: String = NetManager.entry_faction_tag(entry)
	draw_string(font, Vector2(MP_PANEL_X + 13, y + 10), fac_tag,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
	var name_x: float = MP_PANEL_X + 19.0 \
		+ font.get_string_size(fac_tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	var name_col: Color = C_DIM if dead else C_TEXT
	var pname: String = String(entry["name"])
	if is_me:
		pname += "  (YOU)"
	draw_string(font, Vector2(name_x, y + 10), pname,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, name_col)

	if dead:
		draw_string(font, Vector2(MP_PANEL_X + MP_PANEL_W - 52, y + 10),
			"DESTROYED", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DANGER)
		return

	# Live craft count (counted once for all rows by the caller) plus round-trip
	# time where ENet can tell us — the host sees every client, a client only
	# sees the server. RTT is informational; lockstep correctness never depends
	# on it, so an unknown value just drops off the row rather than showing "?".
	var cnt := "%d CRAFT" % live
	var rtt: int = NetManager.peer_rtt_ms(pid, connected)
	if rtt >= 0:
		cnt = "%d ms · %s" % [rtt, cnt]
	var cw := font.get_string_size(cnt, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	draw_string(font, Vector2(MP_PANEL_X + MP_PANEL_W - 8 - cw, y + 10),
		cnt, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

	# Micro resource strip: hull (from the live TUnit — the authoritative sim
	# value) plus that player's own fuel / ammo stores.
	# player_or_null, never player(): the lazy mint would insert registry
	# entries from a draw pass, in local-team-first order (see the loop in
	# _draw_mp_panel) — i.e. a different registry order per client, and that
	# order decides carrier spawn order and so unit ids.
	var ps: PlayerState = GameManager.player_or_null(pid)
	var fuel: float = GameManager.fuel if is_me else (ps.fuel if ps != null else 0.0)
	var ammo: float = GameManager.munitions if is_me else (ps.munitions if ps != null else 0.0)
	_draw_mp_microbar(MP_PANEL_X + 13,  y + 15, 110.0, carrier.hull, _pct_col(carrier.hull))
	_draw_mp_microbar(MP_PANEL_X + 129, y + 15,  52.0, fuel, C_DIM)
	_draw_mp_microbar(MP_PANEL_X + 187, y + 15,  52.0, ammo, C_DIM)


func _draw_mp_microbar(x: float, y: float, w: float, pct: float, col: Color) -> void:
	draw_rect(Rect2(x, y, w, 4), Color(C_HUD_BDR.r, C_HUD_BDR.g, C_HUD_BDR.b, 0.8))
	draw_rect(Rect2(x, y, w * clampf(pct, 0.0, 1.0), 4), col)


# Why is the world frozen? A lockstep stall and a dropped peer both look like a
# hang; this is the line that distinguishes them. Connection loss is sticky —
# v1 has no reconnect (spec §8) — so it outranks the transient stall warning.
func _draw_net_status(font: Font, y: float) -> void:
	var msg := ""
	var col := C_WARN
	if not _net_lost_msg.is_empty():
		msg = _net_lost_msg
		col = C_DANGER
	elif _lockstep != null and _lockstep.active \
			and _lockstep_stall_frames >= LOCKSTEP_STALL_FRAMES_WARN:
		msg = "WAITING FOR PLAYERS…"
	if msg.is_empty():
		return
	var w := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 16.0
	draw_rect(Rect2(MP_PANEL_X, y, w, 20), C_HUD_BG)
	draw_rect(Rect2(MP_PANEL_X, y, 2, 20), col)
	draw_string(font, Vector2(MP_PANEL_X + 8, y + 14), msg,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)


func _on_net_peer_dropped(peer_id: int) -> void:
	var pname := "PLAYER %d" % peer_id
	for entry in NetManager.players:
		if int(entry["peer_id"]) == peer_id:
			pname = String(entry["name"])
			break
	_net_lost_msg = "%s DISCONNECTED" % pname
	_notif("%s DISCONNECTED" % pname, 5.0)
	queue_redraw()


func _on_net_match_ended() -> void:
	# Fires on a clean leave as well as a lost host; only the latter leaves the
	# player sitting in a live tactical view, which is the case worth flagging.
	if _net_lost_msg.is_empty():
		_net_lost_msg = "CONNECTION LOST"
	queue_redraw()


func _draw_wing_panel(su: TUnit, font: Font) -> void:
	var panel_h := 72.0
	var panel_y := 720.0 - panel_h
	draw_rect(Rect2(0, panel_y, 1280, panel_h), C_HUD_BG)
	draw_line(Vector2(0, panel_y), Vector2(1280, panel_y), C_HUD_BDR, 1.0)

	# Wing info
	var wdata: WingData = _wing_data_for(su)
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
		# BUTTON-STATE recipe — current order = active (C_PANEL_HI + stripe +
		# 1.5px border). Label colour: accent when current/hover, C_TEXT when idle.
		# (The helper draws the label once in the passed tint — no re-stamp.)
		var lbl: String = ORDER_LABELS[i]
		var lcol: Color = C_ACCENT if (is_current or is_hover) else C_TEXT
		_draw_button_state(font, br, lbl, is_hover, is_current, 11, lcol)
		# Keyboard shortcut hint, top-right.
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

	# Signature ability charge readout — info-class, C_INTEL. Sits to the right
	# of the ordnance bars (UI.html board 1 §5), clear of the WINCHESTER row.
	var ability := _ability_readout(wing)
	if ability != "":
		var ax := maxf(cx + BAR_W + GAP * 2.0, x + 64.0)
		draw_string(font, Vector2(ax, y + 24), ability,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_INTEL)


# Signature-ability status string for the selected wing (e.g. "PING 1 [P]",
# "DIVE ACTIVE [B]"). Empty for airframes without a tracked signature.
func _ability_readout(unit: TUnit) -> String:
	match unit.unit_type:
		"SCOUT":
			return "PING %d [P]" % unit.ping_charges
		"HEAVY_FIGHTER":
			return "DIVE ACTIVE [B]" if unit.speed_mul > 1.0 \
				else "DIVE %d [B]" % unit.dive_charges
		"BOMBER":
			return "SALVO %d [T]" % unit.salvo_charges
		"GUNSHIP":
			return "FLAK %d [F]" % unit.flak_charges
		"RECON":
			return "CLOAK ACTIVE [C]" if unit.cloak_until > _mission_time \
				else "CLOAK %d [C]" % unit.cloak_charges
		"FRIGATE":
			return "SURGE ACTIVE [G]" if unit.surge_until > _mission_time \
				else "SURGE %d [G]" % unit.surge_charges
		"DESTROYER":
			return "SALVO %d [L]" % unit.salvo_charges
		"CRUISER":
			return "SIEGE ACTIVE [Y]" if unit.siege_until > _mission_time \
				else "SIEGE %d [Y]" % unit.siege_charges
	return ""


# Persistent left panel — always shows all wings with HP and status.
func _draw_hangar_panel(font: Font) -> void:
	# Roster panel per SPRITES.md §7: 200×32 rows — sprite cell, bay-code +
	# type ident, hp pill, order/status code on the right. The carrier sits at
	# the top of the panel as its own selectable row.
	_hangar_row_rects.clear()
	# Multi-craft wings have N TUnits sharing wing_idx; the panel shows one row
	# per wing_idx, anchored on the leader. Pick the leader (or promoted
	# survivor) for each wing_idx.
	var seen_wing_idx: Dictionary = {}
	var all_wings: Array = []
	for unit: TUnit in _units.values():
		if not (unit.is_wing and _is_local_unit(unit) and unit.hull > 0.0):
			continue
		if seen_wing_idx.has(unit.wing_idx):
			continue
		seen_wing_idx[unit.wing_idx] = true
		var lead: TUnit = _wing_leader_peek(unit.wing_idx, unit.team)
		all_wings.append(lead if lead != null else unit)
	all_wings.sort_custom(func(a: TUnit, b: TUnit) -> bool: return a.wing_idx < b.wing_idx)

	var carrier: TUnit = _units[_carrier_id] if _carrier_id in _units else null
	var row_count := all_wings.size() + (1 if carrier != null else 0)
	if row_count == 0:
		return

	const ROW_H   := 40.0
	const ROW_GAP := 4.0
	const PANEL_W := 232.0
	const HDR_H   := 20.0
	const PAD     := 6.0
	var panel_h   := HDR_H + PAD + row_count * (ROW_H + ROW_GAP)
	var px        := 0.0
	var py        := 44.0   # below top status bar

	# Frame
	draw_rect(Rect2(px, py, PANEL_W, panel_h), C_HUD_BG)
	draw_line(Vector2(px + PANEL_W, py), Vector2(px + PANEL_W, py + panel_h),
		C_HUD_BDR, 1.0)

	# Header band — filled C_PANEL_HI + 3px accent left stripe + accent label.
	draw_rect(Rect2(px, py, PANEL_W, HDR_H), C_PANEL_HI)
	draw_rect(Rect2(px, py, 3.0, HDR_H), C_ACCENT)
	draw_string(font, Vector2(px + 10.0, py + 14.0),
		"WINGS · %d" % all_wings.size(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)

	var ry := py + HDR_H + PAD

	# Carrier row (always at top) — two-line cell, flying-state rail.
	if carrier != null:
		var crow := Rect2(px, ry, PANEL_W, ROW_H)
		_hangar_row_rects[carrier.id] = crow
		var c_sel := carrier.id == _selected_id
		var c_hov := carrier.id == _hangar_hover_id
		_draw_wing_cell_frame(crow, c_sel, c_hov, true)   # carrier always "flying"
		# Carrier icon — small square+cross (matches enemy_carrier convention)
		var c_center := Vector2(px + 22.0, ry + 20.0)
		draw_rect(Rect2(c_center.x - 7.0, c_center.y - 5.0, 14.0, 10.0),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.18))
		draw_rect(Rect2(c_center.x - 7.0, c_center.y - 5.0, 14.0, 10.0),
			C_ACCENT, false, 1.2)
		draw_line(c_center + Vector2(-9.0, 0.0), c_center + Vector2(9.0, 0.0),
			C_ACCENT, 0.9)
		# Line 1 — bay code + type
		draw_string(font, Vector2(px + 40.0, ry + 14.0), "CV1",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)
		draw_string(font, Vector2(px + 64.0, ry + 14.0), "CARRIER",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
		# Line 2 — hull bar + waypoint/hold status
		_draw_resbar_track(px + 40.0, ry + 24.0, 120, 7, carrier.hull,
			_pct_col(carrier.hull))
		var wp_str: String = "WP%d" % carrier.waypoints.size() \
			if carrier.waypoints.size() > 0 else "HOLD"
		var wp_col := C_ACCENT if carrier.waypoints.size() > 0 else C_DIM
		var wp_w := font.get_string_size(wp_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
		draw_string(font, Vector2(px + PANEL_W - 8.0 - wp_w, ry + 14.0), wp_str,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, wp_col)
		ry += ROW_H + ROW_GAP

	for unit: TUnit in all_wings:
		var row := Rect2(px, ry, PANEL_W, ROW_H)
		_hangar_row_rects[unit.id] = row
		var is_sel := unit.id == _selected_id
		var is_hov := unit.id == _hangar_hover_id
		_draw_wing_cell_frame(row, is_sel, is_hov, not unit.docked)

		# Sprite cell — wing blip drawn nose-up (facing = -PI/2)
		var sprite_center := Vector2(px + 22.0, ry + 20.0)
		var sprite_col := Color(C_DIM, 0.6) if unit.docked else C_ACCENT
		ShipVisuals.draw_icon(self, unit.faction, unit.unit_type, 1, sprite_center,
			sprite_col, 26.0)

		# Bay code + type label (e.g. "B3 Fighter MkII")
		var wdata: WingData = _wing_data_for(unit)
		var bay_code := _bay_code(unit.unit_type, wdata.bay_index if wdata else unit.wing_idx)
		var type_label: String = wdata.type_label() if wdata else unit.unit_type.capitalize()
		var mk_label := _mk_suffix(wdata.model_variant if wdata else 0)

		var ident_x := px + 40.0
		# Line 1 — bay code (accent) + type + Mk (text/dim)
		draw_string(font, Vector2(ident_x, ry + 14.0), bay_code,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)
		var name_col := C_DIM if unit.docked else C_TEXT
		draw_string(font, Vector2(ident_x + 24.0, ry + 14.0),
			"%s %s" % [type_label, mk_label],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, name_col)

		# Live craft count badge — line 1 right, colour by completeness.
		var live_count: int = _wing_craft(unit.wing_idx, unit.team).size()
		var max_count: int = wdata.max_craft if wdata else maxi(live_count, 1)
		if max_count > 1:
			var count_str := "%d/%d" % [live_count, max_count]
			var count_col: Color = C_TEXT if live_count == max_count \
				else (C_WARN if live_count > 0 else C_DANGER)
			var cw := font.get_string_size(count_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			draw_string(font, Vector2(px + PANEL_W - 8.0 - cw, ry + 14.0), count_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, count_col)

		# Line 2 — HP bar + order/dock/pilot status.
		var mean_hull: float = _wing_mean_hull(unit.wing_idx, unit.team) if max_count > 1 else unit.hull
		_draw_resbar_track(ident_x, ry + 24.0, 120, 7, mean_hull, _pct_col(mean_hull))

		var status_str: String
		var status_col: Color
		if _wing_is_dry(unit) and not unit.docked:
			status_str = "WINCHESTER"
			status_col = C_DANGER
		elif unit.docked:
			# A wing relaunches as a group: status must track the SLOWEST craft
			# (max dock_timer) and only read READY when every craft is ready —
			# not the leader's own timer (which can finish first on a damaged wing).
			var hwd: WingData = _wing_data_for(unit)
			var hmulti: bool = hwd != null and hwd.max_craft > 1
			var hready: bool = _wing_all_ready_to_launch(unit.wing_idx, unit.team) if hmulti \
				else unit.dock_timer <= 0.0
			if hready:
				status_str = "READY"
				status_col = C_ACCENT
			else:
				var hleft: float = _wing_max_dock_timer(unit.wing_idx, unit.team) if hmulti \
					else unit.dock_timer
				status_str = "REARM %ds" % maxi(1, int(ceil(hleft)))
				status_col = C_WARN
		else:
			status_str = _order_code(unit.order)
			status_col = _order_code_col(unit.order)
		var sw := font.get_string_size(status_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
		draw_string(font, Vector2(px + PANEL_W - 8.0 - sw, ry + 14.0), status_str,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, status_col)

		ry += ROW_H + ROW_GAP


# Wings-panel cell chrome: fill tier + 6px left state rail (accent flying /
# dim docked) + selected = C_PANEL_HI fill + 1.5px accent border. Hover lifts
# the fill toward the faint-green button-hover tone.
func _draw_wing_cell_frame(row: Rect2, selected: bool, hover: bool,
		flying: bool) -> void:
	var bg: Color
	if selected:
		bg = C_PANEL_HI
	elif hover:
		bg = Color(0.05, 0.14, 0.09)
	else:
		bg = C_PANEL
	draw_rect(row, bg)
	# Left state rail (6px)
	var rail_col: Color = C_ACCENT if flying else C_DIM
	draw_rect(Rect2(row.position.x, row.position.y, 6.0, row.size.y), rail_col)
	if selected:
		draw_rect(row, C_ACCENT, false, 1.5)
	else:
		draw_rect(row, C_HUD_BDR, false, 1.0)


# Bay letter derived from wing class — A scouts, B fighters, C bombers, etc.
# The table lives on WingData so the debrief roster reads the same scheme; this
# overload exists because the HUD has a role-key string, not a WingData.
func _bay_code(wtype: String, bay_index: int) -> String:
	var wt: int = int(WingData.WingType.get(wtype, -1))
	return "%s%d" % [String(WingData.TAG_LETTER.get(wt, "W")), bay_index + 1]


func _mk_suffix(model_variant: int) -> String:
	match model_variant:
		0: return "MkIII"   # current generation
		1: return "MkII"    # outdated
		2: return "MkI"     # obsolete
	return ""


func _order_code(order: int) -> String:
	match order:
		WingOrder.ESCORT:    return "ESC"
		WingOrder.ATTACK:    return "ATK"
		WingOrder.STRIKE:    return "STRK"
		WingOrder.PATROL:    return "PTL"
		WingOrder.RECALL:    return "RCL"
		WingOrder.RECON:     return "REC"
		WingOrder.WAYPOINT:  return "WPT"
	return "---"


func _order_code_col(order: int) -> Color:
	match order:
		WingOrder.STRIKE, WingOrder.ATTACK: return C_WARN
		WingOrder.RECALL:                   return C_TRANSPORT
		WingOrder.RECON:                    return C_ACCENT
	return C_DIM


# Bottom bar shown when the selected wing is docked — wing info, HP, rearm timer, LAUNCH.
func _draw_docked_wing_panel(su: TUnit, font: Font) -> void:
	var panel_h := 72.0
	var panel_y := 720.0 - panel_h
	draw_rect(Rect2(0, panel_y, 1280, panel_h), C_HUD_BG)
	draw_line(Vector2(0, panel_y), Vector2(1280, panel_y), C_HUD_BDR, 1.0)

	var wdata: WingData = _wing_data_for(su)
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

	# Rearm section — right of info area. Multi-craft wings: every live craft
	# must be docked and rearmed before the LAUNCH button arms.
	var wd_max: int = wdata.max_craft if wdata else 1
	var ready: bool = _wing_all_ready_to_launch(su.wing_idx, su.team) if wd_max > 1 \
		else su.dock_timer <= 0.0
	var rearm_left: float = _wing_max_dock_timer(su.wing_idx, su.team) if wd_max > 1 \
		else su.dock_timer
	var rearm_total: float = _wing_max_dock_total(su.wing_idx, su.team) if wd_max > 1 \
		else su.dock_total
	if ready:
		# LAUNCH — primary action: raised fill + pulsing accent border.
		_btn_launch_wing = Rect2(440, panel_y + 10, 400, 50)
		var lbg  := Color(0.05, 0.14, 0.09) if _launch_wing_hover else C_PANEL_HI
		var lbdr_a: float = 0.65 + absf(sin(_pulse)) * 0.35
		draw_rect(_btn_launch_wing, lbg)
		draw_rect(Rect2(_btn_launch_wing.position.x, _btn_launch_wing.position.y,
			3.0, _btn_launch_wing.size.y), C_ACCENT)
		draw_rect(_btn_launch_wing, Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, lbdr_a), false, 1.5)
		var lbl := "[ LAUNCH ]"
		var lw := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
		var lx  := 440.0 + (400.0 - lw) * 0.5
		draw_string(font, Vector2(lx, panel_y + 41), lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 15, C_ACCENT)
	else:
		# Rearming — timer and progress bar, no clickable button
		_btn_launch_wing = Rect2()
		var pct := 1.0 - (rearm_left / maxf(rearm_total, 0.001))
		draw_rect(Rect2(440, panel_y + 10, 400, 50), Color(0.04, 0.06, 0.04))
		draw_rect(Rect2(440, panel_y + 10, 400, 50), C_HUD_BDR, false, 1.0)
		_draw_hull_bar(452, panel_y + 38, 376, 10, pct, C_WARN)
		var secs := int(ceil(rearm_left))
		var rearm_lbl := "REARMING — %ds" % secs
		var rl_w := font.get_string_size(rearm_lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		draw_string(font, Vector2(640.0 - rl_w * 0.5, panel_y + 28), rearm_lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_WARN)


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	# Overlay capture (Part 10). While an overlay owns the screen, the hosted
	# child scene receives its own _input/_gui_input through the tree — we only
	# handle Esc (close) here and otherwise swallow all world input so selection,
	# camera, zoom and the rosette stay frozen behind the scrim.
	if _overlay_active():
		if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
			# The debrief is display-only: the mission was already cleared on the
			# sim tick it resolved (_resolve_mission), so every overlay closes
			# plainly.
			close_overlay()
			get_viewport().set_input_as_handled()
		return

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
					if _hit != null and _hit.is_wing and _is_local_unit(_hit) \
							and not _hit.docked:
						# §16: open order rosette on the wing — normalise to leader
						var _lead: TUnit = _resolve_to_leader_peek(_hit)
						var _target_id: int = _lead.id if _lead != null else _hit.id
						_selected_id      = _target_id
						_rosette_open     = true
						_rosette_wing_id  = _target_id
						_rosette_center   = event.position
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
							submit_command(CommandDataScript.set_order(_rosette_wing_id, _rosette_hover))
						_rosette_open    = false
						_rosette_wing_id = -1
						_rosette_hover   = -1
						queue_redraw()
			MOUSE_BUTTON_LEFT:
				if event.pressed:
					# Minimap click-to-pan takes precedence over selection /
					# waypoint clicks: a press inside the minimap rect starts a
					# pan-drag and consumes the event.
					if _minimap_rect().has_point(event.position):
						_minimap_dragging = true
						cam_pos = _minimap_to_world(event.position)
						queue_redraw()
						return
					_handle_left_click(event.position)
				else:
					_minimap_dragging = false

	if event is InputEventMouseMotion:
		if _minimap_dragging:
			cam_pos = _minimap_to_world(event.position)
			queue_redraw()
		elif _rosette_open:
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
			# Jump button hover
			var prev_jp := _jump_hover
			_jump_hover = _btn_jump.has_point(event.position)
			# Strategic button hover
			var prev_st := _strategic_hover
			_strategic_hover = _btn_strategic.has_point(event.position)
			# In-system jump chip hover (Agent #6)
			var prev_ts := _insysjump_hover
			_insysjump_hover = _btn_insysjump.has_point(event.position)
			# Shop / Drydock context-button hover (Part 6)
			var prev_sh := _shop_hover
			_shop_hover = _btn_shop.has_point(event.position)
			var prev_dd := _drydock_hover
			_drydock_hover = _btn_drydock.has_point(event.position)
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
					or prev_jp != _jump_hover \
					or prev_st != _strategic_hover \
					or prev_ts != _insysjump_hover \
					or _insysjump_armed \
					or prev_sh != _shop_hover or prev_dd != _drydock_hover \
					or prev_hh != _hangar_hover_id or prev_lw != _launch_wing_hover:
				queue_redraw()

	if event is InputEventKey:
		_held_keys[event.keycode] = event.pressed
		if event.pressed:
			match event.keycode:
				KEY_SPACE:
					# Pause is single-player only. One peer pausing would stop
					# it reporting to the tick barrier, freezing the sim for
					# EVERYONE (surfaced as WAITING FOR PLAYERS on every other
					# client) — so the key is simply inert in a match.
					if not _mp_active():
						_paused = not _paused
						queue_redraw()
				KEY_F11:
					_perf_dump()
				KEY_F3:
					_perf_hud_visible = not _perf_hud_visible
					queue_redraw()
				KEY_J:
					# Arm the Carrier In-System Jump (chip-click equivalent).
					var jc: TUnit = _units.get(_carrier_id) as TUnit
					if jc != null and jc.insys_jump_remaining <= 0.0 \
							and jc.insys_jump_cooldown <= 0.0:
						_insysjump_armed = not _insysjump_armed
						SoundManager.ui_click()
					queue_redraw()
				KEY_ESCAPE:
					if _insysjump_armed:
						_insysjump_armed = false
					elif _rosette_open:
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
				# Signature ability hotkeys (Ping/Dive/Salvo/Flak/Cloak/Surge/
				# Long Lance/Siege) are gone — abilities now fire from passive AI
				# triggers (proximity, target class, charge state, order context).
				# The _try_fire_*_for handlers stay in place as AI-internal calls;
				# see per-unit AI branches in _move_wing / _capital_ai_step.
				#
				# [V] cycles per-wing stance toggles (AUTO-SALVO / AUTO-SIEGE /
				# HOLD-GROUND etc). Each press flips the next stance registered on
				# the selected wing leader. Stance defaults are ON — flip OFF to
				# hold fire, opt out of an auto-behavior, etc.
				KEY_V:
					if _selected_id in _units and _units[_selected_id].is_wing:
						var sw: TUnit = _resolve_to_leader_peek(_units[_selected_id])
						if sw and not sw.stance.is_empty():
							var keys: Array = sw.stance.keys()
							var i: int = sw.stance_cursor % keys.size()
							submit_command(CommandDataScript.stance_toggle(sw.id, String(keys[i])))
							sw.stance_cursor = (i + 1) % keys.size()
				# Right-click carrier waypoint clear
				KEY_X:
					if _selected_id in _units and _units[_selected_id].is_wing:
						submit_command(CommandDataScript.clear_waypoints(_units[_selected_id].id))
					elif _carrier_id in _units:
						submit_command(CommandDataScript.clear_waypoints(_carrier_id))
					queue_redraw()


func _hotkey_order(order: int) -> void:
	if _selected_id in _units and _units[_selected_id].is_wing:
		submit_command(CommandDataScript.set_order(_selected_id, order))
		queue_redraw()


# Scout active sensor ping. Spends one ping_charges on the selected Scout and
# spawns a _pings entry centred on the leader's position; any enemy inside
# PING_RADIUS will be force-revealed for PING_DURATION seconds. Wing-level
# ability — single ping per activation regardless of craft count (5 pings
# would clutter the map and the radius is much larger than formation spread).
# Per-wing stance helpers. Stances default to ON — passive AI triggers read
# `_stance_on(unit, "AUTO-SALVO")` and bail when the player has flipped it off.
# Per-unit agents register their stance keys at spawn (or first use); the
# inspect tooltip auto-renders any registered key.
func _stance_on(unit: TUnit, key: String) -> bool:
	return bool(unit.stance.get(key, true))


func _stance_toggle(unit: TUnit, key: String) -> void:
	unit.stance[key] = not _stance_on(unit, key)
	queue_redraw()


func _try_fire_scout_ping_for(u: TUnit) -> void:
	if u == null or u.unit_type != "SCOUT" or u.docked or u.hull <= 0.0:
		return
	if u.ping_charges <= 0:
		return
	u.ping_charges -= 1
	# Record WHOSE ping this is: it reveals the opposing side, which in PvP is
	# team 0 for a team-1 Scout. Without the team the reveal always landed in
	# team 0's visibility set and a team-1 Scout burned its one charge per
	# sortie for nothing (Agent #5).
	_pings.append({"pos": u.position, "team": u.team,
		"ttl": PING_DURATION, "life": PING_DURATION})
	if SoundManager:
		SoundManager.scan_complete()
	queue_redraw()


# Scout passive ping triggers. Three OR'd gates, all consume the wing's single
# ping_charges (first to fire wins). Caller passes the SCOUT wing leader.
# AUTO-PING stance gates auto-fire (default ON; flip via [V] to hold).
func _try_passive_scout_ping(scout: TUnit) -> void:
	if scout == null or scout.ai_controlled or not scout.is_wing:
		return
	# Charges live on the wing leader (craft_idx == 0). Followers would bail at
	# `ping_charges <= 0` anyway; gate up-front to skip the visibility scan
	# entirely for the four followers in a 5-craft flight.
	if scout.craft_idx != 0:
		return
	if scout.unit_type != "SCOUT" or scout.hull <= 0.0 or scout.docked:
		return
	if scout.ping_charges <= 0:
		return
	if not _stance_on(scout, "AUTO-PING"):
		return
	# Trigger A — first-contact with an enemy capital not previously seen.
	# A capital inside the scout's detect_range that isn't in the ledger
	# trips the ping, then is added to the ledger so it never re-fires.
	var dr2: float = scout.detect_range * scout.detect_range
	for eid: int in _visible_enemy_ids:
		if not (eid in _units):
			continue
		var u: TUnit = _units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		if not _is_capital_target(u):
			continue
		if _scout_seen_capitals.has(u.id):
			continue
		if scout.position.distance_squared_to(u.position) > dr2:
			continue
		_scout_seen_capitals[u.id] = true
		_try_fire_scout_ping_for(scout)
		return
	# Trigger B — RECON sweep arrival at a fresh patrol_center.
	if scout.order == WingOrder.RECON:
		var dest: Vector2 = scout.patrol_center
		if dest != scout.scout_recon_pinged_for \
				and scout.position.distance_to(dest) <= SCOUT_RECON_ARRIVE_DIST:
			scout.scout_recon_pinged_for = dest
			_try_fire_scout_ping_for(scout)
			return
	# Trigger C — forced retreat from a SCOUT_SAFE_DIST breach. Paint the
	# threat as a parting gift before turning tail. Only fires while on
	# RECON order (the order that triggers the safe-distance retreat).
	if scout.order == WingOrder.RECON:
		var sd2: float = SCOUT_SAFE_DIST * SCOUT_SAFE_DIST
		for eid2: int in _visible_enemy_ids:
			if not (eid2 in _units):
				continue
			var e: TUnit = _units[eid2]
			if e.hull <= 0.0 or e.docked:
				continue
			if scout.position.distance_squared_to(e.position) <= sd2:
				_try_fire_scout_ping_for(scout)
				return


# Heavy Fighter Dive Boost. Spends one dive_charges on the leader and stamps
# dive_until + speed_mul on every live craft of the wing — the whole flight
# accelerates together. Expiry handled at the top of _process per craft.
func _try_fire_dive_boost_for(u: TUnit) -> void:
	if u == null or u.unit_type != "HEAVY_FIGHTER" or u.docked or u.hull <= 0.0:
		return
	if u.dive_charges <= 0 or u.speed_mul > 1.0:
		return
	u.dive_charges -= 1
	for c: TUnit in _wing_craft(u.wing_idx, u.team):
		c.speed_mul  = DIVE_MULT
		c.dive_until = _mission_time + DIVE_DURATION
	if SoundManager:
		SoundManager.jump_tone()
	queue_redraw()


# Torpedo Salvo shared handler. Spends one salvo_charges on the leader and
# fans the salvo across every live craft of the wing — each craft picks its
# own torpedo target and force-fires its bays, bypassing per-hp cooldowns.
# Bombers drain `torpedoes` per hardpoint; capitals have ordnance: "none".
# Aborts (no charge spent) if no craft of the wing can land any torpedo.
func _try_fire_torpedo_salvo_for(leader: TUnit) -> void:
	if leader.salvo_charges <= 0:
		return
	var craft: Array = _wing_craft(leader.wing_idx, leader.team)
	var total_fired := 0
	for c: TUnit in craft:
		if c.docked or c.hull <= 0.0:
			continue
		if c.unit_type == "BOMBER" and c.torpedoes <= 0:
			continue
		var tgt: TUnit = null
		for w: Dictionary in c.weapons:
			if String(w.get("kind", "")) != "torpedo":
				continue
			tgt = _find_target_for_weapon(c, w)
			if tgt != null:
				break
		if tgt == null:
			continue
		for w: Dictionary in c.weapons:
			if String(w.get("kind", "")) != "torpedo":
				continue
			if c.unit_type == "BOMBER" and c.torpedoes <= 0:
				break
			if not _in_arc(c.facing, c.position, tgt.position,
					float(w["arc_center"]), float(w["arc_half"])):
				continue
			w["cd"] = 0.0
			_fire_weapon(c, w, tgt)
			total_fired += 1
	if total_fired == 0:
		return
	leader.salvo_charges -= 1
	if SoundManager:
		SoundManager.wave_alarm()
	queue_redraw()


# Gunship Flak Cloud. Spends one flak_charges on the leader and fans the
# force-fire across every live craft of the wing — each craft empties its
# own cannon + missile hardpoints at any in-arc target, bypassing per-hp
# cooldowns. Each fired weapon still drains its ordnance via _fire_weapon.
# Aborts (no charge spent) if no craft of the wing has any in-range target.
func _try_fire_flak_cloud_for(u: TUnit) -> void:
	if u == null or u.unit_type != "GUNSHIP" or u.docked or u.hull <= 0.0:
		return
	if u.flak_charges <= 0:
		return
	var total_fired := 0
	for c: TUnit in _wing_craft(u.wing_idx, u.team):
		if c.docked or c.hull <= 0.0:
			continue
		for w: Dictionary in c.weapons:
			if not _weapon_can_fire(c, w):
				continue
			var tgt := _find_target_for_weapon(c, w)
			if tgt == null:
				continue
			w["cd"] = 0.0
			_fire_weapon(c, w, tgt)
			total_fired += 1
	if total_fired == 0:
		return
	u.flak_charges -= 1
	if SoundManager:
		SoundManager.wave_alarm()
	queue_redraw()


# Stealth Fighter Cloak. Spends one cloak_charges on the leader and stamps
# cloak_until on every live craft of the wing — the whole flight cloaks
# together. Decloak-on-fire stays per-craft (one craft firing exposes only
# itself for 1 s).
func _try_fire_cloak_for(u: TUnit) -> void:
	if u == null or u.unit_type != "RECON" or u.docked or u.hull <= 0.0:
		return
	if u.cloak_charges <= 0 or u.cloak_until > _mission_time:
		return
	u.cloak_charges -= 1
	for c: TUnit in _wing_craft(u.wing_idx, u.team):
		c.cloak_until = _mission_time + CLOAK_DURATION
	if SoundManager:
		SoundManager.jump_tone()
	queue_redraw()


# Frigate Point-Defense Surge. Spends one surge_charges on the selected Frigate
# and sets surge_until = _mission_time + CAP_SURGE_DURATION. While active every
# cooldown is multiplied by CAP_SURGE_CD_MUL (≈2.5× RPM); the omni missile rack
# also force-fires immediately at the best in-range target. Capitals don't RTB
# so charges only refresh on mission spawn (or via Crash Reload perk).
func _try_fire_pd_surge_for(u: TUnit) -> void:
	if u == null or not u.is_wing or u.unit_type != "FRIGATE" or u.hull <= 0.0:
		return
	if u.surge_charges <= 0 or u.surge_until > _mission_time:
		return
	u.surge_charges -= 1
	u.surge_until   = _mission_time + CAP_SURGE_DURATION
	# Force-fire the omni missile rack(s) at any in-range target ignoring cd
	for w_dict in u.weapons:
		if w_dict["kind"] != "missile":
			continue
		var tgt: TUnit = _find_target_for_weapon(u, w_dict)
		if tgt == null:
			continue
		w_dict["cd"] = 0.0
		_fire_weapon(u, w_dict, tgt)
	if SoundManager:
		SoundManager.wave_alarm()
	queue_redraw()


# Cruiser Siege Mode. Spends one siege_charges on the selected Cruiser and
# anchors it for CAP_SIEGE_DURATION seconds; while active, _steer_toward
# skips motion, _find_target_for_weapon scales every weapon's range by
# CAP_SIEGE_RANGE_MUL, _roll_damage scales damage by CAP_SIEGE_DAMAGE_MUL,
# and _fire_weapon scales fresh cooldowns by CAP_SIEGE_CD_MUL. Capitals
# don't RTB so charges only refresh on mission spawn.
func _try_fire_siege_mode_for(u: TUnit) -> void:
	if u == null or not u.is_wing or u.unit_type != "CRUISER" or u.hull <= 0.0:
		return
	if u.siege_charges <= 0 or u.siege_until > _mission_time:
		return
	# Siege anchors the cruiser, but _apply_hazard_pushback would still drift it
	# inside an asteroid field — breaking the anchor promise. Block activation
	# when standing in a field; the player must clear the hazard before
	# committing siege. No charge consumed on block.
	for h in _hazards:
		if String(h["kind"]) != "asteroid":
			continue
		var hc: Vector2 = h["center"]
		var hr: float   = float(h["radius"])
		if (u.position - hc).length() < hr:
			_notif("SIEGE BLOCKED — CLEAR ASTEROID FIELD", 2.5)
			if SoundManager:
				SoundManager.failure()
			return
	u.siege_charges -= 1
	u.siege_until   = _mission_time + CAP_SIEGE_DURATION
	# Bleed velocity to zero so the anchor is instantaneous.
	u.velocity = Vector2.ZERO
	if SoundManager:
		SoundManager.wave_alarm()
	queue_redraw()


# Cruiser passive Siege Mode trigger. Counts visible capital targets (and the
# primary mission target) inside the siege envelope; commits the 8s anchored
# bombardment when the count reaches CRUISER_SIEGE_TARGET_THRESHOLD. The
# AUTO-SIEGE stance gates the auto-fire (default ON; flip via [V] to suppress).
# _try_fire_siege_mode_for handles the asteroid-field block — an aborted call
# does not consume the charge.
func _try_passive_siege(cruiser: TUnit) -> void:
	if cruiser == null or cruiser.ai_controlled or not cruiser.is_wing:
		return
	if cruiser.unit_type != "CRUISER" or cruiser.hull <= 0.0:
		return
	if cruiser.siege_charges <= 0 or cruiser.siege_until > _mission_time:
		return
	if not _stance_on(cruiser, "AUTO-SIEGE"):
		return
	var siege_range: float = _max_weapon_range(cruiser) * CAP_SIEGE_RANGE_MUL
	var sr2: float = siege_range * siege_range
	var n := 0
	for eid: int in _visible_enemy_ids:
		if not (eid in _units):
			continue
		var u: TUnit = _units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		var counts: bool = _is_capital(u) or u.id == _primary_id
		if not counts:
			continue
		if cruiser.position.distance_squared_to(u.position) <= sr2:
			n += 1
			if n >= CRUISER_SIEGE_TARGET_THRESHOLD:
				break
	if n >= CRUISER_SIEGE_TARGET_THRESHOLD:
		_try_fire_siege_mode_for(cruiser)


# Destroyer passive Long Lance Salvo trigger. Auto-fires the 4-tube alpha when:
#   - target is a heavy capital (cruiser / carrier / support_carrier — frigates
#     and destroyers don't deserve a 4-tube salvo).
#   - all torpedo tubes are off cooldown (the alpha lands on one frame).
#   - at least one tube has the target in arc + range.
#   - salvo charge available; AUTO-SALVO stance on (default ON).
# _try_fire_torpedo_salvo_for handles the per-tube fan-out and charge spend.
func _try_passive_long_lance(destroyer: TUnit, target: TUnit) -> void:
	if destroyer == null or destroyer.ai_controlled or not destroyer.is_wing:
		return
	if destroyer.unit_type != "DESTROYER" or destroyer.hull <= 0.0:
		return
	if destroyer.salvo_charges <= 0:
		return
	if not _stance_on(destroyer, "AUTO-SALVO"):
		return
	if target == null or target.hull <= 0.0:
		return
	# Heavy capital only — cruiser-or-heavier on either team-0 NPC or team-1 enemy.
	var heavy: bool = target.is_carrier \
		or target.unit_type == "cruiser" or target.unit_type == "CRUISER"
	if not heavy:
		return
	var any_in_arc := false
	var to_t: float = (target.position - destroyer.position).angle()
	var rel: float = wrapf(to_t - destroyer.facing, -PI, PI)
	var d: float = destroyer.position.distance_to(target.position)
	for w: Dictionary in destroyer.weapons:
		if String(w.get("kind", "")) != "torpedo":
			continue
		# All tubes must be off cooldown — the alpha is one frame, not a drip.
		if float(w.get("cd", 0.0)) > 0.0:
			return
		if d > float(w.get("range", 0.0)):
			continue
		var arc_c: float = float(w.get("arc_center", 0.0))
		var arc_h: float = float(w.get("arc_half", PI))
		if absf(wrapf(rel - arc_c, -PI, PI)) <= arc_h:
			any_in_arc = true
	if not any_in_arc:
		return
	_try_fire_torpedo_salvo_for(destroyer)


# Frigate passive Point-Defense Surge trigger. Two saturation conditions, OR'd:
#   A. enemy missile saturation — at least FRIGATE_SURGE_MISSILE_THRESHOLD enemy
#      missiles tracking any friendly capital sit within
#      FRIGATE_SURGE_MISSILE_RADIUS px of the frigate (interceptable distance).
#   B. fighter swarm — at least FRIGATE_SURGE_FIGHTER_THRESHOLD enemy fighters
#      or HFs sit within FRIGATE_SURGE_FIGHTER_RADIUS px.
# AUTO-SURGE stance gates the auto-fire (default ON; flip via [V] to hold).
func _try_passive_pd_surge(frigate: TUnit) -> void:
	if frigate == null or frigate.ai_controlled or not frigate.is_wing:
		return
	if frigate.unit_type != "FRIGATE" or frigate.hull <= 0.0:
		return
	if frigate.surge_charges <= 0 or frigate.surge_until > _mission_time:
		return
	if not _stance_on(frigate, "AUTO-SURGE"):
		return
	# Trigger A — count inbound missiles on friendly capitals near this frigate.
	var mr2: float = FRIGATE_SURGE_MISSILE_RADIUS * FRIGATE_SURGE_MISSILE_RADIUS
	var inbound: int = 0
	for p: Dictionary in _enemy_projectiles_near(frigate.position, FRIGATE_SURGE_MISSILE_RADIUS):
		if String(p["kind"]) != "missile":
			continue
		var pos: Vector2 = p["pos"]
		if frigate.position.distance_squared_to(pos) > mr2:
			continue
		var tid: int = int(p.get("target_id", -1))
		if not (tid in _units):
			continue
		var tgt: TUnit = _units[tid]
		if tgt.team != frigate.team:
			continue
		var is_cap: bool = tgt.is_carrier or tgt.is_npc_capital \
			or tgt.unit_type == "FRIGATE" \
			or tgt.unit_type == "DESTROYER" \
			or tgt.unit_type == "CRUISER"
		if not is_cap:
			continue
		inbound += 1
		if inbound >= FRIGATE_SURGE_MISSILE_THRESHOLD:
			_try_fire_pd_surge_for(frigate)
			return
	# Trigger B — fighter pack inside intercept radius.
	var fr2: float = FRIGATE_SURGE_FIGHTER_RADIUS * FRIGATE_SURGE_FIGHTER_RADIUS
	var n_fighters: int = 0
	for eid: int in _visible_enemy_ids:
		if not (eid in _units):
			continue
		var u: TUnit = _units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		if u.unit_type != "FIGHTER" and u.unit_type != "HEAVY_FIGHTER":
			continue
		if frigate.position.distance_squared_to(u.position) <= fr2:
			n_fighters += 1
			if n_fighters >= FRIGATE_SURGE_FIGHTER_THRESHOLD:
				_try_fire_pd_surge_for(frigate)
				return


# Frigate picket destination — slot FRIGATE_PICKET_DISTANCE px ahead of the
# carrier along the nearest-visible-enemy vector. Falls back to carrier facing
# when nothing is visible. Used by the FRIGATE ESCORT branch in place of the
# default trail offset.
func _frigate_picket_dest(carrier: TUnit) -> Vector2:
	var pick: TUnit = _nearest_visible_enemy(carrier.position, [], carrier.team)
	var dir: Vector2
	if pick != null:
		dir = (pick.position - carrier.position).normalized()
	else:
		dir = Vector2.RIGHT.rotated(carrier.facing)
	return carrier.position + dir * FRIGATE_PICKET_DISTANCE


# Stealth Fighter passive Dagger Run — pop cloak when an engaged capital
# target sits inside the approach window (700–1200 px). The existing pursuit
# closes under cloak; weapon AI commits the torpedo + missile when range
# permits, and the per-shot 1s decloak window stays per-craft. AUTO-CLOAK
# stance gates the auto-fire (default ON; flip via [V] to hold the charge).
func _try_stealth_dagger_cloak(wing: TUnit, target: TUnit) -> void:
	if wing == null or not wing.is_wing:
		return
	# Skip for followers — charges live on the leader and the cloak stamp
	# fans out to every craft via _try_fire_cloak_for. Running this for each
	# follower forces a leader lookup + capital test + range test that would
	# bail at `cloak_charges <= 0` anyway.
	if wing.craft_idx != 0:
		return
	if wing.unit_type != "RECON" or wing.hull <= 0.0:
		return
	if target == null or target.hull <= 0.0:
		return
	if not _is_capital(target):
		return
	if not _stance_on(wing, "AUTO-CLOAK"):
		return
	var leader: TUnit = wing
	if leader.cloak_charges <= 0:
		return
	if leader.cloak_until > _mission_time:
		return
	var d: float = wing.position.distance_to(target.position)
	if d < STEALTH_CLOAK_TRIGGER_MIN or d > STEALTH_CLOAK_TRIGGER_MAX:
		return
	_try_fire_cloak_for(leader)


# Gunship passive Flak Cloud trigger. Two saturation conditions, OR'd:
#   A. enemy swarm — count visible team-1 units inside GUNSHIP_FLAK_ENEMY_RADIUS
#      of the gunship; trigger at >= GUNSHIP_FLAK_ENEMY_THRESHOLD.
#   B. inbound missile — any enemy missile inside GUNSHIP_FLAK_MISSILE_RADIUS of
#      the gunship or its current protectee triggers immediately.
# AUTO-FLAK stance gates auto-fire (default ON; flip via [V] to hold).
func _try_passive_flak_cloud(gunship: TUnit) -> void:
	if gunship == null or gunship.ai_controlled or not gunship.is_wing:
		return
	# Charges live on the wing leader. Skip the projectile scan + visibility
	# walk for the four followers in a 5-craft flight (they'd bail at
	# `flak_charges <= 0` anyway).
	if gunship.craft_idx != 0:
		return
	if gunship.unit_type != "GUNSHIP" or gunship.hull <= 0.0 or gunship.docked:
		return
	if gunship.flak_charges <= 0:
		return
	if not _stance_on(gunship, "AUTO-FLAK"):
		return
	# Trigger A — enemy swarm inside flak radius.
	var er2: float = GUNSHIP_FLAK_ENEMY_RADIUS * GUNSHIP_FLAK_ENEMY_RADIUS
	var n_enemies: int = 0
	for eid: int in _visible_enemy_ids:
		if not (eid in _units):
			continue
		var u: TUnit = _units[eid]
		if u.hull <= 0.0 or u.docked:
			continue
		if gunship.position.distance_squared_to(u.position) <= er2:
			n_enemies += 1
			if n_enemies >= GUNSHIP_FLAK_ENEMY_THRESHOLD:
				_try_fire_flak_cloud_for(gunship)
				return
	# Trigger B — inbound missile near the gunship or its protectee.
	var protectee: TUnit = _gunship_protectee(gunship)
	var mr2: float = GUNSHIP_FLAK_MISSILE_RADIUS * GUNSHIP_FLAK_MISSILE_RADIUS
	# Query around the larger of (gunship, protectee) — when a protectee exists
	# we widen the search to cover both anchors with one bucket scan.
	var scan_radius: float = GUNSHIP_FLAK_MISSILE_RADIUS
	var scan_anchor: Vector2 = gunship.position
	if protectee != null:
		var split: float = gunship.position.distance_to(protectee.position) * 0.5
		scan_anchor = (gunship.position + protectee.position) * 0.5
		scan_radius = GUNSHIP_FLAK_MISSILE_RADIUS + split
	for p: Dictionary in _enemy_projectiles_near(scan_anchor, scan_radius):
		if String(p["kind"]) != "missile":
			continue
		var pos: Vector2 = p["pos"]
		if gunship.position.distance_squared_to(pos) <= mr2:
			_try_fire_flak_cloud_for(gunship)
			return
		if protectee != null and protectee.position.distance_squared_to(pos) <= mr2:
			_try_fire_flak_cloud_for(gunship)
			return


# Fighter passive Split-S evasion trigger. Two trigger gates, OR'd. Runs on
# the wing leader (charges live there); the leader scans every live craft of
# the wing for threats, and on fire stamps the speed/turn boost on every
# craft. AUTO-SPLITS stance gates auto-fire (default ON; flip via [V] to hold).
func _try_passive_split_s(wing: TUnit, delta: float) -> void:
	if wing == null or not wing.is_wing:
		return
	# Skip for followers — charges live on the leader, the leader scans every
	# craft for threats, and on fire the stamp fans out to all craft. Running
	# this for each follower would re-scan all projectiles + visible enemies
	# 5× per frame.
	if wing.craft_idx != 0:
		return
	if wing.unit_type != "FIGHTER" or wing.hull <= 0.0 or wing.docked:
		return
	var leader: TUnit = wing
	if leader.splits_charges <= 0:
		return
	if leader.splits_until > _mission_time:
		return
	# Hysteresis: don't re-fire while the cooldown window is open. Prevents
	# strobing on a wing under sustained missile fire.
	if leader.splits_cooldown_until > _mission_time:
		return
	if not _stance_on(wing, "AUTO-SPLITS"):
		return
	var craft: Array = _wing_craft(wing.wing_idx, wing.team)
	# Trigger A — inbound missile homing on any craft inside trip radius.
	var mr2: float = FIGHTER_SPLITS_MISSILE_RADIUS * FIGHTER_SPLITS_MISSILE_RADIUS
	# Use the leader as the bucket scan anchor; followers in formation are
	# always within ~150 px (V-wedge) of the leader, and FIGHTER_SPLITS_MISSILE_RADIUS
	# (250 px) + leader-to-follower offset fits comfortably in the bucket ring.
	var split_scan: float = FIGHTER_SPLITS_MISSILE_RADIUS + 200.0
	for p: Dictionary in _inbound_projectiles_near(wing.team, leader.position, split_scan):
		if String(p["kind"]) != "missile":
			continue
		var tid: int = int(p.get("target_id", -1))
		var hit: bool = false
		for c: TUnit in craft:
			if c.hull <= 0.0 or c.docked:
				continue
			if tid != c.id:
				continue
			if c.position.distance_squared_to(p["pos"]) <= mr2:
				hit = true
				break
		if hit:
			_fire_split_s(leader)
			return
	# Trigger B — sustained tail-chase. Any craft of the wing with an enemy
	# small craft inside its rear arc and FIGHTER_SPLITS_TAIL_RANGE px ticks
	# the wing-level fighter_tail_timer (stored on the leader). Once the
	# accumulated time crosses FIGHTER_SPLITS_TAIL_S, the whole wing reflexes.
	var tr2: float = FIGHTER_SPLITS_TAIL_RANGE * FIGHTER_SPLITS_TAIL_RANGE
	var any_chaser: bool = false
	var visible: Dictionary = _visible_to(wing)
	for c2: TUnit in craft:
		if c2.hull <= 0.0 or c2.docked:
			continue
		var rear_facing: float = wrapf(c2.facing + PI, -PI, PI)
		for eid: int in visible:
			if not (eid in _units):
				continue
			var u: TUnit = _units[eid]
			if u.hull <= 0.0 or u.docked or not u.is_wing:
				continue
			if c2.position.distance_squared_to(u.position) > tr2:
				continue
			var to_chaser: float = (u.position - c2.position).angle()
			var arc_d: float = absf(wrapf(to_chaser - rear_facing, -PI, PI))
			if arc_d <= FIGHTER_REAR_ARC_HALF:
				any_chaser = true
				break
		if any_chaser:
			break
	if any_chaser:
		leader.fighter_tail_timer += delta
		if leader.fighter_tail_timer >= FIGHTER_SPLITS_TAIL_S:
			_fire_split_s(leader)
			return
	else:
		leader.fighter_tail_timer = maxf(0.0, leader.fighter_tail_timer - delta)


# Stamp Split-S state on every live craft of the FIGHTER wing. Decrements the
# leader's charge; resets the tail timer. Decay back to baseline runs in the
# global tick loop (speed_mul + turn_rate restored when splits_until expires).
func _fire_split_s(leader: TUnit) -> void:
	leader.splits_charges -= 1
	leader.fighter_tail_timer = 0.0
	leader.splits_cooldown_until = _mission_time + FIGHTER_SPLITS_DURATION + FIGHTER_SPLITS_COOLDOWN
	for c: TUnit in _wing_craft(leader.wing_idx, leader.team):
		if c.hull <= 0.0:
			continue
		c.splits_until = _mission_time + FIGHTER_SPLITS_DURATION
		c.speed_mul = FIGHTER_SPLITS_SPEED_MUL
		c.turn_rate = c.turn_rate * FIGHTER_SPLITS_TURN_MUL
	if SoundManager:
		SoundManager.wave_alarm()
	queue_redraw()


# True when an in-flight missile/torpedo should drop its lock on this unit:
# active cloak (not in the post-shot decloak window) OR active Fighter Split-S.
func _missile_lock_broken(u: TUnit) -> bool:
	if u.cloak_until > _mission_time and u.cloak_decloak_until <= _mission_time:
		return true
	if u.splits_until > _mission_time:
		return true
	return false


# Gunship protectee picker. Returns the nearest valid friendly inside
# GUNSHIP_SCREEN_RADIUS. Eligible: player carrier, NPC capital, Bomber wing,
# Heavy Fighter wing. Returns null when no protectee is in range — the gunship
# falls through to standard escort/engage behaviour.
func _gunship_protectee(gunship: TUnit) -> TUnit:
	# Bucket-narrow to same-team candidates inside GUNSHIP_SCREEN_RADIUS. The
	# helper applies hull/dock + radius checks; we keep the eligibility filter
	# (carrier / NPC capital / Bomber / Heavy Fighter) and closest-pick logic.
	var best: TUnit = null
	var best_d2: float = INF
	for u: TUnit in _bucket_unit_candidates(gunship.position, gunship.team, GUNSHIP_SCREEN_RADIUS):
		if u == gunship:
			continue
		var eligible: bool = u.is_carrier or u.is_npc_capital \
			or (u.is_wing and (u.unit_type == "BOMBER" or u.unit_type == "HEAVY_FIGHTER"))
		if not eligible:
			continue
		var d2: float = gunship.position.distance_squared_to(u.position)
		if d2 < best_d2:
			best = u
			best_d2 = d2
	return best


func _try_delete_waypoint(screen_pos: Vector2) -> bool:
	# Hit-test ONLY — the actual remove_at happens in _apply_command so the
	# mutation stays on the command path. Returns true if a waypoint was hit
	# (and a DELETE_WAYPOINT command submitted), false otherwise.
	var hit_r: float = 14.0 / cam_zoom
	# Check selected wing waypoints first
	if _selected_id in _units:
		var sw: TUnit = _units[_selected_id]
		if sw.is_wing:
			for i in sw.waypoints.size():
				var wp: Vector2 = sw.waypoints[i]
				if w2s(wp).distance_to(screen_pos) <= hit_r * cam_zoom:
					submit_command(CommandDataScript.delete_waypoint(sw.id, i))
					return true
	# Fall back to carrier waypoints
	if not (_carrier_id in _units):
		return false
	var carrier: TUnit = _units[_carrier_id]
	for i in carrier.waypoints.size():
		var wp: Vector2 = carrier.waypoints[i]
		if w2s(wp).distance_to(screen_pos) <= hit_r * cam_zoom:
			submit_command(CommandDataScript.delete_waypoint(_carrier_id, i))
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
			submit_command(CommandDataScript.launch_wing(dw.id))
			queue_redraw()
			return

	# Resupply button
	if _btn_resupply.has_point(screen_pos) and _can_call_resupply():
		submit_command(CommandDataScript.call_resupply())
		queue_redraw()
		return

	# STRATEGIC button — opens the strategic-map overlay (Part 3): WarMapDisplay
	# + 3 mission candidates + sector intel. DESIGNATE sets the persistent target
	# (no scene swap); the player then flies there via travel jump points. Always
	# enabled.
	if _btn_strategic.has_point(screen_pos):
		# The strategic map is a campaign surface with nothing to show in a
		# skirmish. In a campaign match it opens like single-player but does not
		# pause the sim (_overlay_pauses_sim).
		if not _mp_skirmish():
			_open_strategic_overlay()
		queue_redraw()
		return

	# SHOP button (Part 6) — base-gated. Opens the loadout/shop overlay (Part 7)
	# when that landing exists, else a placeholder overlay.
	if _btn_shop.has_point(screen_pos):
		if _carrier_at_friendly_base():
			_open_shop_overlay()
			queue_redraw()
		return

	# DRYDOCK button (Part 6) — base-gated. Opens the drydock repair overlay.
	if _btn_drydock.has_point(screen_pos):
		if _carrier_at_friendly_base():
			_open_drydock_overlay()
			queue_redraw()
		return

	# In-system jump chip (Agent #6) — ARMS the ability. The next empty-space
	# left-click picks the destination and submits the networked command. Clicking
	# the chip again (or Esc) disarms. Blocked while channeling or on cooldown.
	if _btn_insysjump.has_point(screen_pos):
		var ijc: TUnit = _units.get(_carrier_id) as TUnit
		if ijc != null and ijc.insys_jump_remaining <= 0.0 and ijc.insys_jump_cooldown <= 0.0:
			_insysjump_armed = not _insysjump_armed
			SoundManager.ui_click()
		queue_redraw()
		return

	# Jump button — only fires when the carrier is parked on a travel jump point
	# with enough fuel; hands off to _begin_jump (war tick + sector load). Allowed
	# while a mission is active OR after it has resolved (post-debrief jumping is
	# pure navigation — Part 8). The brief success/failure banner window blocks it.
	if _btn_jump.has_point(screen_pos):
		var jn := _carrier_on_travel_jp()
		if jn >= 0 and GameManager.fuel >= JUMP_FUEL_COST and _can_navigate():
			_begin_jump(jn)
			queue_redraw()
		return

	# (No RETREAT button — abandoning a designated mission is now done by jumping
	# out via a normal travel jump point, which resolves it as a withdrawal; see
	# _begin_jump.)

	# Check order buttons first
	for i in _order_btn_rects.size():
		if _order_btn_rects[i].has_point(screen_pos):
			if _selected_id in _units:
				submit_command(CommandDataScript.set_order(_selected_id, i))
			queue_redraw()
			return

	var world_pos := s2w(screen_pos)

	# Armed in-system jump — this world click IS the destination. Consumes the
	# click before selection / waypoint handling so arming never fights the
	# normal left-click verbs. Clamped to CARRIER_INSYS_JUMP_RANGE (clamping, not
	# rejecting, so a long click still does the sensible thing).
	if _insysjump_armed and _carrier_id in _units:
		_insysjump_armed = false
		var ijsrc: TUnit = _units[_carrier_id]
		var ijdest: Vector2 = _clamp_insys_jump_dest(ijsrc.position, world_pos)
		submit_command(CommandDataScript.carrier_jump(_carrier_id, ijdest))
		queue_redraw()
		return

	# Click on enemy → set as strike target for selected wing
	var clicked_enemy := _unit_at(world_pos, 1 - _local_team)
	if clicked_enemy != null and _selected_id in _units:
		var su: TUnit = _resolve_to_leader_peek(_units[_selected_id])
		if su != null and su.is_wing:
			_selected_id = su.id
			submit_command(CommandDataScript.set_strike_target(su.id, clicked_enemy.id))
			queue_redraw()
			return

	# Click on friendly wing or carrier → select it (normalise wings to leader)
	var clicked_friendly := _unit_at(world_pos, _local_team)
	if clicked_friendly != null and (clicked_friendly.is_wing or clicked_friendly.is_carrier):
		var sel_target: TUnit = _resolve_to_leader_peek(clicked_friendly)
		_selected_id = sel_target.id if sel_target != null else clicked_friendly.id
		queue_redraw()
		return

	# Click on world → wing waypoint if wing selected, else carrier waypoint
	if _selected_id in _units:
		var sel: TUnit = _resolve_to_leader_peek(_units[_selected_id])
		if sel != null and sel.is_wing and not sel.docked:
			_selected_id = sel.id
			submit_command(CommandDataScript.add_waypoint(sel.id, world_pos))
			queue_redraw()
			return
	if _carrier_id in _units:
		submit_command(CommandDataScript.add_waypoint(_carrier_id, world_pos))
		queue_redraw()


# ---------------------------------------------------------------------------
# Spawn
# ---------------------------------------------------------------------------

func _spawn_all() -> void:
	# Co-located campaign battle (M3): if the current sector holds another
	# commander alongside the local human, the StrategicConductor hands back a
	# BattleSpec. Must run before _resolve_local_team, which reads the roster.
	# No-op in single-commander play and in a networked match.
	_maybe_begin_co_located_battle()
	# Resolve which SIDE the local player is on before anything spawns — fog,
	# colours and the HUD all read it, and the local carrier's own team comes
	# from it. Single-player (and any team-0 peer) stays 0. (Agent #5.)
	_local_team = _resolve_local_team()
	if _mp_skirmish():
		# Multiplayer skirmish: spawn EVERY player's fleet in ROSTER ORDER — the same
		# order on every client. This is load-bearing, not tidiness: unit ids are
		# handed out by spawn order, and commands address units by id. Spawning
		# "mine first, then the others" (the obvious shape) gives the host and the
		# client different id assignments, so the state hash diverges on tick 0
		# and every command lands on a different unit. Caught by the two-client
		# smoke test (tests/tools/MpMatchTest.gd).
		_spawn_match_fleets()
	elif _battle_roster != null:
		_spawn_battle_fleets()
	else:
		# Persistent entities — minted once on first boot; guarded against re-mint
		# so a sector reload keeps the same carrier + wings.
		_spawn_carrier()
		_spawn_wings()
	# Transient battlefield — rebuilt on every sector load.
	_spawn_sector_contents()


# The per-sector transient battlefield: jump points, hazards, starfield, and the
# enemy / objective spawn. Called on first boot (via _spawn_all) and on every
# sector reload (via _load_sector) — never spawns the persistent carrier / wings.
func _spawn_sector_contents() -> void:
	# Campaign-only furniture. A networked SKIRMISH is a single tactical battle
	# on one map (spec §8): there is nowhere to travel to, no friendly base to
	# dock at, and no ambient stealth encounter to seed, so the travel jump
	# points must not exist in the first place. A networked CAMPAIGN match keeps
	# all of it, exactly like single-player (§11.7 WP4).
	if not _mp_skirmish():
		_setup_jump_points()
		_setup_travel_jps()
		_spawn_sector_base()
	_spawn_hazards()
	_generate_starfield()
	_encounter_timer = 180.0

	# Multiplayer skirmish: the match IS the battlefield (spec §8 — v1 networked
	# play is a tactical skirmish, not a shared persistent campaign). The
	# campaign's ambient war garrison is suppressed entirely; in co-op the AI
	# fleet is built instead, and in PvP the only hulls on the map are the
	# players'. (Agent #5 / #7.) A campaign match falls through to the ambient
	# garrison + mission spawn below, like single-player.
	if _mp_skirmish():
		if NetManager.is_coop():
			_spawn_coop_ai_fleet()
		return

	# Ambient war presence (Part 4): paint the live sector garrison from the
	# sector's enemy_fleet / friendly_fleet dicts BEFORE the mission match.
	# Mission types that mint their own complete composition return AMBIENT_NONE
	# from _sector_spawn_policy, so nothing double-spawns.
	var policy: int = _sector_spawn_policy(_current_sector_idx)
	if policy != AMBIENT_NONE:
		_spawn_sector_fleets(_current_sector_idx, policy)

	# With no active mission, the ambient garrison IS the battlefield — there is
	# no objective spawn to run. (The Part 1/Part 3 designation handoff sets
	# _mission when the player arrives at a designated target.)
	if _mission == null:
		return

	var fleet := _mission.enemy_fleet_snapshot
	var mtype: MissionData.MissionType = _mission.mission_type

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
		MissionData.MissionType.RELIEVE:
			_spawn_relieve()
		MissionData.MissionType.LOGISTIC_STRIKE:
			_spawn_logistic_strike(fleet)
		_:
			_spawn_enemy_fleet(fleet)


# ---------------------------------------------------------------------------
# Ambient war presence (Part 4)
# ---------------------------------------------------------------------------

# Decide how the carrier's current sector should paint its standing garrison.
# Mission types that already mint a complete composition (BATTLE / RELIEVE /
# SWEEP / INTERCEPT / LOGISTIC_STRIKE / RECON / DEFEND) return AMBIENT_NONE so
# the ambient pass doesn't double-spawn on top of the scripted mission set.
# Otherwise the policy keys off the sector's control state: contested sectors
# show both garrisons (AMBIENT_FULL), enemy-held sectors show the enemy garrison,
# friendly-held sectors show the allied garrison.
func _sector_spawn_policy(sector_idx: int) -> int:
	if sector_idx < 0 or sector_idx >= WarStateManager.sectors.size():
		return AMBIENT_NONE
	# A designated/active mission that builds its own fleet owns the spawn.
	if _mission != null:
		match _mission.mission_type:
			MissionData.MissionType.BATTLE, \
			MissionData.MissionType.RELIEVE, \
			MissionData.MissionType.SWEEP, \
			MissionData.MissionType.INTERCEPT, \
			MissionData.MissionType.LOGISTIC_STRIKE, \
			MissionData.MissionType.RECON, \
			MissionData.MissionType.DEFEND:
				return AMBIENT_NONE
	var s: SectorData = WarStateManager.sectors[sector_idx]
	match s.control:
		SectorData.SectorControl.CONTESTED:
			return AMBIENT_FULL
		SectorData.SectorControl.ENEMY:
			return AMBIENT_ENEMY_ONLY
		SectorData.SectorControl.FRIENDLY:
			return AMBIENT_FRIENDLY_ONLY
		_:
			return AMBIENT_NONE


# Paint a sector's standing garrison onto the tactical map from its SectorData
# fleet dicts. Reads enemy_fleet / friendly_fleet, caps each side at
# SECTOR_FLEET_CAP, and lays them via the shared _lay_fleet_line primitive
# (enemy on the right anchor, friendly NPC on the left). Aggression by control:
#   FRIENDLY  — allied garrison quiet/defensive (patrol; enemies absent)
#   CONTESTED — both sides aggressive (the front is live)
#   ENEMY     — enemy garrison defensive (patrol; allies absent)
# Ambient spawns set NO is_primary_target — there is no objective here, just the
# living war. RNG is seeded from _sector_seed() + the sector index, so a replay
# is stable and two campaigns lay different garrisons in the same sector.
func _spawn_sector_fleets(sector_idx: int, policy: int) -> void:
	if sector_idx < 0 or sector_idx >= WarStateManager.sectors.size():
		return
	var s: SectorData = WarStateManager.sectors[sector_idx]
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_AMBIENT_FLEET, sector_idx])

	# Enemy garrison — right anchor, same column geometry as _spawn_enemy_fleet.
	if policy == AMBIENT_FULL or policy == AMBIENT_ENEMY_ONLY:
		var efleet: Dictionary = _cap_sector_fleet(s.enemy_fleet)
		var ex := WORLD_W - 1700.0
		var ey := WORLD_H * 0.5
		var enemies := _lay_fleet_line(efleet, "enemy", [
			["carriers",         ex + 150.0, ey, 200.0],
			["support_carriers", ex +  75.0, ey, 200.0],
			["cruisers",         ex,         ey, 200.0],
			["destroyers",       ex - 300.0, ey, 200.0],
			["frigates",         ex - 550.0, ey, 200.0],
		], rng)
		# Contested = the enemy garrison presses; enemy-held = it patrols (the
		# default ai_state from _new_enemy), defending the sector.
		if policy == AMBIENT_FULL:
			for u: TUnit in enemies:
				_make_aggressive(u)

	# Friendly NPC garrison — left anchor, mirror geometry of the BATTLE line.
	if policy == AMBIENT_FULL or policy == AMBIENT_FRIENDLY_ONLY:
		var ffleet: Dictionary = _cap_sector_fleet(s.friendly_fleet)
		var fx := 5380.0
		var fy := WORLD_H * 0.5
		var allies := _lay_fleet_line(ffleet, "friendly", [
			["carriers",         fx - 150.0, fy, 200.0],
			["support_carriers", fx -  75.0, fy, 200.0],
			["cruisers",         fx,         fy, 200.0],
			["destroyers",       fx + 250.0, fy, 200.0],
			["frigates",         fx + 500.0, fy, 200.0],
		], rng)
		# Friendly-held = the allied garrison holds quiet/defensive (patrol);
		# contested = it engages. _new_npc_friendly defaults to advance/aggressive,
		# so quiet down the friendly-only case explicitly.
		if policy == AMBIENT_FRIENDLY_ONLY:
			for u: TUnit in allies:
				u.ai_state = "patrol"
				u.is_aggressive = false


# ---------------------------------------------------------------------------
# Persistent-hub sector load / unload lifecycle (Part 1)
# ---------------------------------------------------------------------------

# Travel to an adjacent sector. Pauses the sim, settles + advances the war for
# the sector being left, tears down the transient battlefield (keeping the
# carrier + wings), loads the destination sector's contents, and repositions
# the carrier at the arrival anchor. War repair is NOT performed here (drydock
# only). The reciprocal-arrival geometry and jump FX are refined by Part 2/10.
# `pid` is the travelling commander (-1 = the local one); the in-place swap is
# taken for whichever commander is alone in the sector (§11.4), so position,
# camera and selection follow that owner rather than "the local player".
func _load_sector(dest_idx: int, pid: int = -1) -> void:
	if dest_idx < 0 or dest_idx >= WarStateManager.sectors.size():
		return
	var tpid: int = GameManager.local_peer_id if pid < 0 else pid
	var is_local: bool = tpid == GameManager.local_peer_id
	var tcid: int = _commander_carrier_id(tpid)
	if not (tcid in _units):
		return
	# Freeze the sim across the swap, then restore whatever the player had —
	# a manual pause must survive a travel jump.
	var was_paused: bool = _paused
	_paused = true

	# Capture the origin sector before it's overwritten — the destination places
	# the carrier at the jump point pointing back here (reciprocal arrival).
	var origin_idx: int = _current_sector_idx

	# Part 4 kill-boundary: kills now STREAM during play (_flush_pending_kills via
	# _war_flush_timer in _sim_step), so the departing sector has already been decremented as
	# capitals died. Flush any residual un-flushed deltas here, then advance the
	# war with EMPTY kill dicts — re-passing the cumulative _enemy/_friendly_killed
	# tallies would double-subtract already-streamed kills.
	_flush_pending_kills()
	if is_local:
		GameManager.tick_war_for_jump(dest_idx, _current_sector_idx, {}, {})
	else:
		GameManager.player(tpid).current_sector_idx = dest_idx

	_unload_sector()
	_reset_kill_ledgers()

	_current_sector_idx = dest_idx

	# Arrival handoff (Part 3): if a commander here designated this sector,
	# adopt that mission (per-commander rule, _adopt_designated_mission) and
	# clear ITS OWNER's designation so it can't re-trigger on a future pass.
	# Otherwise the destination has no objective — the ambient sector garrison
	# (Part 4) is the battlefield.
	_mission = null
	_mission_owner = -1
	if _adopt_designated_mission(dest_idx):
		GameManager.clear_designation_for(_mission_owner)
	# Mechanism A: a fresh sector starts "cold" — contact-gated schedules wait
	# for the carrier/wings to reach the engagement.
	_mission_engaged_time = -1.0
	_relieve_relief_reached = false
	_intercept_forward_kills = 0
	_retreated = false   # jump-abandon may have set it; clear for the new sector
	_ai_tuning = _enemy_ai_tuning(_enemy_tuning_tier())

	_spawn_sector_contents()

	# Arrive at the reciprocal jump point (see _reciprocal_arrival), then
	# reposition the carrier + re-form its airborne wings around it.
	var arrival: Array = _reciprocal_arrival(origin_idx)
	_reset_commander_for_arrival(tpid, arrival[0], arrival[1])

	var tcarrier: TUnit = _units.get(tcid) as TUnit
	if is_local and tcarrier != null:
		cam_pos = tcarrier.position
	# Arrival FX — world-anchored hyperspace burst at the drop-in point. Replaces
	# the legacy thin jump-in flash; the richer burst reads as a real jump.
	if tcarrier != null:
		spawn_jump_fx(tcarrier.position, "arrival")
	_mission_state = "active"
	_mission_time = 0.0
	# The destination may already hold another commander's carrier.
	_sync_co_located_battle()
	# Re-select first airborne wing.
	if is_local:
		_selected_id = -1
		for u: TUnit in _units.values():
			if u.is_wing and _is_local_unit(u) and not u.docked:
				_selected_id = u.id
				break
	_paused = was_paused
	queue_redraw()


# Arrival anchor for a carrier that jumped in from `origin_idx`: the reciprocal
# jump point — this sector's travel JP whose neighbor_idx points back at the
# sector just left — offset ~250 px inward so the carrier doesn't immediately
# re-trigger _carrier_on_travel_jp, facing into the sector. Falls back to the
# friendly-edge anchor when no reciprocal exists. Pure function of the sector
# layout, so identical on every client. Returns [pos: Vector2, facing: float].
func _reciprocal_arrival(origin_idx: int) -> Array:
	var arrival := Vector2(1415.0, WORLD_H * 0.5)
	var arrival_facing := 0.0
	var center := Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
	for jp in _travel_jps:
		if int(jp["neighbor_idx"]) == origin_idx:
			var jp_pos: Vector2 = jp["pos"]
			var inward: Vector2 = (center - jp_pos)
			if inward.length() > 1.0:
				inward = inward.normalized()
			else:
				inward = Vector2.RIGHT
			arrival = jp_pos + inward * 250.0
			# Face into the sector (away from the edge we arrived through).
			arrival_facing = inward.angle()
			break
	return [arrival, arrival_facing]


# Single tuning site for the jump fuel debit, charged to the travelling
# commander: GameManager's flat fields for the local one (mirrored into the
# registry when there is one), its PlayerState for anyone else.
func _apply_jump_cost(pid: int = GameManager.local_peer_id) -> void:
	var target: Object = CampaignCmds.commander(pid)
	if target == GameManager:
		GameManager.consume_resources(JUMP_FUEL_COST, 0.0, 0.0, 0.0)
		CampaignCmds.sync_local(GameManager)
	elif target != null:
		target.fuel = maxf(0.0, float(target.fuel) - JUMP_FUEL_COST)


# Inter-sector travel (Part 2), local entry point. Guards (valid neighbour,
# carrier alive, no jump in flight, enough fuel) and submits a TRAVEL_JUMP
# command; _apply_command re-validates it against synchronized state and the
# sector driver runs the move (SectorSimDriver._travel, §11.4). In
# single-player the command applies on the spot and the lone commander takes
# the in-place swap below, so the jump lands on the click exactly as before.
func _begin_jump(neighbor_idx: int) -> void:
	if _jumping:
		return
	if neighbor_idx < 0 or neighbor_idx >= WarStateManager.sectors.size():
		return
	if not (_carrier_id in _units) or _units[_carrier_id].hull <= 0.0:
		return
	# Travel is allowed while the mission is active OR resolved (post-debrief
	# navigation); the brief success/failure banner window blocks it.
	if not _can_navigate():
		return
	if GameManager.fuel < JUMP_FUEL_COST:
		return
	submit_command(CommandDataScript.travel_jump(_carrier_id, neighbor_idx))


# TRAVEL_JUMP validation, on the tick the command executes and against
# synchronized state only: a live commander carrier, an adjacent destination,
# navigation allowed here, and the OWNER's fuel. The move itself is queued on
# the driver, which runs it after every sector has stepped this tick.
func _apply_travel_jump(carrier: TUnit, dest: int) -> void:
	if not carrier.is_carrier or carrier.ai_controlled or carrier.hull <= 0.0:
		return
	if _current_sector_idx < 0 or _current_sector_idx >= WarStateManager.sectors.size():
		return
	var here: SectorData = WarStateManager.sectors[_current_sector_idx]
	if not here.adjacent_indices.has(dest):
		return
	if not _can_navigate():
		return
	var pid: int = carrier.owner_peer_id
	var cmdr: Object = CampaignCmds.commander(pid)
	if cmdr == null or float(cmdr.fuel) < JUMP_FUEL_COST:
		return
	_get_driver().queue_travel(self, pid, dest)


# The in-place swap (the pre-§11.4 _begin_jump body): commander `pid` is the
# only human in this sector and nobody is live at `neighbor_idx`, so this
# instance unloads and reloads as the destination. Any bot commanders sharing
# the sector are settled and dropped first — they stay behind on the strategic
# layer. Called by SectorSimDriver._travel.
func _travel_in_place(pid: int, neighbor_idx: int) -> void:
	_abandon_mission_on_departure(pid)

	_jumping = true
	_apply_jump_cost(pid)
	# Departure FX at the carrier's current position before the sector unloads.
	var c: TUnit = _units.get(int(_carrier_ids.get(pid, -1))) as TUnit
	if c != null:
		spawn_jump_fx(c.position, "departure")
	_release_other_commanders(pid)
	_load_sector(neighbor_idx, pid)
	_jumping = false


# Tear down the transient battlefield: free every non-persistent unit (keeping
# the player carrier + player wings), clear projectiles / fog / hazards, and
# zero every objective tracker (all hold freed unit ids — a stale id would crash
# _check_mission). The persistent carrier + wings stay in _units.
func _unload_sector() -> void:
	var keep: Dictionary = {}
	for id in _units:
		var u: TUnit = _units[id]
		# Persistent entities = every HUMAN-commanded carrier / wing, on either
		# side (Agent #5). Single-player: exactly the team-0 player fleet.
		if not u.ai_controlled and (u.is_carrier or u.is_wing):
			keep[id] = u
	_units = keep
	# Rebuild the wing index from survivors.
	_wing_index.clear()
	for u: TUnit in _units.values():
		if u.is_wing:
			_register_wing_craft(u)
	# Transient visual / projectile lists — a shot must not cross sectors.
	_projectiles.clear()
	_proj_next_id = 0    # restart the deterministic projectile-id stream per sector
	_tracers.clear()
	_flashes.clear()
	_explosions.clear()
	_shield_seen.clear()
	_shield_hit_at.clear()
	_jump_flashes.clear()
	_jump_fx.clear()          # hyperspace bursts — must not linger into the next sector
	_pings.clear()
	# War-tick feedback chips are mission-only; don't leak onto the next sector's HUD.
	_wartick_chips.clear()
	_wartick_pending_flips.clear()
	# Fog of war is per-sector.
	_last_known_by_team = {0: {}, 1: {}}
	_visible_enemy_ids.clear()
	_scout_seen_capitals.clear()
	# Hazards are per-sector.
	_hazards.clear()
	_asteroid_hazards.clear()
	# Objective trackers — all reference now-freed unit ids.
	_station_id = -1
	_escort_id = -1
	_escort_dest = Vector2.ZERO
	_wave_data.clear()
	_wave_num = 0
	_wave_timer = 0.0
	_all_waves_spawned = false
	_depot_ids.clear()
	_depot_initial_count = 0
	_command_target_id = -1
	_logistic_transport_ids.clear()
	_logistic_escaped = 0
	_resupply_transport_ids.clear()
	_resupply_delivered = 0
	_intercept_initial = 0
	_intercept_escaped = 0
	_intercept_border_sector = -1
	_intercept_outcome_tier = -1
	_scan_nodes.clear()
	_scan_done = false
	_jump_points.clear()
	_travel_jps.clear()
	_carrier_strike_reinforce_idx = 0
	_encounter_timer = 0.0
	_primary_id = -1
	_inspect_id = -1
	_resupply_runs.clear()


# Zero the per-mission kill ledgers for a fresh sector. Called after the jump
# war tick has consumed the departing sector's tallies.
func _reset_kill_ledgers() -> void:
	for k in _enemy_killed_by_class:
		_enemy_killed_by_class[k] = 0
	for k in _friendly_killed_by_class:
		_friendly_killed_by_class[k] = 0
	# Drop any un-flushed streaming deltas too — the kills they represent were
	# already settled at the jump boundary (see _load_sector).
	_pending_war_kills.clear()
	_pending_war_losses.clear()
	_war_flush_timer = 0.0


# Per-mission flip policy (Mechanism B). True for missions where letting the
# actively-fought sector flip mid-fight makes the debrief banner disagree with
# the persisted control state. For these, casualties still stream to the roster
# but the flip eval is deferred to resolution / abandon (see _settle_occupied_flip).
# SWEEP / INTERCEPT deliberately KEEP mid-fight flips (screen-clearing softens
# the sector on-theme) and are surfaced via the war-tick chip stack.
func _flip_suppressed_for_mission() -> bool:
	if _mission == null or _mission_state != "active":
		return false
	match _mission.mission_type:
		MissionData.MissionType.DEFEND, \
		MissionData.MissionType.RELIEVE, \
		MissionData.MissionType.BATTLE, \
		MissionData.MissionType.STRIKE, \
		MissionData.MissionType.CARRIER_STRIKE:
			return true
		_:
			return false


# Settle the occupied sector's control once, after a flip-suppressed mission
# resolves or is abandoned. Drains any pending ledger (loss-applying, no flip)
# then runs a single flip eval from the final rosters, so abandonment correctly
# surrenders the sector and a win correctly holds it.
func _settle_occupied_flip() -> void:
	if _current_sector_idx < 0:
		return
	if not _pending_war_kills.is_empty():
		WarStateManager.apply_mission_kills(_current_sector_idx, _pending_war_kills, false)
		_pending_war_kills.clear()
	if not _pending_war_losses.is_empty():
		WarStateManager.apply_friendly_losses(_current_sector_idx, _pending_war_losses, false)
		_pending_war_losses.clear()
	WarStateManager.evaluate_flip_now(_current_sector_idx)


# Flush the streaming war-feedback ledgers to the CURRENT sector (Part 4,
# decision #2). Applies the un-flushed capital deaths to enemy_fleet /
# friendly_fleet directly. For non-suppressed missions each call runs
# WarStateManager._evaluate_flip, so the occupied sector can thin and flip
# mid-fight (SWEEP / INTERCEPT / ambient). Flip-suppressed missions record the
# roster change but defer the flip to _settle_occupied_flip. Clears pending after.
func _flush_pending_kills() -> void:
	if _current_sector_idx < 0:
		_pending_war_kills.clear()
		_pending_war_losses.clear()
		return
	var do_flip := not _flip_suppressed_for_mission()
	if not _pending_war_kills.is_empty():
		WarStateManager.apply_mission_kills(_current_sector_idx, _pending_war_kills, do_flip)
		_pending_war_kills.clear()
	if not _pending_war_losses.is_empty():
		WarStateManager.apply_friendly_losses(_current_sector_idx, _pending_war_losses, do_flip)
		_pending_war_losses.clear()


# Reposition a commander's carrier at the arrival anchor and re-form its
# airborne wings around it. Docked wings stay docked (preserve dock_timer).
# Clears combat momentum + AI engagement state so no stale enemy id is carried
# over. Keyed on the owner, never on "local", so every client re-forms a
# travelling fleet identically.
func _reset_commander_for_arrival(pid: int, pos: Vector2, facing: float) -> void:
	var cid: int = _commander_carrier_id(pid)
	if not (cid in _units):
		return
	var carrier: TUnit = _units[cid]
	carrier.position = pos
	carrier.facing = facing
	carrier.velocity = Vector2.ZERO
	carrier.waypoints.clear()
	# Re-form airborne wings around the carrier; clear engagement state.
	var slot := 0
	for u: TUnit in _units.values():
		if not (u.is_wing and not u.ai_controlled and u.owner_peer_id == pid):
			continue
		u.velocity = Vector2.ZERO
		u.order = WingOrder.ESCORT
		u.strike_target_id = -1
		u.target_id = -1
		u.ai_state = "patrol"
		u.patrol_center = carrier.position
		if u.docked:
			continue  # stays in the bay; dock_timer preserved
		var foff: Vector2 = _formation_offset(u.craft_idx)
		var slot_y: float = (float(slot % 6) - 3.0) * 70.0
		# Deterministic re-form scatter (Agent #5) — was a bare randf_range, so
		# every client re-formed its fleet differently after a sector load.
		var rf_j: float = SimRand.randf_range_key(
			SimRand.mix([_SALT_SPAWN_SCATTER, _sector_seed(), u.id]), -80.0, -20.0)
		var rf_behind: float = rf_j if carrier.team == 0 else -rf_j
		u.position = carrier.position + Vector2(rf_behind + foff.x, slot_y + foff.y)
		u.facing = carrier.facing
		slot += 1


# ---------------------------------------------------------------------------
# Sector transitions (§11.4, work package 2)
# ---------------------------------------------------------------------------
# The per-instance half of SectorSimDriver._travel. Runs on every client on the
# same tick and reads synchronized state only (owners, _carrier_ids, the
# commander registry, sector layout) — never the local player, camera or
# selection, except in focus_local_carrier, which is view-only.

# Carrier id of commander `pid` on this map: its _carrier_ids entry, falling back
# to _carrier_id for the local commander (a standalone run with no entry).
func _commander_carrier_id(pid: int) -> int:
	var fallback: int = _carrier_id if pid == GameManager.local_peer_id else -1
	return int(_carrier_ids.get(pid, fallback))


# Human commander? Plain single-player has no registry entry for its (human)
# local player, so an unregistered owner counts as human.
func _is_human_owner(pid: int) -> bool:
	if GameManager.players.has(pid):
		return not bool(GameManager.player(pid).is_bot)
	return true


func has_live_commander(pid: int) -> bool:
	var c: TUnit = _units.get(int(_carrier_ids.get(pid, -1))) as TUnit
	return c != null and c.hull > 0.0


# Does a human other than `exclude_pid` hold a carrier here? A wrecked
# commander carrier counts — it stays in the sector until the mission flow
# moves it, and its sector must not be torn down under it.
func has_other_human(exclude_pid: int) -> bool:
	for oid: int in _carrier_ids:
		if oid != exclude_pid and _is_human_owner(oid):
			return true
	return false


func has_human_commander() -> bool:
	for oid: int in _carrier_ids:
		if _is_human_owner(oid):
			return true
	return false


# Commander `pid` leaves this sector for `dest_idx` while the sector stays live
# (another human holds it) or while the destination is already live. Pays the
# jump, writes hull / wings / pilots back to its PlayerState, moves it on the
# strategic map, and removes its carrier and wings. Its roster slot stays, so
# the battle's own BattleResult skips it (_departed_owners) and a rejoin keeps
# its wing offset.
func depart_commander(pid: int, dest_idx: int) -> void:
	_abandon_mission_on_departure(pid)
	_apply_jump_cost(pid)
	var c: TUnit = _units.get(int(_carrier_ids.get(pid, -1))) as TUnit
	if c != null:
		spawn_jump_fx(c.position, "departure")
	_flush_pending_kills()
	_write_back_commander(pid)
	if pid == GameManager.local_peer_id:
		GameManager.tick_war_for_jump(dest_idx, _current_sector_idx, {}, {})
	else:
		GameManager.player(pid).current_sector_idx = dest_idx
	_remove_commander_units(pid)
	if _battle_owner_ids().has(pid):
		_departed_owners[pid] = true


# Jumping out of a live designated-mission sector ABANDONS it, if `pid` owns
# the mission. Shared by the in-place swap and the split path (depart_commander).
func _abandon_mission_on_departure(pid: int) -> void:
	# Jumping out of a live designated-mission sector ABANDONS it — the normal
	# travel JP is the leave/withdraw affordance now (the dedicated exit jump node
	# + RETREAT button were removed). Resolve inline, no debrief (jumping forfeits
	# it); _load_sector resets _mission/_mission_state on arrival.
	#   RECON  — bank whatever nodes were scanned (tiers 1/2/0; tier 3 auto-ended).
	#   others — tactical withdrawal: 50%-kill consolation via the _retreated path.
	# Only the mission OWNER's departure abandons it (§11.9); anyone else
	# leaving just drops the objective with the sector unload.
	if _mission != null and _mission_state == "active" and pid == _mission_owner_id():
		# Capture flip-suppression before resolving (it keys off the live state),
		# so we settle the occupied sector's deferred flip exactly as _end_mission
		# would — the jump path bypasses _end_mission.
		var was_flip_suppressed := _flip_suppressed_for_mission()
		if _mission.mission_type == MissionData.MissionType.RECON:
			_mission.outcome_tier = _nodes_done()
			_resolve_mission_consequences()
			_notif("RECON BANKED — %d/3 NODES" % _nodes_done(), 3.0)
		else:
			_retreated = true
			_resolve_mission_consequences()
			_notif("MISSION ABANDONED — TACTICAL WITHDRAWAL", 3.0)
		if was_flip_suppressed:
			_settle_occupied_flip()


# Commander `pid` jumped in from `origin_idx` and this sector is already live:
# join the running instance through the arrival path — roster merge (slots
# never move), the battle starts only if both sides now field a live
# commander, and the carrier drops in at the reciprocal jump point.
func admit_traveler(pid: int, origin_idx: int) -> void:
	if _carrier_ids.has(pid):
		return
	var spec = StrategicConductor.build_sector_spec(_current_sector_idx)
	if spec == null:
		return
	var traveller = null
	for cs in spec.commanders:
		if int(cs.owner_id) == pid:
			traveller = cs
			break
	if traveller == null:
		return
	_departed_owners.erase(pid)
	var was_active: bool = _battle_active
	_merge_battle_roster(spec, [traveller])
	begin_battle(spec)
	if not was_active and _battle_active:
		# Same rule as _sync_co_located_battle: no new battle inside the brief
		# success/failure banner window.
		if _mission_state != "active" and _mission_state != "resolved":
			_battle_active = false
		else:
			_mission_state = "active"
			_local_carrier_lost = false
	var arrival: Array = _reciprocal_arrival(origin_idx)
	_spawn_battle_commander(traveller, arrival[0])
	_reset_commander_for_arrival(pid, arrival[0], arrival[1])
	spawn_jump_fx(arrival[0], "arrival")
	_notif("%s JUMPED IN" % String(traveller.display_name), 4.0)


# The traveller in a freshly spawned instance (SectorSimDriver.spawn_instance
# already minted every commander from the sector spec): move it to the
# reciprocal jump point it came through.
func place_traveler(pid: int, origin_idx: int) -> void:
	var arrival: Array = _reciprocal_arrival(origin_idx)
	_reset_commander_for_arrival(pid, arrival[0], arrival[1])
	spawn_jump_fx(arrival[0], "arrival")


# No human holds this sector any more: settle it once. Drains the streaming
# kill ledger with one flip evaluation, writes ONE BattleResult for the
# commanders still on the map (bots; the strategic layer takes their fight on
# from here), and resets the battle state. The driver then frees the instance.
func settle_and_release() -> void:
	_settle_occupied_flip()
	if _battle_roster != null:
		_write_battle_result(-1)
	_battle_roster = null
	_battle_active = false
	_departed_owners.clear()


# The driver made this the visible instance (the local commander's carrier is
# here now): point the local-carrier reads, camera and selection at it. View
# state only.
func focus_local_carrier() -> void:
	var cid: int = int(_carrier_ids.get(GameManager.local_peer_id, -1))
	if cid in _units:
		_carrier_id = cid
		cam_pos = (_units[cid] as TUnit).position
	_selected_id = -1
	for u: TUnit in _units.values():
		if u.is_wing and _is_local_unit(u) and not u.docked:
			_selected_id = u.id
			break
	queue_redraw()


# In-place swap prelude: the traveller `pid` is the only human here, so every
# other roster commander (bots) stays behind on the strategic layer. Settle them
# with one BattleResult, drop their units, and reset the battle state; the
# traveller's wings go back to roster slot 0 (no roster in the next sector until
# a co-location sync builds one, which puts the on-map commander first).
func _release_other_commanders(pid: int) -> void:
	if _battle_roster == null:
		return
	_flush_pending_kills()
	_departed_owners[pid] = true   # not part of this settlement — it travels on
	_write_battle_result(-1)
	for oid: int in _battle_owner_ids():
		if oid != pid:
			_remove_commander_units(oid)
	_battle_roster = null
	_battle_active = false
	_departed_owners.clear()
	for u: TUnit in _units.values():
		if u.is_wing and not u.ai_controlled and u.owner_peer_id == pid:
			u.wing_idx = u.roster_idx
	_rebuild_wing_index()


# Write commander `pid`'s live fleet back to its campaign state: carrier hull,
# and per roster wing the craft lost, pilot KIA when every craft is down, and
# kills / XP for the pilot. Local commander → GameManager's flat fields
# (mirrored into the registry); anyone else → its PlayerState.
func _write_back_commander(pid: int) -> void:
	var target: Object = CampaignCmds.commander(pid)
	if target == null:
		return
	var c: TUnit = _units.get(int(_carrier_ids.get(pid, -1))) as TUnit
	if c != null:
		target.carrier_hull_pct = c.hull
	var by_wing: Dictionary = {}   # roster_idx -> [craft spawned, craft alive, kills]
	for u: TUnit in _units.values():
		if not u.is_wing or u.ai_controlled or u.owner_peer_id != pid or u.roster_idx < 0:
			continue
		var rec: Array = by_wing.get(u.roster_idx, [0, 0, 0])
		rec[0] = int(rec[0]) + 1
		if u.hull > 0.0:
			rec[1] = int(rec[1]) + 1
		rec[2] = int(rec[2]) + u.kills
		by_wing[u.roster_idx] = rec
	var roster: Array = target.wings
	var ridxs: Array = by_wing.keys()
	ridxs.sort()
	for ridx: int in ridxs:
		if ridx >= roster.size():
			continue
		var rec: Array = by_wing[ridx]
		var spawned: int = int(rec[0])
		var alive: int = int(rec[1])
		var kills: int = int(rec[2])
		# XP per kill matches _evaluate_wing_reports; no mission bonus on a jump.
		GameManager.apply_wing_result_to(roster[ridx] as WingData, spawned - alive,
			alive == 0, false, kills, kills * 12)
	CampaignCmds.sync_local(target)


# Remove commander `pid`'s carrier and wings from this map (dead hulls too).
func _remove_commander_units(pid: int) -> void:
	var gone: Array = []
	for id: int in _units:
		var u: TUnit = _units[id]
		if u.owner_peer_id == pid and not u.ai_controlled and (u.is_carrier or u.is_wing):
			gone.append(id)
	for id: int in gone:
		_units.erase(id)
	_carrier_ids.erase(pid)
	_rebuild_wing_index()
	if gone.has(_selected_id):
		_selected_id = -1
	if gone.has(_inspect_id):
		_inspect_id = -1


func _rebuild_wing_index() -> void:
	_wing_index.clear()
	for u: TUnit in _units.values():
		if u.is_wing:
			_register_wing_craft(u)


# ---------------------------------------------------------------------------
# Ownership / view helpers (Agent #5)
# ---------------------------------------------------------------------------
# Three distinct questions the code used to answer with `team == 0`:
#   "is this MINE to command and list in my panels?"  -> _is_local_unit
#   "is this on MY SIDE (green, not a target)?"       -> _is_friendly_view
#   "can MY SIDE see it right now?"                   -> _fog_hidden
# In single-player all three collapse back onto team 0, so behaviour is
# unchanged; in a PvP match the local player may be on team 1 and they diverge.

# Wing-index stride between players. wing_idx keys _wing_index (per side), so two
# teammates both holding roster wings 0..3 must not collide. Local player in
# single-player is slot 0, giving stride 0 and wing_idx == roster_idx.
const PEER_WING_STRIDE: int = 64

# Commanded by this client's player — the set the wings panel, hotkeys, the
# order rosette and the loadout reconcile act on.
func _is_local_unit(u: TUnit) -> bool:
	return u != null and not u.ai_controlled \
		and u.owner_peer_id == GameManager.local_peer_id


# On the local player's side (teammates included). Drives blip colour, the
# "friendly" hit-test, and target eligibility in the UI.
func _is_friendly_view(u: TUnit) -> bool:
	return u != null and u.team == _local_team


# The visibility set belonging to a SIDE. Both are computed every tick in
# _update_visibility and are identical on every client (sim state, not per-view):
# _visible_enemy_ids is "what team 0 sees of team 1", _visible_friendly_ids the
# mirror. A team-1 client reads the mirror, which is why rendering must go
# through here rather than touching _visible_enemy_ids directly.
func _vis_set_for(team: int) -> Dictionary:
	return _visible_enemy_ids if team == 0 else _visible_friendly_ids


# The opposing units a SIDE can currently see, as an array. Iterate this; use
# _vis_set_for only when you need a membership test on a known id.
func _vis_units_for(team: int) -> Array:
	return _vis_units_by_team[1 if team == 1 else 0]


# The last-known memory belonging to a SIDE (what side `team` remembers of its
# opponents). Mirror of _vis_set_for.
func _last_known_for(team: int) -> Dictionary:
	return _last_known_by_team[1 if team == 1 else 0]


# Is `u` hidden from the local player's side by fog of war?
func _fog_hidden(u: TUnit) -> bool:
	if u == null or u.team == _local_team:
		return false
	return not _vis_set_for(_local_team).has(u.id)


# Blip colour for `u` from the local player's point of view. Three reads, not
# two (Agent #5): your own hulls stay the familiar friendly green, a TEAMMATE's
# shift to C_ALLY so you can tell at a glance which bombers you can actually
# order, and everything on the other side is C_ENEMY. Single-player only ever
# produces the first two colours, and never the ally tint (you own everything).
func _side_color(u: TUnit) -> Color:
	if u.team != _local_team:
		return C_ENEMY
	if u.owner_peer_id != GameManager.local_peer_id and not u.ai_controlled:
		return C_ALLY
	return C_FRIENDLY


# Colour of a shot fired by side `team`, from the local player's point of view.
# Shots and tracers store the shooter's team and pick the colour at draw time
# (the shooter may be dead by then), so a team-1 player sees their own fire in
# the friendly colour.
func _team_color(team: int) -> Color:
	return C_FRIENDLY if team == _local_team else C_ENEMY


# Draw colour of a _tracers entry. An entry with "team" is a shot: side colour,
# then the optional variant tint ("variant_id") and "lighten". An entry without
# it is a fixed-colour effect and carries its own "col".
func _tracer_color(tr: Dictionary) -> Color:
	if not tr.has("team"):
		return tr.get("col", C_TEXT)
	var c: Color = _variant_tint(_team_color(int(tr["team"])),
		_variant_fx(String(tr.get("variant_id", ""))))
	var lighten: float = float(tr.get("lighten", 0.0))
	return c.lightened(lighten) if lighten > 0.0 else c


# The carrier that owns `u` — its escort anchor, RTB destination and dock point.
# Single-player always resolves to the one carrier; multiplayer resolves per
# owning peer so a teammate's bomber does not try to land on your deck. A unit
# whose owner has no carrier here (an owner-0 mission prop in a match) falls
# back to the mission owner's carrier — sim state, identical on every client —
# never to _carrier_id, which is the local player's and differs per client.
func _carrier_for(u: TUnit) -> TUnit:
	if u != null:
		var own: TUnit = _carrier_of(u.owner_peer_id)
		if own != null:
			return own
	return _mission_owner_carrier()


# ---------------------------------------------------------------------------
# Mission ownership (§11.9 hazards 1-3)
#
# The sim never asks "the local player's carrier" (_carrier_id differs per
# client and per hidden instance). It asks for a COMMANDER's carrier: a unit's
# owner (_carrier_for), or the mission owner — the commander whose designated
# mission this instance is running (_mission_owner), else the lowest-id human
# commander on the map. Single-player: both resolve to the one local carrier.
# ---------------------------------------------------------------------------

# Bots are registered with is_bot; anyone else (the local commander, a remote
# human, an unregistered match peer) is human.
func _is_human_commander(pid: int) -> bool:
	if GameManager.players.has(pid):
		return not GameManager.player(pid).is_bot
	return true


# Human commanders with a carrier on THIS map, ascending owner id.
func _instance_human_ids() -> Array[int]:
	var out: Array[int] = []
	for pid: int in _carrier_ids:
		if _is_human_commander(pid):
			out.append(pid)
	out.sort()
	return out


# Commander `pid`'s carrier on this map, or null. A map that never populated
# _carrier_ids (legacy / test mounts) resolves the local commander through
# _carrier_id.
func _carrier_of(pid: int) -> TUnit:
	if _carrier_ids.has(pid):
		return _units.get(int(_carrier_ids[pid])) as TUnit
	if _carrier_ids.is_empty() and pid == GameManager.local_peer_id:
		return _units.get(_carrier_id) as TUnit
	return null


# The commander that owns this instance's objective: the adopted designation's
# owner, else the lowest-id human with a carrier here, else -1 (a bot-only
# instance — nobody is credited). Pure function of synchronized state.
func _mission_owner_id() -> int:
	if _mission_owner >= 0:
		return _mission_owner
	var ids: Array[int] = _instance_human_ids()
	if not ids.is_empty():
		return ids[0]
	return GameManager.local_peer_id if _carrier_ids.is_empty() else -1


func _mission_owner_carrier() -> TUnit:
	return _carrier_of(_mission_owner_id())


# The mission owner's side (0 / 1). Carriers are never erased on death, so a
# dead owner still reports its side; no owner carrier falls back to side 0.
func _mission_owner_team() -> int:
	var c: TUnit = _mission_owner_carrier()
	return c.team if c != null else 0


# Mission-selection rule (§11.9 hazard 1). Among HUMAN commanders, in ascending
# owner id, the first whose designated mission targets `sector_idx` AND who is
# currently in `sector_idx` owns this instance's objective. Every commander is
# read through CampaignCmds.commander (flat fields for the local one, its
# PlayerState otherwise) and every designation carries the full MissionData
# (CampaignCommands.designate stores it for remote commanders too), so the pick
# is identical on every client whichever human is local. Bots never designate
# a tactical objective. Single-player: only the local commander exists, so this
# is exactly the old "adopt GameManager.designated_mission" check. Sets
# _mission + _mission_owner and returns true on adoption.
func _adopt_designated_mission(sector_idx: int) -> bool:
	for pid: int in _designating_human_ids():
		var co: Object = CampaignCmds.commander(pid)
		if co == null:
			continue
		var m: MissionData = co.designated_mission
		if m == null or int(co.designated_target_idx) != sector_idx:
			continue
		if _commander_sector(co) != sector_idx:
			continue
		_mission = m
		_mission_owner = pid
		return true
	return false


# Every human commander (registry humans plus the local one), ascending id.
func _designating_human_ids() -> Array[int]:
	var out: Array[int] = []
	var local_pid: int = GameManager.local_peer_id
	if _is_human_commander(local_pid):
		out.append(local_pid)
	for pid: int in GameManager.players:
		if pid != local_pid and _is_human_commander(pid):
			out.append(pid)
	out.sort()
	return out


# A commander's strategic sector; an unplaced (-1) commander sits at HQ, the
# same default _ready applies to the local hub.
func _commander_sector(co: Object) -> int:
	var s: int = int(co.current_sector_idx)
	if s < 0 and not WarStateManager.sectors.is_empty():
		s = WarStateManager.hq_index()
	return s


# The WingData backing a player wing craft, resolved against its OWNER's roster
# (not the flat GameManager one, which only mirrors the local player).
func _wing_data_for(u: TUnit) -> WingData:
	if u == null or not u.is_wing or u.roster_idx < 0:
		return null
	var roster: Array = GameManager.wings
	if (_mp_active() or _battle_roster != null) \
			and u.owner_peer_id != GameManager.local_peer_id:
		# player_or_null, not player(): four _draw_* panels reach this function,
		# and the lazy mint would insert a registry entry from a draw pass — on
		# the drawing client only, since a hidden instance never draws. The
		# registry's insertion order feeds carrier spawn order and so unit ids.
		var ps: PlayerState = GameManager.player_or_null(u.owner_peer_id)
		if ps == null:
			return null
		roster = ps.wings
	if u.roster_idx >= roster.size():
		return null
	return roster[u.roster_idx] as WingData


# wing_idx offset for a peer, so two players' roster indices never collide in
# _wing_index. Slot order comes from the (identical-on-every-client) roster.
func _peer_wing_offset(peer_id: int) -> int:
	if _battle_roster != null and not _mp_skirmish():
		return maxi(0, _battle_owner_ids().find(peer_id)) * PEER_WING_STRIDE
	if not _mp_skirmish():
		return 0
	var slot: int = NetManager.peer_ids().find(peer_id)
	return maxi(0, slot) * PEER_WING_STRIDE


func _spawn_carrier() -> void:
	# Persistent: if the carrier already exists (sector reload), keep it — never
	# re-mint. Position / facing are reset by _reset_commander_for_arrival instead.
	if _carrier_id in _units and _units[_carrier_id].hull > 0.0:
		return
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	# Team 0, literally — NOT _local_team. This is a sim-state write, and
	# _local_team is render/fog/HUD only (CLAUDE.md). The one path that reaches
	# this function is _spawn_all's single-player branch, where
	# _resolve_local_team() is always 0; the networked paths mint their carriers
	# through _spawn_match_carrier / _spawn_battle_commander, which take the side
	# from the synchronized commander record. Writing _local_team here would give
	# two clients two differently-teamed carriers the moment that stops holding.
	u.team = 0
	_stamp_faction(u, GameManager.faction)
	u.owner_peer_id = GameManager.local_peer_id   # player carrier — controlling peer (0 in SP)
	u.ai_controlled = false                       # human-commanded, whichever side
	u.unit_type = "carrier"
	u.is_carrier = true
	u.position = _carrier_spawn_anchor(u.team, GameManager.local_peer_id)
	u.facing = 0.0 if u.team == 0 else PI
	u.hull = GameManager.carrier_hull_pct
	u.speed = 28.0
	u.accel = 18.0
	u.turn_rate = 0.32
	# Pull attack/defense from the active carrier class — defense is the evasion
	# stat, smaller carriers are tougher to hit than supercarriers.
	var c_stats: Dictionary = GameManager.CARRIER_STATS[GameManager.carrier_class]
	u.attack_power = float(c_stats.get("attack", 0.45))
	u.defense = float(c_stats.get("defense", 0.10))
	u.attack_range = 160.0
	u.detect_range = 200.0
	_apply_carrier_faction_stats(u)
	u.initial_hull = u.hull
	# One PD-curtain charge per mission. Reset implicitly — fresh TUnit per
	# spawn means no save/load coupling needed.
	u.pd_bubble_charges = 1
	_populate_weapons(u)
	_units[u.id] = u
	_faction_spawned(u)
	_carrier_id = u.id
	_carrier_ids[u.owner_peer_id] = u.id


# ---------------------------------------------------------------------------
# Multiplayer fleets (Agent #5)
# ---------------------------------------------------------------------------

# Which side is the local player on? NetManager's roster is authoritative; in
# single-player (or before a match starts) this is 0 and nothing changes.
func _resolve_local_team() -> int:
	if _battle_roster != null and not _mp_skirmish():
		for cs in _battle_roster.commanders:
			if bool(cs.is_local_human):
				return int(cs.team)
		return 0
	if not _mp_skirmish():
		return 0
	var t: int = NetManager.team_of(NetManager.local_peer_id)
	return t if t >= 0 else 0


# Is a networked match driving this view? Referenced through the autoload
# GLOBAL rather than get_node("/root/NetManager") — the sim calls this from
# _check_mission every tick, and the path form throws once the view is detached
# from the tree (which the replay-determinism harness does deliberately).
func _mp_active() -> bool:
	return NetManager.is_active()


# Networked CAMPAIGN match, root instance only (§11.2 / §11.7 WP4): every
# client simulates every live sector, so at boot each OTHER sector holding a
# human commander gets a hidden instance, in ascending sector order, seeded from
# the same build_sector_spec the root booted from (_maybe_begin_co_located_battle).
# Which sector is the root differs per client (it is the local commander's);
# the set of live instances, and how each one booted, does not.
func _boot_campaign_instances() -> void:
	if _host_sector_idx >= 0 or not _mp_active() or _mp_skirmish():
		return
	var live: Array[int] = []
	for ps in GameManager.commanders():
		if bool(ps.is_bot):
			continue
		var sidx: int = int(ps.current_sector_idx)
		if sidx < 0 or sidx == _current_sector_idx or live.has(sidx):
			continue
		live.append(sidx)
	live.sort()
	var drv = _get_driver()
	for sidx: int in live:
		drv.spawn_instance(sidx, StrategicConductor.build_sector_spec(sidx))


# A networked SKIRMISH (spec §8): one map, NetManager's roster, no strategic
# layer. Every campaign surface (travel, strategic clock, overlays, friendly
# base, co-location, bot commanders, resupply) is gated on this, not on
# _mp_active(), so a networked CAMPAIGN match (§11) runs them like
# single-player. _mp_active() stays the gate for what any match must do
# differently: non-pausing overlays, no Space pause, the MP HUD panel.
func _mp_skirmish() -> bool:
	return NetManager.is_active() and not NetManager.is_campaign()


# Peers on `team`, in roster order. Single-player returns the lone local peer so
# the anchor maths below has one uniform code path.
func _peers_on_team(team: int) -> Array:
	if _battle_roster != null and not _mp_skirmish():
		var mates: Array = []
		for cs in _battle_roster.commanders:
			if int(cs.team) == team:
				mates.append(int(cs.owner_id))
		return mates
	if not _mp_skirmish():
		return [GameManager.local_peer_id] if team == 0 else []
	var out: Array = []
	for p in NetManager.players:
		if int(p["team"]) == team:
			out.append(int(p["peer_id"]))
	return out


# Deployment anchor for one player's carrier. Team 0 deploys on the left edge
# corridor (the single-player arrival lane, unchanged), team 1 mirrors it on the
# right. Within a side, players are spread evenly down the Y axis so two
# teammates don't materialise inside each other.
func _carrier_spawn_anchor(team: int, peer_id: int) -> Vector2:
	var ax: float = 1415.0 if team == 0 else WORLD_W - 1415.0
	var mates: Array = _peers_on_team(team)
	var slot: int = maxi(0, mates.find(peer_id))
	var n: int = maxi(1, mates.size())
	# Centre a single player exactly on the old anchor; spread a full side over
	# the middle 60% of the map height.
	var span: float = WORLD_H * 0.60
	var frac: float = 0.5 if n == 1 else float(slot) / float(n - 1)
	return Vector2(ax, WORLD_H * 0.5 + (frac - 0.5) * span)


# Mint every player's carrier + wings, LOCAL INCLUDED, walking the roster in
# order. One code path for all players (no "mine" special case) is what keeps
# unit ids identical across clients — see the note in _spawn_all. Built from the
# per-peer PlayerState rosters NetManager minted deterministically from the match
# seed, so nothing crosses the wire. Guarded against re-mint so a sector reload
# keeps the same hulls.
func _spawn_match_fleets() -> void:
	if not _mp_skirmish():
		return
	for p in NetManager.players:
		var pid := int(p["peer_id"])
		if _carrier_ids.has(pid) and _units.has(_carrier_ids[pid]) \
				and (_units[_carrier_ids[pid]] as TUnit).hull > 0.0:
			continue
		var ps: PlayerState = GameManager.player(pid)
		var carrier := _spawn_match_carrier(pid, int(p["team"]), ps)
		_spawn_match_wings(pid, int(p["team"]), ps, carrier)
		if pid == GameManager.local_peer_id:
			_carrier_id = carrier.id


func _spawn_match_carrier(pid: int, team: int, ps: PlayerState) -> TUnit:
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	u.team = team
	_stamp_faction(u, int(ps.faction))
	u.owner_peer_id = pid
	u.ai_controlled = false
	u.unit_type = "carrier"
	u.is_carrier = true
	u.position = _carrier_spawn_anchor(team, pid)
	u.facing = 0.0 if team == 0 else PI
	u.hull = ps.carrier_hull_pct
	u.speed = 28.0
	u.accel = 18.0
	u.turn_rate = 0.32
	var c_stats: Dictionary = GameManager.CARRIER_STATS[ps.carrier_class]
	u.attack_power = float(c_stats.get("attack", 0.45))
	u.defense = float(c_stats.get("defense", 0.10))
	u.attack_range = 160.0
	u.detect_range = 200.0
	_apply_carrier_faction_stats(u)
	u.initial_hull = u.hull
	u.pd_bubble_charges = 1
	_populate_weapons(u)
	_units[u.id] = u
	_faction_spawned(u)
	_carrier_ids[pid] = u.id
	return u


# Match wings reuse _spawn_player_craft verbatim — the only difference is which
# roster they come from and which carrier/team/peer they are stamped with, so
# every airframe stat, mod, perk and ordnance path stays shared with the
# single-player fleet (no forked spawn logic to drift).
func _spawn_match_wings(pid: int, team: int, ps: PlayerState, carrier: TUnit) -> void:
	var deploy: Array = ps.deployed_wing_indices
	var reserve: Array = ps.reserve_wing_indices
	var all_indices: Array = []
	for i: int in deploy:  all_indices.append([i, false])
	for i: int in reserve: all_indices.append([i, true])
	var slot := 0
	for entry in all_indices:
		var i: int = entry[0]
		if i < 0 or i >= ps.wings.size():
			continue
		var wdata: WingData = ps.wings[i]
		if not wdata.is_operational():
			continue
		var type_key: String = WingData.WingType.keys()[wdata.wing_type]
		var stats: Array = _wing_stats(type_key, wdata.faction)
		for ci in maxi(1, wdata.craft_count):
			# _spawn_player_craft reads side / ownership straight off the parent
			# carrier, so nothing needs stamping afterwards.
			var u := _spawn_player_craft(wdata, i, type_key, stats, ci, slot,
				all_indices.size(), carrier, bool(entry[1]))
			_units[u.id] = u
			_register_wing_craft(u)
		slot += 1


# ---------------------------------------------------------------------------
# Co-located campaign battle (multi-commander campaign — M2/M3)
# ---------------------------------------------------------------------------

# Owner ids of the active BattleSpec's commanders, in spec order. Spec order is
# identical on every client (the conductor builds it from the synchronized
# commander registry), so it doubles as the spawn order and wing-offset slot.
func _battle_owner_ids() -> Array:
	var out: Array = []
	if _battle_roster == null:
		return out
	for cs in _battle_roster.commanders:
		out.append(int(cs.owner_id))
	return out


# Mint one carrier + wing roster per commander, reusing the multiplayer spawn
# primitives so airframe stats, ownership stamping and wing-idx offsets have a
# single code path. Every commander is a PlayerState in GameManager.players;
# the local human's flat GameManager fields are pushed into theirs first so the
# carrier spawns with the live hull / class / loadout. Guarded against re-mint
# so a sector reload keeps the same hulls.
func _spawn_battle_fleets() -> void:
	GameManager.push_local_to_state()
	var local_set := false
	for cs in _battle_roster.commanders:
		var pid: int = int(cs.owner_id)
		if _carrier_ids.has(pid) and _units.has(_carrier_ids[pid]) \
				and (_units[_carrier_ids[pid]] as TUnit).hull > 0.0:
			if bool(cs.is_local_human):
				_carrier_id = int(_carrier_ids[pid])
				local_set = true
			continue
		var carrier := _spawn_battle_commander(cs, _carrier_spawn_anchor(int(cs.team), pid))
		if bool(cs.is_local_human) and not local_set:
			_carrier_id = carrier.id
			local_set = true
	# No local human in the roster (bot-only preview) — anchor the HUD on the
	# first friendly-side carrier so local-anchor reads don't break.
	if not local_set:
		for pid: int in _peers_on_team(0):
			if _carrier_ids.has(pid):
				_carrier_id = int(_carrier_ids[pid])
				break


# Mint one commander's carrier at `at` plus its wing roster. The carrier is placed
# BEFORE the wings so they form up around it. Shared by the first-boot spawn and
# the mid-session arrival path so both build an identical fleet.
func _spawn_battle_commander(cs, at: Vector2) -> TUnit:
	var pid: int = int(cs.owner_id)
	var ps: PlayerState = GameManager.player(pid)
	for wd_reset: WingData in ps.wings:
		wd_reset.mission_iron_gut_used = false
	var carrier := _spawn_match_carrier(pid, int(cs.team), ps)
	carrier.position = at
	_spawn_match_wings(pid, int(cs.team), ps, carrier)
	return carrier


# Strategic → tactical handoff (frozen contract, BattleSpec.gd). Stores the
# roster so _spawn_all routes to _spawn_battle_fleets and arms the
# side-elimination terminator. The caller loads the sector (or it is loading)
# so _spawn_all paints the carriers. A second call just re-points the roster.
#
# The side-elimination terminator is armed only when the spec fields a live
# commander on BOTH sides: a lone traveller's sector, or two allies, is a roster
# (for spawning and wing offsets) but no battle — armed, it would end at once
# in a one-sided "victory".
func begin_battle(spec) -> void:
	_battle_roster = spec
	_battle_active = spec != null and _spec_side_live(spec, 0) and _spec_side_live(spec, 1)
	if spec != null and int(spec.sector_idx) >= 0:
		_current_sector_idx = int(spec.sector_idx)


# Owners who travelled out keep their roster slot but no longer field a side.
func _spec_side_live(spec, team: int) -> bool:
	for cs in spec.commanders:
		if _departed_owners.has(int(cs.owner_id)):
			continue
		if int(cs.team) == team and float(cs.carrier_hull_pct) > 0.0:
			return true
	return false


# Ask the StrategicConductor whether the current sector is a co-located battle
# (>=2 commanders here, >=1 human). Inert in a skirmish (no strategic layer) and
# whenever a roster is already set (explicit begin_battle).
#
# A networked CAMPAIGN match takes the sector spec instead (every commander here,
# a lone human too): the instance this client looks at must boot exactly like
# the same sector's hidden instance on every other client — those are spawned
# from build_sector_spec — or their unit ids and state hashes diverge on tick 0.
func _maybe_begin_co_located_battle() -> void:
	if _battle_roster != null or _mp_skirmish():
		return
	if not StrategicConductor.has_method("build_battle_spec"):
		return
	var spec = StrategicConductor.build_sector_spec(_current_sector_idx) \
		if _mp_active() else StrategicConductor.build_battle_spec(_current_sector_idx)
	if spec != null:
		begin_battle(spec)


# Mid-session co-location (the first-boot path above only runs from _spawn_all).
# Called after every strategic round (a bot commander may have moved into the
# human's sector) and after the human's own travel jump (the destination may
# already hold a commander). An ARRIVAL is a commander the conductor places here
# whose carrier has never been on this map (no _carrier_ids entry) — so calling
# this twice, or every round while the cluster persists, never double-spawns.
# Arrivals join a running battle; with no battle running, a new one starts only
# when both sides would field a live commander carrier (an ally passing through
# alone does not trigger a one-sided instant "victory"). Pure function of the
# synchronized commander registry + sim state. Inert in a skirmish.
func _sync_co_located_battle() -> void:
	if _mp_skirmish():
		return
	# This instance's OWN sector (not GameManager's, which is the local player's),
	# so each live sector instance the driver syncs picks up its own arrivals.
	var spec = StrategicConductor.build_battle_spec(_current_sector_idx)
	if spec == null:
		return
	var arrivals: Array = []
	for cs in spec.commanders:
		if not _carrier_ids.has(int(cs.owner_id)) \
				and GameManager.player(int(cs.owner_id)).carrier_hull_pct > 0.0:
			arrivals.append(cs)
	if arrivals.is_empty():
		return
	var starting: bool = not _battle_active
	if starting:
		# The battle terminator only runs while _mission_state is "active"; in the
		# 2.8 s success/failure banner window, wait — the next round retries.
		if _mission_state != "active" and _mission_state != "resolved":
			return
		if not (_battle_side_live(spec, 0, arrivals) and _battle_side_live(spec, 1, arrivals)):
			return
	_merge_battle_roster(spec, arrivals)
	begin_battle(spec)
	if starting:
		_mission_state = "active"
		_local_carrier_lost = false
	for cs in arrivals:
		var at: Vector2 = _arrival_spawn_pos(int(cs.team), int(cs.owner_id))
		_spawn_battle_commander(cs, at)
		spawn_jump_fx(at, "arrival")
		_notif("%s JUMPED IN" % String(cs.display_name), 4.0)


# Does `team` field a live commander carrier — one already on the map with hull,
# or an arrival about to spawn (arrivals are pre-filtered to hull > 0)?
func _battle_side_live(spec, team: int, arrivals: Array) -> bool:
	for cs in spec.commanders:
		if int(cs.team) != team:
			continue
		if arrivals.has(cs):
			return true
		var c: TUnit = _units.get(int(_carrier_ids.get(int(cs.owner_id), -1))) as TUnit
		if c != null and c.hull > 0.0:
			return true
	return false


# Rewrite spec.commanders so roster SLOTS never move: _peer_wing_offset is the
# commander's index in the roster, and wings already on the map carry the offset
# they were minted with. Existing roster entries keep their slot (refreshed from
# the new spec when the commander is still here, so the at-entry resources the
# writeback reports are current); with no roster yet, the commanders already on
# the map (the local human, minted at slot 0) go first. Arrivals append last.
func _merge_battle_roster(spec, arrivals: Array) -> void:
	var fresh: Dictionary = {}   # owner_id -> CommanderSpec from the new spec
	for cs in spec.commanders:
		fresh[int(cs.owner_id)] = cs
	var merged: Array = []
	var seen: Dictionary = {}
	if _battle_roster != null:
		for old in _battle_roster.commanders:
			var oid: int = int(old.owner_id)
			merged.append(fresh.get(oid, old))
			seen[oid] = true
	else:
		for cs in spec.commanders:
			if _carrier_ids.has(int(cs.owner_id)):
				merged.append(cs)
				seen[int(cs.owner_id)] = true
	for cs in arrivals:
		if not seen.has(int(cs.owner_id)):
			merged.append(cs)
			seen[int(cs.owner_id)] = true
	spec.commanders = merged


# Where a mid-session arrival drops in: its side's deployment anchor (team 0 on
# the left edge corridor, team 1 on the right, slot-spread down Y), walked along
# the edge in ARRIVAL_CLEARANCE steps — 0, +1, -1, +2, -2 … — until no carrier
# (commander or NPC) is within ARRIVAL_CLEARANCE. Pure function of unit
# positions and the roster, so identical on every client; no RNG.
func _arrival_spawn_pos(team: int, pid: int) -> Vector2:
	var base: Vector2 = _carrier_spawn_anchor(team, pid)
	var margin: float = WORLD_H * 0.1
	for k in ARRIVAL_PROBE_STEPS:
		var ring: int = ceili(float(k) / 2.0)
		var dir: float = 1.0 if k % 2 == 1 else -1.0
		var y: float = clampf(base.y + dir * float(ring) * ARRIVAL_CLEARANCE,
			margin, WORLD_H - margin)
		var cand := Vector2(base.x, y)
		if _clear_of_carriers(cand, ARRIVAL_CLEARANCE):
			return cand
	return base


func _clear_of_carriers(pos: Vector2, radius: float) -> bool:
	for u: TUnit in _units.values():
		if u.is_carrier and u.hull > 0.0 and u.position.distance_to(pos) < radius:
			return false
	return true


func _spawn_wings() -> void:
	# Persistent: if player wings already exist (sector reload), keep them — they
	# carry hull / ordnance / dock state across the jump. _reset_commander_for_arrival
	# re-forms airborne craft around the carrier.
	for existing: TUnit in _units.values():
		if existing.team == 0 and existing.is_wing:
			return
	var carrier: TUnit = _units[_carrier_id]
	# Reset per-mission WingData flags. Iron Gut (rank-5 pilot perk) is one
	# use per mission — not persisted, cleared on every mission spawn.
	for wd_reset: WingData in GameManager.wings:
		wd_reset.mission_iron_gut_used = false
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
		var stats: Array = _wing_stats(type_key, wdata.faction)

		# Mint one TUnit per surviving craft on the wing roster (small-craft
		# wings fly as flights of N; capitals are single hulls). Per-craft
		# attack_power = stats[1] / max_craft preserves total wing DPS — a
		# full 5-craft small wing matches today's damage; losses thin DPS
		# linearly. Each craft has its own hull, ordnance, weapons[] copy
		# and pilot perks — perks are wing-level so every craft inherits.
		var craft_n: int = maxi(1, wdata.craft_count)
		for ci in craft_n:
			var u := _spawn_player_craft(wdata, i, type_key, stats, ci, slot,
				all_indices.size(), carrier, start_docked)
			_units[u.id] = u
			_register_wing_craft(u)
		slot += 1


func _spawn_player_craft(wdata: WingData, wing_idx: int, type_key: String,
		stats: Array, craft_idx: int, slot: int, total_slots: int,
		carrier: TUnit, start_docked: bool) -> TUnit:
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	# Side / ownership come from the parent carrier, so one spawn path serves the
	# local fleet, a teammate's and a PvP opponent's identically (Agent #5).
	u.team = carrier.team
	# A wing flies its own faction's hull (stamped on WingData when it was built
	# or bought) — the armory slots on the WingData index this hardpoint list.
	_stamp_faction(u, wdata.faction)
	u.owner_peer_id = carrier.owner_peer_id
	u.ai_controlled = false
	u.parent_id = carrier.id
	u.unit_type = type_key
	u.is_wing = true
	u.roster_idx = wing_idx
	u.wing_idx = wing_idx + _peer_wing_offset(u.owner_peer_id)
	u.craft_idx = craft_idx
	u.order = WingOrder.ESCORT
	u.docked = start_docked
	# Spread followers around the leader's spawn point so the formation
	# starts coherent. Per-craft slot offset pulled from _FORMATION_V.
	# Deterministic (Agent #5): the along-axis jitter used to be a bare
	# randf_range, which gives every client a different starting formation and
	# desyncs the match on tick 1. Keyed on the stable (peer, wing, craft) tuple
	# rather than the sim tick, so it also survives a sector reload unchanged.
	var slot_y: float = (float(slot) - float(total_slots) * 0.5) * 70.0
	var foff: Vector2 = _formation_offset(craft_idx)
	var jitter: float = SimRand.randf_range_key(
		SimRand.mix([_SALT_SPAWN_SCATTER, u.owner_peer_id, u.wing_idx, craft_idx]),
		-60.0, -20.0)
	# Mirror the stand-off behind the carrier for a team-1 deployment, which
	# faces the other way — otherwise the fleet spawns ahead of its own prow.
	var behind: float = jitter if carrier.team == 0 else -jitter
	u.position = carrier.position + Vector2(behind + foff.x, slot_y + foff.y)
	u.facing = carrier.facing
	u.hull = 1.0
	u.initial_hull = 1.0
	u.speed = stats[0]
	# Per-craft attack_power = stats[1] / max_craft so a full small-craft
	# wing of N delivers stats[1] in aggregate (matches the pre-refactor
	# single-unit damage). Capitals (max_craft == 1) are unaffected.
	u.attack_power = stats[1] / float(maxi(wdata.max_craft, 1))
	u.defense = stats[2]
	u.attack_range = stats[3]
	u.accel = stats[4]
	u.turn_rate = stats[5]
	u.detect_range = stats[6]
	# Ability charges live on the wing leader only — the passive AI triggers
	# resolve to the leader, so followers don't need their own counters.
	# Without this restriction, leader-promotion on death would hand the new
	# leader a fresh untouched charge and let the wing fire its signature
	# ability twice per sortie. Followers init to 0; charges stay with the
	# original leader (and are gone with it if it dies).
	_init_ability_charges(u, type_key)
	var ord: Array = FactionHulls.ordnance(u.faction, type_key)
	u.missiles   = ord[0]; u.max_missiles   = ord[0]
	u.ammo       = ord[1]; u.max_ammo       = ord[1]
	u.torpedoes  = ord[2]; u.max_torpedoes  = ord[2]
	_populate_weapons(u)
	_apply_wing_mods(u)
	if wdata.is_capital():
		_apply_capital_perks(u, wdata)
	else:
		_apply_wing_perks(u)
	_faction_spawned(u)
	return u


# Launch every ready player-commanded wing owned by commander `pid`. The
# notification (and its cooldown) is local feedback for the local commander only.
func _scramble_ready_wings(pid: int) -> void:
	var launched := 0
	for unit: TUnit in _units.values():
		if unit.is_wing and not unit.ai_controlled and unit.owner_peer_id == pid \
				and unit.docked and unit.hull > 0.0 and unit.dock_timer <= 0.0:
			_launch_wing(unit)
			launched += 1
	if launched > 0 and pid == GameManager.local_peer_id and _scramble_cooldown <= 0.0:
		_notif("CARRIER UNDER ATTACK — SCRAMBLE", 3.0)
		_scramble_cooldown = 8.0


func _launch_wing(wing: TUnit) -> void:
	if wing.dock_timer > 0.0:
		return   # still rearming
	# Multi-craft wings: every live craft must be back at the carrier and
	# rearmed before the wing can relaunch as a flight.
	if not _wing_all_ready_to_launch(wing.wing_idx, wing.team):
		return
	# Launch from the wing's OWN carrier (Agent #5) — in multiplayer a teammate's
	# bomber must not relaunch off your deck. Single-player resolves to the one
	# carrier, unchanged.
	var carrier: TUnit = _carrier_for(wing)
	if carrier == null or carrier.hull <= 0.0:
		return
	# Wings fly as flights of N — relaunch every live, docked craft of the
	# wing simultaneously. Single-craft (capital) wings collapse to a one-
	# iteration loop. Each craft re-acquires its formation slot relative to
	# the leader; followers spawn at slot offsets so the flight launches as
	# a coherent formation.
	var craft: Array = []
	for u: TUnit in _units.values():
		if u.team == wing.team and u.is_wing and u.wing_idx == wing.wing_idx \
				and u.hull > 0.0 and u.docked:
			craft.append(u)
	# Sort so leader (lowest craft_idx) launches first — simplifies later
	# leader-promotion since craft_idx == 0 lives at index 0 of the array.
	craft.sort_custom(func(a: TUnit, b: TUnit) -> bool: return a.craft_idx < b.craft_idx)
	for c: TUnit in craft:
		var foff: Vector2 = _formation_offset(c.craft_idx)
		c.docked   = false
		# Deterministic launch scatter (Agent #5) — keyed on the sim tick of the
		# launch plus the craft id, both already synchronized.
		var lk: int = SimRand.mix([_SALT_SPAWN_SCATTER, _sim_tick, c.id])
		var lj: float = SimRand.randf_range_key(lk, -80.0, -20.0)
		c.position = carrier.position + Vector2(
			(lj if carrier.team == 0 else -lj) + foff.x,
			SimRand.randf_range_key(SimRand.mix([lk, 1]), -50.0, 50.0) + foff.y
		)
		c.facing   = carrier.facing
		c.velocity = Vector2.ZERO
		c.order    = WingOrder.ESCORT
		c.strike_target_id = -1
		# Defensive: a docked craft should already be at full hull (reserves
		# spawn at 1.0; RTB dock heals linearly to 1.0). Guarantee it
		# explicitly so a float drift can't launch a damaged craft.
		c.hull = 1.0
		c.missiles  = c.max_missiles
		c.ammo      = c.max_ammo
		c.torpedoes = c.max_torpedoes
		# Bomber bombing-run state — clear so the new sortie starts in APPROACH.
		c.bomber_run_phase    = 0
		c.bomber_egress_until = -1.0
		c.bomber_egress_dir   = Vector2.ZERO
		# HF Dive Strike state — clear extend / armed flags so the next sortie
		# can commit its dive cleanly.
		c.hf_dive_armed = false
		c.extend_until  = -1.0
		c.extend_dir    = Vector2.ZERO
		# Fighter Split-S state — drop any active boost / lingering charge stamp
		# from the previous sortie. turn_rate is restored from the WING_STATS
		# baseline below (already happens implicitly because c.turn_rate is set
		# to the type's stats earlier in the spawn path; this clears the latch).
		if c.splits_until > 0.0:
			c.splits_until = -1.0
			c.speed_mul = 1.0
			c.turn_rate = c.turn_rate / FIGHTER_SPLITS_TURN_MUL
		c.fighter_tail_timer = 0.0
		_reset_weapon_cooldowns(c)
	print("[Tactical] Wing %s launched from hangar (%d craft)." % [wing.unit_type, craft.size()])


func _spawn_enemy_fleet(fleet: Dictionary) -> void:
	# STRIKE / CARRIER_STRIKE: enemy formation actively closes on the player
	# instead of orbiting its spawn point. Carriers (speed 0) stay anchored
	# because the speed-zero early-return in _move_enemy short-circuits the
	# ai_state machine — only their escort screen advances. Sets the same
	# is_aggressive flag BATTLE / RELIEVE use, so units re-engage after each
	# kill instead of falling back to patrol.
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_ENEMY_FLEET])
	# Anchor (Hybrid pull-left rework). CARRIER_STRIKE keeps the deep far-edge
	# anchor (the carrier is the prize, it's a push into enemy depth). STRIKE pulls
	# left so (a) the approach cruise is ~10.9k px not ~16.7k, and (b) there's real
	# room between the spawn and the far-edge escape line for a catchable chase —
	# WITHDRAWING starts mid-map (it's already breaking contact), ADVANCE/REPAIRING
	# anchor a bit deeper. Without this, the escape line sat ~1.4k px from spawn and
	# any runner cleared it before the player (16.7k px away) could intercept.
	var cx := WORLD_W - 1700.0
	if _mission and _mission.mission_type == MissionData.MissionType.STRIKE:
		cx = WORLD_W * 0.50 if _mission.archetype == 2 else WORLD_W * 0.62
	var cy := WORLD_H * 0.5
	var primary_set := false

	# Legacy column layout: every class spread at a constant 200 px (the old loop
	# ignored its 4th column). _lay_fleet_line takes the spread per entry, so all
	# five rows pass 200 — preserving the original silhouette exactly.
	var spawned := _lay_fleet_line(fleet, "enemy", [
		["carriers",         cx + 150.0, cy, 200.0],
		["support_carriers", cx +  75.0, cy, 200.0],
		["cruisers",         cx,         cy, 200.0],
		["destroyers",       cx - 300.0, cy, 200.0],
		["frigates",         cx - 550.0, cy, 200.0],
	], rng)
	for u: TUnit in spawned:
		_make_aggressive(u)
		if not primary_set:
			u.is_primary_target = true
			_primary_id = u.id
			primary_set = true

	# Guaranteed primary target fallback
	if not primary_set:
		var u := _new_enemy("cruiser", Vector2(cx, cy), rng)
		_make_aggressive(u)
		u.is_primary_target = true
		_primary_id = u.id

	# STRIKE-only posture pass — applies the MissionData.archetype roll to the
	# primary target. Gated by mission_type so CARRIER_STRIKE (which shares this
	# spawn helper) is unaffected. Posture state is stamped on the primary TUnit
	# and read by _move_enemy / _capital_ai_step. See docs/mission-types.md
	# § Mission Types #5.
	if _mission and _mission.mission_type == MissionData.MissionType.STRIKE \
			and _primary_id in _units:
		_apply_strike_posture(_units[_primary_id])


func _apply_strike_posture(primary: TUnit) -> void:
	# Far-edge jump-out point for WITHDRAWING / escape-threshold runners.
	primary.strike_jump_out = Vector2(WORLD_W - STRIKE_JUMP_OUT_X, primary.position.y)
	primary.strike_posture  = _mission.archetype
	match _mission.archetype:
		1:
			# REPAIRING — primary anchored at spawn (speed=0 → _capital_ai_step's
			# speed-zero branch keeps it stationary while still facing threats).
			# Self-repair is DEFERRED to first contact (strike_repair_armed): on the
			# 8x map the long approach would otherwise heal it to full before you
			# arrive, inverting the "strike before repairs complete" fiction. Escorts
			# orbit close because they spawn close to the anchored primary.
			primary.speed = 0.0
			primary.strike_repair_armed = true
		2:
			# WITHDRAWING — armed but holding. It does NOT bolt at spawn (that made
			# it an auto-escape on the 8x map). It waits until a player unit closes
			# within STRIKE_CONTACT_RADIUS, then latches the run (see _check_mission).
			primary.strike_armed_runner = true
		_:
			# ADVANCE — default; _make_aggressive already set ai_state to
			# "advance". Nothing extra to do.
			pass


func _make_aggressive(u: TUnit) -> void:
	# Flip a freshly-spawned enemy into close-the-distance mode. Units in
	# "advance" steer toward the nearest team-0 unit (no range cap) and
	# re-enter "advance" after losing a target instead of falling back to
	# patrol — keeps the enemy formation pressing across the whole mission.
	u.ai_state = "advance"
	u.is_aggressive = true


func _new_enemy(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TUnit:
	var side_f: int = _side_faction(1)
	var stats: Array = _npc_stats(type, side_f)
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	u.team = 1
	_stamp_faction(u, side_f)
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
	# Capital ships fight at their longest-weapon envelope, not at the single
	# average-gun scalar in ENEMY_STATS — without this, cruisers/destroyers
	# brawl at average gun range and waste their long-gun reach. Cap at the
	# best-ranged hardpoint; small craft enemies (none today, but future-proof)
	# leave the ENEMY_STATS scalar alone.
	var longest_weapon_range: float = _max_weapon_range(u)
	if longest_weapon_range > u.attack_range:
		u.attack_range = longest_weapon_range
	_units[u.id] = u
	_faction_spawned(u)
	# Carrier-class enemies populate their hangar with docked small-craft wings.
	if ENEMY_HANGAR_COMPOSITION.has(type):
		_spawn_enemy_hangar(u, rng)
	return u


# Returns the longest range across all hardpoints, or 0 if the unit has none.
# Used to keep capital AI's attack_range honest (longest gun, not average).
func _max_weapon_range(u: TUnit) -> float:
	var r: float = 0.0
	for w in u.weapons:
		r = maxf(r, float(w.get("range", 0.0)))
	return r


# Populate the parent's hangar with docked wings, mirroring the player loadout
# spawn shape: TUnit per wing, team=1, is_wing=true, parent_id=parent.id.
# Stats / weapons / ordnance pull from the same WING_STATS / Weapons.WEAPONS_TABLE /
# Weapons.WING_ORDNANCE used by player wings — enemies just fly the same airframes
# in danger-red.
func _spawn_enemy_hangar(parent: TUnit, rng: RandomNumberGenerator) -> void:
	var roster: Array = ENEMY_HANGAR_COMPOSITION.get(parent.unit_type, [])
	var slot := 0
	for entry in roster:
		# A faction that lacks the airframe launches its substitute, or nothing
		# (FactionHulls.SUBSTITUTES). A skipped entry mints no wing and draws no rng.
		var type_key: String = FactionHulls.substitute_role(parent.faction, String(entry[0]))
		if type_key == "":
			continue
		var count: int       = int(entry[1])
		for _i in count:
			# Each roster entry mints one wing — a flight of 5 small craft
			# sharing wing_idx, parent_id, and dock cadence.
			var leader := _new_enemy_wing(type_key, parent, slot, rng)
			leader.dock_timer = float(slot) * 0.4
			slot += 1


# Mint a 5-craft enemy wing (small-craft only — there are no enemy capital
# "wings"; capital ships are minted directly by _spawn_enemy_fleet). Returns
# the leader (craft_idx == 0). Followers spawn at formation slots and share
# wing_idx, parent_id, and tier-scaled perks.
func _new_enemy_wing(type_key: String, parent: TUnit, slot: int,
		rng: RandomNumberGenerator) -> TUnit:
	var stats: Array = _wing_stats(type_key, parent.faction)
	var craft_n: int = 5   # all enemy small-craft wings fly as flights of 5
	var ord: Array = FactionHulls.ordnance(parent.faction, type_key)
	var max_craft_f: float = float(maxi(craft_n, 1))
	var formation_id: int = _enemy_next_wing_idx
	_enemy_next_wing_idx -= 1
	# Roll perks once per wing so all craft of the wing share the same perk
	# loadout (mirrors the player wing model, where perks come from the pilot).
	# The template needs is_wing/team/unit_type/weapons set for the perk fn's
	# eligibility checks (has_missile pool gate, airframe filter).
	var perk_template := TUnit.new()
	perk_template.is_wing   = true
	perk_template.team      = 1
	perk_template.unit_type = type_key
	_stamp_faction(perk_template, parent.faction)
	_populate_weapons(perk_template)
	_apply_enemy_wing_perks(perk_template, rng)

	var leader: TUnit = null
	for ci in craft_n:
		var u := TUnit.new()
		u.id = _next_id; _next_id += 1
		u.team = 1
		_stamp_faction(u, parent.faction)
		u.unit_type = type_key
		u.is_wing = true
		u.wing_idx = formation_id
		u.craft_idx = ci
		u.parent_id = parent.id
		u.docked = true
		var foff: Vector2 = _formation_offset(ci)
		u.position = parent.position + Vector2(
			rng.randf_range(-30.0, 30.0) + foff.x,
			(float(slot) - 2.5) * 18.0 + foff.y
		)
		u.facing = parent.facing
		u.hull = 1.0
		u.initial_hull = 1.0
		u.speed = stats[0]
		# Per-craft attack_power preserves total wing DPS — five craft × 1/5
		# match the existing single-blip damage budget. ENEMY_WING_ATK_MUL is
		# the parity knockdown vs same-airframe player wings.
		u.attack_power = stats[1] * ENEMY_WING_ATK_MUL / max_craft_f
		u.defense = stats[2] * ENEMY_WING_DEF_MUL
		u.attack_range = stats[3]
		u.accel = stats[4]
		u.turn_rate = stats[5]
		u.detect_range = stats[6]
		# Leader-only charge init (see _init_ability_charges). Followers carry 0
		# so a death-driven leader promotion can't mint a second ability use.
		# HF still needs the speed_mul / dive_until reset on every craft so the
		# Dive Boost effect fans out cleanly via _move_follower.
		if type_key == "HEAVY_FIGHTER":
			u.speed_mul = 1.0
			u.dive_until = -1.0
		elif type_key == "RECON":
			u.cloak_until   = -1.0
		_init_ability_charges(u, type_key)
		u.missiles  = ord[0]; u.max_missiles  = ord[0]
		u.ammo      = ord[1]; u.max_ammo      = ord[1]
		u.torpedoes = ord[2]; u.max_torpedoes = ord[2]
		_populate_weapons(u)
		# Copy the rolled perk flags from the template — every craft of the
		# wing carries the same passive perks at spawn.
		u.perk_ace_pilot     = perk_template.perk_ace_pilot
		u.perk_dead_eye      = perk_template.perk_dead_eye
		u.perk_turn_fighter  = perk_template.perk_turn_fighter
		u.perk_hunter        = perk_template.perk_hunter
		u.perk_veteran       = perk_template.perk_veteran
		u.cannon_hit_bonus   = perk_template.cannon_hit_bonus
		# Override the default reactive-ability charges with the tier-scaled
		# grant on the template. Enemy wings don't get the player baseline of
		# "1 charge per sortie"; charges only exist when supply tier rolls
		# them in `_apply_enemy_wing_perks`. Leader-only — followers inherit 0.
		if ci == 0:
			u.splits_charges = perk_template.splits_charges
			u.dive_charges   = perk_template.dive_charges
		# Re-apply turn_fighter's airframe bonus (perks bake stat tweaks per
		# unit; copying the flag isn't enough for the +25% turn_rate).
		if u.perk_turn_fighter:
			u.turn_rate *= 1.25
		_units[u.id] = u
		_register_wing_craft(u)
		_faction_spawned(u)
		if ci == 0:
			leader = u
	return leader


# ---------------------------------------------------------------------------
# Movement
# ---------------------------------------------------------------------------

func _move_friendly(unit: TUnit, delta: float) -> void:
	if unit.is_carrier:
		_move_carrier(unit, delta)
	elif unit.is_wing:
		# Wings fly as flights of N: leader (craft_idx == 0) runs the order
		# state machine; followers (craft_idx > 0) fly formation around the
		# leader and engage opportunistically. Capitals stay craft_idx == 0
		# and route through _move_wing unchanged.
		if unit.craft_idx > 0:
			_move_follower(unit, delta)
		else:
			_move_wing(unit, delta)
	elif unit.is_npc_capital:
		_move_npc_capital(unit, delta)
	elif unit.unit_type == "transport":
		# _carrier_for, not _carrier_id: the latter is the LOCAL player's carrier
		# and differs per client, so steering by it would diverge the transport's
		# path between peers. Resolves to the one carrier in single-player.
		var t_carrier: TUnit = _carrier_for(unit)
		if t_carrier != null:
			_steer_toward(unit, t_carrier.position, delta)
	elif unit.is_escort_target and unit.hull > 0.0:
		_steer_toward(unit, unit.destination, delta)
		# ESCORT_RESUPPLY convoy — each transport in _resupply_transport_ids
		# self-jumps out on arrival. Single ESCORT mission still resolves via
		# _check_mission's distance test on _escort_id (legacy behaviour).
		if unit.id in _resupply_transport_ids \
				and unit.position.distance_to(unit.destination) < 70.0:
			_resupply_transport_delivered(unit)


# Unified capital-ship state machine. `enemy_team` selects which team to
# target — team 0 for enemy capitals (RECON hunters, BATTLE attackers,
# routine patrols) and team 1 for friendly NPC capitals (BATTLE
# defenders). Handles patrol / hunt / advance / pursue / attack with
# graceful target re-acquisition when the current target dies or docks.
# Hull-weighted centroid of team-0 units inside `radius` of `from`. Returns
# Vector2.INF if no qualifying unit was found. Used by the Fleet Carrier's
# Standoff Drift so its drift vector reflects the densest threat mass, not
# just the nearest single blip.
func _player_cluster_centroid(from: Vector2, radius: float) -> Vector2:
	# Bucket-narrow to team-0 candidates inside `radius`; the helper already
	# applies hull/dock filters and the radius distance check.
	var sum := Vector2.ZERO
	var weight := 0.0
	for u: TUnit in _bucket_unit_candidates(from, 0, radius):
		var w := maxf(0.05, u.hull)
		sum += u.position * w
		weight += w
	if weight <= 0.0:
		return Vector2.INF
	return sum / weight


# Fleet Carrier Standoff Drift — orient fore toward the hull-weighted centroid
# of team-0 units inside CARRIER_DRIFT_TRIGGER_RANGE and drift directly away
# from it. Returns true if drift took over the tick (caller should skip the
# default state machine), false to fall back to the standard patrol/pursue.
func _carrier_standoff_drift(unit: TUnit, delta: float) -> bool:
	# Carriers crawl (≤14 px/s); recomputing the player-cluster centroid every
	# frame is wasteful when the result barely moves. Cache for 0.2 s.
	var centroid: Vector2
	if unit.pcc_cache_until > _mission_time:
		centroid = unit.pcc_cache_value
	else:
		centroid = _player_cluster_centroid(
			unit.position, CARRIER_DRIFT_TRIGGER_RANGE
		)
		unit.pcc_cache_value = centroid
		unit.pcc_cache_until = _mission_time + 0.2
	if centroid == Vector2.INF:
		return false
	var to_threat := centroid - unit.position
	var dist := to_threat.length()
	if dist < 0.001:
		return false
	# Face fore toward the cluster — keeps the strongest forward arc on the
	# axis of pressure and rotates the diagonal blind spots off it.
	var face_desired := to_threat.angle()
	unit.facing = _rotate_toward(unit.facing, face_desired, unit.turn_rate * delta)
	# Drift directly away from the cluster. Inside CARRIER_DRIFT_MIN_DIST push
	# at full speed; beyond that, ease off to half so the carrier doesn't
	# disengage entirely from the brawl it just oriented on.
	var away := -to_threat / dist
	var push_mul := 1.0 if dist < CARRIER_DRIFT_MIN_DIST else 0.5
	var desired_v := away * unit.speed * push_mul
	var dv := desired_v - unit.velocity
	var max_dv := unit.accel * delta
	if dv.length() > max_dv:
		dv = dv.normalized() * max_dv
	unit.velocity += dv
	unit.position += unit.velocity * delta
	# Suppress the fall-through state machine; the carrier is committed to
	# drift until the cluster leaves the trigger ring.
	unit.ai_state = "patrol"
	unit.target_id = -1
	return true


func _capital_ai_step(unit: TUnit, delta: float, enemy_team: int) -> void:
	if unit.speed < 1.0:
		var idle_tgt := _nearest_in_range(unit.position, enemy_team, unit.attack_range * 2.0)
		if idle_tgt:
			var desired := (idle_tgt.position - unit.position).angle()
			unit.facing = _rotate_toward(unit.facing, desired, unit.turn_rate * delta)
		return

	# Fleet Carrier — Standoff Drift. Orient fore toward the hull-weighted
	# centroid of player units inside CARRIER_DRIFT_TRIGGER_RANGE, then drift
	# directly away from it. Falls back to the standard state machine when
	# nothing is close enough to threaten arc geometry.
	if unit.unit_type == "carrier" and enemy_team == 0:
		if _carrier_standoff_drift(unit, delta):
			return

	match unit.ai_state:
		"probe":
			# INTERCEPT-only: head for the waypoint stamped on `destination`,
			# ignore the player unless one wanders into detect_range. If a
			# friendly is detected, flip aggressive so the probe defends itself
			# (and keeps engaging if it survives — won't fall back to "probe").
			# Reaching the waypoint counts as an escape and despawns the unit.
			_steer_toward(unit, unit.destination, delta)
			if unit.position.distance_to(unit.destination) < INTERCEPT_ESCAPE_DIST:
				_intercept_frigate_escape(unit)
				return
			var seen := _nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if seen:
				_make_aggressive(unit)
				unit.target_id = seen.id
				unit.ai_state = "pursue"

		"patrol":
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 3000.0), TAU)
			var dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			_steer_toward(unit, dest, delta)
			var tgt := _nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if tgt:
				unit.ai_state = "pursue"
				unit.target_id = tgt.id

		"ambush":
			# SWEEP nebula ambush — destroyer hides in a gas cloud and orbits
			# its anchor (patrol_center is the nebula's centre). Detect range
			# is already halved by NEBULA_SENSOR_MULT for any in-cloud check
			# in _update_visibility, so the ambusher only acquires once a
			# friendly closes inside that compressed bubble. Once acquired,
			# flips to the standard aggressive state machine.
			unit.patrol_angle = fmod(unit.patrol_angle + delta * (unit.speed / 4000.0), TAU)
			var lurk_dest := unit.patrol_center + Vector2(
				cos(unit.patrol_angle), sin(unit.patrol_angle)
			) * unit.patrol_radius
			_steer_toward(unit, lurk_dest, delta)
			# Acquire at a felt range (floor ≥ SWEEP_AMBUSH_ACQUIRE), not knife
			# distance, so the spring reads on the 8x map and survives large
			# per-frame steps under time-acceleration.
			var acq := maxf(unit.detect_range, SWEEP_AMBUSH_ACQUIRE)
			var seen := _nearest_in_range(unit.position, enemy_team, acq)
			if seen:
				# Spring the whole nest at once: wake every co-nebula ambusher so
				# the trap reads as one dramatic beat, not a staggered trickle.
				_wake_co_nebula_ambushers(unit, seen.id)

		"hunt":
			# Repath every SEARCH_REPATH_INTERVAL toward the nearest opposing
			# unit. Waypoint is committed between repaths so a fast wing can't
			# outrun a constantly-recomputed search vector.
			if unit.search_repath_timer <= 0.0:
				var closest := _nearest_team_unit(unit.position, enemy_team)
				unit.search_waypoint = closest.position if closest else _scan_nodes_centroid()
				unit.search_repath_timer = SEARCH_REPATH_INTERVAL
			unit.search_repath_timer -= delta
			_steer_toward(unit, unit.search_waypoint, delta)
			var seen := _nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if seen:
				unit.ai_state = "pursue"
				unit.target_id = seen.id

		"advance":
			# Close the distance toward the nearest opposing unit, no range
			# cap. Flips to pursue once a target enters detect range.
			var seen := _nearest_in_range(unit.position, enemy_team, unit.detect_range)
			if seen:
				unit.ai_state = "pursue"
				unit.target_id = seen.id
			else:
				var tgt := _nearest_team_unit(unit.position, enemy_team)
				if tgt:
					_steer_toward(unit, tgt.position, delta)

		"pursue":
			var tgt: TUnit = _units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				var nxt := _nearest_in_range(unit.position, enemy_team, unit.detect_range)
				if nxt == null:
					unit.ai_state = "advance" if unit.is_aggressive else "patrol"
					unit.target_id = -1
				else:
					unit.target_id = nxt.id
				return
			var dist := unit.position.distance_to(tgt.position)
			if dist <= unit.attack_range * 0.85:
				unit.ai_state = "attack"
			elif dist > unit.detect_range * 1.6:
				unit.ai_state = "advance" if unit.is_aggressive else "patrol"
				unit.target_id = -1
			else:
				_steer_toward(unit, tgt.position, delta)

		"attack":
			var tgt: TUnit = _units.get(unit.target_id) as TUnit
			if tgt == null or tgt.hull <= 0.0 or tgt.docked:
				var nxt := _nearest_in_range(unit.position, enemy_team, unit.detect_range)
				if nxt == null:
					unit.ai_state = "advance" if unit.is_aggressive else "patrol"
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


func _nearest_in_range(from: Vector2, team: int, max_dist: float) -> TUnit:
	return _nearest_friendly_in_range(from, max_dist) if team == 0 \
			else _nearest_enemy_to_pos(from, max_dist)


# Friendly NPC capitals (BATTLE) — target team 1.
func _move_npc_capital(unit: TUnit, delta: float) -> void:
	_capital_ai_step(unit, delta, 1)


# True when the weapon's arc_center is within ~3° of port (-π/2) or starboard
# (+π/2). Used by the broadside-buff hooks to single out the two beam cannons
# without depending on their array index, which differs by hull class.
func _is_broadside_slot(w: Dictionary) -> bool:
	var ac: float = float(w.get("arc_center", 0.0))
	return absf(absf(ac) - PI / 2.0) < 0.05


# True iff the attacker is the player carrier mid-broadside-posture and the
# weapon being evaluated is one of its beam slots. Mirrors the Cruiser siege
# conditional pattern used at the firing/range/damage sites.
func _broadside_buff_active(attacker: TUnit, w: Dictionary) -> bool:
	# Player-commanded carriers only — which in PvP includes a human carrier on
	# team 1, so this gates on control rather than side (Agent #5).
	if attacker.ai_controlled or not attacker.is_carrier:
		return false
	if attacker.broadside_until <= _mission_time:
		return false
	return _is_broadside_slot(w)


# Locate the heaviest enemy capital inside BROADSIDE_TRIGGER_RANGE that the
# carrier can actually fight (visible to the player team via fog). Ties break
# closest-first. Returns null if nothing qualifies.
func _carrier_broadside_threat(carrier: TUnit) -> TUnit:
	# Cache for 0.2 s — carrier velocity ≤14 px/s vs 720 px envelope. If the
	# cached threat dies / docks / leaves visibility we drop it and refresh.
	if carrier.bs_threat_cache_until > _mission_time:
		var cached_id := carrier.bs_threat_cache_id
		if cached_id == -1:
			return null
		var cached: TUnit = _units.get(cached_id)
		if cached != null and cached.hull > 0.0 and not cached.docked \
				and _vis_set_for(carrier.team).has(cached_id):
			return cached
		# stale — fall through and rescan
	# Bucket-narrow on cache miss — team-1 candidates inside
	# BROADSIDE_TRIGGER_RANGE. The helper applies hull/dock + radius checks; we
	# keep the capital-class + fog (`_visible_enemy_ids`) filters here.
	var best: TUnit = null
	var best_score := INF
	# Side-relative (a team-1 human or bot carrier broadsides team-0 capitals).
	var seen: Dictionary = _vis_set_for(carrier.team)
	var foe_team: int = 1 if carrier.team == 0 else 0
	for u: TUnit in _bucket_unit_candidates(carrier.position, foe_team, BROADSIDE_TRIGGER_RANGE):
		if not _is_capital(u):
			continue
		if not seen.has(u.id):
			continue
		var d2 := carrier.position.distance_squared_to(u.position)
		# Heaviest first, then nearest. Class weights mirror the bomber's
		# capital-preference table: carrier 1 (best target), frigate 5.
		var w_class := 5
		match u.unit_type:
			"carrier":         w_class = 1
			"support_carrier": w_class = 2
			"cruiser":         w_class = 3
			"destroyer":       w_class = 4
			"frigate":         w_class = 5
		var score := float(w_class) * 1e6 + d2
		if score < best_score:
			best_score = score
			best = u
	carrier.bs_threat_cache_id = best.id if best != null else -1
	carrier.bs_threat_cache_until = _mission_time + 0.2
	return best


# Auto-Broadside posture — when the carrier is anchored and a heavy enemy
# capital sits in the broadside envelope, rotate to put the threat on the
# closer beam (port or starboard) and renew `broadside_until`. Returns true
# if the broadside heading override took the tick (caller should skip the
# default coast-to-stop), false to fall back to the default behaviour.
func _try_carrier_broadside(carrier: TUnit, delta: float) -> bool:
	var threat := _carrier_broadside_threat(carrier)
	if threat == null:
		carrier.broadside_target_id = -1
		return false
	carrier.broadside_target_id = threat.id
	carrier.broadside_until = _mission_time + BROADSIDE_RENEW_TTL
	# Pick the closer beam — whichever side requires less rotation. desired
	# heading puts the threat at +PI/2 (starboard) or -PI/2 (port) in carrier-
	# local space, i.e. carrier's facing is perpendicular to the threat axis.
	var to_threat := (threat.position - carrier.position).angle()
	var port_face := wrapf(to_threat + PI / 2.0, -PI, PI)
	var stbd_face := wrapf(to_threat - PI / 2.0, -PI, PI)
	var err_p := absf(wrapf(port_face - carrier.facing, -PI, PI))
	var err_s := absf(wrapf(stbd_face - carrier.facing, -PI, PI))
	var desired := port_face if err_p <= err_s else stbd_face
	carrier.facing = _rotate_toward(carrier.facing, desired, carrier.turn_rate * delta)
	# Hold position — broadside posture is anchored. Coast to a stop the same
	# way the no-waypoint default does.
	carrier.velocity = carrier.velocity.move_toward(Vector2.ZERO, carrier.accel * delta)
	carrier.position += carrier.velocity * delta
	return true


# Auto-PD-Curtain trigger scan. Counts inbound enemy missiles and torpedoes
# whose target is the carrier and that sit inside PD_BUBBLE_TRIGGER_RANGE.
# Once the threshold is crossed, consumes a charge and stamps the bubble.
func _try_carrier_pd_curtain(carrier: TUnit) -> void:
	if carrier.pd_bubble_charges <= 0:
		return
	if carrier.pd_bubble_until > _mission_time:
		return
	if _projectiles.is_empty():
		return
	var trigger_r2 := PD_BUBBLE_TRIGGER_RANGE * PD_BUBBLE_TRIGGER_RANGE
	var missiles := 0
	var torps := 0
	for p: Dictionary in _enemy_projectiles_near(carrier.position, PD_BUBBLE_TRIGGER_RANGE):
		if int(p.get("target_id", -1)) != carrier.id:
			continue
		if Vector2(p["pos"]).distance_squared_to(carrier.position) > trigger_r2:
			continue
		match String(p["kind"]):
			"missile": missiles += 1
			"torpedo": torps += 1
	if missiles >= PD_BUBBLE_TRIGGER_MISSILES or torps >= PD_BUBBLE_TRIGGER_TORPS:
		carrier.pd_bubble_charges -= 1
		carrier.pd_bubble_until = _mission_time + PD_BUBBLE_DURATION
		_notif("PD CURTAIN ENGAGED", 2.5)


func _move_carrier(carrier: TUnit, delta: float) -> void:
	# PD curtain auto-fire — order-agnostic. Triggers on projectile saturation
	# regardless of waypoint state.
	_try_carrier_pd_curtain(carrier)
	if carrier.waypoints.is_empty():
		# Auto-Broadside posture override. With no waypoint and a heavy enemy
		# capital in the broadside envelope, the carrier rotates to put the
		# threat on its beam. Falls through to the default coast-to-stop when
		# nothing qualifies.
		if _try_carrier_broadside(carrier, delta):
			return
		carrier.broadside_target_id = -1
		# No waypoint — coast to a stop instead of drifting forever.
		carrier.velocity = carrier.velocity.move_toward(Vector2.ZERO, carrier.accel * delta)
		carrier.position += carrier.velocity * delta
		return
	# Issuing a waypoint cancels the broadside posture. Renewing only happens
	# inside the no-waypoint branch above.
	carrier.broadside_target_id = -1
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
	# Gunship passive Flak Cloud — order-agnostic trigger. Saturation conditions
	# (enemy swarm or inbound missile) can fire any frame, not only when a
	# threat is being engaged. Ticking here covers ESCORT idle and PATROL.
	if wing.unit_type == "GUNSHIP":
		_try_passive_flak_cloud(wing)
	# Fighter passive Split-S — wing-level reflex. Trigger evaluates on the
	# leader (charges live there); on fire, the speed/turn boost and the
	# missile-lock break stamp on every craft so the flight breaks together.
	if wing.unit_type == "FIGHTER":
		_try_passive_split_s(wing, delta)
	# Scout passive ping triggers — first-contact, RECON arrival, retreat.
	# Order-agnostic for first-contact (always tick); the RECON-specific
	# triggers gate on order inside the helper.
	if wing.unit_type == "SCOUT":
		_try_passive_scout_ping(wing)
	# Hull-based RTB (player small craft only — capitals don't dock, enemies
	# have their own RTB ladder in _move_enemy_wing). Mean-hull read across
	# living craft matches the wings-panel HP bar, so the trigger fires when
	# the player can see the bar dip into red.
	if wing.craft_idx == 0 \
			and not wing.ai_controlled \
			and not _is_capital(wing) \
			and wing.order != WingOrder.RECALL:
		var crew := _wing_craft(wing.wing_idx, wing.team)
		if not crew.is_empty():
			var hull_sum := 0.0
			for c: TUnit in crew:
				hull_sum += c.hull
			if hull_sum / float(crew.size()) <= PLAYER_WING_RTB_HULL:
				_assign_order(wing, WingOrder.RECALL)
				_notif("%s — DAMAGED, RTB" % _hull_label(wing), 3.0)
	match wing.order:
		WingOrder.ESCORT:
			var carrier: TUnit = _carrier_for(wing)
			if carrier != null:
				var threat: TUnit = _nearest_enemy_to_carrier(carrier, ESCORT_THREAT_RANGE)
				if wing.unit_type == "GUNSHIP":
					# Anchored Screen — orbit the protectee at SCREEN_ORBIT_RADIUS
					# even when a threat exists. Omni cannons fire from the orbit
					# arc; the flak passive handles burst defence. Falls through
					# to standard pursuit only when no protectee is in range.
					var protectee: TUnit = _gunship_protectee(wing)
					if protectee != null:
						wing.patrol_angle = fmod(
							wing.patrol_angle + delta * 0.9, TAU
						)
						var orbit_dest: Vector2 = protectee.position + Vector2(
							cos(wing.patrol_angle), sin(wing.patrol_angle)
						) * GUNSHIP_SCREEN_ORBIT_RADIUS
						_steer_toward(wing, orbit_dest, delta)
						return
					if threat != null:
						_engage_target(wing, threat, delta)
						return
				if threat != null:
					_engage_target(wing, threat, delta)
				elif wing.unit_type == "FRIGATE":
					# Picket — slot ahead of the carrier on the threat vector
					# instead of trailing behind. AA screen meets the threat
					# before it reaches the slow strikers / carrier.
					var dest_p: Vector2 = _frigate_picket_dest(carrier)
					if wing.position.distance_to(dest_p) > 15.0:
						_steer_toward(wing, dest_p, delta)
					else:
						wing.facing = _rotate_toward(wing.facing,
							(dest_p - carrier.position).angle(),
							wing.turn_rate * delta)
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

		WingOrder.ATTACK:
			var tgt: TUnit = null
			# Bombers prefer the heaviest visible capital — torpedoes are
			# wasted on screen targets. Falls through to any visible enemy
			# only when no capital is in detect range.
			if wing.unit_type == "BOMBER":
				tgt = _bomber_pick_capital(wing.position, wing.team)
			if tgt == null:
				tgt = _nearest_visible_enemy(wing.position,
					["destroyer", "frigate"], wing.team)
			if tgt == null:
				tgt = _nearest_visible_enemy(wing.position, [], wing.team)
			if tgt:
				_engage_target(wing, tgt, delta)
			else:
				# No visible target — head to nearest last-known position
				var lk := _nearest_last_known_pos(wing.position, wing.team,
					["destroyer", "frigate"])
				if lk == Vector2.ZERO:
					lk = _nearest_last_known_pos(wing.position, wing.team, [])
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
				if _vis_set_for(wing.team).has(tgt_id):
					_engage_target(wing, _units[tgt_id], delta)
				elif _last_known_for(wing.team).has(tgt_id):
					# Target in fog — head to last known position
					var lk_pos: Vector2 = _last_known_for(wing.team)[tgt_id]["pos"] as Vector2
					if wing.position.distance_to(lk_pos) > 80.0:
						_steer_toward(wing, lk_pos, delta)
					else:
						# At last-known, orbit/search until target reappears
						wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
						_steer_toward(wing,
							lk_pos + Vector2(cos(wing.patrol_angle), sin(wing.patrol_angle)) * 140.0,
							delta)
				else:
					# Never seen — hold position where the order was issued.
					wing.order = WingOrder.PATROL
					wing.patrol_center = wing.position
			else:
				wing.strike_target_id = -1
				wing.order = WingOrder.PATROL
				wing.patrol_center = wing.position

		WingOrder.PATROL:
			# Lazy orbit around current patrol center (set at order assignment)
			wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
			var dest := wing.patrol_center + Vector2(
				cos(wing.patrol_angle), sin(wing.patrol_angle)
			) * 180.0
			_steer_toward(wing, dest, delta)

		WingOrder.RECON:
			# Wide sweep; Scout / Stealth Fighter both retreat when a spotted
			# enemy gets too close — the RECON order is the safe-distance
			# sweep, and both airframes were documented as honoring it.
			wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.4, TAU)
			var sweep_dest := wing.patrol_center + Vector2(
				cos(wing.patrol_angle), sin(wing.patrol_angle)
			) * 400.0
			_steer_toward(wing, sweep_dest, delta)
			if wing.unit_type == "RECON" or wing.unit_type == "SCOUT":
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
				wing.order = WingOrder.PATROL
				wing.patrol_center = wing.position
			else:
				var wp_target: Vector2 = wing.waypoints[0]
				if wing.position.distance_to(wp_target) < 18.0:
					wing.waypoints.pop_front()
					if wing.waypoints.is_empty():
						wing.order = WingOrder.PATROL
						wing.patrol_center = wing.position
				else:
					_steer_toward(wing, wp_target, delta)

		WingOrder.RECALL:
			var carrier: TUnit = _carrier_for(wing)
			if carrier != null:
				if wing.position.distance_to(carrier.position) < 40.0:
					var damage := 1.0 - wing.hull
					wing.docked      = true
					wing.dock_timer  = _dock_time(wing, damage)
					wing.dock_total  = wing.dock_timer
					wing.repair_rate = damage / wing.dock_timer if wing.dock_timer > 0.0 else 0.0
					_consume_carrier_ammo_on_dock(wing)
					print("[Tactical] Wing %s RTB — docked, %.0fs rearm." % [wing.unit_type, wing.dock_timer])
				else:
					_steer_toward(wing, carrier.position, delta)


func _move_enemy(unit: TUnit, delta: float) -> void:
	# Carrier-class enemies tick their launch cadence regardless of speed.
	if ENEMY_HANGAR_COMPOSITION.has(unit.unit_type):
		_tick_enemy_hangar(unit, delta)
		# Focus broker — one pick per carrier, refreshed at FOCUS_BROKER_INTERVAL
		# cadence with FOCUS_BROKER_LOCK hysteresis. Airborne wings of this
		# carrier soft-bias their target score toward parent.focus_target_id.
		_tick_enemy_focus(unit, delta)

	# Enemy small-craft branch off to a separate AI — they're launched from a
	# parent carrier, target friendlies, and RTB to refit when low. Wings fly
	# as flights: leader runs the state machine, followers fly formation.
	if unit.is_wing:
		if unit.craft_idx > 0:
			_move_follower(unit, delta)
		else:
			_move_enemy_wing(unit, delta)
		return

	# LOGISTIC_STRIKE convoy — enemy transports run on a fixed waypoint toward
	# their jump-out destination. They never engage; the danger is them
	# *escaping*, not fighting back.
	if unit.unit_type == "transport":
		_steer_toward(unit, unit.destination, delta)
		if unit.position.distance_to(unit.destination) < 80.0:
			_logistic_transport_escape(unit)
		return

	# STRIKE primary running for the jump-out — overrides _capital_ai_step.
	# Triggered by either the WITHDRAWING posture (set at spawn) or the
	# escape-threshold breakaway (hull < STRIKE_ESCAPE_HULL, latched in
	# _apply_damage). Either way, the primary stops engaging and steers
	# straight for strike_jump_out.
	if unit.is_primary_target and unit.strike_runner:
		_steer_toward(unit, unit.strike_jump_out, delta)
		return

	_capital_ai_step(unit, delta, 0)


# Despawn an enemy transport that reached its jump-out point. Counts as an
# escape (one less kill toward the LOGISTIC_STRIKE objective). Spawns a
# jump-out flash so the player sees the convoy slipping through.
func _logistic_transport_escape(transport: TUnit) -> void:
	_jump_in(transport.position)   # reuse the jump flash visual
	_logistic_escaped += 1
	_logistic_transport_ids.erase(transport.id)
	# Hand the primary-target ring to the next live transport, if any.
	if transport.is_primary_target:
		transport.is_primary_target = false
		for tid in _logistic_transport_ids:
			if tid in _units and (_units[tid] as TUnit).hull > 0.0:
				(_units[tid] as TUnit).is_primary_target = true
				_primary_id = tid
				break
	_units.erase(transport.id)
	_notif("CONVOY ELEMENT JUMPED OUT", 2.5)


# Resolve a LOGISTIC_STRIKE mission once every transport is gone (destroyed or
# escaped). `destroyed_real` is the count of NON-DECOY transports the player
# actually killed — decoys (archetype 2) don't count toward the tally.
#
# Outcome tier ladder (also surfaced in docs/mission-types.md
# #7 and consumed by _finish for score / debit / missions_succeeded):
#   3 — every real transport destroyed → 2-tick debit, full score + 20% bonus
#   2 — 2 real transports destroyed    → 1-tick debit, full score
#   1 — 1 real transport destroyed     → no debit, half score, no mission credit
#   0 — none destroyed                 → no debit, no score, fail
func _resolve_logistic_strike(destroyed_real: int) -> void:
	var tier: int = clampi(destroyed_real, 0, 3)
	if _mission:
		_mission.outcome_tier = tier
	match tier:
		3:
			_end_mission("CONVOY ANNIHILATED", true)
		2:
			_end_mission("CONVOY MAULED", true)
		1:
			_end_mission("CONVOY ESCAPED — PARTIAL HIT", false)
		_:
			_end_mission("CONVOY ESCAPED", false)


# Despawn a friendly resupply transport that reached its destination jump
# point. Counts as one delivered transport toward the ESCORT_RESUPPLY tier.
# Mirrors _logistic_transport_escape — jump flash, hand-off the primary tag
# to the next live transport so the HUD keeps tracking the spearhead.
func _resupply_transport_delivered(transport: TUnit) -> void:
	_jump_in(transport.position)   # reuse jump flash visual
	_resupply_delivered += 1
	_resupply_transport_ids.erase(transport.id)
	if transport.id == _escort_id:
		_escort_id = -1
		for tid in _resupply_transport_ids:
			if tid in _units and (_units[tid] as TUnit).hull > 0.0:
				_escort_id = tid
				break
	_units.erase(transport.id)
	_notif("CONVOY ELEMENT DELIVERED", 2.5)


# ---------------------------------------------------------------------------
# Enemy hangar (Phase 2 — carrier-launched wings)
# ---------------------------------------------------------------------------

# Friendly trigger range — once any team-0 unit gets this close, the parent
# starts launching wings from its hangar at ENEMY_LAUNCH_INTERVAL.
const ENEMY_LAUNCH_TRIGGER_RANGE := 1500.0


func _tick_enemy_hangar(parent: TUnit, delta: float) -> void:
	if parent.hull <= 0.0:
		return
	parent.launch_cooldown = maxf(0.0, parent.launch_cooldown - delta)
	if parent.launch_cooldown > 0.0:
		return
	# Trigger: any live, undocked friendly within range.
	var trigger_r2 := ENEMY_LAUNCH_TRIGGER_RANGE * ENEMY_LAUNCH_TRIGGER_RANGE
	var any_close := false
	for u: TUnit in _units.values():
		if u.team != 0 or u.hull <= 0.0 or u.docked:
			continue
		if u.position.distance_squared_to(parent.position) <= trigger_r2:
			any_close = true
			break
	if not any_close:
		return
	# Fleet Carrier — Alpha Strike Launch. The first time the trigger fires,
	# the carrier launches every ready wing simultaneously and stamps a shared
	# strike target (player carrier preferred, otherwise the closest threat
	# that just tripped the trigger) on every bomber/HF leader. After the
	# alpha, fall back to the standard ENEMY_LAUNCH_INTERVAL trickle.
	if parent.unit_type == "carrier" and not parent.first_wave_fired:
		_launch_enemy_alpha_strike(parent)
		parent.first_wave_fired = true
		parent.launch_cooldown = ENEMY_LAUNCH_INTERVAL
		return
	# Launch one ready wing — find a leader (craft_idx == 0) whose entire
	# flight is docked + rearmed, then launch the whole flight together.
	for u: TUnit in _units.values():
		if u.team == 1 and u.is_wing and u.craft_idx == 0 \
				and u.parent_id == parent.id \
				and u.docked and u.hull > 0.0 and u.dock_timer <= 0.0:
			_launch_enemy_wing(u)
			parent.launch_cooldown = ENEMY_LAUNCH_INTERVAL
			return


# Pick one wounded, hard-pressed friendly wing every FOCUS_BROKER_INTERVAL
# seconds. While `focus_locked_until` is in the future, the previous pick
# stays — hysteresis to keep airborne wings from thrashing as attacker counts
# shift frame-to-frame. The pick is a soft preference (FOCUS_BROKER_WEIGHT
# applied in _target_score) — Fighter Wingman Cover still wins for fighters
# peeling to defend a Bomber, so the broker steers without overriding.
func _tick_enemy_focus(parent: TUnit, delta: float) -> void:
	if parent.hull <= 0.0:
		return
	parent.focus_broker_cd = maxf(0.0, parent.focus_broker_cd - delta)
	# Drop a stale lock if the target died or vanished — lets the next refresh
	# pick fresh meat rather than re-evaluating against a corpse.
	if parent.focus_target_id != -1:
		if not (parent.focus_target_id in _units):
			parent.focus_target_id = -1
			parent.focus_locked_until = -1.0
		else:
			var ft: TUnit = _units[parent.focus_target_id]
			if ft.team != 0 or ft.hull <= 0.0 or ft.docked:
				parent.focus_target_id = -1
				parent.focus_locked_until = -1.0
	if parent.focus_broker_cd > 0.0:
		return
	parent.focus_broker_cd = FOCUS_BROKER_INTERVAL
	# Hysteresis — don't flip the pick while the lock window is open.
	if _mission_time < parent.focus_locked_until and parent.focus_target_id != -1:
		return
	# Walk this carrier's airborne wings and tally attacker counts per target.
	# Only count wings that are alive, undocked, and engaging team-0 visible
	# units — the broker should only consider targets that enemies can actually
	# pile on.
	var attackers: Dictionary = {}   # friendly id → int count
	for u: TUnit in _units.values():
		if not (u.team == 1 and u.is_wing and not u.docked and u.hull > 0.0):
			continue
		if u.parent_id != parent.id:
			continue
		if u.target_id == -1 or not (u.target_id in _units):
			continue
		var t: TUnit = _units[u.target_id]
		if t.team != 0 or t.hull <= 0.0 or t.docked:
			continue
		attackers[t.id] = int(attackers.get(t.id, 0)) + 1
	# Score candidates: must satisfy attacker threshold AND hull cap. Tie-break
	# lowest hull (finish-the-wreck preference).
	var best_id: int = -1
	var best_hull: float = INF
	for fid in attackers:
		if int(attackers[fid]) < FOCUS_BROKER_MIN_ATTACKERS:
			continue
		var f: TUnit = _units[fid]
		if f.hull >= FOCUS_BROKER_HULL_MAX:
			continue
		if f.hull < best_hull:
			best_hull = f.hull
			best_id = fid
	if best_id == -1:
		# No eligible target — clear the focus so wings don't keep pulling on
		# yesterday's pick.
		parent.focus_target_id = -1
		return
	if best_id != parent.focus_target_id:
		parent.focus_target_id = best_id
		parent.focus_locked_until = _mission_time + FOCUS_BROKER_LOCK
		# Visual tell — pulse-ring the new focus blip for one short frame so
		# the player can see the coordination decision land.
		var pick: TUnit = _units[best_id]
		pick.focus_pulse_until = _mission_time + FOCUS_PULSE_DURATION
		queue_redraw()


func _launch_enemy_wing(wing: TUnit) -> void:
	if not (wing.parent_id in _units):
		return
	var parent: TUnit = _units[wing.parent_id]
	if parent.hull <= 0.0:
		return
	# Multi-craft enemy wings: launch every live, docked craft of the wing as
	# a flight. Followers spawn at formation-slot offsets so the wing exits the
	# hangar in formation.
	var craft: Array = []
	for u: TUnit in _units.values():
		if u.team == 1 and u.is_wing and u.wing_idx == wing.wing_idx \
				and u.hull > 0.0 and u.docked:
			craft.append(u)
	craft.sort_custom(func(a: TUnit, b: TUnit) -> bool: return a.craft_idx < b.craft_idx)
	var fwd := Vector2(cos(parent.facing), sin(parent.facing))
	var perp := Vector2(-fwd.y, fwd.x)
	for c: TUnit in craft:
		c.docked = false
		var foff: Vector2 = _formation_offset(c.craft_idx)
		# Deterministic launch scatter (Agent #7) — was a bare randf_range pair,
		# which desynced every enemy hangar launch on tick one.
		var elk: int = SimRand.mix([_SALT_ENEMY_LAUNCH, _sim_tick, c.id])
		c.position = parent.position \
				+ fwd * (SimRand.randf_range_key(elk, 40.0, 90.0) - foff.y) \
				+ perp * (SimRand.randf_range_key(
					SimRand.mix([elk, 1]), -50.0, 50.0) + foff.x)
		c.facing   = parent.facing
		c.velocity = Vector2.ZERO
		c.target_id = -1
		c.ai_state = "patrol"
		c.missiles  = c.max_missiles
		c.ammo      = c.max_ammo
		c.torpedoes = c.max_torpedoes
		c.bomber_run_phase    = 0
		c.bomber_egress_until = -1.0
		c.bomber_egress_dir   = Vector2.ZERO
		c.hf_dive_armed = false
		c.extend_until  = -1.0
		c.extend_dir    = Vector2.ZERO
		# Fighter Split-S — drop any active boost from the prior sortie so the
		# relaunched flight starts at baseline turn_rate / speed_mul.
		if c.splits_until > 0.0:
			c.splits_until = -1.0
			c.speed_mul = 1.0
			c.turn_rate = c.turn_rate / FIGHTER_SPLITS_TURN_MUL
		c.fighter_tail_timer = 0.0
		_reset_weapon_cooldowns(c)


# Fleet Carrier alpha-strike — launch every ready wing in one frame and stamp
# a shared strike_target_id on bomber/HF leaders so the package commits as one
# coordinated push. Fighter-class wings keep their own picker (escort role,
# fall through to standard `_pick_enemy_wing_target`). Called once per parent
# carrier from `_tick_enemy_hangar`; subsequent launches use the standard path.
func _launch_enemy_alpha_strike(parent: TUnit) -> void:
	# Resolve the strike anchor — prefer the player carrier; fall back to the
	# nearest team-0 unit that tripped the trigger if the carrier is gone.
	# Prefer the NEAREST hostile carrier (Agent #5) — in multiplayer there are
	# several, and hard-coding the local one would make every client's AI commit
	# to a different target. Single-player has exactly one, unchanged.
	var anchor_id := -1
	var anchor_d2 := INF
	for pc: TUnit in _units.values():
		if not pc.is_carrier or pc.ai_controlled or pc.hull <= 0.0:
			continue
		if pc.team == parent.team:
			continue
		var d2 := parent.position.distance_squared_to(pc.position)
		if d2 < anchor_d2:
			anchor_d2 = d2
			anchor_id = pc.id
	if anchor_id == -1:
		var nearest := _nearest_in_range(
			parent.position, 0, ENEMY_LAUNCH_TRIGGER_RANGE
		)
		if nearest:
			anchor_id = nearest.id
	# Walk every ready leader of this hangar and launch in one frame. Stamp
	# strike_target_id on bomber/HF leaders only — fighters stay flexible.
	for u: TUnit in _units.values():
		if u.team != 1 or not u.is_wing or u.craft_idx != 0:
			continue
		if u.parent_id != parent.id or not u.docked:
			continue
		if u.hull <= 0.0 or u.dock_timer > 0.0:
			continue
		_launch_enemy_wing(u)
		if anchor_id != -1 and (u.unit_type == "BOMBER" or u.unit_type == "HEAVY_FIGHTER"):
			# Override the launched flight's target acquisition so the strike
			# commits even if the anchor sits outside detect_range. Stamping
			# both strike_target_id (record) and target_id (live engagement)
			# on every craft skips the standard `_pick_enemy_wing_target` gate.
			for c: TUnit in _units.values():
				if c.team == 1 and c.is_wing and c.wing_idx == u.wing_idx:
					c.strike_target_id = anchor_id
					c.target_id = anchor_id


func _move_enemy_wing(wing: TUnit, delta: float) -> void:
	if wing.docked:
		return

	# Reactive passives mirror the player side. The trigger helpers are now
	# team-symmetric (read `_visible_to(wing)` and the symmetric projectile
	# bucket) and gate on airframe + charges, so enemy fighters reflex Split-S
	# under missile fire or sustained tail-chase exactly like the player.
	# Charges are granted in `_apply_enemy_wing_perks` on the supply-tier ladder.
	if wing.unit_type == "FIGHTER":
		_try_passive_split_s(wing, delta)

	# RTB trigger — OR'd named gates. Reads as a checklist:
	#   RTB_HULL_LOW       hull at or below ENEMY_WING_RTB_HULL (legacy 0.30)
	#   RTB_DRY            every weapon counter spent (_wing_is_dry)
	#   RTB_LAST_OF_WING   sole survivor of a wing that launched >= 3 craft
	#   RTB_OUTNUMBERED    >= 3 visible enemy attackers AND hull < 0.55
	#   RTB_PARENT_RECALL  parent carrier hull < 0.40 (carrier panics)
	var dry := _wing_is_dry(wing)
	var rtb_hull_low      := wing.hull <= ENEMY_WING_RTB_HULL
	var rtb_dry           := dry
	var rtb_last_of_wing  := _wing_is_last_survivor(wing)
	var rtb_outnumbered   := wing.hull < 0.55 and _count_visible_attackers(wing) >= 3
	var parent_alive := wing.parent_id != -1 and wing.parent_id in _units \
			and (_units[wing.parent_id] as TUnit).hull > 0.0
	var rtb_parent_recall := parent_alive \
			and (_units[wing.parent_id] as TUnit).hull < 0.40
	var should_rtb := rtb_hull_low or rtb_dry or rtb_last_of_wing \
			or rtb_outnumbered or rtb_parent_recall
	if should_rtb and parent_alive and wing.ai_state != "rtb":
		wing.ai_state = "rtb"
		# Earned kill-confirm chip: the player whittled an enemy wing down to
		# one craft. Once per wing (parent.lost_contact_chip_seen reuse would
		# collide — separate latch on the wing leader).
		if rtb_last_of_wing and not wing.wing_broken_chip_seen:
			wing.wing_broken_chip_seen = true
			_notif("Enemy wing broken", 2.0)
	# Panic Break — short-lived reflex when missile saturation pushes a fighter
	# below half hull AND no Split-S charge is available. Separate from RTB:
	# wing keeps target, doesn't dock, just breaks away from the projectile
	# centroid for PANIC_DURATION s. Explicit exit by timer.
	if wing.unit_type == "FIGHTER" and wing.panic_until < _mission_time \
			and wing.splits_charges <= 0 and wing.hull < 0.5:
		# _enemy_missile_centroid returns Vector2.INF when fewer than
		# PANIC_MISSILE_THRESHOLD inbound missiles are inside the scan ring.
		var panic_centroid: Vector2 = _enemy_missile_centroid(wing.position, PANIC_SCAN_RADIUS)
		if panic_centroid != Vector2.INF:
			wing.panic_until = _mission_time + PANIC_DURATION
			var away := wing.position - panic_centroid
			if away.length_squared() > 0.01:
				wing.panic_away_dir = away.normalized()
			else:
				wing.panic_away_dir = Vector2.RIGHT.rotated(wing.facing + PI)

	# Drop any dead / docked target reference.
	if wing.target_id in _units:
		var t: TUnit = _units[wing.target_id]
		if t.hull <= 0.0 or t.docked or t.team != 0:
			wing.target_id = -1
			wing.strike_target_id = -1
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0

	# Lost-contact reflex. With enemies now fog-gated, an alpha-strike anchor or
	# previously-acquired target may sit outside _visible_friendly_ids if the
	# player kites out of sensor range. Stamp a LOST_CONTACT_TIMEOUT countdown
	# on the first invisible frame; on expiry, drop the strike anchor and let
	# the wing return to patrol around its parent. Reacquiring (target visible
	# again) clears the timer.
	if wing.target_id != -1:
		if _visible_friendly_ids.has(wing.target_id):
			# Reacquired — drop any pending lost-contact window.
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0
		else:
			if wing.lost_contact_until < 0.0:
				wing.lost_contact_until = _mission_time + LOST_CONTACT_TIMEOUT
				wing.formation_compress_until = _mission_time + LOST_CONTACT_TIMEOUT
				# Fire the chip once per parent wave so a 5-wing strike package
				# generates a single notification, not five.
				if wing.parent_id in _units:
					var parent: TUnit = _units[wing.parent_id]
					if not parent.lost_contact_chip_seen:
						parent.lost_contact_chip_seen = true
						_notif("Enemy strike lost contact", 2.0)
			elif _mission_time >= wing.lost_contact_until:
				wing.target_id        = -1
				wing.strike_target_id = -1
				wing.lost_contact_until = -1.0
				wing.formation_compress_until = -1.0

	# Refresh / acquire target while not RTBing.
	if wing.ai_state != "rtb" and wing.target_id == -1:
		var picked := _pick_enemy_wing_target(wing)
		if picked:
			wing.target_id = picked.id
			wing.lost_contact_until = -1.0
			wing.formation_compress_until = -1.0

	if wing.ai_state == "rtb":
		_enemy_wing_rtb(wing, delta)
		return

	# Panic Break override — steer along the cached away-vector for the rest of
	# the panic window. Skips both engage and loiter so the break is uninterrupted;
	# weapon AI in _update_weapons still gets to fire in arc on the original
	# target during the break. Explicit exit by timer (panic_until expiry).
	if wing.panic_until > _mission_time and wing.panic_away_dir != Vector2.ZERO:
		var dest := wing.position + wing.panic_away_dir * 400.0
		_steer_toward(wing, dest, delta)
		return

	if wing.target_id in _units:
		_engage_target(wing, _units[wing.target_id], delta)
		return

	# No target — loiter near parent (or current position if feral).
	_enemy_wing_loiter(wing, delta)


func _pick_enemy_wing_target(wing: TUnit) -> TUnit:
	# Per-airframe scoring lives in _target_score. The candidate gate (team,
	# hull, dock, cloak, detect range) stays here so every airframe shares the
	# same eligibility rules. Enemies now respect fog symmetrically — they
	# can only target friendlies that have been seen by an enemy sensor this
	# frame (_visible_friendly_ids, populated in _update_visibility).
	var best: TUnit = null
	var dr2 := wing.detect_range * wing.detect_range
	var best_score := dr2 + 1.0
	var wp := wing.position
	# Pre-resolved, pre-filtered (hull/dock) array for this side — see
	# _vis_units_for. Distance is tested before the class and cloak checks
	# because it rejects the most candidates for the least work.
	for u: TUnit in _vis_units_for(wing.team):
		var d2 := wp.distance_squared_to(u.position)
		if d2 > dr2:
			continue
		if not (u.is_wing or u.is_carrier or u.is_npc_capital or u.is_station):
			continue
		# Cloak skip is redundant with the visibility set (cloaked units are
		# excluded from it), but kept defensively.
		if u.cloak_until > _mission_time and u.cloak_decloak_until <= _mission_time:
			continue
		var score := _target_score(wing, u, d2)
		if score < best_score:
			best_score = score
			best = u
	return best


# Team-symmetric fog query: returns the visibility set FROM the perspective of
# `wing`. For team-0 (player) callers, returns the player's view of enemies
# (_visible_enemy_ids). For team-1 (enemy) callers, returns the enemy's view of
# friendlies (_visible_friendly_ids). Use this in any reactive trigger that
# scans for "who can I see right now" so the same code works on both teams.
func _visible_to(wing: TUnit) -> Dictionary:
	if wing.team == 0:
		return _visible_enemy_ids
	return _visible_friendly_ids


# Per-airframe target preference. Lower score = preferred. Returns a multiplier
# applied to base_d2 (squared distance) so all airframes share the same range
# fall-off; per-airframe biases just rescale. Per-unit agents add their case to
# express role-specific preferences (Stealth Fighter hunts wounded capitals,
# Fighter covers strike wings, etc).
func _target_score(wing: TUnit, candidate: TUnit, base_d2: float) -> float:
	var capital: bool = candidate.is_carrier or candidate.is_npc_capital or candidate.is_station
	# Focus broker — soft preference applied across every airframe arm. The
	# parent carrier's _tick_enemy_focus stamps focus_target_id on the most-
	# shot-at wounded friendly; matching candidates get the FOCUS_BROKER_WEIGHT
	# (< 1.0) multiplier. Stays compatible with the Fighter Wingman Cover
	# weight (×0.225) so fighters can still peel to cover a wingmate.
	var focus_mul: float = 1.0
	if wing.team == 1 and wing.parent_id in _units:
		var parent: TUnit = _units[wing.parent_id]
		if parent.focus_target_id == candidate.id and candidate.id != -1:
			focus_mul = FOCUS_BROKER_WEIGHT
	match wing.unit_type:
		"BOMBER":
			# Bombers prefer heaviest capital first (hangar > line > screen),
			# then small craft last. _bomber_target_weight encodes the ladder.
			# Clamp the weight floor at 0.40 — the raw 0.20 carrier weight pulled
			# bombers across the 19,800-px map for a distant carrier even when a
			# closer cruiser was on offer. Flooring carrier/support_carrier/cruiser
			# to the same 0.40 makes distance the tiebreaker among heavy capitals;
			# destroyer (0.55), frigate (0.85), small craft (1.0) keep their gap.
			return base_d2 * maxf(_bomber_target_weight(candidate), 0.40) * focus_mul
		"RECON":
			# Stealth Fighter — capital prey only. De-weight wings heavily so a
			# straggler frigate doesn't pull the dagger off a wounded cruiser.
			# Low-hull capitals (≤60%) are juicier — finish-the-wreck targeting.
			if candidate.is_wing:
				return base_d2 * 6.0 * focus_mul
			if not capital:
				return base_d2 * 3.0 * focus_mul
			var w: float = 1.0
			if candidate.hull < 0.6:
				w *= 0.5
			return base_d2 * w * focus_mul
		"FIGHTER":
			# Wingman Cover — bias toward enemies whose current target is a
			# friendly Bomber, Heavy Fighter, Scout, or capital (the slow /
			# fragile ships that need cover). The Hellcat peels off to whoever
			# is shooting their wingmate.
			if candidate.is_wing:
				var weight: float = 0.5
				var ctid: int = candidate.target_id
				if ctid in _units:
					var ct: TUnit = _units[ctid]
					if ct.team == wing.team and ct.hull > 0.0:
						var protectee: bool = ct.is_carrier or ct.is_npc_capital \
							or (ct.is_wing and (ct.unit_type == "BOMBER" \
								or ct.unit_type == "HEAVY_FIGHTER" \
								or ct.unit_type == "SCOUT"))
						if protectee:
							weight *= 0.45
				return base_d2 * weight * focus_mul
			return base_d2 * focus_mul
		_:
			# Default: prefer wings (small craft), fall through to capitals.
			if candidate.is_wing:
				return base_d2 * 0.5 * focus_mul
			return base_d2 * focus_mul


# Bomber tiered capital preference. Heaviest capital first (Proposal #4).
# Carrier 0.20, support carrier 0.25, cruiser 0.35, destroyer 0.55, frigate
# 0.85, small craft 1.0. Used by both _target_score (enemy bomber AI) and
# _bomber_pick_capital (friendly bomber ATTACK target).
func _bomber_target_weight(target: TUnit) -> float:
	if target.is_carrier:
		if target.unit_type == "carrier":
			return 0.20
		return 0.25                                  # support_carrier
	match target.unit_type:
		"cruiser",   "CRUISER":   return 0.35
		"destroyer", "DESTROYER": return 0.55
		"frigate",   "FRIGATE":   return 0.85
		_: return 1.0


# Friendly bomber's ATTACK target picker — heaviest visible capital first.
# Returns null if no capital is visible (caller falls back to any enemy).
func _bomber_pick_capital(from: Vector2, team: int = 0) -> TUnit:
	var best: TUnit = null
	var best_score := INF
	# Pre-resolved, hull/dock-filtered array for this side (see _vis_units_for)
	# instead of re-resolving every visible id to a unit on each call.
	for u: TUnit in _vis_units_for(team):
		if not _is_capital(u):
			continue
		var w: float = _bomber_target_weight(u)
		if w >= 1.0:
			continue                                  # not a capital tier
		var d2: float = from.distance_squared_to(u.position)
		var s: float = d2 * w
		if s < best_score:
			best_score = s
			best = u
	return best


func _enemy_wing_rtb(wing: TUnit, delta: float) -> void:
	if wing.parent_id == -1 or not (wing.parent_id in _units):
		# Parent gone — go feral, fight on with whatever ordnance remains.
		wing.parent_id = -1
		wing.ai_state = "patrol"
		return
	var parent: TUnit = _units[wing.parent_id]
	if parent.hull <= 0.0:
		wing.parent_id = -1
		wing.ai_state = "patrol"
		return
	if wing.position.distance_to(parent.position) < 40.0:
		var damage := 1.0 - wing.hull
		wing.docked      = true
		wing.dock_timer  = _dock_time(wing, damage)
		wing.dock_total  = wing.dock_timer
		wing.repair_rate = damage / wing.dock_timer if wing.dock_timer > 0.0 else 0.0
	else:
		_steer_toward(wing, parent.position, delta)


func _enemy_wing_loiter(wing: TUnit, delta: float) -> void:
	var center: Vector2 = wing.position
	if wing.parent_id != -1 and wing.parent_id in _units:
		center = (_units[wing.parent_id] as TUnit).position
	wing.patrol_angle = fmod(wing.patrol_angle + delta * 0.6, TAU)
	var dest := center + Vector2(
		cos(wing.patrol_angle), sin(wing.patrol_angle)
	) * 280.0
	_steer_toward(wing, dest, delta)


func _move_follower(follower: TUnit, delta: float) -> void:
	if follower.docked:
		return
	# Promote to leader if no live leader exists. _wing_leader handles the
	# in-place craft_idx swap; the next frame this unit takes the leader path.
	var leader: TUnit = _wing_leader(follower.wing_idx, follower.team)
	if leader == null or leader.id == follower.id:
		# Either we just got promoted, or there is no leader at all. Either
		# way, fall back to the leader path so this craft can run orders.
		# Control picks the state machine, not side (a team-1 human/bot wing).
		if not follower.ai_controlled:
			_move_wing(follower, delta)
		else:
			_move_enemy_wing(follower, delta)
		return

	# Leader is RECALLing — follower also seeks the carrier dock. Each craft
	# docks individually when it enters the dock zone (see RECALL handler).
	if not follower.ai_controlled and leader.order == WingOrder.RECALL \
			and _carrier_for(follower) != null:
		var carrier: TUnit = _carrier_for(follower)
		if follower.position.distance_to(carrier.position) < 40.0:
			var damage := 1.0 - follower.hull
			follower.docked      = true
			follower.dock_timer  = _dock_time(follower, damage)
			follower.dock_total  = follower.dock_timer
			follower.repair_rate = damage / follower.dock_timer if follower.dock_timer > 0.0 else 0.0
			_consume_carrier_ammo_on_dock(follower)
		else:
			_steer_toward(follower, carrier.position, delta)
		return

	# Enemy follower whose leader is in RTB: head to parent carrier.
	if follower.team == 1 and leader.ai_state == "rtb" \
			and follower.parent_id != -1 and follower.parent_id in _units:
		var parent: TUnit = _units[follower.parent_id]
		if follower.position.distance_to(parent.position) < 40.0:
			var damage := 1.0 - follower.hull
			follower.docked      = true
			follower.dock_timer  = _dock_time(follower, damage)
			follower.dock_total  = follower.dock_timer
			follower.repair_rate = damage / follower.dock_timer if follower.dock_timer > 0.0 else 0.0
		else:
			_steer_toward(follower, parent.position, delta)
		return

	# Opportunistic engagement — each craft picks its own target every frame.
	# When a target is within range and arc, break formation to engage; when
	# nothing is in reach, fly the formation slot relative to the leader.
	var tgt: TUnit = _follower_pick_target(follower, leader)
	if tgt != null:
		_engage_target(follower, tgt, delta)
		return

	# Default: formation slot. Place follower at leader.position +
	# perp*sx - fwd*sy in leader-local space, exactly mirroring _svg_pt.
	var fwd  := Vector2(cos(leader.facing), sin(leader.facing))
	var perp := Vector2(-sin(leader.facing), cos(leader.facing))
	var foff: Vector2 = _formation_offset(follower.craft_idx)
	# Lost-contact tells: compress the wedge while leader.formation_compress_until
	# is in the future. Visual cue that the wing has lost sensor on its target.
	if leader.formation_compress_until > _mission_time:
		foff *= 0.55
	var dest := leader.position + perp * foff.x - fwd * foff.y
	_steer_toward(follower, dest, delta)


# Per-craft target acquisition. Followers prefer whatever the leader is
# engaging when in range; otherwise the nearest visible enemy in detect range.
# Each craft running its own pick lets the formation spread fire across
# multiple targets when the leader is committed.
func _follower_pick_target(follower: TUnit, leader: TUnit) -> TUnit:
	var dr2: float = follower.detect_range * follower.detect_range
	# Player-commanded leaders' STRIKE order: prefer the strike target if their
	# side can see it. Control, not side: a team-1 human or bot wing strikes too.
	if not follower.ai_controlled:
		if leader.order == WingOrder.STRIKE and leader.strike_target_id in _units:
			var st: TUnit = _units[leader.strike_target_id]
			if st.hull > 0.0 and not st.docked \
					and _vis_set_for(follower.team).has(st.id) \
					and follower.position.distance_squared_to(st.position) <= dr2:
				return st
	# Enemy leader pursuing a target: same preference, but fog-gated.
	# The leader may be holding a target_id that is no longer visible to any
	# enemy sensor (lost-contact window). Followers don't inherit a target the
	# enemy collectively can't see.
	if follower.team == 1 and leader.target_id in _units:
		var lt: TUnit = _units[leader.target_id]
		if lt.hull > 0.0 and not lt.docked \
				and _visible_friendly_ids.has(lt.id) \
				and follower.position.distance_squared_to(lt.position) <= dr2:
			return lt
	# Fall through: a human-commanded craft takes the nearest opponent its own
	# side can see; an AI craft runs the scored picker (which also range-gates
	# on its detect_range).
	if not follower.ai_controlled:
		return _nearest_visible_enemy(follower.position, [], follower.team)
	return _pick_enemy_wing_target(follower)


func _steer_toward(unit: TUnit, dest: Vector2, delta: float) -> void:
	# Stationary units (stations, idle escort targets) never move.
	if unit.speed <= 0.0 and unit.accel <= 0.0:
		return
	# Cruiser Siege Mode anchors the unit in place — bleed velocity but skip
	# both rotation and translation.
	if unit.siege_until > _mission_time:
		unit.velocity = unit.velocity.move_toward(Vector2.ZERO, unit.accel * delta)
		unit.position += unit.velocity * delta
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
	var desired_vel := thrust_dir * unit.speed * unit.speed_mul
	unit.velocity = unit.velocity.move_toward(desired_vel, unit.accel * delta)
	unit.position += unit.velocity * delta


func _rotate_toward(current: float, target: float, max_step: float) -> float:
	var diff := wrapf(target - current, -PI, PI)
	if absf(diff) <= max_step:
		return target
	return current + signf(diff) * max_step


func _engage_target(wing: TUnit, target: TUnit, delta: float) -> void:
	if wing.traits != null:   # HOOK on_engage
		wing.traits.on_engage(self, wing, target)
	# Bomber-specific: torpedo bombing run on capital targets supersedes the
	# generic dispatch. _try_bombing_run returns true if it consumed the move
	# (APPROACH or EGRESS phase); false falls through (non-capital target,
	# torpedoes dry, or charge spent — bomber reverts to standard pursuit).
	if wing.unit_type == "BOMBER" and _try_bombing_run(wing, target, delta):
		return
	# Heavy Fighter passive Dive Strike. _try_hf_dive_strike returns true if it
	# consumed the move (commit dive, mid-dive run, or post-dive extend); false
	# falls through to standard pursuit (no dive charge, non-capital target,
	# inside trigger range, or extend already done).
	if wing.unit_type == "HEAVY_FIGHTER" and _try_hf_dive_strike(wing, target, delta):
		return
	# Cruiser passive Siege Mode — opportunistic auto-trigger before movement
	# dispatch. Doesn't consume the move (siege only changes state); standoff
	# kite profile still drives positioning.
	if wing.unit_type == "CRUISER":
		_try_passive_siege(wing)
	# Destroyer passive Long Lance Salvo — opportunistic auto-trigger on heavy
	# capital targets in arc + range with all 4 tubes off cooldown. Doesn't
	# consume the move; the kite profile drives positioning.
	if wing.unit_type == "DESTROYER":
		_try_passive_long_lance(wing, target)
	# Frigate passive Point-Defense Surge — saturation/swarm trigger; checks
	# global state (projectiles + visible enemies), not the engagement target.
	if wing.unit_type == "FRIGATE":
		_try_passive_pd_surge(wing)
	# Stealth Fighter passive Dagger Run — pop cloak inside the approach
	# window when committing to a capital target. The existing pursuit then
	# closes under cloak; the torpedo + missile fire when range allows.
	if wing.unit_type == "RECON":
		_try_stealth_dagger_cloak(wing, target)
	# Gunship passive Flak Cloud — saturation-driven; checks global state
	# (visible enemies + inbound missiles), not the engagement target. Trigger
	# fires whenever the swarm/missile gate trips, regardless of whether
	# pursuit or anchored screen drives positioning.
	if wing.unit_type == "GUNSHIP":
		_try_passive_flak_cloud(wing)
	# Per-airframe profile dispatch. Default is the legacy "fly through" pursuit
	# (small perpendicular bias so the target stays inside the narrow fore arc
	# for most of each pass). Strike-class airframes register kite profiles.
	var profile: Dictionary = ENGAGE_PROFILE.get(wing.unit_type, {})
	if wing.traits != null:   # HOOK engage_profile
		profile = wing.traits.engage_profile(self, wing, target, profile)
	var kind: String = String(profile.get("kind", "pursuit"))
	match kind:
		"kite":
			_engage_kite(wing, target, profile, delta)
		_:
			_engage_pursuit(wing, target, delta)


# Bomber bombing-run phase machine (Proposal #1, replaces [T] hotkey).
#
# APPROACH: fly straight at the capital target. On entry inside
# BOMBER_COMMIT_RANGE_FRAC × torpedo range AND with the leader's salvo charge
# still loaded AND with at least one torpedo on each surviving craft, fire the
# wing-wide salvo via _try_fire_torpedo_salvo_for and stamp every craft into
# EGRESS for BOMBER_EGRESS_DURATION s. Direction is the right-hand
# perpendicular of the engagement vector (bank away).
#
# EGRESS: steer 120° off the engagement vector at full speed for the duration,
# then drop back to APPROACH and re-engage.
#
# Returns false (caller falls through to standard pursuit/kite) if the target
# isn't a capital, the bomber's charge is gone, or torpedoes are dry — in any
# of those cases the bomber should still hold the line with cannons rather
# than disengaging. AUTO-SALVO stance off also disables the auto-fire (the
# bomber stays in APPROACH and rams cannons, never committing the salvo).
func _try_bombing_run(wing: TUnit, target: TUnit, delta: float) -> bool:
	if not _is_capital(target):
		return false
	if wing.bomber_run_phase == 1:
		# EGRESS — bank away at the locked direction until duration expires.
		if _mission_time < wing.bomber_egress_until:
			var dest: Vector2 = wing.position + wing.bomber_egress_dir * 480.0
			_steer_toward(wing, dest, delta)
			return true
		# Egress done — back to APPROACH.
		wing.bomber_run_phase = 0
		wing.bomber_egress_until = -1.0
	# APPROACH — fly straight at the target.
	var to_target: Vector2 = target.position - wing.position
	var d: float = to_target.length()
	_steer_toward(wing, target.position, delta)
	# Commit gate: per-craft torpedo readiness, leader charge, AUTO-SALVO stance.
	var leader: TUnit = _wing_leader(wing.wing_idx, wing.team)
	if leader == null:
		return true
	if leader.salvo_charges <= 0:
		return true
	if not _stance_on(leader, "AUTO-SALVO"):
		return true
	if wing.torpedoes <= 0:
		return true
	var commit_r: float = _bomber_torpedo_range(wing) * BOMBER_COMMIT_RANGE_FRAC
	if d > commit_r:
		return true
	# Inside commit range — fire the wing-wide salvo and stamp every craft
	# into EGRESS. Salvo handler aborts cleanly if no craft can land any
	# torpedo (no charge spent).
	_try_fire_torpedo_salvo_for(leader)
	if leader.salvo_charges > 0:
		# Salvo aborted (no in-arc target); stay in APPROACH for next frame.
		return true
	var dir_unit: Vector2 = (to_target / d) if d > 0.5 else Vector2.RIGHT.rotated(wing.facing)
	# Bank 120° off the engagement vector; flight parity decides which side.
	var sign: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	var egress_dir: Vector2 = dir_unit.rotated(BOMBER_EGRESS_TURN * sign) * -1.0
	for c: TUnit in _wing_craft(wing.wing_idx, wing.team):
		c.bomber_run_phase    = 1
		c.bomber_egress_until = _mission_time + BOMBER_EGRESS_DURATION
		c.bomber_egress_dir   = egress_dir
	return true


# Max torpedo range across the bomber's loaded torpedo hardpoints. Falls back
# to 780 (stock Bomber torpedo range) if no torpedo hardpoint is present, so
# the commit gate stays sane for variant overlays that drop range below stock.
func _bomber_torpedo_range(wing: TUnit) -> float:
	var r := 0.0
	for w: Dictionary in wing.weapons:
		if String(w.get("kind", "")) != "torpedo":
			continue
		r = maxf(r, float(w.get("range", 0.0)))
	return r if r > 0.0 else 780.0


# Heavy Fighter passive Dive Strike state machine.
#   Phase EXTEND (extend_until > _mission_time): fly extend_dir; suppresses
#     normal pursuit so the HF separates from the target before reacquiring.
#   Phase DIVE (speed_mul > 1.0): fly straight at target; weapons fire under
#     normal arc rules. On expiry the per-craft hf_dive_armed flag rolls into
#     EXTEND with extend_dir banked perpendicular off the engagement vector.
#   Phase APPROACH (default): if leader has a dive charge, target is capital,
#     and distance > HF_DIVE_TRIGGER_RANGE, fire DIVE_BOOST and arm extend.
# Returns true if it consumed the move; false to fall through to standard
# pursuit (no charge available and no active phase).
func _try_hf_dive_strike(wing: TUnit, target: TUnit, delta: float) -> bool:
	# EXTEND phase — suppress targeting and bank away.
	if _mission_time < wing.extend_until:
		var dest_e: Vector2 = wing.position + wing.extend_dir * 480.0
		_steer_toward(wing, dest_e, delta)
		return true
	# Dive just expired this frame — arm extend with a perpendicular bank off
	# the engagement vector. wing_idx parity splits the wing onto opposite
	# climb-out sides so a 5-craft flight doesn't stack on one curve.
	if wing.hf_dive_armed and wing.speed_mul <= 1.0:
		var to_t: Vector2 = target.position - wing.position
		var d_t: float = to_t.length()
		var fwd: Vector2 = (to_t / d_t) if d_t > 0.5 else Vector2.RIGHT.rotated(wing.facing)
		var sgn: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
		var perp: Vector2 = Vector2(-fwd.y, fwd.x) * sgn
		wing.extend_dir   = perp
		wing.extend_until = _mission_time + HF_EXTEND_DURATION
		wing.hf_dive_armed = false
		var dest_x: Vector2 = wing.position + perp * 480.0
		_steer_toward(wing, dest_x, delta)
		return true
	# Mid-dive: straight run at the target.
	if wing.speed_mul > 1.0:
		_steer_toward(wing, target.position, delta)
		return true
	# APPROACH: try to commit a dive on capital targets at stand-off range.
	if not _is_capital(target):
		return false
	var leader: TUnit = _wing_leader(wing.wing_idx, wing.team)
	if leader == null or leader.dive_charges <= 0:
		return false
	var d: float = wing.position.distance_to(target.position)
	if d <= HF_DIVE_TRIGGER_RANGE:
		return false
	_try_fire_dive_boost_for(leader)
	if leader.dive_charges > 0:
		# Dive failed to commit (e.g. already boosted). Fall through.
		return false
	# Latch extend-armed on every craft so each one schedules its own climb-out
	# when ITS dive expires (per-craft, since followers may peel off the leader
	# in formation).
	for c: TUnit in _wing_craft(wing.wing_idx, wing.team):
		c.hf_dive_armed = true
	_steer_toward(wing, target.position, delta)
	return true


func _engage_pursuit(wing: TUnit, target: TUnit, delta: float) -> void:
	var dir := 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	_steer_toward(wing, _pursuit_aim_point(wing, target, dir), delta)


# Kite engagement: hold around `kite_range` from the target. If we're closer
# than `break_dist`, break perpendicular at full speed to extend back out
# before re-engaging. Outside `kite_range × 1.1`, close to range. Within the
# kite ring, drift parallel to the target so the fore arc stays on it.
func _engage_kite(wing: TUnit, target: TUnit, profile: Dictionary, delta: float) -> void:
	var kite_r: float   = float(profile.get("kite_range", 600.0))
	var break_r: float  = float(profile.get("break_dist", kite_r * 0.55))
	var to_target: Vector2 = target.position - wing.position
	var d: float = to_target.length()
	if d < 0.5:
		_engage_pursuit(wing, target, delta)
		return
	var dir: float = 1.0 if (absi(wing.wing_idx) % 2 == 0) else -1.0
	if d < break_r:
		# Too close — break perpendicular to extend out, no firing geometry.
		var perp: Vector2 = Vector2(-to_target.y, to_target.x) / d
		var dest: Vector2 = wing.position + perp * dir * 240.0 - (to_target / d) * 220.0
		_steer_toward(wing, dest, delta)
		return
	if d > kite_r * 1.1:
		# Too far — close on the lead aim point at full speed.
		var lead_t: float = clampf(d / 600.0, 0.0, 0.4)
		var aim: Vector2 = target.position + target.velocity * lead_t
		_steer_toward(wing, aim, delta)
		return
	# In the kite ring — orbit slowly so the fore arc stays on the target.
	var perp: Vector2 = Vector2(-to_target.y, to_target.x) / d
	var orbit_pt: Vector2 = target.position - (to_target / d) * kite_r + perp * dir * 40.0
	_steer_toward(wing, orbit_pt, delta)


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


func _apply_hazard_pushback(delta: float) -> void:
	# Asteroid fields repel capitals only; small craft fly through freely.
	if _asteroid_hazards.is_empty():
		return
	# Lazy 1s rebuild of capital-ID list. Robust against mid-mission spawn waves
	# (DEFEND reinforcements, CARRIER_STRIKE jump-ins) without instrumenting every
	# _units[u.id] = u site. Dead/erased ids are filtered at iteration time.
	if _capital_ids_built_until <= _mission_time:
		_capital_ids.clear()
		for u: TUnit in _units.values():
			if u.is_carrier:
				continue
			if not _is_capital(u):
				continue
			_capital_ids.append(u.id)
		_capital_ids_built_until = _mission_time + 1.0
	for id in _capital_ids:
		if not (id in _units):
			continue
		var a: TUnit = _units[id]
		if a.hull <= 0.0 or a.docked:
			continue
		if a.speed <= 0.0:
			continue
		var nudge := Vector2.ZERO
		for h in _asteroid_hazards:
			var hc: Vector2 = h["center"]
			var hr: float   = float(h["radius"]) + ASTEROID_PUSH_MARGIN
			var off := a.position - hc
			var d := off.length()
			if d > 0.01 and d < hr:
				nudge += off.normalized() * (hr - d) * 1.6
		if nudge != Vector2.ZERO:
			var max_push := a.speed * 0.6
			a.velocity += nudge.limit_length(max_push * delta * 4.0)


# ---------------------------------------------------------------------------
# Combat
# ---------------------------------------------------------------------------

func _update_weapons(delta: float) -> void:
	# Per-tick weapon pass: decrement cooldowns, then fire whatever is eligible.
	#
	# Shape matters here — this is the single most expensive phase in the sim
	# (~57% of a contested 168-hull tick before this was restructured). The old
	# version called _find_target_for_weapon per HARDPOINT, and each call walked
	# the spatial-hash buckets from scratch and re-applied the hull / dock / fog
	# / cloak filters to every candidate. A unit with 5 hardpoints therefore paid
	# 5 grid walks and 5x the candidate filtering per tick, for 5 answers drawn
	# from almost the same candidate set.
	#
	# Now the expensive, WEAPON-INDEPENDENT work happens once per attacker:
	# gather the opposing units within its longest effective weapon range,
	# filtered for hull / dock / fog / cloak, with distances precomputed. Each
	# hardpoint then only applies what is genuinely per-weapon — its own range,
	# its arc, and the torpedo capital-only rule — against that small list.
	for attacker: TUnit in _units.values():
		if attacker.hull <= 0.0 or attacker.docked:
			continue
		if attacker.weapons.is_empty():
			continue

		# With no live, undocked opposing unit in the sector the gather below
		# returns nothing (it bails on an empty grid, and the fog list is a
		# subset of the grid's members), so nothing can fire: tick cooldowns
		# only. The grid is not rebuilt inside this pass. Quiet sectors and the
		# hub skip every can_fire / range call this way.
		var opp_empty: bool = (_grid_t1 if attacker.team == 0 else _grid_t0).is_empty()

		# Pass 1 — tick cooldowns and work out whether anything can fire at all,
		# plus the widest effective reach on the unit (siege / broadside stretch
		# individual weapons, so this is computed per tick). Each ready
		# hardpoint's reach is kept in _wrng for pass 3: siege_until and
		# broadside_until are only written in the command / movement phases and
		# _mission_time does not move during this pass, so it cannot change.
		var ws: Array = attacker.weapons
		var nw: int = ws.size()
		if _wrng.size() < nw:
			_wrng.resize(nw)
		var any_ready := false
		var max_rng := 0.0
		for wi: int in nw:
			var w: Dictionary = ws[wi]
			_wrng[wi] = -1.0
			var cd: float = float(w["cd"])
			if cd > 0.0:
				cd = maxf(0.0, cd - delta)
				w["cd"] = cd
				if cd > 0.0:
					continue
			if opp_empty:
				continue
			if not _weapon_can_fire(attacker, w):
				continue
			any_ready = true
			var r: float = _effective_weapon_range(attacker, w)
			_wrng[wi] = r
			max_rng = maxf(max_rng, r)
		if not any_ready:
			continue

		# Pass 2 — one broad-phase gather for the whole unit.
		_gather_weapon_candidates(attacker, max_rng)
		if _wcand_n == 0:
			continue

		# Pass 3 — per-hardpoint narrow phase over the gathered set. can_fire
		# stays LIVE: an earlier hardpoint's shot this pass can drain the shared
		# ammo / missile / torpedo counter.
		for wi: int in nw:
			var w: Dictionary = ws[wi]
			if float(w["cd"]) > 0.0:
				continue
			if not _weapon_can_fire(attacker, w):
				continue
			var r: float = _wrng[wi]
			if r < 0.0:
				r = _effective_weapon_range(attacker, w)
			var tgt := _pick_target_from_candidates(attacker, w, r)
			if tgt == null:
				continue
			_fire_weapon(attacker, w, tgt)


# A weapon's reach this tick, including the two posture multipliers that stretch
# it. Shared by the broad-phase sizing and the narrow-phase range test so the
# two can never disagree about how far a hardpoint actually reaches.
func _effective_weapon_range(attacker: TUnit, w: Dictionary) -> float:
	var rng: float = float(w["range"])
	if attacker.siege_until > _mission_time:
		rng *= CAP_SIEGE_RANGE_MUL
	if _broadside_buff_active(attacker, w):
		rng *= BROADSIDE_RANGE_MUL
	return rng


# ── Weapon broad-phase scratch buffers ──────────────────────────────────────
# Reused across every attacker every tick instead of allocating a fresh Array
# per unit (168 units x 30 ticks/s = 5k allocations/s otherwise). _wcand_n is
# the live length; entries past it are stale and must not be read.
var _wcand: Array[TUnit] = []
var _wcand_d2: PackedFloat32Array = PackedFloat32Array()
var _wcand_n: int = 0
# Pass-1 effective range per hardpoint index of the current attacker (-1 = not
# computed). Float64 so the reused value is the exact one pass 1 computed.
var _wrng: PackedFloat64Array = PackedFloat64Array()
# Shared default for read-only bucket lookups (grid.get(key, _NO_UNITS)): a
# miss no longer allocates a fresh Array. Never append to it.
var _NO_UNITS: Array = []


# Fill the scratch buffers with every opposing unit within `max_rng` of
# `attacker` that passes the weapon-independent filters. Distances are kept so
# the narrow phase doesn't recompute them per hardpoint.
func _gather_weapon_candidates(attacker: TUnit, max_rng: float) -> void:
	_wcand_n = 0
	if max_rng <= 0.0:
		return
	var att_team: int = attacker.team
	var grid: Dictionary = _grid_t1 if att_team == 0 else _grid_t0
	if grid.is_empty():
		return
	# Human-commanded units fight through fog of war; AI units (enemies and NPC
	# allies) see everything. Gated on CONTROL, not side: in PvP a human fleet
	# sits on team 1 and must still be fog-limited, or that player shoots
	# through the dark. The set consulted is the ATTACKER's side's.
	var fog_filter: bool = not attacker.ai_controlled and not attacker.is_npc_capital
	var ap := attacker.position
	var max_r2 := max_rng * max_rng

	if fog_filter:
		# A fog-limited attacker can only ever shoot what its SIDE can see, and
		# _update_visibility already built exactly that list — hull/dock
		# filtered, ids resolved. Walking it is strictly less work than walking
		# the spatial hash and then re-testing fog membership per candidate
		# (one Dictionary lookup per candidate, ~14k a tick at match scale).
		for cand: TUnit in _vis_units_for(att_team):
			# Cloak is rechecked rather than inherited: a Stealth Fighter can
			# pop cloak during the AI pass, after visibility was computed.
			if cand.cloak_until > _mission_time \
					and cand.cloak_decloak_until <= _mission_time:
				continue
			var d2v: float = ap.distance_squared_to(cand.position)
			if d2v > max_r2:
				continue
			_push_weapon_candidate(cand, d2v)
		return

	# AI attackers (enemies, NPC allies) see through fog, so there is no
	# prebuilt list to reuse — fall back to the spatial hash, which bounds the
	# scan by weapon reach instead of by what anyone can see.
	var radius_buckets: int = int(ceil(max_rng / float(_GRID_BUCKET))) + 1
	var cx: int = floori(ap.x / float(_GRID_BUCKET))
	var cy: int = floori(ap.y / float(_GRID_BUCKET))
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), _NO_UNITS)
			for cand: TUnit in bucket:
				# hull/dock pre-filtered by _rebuild_unit_grid; recheck guards
				# against same-tick deaths/docks between rebuild and query.
				if cand.hull <= 0.0 or cand.docked:
					continue
				if cand.cloak_until > _mission_time \
						and cand.cloak_decloak_until <= _mission_time:
					continue
				var d2: float = ap.distance_squared_to(cand.position)
				if d2 > max_r2:
					continue
				_push_weapon_candidate(cand, d2)


# Append to the scratch buffers, growing them only on first use.
func _push_weapon_candidate(cand: TUnit, d2: float) -> void:
	if _wcand_n < _wcand.size():
		_wcand[_wcand_n] = cand
		_wcand_d2[_wcand_n] = d2
	else:
		_wcand.append(cand)
		_wcand_d2.append(d2)
	_wcand_n += 1


# Narrow phase: nearest candidate inside THIS hardpoint's range and arc.
# Tie-breaking (strictly-nearest wins) matches the pre-restructure behaviour,
# and candidates are visited in gather order, so the pick is unchanged — which
# matters: this runs inside the lockstep sim.
func _pick_target_from_candidates(attacker: TUnit, w: Dictionary, rng: float) -> TUnit:
	var rng2 := rng * rng
	var arc_c: float = float(w["arc_center"])
	var arc_h: float = float(w["arc_half"])
	var ap := attacker.position
	var af := attacker.facing
	# Torpedoes are anti-capital ordnance — never spend one on a small-craft
	# target (frigate or larger only).
	var capital_only: bool = w.get("kind", "") == "torpedo"
	var best: TUnit = null
	var best_d2: float = rng2
	for i in _wcand_n:
		var d2: float = _wcand_d2[i]
		if d2 > rng2 or d2 >= best_d2:
			continue
		var cand: TUnit = _wcand[i]
		# The gather ran before ANY of this unit's hardpoints fired, and cannons
		# resolve instantly — so an earlier hardpoint may already have killed
		# this candidate. The old per-hardpoint search re-walked the grid and
		# picked that up for free; the shared candidate list has to recheck.
		if cand.hull <= 0.0 or cand.docked:
			continue
		if capital_only and not _is_capital_target(cand):
			continue
		if not _in_arc(af, ap, cand.position, arc_c, arc_h):
			continue
		best_d2 = d2
		best = cand
	return best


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
	var ord_kind: String = String(w.get("ordnance", "none"))
	if unit.traits != null:   # HOOK shot_ordnance
		ord_kind = unit.traits.shot_ordnance(self, unit, w, ord_kind)
	match ord_kind:
		"ammo":     return unit.ammo > 0
		"missile":  return unit.missiles > 0
		"torpedo":  return unit.torpedoes > 0
		"none":     return true
	return false


func _find_target_for_weapon(attacker: TUnit, w: Dictionary) -> TUnit:
	var rng: float   = float(w["range"])
	# Cruiser Siege Mode extends every weapon's effective reach.
	if attacker.siege_until > _mission_time:
		rng *= CAP_SIEGE_RANGE_MUL
	# Player Carrier Auto-Broadside — beam cannons reach further while the
	# posture is active and a beam threat is locked.
	if _broadside_buff_active(attacker, w):
		rng *= BROADSIDE_RANGE_MUL
	var rng2: float  = rng * rng
	var arc_c: float = float(w["arc_center"])
	var arc_h: float = float(w["arc_half"])
	var ap := attacker.position
	var af := attacker.facing
	var att_team := attacker.team
	var att_npc  := attacker.is_npc_capital
	# Human-commanded units fight through fog of war; AI units (enemies and NPC
	# allies) see everything. Gated on CONTROL, not side: in PvP a human fleet
	# sits on team 1 and must still be fog-limited, or that player shoots
	# through the dark (Agent #5).
	var fog_filter := not attacker.ai_controlled and not att_npc
	# ...and it must consult the ATTACKER's side's visibility set, not team 0's.
	var fog_set: Dictionary = _vis_set_for(att_team)
	# Torpedoes are anti-capital ordnance — never spend one on a small-craft
	# target (frigate or larger only).
	var capital_only: bool = String(w.get("kind", "")) == "torpedo"
	# Query the opposite-team bucket grid (rebuilt per-frame in _update_visibility,
	# pre-filtered to live + undocked). Replaces the prior _units.values() walk;
	# at 90+ units × 6 weapons/unit this was the dominant per-frame cost.
	var target_team: int = 1 if att_team == 0 else 0
	var grid: Dictionary = _grid_t1 if target_team == 1 else _grid_t0
	if grid.is_empty():
		return null
	var radius_buckets: int = int(ceil(rng / float(_GRID_BUCKET))) + 1
	var cx: int = floori(ap.x / float(_GRID_BUCKET))
	var cy: int = floori(ap.y / float(_GRID_BUCKET))
	var best: TUnit = null
	var best_d2: float = rng2
	for dy in range(-radius_buckets, radius_buckets + 1):
		for dx in range(-radius_buckets, radius_buckets + 1):
			var bucket: Array = grid.get(Vector2i(cx + dx, cy + dy), [])
			for cand: TUnit in bucket:
				# hull/dock pre-filtered by _rebuild_unit_grid; recheck guards
				# against same-frame deaths/docks between rebuild and query.
				if cand.hull <= 0.0 or cand.docked:
					continue
				# Friendly attackers (carrier + wings) are restricted to fog-
				# visible enemies; NPC capitals and enemies always "see" all
				# opponents.
				if fog_filter and not fog_set.has(cand.id):
					continue
				# Cloaked targets (player Stealth Fighter, enemy Phantom-Veil
				# frigate) drop off opposing target acquisition entirely.
				# Firing decloaks for CLOAK_DECLOAK_DURATION; during that
				# window the unit is targetable again.
				if cand.cloak_until > _mission_time \
						and cand.cloak_decloak_until <= _mission_time:
					continue
				if capital_only and not _is_capital_target(cand):
					continue
				var d2: float = ap.distance_squared_to(cand.position)
				if d2 > rng2:
					continue
				if d2 >= best_d2:
					continue
				if not _in_arc(af, ap, cand.position, arc_c, arc_h):
					continue
				best_d2 = d2
				best = cand
	return best


func _fire_weapon(attacker: TUnit, w: Dictionary, target: TUnit) -> void:
	# Frigate Point-Defense Surge: shorter cooldown for the duration of the
	# active window — applied at fire time so subsequent shots cycle faster.
	var cd_next: float = float(w["cd_max"])
	if attacker.surge_until > _mission_time:
		cd_next *= CAP_SURGE_CD_MUL
	if attacker.siege_until > _mission_time:
		cd_next *= CAP_SIEGE_CD_MUL
	# Player Carrier Auto-Broadside — beam cannons reload faster.
	if _broadside_buff_active(attacker, w):
		cd_next *= BROADSIDE_CD_MUL
	w["cd"] = cd_next
	# Cloak decloak-on-fire — firing any weapon while cloaked stamps a brief
	# decloak window. After CLOAK_DECLOAK_DURATION the unit re-cloaks (provided
	# cloak_until hasn't already expired). Only stamp if the unit was actually
	# cloaked at the moment of fire — don't expose a unit that wasn't hidden.
	# Applies to player Stealth Fighter (unit_type == "RECON") and to enemy
	# frigates with Phantom Veil active (unit_type == "frigate", team == 1).
	if attacker.cloak_until > _mission_time \
			and (attacker.unit_type == "RECON" \
				or (attacker.unit_type == "frigate" and attacker.team == 1)):
		attacker.cloak_decloak_until = _mission_time + CLOAK_DECLOAK_DURATION
	# Drain ordnance counter (cannons declare "none" when uncapped, e.g. capitals)
	var ord_kind: String = String(w.get("ordnance", "none"))
	if attacker.traits != null:   # HOOK shot_ordnance
		ord_kind = attacker.traits.shot_ordnance(self, attacker, w, ord_kind)
	match ord_kind:
		"ammo":    attacker.ammo = maxi(0, attacker.ammo - 1)
		"missile": attacker.missiles = maxi(0, attacker.missiles - 1)
		"torpedo": attacker.torpedoes = maxi(0, attacker.torpedoes - 1)
	# WINCHESTER trigger (player wings only — enemy wings handle dry/RTB in
	# _move_enemy_wing using ai_state, not WingOrder). Aggregated at the wing
	# level: only fires when every live craft of the wing is dry, then RECALL
	# is routed through the leader so followers fall back into formation.
	if attacker.is_wing and not attacker.ai_controlled \
			and _wing_all_dry(attacker.wing_idx, attacker.team):
		var lead: TUnit = _wing_leader(attacker.wing_idx, attacker.team)
		if lead != null and lead.order != WingOrder.RECALL:
			_assign_order(lead, WingOrder.RECALL)
			_notif("%s — WINCHESTER, RTB" % _hull_label(attacker), 3.0)
	# Branch on weapon kind
	var shot: String = String(w["kind"])
	if attacker.traits != null:   # HOOK shot_kind ("" = the faction resolved it)
		shot = attacker.traits.shot_kind(self, attacker, w, target, shot)
	match shot:
		"cannon":
			_apply_cannon_damage(attacker, w, target)
		"missile":
			_spawn_projectile(attacker, w, target, "missile", Weapons.MISSILE_SPEED, Weapons.MISSILE_TTL)
		"torpedo":
			_spawn_projectile(attacker, w, target, "torpedo", Weapons.TORPEDO_SPEED, Weapons.TORPEDO_TTL)


func _is_capital_target(target: TUnit) -> bool:
	return target.is_carrier or target.is_station or target.is_npc_capital \
		or target.unit_type == "carrier" \
		or target.unit_type == "support_carrier" \
		or target.unit_type == "cruiser" \
		or target.unit_type == "destroyer" \
		or target.unit_type == "frigate" \
		or target.unit_type == "CRUISER" \
		or target.unit_type == "DESTROYER" \
		or target.unit_type == "FRIGATE"


# Returns the damage-bias multiplier appropriate to the target's class.
func _bias_for_target(w: Dictionary, target: TUnit) -> float:
	if _is_capital_target(target):
		return float(w.get("bias_capital", 1.0))
	# Wing-class (small craft) target
	if target.is_wing:
		return float(w.get("bias_fighter", 1.0))
	return 1.0


func _skill_mult(attacker: TUnit) -> float:
	var wd: WingData = _wing_data_for(attacker)
	if wd != null and wd.pilot and wd.pilot.is_available():
		return wd.pilot.skill_level / 3.0
	return 1.0


# Roll damage given attacker stats, weapon multipliers, and a defender.
# Defense is *not* a damage subtractor — it gates hit chance only (cannons miss
# more, missiles/torpedoes "dodge" at impact). Once a hit is registered, the
# damage rolled here lands in full.
func _roll_damage(attacker: TUnit, w: Dictionary, defender: TUnit, roll_key: int) -> float:
	var dmul: float = float(w.get("damage_mul", 1.0))
	# Cruiser Siege Mode boosts every damage roll while anchored.
	if attacker.siege_until > _mission_time:
		dmul *= CAP_SIEGE_DAMAGE_MUL
	# Player Carrier Auto-Broadside — beam cannons hit harder while anchored.
	if _broadside_buff_active(attacker, w):
		dmul *= BROADSIDE_DAMAGE_MUL
	var bias: float = _bias_for_target(w, defender)
	# Deterministic roll (multiplayer Phase 1, Agent #3) — replaces global randf().
	# roll_key is built by the caller from already-synchronized state (tick + ids)
	# so every lockstep peer rolls the same value; preserves the variable-damage feel.
	var roll: float = SimRand.randf_key(roll_key)
	var att_roll: float = roll * attacker.attack_power * _skill_mult(attacker) * dmul * bias
	if attacker.traits != null:   # HOOK outgoing_damage
		return attacker.traits.outgoing_damage(self, attacker, w, defender,
			att_roll * DAMAGE_SCALE)
	return att_roll * DAMAGE_SCALE


func _apply_cannon_damage(attacker: TUnit, w: Dictionary, defender: TUnit) -> void:
	var muzzle := _hardpoint_world(attacker, w)
	# Per-variant FX overlay — heavier mounts and role tints. Stock / unmapped
	# variants fall through to side-coloured 1.0 px tracers. The tracer stores
	# the shooter's team and variant; its colour is picked at draw time
	# (_tracer_color), never here in the sim.
	var variant_id: String = String(w.get("variant_id", ""))
	var fx: Dictionary = _variant_fx(variant_id)
	var slot_class: String = String(w.get("slot_class", ""))
	var base_w: float = float(_CANNON_BASE_WIDTH.get(slot_class, 1.0))
	var width: float = base_w * float(fx.get("width_mul", 1.0))
	# Per-shot accuracy roll. Cannons only — missiles/torpedoes do their own
	# proximity + evasion roll in _advance_projectiles. The defender's defense
	# stat (= evasion) subtracts from base hit chance scaled by EVASION_SCALE,
	# so small / agile targets are harder to hit and capitals are easy. VETERAN
	# pilot perk lifts the base. Floor + ceiling preserve residual randomness.
	var evasion: float = defender.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(self, attacker, w, defender, evasion)
	var hit_chance: float = clampf(
		CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * EVASION_SCALE,
		CANNON_HIT_MIN, CANNON_HIT_MAX
	)
	# Deterministic per-shot rolls (multiplayer Phase 1, Agent #3). Key on already-
	# synchronized state: sim tick, attacker id, hardpoint index, defender id. The
	# hardpoint index disambiguates simultaneous shots from one attacker the same
	# tick; per-purpose salts keep hit / miss-jitter / crit on independent streams.
	# _hp_index matches the dict by IDENTITY. (Array.find compares Dictionaries
	# by content, so two identical twin mounts used to share one index and roll
	# identical hits and damage.)
	var hp_index: int = _hp_index(attacker, w)
	var base_key: int = SimRand.mix([_sim_tick, attacker.id, hp_index, defender.id])
	if not SimRand.chance(SimRand.mix([base_key, _SALT_CANNON_HIT]), hit_chance):
		# Miss — tracer flies past the target along the muzzle→target vector,
		# overshooting by CANNON_MISS_OVERSHOOT with a small lateral jitter so
		# the near-miss reads visually. No damage, no flash, no hit sound.
		var dir: Vector2 = defender.position - muzzle
		var dist: float = dir.length()
		var fwd: Vector2 = (dir / dist) if dist > 0.001 else Vector2.RIGHT
		var perp: Vector2 = Vector2(-fwd.y, fwd.x)
		var lateral: float = SimRand.randf_range_key(
			SimRand.mix([base_key, _SALT_CANNON_MISS]),
			-CANNON_MISS_LATERAL, CANNON_MISS_LATERAL)
		var miss_to: Vector2 = muzzle + fwd * (dist * CANNON_MISS_OVERSHOOT) + perp * lateral
		_tracers.append({
			"from": muzzle, "to": miss_to,
			"ttl": Weapons.TRACER_LIFE, "life": Weapons.TRACER_LIFE,
			"team": attacker.team, "variant_id": variant_id, "width": width,
			"faction": attacker.faction,   # render look only
			# Render only (muzzle flash on the painted gun); never read by the sim.
			"src": attacker.id, "hp": _hp_local(attacker, muzzle),
		})
		return
	# Hit — roll damage, draw tracer to target, apply.
	var dmg := _roll_damage(attacker, w, defender, SimRand.mix([base_key, _SALT_CANNON_DMG]))
	# ACE_PILOT perk — flat crit chance on cannon hits.
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, _SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	_tracers.append({
		"from": muzzle, "to": defender.position,
		"ttl": Weapons.TRACER_LIFE, "life": Weapons.TRACER_LIFE,
		"team": attacker.team, "variant_id": variant_id, "width": width,
		"faction": attacker.faction,   # render look only
		# Render only (muzzle flash on the painted gun); never read by the sim.
		"src": attacker.id, "hp": _hp_local(attacker, muzzle),
	})
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg)


# `kind` is the weapon kind that landed the hit ("cannon" / "missile" /
# "torpedo") — read only by the incoming_damage faction hook.
func _apply_damage(attacker: TUnit, defender: TUnit, dmg: float,
		kind: String = "cannon") -> void:
	# HUNTER perk — +30% damage when the target is a capital ship.
	if attacker.perk_hunter and _is_capital_target(defender):
		dmg *= 1.30
	# VETERAN_CREW (capital captain perk) — first hit each mission deals 0.
	if defender.perk_veteran_crew and not defender.perk_veteran_crew_used:
		defender.perk_veteran_crew_used = true
		dmg = 0.0
	# Per-defender incoming damage scalar (e.g. fortified DEFEND station).
	dmg *= defender.hull_damage_mul
	# RELIEVE pre-arrival shield (Mechanism A): allied NPC capitals take reduced
	# damage until the carrier reaches the relief, so the wounded line (esp. the
	# 25%-hull critical ally) survives the short approach instead of evaporating
	# on the first frame. Lifts the instant relief is reached.
	if defender.is_npc_capital and not _relieve_relief_reached \
			and _mission and _mission.mission_type == MissionData.MissionType.RELIEVE:
		dmg *= RELIEVE_PRE_ARRIVAL_DR
	if defender.traits != null:   # HOOK incoming_damage
		dmg = defender.traits.incoming_damage(self, attacker, defender, dmg, kind)
	defender.hull -= dmg
	# Any hit counts as being under fire, also one a shield or VETERAN_CREW
	# absorbed in full: CARRIER_JUMP_FIRE_GRACE must not let a shielded carrier
	# jump out while it is being shot.
	defender.last_damaged_mission_time = _mission_time
	_flashes.append({"pos": defender.position, "ttl": 0.28})
	if defender.is_carrier and defender.team == 0:
		_carrier_hit_flash = maxf(_carrier_hit_flash, 0.45)
		SoundManager.combat_hit()
	# Enemy Frigate Phantom Veil — passive hull trigger. When a live enemy
	# frigate's hull first crosses below PHANTOM_VEIL_THRESHOLD, cloak it for
	# a survival reflex / re-engage window. Once per life — phantom_veil_used
	# latches forever after.
	if defender.team == 1 and defender.unit_type == "frigate" \
			and not defender.phantom_veil_used \
			and defender.hull > 0.0 and defender.hull < PHANTOM_VEIL_THRESHOLD:
		_trigger_phantom_veil(defender)
	# STRIKE primary escape threshold — when the primary's hull first crosses
	# below STRIKE_ESCAPE_HULL, it breaks contact and sprints for the far edge.
	# Latched on strike_runner so it only triggers once per mission; the
	# WITHDRAWING posture sets strike_runner at spawn so this is a no-op for
	# that case (the WITHDRAW fail boundary in _check_mission handles a clean
	# escape from full hull). REPAIRING resets speed to its class default since
	# the posture had pinned it to 0.
	if defender.team == 1 and defender.is_primary_target \
			and not defender.strike_runner \
			and _mission and _mission.mission_type == MissionData.MissionType.STRIKE \
			and defender.hull > 0.0 and defender.hull < STRIKE_ESCAPE_HULL:
		_trigger_strike_escape(defender)
	if defender.hull <= 0.0:
		defender.hull = 0.0
		attacker.kills += 1
		_spawn_explosion(defender)
		if attacker.traits != null:   # HOOK on_kill
			attacker.traits.on_kill(self, attacker, defender)
		if defender.traits != null:   # HOOK on_death
			defender.traits.on_death(self, defender, attacker)
		# INTERCEPT: count probes killed forward (deep half of the map) — gates
		# the tier-3 reinforcement bonus toward forward-deploying, not camping.
		if defender.team == 1 and _mission \
				and _mission.mission_type == MissionData.MissionType.INTERCEPT \
				and defender.position.x > WORLD_W * 0.5:
			_intercept_forward_kills += 1
		if defender.team == 1 and _ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			var k: String = _ENEMY_TYPE_TO_CLASS[defender.unit_type]
			_enemy_killed_by_class[k] = int(_enemy_killed_by_class[k]) + 1
			# Stream the same one-class delta to the current sector (Part 4).
			_pending_war_kills[k] = int(_pending_war_kills.get(k, 0)) + 1
		elif defender.is_npc_capital and _ENEMY_TYPE_TO_CLASS.has(defender.unit_type):
			# Same lowercase keys (frigate / destroyer / cruiser / carrier)
			# regardless of team — sector friendly_fleet uses the same schema.
			var k: String = _ENEMY_TYPE_TO_CLASS[defender.unit_type]
			_friendly_killed_by_class[k] = int(_friendly_killed_by_class[k]) + 1
			# Stream the same one-class delta to the current sector (Part 4).
			_pending_war_losses[k] = int(_pending_war_losses.get(k, 0)) + 1
		# Carrier-class enemy down: any wings still in its hangar burn with it.
		if defender.team == 1 and ENEMY_HANGAR_COMPOSITION.has(defender.unit_type):
			for child: TUnit in _units.values():
				if child.team == 1 and child.is_wing \
						and child.parent_id == defender.id and child.docked \
						and child.hull > 0.0:
					child.hull = 0.0
					_spawn_explosion(child)
					if child.traits != null:   # HOOK on_death
						child.traits.on_death(self, child, attacker)
		print("[Tactical] %s destroyed (team %d, primary=%s)" % [
			defender.unit_type, defender.team,
			str(defender.is_primary_target)
		])


# Enemy Frigate Phantom Veil — passive once-per-life cloak triggered when the
# frigate's hull crosses PHANTOM_VEIL_THRESHOLD downward. Reuses cloak_until /
# speed_mul so the existing visibility / target-acquisition / homing-lock-drop
# / drawing hooks all light up automatically — see _update_visibility,
# _pick_enemy_wing_target, _find_target_for_weapon, _advance_projectiles, and
# _draw_unit. Speed boost expiry is folded into the existing dive-expiry guard
# at the top of _process (any unit whose speed_mul > 1.0 with a cloak_until in
# the past has its speed_mul cleared).
func _trigger_phantom_veil(u: TUnit) -> void:
	u.phantom_veil_used   = true
	u.cloak_until         = _mission_time + PHANTOM_VEIL_DURATION
	u.cloak_decloak_until = 0.0
	u.speed_mul           = PHANTOM_VEIL_SPEED_MUL
	# Re-use dive_until as the speed_mul reset deadline. The top-of-_process
	# guard clears speed_mul whenever _mission_time catches up to dive_until,
	# so this cleanly expires the boost when the cloak does.
	u.dive_until          = u.cloak_until
	_notif("PHANTOM VEIL — FRIGATE CLOAKED", 2.0)
	SoundManager.wave_alarm()


# STRIKE primary breakaway — triggered by _apply_damage when the primary's
# hull first crosses below STRIKE_ESCAPE_HULL. Latches strike_runner so the
# AI override in _move_enemy steers the primary at strike_jump_out instead of
# engaging. Restores a non-zero base speed (the REPAIRING posture had pinned
# it to 0) by re-reading ENEMY_STATS, then stamps the WITHDRAW speed buff.
func _trigger_strike_escape(u: TUnit) -> void:
	u.strike_runner = true
	u.strike_crippled = true
	# Re-seed speed from ENEMY_STATS so a previously-anchored REPAIRING primary
	# can move again. Posture-set fields like strike_jump_out are already
	# initialised at spawn.
	var stats: Array = _npc_stats(u.unit_type, u.faction, "cruiser")
	u.speed = float(stats[0])
	u.speed_mul = STRIKE_WITHDRAW_SPEED_MUL
	# Ensure the runner exit point sits dead ahead on the far edge regardless
	# of how far the primary has drifted from spawn. y-clamp keeps it inside
	# the world so steering is sane.
	u.strike_jump_out = Vector2(WORLD_W - STRIKE_JUMP_OUT_X,
		clampf(u.position.y, 285.0, WORLD_H - 285.0))
	_notif("PRIMARY BREAKING CONTACT — INTERCEPT", 2.5)
	SoundManager.wave_alarm()


# Returns the new projectile so a caller can tag it (see _spawn_bolt).
func _spawn_projectile(attacker: TUnit, w: Dictionary, target: TUnit,
		kind: String, speed: float, ttl: float) -> Dictionary:
	var muzzle := _hardpoint_world(attacker, w)
	# Lead aim — solve intercept time so torpedoes (and missiles' initial vector)
	# point at where the target will be, not where it is now. In-flight homing
	# corrects from there.
	var lead_pt := _lead_intercept(muzzle, speed, target.position, target.velocity)
	var aim := lead_pt - muzzle
	if aim.length_squared() < 0.001:
		aim = Vector2(cos(attacker.facing), sin(attacker.facing))
	var vel: Vector2 = aim.normalized() * speed
	# Per-projectile homing turn rate. Missiles use MISSILE_TURN (with DEAD_EYE
	# bake-in); torpedoes use TORPEDO_TURN scaled by the variant's torpedo_turn_mul.
	var turn_rate: float = 0.0
	if kind == "missile":
		turn_rate = Weapons.MISSILE_TURN
		if attacker.perk_dead_eye:
			turn_rate *= 1.5
	elif kind == "torpedo":
		turn_rate = Weapons.TORPEDO_TURN * float(w.get("torpedo_turn_mul", 1.0))
	# Deterministic per-projectile id — keys the impact damage / evasion rolls so
	# they stay reproducible across lockstep peers (see _SALT_PROJ_* / _proj_next_id).
	var pid: int = _proj_next_id
	_proj_next_id += 1
	var proj: Dictionary = {
		"kind": kind,
		"pid": pid,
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
		"homing_turn": turn_rate,
		"variant_id": String(w.get("variant_id", "")),
		# Render look only (which sprite / muzzle flash) — the sim never reads
		# it and compute_state_hash does not fold it.
		"faction": attacker.faction,
		"hp": _hp_local(attacker, muzzle),
	}
	_projectiles.append(proj)
	return proj


# A bolt lives this many times its flight time to the aim point, so a shot the
# target stepped out of visibly flies past before it fades.
const BOLT_OVERFLY: float = 1.25

# Index of hardpoint `w` in attacker.weapons, matched by reference (is_same),
# or -1 when `w` is not one of the unit's own hardpoint dicts. Every caller
# passes the dict it got by iterating attacker.weapons, and hardpoints are
# mutated in place, never re-inserted, so the index is stable for the unit's
# lifetime. Not Array.find: that compares Dictionaries by CONTENT and returns
# the first content-equal twin.
func _hp_index(attacker: TUnit, w: Dictionary) -> int:
	var ws: Array = attacker.weapons
	for i: int in ws.size():
		if is_same(ws[i], w):
			return i
	return -1


# Fire `w` as a bolt: an unguided travelling shot (projectile kind "bolt") that
# a faction's shot_kind hook can use in place of the instant cannon hit. Aimed
# at where the target will be if it holds its course. Damage and hit chance
# are rolled here, at the muzzle, exactly as a cannon shot computes them; the
# hit itself is decided when the bolt arrives (_bolt_step). A bolt is not a
# missile or a torpedo: point defence, interceptors, homing and the inbound-
# ordnance scans never see it.
func _spawn_bolt(attacker: TUnit, w: Dictionary, target: TUnit, speed: float) -> Dictionary:
	var hp_index: int = _hp_index(attacker, w)
	var base_key: int = SimRand.mix([_sim_tick, attacker.id, hp_index, target.id])
	var dmg: float = _roll_damage(attacker, w, target,
		SimRand.mix([base_key, _SALT_CANNON_DMG]))
	if attacker.perk_ace_pilot and dmg > 0.001 \
			and SimRand.chance(SimRand.mix([base_key, _SALT_ACE_CRIT]), Weapons.ACE_CRIT_CHANCE):
		dmg *= Weapons.ACE_CRIT_BONUS
	var evasion: float = target.defense
	if attacker.traits != null:   # HOOK target_evasion
		evasion = attacker.traits.target_evasion(self, attacker, w, target, evasion)
	var muzzle := _hardpoint_world(attacker, w)
	var lead := _lead_intercept(muzzle, speed, target.position, target.velocity)
	var ttl: float = muzzle.distance_to(lead) / speed * BOLT_OVERFLY + SIM_DT * 2.0
	var p: Dictionary = _spawn_projectile(attacker, w, target, "bolt", speed, ttl)
	p["dmg"] = dmg
	p["hit_chance"] = clampf(
		CANNON_HIT_BASE + attacker.cannon_hit_bonus - evasion * EVASION_SCALE,
		CANNON_HIT_MIN, CANNON_HIT_MAX)
	return p


# One sim step of a bolt that flew from `from` to `to`. Returns true when the
# bolt is spent: its path crossed its target, and it either hit or the target
# jinked it (the cannon hit roll, made on arrival). A bolt whose target is no
# longer where it was aimed flies on until its ttl runs out; it never hits
# anything but its target.
func _bolt_step(p: Dictionary, from: Vector2, to: Vector2) -> bool:
	var tid: int = int(p["target_id"])
	if not (tid in _units):
		return false
	var tgt: TUnit = _units[tid]
	if tgt.hull <= 0.0 or tgt.docked:
		return false
	var hit_r: float = _torpedo_hit_radius(tgt)
	var near: Vector2 = Geometry2D.get_closest_point_to_segment(tgt.position, from, to)
	if near.distance_squared_to(tgt.position) > hit_r * hit_r:
		return false
	var hit_key: int = SimRand.mix([_sim_tick, int(p["pid"]), tgt.id, _SALT_PROJ_EVADE])
	if not SimRand.chance(hit_key, float(p["hit_chance"])):
		return true
	var dmg: float = float(p["dmg"])
	if dmg > 0.001:
		var attacker: TUnit = _units.get(int(p["attacker_id"]))
		if attacker == null:
			# The shooter died while the bolt was in flight: a stand-in takes
			# the kill credit. The damage was rolled at the muzzle.
			attacker = TUnit.new()
			attacker.team = int(p["team"])
		_apply_damage(attacker, tgt, dmg)
	return true


# Closed-form intercept: where to aim a constant-speed projectile so it reaches
# a target moving at constant velocity. Returns the predicted impact point, or
# the target's current position if no real positive intercept exists (e.g. the
# target is faster than the projectile and running away).
func _lead_intercept(start: Vector2, proj_speed: float,
		t_pos: Vector2, t_vel: Vector2) -> Vector2:
	var to_t := t_pos - start
	var a := t_vel.length_squared() - proj_speed * proj_speed
	var b := 2.0 * to_t.dot(t_vel)
	var c := to_t.length_squared()
	var t_intercept := -1.0
	if absf(a) < 0.0001:
		if absf(b) > 0.0001:
			t_intercept = -c / b
	else:
		var disc := b * b - 4.0 * a * c
		if disc >= 0.0:
			var sq := sqrt(disc)
			var t1 := (-b - sq) / (2.0 * a)
			var t2 := (-b + sq) / (2.0 * a)
			if t1 > 0.0 and (t2 <= 0.0 or t1 < t2):
				t_intercept = t1
			elif t2 > 0.0:
				t_intercept = t2
	if t_intercept <= 0.0:
		return t_pos
	return t_pos + t_vel * t_intercept


func _advance_projectiles(delta: float) -> void:
	if _projectiles.is_empty():
		return
	# Player Carrier PD curtain — every active bubble rolls a per-tick
	# intercept against any enemy missile/torpedo inside its radius. Resolved
	# before homing/impact so an intercepted projectile costs no more cycles.
	# Every carrier with a live bubble protects its own hull (Agent #5) — in
	# multiplayer each player has their own one-per-match charge. Single-player
	# collapses to the one carrier, unchanged.
	var pd_carriers: Array = []
	for pdc: TUnit in _units.values():
		if pdc.is_carrier and pdc.hull > 0.0 and pdc.pd_bubble_until > _mission_time:
			pd_carriers.append(pdc)
	# Reverse-iterate so `remove_at(i)` doesn't disturb the indices of
	# unprocessed projectiles. Avoids the per-frame `var alive = []` + N
	# appends + reassignment that the previous pass paid every frame
	# (hundreds of in-flight rounds → measurable allocation churn).
	var i: int = _projectiles.size() - 1
	while i >= 0:
		var p: Dictionary = _projectiles[i]
		p["ttl"] = float(p["ttl"]) - delta
		if p["ttl"] <= 0.0:
			_projectiles.remove_at(i)
			i -= 1
			continue
		# PD intercept roll. A bubble only engages ordnance fired by the OTHER
		# side (Agent #5 — in PvP "enemy" is relative to the carrier being
		# protected, not a hard-coded team 1). Carriers are walked in id order so
		# overlapping bubbles resolve identically on every client.
		var pd_killed := false
		if not pd_carriers.is_empty():
			var pkind := String(p.get("kind", ""))
			if pkind == "missile" or pkind == "torpedo":
				var ppos: Vector2 = p["pos"]
				var pteam_p: int = int(p.get("team", 0))
				for pdc: TUnit in pd_carriers:
					if pdc.team == pteam_p:
						continue
					if ppos.distance_squared_to(pdc.position) \
							> PD_BUBBLE_RADIUS * PD_BUBBLE_RADIUS:
						continue
					# Deterministic per-tick intercept roll (Agent #3). Key on the
					# sim tick + projectile id so the compounding per-tick rolls stay
					# reproducible across lockstep peers.
					var pd_key: int = SimRand.mix([
						_sim_tick, int(p.get("pid", 0)), pdc.id, _SALT_PD_INTERCEPT])
					var pd_pct: float = PD_BUBBLE_INTERCEPT_PCT
					if pdc.traits != null:   # HOOK pd_intercept_chance
						pd_pct = pdc.traits.pd_intercept_chance(self, pdc, p, pd_pct)
					if SimRand.chance(pd_key, pd_pct):
						pd_killed = true
						break
		if pd_killed:
			_projectiles.remove_at(i)
			i -= 1
			continue
		var pos: Vector2 = p["pos"]
		var vel: Vector2 = p["vel"]
		var speed: float = float(p["speed"])
		# Missiles and torpedoes both home toward a live target (torpedoes
		# turn slowly — TORPEDO_TURN × variant mul). Cloaked Stealth Fighters
		# break the lock; the projectile flies straight from then on.
		var p_kind := String(p["kind"])
		var turn_rate: float = float(p.get("homing_turn", 0.0))
		if turn_rate > 0.0 and (p_kind == "missile" or p_kind == "torpedo"):
			var tid: int = int(p["target_id"])
			if tid in _units:
				var t: TUnit = _units[tid]
				if t.hull > 0.0 and not t.docked and not _missile_lock_broken(t):
					# Lead-correcting homing — chase the predicted impact point,
					# not the current position, so the curve stays tight and
					# wide shots converge instead of trailing.
					var aim_pt := _lead_intercept(pos, speed, t.position, t.velocity)
					var desired := (aim_pt - pos).normalized() * speed
					var cur_a := vel.angle()
					var des_a := desired.angle()
					var d_a := wrapf(des_a - cur_a, -PI, PI)
					var max_step: float = turn_rate * delta
					var step: float = clampf(d_a, -max_step, max_step)
					vel = vel.rotated(step)
		pos += vel * delta
		p["pos"] = pos
		p["vel"] = vel
		if p_kind == "bolt":
			# Unguided bolt: its own swept arrival test and hit roll.
			if _bolt_step(p, pos - vel * delta, pos):
				_projectiles.remove_at(i)
			i -= 1
			continue
		# Impact check
		var tid2: int = int(p["target_id"])
		if tid2 in _units:
			var tgt: TUnit = _units[tid2]
			var hit_r: float
			if String(p["kind"]) == "missile":
				hit_r = Weapons.MISSILE_HIT_R
			else:
				# Torpedoes' effective hit radius scales with the target's
				# physical size — capitals are easy targets, small craft aren't.
				hit_r = _torpedo_hit_radius(tgt)
			if tgt.hull > 0.0 and not tgt.docked and not _missile_lock_broken(tgt) \
					and pos.distance_to(tgt.position) <= hit_r:
				# Evasion roll — defense subtracts from the impact chance.
				# Small / agile craft (high defense) often jink the warhead;
				# capitals (low defense) almost never dodge. Failed roll
				# consumes the projectile harmlessly. Deterministic (Agent #3):
				# keyed on the sim tick + projectile id + target id.
				var evade_key: int = SimRand.mix([
					_sim_tick, int(p.get("pid", 0)), tgt.id, _SALT_PROJ_EVADE])
				if SimRand.chance(evade_key, tgt.defense * EVASION_SCALE):
					_projectiles.remove_at(i)
					i -= 1
					continue
				# Impact-tier explosion — fires on landing regardless of damage
				# (VETERAN_CREW absorb still spawns the burst; the *impact*
				# happened, the *damage* didn't). Missiles get a compact pop;
				# torpedoes get a punchier burst with light debris.
				_spawn_impact_explosion(pos, String(p["kind"]))
				_apply_projectile_impact(p, tgt)
				_projectiles.remove_at(i)
				i -= 1
				continue
		i -= 1

	# Rebuild the inbound projectile bucket caches. PD/Surge/Flak/Split-S
	# saturation scans now query the 3×3 ring around their position instead of
	# walking the full _projectiles list per call. Both team buckets built in
	# one pass — enemy reactive passives (Split-S on enemy fighters) scan the
	# friendly bucket symmetrically.
	_enemy_proj_bucket.clear()
	_friendly_proj_bucket.clear()
	for proj: Dictionary in _projectiles:
		var pteam: int = int(proj.get("team", -1))
		if pteam != 0 and pteam != 1:
			continue
		var k: String = String(proj.get("kind", ""))
		if k != "missile" and k != "torpedo":
			continue
		var pp: Vector2 = proj["pos"]
		var key := Vector2i(
			floori(pp.x / float(_GRID_BUCKET)),
			floori(pp.y / float(_GRID_BUCKET))
		)
		var bucket: Dictionary = _enemy_proj_bucket if pteam == 1 else _friendly_proj_bucket
		var arr: Array = bucket.get(key, [])
		arr.append(proj)
		bucket[key] = arr


# Walk the bucket ring around `from` for inbound enemy missiles+torpedoes.
# Returns an Array of projectile dicts to scan. `radius` sets the ring size in
# world pixels — the caller still does the precise per-projectile distance check.
func _enemy_projectiles_near(from: Vector2, radius: float) -> Array:
	return _projectiles_near_bucket(_enemy_proj_bucket, from, radius)


# Symmetric helper: returns inbound projectiles targeting the observer team
# (opposite-team missiles/torpedoes). Use this in reactive triggers that may
# run on either team — e.g. Split-S on enemy fighters.
func _inbound_projectiles_near(observer_team: int, from: Vector2, radius: float) -> Array:
	var bucket: Dictionary = _enemy_proj_bucket if observer_team == 0 else _friendly_proj_bucket
	return _projectiles_near_bucket(bucket, from, radius)


func _projectiles_near_bucket(bucket: Dictionary, from: Vector2, radius: float) -> Array:
	var out: Array = []
	if bucket.is_empty():
		return out
	var ring := int(ceil(radius / float(_GRID_BUCKET))) + 1
	var cx := floori(from.x / float(_GRID_BUCKET))
	var cy := floori(from.y / float(_GRID_BUCKET))
	for dy in range(-ring, ring + 1):
		for dx in range(-ring, ring + 1):
			var arr: Array = bucket.get(Vector2i(cx + dx, cy + dy), [])
			for p: Dictionary in arr:
				out.append(p)
	return out


# Sole-survivor predicate: true if `wing` is the only living craft of its
# wing_idx on its team. Enemy small-craft wings always launch as a flight of
# 5 (`craft_n := 5` in _new_enemy_wing), so the "launched with >= 3" gate
# from the plan is trivially satisfied — we just need a one-pass live count.
func _wing_is_last_survivor(wing: TUnit) -> bool:
	var live := 0
	for u: TUnit in _units.values():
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
func _count_visible_attackers(wing: TUnit) -> int:
	var n := 0
	for u: TUnit in _units.values():
		if u.team == wing.team or u.hull <= 0.0 or u.docked:
			continue
		if u.target_id == wing.id or u.strike_target_id == wing.id:
			n += 1
	return n


# Returns the average position of inbound missile/torpedo projectiles
# (opposite team to wing) inside `radius` of `from`, but only if at least
# PANIC_MISSILE_THRESHOLD are present. Returns Vector2.INF as the "no
# qualifying centroid" sentinel — caller checks `!= Vector2.INF`.
func _enemy_missile_centroid(from: Vector2, radius: float) -> Vector2:
	# Friendly fighters scan the enemy bucket; enemy fighters scan the
	# friendly bucket. Callers of this helper are wing-AI so they pass
	# wing.position; we infer the observer team from the calling context by
	# checking both buckets and biasing to whichever has the closer cluster.
	# Simpler path: this helper is only called by enemy fighters today, so
	# walk the friendly bucket directly.
	var hits: Array = _projectiles_near_bucket(_friendly_proj_bucket, from, radius)
	if hits.size() < PANIC_MISSILE_THRESHOLD:
		return Vector2.INF
	var sum := Vector2.ZERO
	var n := 0
	var r2 := radius * radius
	for p: Dictionary in hits:
		var pp: Vector2 = p["pos"]
		if pp.distance_squared_to(from) > r2:
			continue
		sum += pp
		n += 1
	if n < PANIC_MISSILE_THRESHOLD:
		return Vector2.INF
	return sum / float(n)


func _torpedo_hit_radius(tgt: TUnit) -> float:
	# Bigger ships → bigger effective hit area. Tuned so torpedoes feel
	# reliable vs the capitals they're meant for, while small craft can
	# still dodge them.
	if tgt.is_carrier or tgt.unit_type == "carrier":
		return 48.0
	if tgt.is_station:
		return 42.0
	match tgt.unit_type:
		"support_carrier":        return 38.0
		"cruiser",   "CRUISER":   return 40.0
		"destroyer", "DESTROYER": return 32.0
		"frigate",   "FRIGATE":   return 26.0
	if tgt.is_escort_target:
		return 30.0
	# Wings / small craft — torpedoes shouldn't reliably hit these.
	return 14.0


func _apply_projectile_impact(p: Dictionary, defender: TUnit) -> void:
	# Deterministic damage-roll key (Agent #3) — projectile id + target id keyed
	# on the impact tick, so the impact damage matches across lockstep peers.
	var dmg_key: int = SimRand.mix([
		_sim_tick, int(p.get("pid", 0)), defender.id, _SALT_PROJ_DMG])
	var attacker_id: int = int(p["attacker_id"])
	if not (attacker_id in _units):
		# Attacker died mid-flight — still resolve, but skill_mult will be 1.0
		var fake := TUnit.new()
		fake.attack_power = 1.0
		fake.team = int(p["team"])
		_apply_damage(fake, defender, _roll_damage_synthetic(p, defender, dmg_key),
			String(p["kind"]))
		return
	var attacker: TUnit = _units[attacker_id]
	# Synthesize a weapon dict for the bias/dmul lookup
	var fake_w := {
		"damage_mul": float(p["damage_mul"]),
		"bias_capital": float(p["bias_capital"]),
		"bias_fighter": float(p["bias_fighter"]),
		"kind": String(p["kind"]),
	}
	var dmg := _roll_damage(attacker, fake_w, defender, dmg_key)
	if dmg > 0.001:
		_apply_damage(attacker, defender, dmg, String(p["kind"]))


func _roll_damage_synthetic(p: Dictionary, defender: TUnit, roll_key: int) -> float:
	# Fallback when the attacker no longer exists. Use stored multipliers
	# against a baseline 1.0 attack_power so something still gets applied.
	var dmul: float = float(p["damage_mul"])
	var bias: float = 1.0
	var capital_target := defender.is_carrier or defender.is_station \
		or defender.unit_type in [
			"carrier", "support_carrier", "cruiser", "destroyer", "frigate"
		]
	if capital_target:
		bias = float(p["bias_capital"])
	elif defender.is_wing:
		bias = float(p["bias_fighter"])
	# Deterministic roll (Agent #3) — same projectile-keyed stream as the live path.
	var att_roll: float = SimRand.randf_key(roll_key) * 1.0 * dmul * bias
	return att_roll * DAMAGE_SCALE


# World-space hardpoint position for tracer/projectile spawn.
func _hardpoint_world(unit: TUnit, w: Dictionary) -> Vector2:
	var fwd  := Vector2(cos(unit.facing), sin(unit.facing))
	var perp := Vector2(-sin(unit.facing), cos(unit.facing))
	var hx: float = float(w.get("hp_x", 0.0))
	var hy: float = float(w.get("hp_y", 0.0))
	return _svg_pt(unit.position, fwd, perp, hx, hy)


# Returns the role overlay for a variant_id, or {} for stock / unmapped.
func _variant_fx(variant_id: String) -> Dictionary:
	if variant_id == "":
		return {}
	var role: String = String(_VARIANT_ROLE.get(variant_id, ""))
	match role:
		"heavy": return _FX_HEAVY
		"long":  return _FX_LONG
		"rapid": return _FX_RAPID
	return {}


# Apply the role tint to a base team colour. HEAVY blends toward C_FLASH, RAPID
# blends toward white, LONG lifts brightness in-hue. Returns base for stock.
func _variant_tint(base: Color, fx: Dictionary) -> Color:
	if fx.is_empty():
		return base
	var blend: float = float(fx.get("tint_blend", 0.0))
	if fx == _FX_HEAVY:
		var t := blend
		return Color(
			base.r + (C_FLASH.r - base.r) * t,
			base.g + (C_FLASH.g - base.g) * t,
			base.b + (C_FLASH.b - base.b) * t,
			base.a)
	if fx == _FX_RAPID:
		var t := blend
		return Color(
			base.r + (1.0 - base.r) * t,
			base.g + (1.0 - base.g) * t,
			base.b + (1.0 - base.b) * t,
			base.a)
	# LONG — saturated team hue. Lift channels by +0.10, clamp.
	return Color(
		minf(base.r + 0.10, 1.0),
		minf(base.g + 0.10, 1.0),
		minf(base.b + 0.10, 1.0),
		base.a)


# Impact-tier explosion for missile/torpedo hits. Smaller and shorter than the
# unit-death tiers; no debris on missile, light debris on torpedo. `kind` is
# "missile" or "torpedo".
func _spawn_impact_explosion(pos: Vector2, kind: String) -> void:
	var life: float
	var scale: float
	var debris: Array = []
	if kind == "torpedo":
		life = 0.50
		scale = 1.10
		# Light debris — 3 short arcs. Smaller spread than a capital kill.
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for i in 3:
			var a: float = rng.randf() * TAU
			var d: float = scale * (16.0 + rng.randf() * 6.0)
			debris.append(Vector2(cos(a), sin(a)) * d)
	else:
		life = 0.30
		scale = 0.85
	_explosions.append({
		"pos": pos,
		"ttl": life,
		"life": life,
		"scale": scale,
		"capital": false,
		"debris": debris,
		"kind": kind,    # "missile" / "torpedo" routes to impact-tier rendering
		"rot": fposmod(pos.x * 0.013 + pos.y * 0.029, TAU),   # sprite spin
	})


func _spawn_explosion(unit: TUnit) -> void:
	# Geometry mirrors SVG §6 F4/F5 — radii are baked into _draw_world(); the
	# `scale` factor converts SVG units → in-game pixels (≈2×, as elsewhere).
	var capital := unit.is_carrier or unit.unit_type == "carrier" \
		or unit.unit_type == "support_carrier" \
		or unit.unit_type == "cruiser" or unit.unit_type == "destroyer"
	# Lives long enough for the explosion sprite frames to play out (render
	# only — nothing in the sim waits on _explosions).
	var life: float = 1.30 if capital else 0.70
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
		"kind": "death",
		# Sprite flipbook: on-screen size from the hull's draw length, and a
		# fixed spin so neighbouring kills don't look stamped.
		"size": ShipVisuals.drawn_length(
			"CARRIER" if unit.is_carrier else unit.unit_type,
			int(GameManager.carrier_class)) * (1.35 if capital else 2.0),
		"rot": fposmod(float(unit.id) * 1.37, TAU),
	})


# Explosion flipbook sprite for one _explosions entry. Returns false when the
# frames are missing (the procedural rings draw instead). Render only.
func _draw_explosion_sprite(e: Dictionary, sp: Vector2, t: float, ekind: String) -> bool:
	var capital: bool = bool(e.get("capital", false))
	var size_px: float
	match ekind:
		"torpedo": size_px = 26.0
		"missile": size_px = 16.0
		_: size_px = ShipVisuals.scale_for_zoom(
			float(e.get("size", 90.0 if capital else 34.0)), cam_zoom)
	return FxVisuals.draw_explosion(self, sp, t, capital, size_px,
		float(e.get("rot", 0.0)))


func _jump_in(pos: Vector2) -> void:
	# F8 spec ≈ 6 frames at 60 fps → 0.10 s; runs until decayed by _process.
	_jump_flashes.append({"pos": pos, "ttl": 0.10, "life": 0.10})


# ---------------------------------------------------------------------------
# Factions (specs/factions.md §4 "As built")
# ---------------------------------------------------------------------------

# Stamp a unit's faction and its hook handler. Call it before _populate_weapons:
# the hardpoint list is resolved by (faction, hull).
# Props (transports, depots, the station) set `faction` alone: they carry their
# side's faction for looks and the state hash, but no trait hook runs for them.
func _stamp_faction(u: TUnit, faction: int) -> void:
	u.faction = faction
	u.traits = FactionHulls.traits(faction)


# The faction an NPC unit of `team` flies — its side's, from the war state.
func _side_faction(team: int) -> int:
	return WarStateManager.side_faction(team)


# Federation WING_STATS line of a wing type, scaled for the faction.
func _wing_stats(type_key: String, faction: int) -> Array:
	return FactionHulls.wing_stats(faction, type_key,
		WING_STATS.get(type_key, WING_STATS["FIGHTER"]))


# Federation ENEMY_STATS line of an NPC hull, scaled for the faction.
func _npc_stats(unit_type: String, faction: int, fallback: String = "frigate") -> Array:
	return FactionHulls.npc_stats(faction, unit_type,
		ENEMY_STATS.get(unit_type, ENEMY_STATS[fallback]))


# A commander carrier's stats are Federation scalars set at the spawn site;
# scale them for its faction.
func _apply_carrier_faction_stats(u: TUnit) -> void:
	if u.traits == null:
		return
	var f: int = u.faction
	u.speed = FactionHulls.stat(f, "CARRIER", "speed", u.speed)
	u.accel = FactionHulls.stat(f, "CARRIER", "accel", u.accel)
	u.turn_rate = FactionHulls.stat(f, "CARRIER", "turn_rate", u.turn_rate)
	u.attack_power = FactionHulls.stat(f, "CARRIER", "attack_power", u.attack_power)
	u.defense = FactionHulls.stat(f, "CARRIER", "defense", u.defense)
	u.attack_range = FactionHulls.stat(f, "CARRIER", "attack_range", u.attack_range)
	u.detect_range = FactionHulls.stat(f, "CARRIER", "detect_range", u.detect_range)


# HOOK on_spawn. Finish a faction unit's spawn — hull points and cloak-reveal
# range from its hull definition, then the faction's on_spawn. Call it once the
# unit is fully set up. A Federation unit (traits == null) returns at once.
func _faction_spawned(u: TUnit) -> void:
	if u.traits == null:
		return
	var role: String = FactionHulls.role_of(u.unit_type)
	u.hull_damage_mul /= FactionHulls.hull_mul(u.faction, role)
	u.cloak_reveal_range = FactionHulls.cloak_reveal_range(u.faction, role)
	if u.cloak_reveal_range > 0.0:
		_cloak_revealers += 1
	if not _active_factions.has(u.faction):
		_active_factions.append(u.faction)
		_active_factions.sort()
	u.traits.on_spawn(self, u)


# HOOK dock_time. Seconds a craft stays docked to rearm and repair `damage`
# (0..1 of hull). Its faction may change the time, and is told it docked.
func _dock_time(u: TUnit, damage: float) -> float:
	var seconds: float = REARM_TIME + damage * REPAIR_TIME_SCALE
	if u.traits != null:
		seconds = u.traits.dock_time(self, u, seconds)
	return seconds


# The hull's type name for a notification or the inspect panel. Federation
# hulls keep the role key they always showed; other factions show their name.
func _hull_label(u: TUnit) -> String:
	if u.traits == null:
		return u.unit_type.to_upper()
	var role: String = FactionHulls.role_of(u.unit_type)
	if role == "":
		return u.unit_type.to_upper()
	return Factions.hull_name(u.faction, role).to_upper()


# Build a fresh weapons array from Weapons.WEAPONS_TABLE — duplicates the templates
# so each unit gets its own cooldown state.
func _make_weapons_for(table_key: String, faction: int = 0) -> Array:
	var entries: Array = FactionHulls.weapons(faction, table_key)
	var result: Array = []
	for e: Dictionary in entries:
		var w := e.duplicate()
		w["cd"] = 0.0
		if not w.has("damage_mul"):   w["damage_mul"]   = 1.0
		if not w.has("bias_capital"): w["bias_capital"] = 1.0
		if not w.has("bias_fighter"): w["bias_fighter"] = 1.0
		if not w.has("hp_x"):         w["hp_x"]         = 0.0
		if not w.has("hp_y"):         w["hp_y"]         = 0.0
		if not w.has("torpedo_turn_mul"): w["torpedo_turn_mul"] = 1.0
		result.append(w)
	return result


func _populate_weapons(u: TUnit) -> void:
	# A human-commanded carrier gets the player carrier loadout whichever SIDE it
	# is on (a PvP opponent flies the same hull as you), so this keys off control
	# rather than team. (Agent #5.)
	var key: String = "PLAYER_CARRIER" if (u.is_carrier and not u.ai_controlled) \
		else u.unit_type
	u.weapons = _make_weapons_for(key, u.faction)
	# Apply armory variant overrides for player wings only. Enemy wings use
	# the same airframes but always fly the stock loadout.
	var wv: WingData = _wing_data_for(u)
	if wv != null:
		_apply_weapon_variants(u, wv)
	if u.traits != null:
		u.traits.on_weapons(self, u)


# Overlay variant multipliers on each hardpoint. weapon_choices[i] is the
# variant id chosen for hardpoint i; falls back to the stock variant when
# the slot is empty / the id no longer exists.
func _apply_weapon_variants(u: TUnit, wd: WingData) -> void:
	var slot_classes: Array = FactionHulls.slot_classes(u.faction, u.unit_type)
	if slot_classes.is_empty():
		return
	var choices: Array = wd.weapon_choices
	for i in u.weapons.size():
		if i >= slot_classes.size():
			break
		var slot_class: String = slot_classes[i]
		var variants: Array = Weapons.WEAPON_VARIANTS.get(slot_class, [])
		if variants.is_empty():
			continue
		var chosen_id: String = ""
		if i < choices.size():
			chosen_id = String(choices[i])
		var v: Dictionary = _find_variant(variants, chosen_id)
		if v.is_empty():
			continue
		var w: Dictionary = u.weapons[i]
		w["range"]      = float(w["range"])      * float(v.get("range_mul",  1.0))
		w["cd_max"]     = float(w["cd_max"])     * float(v.get("cd_mul",     1.0))
		w["damage_mul"] = float(w["damage_mul"]) * float(v.get("damage_mul", 1.0))
		w["bias_capital"] = float(w["bias_capital"]) * float(v.get("bias_capital_mul", 1.0))
		w["bias_fighter"] = float(w["bias_fighter"]) * float(v.get("bias_fighter_mul", 1.0))
		w["torpedo_turn_mul"] = float(w.get("torpedo_turn_mul", 1.0)) * float(v.get("torpedo_turn_mul", 1.0))
		w["variant_id"] = String(v["id"])
		w["slot_class"] = slot_class


func _find_variant(variants: Array, vid: String) -> Dictionary:
	if vid == "":
		return variants[0]   # stock
	for v: Dictionary in variants:
		if String(v["id"]) == vid:
			return v
	return variants[0]


# Apply frame mods (defense/speed/turn_rate/sensor/ammo/cooldowns). Called
# right after _populate_weapons in _spawn_wings so weapon cd_mul and ammo
# maxes layer cleanly on top of variant + base values.
func _apply_wing_mods(u: TUnit) -> void:
	var wd: WingData = _wing_data_for(u)
	if wd == null:
		return
	for mod_id in wd.mods:
		match String(mod_id):
			"ARMOR_PLATING":
				u.defense *= 1.25
				u.speed   *= 0.90
			"AVIONICS":
				u.turn_rate    *= 1.20
				u.detect_range *= 1.15
			"AMMO_STORE":
				u.max_missiles  = int(round(u.max_missiles  * 1.30))
				u.max_ammo      = int(round(u.max_ammo      * 1.30))
				u.max_torpedoes = int(round(u.max_torpedoes * 1.30))
				u.missiles  = u.max_missiles
				u.ammo      = u.max_ammo
				u.torpedoes = u.max_torpedoes
			"AUTOLOADER":
				for w: Dictionary in u.weapons:
					w["cd_max"] = float(w["cd_max"]) * 0.75
			"TARGETING_AI":
				for w: Dictionary in u.weapons:
					w["bias_fighter"] = float(w["bias_fighter"]) * 1.20
			"ECM_SUITE":
				u.defense *= 1.15
			"THRUSTERS":
				u.speed   *= 1.20
				u.defense *= 0.90


# Bake pilot perks onto the TUnit so combat resolves can branch without
# touching GameManager every frame. Called after _apply_wing_mods.
func _apply_wing_perks(u: TUnit) -> void:
	var wd: WingData = _wing_data_for(u)
	if wd == null or wd.pilot == null:
		return
	for perk_id in wd.pilot.perks:
		match String(perk_id):
			"ACE_PILOT":    u.perk_ace_pilot    = true
			"DEAD_EYE":     u.perk_dead_eye     = true
			"TURN_FIGHTER":
				u.perk_turn_fighter = true
				u.turn_rate *= 1.25
			"HUNTER":       u.perk_hunter       = true
			"IRON_GUT":     u.perk_iron_gut     = true
			"VETERAN":
				u.perk_veteran      = true
				u.cannon_hit_bonus += 0.15


# Tier-scaled perks for enemy carrier-launched small craft. supply_tier is
# the *player's* logistical strength (1–4); we invert it so a struggling
# player faces seasoned enemy wings, while a winning player faces conscripts.
#
#   tier 4 → no perks (stock)
#   tier 3 → 30% chance of 1 perk
#   tier 2 → 100% of 1 perk
#   tier 1 → 100% of 1 perk + 50% chance of a 2nd perk
#
# Eligible perks are passive combat hooks only — IRON_GUT (player-side wing-
# loss survival) and any once-per-mission player survivability are skipped.
# Airframe filtering: HUNTER goes preferentially to BOMBER / HEAVY_FIGHTER
# (the wings that actually attack capitals); DEAD_EYE is skipped on BOMBER
# (no missile rack); the rest apply to any small craft.
func _apply_enemy_wing_perks(u: TUnit, rng: RandomNumberGenerator) -> void:
	if not u.is_wing or u.team != 1:
		return
	# Pull tier-driven knobs from the cached tuning dict (built once in _ready
	# from WarStateManager.supply_tier). Same ladder as before; centralising
	# the numbers means a future balance pass tweaks _enemy_ai_tuning() alone.
	var n_charges: int = _roll_tier_count(_ai_tuning.get("charge_grants", []), rng)
	for _i in n_charges:
		match u.unit_type:
			"FIGHTER":        u.splits_charges += 1
			"HEAVY_FIGHTER":  u.dive_charges   += 1
	var n_perks: int = _roll_tier_count(_ai_tuning.get("perk_grants", []), rng)
	if n_perks <= 0:
		return
	# Build the airframe-eligible perk pool. Capital-killer perks (HUNTER) are
	# only meaningful on wings that engage capitals; DEAD_EYE only on wings
	# with a missile rack.
	var has_missile := false
	for w: Dictionary in u.weapons:
		if String(w.get("kind", "")) == "missile":
			has_missile = true
			break
	var pool: Array[String] = ["ACE_PILOT", "TURN_FIGHTER", "VETERAN"]
	if has_missile:
		pool.append("DEAD_EYE")
	if u.unit_type == "BOMBER" or u.unit_type == "HEAVY_FIGHTER":
		pool.append("HUNTER")
	# Sample without replacement. pool is the working set we drain from.
	# Bake — mirror _apply_wing_perks so combat hooks treat enemy and player
	# wings uniformly. Same flag fields, same stat tweaks.
	for _i in n_perks:
		if pool.is_empty():
			break
		var idx := rng.randi_range(0, pool.size() - 1)
		var perk_id: String = pool[idx]
		pool.remove_at(idx)
		match perk_id:
			"ACE_PILOT":    u.perk_ace_pilot    = true
			"DEAD_EYE":     u.perk_dead_eye     = true
			"TURN_FIGHTER":
				u.perk_turn_fighter = true
				u.turn_rate *= 1.25
			"HUNTER":       u.perk_hunter       = true
			"VETERAN":
				u.perk_veteran      = true
				u.cannon_hit_bonus += 0.15


# Tier→tuning. Centralises every numeric knob that varies with the player's
# supply_tier so a balance pass dials a single function. Today only the
# charge-grant and perk-grant ladders are tier-driven; other tier-invariant
# numbers (Split-S cooldown, RTB thresholds, focus cadence) stay as named
# global consts. Each tier-varying entry is encoded as a length-3 array:
#   [base_count, bonus_chance, bonus_count]
# Total granted = base_count + (1 if randf() < bonus_chance else 0) * bonus_count.
# This collapses the prior 4-arm `match` into data + one roll helper.
# ---------------------------------------------------------------------------
# Co-op AI opponent (Agent #7)
# ---------------------------------------------------------------------------
# In co-op the humans share team 0 and an AI commands team 1. There is no
# "AI player" sending commands over the wire: every enemy decision is already a
# pure function of sim state (the determinism sweep removed the last global RNG
# from the enemy paths), so each client computes the identical AI locally and the
# lockstep barrier only ever carries HUMAN input. That is the whole reason the
# enemy AI had to be made deterministic first.

# Difficulty 0 Recruit / 1 Veteran / 2 Elite. The existing supply-tier ladder
# already expresses "how good are the enemy crews" (tier 4 conscripts … tier 1
# veterans), so difficulty maps onto it rather than inventing a second axis.
const COOP_DIFFICULTY_TIER: Array[int] = [4, 2, 1]
# Fleet-size multiplier per difficulty, applied on top of the per-human scaling.
const COOP_DIFFICULTY_SIZE: Array[float] = [0.7, 1.0, 1.4]
# Hulls the AI fields per human player, before the difficulty multiplier.
const COOP_FLEET_PER_HUMAN := {
	"frigate":   2.0,
	"destroyer": 1.0,
	"cruiser":   0.5,
}
# The AI always fields at least one carrier so co-op has a hangar to fight and
# a flagship to kill; a second arrives once the humans outnumber this.
const COOP_SECOND_CARRIER_AT: int = 3


func _coop_difficulty() -> int:
	return clampi(NetManager.coop_difficulty, 0, COOP_DIFFICULTY_TIER.size() - 1)


# Which enemy-crew tier drives _ai_tuning. Co-op reads the lobby difficulty;
# single-player and PvP keep the campaign's supply-tier ladder.
func _enemy_tuning_tier() -> int:
	if NetManager.is_coop():
		return COOP_DIFFICULTY_TIER[_coop_difficulty()]
	return WarStateManager.supply_tier


# Build the AI's opposing fleet for a co-op match. Mirrors the human deployment:
# the AI stages on the team-1 side (right corridor) with its capitals spread down
# the same Y band the players occupy on the left, so both sides see a line
# forming across the map rather than a scatter.
func _spawn_coop_ai_fleet() -> void:
	var humans: int = maxi(1, _peers_on_team(0).size())
	var size_mul: float = COOP_DIFFICULTY_SIZE[_coop_difficulty()]
	var rng := _sector_rng(31)

	# Carriers first — they anchor the line and own the hangars.
	var carriers: int = 2 if humans >= COOP_SECOND_CARRIER_AT else 1
	var ax: float = WORLD_W - 1415.0
	var span: float = WORLD_H * 0.60
	var placed: int = 0
	var total: int = carriers
	for cls: String in COOP_FLEET_PER_HUMAN:
		total += int(round(float(COOP_FLEET_PER_HUMAN[cls]) * float(humans) * size_mul))

	var primary_set := false
	for i in carriers:
		var frac: float = 0.5 if carriers == 1 else float(i) / float(carriers - 1)
		var pos := Vector2(ax, WORLD_H * 0.5 + (frac - 0.5) * span * 0.5)
		var u := _new_enemy("carrier", pos, rng)
		_make_aggressive(u)
		if not primary_set:
			u.is_primary_target = true
			_primary_id = u.id
			primary_set = true
		placed += 1

	# Escorts — laid out on a shallow arc behind the carrier line so the AI
	# advances as a formation instead of a column.
	for cls: String in COOP_FLEET_PER_HUMAN:
		var n: int = int(round(float(COOP_FLEET_PER_HUMAN[cls]) * float(humans) * size_mul))
		for i in n:
			var frac: float = float(placed) / float(maxi(1, total - 1))
			var pos := Vector2(
				ax + rng.randf_range(300.0, 1400.0),
				WORLD_H * 0.5 + (frac - 0.5) * span)
			var u := _new_enemy(cls, _clamp_world(pos), rng)
			_make_aggressive(u)
			placed += 1

	_coop_ai_deployed = placed > 0
	_notif("HOSTILE FLEET DETECTED — %d CONTACTS" % placed, 4.0)


# Any AI-commanded capital still flying on the hostile side? Small craft don't
# count — a hangar full of fighters outliving its carrier is a mop-up, not a
# reason to keep the match running.
func _any_ai_capital_alive() -> bool:
	for u: TUnit in _units.values():
		if not u.ai_controlled or u.team == 0 or u.hull <= 0.0:
			continue
		if u.is_wing:
			continue
		if _is_capital(u) or u.is_carrier:
			return true
	return false


func _enemy_ai_tuning(tier: int) -> Dictionary:
	# supply_tier 4 (player winning) → conscripts; tier 1 (player losing) →
	# seasoned veterans. tier defaults to 2 if WarStateManager returns 0/garbage.
	var t: int = clampi(tier, 1, 4)
	# (base, bonus_chance, bonus_count): tier 4 stock; tier 3 30% chance of 1;
	# tier 2 always 1; tier 1 always 1 plus 50% chance of a 2nd.
	var grants_ladder: Dictionary = {
		4: [0, 0.0, 0],
		3: [0, 0.30, 1],
		2: [1, 0.0, 0],
		1: [1, 0.50, 1],
	}
	return {
		"tier":          t,
		"charge_grants": grants_ladder[t],
		"perk_grants":   grants_ladder[t],
	}


# Resolve a (base, bonus_chance, bonus_count) tuple from _enemy_ai_tuning into
# a final integer count for this wing. Returns 0 for an empty / malformed tuple.
func _roll_tier_count(t: Array, rng: RandomNumberGenerator) -> int:
	if t.size() < 3:
		return 0
	var n: int = int(t[0])
	if rng.randf() < float(t[1]):
		n += int(t[2])
	return n


# Capital captain perks. Applied at spawn for capital wings (FRIGATE/DESTROYER/
# CRUISER) when the wing's pilot has is_captain=true. Routes through
# Weapons.CAPITAL_PERK_DEFS instead of PERK_DEFS.
func _apply_capital_perks(u: TUnit, wd: WingData) -> void:
	if wd.pilot == null:
		return
	for perk_id in wd.pilot.perks:
		match String(perk_id):
			"DAMAGE_CONTROL":  u.perk_damage_control = true
			"GUNNERY_OFFICER":
				for w: Dictionary in u.weapons:
					if String(w.get("kind", "")) == "cannon":
						w["damage_mul"] = float(w["damage_mul"]) * 1.10
			"SENSOR_OFFICER":  u.detect_range *= 1.25
			"CRASH_RELOAD":
				# +1 charge to the airframe's signature ability:
				# Frigate → Surge, Destroyer → Long Lance Salvo, Cruiser → Siege.
				match u.unit_type:
					"FRIGATE":   u.surge_charges += 1
					"DESTROYER": u.salvo_charges += 1
					"CRUISER":   u.siege_charges += 1
			"VETERAN_CREW":    u.perk_veteran_crew = true
			"STEADY_HAND":
				for w: Dictionary in u.weapons:
					w["range"] = float(w["range"]) * 1.20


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

# ---------------------------------------------------------------------------
# Team elimination (Agent #5)
# ---------------------------------------------------------------------------
# A side is eliminated when every carrier it owns is dead. The surviving side
# wins; if both sides die on the same tick (mutual kill) the match is a draw and
# _match_winner_team is set to DRAW_TEAM. Evaluated from sim state only, so every
# client reaches the same verdict on the same tick with nothing on the wire.
const DRAW_TEAM: int = 99

func _check_team_elimination() -> void:
	if _match_winner_team >= 0:
		return
	var alive := {0: false, 1: false}
	var present := {0: false, 1: false}
	for u: TUnit in _units.values():
		if not u.is_carrier or u.ai_controlled:
			continue
		var t: int = u.team
		if t != 0 and t != 1:
			continue
		present[t] = true
		if u.hull > 0.0:
			alive[t] = true
	# A side that never fielded a HUMAN carrier cannot be eliminated this way —
	# in co-op the AI side has none, so its defeat is "every AI capital dead"
	# instead (Agent #7). Checked only once the AI has actually deployed, so the
	# verdict can't fire on the empty frame before _spawn_coop_ai_fleet runs.
	var dead_0: bool = bool(present[0]) and not bool(alive[0])
	var dead_1: bool = bool(present[1]) and not bool(alive[1])
	if NetManager.is_coop() and _coop_ai_deployed and not _any_ai_capital_alive():
		dead_1 = true
	if not dead_0 and not dead_1:
		return
	if dead_0 and dead_1:
		_match_winner_team = DRAW_TEAM
	else:
		_match_winner_team = 1 if dead_0 else 0
	# Banner text + sound are the LOCAL view; _mission_state is the mission
	# owner's result so every client holds the same sim state (§11.9).
	var won: bool = _match_winner_team == _local_team
	var owner_won: bool = _match_winner_team == _mission_owner_team()
	var label: String
	if _match_winner_team == DRAW_TEAM:
		label = "MUTUAL DESTRUCTION — DRAW"
	elif won:
		label = "ENEMY FLEET ELIMINATED — VICTORY"
	else:
		label = "YOUR FLEET WAS ELIMINATED — DEFEAT"
	_end_mission(label, owner_won, won)


# Battle terminator — runs in place of the mission ladder while _battle_active.
# A side loses when none of ITS COMMANDERS' carriers survive; NPC / garrison
# carriers are not commanders and don't keep a side alive. The local human
# losing their carrier does not end it — the sim runs on until a side is gone.
func _check_battle_outcome() -> void:
	if _carrier_id in _units and (_units[_carrier_id] as TUnit).hull <= 0.0 \
			and not _local_carrier_lost:
		_local_carrier_lost = true
		_notif("YOUR CARRIER IS LOST — ALLIED FLEET FIGHTS ON", 6.0)
	var alive := {0: false, 1: false}
	for pid: int in _battle_owner_ids():
		var c: TUnit = _units.get(int(_carrier_ids.get(pid, -1))) as TUnit
		if c != null and c.hull > 0.0 and (c.team == 0 or c.team == 1):
			alive[c.team] = true
	if bool(alive[0]) and bool(alive[1]):
		return
	var winner: int = _battle_winning_team(bool(alive[0]), bool(alive[1]))
	# Sim outcome is the mission owner's side; the banner is the local view.
	var owner_won: bool = winner != -1 and winner == _mission_owner_team()
	if winner == -1:
		_end_battle_with_banner("BATTLE DRAWN — MUTUAL ELIMINATION", false, -1, false)
	elif winner == _local_team:
		_end_battle_with_banner("BATTLE WON — ENEMY FLEET ELIMINATED", owner_won, winner, true)
	else:
		_end_battle_with_banner("BATTLE LOST — OUR FLEET ELIMINATED", owner_won, winner, false)


# 0 / 1 for the surviving side, -1 for mutual elimination.
func _battle_winning_team(alive0: bool, alive1: bool) -> int:
	if alive0 and not alive1:
		return 0
	if alive1 and not alive0:
		return 1
	return -1


# `success` is the mission owner's outcome (sim state); `local_won` only
# colours the banner and picks the sound for this client.
func _end_battle_with_banner(label: String, success: bool, winning_team: int,
		local_won: bool) -> void:
	_mission_state = "success" if success else "failure"
	_end_label = label
	_end_local_won = local_won
	_end_timer = 2.8
	_battle_active = false
	# A battle is a contested-sector engagement — settle its flip from the final
	# rosters exactly like a flip-suppressed mission.
	_settle_occupied_flip()
	print("[Tactical] %s" % label)
	if local_won:
		SoundManager.success()
	else:
		SoundManager.failure()
	_end_battle(winning_team)


# Tactical → strategic exit (frozen contract, BattleResult.gd): per-commander
# survival, carrier hull, surviving wings and resources, handed to
# GameManager.apply_battle_result. The kill ledgers are NOT re-reported: every
# capital death already streamed to the sector (_flush_pending_kills, and
# _settle_occupied_flip drained the rest just before this), so passing the
# cumulative _enemy/_friendly_killed_by_class would subtract them twice.
func _end_battle(winning_team: int) -> void:
	_write_battle_result(winning_team)


# Build and apply this sector's BattleResult for every roster commander still
# here (owners who travelled out were written back on departure). The single
# place a battle reports to the strategic layer; battle_result_written lets
# tests count it.
func _write_battle_result(winning_team: int) -> void:
	var result = BattleResultScript.new()
	result.sector_idx = _current_sector_idx
	result.winning_team = winning_team
	if _battle_roster != null:
		for cs in _battle_roster.commanders:
			if _departed_owners.has(int(cs.owner_id)):
				continue
			result.commanders.append(_build_commander_outcome(cs, winning_team))
	# apply_battle_result ends by pulling the local commander's PlayerState into
	# the flat fields, so make sure the registry holds the live values first.
	CampaignCmds.sync_local(GameManager)
	if GameManager.has_method("apply_battle_result"):
		GameManager.apply_battle_result(result)
	battle_result_written.emit(result)


func _build_commander_outcome(spec, winning_team: int):
	var co = BattleResultScript.CommanderOutcome.new()
	co.owner_id = int(spec.owner_id)
	var carrier: TUnit = _units.get(int(_carrier_ids.get(co.owner_id, -1))) as TUnit
	co.survived = carrier != null and carrier.hull > 0.0
	co.carrier_hull_pct = carrier.hull if co.survived else 0.0
	# Surviving wings grouped by roster_idx (the commander's own 0-based roster
	# index — wing_idx carries the per-peer offset, roster_idx does not).
	var by_wing: Dictionary = {}   # roster_idx -> [craft_alive, hull_sum]
	for u: TUnit in _units.values():
		if not u.is_wing or u.hull <= 0.0 or u.owner_peer_id != co.owner_id:
			continue
		var rec: Array = by_wing.get(u.roster_idx, [0, 0.0])
		rec[0] = int(rec[0]) + 1
		rec[1] = float(rec[1]) + u.hull
		by_wing[u.roster_idx] = rec
	for ridx: int in by_wing:
		var rec: Array = by_wing[ridx]
		var alive: int = int(rec[0])
		co.wings_surviving.append({
			"wing_idx": ridx, "craft_alive": alive,
			"hull": float(rec[1]) / float(maxi(alive, 1)),
		})
	# Per-commander stores aren't depleted in battle yet — report the at-entry
	# pools back unchanged for the writeback.
	co.resources = {
		"fuel": float(spec.fuel), "rockets": float(spec.rockets),
		"torpedoes": float(spec.torpedoes), "munitions": float(spec.munitions),
	}
	# v1: winners who survived bank tier 2, everyone else tier 0.
	co.objective_outcome_tier = 2 if (co.survived and int(spec.team) == winning_team) else 0
	co.score_delta = 0
	return co


# ── Bot commanders (M4) ───────────────────────────────────────────────────
# Bot owners come from the active battle roster — synchronized, identical on
# every client, and empty outside a campaign battle (so a networked skirmish or
# plain single-player never runs the pass).
func _bot_owner_ids() -> Array:
	var out: Array = []
	if _battle_roster == null:
		return out
	for cs in _battle_roster.commanders:
		if bool(cs.is_bot):
			out.append(int(cs.owner_id))
	return out


# Fog-FREE nearest-enemy lookup for bot vision — sim-canonical, identical on
# every client (never the human's render fog).
func _bot_nearest_enemy(from: Vector2, target_team: int, max_dist: float) -> TUnit:
	return _nearest_in_range(from, target_team, max_dist)


# The opposing units side `team` can see — the side's sim visibility
# (_vis_units_for), identical on every client, never the local render fog.
func _bot_visible_enemies(team: int) -> Array:
	return _vis_units_for(team)


# Per-airframe target score for a bot wing — the enemy AI's own picker
# (_target_score), so bot and AI wings share one notion of role preference.
func _bot_target_score(wing: TUnit, candidate: TUnit, d2: float) -> float:
	return _target_score(wing, candidate, d2)


# Drives every bot-owned carrier + wings by emitting the SAME CommandData a human
# issues, applied directly via _apply_command (see the pass in _sim_step).
func _run_bot_controllers() -> void:
	var owners: Array = _bot_owner_ids()
	if owners.is_empty():
		return
	var cmds: Array = TacticalBotControllerScript.decide(
		_units, owners, _sim_tick, NetManager.match_seed, Callable(self, "_bot_nearest_enemy"),
		Callable(self, "_bot_visible_enemies"), Callable(self, "_bot_target_score"))
	for cmd in cmds:
		_apply_command(cmd)


# `success` is the mission owner's outcome (sim state, identical on every
# client). `local_won` (defaults to `success` — single-player and co-op, where
# the local player is on the owner's side) only colours the banner and picks
# the sound for this client.
func _end_mission(label: String, success: bool, local_won: bool = success) -> void:
	# Mechanism B: capture flip-suppression while the mission is still "active",
	# then settle the occupied sector's control once from the final rosters.
	var was_flip_suppressed := _flip_suppressed_for_mission()
	_mission_state = "success" if success else "failure"
	_end_label     = label
	_end_local_won = local_won
	_end_timer     = 2.8
	if was_flip_suppressed:
		_settle_occupied_flip()
	print("[Tactical] %s" % label)
	if local_won:
		SoundManager.success()
	else:
		SoundManager.failure()


# CARRIER_STRIKE — primary-carrier jump-out timer. Called every frame from
# _check_mission while the primary enemy carrier is alive. Arms the timer
# the first time the carrier's hull crosses CARRIER_JUMP_THRESHOLD; on
# expiry, resolves the mission as partial success (escaped) — the existing
# damage tally still feeds apply_mission_kills minus the carrier itself.
func _tick_carrier_strike_jump_out(carrier: TUnit) -> void:
	if not carrier.jump_out_threshold_triggered \
			and carrier.hull > 0.0 \
			and carrier.hull < CARRIER_JUMP_THRESHOLD:
		carrier.jump_out_threshold_triggered = true
		carrier.jump_out_until = _mission_time + CARRIER_JUMP_DURATION
		_notif("ENEMY CARRIER CHARGING JUMP DRIVE", 3.0)
		SoundManager.wave_alarm()
	# Freeze the countdown while the carrier is under sustained fire from in-range
	# player wings (Mechanism A rework): pushing the deadline forward by the frame
	# delta cancels _mission_time's advance, so the window only burns down when the
	# player lets up. Reads as "it escapes only if you stop shooting it."
	if carrier.jump_out_threshold_triggered \
			and carrier.jump_out_until > 0.0 \
			and (_mission_time - carrier.last_damaged_mission_time) < CARRIER_JUMP_FIRE_GRACE:
		carrier.jump_out_until += get_process_delta_time()
	if carrier.jump_out_threshold_triggered \
			and carrier.jump_out_until > 0.0 \
			and _mission_time >= carrier.jump_out_until:
		# Carrier escapes — partial success path.
		# Subtract the carrier from the kill tally before the mission ends —
		# the strike score is for what was actually destroyed, and the
		# carrier escaped. Belt-and-braces: the carrier is a primary target
		# with hull > 0.0 here, so it can't have been counted in
		# _enemy_killed_by_class via the _apply_damage death path.
		# Part 4: this is an ERASE, not a kill — the carrier never died in
		# _apply_damage, so it was never appended to _pending_war_kills and is
		# never streamed to the war state. Nothing to roll back here.
		if carrier.is_primary_target and _ENEMY_TYPE_TO_CLASS.has(carrier.unit_type):
			var k: String = _ENEMY_TYPE_TO_CLASS[carrier.unit_type]
			var cur: int = int(_enemy_killed_by_class.get(k, 0))
			if cur > 0:
				_enemy_killed_by_class[k] = cur - 1
		# Clear the carrier from _units so it doesn't keep firing /
		# rendering during the end-of-mission overlay; spawn a jump flash
		# at its last position to read the escape on screen.
		_jump_flashes.append({"pos": carrier.position, "ttl": 1.4, "life": 1.4})
		SoundManager.jump_tone()
		_units.erase(carrier.id)
		if _mission:
			_mission.outcome_tier = 1
		_notif("ENEMY CARRIER ESCAPED", 3.0)
		_end_mission("ENEMY CARRIER ESCAPED", true)


# CARRIER_STRIKE — reinforcement-wave scheduler. Called once per frame
# from _process while the mission is active. Walks the schedule list once
# (via _carrier_strike_reinforce_idx) and spawns 1 destroyer + 2 frigates
# at a flanking jump point on the right edge of the arena. Skipped
# silently when the mission target sector has no enemy-controlled
# adjacency.
func _tick_carrier_strike_reinforcements() -> void:
	if _mission == null:
		return
	if _mission.mission_type != MissionData.MissionType.CARRIER_STRIKE:
		return
	if _carrier_strike_reinforce_idx >= CARRIER_STRIKE_REINFORCEMENT_TIMES.size():
		return
	# Mechanism A: schedule counts from first contact, not sector-load.
	if _mission_engaged_time < 0.0:
		return
	var next_t: float = CARRIER_STRIKE_REINFORCEMENT_TIMES[_carrier_strike_reinforce_idx]
	if (_mission_time - _mission_engaged_time) < next_t:
		return
	# Time hit — try to spawn. Whether or not a wave actually spawns,
	# advance the index so we don't retest every frame.
	_carrier_strike_reinforce_idx += 1
	# Adjacency gate — skip silently if the target sector has no
	# enemy-controlled neighbour to mint reinforcements from.
	var sector_idx: int = _mission.target_sector_idx
	if sector_idx < 0 or sector_idx >= WarStateManager.sectors.size():
		return
	var target: SectorData = WarStateManager.sectors[sector_idx]
	var src_sector: SectorData = null
	for nb_idx: int in target.adjacent_indices:
		var nb: SectorData = WarStateManager.sectors[nb_idx]
		if nb.control == SectorData.SectorControl.ENEMY:
			src_sector = nb
			break
	if src_sector == null:
		return
	_spawn_carrier_strike_reinforcement(src_sector.sector_name)


# Spawn 1 destroyer + 2 frigates on the right-edge flanking corridor.
# Uses _new_enemy + _make_aggressive — same path the initial
# CARRIER_STRIKE fleet uses, so units close on the player automatically.
func _spawn_carrier_strike_reinforcement(src_name: String) -> void:
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([_sector_seed(), 11])
	# Flank off the player cluster (Mechanism A rework): the static right-edge
	# anchor put reinforcements ~16k px from the brawl on the 8x map. Anchor
	# them ~2800 px to one side of the player centroid (just outside the enemy
	# carrier's 1900 px Standoff-Drift envelope) so they actually arrive at the
	# fight. Falls back to the legacy right-edge corridor if the cluster is empty.
	# Anchor on the mission OWNER's carrier (§11.9) — _carrier_id is per client.
	var ref_carrier: TUnit = _mission_owner_carrier()
	var ref_pos: Vector2 = ref_carrier.position if ref_carrier != null \
		else Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
	var centroid := _player_cluster_centroid(ref_pos, 6000.0)
	if centroid == Vector2.INF:
		centroid = ref_pos
	var side: float = 1.0 if rng.randf() < 0.5 else -1.0
	var anchor := centroid + Vector2(rng.randf_range(-700.0, 700.0), side * rng.randf_range(2400.0, 3200.0))
	anchor.x = clampf(anchor.x, 1130.0, WORLD_W - 1130.0)
	anchor.y = clampf(anchor.y, 1130.0, WORLD_H - 1130.0)
	# Jump-in flash for visual punch (matches stealth-encounter spawns).
	_jump_flashes.append({"pos": anchor, "ttl": 1.4, "life": 1.4})
	var d := _new_enemy("destroyer", anchor, rng)
	_make_aggressive(d)
	var f1 := _new_enemy("frigate", anchor + Vector2(rng.randf_range(120.0, 220.0),
		rng.randf_range(-120.0, 120.0)), rng)
	_make_aggressive(f1)
	var f2 := _new_enemy("frigate", anchor + Vector2(rng.randf_range(-220.0, -120.0),
		rng.randf_range(-120.0, 120.0)), rng)
	_make_aggressive(f2)
	SoundManager.wave_alarm()
	_notif("REINFORCEMENTS DETECTED — %s" % src_name.to_upper(), 4.0)


# Mechanism A — contact radius for the "mission went hot" latch. One radius
# serves both the offensive (near-enemy) and DEFEND (near-station) tests; the
# variation between them is small relative to the 8x map.
const MISSION_ENGAGE_CONTACT_R := 2500.0


# True if any team-0 unit (carrier or wing craft) is within `radius` of any
# team-1 unit. Bounded early-out; only called until the engage latch trips.
func _any_player_near_enemy(radius: float) -> bool:
	var r2 := radius * radius
	for a: TUnit in _units.values():
		if a.team != 0 or a.hull <= 0.0:
			continue
		for b: TUnit in _units.values():
			if b.team != 1 or b.hull <= 0.0:
				continue
			if a.position.distance_squared_to(b.position) <= r2:
				return true
	return false


# True if the mission owner's carrier is within `radius` of any surviving
# NPC-capital ally — the "relief reached" test for RELIEVE (Mechanism A).
func _carrier_near_npc_ally(radius: float) -> bool:
	var oc: TUnit = _mission_owner_carrier()
	if oc == null:
		return false
	var cpos: Vector2 = oc.position
	var r2 := radius * radius
	for u: TUnit in _units.values():
		if u.is_npc_capital and u.hull > 0.0 and cpos.distance_squared_to(u.position) <= r2:
			return true
	return false


# True once a team-0 unit has reached the live mission's engagement. Reference
# point is mission-specific: DEFEND keys off the station, everything else off
# the nearest enemy. Drives the _mission_engaged_time latch (Mechanism A).
func _mission_contact(radius: float) -> bool:
	if _mission == null:
		return false
	if _mission.mission_type == MissionData.MissionType.DEFEND and _station_id in _units:
		var oc: TUnit = _mission_owner_carrier()
		if oc == null:
			return false
		return oc.position.distance_to(_units[_station_id].position) <= radius
	return _any_player_near_enemy(radius)


func _check_mission() -> void:
	# Co-located campaign battle: side-ELIMINATION ends it, not the per-mission
	# objective ladder below (which assumes one local carrier). Per-commander
	# objectives are scored at resolution via the BattleResult.
	if _battle_active:
		_check_battle_outcome()
		return

	# Multiplayer: TEAM ELIMINATION decides the match (Agent #5), and it outranks
	# every per-mission objective — a skirmish has no mission, and in a co-op
	# mission the fight is over the moment one side has no carrier left. Runs
	# before the carrier-destroyed branch so a dead local carrier in a 2v2
	# reports "YOUR TEAM WAS ELIMINATED" only once the WHOLE side is gone.
	# Skirmish only: a campaign match has missions and co-located battles, and
	# resolves them through the same per-owner branches as single-player.
	if _mp_skirmish():
		_check_team_elimination()
		# Elimination is the ONLY verdict in a match, so return unconditionally
		# — never fall through to the per-mission branches below. Falling
		# through was a desync: in 2v2/4v4/coop a player whose own carrier dies
		# while a teammate survives would hit the "CARRIER DESTROYED" branch and
		# set _mission_state = "failure" ON THAT CLIENT ONLY, a sim-state
		# divergence from the other peers (it used to freeze _mission_time
		# there too, before the clock ran in every state). A skirmish has no mission anyway
		# (_spawn_sector_contents returns before the objective spawn).
		if _carrier_id in _units and (_units[_carrier_id] as TUnit).hull <= 0.0 \
				and not _local_carrier_lost:
			# Local feedback only — no sim state is touched.
			_local_carrier_lost = true
			_notif("YOUR CARRIER IS LOST — ALLIED FLEET FIGHTS ON", 6.0)
			SoundManager.failure()
		return

	# Universal failure: the mission OWNER's carrier destroyed (§11.9 hazard 3).
	# An ally commander's carrier dying does not fail someone else's objective.
	var owner_carrier: TUnit = _mission_owner_carrier()
	if owner_carrier != null and owner_carrier.hull <= 0.0:
		_end_mission("CARRIER DESTROYED", false)
		return

	# Mechanism A: stamp first-contact so contact-gated schedules (CARRIER_STRIKE
	# reinforcements + jump-out, DEFEND first wave) begin from the fight, not from
	# the long 8x-map approach cruise. Spatial test → time-accel-immune.
	if _mission != null and _mission_engaged_time < 0.0 \
			and _mission_contact(MISSION_ENGAGE_CONTACT_R):
		_mission_engaged_time = _mission_time
		_notif("ENGAGED", 2.0)

	var mtype: MissionData.MissionType = _mission.mission_type if _mission else MissionData.MissionType.STRIKE
	match mtype:

		MissionData.MissionType.STRIKE:
			# STRIKE outcome ladder, in priority order:
			#   1. Primary destroyed → full success (outcome_tier = 2).
			#   2. Primary reached jump-out while damaged below STRIKE_ESCAPE_HULL
			#      → partial success (outcome_tier = 1). Crippled-but-escaped.
			#   3. Primary reached jump-out at full hull (only possible from
			#      WITHDRAWING posture) → failure (outcome_tier = 0).
			# Posture / runner state lives on the primary TUnit; see _apply_strike_posture
			# and _trigger_strike_escape. CARRIER_STRIKE keeps the original branch
			# below — postures are STRIKE-only.
			if _primary_id in _units:
				var p: TUnit = _units[_primary_id]
				# Contact latches (Mechanism A): the WITHDRAWING runner bolts and the
				# REPAIRING hull starts self-repairing only once a player unit closes
				# within STRIKE_CONTACT_RADIUS — so the long approach neither lets the
				# runner auto-escape nor heals the repairer to full before you arrive.
				if (p.strike_armed_runner and not p.strike_runner) \
						or (p.strike_repair_armed and not p.perk_damage_control):
					if _any_player_near_enemy(STRIKE_CONTACT_RADIUS):
						if p.strike_armed_runner and not p.strike_runner:
							p.strike_runner = true
							p.speed_mul = STRIKE_WITHDRAW_SPEED_MUL
							p.strike_jump_out = Vector2(WORLD_W - STRIKE_JUMP_OUT_X, p.position.y)
							_notif("PRIMARY BREAKING CONTACT — INTERCEPT", 3.0)
						if p.strike_repair_armed and not p.perk_damage_control:
							p.perk_damage_control = true
				if p.hull <= 0.0:
					if _mission:
						_mission.outcome_tier = 2
					_end_mission("PRIMARY TARGET DESTROYED", true)
				elif p.position.x > WORLD_W - STRIKE_JUMP_OUT_X:
					if p.strike_crippled:
						if _mission:
							_mission.outcome_tier = 1
						_end_mission("TARGET CRIPPLED — ESCAPED", true)
					else:
						if _mission:
							_mission.outcome_tier = 0
						_end_mission("TARGET ESCAPED", false)

		MissionData.MissionType.CARRIER_STRIKE:
			if _primary_id in _units and _units[_primary_id].hull <= 0.0:
				if _mission and _mission.mission_type == MissionData.MissionType.CARRIER_STRIKE:
					_mission.outcome_tier = 2
				_end_mission("PRIMARY TARGET DESTROYED", true)
			elif mtype == MissionData.MissionType.CARRIER_STRIKE \
					and _primary_id in _units:
				_tick_carrier_strike_jump_out(_units[_primary_id] as TUnit)

		MissionData.MissionType.INTERCEPT:
			# Mission resolves once every probe has either been killed or has
			# escaped. Live probes still in _units count against resolution;
			# escaped frigates have already been removed in
			# _intercept_frigate_escape, so _all_enemies_dead() returning true
			# means every spawned probe is accounted for.
			if _all_enemies_dead():
				var total: int = maxi(_intercept_initial, 1)
				if _intercept_escaped == 0:
					_intercept_outcome_tier = 3
					_end_mission("PROBE ELIMINATED — CLEAN SWEEP", true)
				elif _intercept_escaped >= total / 2:
					_intercept_outcome_tier = 0
					_end_mission("PROBE BREACHED OUR LINE", false)
				else:
					_intercept_outcome_tier = 1
					_end_mission("PROBE TURNED — INTEL LEAKED", true)

		MissionData.MissionType.SWEEP:
			if _all_type_dead("destroyer"):
				_end_mission("SECTOR CLEARED", true)

		MissionData.MissionType.DEFEND:
			if _station_id in _units and _units[_station_id].hull <= 0.0:
				_end_mission("STATION DESTROYED", false)
			elif _depot_initial_count > 0 and _depots_lost() > _depot_initial_count / 2:
				_end_mission("SUPPLY DEPOTS OVERRUN", false)
			elif _command_target_id != -1 and _command_target_id in _units \
				and _units[_command_target_id].hull <= 0.0:
				_end_mission("COMMAND CRUISER DESTROYED", true)
			elif _all_waves_spawned and _all_enemies_dead():
				_end_mission("STATION DEFENDED", true)

		MissionData.MissionType.RECON:
			# Auto-end only on full success — all 3 nodes scanned. Partial
			# clears (1 / 2 nodes) bank when the player JUMPs out of the sector
			# (_travel_in_place stamps outcome_tier = _nodes_done()); _finish reads
			# outcome_tier to apply the tier-scaled reward.
			if _scan_done:
				if _mission != null:
					_mission.outcome_tier = 3
				_end_mission("SCAN COMPLETE", true)

		MissionData.MissionType.BATTLE:
			if _all_enemies_dead():
				if _mission:
					_mission.outcome_tier = 2
				_end_mission("ENEMY FLEET DESTROYED", true)
			elif _all_npc_friendlies_dead():
				# Mirror RELIEVE's NPC-line failure: if every team-0 NPC
				# capital we spawned dies, the front has collapsed and the
				# carrier withdraws.
				if _mission:
					_mission.outcome_tier = 0
				_end_mission("FLEET BROKEN — TACTICAL WITHDRAWAL", false)

		MissionData.MissionType.RELIEVE:
			# Mark relief reached once the carrier closes on a surviving ally, or
			# the grace elapses (Mechanism A). Until then the fail is suppressed
			# and allies take reduced damage (see _apply_damage) so the wounded
			# line survives the now-short approach.
			if not _relieve_relief_reached:
				if _mission_time >= RELIEVE_GRACE_SECONDS or _carrier_near_npc_ally(RELIEVE_RELIEF_RANGE):
					_relieve_relief_reached = true
			if _all_enemies_dead():
				_end_mission("ALLIED FLEET RELIEVED", true)
			elif _relieve_relief_reached and _all_npc_friendlies_dead():
				_end_mission("ALLIED FLEET DESTROYED", false)

		MissionData.MissionType.ESCORT:
			if _escort_id in _units:
				var et: TUnit = _units[_escort_id]
				if et.hull <= 0.0:
					_end_mission("ESCORT TARGET DESTROYED", false)
				elif et.position.distance_to(et.destination) < 70.0:
					# Logistics nudge: each delivered transport bumps supply_credit
					# and lifts the supply tier for a few ticks. Single-transport
					# build today; follow-up agent will scale to a 3-transport convoy.
					if mtype == MissionData.MissionType.ESCORT_RESUPPLY:
						WarStateManager.apply_resupply_credit(1)
					_end_mission("ESCORT SUCCESSFUL", true)

		MissionData.MissionType.ESCORT_RESUPPLY:
			# Convoy of RESUPPLY_CONVOY_SIZE transports. Each transport either
			# jumps out at the destination (despawned + _resupply_delivered++)
			# or dies in flight (stays in _units with hull == 0). The mission
			# resolves once no transport is still live — delivered + lost ==
			# convoy size by construction.
			var live: int = 0
			for tid in _resupply_transport_ids:
				if tid in _units and (_units[tid] as TUnit).hull > 0.0:
					live += 1
			if live == 0:
				if _mission:
					_mission.outcome_tier = _resupply_delivered
				# Tier 3 / 2 are full successes; tier 1 is a partial failure
				# (something got through, but not enough to count as a mission
				# win — half score, no missions_succeeded credit). _finish
				# reads outcome_tier on _mission to do the score math.
				match _resupply_delivered:
					3:
						_end_mission("CONVOY DELIVERED — FULL HONOURS", true)
					2:
						_end_mission("CONVOY DELIVERED — PARTIAL", true)
					1:
						_end_mission("ONE SURVIVOR — CONVOY MAULED", false)
					_:
						_end_mission("CONVOY LOST", false)

		MissionData.MissionType.LOGISTIC_STRIKE:
			# Mission resolves once every transport is gone — destroyed OR
			# escaped (any transport reaching jump-out ends the mission, no
			# matter how many are still on the board). Outcome tier is driven
			# by how many non-decoy transports were destroyed; see
			# docs/mission-types.md #7.
			var live: int = 0
			var destroyed_real: int = 0
			for tid in _logistic_transport_ids:
				if tid in _units:
					var t: TUnit = _units[tid]
					if t.hull > 0.0:
						live += 1
					elif not t.is_decoy:
						destroyed_real += 1
			if live == 0 or _logistic_escaped > 0:
				_resolve_logistic_strike(destroyed_real)


# ===========================================================================
#  Mission resolution in place (Part 8)
#
#  The legacy one-shot `_finish()` is decomposed into three pieces:
#    * _evaluate_wing_reports()       — wing/pilot aggregation + apply_wing_result
#    * _resolve_mission_consequences()— score ladder + discretionary war-state
#                                       side-effects (intel / debit / reinforce /
#                                       INTERCEPT leaks). NO kill batch (Part 4
#                                       streams capital deaths to the sector
#                                       during play); NO war tick; NO repair.
#    * _resolve_mission()             — orchestrator, on the sim tick: evaluate →
#                                       consequences (owner-credited) →
#                                       apply_mission_outcome per human (debrief +
#                                       save local-only) → clear the mission →
#                                       host the display-only debrief overlay.
#  The player stays in the live sector throughout — no scene swap to DEBRIEF.
# ===========================================================================

# Aggregate per-wing performance, apply the results to each wing's OWNER roster
# (_wing_data_for — §11.9 hazard 2; bot rosters are written back by
# apply_battle_result instead), and return the display reports. Multi-craft
# wings aggregate per wing_idx so each wing is reported once. craft_lost =
# launch count - live count at mission end; pilot KIA only when every craft of
# the wing is dead. Returns {pilot_reports: Array, wing_reports: Array}.
func _evaluate_wing_reports() -> Dictionary:
	var pilot_reports: Array = []
	var wing_reports:  Array = []
	var processed_wings: Dictionary = {}

	for unit: TUnit in _units.values():
		if not unit.is_wing or unit.wing_idx < 0:
			continue
		if processed_wings.has(unit.wing_idx):
			continue
		processed_wings[unit.wing_idx] = true
		var wd: WingData = _wing_data_for(unit)
		if wd == null:
			continue

		# Sum stats across all craft of the wing (alive or not).
		var wing_kills := 0
		var live_count := 0
		var hull_sum := 0.0
		var any_iron_gut := false
		for u: TUnit in _units.values():
			if u.is_wing and u.wing_idx == unit.wing_idx and u.team == unit.team:
				wing_kills += u.kills
				if u.hull > 0.0:
					live_count += 1
				hull_sum += u.hull
				if u.perk_iron_gut:
					any_iron_gut = true

		var pre_mission_count: int = maxi(wd.craft_count, 1)
		var craft_lost: int = clampi(pre_mission_count - live_count, 0, pre_mission_count)
		# Mean live hull % across survivors — meaningful health number for
		# wings that took partial losses; 0.0 if every craft is dead.
		var live_mean_hull: float = (hull_sum / float(live_count)) if live_count > 0 else 0.0
		var pilot_kia: bool = live_count == 0
		var pilot_wounded: bool = (not pilot_kia) and live_mean_hull < 0.55
		# IRON_GUT — first wing wipe downgrades to wounded. Flag lives on
		# WingData so it survives RTB+relaunch and resets only on mission start.
		if pilot_kia and any_iron_gut and not wd.mission_iron_gut_used:
			pilot_kia = false
			pilot_wounded = true
			wd.mission_iron_gut_used = true
		var xp: int = wing_kills * 12 + (20 if _mission_state == "success" else 5)

		pilot_reports.append({
			"wing_type":  wd.type_label(),
			"pilot_name": wd.pilot.pilot_name if wd.pilot else "—",
			"callsign":   wd.pilot.callsign   if wd.pilot else "—",
			"kills":      wing_kills,
			"kia":        pilot_kia,
			"wounded":    pilot_wounded,
			"hull_pct":   live_mean_hull,
		})
		wing_reports.append({
			# "tag" is the bay code the player saw in combat; "wing_type" is the
			# faction hull name, for the display line. The debrief must not try to
			# derive one from the other. It goes on the WING report because that
			# is the dictionary DebriefScreen reads the tag out of.
			"tag":        wd.tag(),
			"wing_type":  wd.type_label(),
			"craft_lost": craft_lost,
			"model":      wd.model_label(),
		})
		if _is_human_commander(unit.owner_peer_id):
			GameManager.apply_wing_result_to(wd, craft_lost,
				pilot_kia, pilot_wounded, wing_kills, xp)

	return {"pilot_reports": pilot_reports, "wing_reports": wing_reports}


# Apply the score ladder and the discretionary war-state side-effects, returning
# the score gained. Persistent-hub kill-boundary (decision #2): capital deaths
# STREAM to the current sector during play (_flush_pending_kills) — this function
# must NOT re-apply _enemy/_friendly_killed_by_class to the sector (no double
# count), and does NOT tick the war or repair the carrier. It owns only:
#   * score / missions_succeeded / outcome_tier,
#   * intel reveal (RECON / SWEEP), production debit (LOGISTIC_STRIKE),
#     friendly reinforcement (RELIEVE / INTERCEPT clean sweep), and INTERCEPT
#     escape leaks — none of which are map deaths, so they don't double-count.
# May mutate _mission_state (RECON resolves its own success/failure by tier).
func _resolve_mission_consequences() -> int:
	# RECON tier — for retreats on a RECON mission, count whatever was
	# scanned. _check_mission stamps tier 3 on full success; tier 1/2 only get
	# stamped here when the player resolved the mission via RETREAT.
	var is_recon: bool = _mission != null \
		and _mission.mission_type == MissionData.MissionType.RECON
	if is_recon and _mission.outcome_tier == 0:
		_mission.outcome_tier = _nodes_done()

	# ── Score ──────────────────────────────────────────────────────────────
	# Outcome tier gates score and missions_succeeded:
	#   2 = full success (default).
	#   1 = partial success (CARRIER_STRIKE: carrier escaped, escort smashed.
	#       STRIKE: TARGET CRIPPLED — ESCAPED.) Half score, missions_succeeded
	#       NOT incremented.
	#   3 = LOGISTIC_STRIKE full convoy wipe — full score + 20%.
	#   0 = failure / unset.
	var score_gained := 0
	var is_logistic_strike: bool = _mission != null \
		and _mission.mission_type == MissionData.MissionType.LOGISTIC_STRIKE
	var is_resupply: bool = _mission != null \
		and _mission.mission_type == MissionData.MissionType.ESCORT_RESUPPLY
	# ESCORT_RESUPPLY RETREAT banks whatever already jumped out (abandon-only
	# anchor): on a mid-convoy withdrawal the tier wasn't stamped by _check_mission
	# (transports still live), so credit the delivered count here and let the
	# is_resupply branch apply the tiered score + supply credit instead of the
	# flat 50%-kill retreat consolation.
	if is_resupply and _retreated and _mission.outcome_tier == 0:
		_mission.outcome_tier = _resupply_delivered
	if is_recon:
		# RECON uses a tiered reward independent of _mission_state. Tier 3 is
		# the only path that flips the run to a "true success" (full +20%
		# score and missions_succeeded ticked). Tier 2 grants full base score
		# and ticks missions_succeeded but no bonus. Tier 1 grants half score
		# and no completion credit. Tier 0 is a fail (no score).
		var base_recon: int = 100 * (_mission.difficulty if _mission else 1)
		match _mission.outcome_tier:
			3:
				score_gained = int(round(float(base_recon) * 1.2))
				_credit_mission_owner(score_gained, true)
				_mission_state = "success"
			2:
				score_gained = base_recon
				_credit_mission_owner(score_gained, true)
				_mission_state = "success"
			1:
				score_gained = base_recon / 2
				_credit_mission_owner(score_gained, false)
				_mission_state = "failure"
			_:
				score_gained = 0
				_mission_state = "failure"
	elif is_resupply:
		# Tiered ESCORT_RESUPPLY scoring keyed on outcome_tier (delivered count).
		# tier 3 → 1.20× full score + missions_succeeded++
		# tier 2 → full score + missions_succeeded++
		# tier 1 → half score, no missions_succeeded credit (mission_state is
		#          "failure" — see _check_mission)
		# tier 0 → no score, no credit
		var base_score: int = 100 * (_mission.difficulty if _mission else 1)
		var tier: int = _mission.outcome_tier if _mission else 0
		match tier:
			3:
				score_gained = int(round(float(base_score) * 1.20))
				_credit_mission_owner(score_gained, true)
			2:
				score_gained = base_score
				_credit_mission_owner(score_gained, true)
			1:
				score_gained = base_score / 2
				if score_gained > 0:
					_credit_mission_owner(score_gained, false)
		# Apply supply-credit nudge — one credit per delivered transport.
		if tier > 0:
			WarStateManager.apply_resupply_credit(tier)
	elif _mission_state == "success":
		var tier: int = _mission.outcome_tier if _mission else 2
		var base_score: int = 100 * (_mission.difficulty if _mission else 1)
		if tier == 1:
			score_gained = base_score / 2
		elif is_logistic_strike and tier == 3:
			score_gained = int(round(float(base_score) * 1.20))
		else:
			score_gained = base_score
		_credit_mission_owner(score_gained, tier != 1)
	elif is_logistic_strike and _mission.outcome_tier == 1:
		# Partial LOGISTIC_STRIKE — one transport killed but the rest got
		# through. Half score, no mission-completion credit, no debit.
		score_gained = int(round(float(100 * _mission.difficulty) * 0.5))
		if score_gained > 0:
			_credit_mission_owner(score_gained, false)
	elif _retreated:
		# Tactical withdrawal: 50% of per-kill score, no mission completion.
		var kill_total := 0
		for k in _enemy_killed_by_class:
			kill_total += int(_enemy_killed_by_class[k]) * int(KILL_SCORE.get(k, 0))
		score_gained = int(float(kill_total) * RETREAT_SCORE_MULT)
		if score_gained > 0:
			_credit_mission_owner(score_gained, false)

	# ── Discretionary war-state side-effects (NOT map deaths) ──────────────
	var sector_idx: int = _mission.target_sector_idx if _mission else -1
	# RECON tiered reward — all three branches feed the strategic layer:
	#   tier 3 (full clear): unlock roster (mark_scanned) AND reveal current
	#       fleet composition for the next 3 war ticks.
	#   tier 2: unlock the roster only.
	#   tier 1: short live-intel reveal (1 tick) but no permanent unlock.
	if sector_idx >= 0 and is_recon:
		match _mission.outcome_tier:
			3:
				WarStateManager.mark_scanned(sector_idx)
				WarStateManager.apply_intel_reveal(sector_idx, 3)
			2:
				WarStateManager.mark_scanned(sector_idx)
			1:
				WarStateManager.apply_intel_reveal(sector_idx, 1)
			_:
				pass
	# LOGISTIC_STRIKE — stall the sector's production for the next war tick(s).
	# Tier 3 (full convoy wipe) doubles the debit; tier 2 lands the standard
	# 1-tick stall; tiers 0–1 grant none. The debit is consumed by the next jump
	# war tick (persistent-hub) — production is skipped for that many ticks.
	if sector_idx >= 0 and is_logistic_strike:
		var debit_ticks: int = 0
		match _mission.outcome_tier:
			3: debit_ticks = 2
			2: debit_ticks = 1
		if debit_ticks > 0:
			WarStateManager.apply_production_debit(sector_idx, debit_ticks)
	# RELIEVE outcome — set the tier and, on success, feed surviving NPC capitals
	# back into the sector's friendly_fleet so a successful relief entrenches the
	# sector. Counted by unit_type from team-0 NPC capitals still alive at
	# mission end (excludes the player carrier and player capital wings). This is
	# a reinforcement edit, not a map-death rollback, so it does NOT double-count
	# against the streamed kills.
	if _mission and _mission.mission_type == MissionData.MissionType.RELIEVE:
		_mission.outcome_tier = 2 if _mission_state == "success" else 0
		if sector_idx >= 0 and _mission_state == "success":
			var by_class: Dictionary = {}
			for u: TUnit in _units.values():
				if not u.is_npc_capital or u.hull <= 0.0:
					continue
				if not _ENEMY_TYPE_TO_CLASS.has(u.unit_type):
					continue
				var k: String = _ENEMY_TYPE_TO_CLASS[u.unit_type]
				by_class[k] = int(by_class.get(k, 0)) + 1
			if not by_class.is_empty():
				WarStateManager.apply_friendly_reinforcement(sector_idx, by_class)
	# SWEEP full-clear — the destroyer screen is gone and our scouts walked
	# the corridor. Mark the sector intel-revealed for the next 2 war ticks
	# so the strategic overlay surfaces the live enemy roster instead of the
	# stale snapshot. outcome_tier=2 flags the bonus tier for downstream consumers.
	if sector_idx >= 0 and _mission_state == "success" \
			and _mission and _mission.mission_type == MissionData.MissionType.SWEEP:
		WarStateManager.apply_intel_reveal(sector_idx, 2)
		_mission.outcome_tier = 2
	# INTERCEPT war-state feedback. Each escaped probe leaks intel — apply as
	# one frigate of friendly losses on the friendly border sector the probe
	# was reporting back to. A clean sweep (tier 3, zero escapes) instead
	# scrambles a recon screen of one frigate as a small reinforcement. These
	# are border-sector edits (not the occupied-sector map deaths Part 4
	# streams), so they don't double-count.
	if _mission and _mission.mission_type == MissionData.MissionType.INTERCEPT \
			and _intercept_border_sector >= 0:
		if _intercept_escaped > 0:
			WarStateManager.apply_friendly_losses(
				_intercept_border_sector, {"frigates": _intercept_escaped})
		# Reinforcement bonus only for a forward intercept — the player committed
		# wings to kill probes mid-map rather than camping the goal line. A clean
		# sweep that was all goal-line swats still wins (tier 3) but earns no
		# scrambled recon screen.
		if _intercept_outcome_tier == 3 \
				and _intercept_forward_kills * 2 >= _intercept_initial:
			WarStateManager.apply_friendly_reinforcement(
				_intercept_border_sector, {"frigates": 1})

	return score_gained


# Score + missions_succeeded go to the commander that owns the objective
# (§11.9 hazard 2), never implicitly to the local player. A bot-only instance
# (owner -1) credits nobody.
func _credit_mission_owner(amount: int, succeeded: bool) -> void:
	GameManager.credit_mission_for(_mission_owner_id(), amount, succeeded)


# Orchestrator (Part 8, §11.9 hazard 2). Resolves a mission in place ON THE SIM
# TICK, identically on every client and in hidden instances: evaluate the wing
# reports (each wing onto its owner's roster), apply the scoring + war-state
# consequences (credited to the mission owner), record every human commander's
# carrier hull as-is (NO repair, NO war tick, decision #2/#3/#7), then clear the
# mission straight away. The debrief is display-only: the LOCAL commander, if it
# fought here, gets the payload + save (apply_mission_outcome, local-only) and,
# in a visible instance, the overlay. Dismissing it only closes the panel.
func _resolve_mission() -> void:
	# Snapshot control + supply tier BEFORE the consequence hooks (which can flip
	# a sector via reinforcement / friendly-loss edits) so the WAR UPDATE panel
	# diffs against the pre-resolution state.
	var ctrl_before: Array[int] = []
	var tier_before := WarStateManager.supply_tier
	for s in WarStateManager.sectors:
		ctrl_before.append(s.control)

	var owner: int = _mission_owner_id()
	var reports: Dictionary = _evaluate_wing_reports()
	var score_gained: int = _resolve_mission_consequences()

	# Diff sector changes against the pre-resolution snapshot.
	var sector_changes: Array = []
	for i in WarStateManager.sectors.size():
		if ctrl_before[i] != WarStateManager.sectors[i].control:
			sector_changes.append({
				"name": WarStateManager.sectors[i].sector_name,
				"from": ctrl_before[i],
				"to":   WarStateManager.sectors[i].control,
			})

	# Every human commander that fought here records its own carrier hull. A
	# legacy mount with no _carrier_ids resolves the owner (local) instead.
	var fought: Array[int] = _instance_human_ids()
	if fought.is_empty() and owner >= 0:
		fought.append(owner)
	var local_pid: int = GameManager.local_peer_id
	var local_fought := false
	for pid: int in fought:
		var c: TUnit = _carrier_of(pid)
		# Hull as-is — no auto-repair anywhere except drydock (decision #7).
		var final_hull := clampf(c.hull if c != null else 0.2, 0.05, 1.0)
		if pid != local_pid:
			GameManager.apply_mission_outcome(final_hull, {}, pid)
			continue
		local_fought = true
		var is_owner: bool = pid == owner
		var outcome: String = _mission_state if is_owner \
			else ("success" if _end_local_won else "failure")
		var debrief := {
			"mission_type":    _mission.type_label() if _mission else "UNKNOWN",
			"sector_name":     WarStateManager.sectors[_mission.target_sector_idx].sector_name \
				if _mission else "—",
			"outcome":         outcome,
			"score_gained":    score_gained if is_owner else 0,
			"total_score":     GameManager.score,
			"pilot_reports":   reports.get("pilot_reports", []),
			"wing_reports":    reports.get("wing_reports", []),
			"sector_changes":  sector_changes,
			"supply_tier":     WarStateManager.supply_tier,
			"supply_tier_before": tier_before,
			"war_ticks":       WarStateManager.war_tick_count,
			"hull_pct_at_rtb": final_hull,
			"enemy_killed":    _enemy_killed_by_class.duplicate(),
			"friendly_killed": _friendly_killed_by_class.duplicate(),
		}
		# Hull as-is + debrief + save — local client only (no war tick, no
		# state change, no repair).
		GameManager.apply_mission_outcome(final_hull, debrief, pid)

	# The mission is over on the tick it resolves — not when (or whether) a
	# debrief is dismissed. This also covers hidden instances, which never show
	# an overlay.
	_clear_designated_mission()

	if local_fought and not _hidden:
		_show_debrief_overlay()


# Host the DebriefScreen via the Part 10 overlay manager. Display-only: the
# mission was already resolved and cleared by _resolve_mission, so dismissing
# just closes the overlay and leaves the player in the live sector.
func _show_debrief_overlay() -> void:
	var panel := DebriefScreenScene.instantiate()
	panel.dismissed.connect(_on_debrief_dismissed)
	open_overlay(OverlayKind.DEBRIEF, panel)


func _on_debrief_dismissed() -> void:
	close_overlay()


# Clear the just-resolved mission: null the designation + _mission, mark the
# mission resolved, and despawn mission-only props (scan nodes, depots, station,
# escort / transport / convoy units, primary tag). Generic combatants — the
# ambient sector garrison and enemy carrier-launched wings — are LEFT in _units;
# the sector persists and stays live.
func _clear_designated_mission() -> void:
	# Clear the OWNER's designation (§11.9) — only while it still points at this
	# objective, so a new designation the owner made mid-mission survives. An
	# ambient-sector resolution (no _mission, e.g. CARRIER DESTROYED in transit)
	# still drops the owner's pending designation, as before.
	var owner: int = _mission_owner_id()
	if owner >= 0:
		var co: Object = CampaignCmds.commander(owner)
		if co != null and (_mission == null \
				or int(co.designated_target_idx) == _mission.target_sector_idx):
			GameManager.clear_designation_for(owner)
	_mission = null
	_mission_owner = -1
	_mission_state = "resolved"
	_end_timer = 0.0

	# Despawn mission-prop units (station, depots, escort target, transports).
	# These are objective entities with no place in the persistent sector once the
	# mission is over; generic ambient combatants are preserved.
	var prop_ids: Dictionary = {}
	if _station_id >= 0:
		prop_ids[_station_id] = true
	for did in _depot_ids:
		prop_ids[did] = true
	if _escort_id >= 0:
		prop_ids[_escort_id] = true
	for tid in _logistic_transport_ids:
		prop_ids[tid] = true
	for tid in _resupply_transport_ids:
		prop_ids[tid] = true
	for pid in prop_ids:
		_units.erase(pid)

	# Strip the primary-target tag from any surviving objective hull so the HUD
	# stops drawing the PRIMARY chip / jump-out ring; the unit itself stays as a
	# generic combatant.
	if _primary_id in _units:
		var pu: TUnit = _units[_primary_id]
		pu.is_primary_target = false

	# Zero the mission-prop trackers (their unit ids are now stale).
	_station_id = -1
	_escort_id = -1
	_escort_dest = Vector2.ZERO
	_wave_data.clear()
	_wave_num = 0
	_wave_timer = 0.0
	_all_waves_spawned = false
	_depot_ids.clear()
	_depot_initial_count = 0
	_command_target_id = -1
	_logistic_transport_ids.clear()
	_logistic_escaped = 0
	_resupply_transport_ids.clear()
	_resupply_delivered = 0
	_intercept_initial = 0
	_intercept_escaped = 0
	_intercept_border_sector = -1
	_intercept_outcome_tier = -1
	_scan_nodes.clear()
	_scan_done = false
	_carrier_strike_reinforce_idx = 0
	_primary_id = -1
	_retreated = false
	queue_redraw()


# ---------------------------------------------------------------------------
# Drawing — world helpers
# ---------------------------------------------------------------------------

func _draw_grid() -> void:
	const GRID_STEP := 200.0
	# At strategic zoom the grid collapses to single-pixel noise — skip the whole
	# pass; hazards and unit blips already convey scale.
	if cam_zoom < LOW_ZOOM_GATE:
		return
	var start := s2w(Vector2.ZERO)
	var end   := s2w(Vector2(1280, 720))
	# Batch every dot into one draw_multiline call. Each "dot" is a 1.6 px
	# horizontal segment with 1.2 px width — visually indistinguishable from
	# the prior draw_circle(1.2) but ~1 canvas command instead of ~900/frame.
	var pts := PackedVector2Array()
	var x: float = ceil(start.x / GRID_STEP) * GRID_STEP
	while x < end.x:
		var y: float = ceil(start.y / GRID_STEP) * GRID_STEP
		while y < end.y:
			var sp := w2s(Vector2(x, y))
			pts.append(sp - Vector2(0.8, 0.0))
			pts.append(sp + Vector2(0.8, 0.0))
			y += GRID_STEP
		x += GRID_STEP
	if not pts.is_empty():
		draw_multiline(pts, C_GRID, 1.2)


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
	# Individual asteroid blips — flat ochre dots. Each field can carry dozens
	# of rocks; at strategic zoom they collapse to a single-pixel cluster, so
	# skip the per-rock pass and rely on the rim arc above to read the field.
	if cam_zoom >= LOW_ZOOM_GATE:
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


# Screen-space dashed segment. The radar aesthetic uses dashed runs for
# "projected / not-yet-real" geometry (route lines, the in-system jump vector);
# this is the generic primitive for that. dash_on / dash_off are in SCREEN px, so
# the stitch stays legible at any cam_zoom.
func _draw_dashed_line(a: Vector2, b: Vector2, col: Color, width: float,
		dash_on: float, dash_off: float) -> void:
	var total: float = a.distance_to(b)
	if total <= 0.5:
		return
	var dir: Vector2 = (b - a) / total
	var step: float = maxf(1.0, dash_on + dash_off)
	var t: float = 0.0
	while t < total:
		var seg: float = minf(dash_on, total - t)
		draw_line(a + dir * t, a + dir * (t + seg), col, width)
		t += step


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
	# 70 px margin: the largest sprite (a Super carrier) is ~145 px across.
	if not _on_screen(sp, 70.0):
		return
	var col := _side_color(unit)
	if unit.is_primary_target:
		col = C_PRIMARY

	# Cloaked units (Stealth Fighter, Phantom-Veil frigate) render at low
	# alpha with a soft pulse — readable to the player but visually marked as
	# out-of-targeting. Firing decloaks for CLOAK_DECLOAK_DURATION
	# (cloak_decloak_until stamp); during that exposure window we render
	# full-bright so the player can see the unit is briefly targetable.
	# (Fully-cloaked enemies are dropped from _visible_enemy_ids and don't
	# reach _draw_unit at all; this branch only fires for visible cloaks.)
	var cloaked: bool = unit.cloak_until > _mission_time \
		and unit.cloak_decloak_until <= _mission_time
	# The hull's drawn length at this zoom (0 for a procedural blip); rings,
	# the hull bar and the carrier label size to it.
	var dl: float = _unit_draw_len(unit)
	var ring0: float = maxf(0.0, dl * 0.5 - 4.0)
	if cloaked:
		var pulse_a: float = 0.30 + 0.15 * abs(sin(_pulse * 2.4))
		col = Color(col.r, col.g, col.b, pulse_a)
		var ring_a: float = 0.35 + 0.20 * abs(sin(_pulse * 2.4))
		draw_arc(sp, maxf(14.0, ring0), 0.0, TAU, 32, Color(col.r, col.g, col.b, ring_a), 0.8)

	# The hull first, so the hull bar and the rings read on top of a sprite.
	_draw_unit_hull(unit, sp, col, dl)

	# Hull bar above unit (clear of a large sprite's nose). It sizes to the
	# drawn hull, so zoomed out it shrinks with the sprite; there a wing's
	# followers drop theirs (the leader's stands for the wing) and, furthest
	# out, an undamaged hull shows none (_hull_bar_shown).
	if _hull_bar_shown(unit):
		var bar_w: float = 28.0 if dl <= 0.0 else clampf(dl * 0.8, 12.0, 28.0)
		var bar_h: float = 4.0 if bar_w >= 20.0 else 3.0
		var bar_y: float = sp.y - (20.0 if dl <= 0.0 else dl * 0.42 + 5.0)
		_draw_hull_bar(sp.x - bar_w * 0.5, bar_y, bar_w, bar_h, unit.hull,
			_pct_col(unit.hull) if unit.team == 0 else col.darkened(0.2))
	if unit.traits != null:   # HOOK draw_status (render only)
		unit.traits.draw_status(self, unit, sp)

	# Selection ring
	if unit.id == _selected_id:
		draw_arc(sp, maxf(18.0, ring0 + 4.0) + abs(sin(_pulse)) * 2.0, 0.0, TAU, 32,
			C_SELECT, 1.5)

	# Primary target pulse ring
	if unit.is_primary_target and unit.hull > 0.0:
		var pr: float = maxf(22.0, ring0 + 8.0) + float(abs(sin(_pulse * 1.5))) * 4.0
		draw_arc(sp, pr, 0.0, TAU, 32, Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, 0.55), 1.2)

	# Focus broker pulse — a short-lived ring on the friendly wing the enemy
	# focus broker has just flipped to. The single highest-leverage tell that
	# enemy AI coordination is happening; without it the broker is invisible.
	if unit.team == 0 and unit.hull > 0.0 and unit.focus_pulse_until > _mission_time:
		var t: float = (unit.focus_pulse_until - _mission_time) / FOCUS_PULSE_DURATION
		t = clampf(t, 0.0, 1.0)
		var fr: float = maxf(18.0, ring0 + 4.0) + (1.0 - t) * 16.0
		draw_arc(sp, fr, 0.0, TAU, 32, Color(C_DANGER.r, C_DANGER.g, C_DANGER.b, t * 0.85), 1.6)

	# Dead unit mark
	if unit.hull <= 0.0:
		draw_line(sp + Vector2(-7, -7), sp + Vector2(7,  7), C_DIM, 1.5)
		draw_line(sp + Vector2( 7, -7), sp + Vector2(-7, 7), C_DIM, 1.5)


# The hull itself through ShipVisuals (sprite, placeholder or blip), plus the
# engine glow on a sprite's nozzles. Render only.
# `dl` is _unit_draw_len(unit): the hull's drawn length at this zoom.
func _draw_unit_hull(unit: TUnit, sp: Vector2, col: Color, dl: float) -> void:
	if not _draw_unit_shape(unit, sp, col, dl):
		return
	if unit.fstate.has("sh"):
		_draw_shield_hit(unit, sp)
	if unit.hull <= 0.0 or cam_zoom < LOW_ZOOM_GATE:
		return
	var vt: Array = _unit_visual_type(unit)
	var thrust: float = clampf(unit.velocity.length() / maxf(unit.speed, 1.0), 0.0, 1.0)
	if unit.speed_mul > 1.0:
		thrust = minf(1.35, thrust * unit.speed_mul)
	var cloaked: bool = unit.cloak_until > _mission_time \
		and unit.cloak_decloak_until <= _mission_time
	ShipVisuals.draw_engines(self, unit.faction, String(vt[0]), int(vt[1]), sp,
		unit.facing, thrust, col.a * (0.35 if cloaked else 1.0),
		float(unit.id % 97) * 0.61, cam_zoom >= LOW_ZOOM_GATE * 1.2, dl)


# Litany aegis: when the unit's shield points ("sh", Litany.K_SHIELD) drop
# since the last frame, the shield_bubble sprite lights up around the hull for
# SHIELD_HIT_FX seconds. Render only: reads the sim, writes render dicts.
const SHIELD_HIT_FX: float = 0.35
var _shield_seen: Dictionary = {}       # unit id → shield points last frame
var _shield_hit_at: Dictionary = {}     # unit id → FxVisuals.now() of the hit

func _draw_shield_hit(unit: TUnit, sp: Vector2) -> void:
	var sh: float = float(unit.fstate.get("sh", 0.0))
	var last: float = float(_shield_seen.get(unit.id, sh))
	_shield_seen[unit.id] = sh
	var now: float = FxVisuals.now()
	if sh < last - 0.0001:
		_shield_hit_at[unit.id] = now
	if not _shield_hit_at.has(unit.id):
		return
	var age: float = now - float(_shield_hit_at[unit.id])
	if age > SHIELD_HIT_FX or age < 0.0:
		_shield_hit_at.erase(unit.id)
		return
	var r: float = maxf(14.0, _unit_draw_len(unit) * 0.62)
	FxVisuals.draw_shield_hit(self, sp, r, 1.0 - age / SHIELD_HIT_FX)


# (unit_type, carrier_class) the hull is drawn as — the same keys
# _draw_unit_shape hands ShipVisuals.
func _unit_visual_type(unit: TUnit) -> Array:
	if unit.unit_type == "transport" or unit.is_escort_target:
		return ["transport", 1]
	if unit.is_station:
		return ["station", 1]
	if unit.is_carrier:
		return ["CARRIER", int(GameManager.carrier_class)]
	if (unit.team == 1 or unit.is_npc_capital) and not unit.is_wing \
			and not _NPC_HULL_TYPES.has(unit.unit_type):
		return ["cruiser", 1]
	return [unit.unit_type, 1]


# On-screen length the hull's sprite is drawn at, at the current zoom
# (ShipVisuals.zoomed_length); 0 for a hull with no sprite (a procedural blip,
# which keeps its fixed screen size). Render and hit-test only: cam_zoom never
# feeds the sim.
func _unit_draw_len(unit: TUnit) -> float:
	var vt: Array = _unit_visual_type(unit)
	if ShipVisuals.sprite_entry(unit.faction, String(vt[0]), int(vt[1])).is_empty():
		return 0.0
	return ShipVisuals.zoomed_length(String(vt[0]), int(vt[1]), cam_zoom)


# Far-zoom clutter control for the per-unit hull bar (render only):
#   below HULL_BAR_FOLLOWER_ZOOM a wing follower draws none (its leader's
#   bar stands for the wing); below HULL_BAR_DAMAGED_ZOOM only a damaged hull
#   draws one. The selected unit always keeps its bar.
const HULL_BAR_FOLLOWER_ZOOM: float = 0.30
const HULL_BAR_DAMAGED_ZOOM: float = 0.10

func _hull_bar_shown(unit: TUnit) -> bool:
	if unit.id == _selected_id or cam_zoom >= HULL_BAR_FOLLOWER_ZOOM:
		return true
	if unit.is_wing and unit.craft_idx != 0:
		return false
	return cam_zoom >= HULL_BAR_DAMAGED_ZOOM or unit.hull < 0.999


# Screen radius a click must land inside to pick `unit`: the old 24 px, or
# half the drawn hull when that is bigger.
func _unit_pick_px(unit: TUnit) -> float:
	return maxf(24.0, _unit_draw_len(unit) * 0.5)


# A hardpoint's offset from its hull's centre in the sim (world units), in the
# hull's frame: Vector2(forward, right). Stamped on tracers and projectiles
# for the muzzle flash; render only — the sim never reads it back.
func _hp_local(unit: TUnit, muzzle: Vector2) -> Vector2:
	var d: Vector2 = muzzle - unit.position
	var fwd := Vector2(cos(unit.facing), sin(unit.facing))
	return Vector2(d.dot(fwd), d.dot(Vector2(-fwd.y, fwd.x)))


# The hull's sim length in world units: FactionHulls.hull_length (hardpoint
# hp units, Weapons.HULL_LENGTH) times _SVG_S, the hp → world scale
# _hardpoint_world uses. A hardpoint's offset / this = its fraction of the
# hull, which _muzzle_screen lays onto the drawn sprite. 0 when unknown.
func _sim_hull_len(unit: TUnit) -> float:
	var hl: float = FactionHulls.hull_length(unit.unit_type)
	if hl <= 0.0:
		hl = FactionHulls.hull_length(String(_unit_visual_type(unit)[0]))
	return hl * _SVG_S


# Screen point of a shot's muzzle on the drawn sprite: the shooter's hardpoint
# (`local`, from _hp_local) mapped onto its painted gun. Falls back to the sim
# muzzle point `world` when the shooter is gone or has no sprite.
func _muzzle_screen(shooter_id: int, local: Variant, world: Vector2) -> Vector2:
	var sh: TUnit = _units.get(shooter_id)
	if sh == null or not (local is Vector2):
		return w2s(world)
	var dl: float = _unit_draw_len(sh)
	var sim_len: float = _sim_hull_len(sh)
	if dl <= 0.0 or sim_len <= 0.0:
		return w2s(world)
	return ShipVisuals.hardpoint_screen(w2s(sh.position), sh.facing, local, sim_len, dl)


# Size multiplier for ship-scaled effects (muzzle flashes): they shrink with
# the hulls past ShipVisuals.REF_ZOOM, to half size at most.
func _fx_zoom_mul() -> float:
	return clampf(cam_zoom / ShipVisuals.REF_ZOOM, 0.5, 1.0)


# Returns false for hulls that get no engine pass (transports, stations).
func _draw_unit_shape(unit: TUnit, sp: Vector2, col: Color, dl: float) -> bool:
	if unit.unit_type == "transport":
		# Friendly transports (resupply / depots) render in the transport blue;
		# enemy transports (LOGISTIC_STRIKE convoy) render in the enemy palette.
		# DECOY convoy transports read with a faint/hollow "wrong signature" so a
		# player can deprioritise them at range instead of wasting a torpedo run.
		ShipVisuals.draw_ship(self, unit.faction, "transport", 1, sp, unit.facing,
			C_TRANSPORT if unit.team == 0 else C_ENEMY, unit.hull,
			"decoy" if unit.is_decoy else "", dl)
		return false
	if unit.is_station:
		ShipVisuals.draw_ship(self, unit.faction, "station", 1, sp, unit.facing,
			col, unit.hull, "", dl)
		return false
	if unit.is_escort_target:
		# same visual, friendly colour already correct
		ShipVisuals.draw_ship(self, unit.faction, "transport", 1, sp, unit.facing,
			C_TRANSPORT, unit.hull, "", dl)
		return false
	if unit.is_carrier:
		ShipVisuals.draw_ship(self, unit.faction, "CARRIER", GameManager.carrier_class,
			sp, unit.facing, col, unit.hull, "", dl)
		# §11 floating callsign + hull readout above the carrier blip
		var cls_lbl: String = ["ESCORT", "FLEET", "SUPER"][int(GameManager.carrier_class)]
		var lbl := "CV · %s · HULL %d%%" % [cls_lbl, int(round(unit.hull * 100.0))]
		var lbl_y: float = -maxf(30.0, dl * 0.42 + 14.0)
		draw_string(ThemeDB.fallback_font, sp + Vector2(-44, lbl_y),
			lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.85))
	elif unit.team == 1 or unit.is_npc_capital:
		if unit.is_wing:
			# Enemy small craft fly the same airframes as player wings — same
			# hull key, drawn in the enemy palette.
			ShipVisuals.draw_ship(self, unit.faction, unit.unit_type, 1, sp,
				unit.facing, col, unit.hull, "", dl)
		else:
			# An NPC hull with no shape of its own reads as a cruiser.
			ShipVisuals.draw_ship(self, unit.faction,
				unit.unit_type if _NPC_HULL_TYPES.has(unit.unit_type) else "cruiser",
				1, sp, unit.facing, col, unit.hull,
				"stealth" if unit.is_stealth else "", dl)
	else:
		ShipVisuals.draw_ship(self, unit.faction, unit.unit_type, 1, sp,
			unit.facing, col, unit.hull, "", dl)
	return true


# NPC hull unit types that have a blip of their own, and the contact types a
# fog-of-war ghost can show.
const _NPC_HULL_TYPES: Array = [
	"carrier", "support_carrier", "cruiser", "destroyer", "frigate"]
# Below this zoom a ghost drops its "LAST KNOWN T-MM:SS" sublabel (a lost
# fleet's labels otherwise stack into a wall of text); the "?" stays.
const GHOST_LABEL_ZOOM: float = 0.20
const _GHOST_HULL_TYPES: Array = [
	"carrier", "support_carrier", "cruiser", "destroyer", "frigate",
	"FIGHTER", "HEAVY_FIGHTER", "BOMBER"]


# The procedural Federation blip for a hull — the last step of
# ShipVisuals.draw_ship (scripts/render/ShipVisuals.gd), which is the one entry
# point every ship is drawn through. Never call a _blip_* ship function from a
# draw site; add or swap a look in ShipVisuals instead.
func _draw_federation_ship(unit_type: String, carrier_class: int, pos: Vector2,
		facing: float, col: Color, hull: float, variant: String) -> void:
	match unit_type:
		"CARRIER":         _blip_player_carrier(pos, col, hull, carrier_class, facing)
		"transport":       _blip_transport(pos, col, variant == "decoy")
		"station":         _blip_station(pos, col)
		"carrier":         _blip_enemy_carrier(pos, col, facing)
		"support_carrier": _blip_support_carrier(pos, col, facing)
		"cruiser":         _blip_cruiser(pos, col, facing)
		"destroyer":       _blip_destroyer(pos, col, facing)
		"frigate":         _blip_frigate(pos, col, facing, variant == "stealth")
		_:                 _blip_wing(pos, facing, unit_type, col)


# Wing blip shapes
#
# All silhouettes mirror the SVG sprite sheet (Frontier Carrier Command
# Sprites.html). SVG convention: nose points up (-y), +x is right of nose.
# SVG units are 2× the in-game pixel size, so we render at scale 0.5.

const _SVG_S := 0.5

# Capital sprites render 2× larger than small craft to make the size hierarchy
# read at a glance. Applied by pre-scaling the (fwd, perp) basis vectors fed
# into _svg_pt before drawing — every _svg_*-helper call inherits the scale.
# draw_circle radii and dashed-poly dash widths in capital blip functions are
# multiplied by this constant manually since they don't go through the basis.
const _CAP_SPRITE_SCALE := 2.0


# Map an SVG point into world space at center sp, given facing and forward/perp
# basis vectors. SVG -y → +fwd; SVG +x → +perp.
func _svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2,
		sx: float, sy: float) -> Vector2:
	return sp + perp * (sx * _SVG_S) - fwd * (sy * _SVG_S)


# Compute a draw_circle radius in capital-blip world space. draw_circle radii
# bypass the (fwd, perp) basis (which is already pre-scaled by _CAP_SPRITE_SCALE
# in capital blip functions), so the SVG-authored radius is multiplied by the
# SVG-to-pixel ratio AND the capital scale. The literal `* 2.0` mirrors the
# 2× capital-render convention shared with the basis pre-scale.
func _cap_radius(r: float) -> float:
	return r * _SVG_S * 2.0 * _CAP_SPRITE_SCALE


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
	# Player capitals share this dispatcher with small craft but render at the
	# capital sprite scale — pre-scale the basis so every routed _svg_pt point
	# doubles in world space (matches the enemy capital silhouette size).
	if wtype == "FRIGATE" or wtype == "DESTROYER" or wtype == "CRUISER":
		fwd *= _CAP_SPRITE_SCALE
		perp *= _CAP_SPRITE_SCALE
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
			draw_circle(_svg_pt(sp, fwd, perp,  2.5, 18), _cap_radius(1.2), col)
			draw_circle(_svg_pt(sp, fwd, perp, -2.5, 18), _cap_radius(1.2), col)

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
			draw_circle(_svg_pt(sp, fwd, perp,  6, -12), _cap_radius(1.6), col)
			draw_circle(_svg_pt(sp, fwd, perp, -6, -12), _cap_radius(1.6), col)
			draw_circle(_svg_pt(sp, fwd, perp,  6,  12), _cap_radius(1.6), col)
			draw_circle(_svg_pt(sp, fwd, perp, -6,  12), _cap_radius(1.6), col)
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
			draw_circle(_svg_pt(sp, fwd, perp,  8, -22), _cap_radius(1.8), col)
			draw_circle(_svg_pt(sp, fwd, perp, -8, -22), _cap_radius(1.8), col)
			draw_circle(_svg_pt(sp, fwd, perp,  8,   0), _cap_radius(1.8), col)
			draw_circle(_svg_pt(sp, fwd, perp, -8,   0), _cap_radius(1.8), col)
			draw_circle(_svg_pt(sp, fwd, perp,  8,  22), _cap_radius(1.8), col)
			draw_circle(_svg_pt(sp, fwd, perp, -8,  22), _cap_radius(1.8), col)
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
func _blip_player_carrier(sp: Vector2, col: Color, hull: float, class_idx: int, facing: float) -> void:
	# Player-carrier sprite has SVG +x as the long axis (forward); rotate the
	# basis so SVG +x aligns with `facing` and SVG -y is 90° left of nose.
	var c := cos(facing)
	var s := sin(facing)
	var perp := Vector2(c, s) * _CAP_SPRITE_SCALE
	var fwd  := Vector2(s, -c) * _CAP_SPRITE_SCALE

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
		draw_circle(_svg_pt(sp, fwd, perp,  w * 0.5 - 4.0, -3.0), _cap_radius(1.0), dot)
		draw_circle(_svg_pt(sp, fwd, perp, -w * 0.5 + 4.0,  6.0), _cap_radius(1.0), dot)
		draw_circle(_svg_pt(sp, fwd, perp,  0.0, h * 0.5 - 2.0),  _cap_radius(1.0), dot)


# Capital-ship facing → SVG basis: SVG -y is forward (nose), SVG +x is right of
# nose. `facing` is the in-world heading angle (radians); 0 = +x. Pre-scaled by
# `_CAP_SPRITE_SCALE` so every _svg_pt call routed through this basis renders
# capitals 2× larger than small craft (which use unit basis vectors).
func _cap_basis(facing: float) -> Array:
	var fwd  := Vector2(cos(facing),  sin(facing)) * _CAP_SPRITE_SCALE
	var perp := Vector2(-sin(facing), cos(facing)) * _CAP_SPRITE_SCALE
	return [fwd, perp]


# Enemy carrier — boss silhouette with tapered prow and broad rear flight deck.
# 80 SVG long × 56 SVG wide → 40×28 px in-game. Heavily asymmetric so the
# heading reads instantly: pointed nose, four corner gun pips, stern hangar
# slit, central spine and cross-bar.
func _blip_enemy_carrier(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -40), Vector2(16, -28), Vector2(28, -10),
		Vector2(28,  24), Vector2(20,  34),
		Vector2(-20, 34), Vector2(-28, 24),
		Vector2(-28, -10), Vector2(-16, -28),
	], col, 1.6, fill_20)
	# Central spine (forward to mid-stern)
	_svg_line(sp, fwd, perp, 0, -36, 0, 30, col, 1.4)
	# Bulkhead crossbars
	_svg_line(sp, fwd, perp, -28,  -12, 28,  -12, col, 1.0)
	_svg_line(sp, fwd, perp, -28,    8, 28,    8, col, 1.2)
	_svg_line(sp, fwd, perp, -24,   22, 24,   22, col, 1.0)
	# 4 corner turret squares
	_svg_poly(sp, fwd, perp, [
		Vector2(-22, -22), Vector2(-18, -22),
		Vector2(-18, -18), Vector2(-22, -18),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 18, -22), Vector2( 22, -22),
		Vector2( 22, -18), Vector2( 18, -18),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-22,  18), Vector2(-18,  18),
		Vector2(-18,  22), Vector2(-22,  22),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 18,  18), Vector2( 22,  18),
		Vector2( 22,  22), Vector2( 18,  22),
	], col, 0.8, col)
	# Stern hangar slit
	_svg_line(sp, fwd, perp, -12, 30, 12, 30, col, 1.2)
	# Forward sensor tick beyond the prow
	_svg_line(sp, fwd, perp, 0, -40, 0, -48, col, 1.2)


# Support carrier — compact mini-carrier (~70 % of the fleet carrier).
# 56 SVG long × 36 wide → 28×18 px in-game. Tapered prow, two stern-corner
# turret pips, smaller hangar slit, central spine. Reads as "hangar boss
# escorting the line", not a fleet flagship.
func _blip_support_carrier(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -28), Vector2(12, -20), Vector2(18, -8),
		Vector2(18,  16), Vector2(14,  24),
		Vector2(-14, 24), Vector2(-18, 16),
		Vector2(-18, -8), Vector2(-12, -20),
	], col, 1.4, fill_20)
	# Central spine
	_svg_line(sp, fwd, perp, 0, -24, 0, 20, col, 1.2)
	# Single bulkhead crossbar
	_svg_line(sp, fwd, perp, -18, 4, 18, 4, col, 1.0)
	# Two stern-corner turret pips
	_svg_poly(sp, fwd, perp, [
		Vector2(-16, 12), Vector2(-12, 12),
		Vector2(-12, 16), Vector2(-16, 16),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 12, 12), Vector2( 16, 12),
		Vector2( 16, 16), Vector2( 12, 16),
	], col, 0.8, col)
	# Stern hangar slit (narrower than fleet carrier)
	_svg_line(sp, fwd, perp, -8, 22, 8, 22, col, 1.1)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -28, 0, -34, col, 1.0)


# Enemy cruiser — long predatory hull with pointed prow, splayed sponsons,
# and bulkhead-divided compartments. 88 SVG long × 52 wide → 44×26 px in-game
# (was 22×32 vertical fortress; reoriented so the long axis aligns with motion).
func _blip_cruiser(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -44), Vector2(12, -32), Vector2(22, -12),
		Vector2(26,   6), Vector2(24,  22), Vector2(16,  32),
		Vector2(-16, 32), Vector2(-24, 22), Vector2(-26, 6),
		Vector2(-22, -12), Vector2(-12, -32),
	], col, 1.6, fill_20)
	# Bulkhead dividers — fore / mid / aft compartments
	_svg_line(sp, fwd, perp, -22, -16, 22, -16, col, 1.0)
	_svg_line(sp, fwd, perp, -26,   4, 26,   4, col, 1.2)
	_svg_line(sp, fwd, perp, -22,  24, 22,  24, col, 1.0)
	# Central spine (prow → stern)
	_svg_line(sp, fwd, perp, 0, -40, 0, 30, col, 1.4)
	# Bridge fill (forward, just behind prow)
	_svg_poly(sp, fwd, perp, [
		Vector2(-4, -20), Vector2(4, -20),
		Vector2(4,  -12), Vector2(-4, -12),
	], col, 0.8, col)
	# 6 turret pips — fore-corner, mid-sponson, aft-corner per side
	_svg_poly(sp, fwd, perp, [
		Vector2(-22, -24), Vector2(-18, -24),
		Vector2(-18, -20), Vector2(-22, -20),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 18, -24), Vector2( 22, -24),
		Vector2( 22, -20), Vector2( 18, -20),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-26,  10), Vector2(-22,  10),
		Vector2(-22,  14), Vector2(-26,  14),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 22,  10), Vector2( 26,  10),
		Vector2( 26,  14), Vector2( 22,  14),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-18,  26), Vector2(-14,  26),
		Vector2(-14,  30), Vector2(-18,  30),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 14,  26), Vector2( 18,  26),
		Vector2( 18,  30), Vector2( 14,  30),
	], col, 0.8, col)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -44, 0, -52, col, 1.2)


# Enemy destroyer — pointed gunship hull: sharp prow, broad shoulders, tapered
# stern with twin engine pips. 72 SVG long × 32 wide → 36×16 px in-game
# (was 56×26 SVG → 28×13).
func _blip_destroyer(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_18 := Color(col.r, col.g, col.b, 0.18 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -36), Vector2(10, -22), Vector2(16,  -4),
		Vector2(14,  18), Vector2(8,  28),
		Vector2(-8, 28), Vector2(-14, 18),
		Vector2(-16, -4), Vector2(-10, -22),
	], col, 1.5, fill_18)
	# Spine
	_svg_line(sp, fwd, perp, 0, -30, 0, 24, col, 1.0)
	# Forward bridge fill
	_svg_poly(sp, fwd, perp, [
		Vector2(-3, -14), Vector2(3, -14),
		Vector2(3,   -8), Vector2(-3, -8),
	], col, 0.8, col)
	# 2 turret pips per side, fore + aft of the bridge
	_svg_poly(sp, fwd, perp, [
		Vector2(-12, 2), Vector2(-8, 2),
		Vector2(-8,  6), Vector2(-12, 6),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(  8, 2), Vector2( 12, 2),
		Vector2( 12, 6), Vector2(  8, 6),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-10, 16), Vector2(-6, 16),
		Vector2(-6,  20), Vector2(-10, 20),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(  6, 16), Vector2( 10, 16),
		Vector2( 10, 20), Vector2(  6, 20),
	], col, 0.8, col)
	# Twin stern engine pips
	draw_circle(_svg_pt(sp, fwd, perp, -4, 26), _cap_radius(1.2), col)
	draw_circle(_svg_pt(sp, fwd, perp,  4, 26), _cap_radius(1.2), col)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -36, 0, -42, col, 1.0)


# Enemy frigate — sleek dart silhouette, dashed (stealth-capable). Asymmetric
# arrowhead with flared aft wings, twin stern engine pips, central crosshair.
# 50 SVG long × 22 wide → 25×11 px in-game (was 40×18 → 20×9).
# Stealth mode: visibility cycles in and out of phase, so the silhouette
# flickers between fully visible and gone.
func _blip_frigate(sp: Vector2, col: Color, facing: float, stealth: bool = false) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var dart := [
		Vector2(0, -25), Vector2(8, -8), Vector2(11,  10),
		Vector2(5,  22), Vector2(-5, 22), Vector2(-11, 10),
		Vector2(-8, -8),
	]
	if stealth:
		var stealth_phase: float = float(sin(_pulse * 0.65 + sp.y * 0.004))
		if stealth_phase < -0.25:
			return   # off-phase — invisible
		var flicker: float = float(abs(sin(_pulse * 2.4 + sp.x * 0.007))) \
			* (0.5 + stealth_phase * 0.5)
		var fc := Color(col.r, col.g, col.b, 0.20 + flicker * 0.55)
		_svg_dashed_poly(sp, fwd, perp, dart, fc, 1.2,
			3.0 * _CAP_SPRITE_SCALE, 3.0 * _CAP_SPRITE_SCALE)
		_svg_line(sp, fwd, perp, 0, -22, 0, 20, fc, 0.9)
		_svg_line(sp, fwd, perp, -3, -2, 3, -2, fc, 0.9)
		_svg_line(sp, fwd, perp, 0, -25, 0, -30, fc, 0.9)
		return
	_svg_dashed_poly(sp, fwd, perp, dart, col, 1.4,
		3.0 * _CAP_SPRITE_SCALE, 3.0 * _CAP_SPRITE_SCALE)
	_svg_line(sp, fwd, perp, 0, -22, 0, 20, col, 1.0)
	_svg_line(sp, fwd, perp, -3, -2, 3, -2, col, 0.9)
	# Twin stern engine pips
	draw_circle(_svg_pt(sp, fwd, perp, -3, 19), _cap_radius(1.0), col)
	draw_circle(_svg_pt(sp, fwd, perp,  3, 19), _cap_radius(1.0), col)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -25, 0, -30, col, 1.0)


func _blip_transport(sp: Vector2, col: Color = C_TRANSPORT, decoy: bool = false) -> void:
	var sz := 9.0
	# DECOY tell: desaturate the hull toward C_DIM and drop the solid centre dot
	# (hollow signature) — a faint "this one reads wrong" cue that's learnable at
	# blip range without a blaring label. Real transports keep the bright fill+dot.
	var blip_col := col
	if decoy:
		blip_col = Color(col.r, col.g, col.b).lerp(C_DIM, 0.55)
	# Hollow square (shuttle-style)
	draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		Color(blip_col.r, blip_col.g, blip_col.b, 0.12 if decoy else 0.25))
	draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		blip_col, false, 1.4)
	# Centre dot — solid for a real transport, omitted for a decoy (the read).
	if not decoy:
		draw_circle(sp, 2.0, blip_col)
	# "S" label
	draw_string(ThemeDB.fallback_font, sp + Vector2(8, 4),
		"SUPPLY", HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
		Color(blip_col.r, blip_col.g, blip_col.b, 0.85))


# ---------------------------------------------------------------------------
# HUD helpers
# ---------------------------------------------------------------------------

func _draw_inspect_tooltip(unit: TUnit, font: Font) -> void:
	var sp  := w2s(unit.position)
	var tx  := clampf(sp.x + 14.0, 4.0, 1180.0)
	var ty  := clampf(sp.y - 54.0, 4.0, 660.0)
	var accent: Color = _side_color(unit)

	var type_lbl: String = _hull_label(unit)
	var hull_pct := int(unit.hull * 100.0)
	var role_lbl: String
	match unit.unit_type:
		"carrier":         role_lbl = "CARRIER  — heavy, slow, high hull"
		"support_carrier": role_lbl = "SUPPORT CARRIER — mid-tier hangar boss"
		"cruiser":         role_lbl = "CRUISER  — long range, heavy guns"
		"destroyer":       role_lbl = "DESTROYER — anti-fighter, flak"
		"frigate":         role_lbl = "FRIGATE  — fast, stealth capable"
		_:                 role_lbl = type_lbl

	var lines: Array = [
		"[ %s ]" % type_lbl,
		"HULL   %d%%" % hull_pct,
		"ATK    %.2f  DEF %.2f" % [unit.attack_power, unit.defense],
		"RANGE  %.0f" % unit.attack_range,
		role_lbl,
	]
	if unit.traits != null:   # HOOK inspect_lines (render only), under HULL
		var trait_lines: Array = unit.traits.inspect_lines(self, unit)
		for k in trait_lines.size():
			lines.insert(2 + k, trait_lines[k])

	# Friendly-specific fields
	if _is_friendly_view(unit) and unit.is_wing:
		var order_lbl: String = "WAYPOINT" if unit.order == WingOrder.WAYPOINT \
			else (ORDER_LABELS[unit.order] if unit.order < ORDER_LABELS.size() else "?")
		lines.append("ORDER  %s" % order_lbl)
		lines.append("KILLS  %d" % unit.kills)
		var wd: WingData = _wing_data_for(unit)
		if wd != null:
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
		# Signature ability state — abilities now fire from passive AI triggers,
		# so the readout is informational (charge counters + ACTIVE state).
		if unit.unit_type == "SCOUT":
			lines.append("PING   %d" % unit.ping_charges)
		if unit.unit_type == "HEAVY_FIGHTER":
			if unit.speed_mul > 1.0:
				lines.append("DIVE   ACTIVE")
			else:
				lines.append("DIVE   %d" % unit.dive_charges)
		if unit.unit_type == "BOMBER":
			lines.append("SALVO  %d" % unit.salvo_charges)
		if unit.unit_type == "GUNSHIP":
			lines.append("FLAK   %d" % unit.flak_charges)
		if unit.unit_type == "RECON":
			if unit.cloak_until > _mission_time:
				lines.append("CLOAK  ACTIVE")
			else:
				lines.append("CLOAK  %d" % unit.cloak_charges)
		if unit.unit_type == "FRIGATE":
			if unit.surge_until > _mission_time:
				lines.append("SURGE  ACTIVE")
			else:
				lines.append("SURGE  %d" % unit.surge_charges)
		if unit.unit_type == "DESTROYER":
			lines.append("SALVO  %d" % unit.salvo_charges)
		if unit.unit_type == "CRUISER":
			if unit.siege_until > _mission_time:
				lines.append("SIEGE  ACTIVE")
			else:
				lines.append("SIEGE  %d" % unit.siege_charges)
		# Per-wing stance toggles (added by AI-passive rework). Stance flags
		# default to ON — agents register their flags via TUnit.stance dict.
		for stance_key: String in unit.stance.keys():
			var on: bool = bool(unit.stance.get(stance_key, true))
			lines.append("%s  %s" % [stance_key, "ON" if on else "OFF"])

	# Enemy-specific flags
	if unit.is_stealth:
		lines.append("STEALTH CAPABLE")
	if unit.is_primary_target:
		lines.append("PRIMARY TARGET")
	# LOGISTIC_STRIKE transport variant tag (debug / convoy intel).
	if unit.unit_type == "transport" and unit.variant != "":
		lines.append("VARIANT %s" % unit.variant)

	var pad  := 6.0
	var lh   := 14.0
	var bw   := 178.0
	var bh   := pad * 2.0 + lines.size() * lh
	var bx := clampf(tx, 4.0, 1280.0 - bw - 4.0)
	var by := clampf(ty, 4.0, 720.0 - bh - 4.0)

	draw_rect(Rect2(bx, by, bw, bh), Color(C_PANEL.r, C_PANEL.g, C_PANEL.b, 0.94))
	draw_rect(Rect2(bx, by, bw, bh), accent, false, 1.0)
	# Accent rule under the type header (board 2).
	var rule_y := by + lh + pad * 1.5
	draw_line(Vector2(bx, rule_y), Vector2(bx + bw, rule_y), accent, 1.0)

	for i in lines.size():
		var line: String = lines[i]
		if i == 0:
			draw_string(font, Vector2(bx + pad, by + pad + lh - 2.0),
				line, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, accent)
			continue
		# Aligned key/value columns: split a "KEY   VALUE" line on the first run
		# of >=2 spaces so the value right-aligns to the panel edge.
		var ly := by + pad + lh * (i + 1) - 2.0
		var sp_idx := line.find("  ")
		if sp_idx > 0:
			var key := line.substr(0, sp_idx).strip_edges(false, true)
			var val := line.substr(sp_idx).strip_edges(true, false)
			draw_string(font, Vector2(bx + pad, ly), key,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
			var vw := font.get_string_size(val, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			draw_string(font, Vector2(bx + bw - pad - vw, ly), val,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
		else:
			draw_string(font, Vector2(bx + pad, ly), line,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)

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
# Draw a context button (Part 6) — accent chrome when enabled (hover lightens
# the fill), dim chrome + disabled-hint label when not. Mirrors the JUMP/RETREAT
# button styling so the whole cluster reads uniformly.
func _draw_ctx_button(font: Font, rect: Rect2, label: String, hint: String,
		enabled: bool, hover: bool) -> void:
	# Disabled buttons keep their reason inline (the hint) so a gated action
	# reads "DOCK AT BASE" rather than just dimming. See UI.html § Components.
	if enabled:
		_draw_button_state(font, rect, label, hover, false)
	else:
		_draw_button_disabled(font, rect, label, hint)


# Shared BUTTON-STATE recipe (UI.html § Components):
#   idle   = C_PANEL fill + 1px C_HUD_BDR border
#   hover  = faint green fill + 1px C_ACCENT border
#   active = C_PANEL_HI fill + 3px C_ACCENT left stripe + 1.5px C_ACCENT border
# State is never signalled by alpha alone. `tint` recolours the active/idle
# accent (e.g. C_DANGER for RETREAT, C_PRIMARY) — defaults to C_ACCENT.
func _draw_button_state(font: Font, rect: Rect2, label: String,
		hover: bool, active: bool, size: int = 9,
		tint: Color = C_ACCENT) -> void:
	var bg: Color
	var bdr: Color
	var bw: float
	if active:
		bg = C_PANEL_HI
		bdr = tint
		bw = 1.5
	elif hover:
		bg = Color(0.05, 0.14, 0.09)
		bdr = tint
		bw = 1.0
	else:
		bg = C_PANEL
		bdr = C_HUD_BDR
		bw = 1.0
	draw_rect(rect, bg)
	if active:
		draw_rect(Rect2(rect.position.x, rect.position.y, 3.0, rect.size.y), tint)
	draw_rect(rect, bdr, false, bw)
	var lbl_w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	draw_string(font, Vector2(rect.position.x + (rect.size.x - lbl_w) * 0.5,
		rect.position.y + rect.size.y * 0.5 + size * 0.35),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, tint)


# Disabled button: darker fill + dim border + the reason hint in C_DIM, on a
# second line when the rect is tall enough to host one.
func _draw_button_disabled(font: Font, rect: Rect2, label: String,
		hint: String, size: int = 9) -> void:
	draw_rect(rect, Color(0.024, 0.043, 0.063))
	draw_rect(rect, Color(0.10, 0.16, 0.13), false, 1.0)
	if hint != "" and rect.size.y >= 26.0:
		var lw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
		draw_string(font, Vector2(rect.position.x + (rect.size.x - lw) * 0.5,
			rect.position.y + rect.size.y * 0.5 - 1.0),
			label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, C_DIM)
		var hw := font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 7).x
		draw_string(font, Vector2(rect.position.x + (rect.size.x - hw) * 0.5,
			rect.position.y + rect.size.y - 4.0),
			hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 7, Color(0.23, 0.31, 0.28))
	else:
		var lbl := hint if hint != "" else label
		var lbl_w := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
		draw_string(font, Vector2(rect.position.x + (rect.size.x - lbl_w) * 0.5,
			rect.position.y + rect.size.y * 0.5 + size * 0.35),
			lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, size, C_DIM)


func _draw_resbar(font: Font, x: float, y: float, label: String,
		pct: float, col: Color) -> void:
	# Compact resbar for the OPS cluster: [LABEL][60 × 8 track][pct%], ~120 px.
	draw_string(font, Vector2(x, y + 8), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
	var tx := x + 34.0
	_draw_resbar_track(tx, y + 1, 60, 8, pct, col)
	draw_string(font, Vector2(tx + 64, y + 8),
		"%d%%" % int(round(pct * 100.0)),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_TEXT)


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
		# Hover slice lifts toward C_SELECT (UI.html board 2); idle stays a
		# faint panel-green wedge.
		var fill: Color = Color(C_SELECT.r, C_SELECT.g, C_SELECT.b, 0.28) if hi \
			else Color(0.06, 0.22, 0.12, 0.55)
		draw_colored_polygon(pts, fill)
		pts.append(pts[0])
		draw_polyline(pts, C_SELECT if hi else C_ACCENT, 1.4 if hi else 1.0)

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
		var l_col: Color = C_SELECT if hi else C_FRIENDLY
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
	var cls_lbl: String = _hull_label(wing)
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

	# Travel jump points — small ring tinted by destination control color.
	for jp in _travel_jps:
		var jpos: Vector2 = jp["pos"]
		var jx := MM_X + (jpos.x / WORLD_W) * MM_W
		var jy := MM_Y + (jpos.y / WORLD_H) * MM_H
		var jcol: Color = _sector_control_color(int(jp["neighbor_idx"]))
		draw_arc(Vector2(jx, jy), 2.6, 0.0, TAU, 10,
			Color(jcol.r, jcol.g, jcol.b, 0.85), 0.8)

	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked:
			continue
		if _fog_hidden(unit):
			continue
		var mx := MM_X + (unit.position.x / WORLD_W) * MM_W
		var my := MM_Y + (unit.position.y / WORLD_H) * MM_H
		var col := _side_color(unit)
		if unit.is_primary_target:
			col = C_PRIMARY
		var r := 3.0 if unit.is_carrier else (2.5 if not unit.is_wing else 1.8)
		draw_circle(Vector2(mx, my), r, col)

	# Viewport rect on minimap. Top edge starts at y=44 to clear the 44 px top
	# bar; bottom stays at 648 to clear the 72 px docked-wing panel (720 - 72).
	var vt := s2w(Vector2(0, 44))
	var vb := s2w(Vector2(1280, 648))
	var vx  := MM_X + (vt.x / WORLD_W) * MM_W
	var vy  := MM_Y + (vt.y / WORLD_H) * MM_H
	var vw  := ((vb.x - vt.x) / WORLD_W) * MM_W
	var vh  := ((vb.y - vt.y) / WORLD_H) * MM_H
	draw_rect(Rect2(vx, vy, vw, vh), Color(1, 1, 1, 0.18), false, 0.8)

	# Corner reticle — two 1px C_ACCENT L-brackets framing the instrument.
	var br_len := 10.0
	draw_line(Vector2(MM_X, MM_Y + br_len), Vector2(MM_X, MM_Y), C_ACCENT, 1.0)
	draw_line(Vector2(MM_X, MM_Y), Vector2(MM_X + br_len, MM_Y), C_ACCENT, 1.0)
	draw_line(Vector2(MM_X + MM_W - br_len, MM_Y + MM_H),
		Vector2(MM_X + MM_W, MM_Y + MM_H), C_ACCENT, 1.0)
	draw_line(Vector2(MM_X + MM_W, MM_Y + MM_H),
		Vector2(MM_X + MM_W, MM_Y + MM_H - br_len), C_ACCENT, 1.0)

	# MAP header tab — filled C_PANEL_HI patch top-left with accent label.
	draw_rect(Rect2(MM_X, MM_Y, 40.0, 14.0), C_PANEL_HI)
	draw_string(font, Vector2(MM_X + 6.0, MM_Y + 11.0), "MAP",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_ACCENT)


# ---------------------------------------------------------------------------
# Queries
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Resupply
# ---------------------------------------------------------------------------

# Commander `pid`'s supply run in this sector, or an empty Dictionary.
func _resupply_run(pid: int) -> Dictionary:
	return _resupply_runs.get(pid, {})


func _can_call_resupply(pid: int = GameManager.local_peer_id) -> bool:
	# One call per commander per sector visit (reset on sector load).
	# Availability keys off the CURRENT sector, not a designated mission — a
	# supply run can reach the carrier whenever it's in friendly space or
	# adjacent to it. (Previously gated on the mission target sector, so it
	# never fired in an ambient friendly sector.)
	if _resupply_runs.has(pid):
		return false
	# Campaign-only: resupply draws on the strategic war state (a sector held
	# by the caller's side, or adjacent to one). v1 skirmish has no supply layer
	# (spec §8). The spawn key folds in the caller (_resupply_key), so two
	# commanders calling on the same tick get distinct lanes.
	if _mp_skirmish():
		return false
	if _current_sector_idx < 0 or _current_sector_idx >= WarStateManager.sectors.size():
		return false
	var held: int = _side_control(CampaignCmds.side_of(pid))
	var here: SectorData = WarStateManager.sectors[_current_sector_idx]
	if here.control == held:
		return true
	for adj: int in here.adjacent_indices:
		if (WarStateManager.sectors[adj] as SectorData).control == held:
			return true
	return false


# The SectorControl value that means "held by strategic side `side`" (0 the
# friendly side, 1 the enemy side).
func _side_control(side: int) -> int:
	return SectorData.SectorControl.ENEMY if side == 1 \
		else SectorData.SectorControl.FRIENDLY


# SimRandom key for commander `pid`'s resupply spawn on this tick. The caller
# is folded in only for a real peer id, so single-player (pid 0) keeps its
# historical key — and its historical lanes.
func _resupply_key(pid: int) -> int:
	if pid == 0:
		return SimRand.mix([_SALT_RESUPPLY, _sector_seed(), _sim_tick])
	return SimRand.mix([_SALT_RESUPPLY, _sector_seed(), _sim_tick, pid])


# Spawn commander `pid`'s supply transport (§11.9 hazard 3): stamped with the
# caller's owner id and side, so it steers to and docks with THAT commander's
# carrier (_carrier_for / the dock check in _sim_step) and refills THAT
# commander's stores.
func _call_resupply(pid: int = GameManager.local_peer_id) -> void:
	# Deterministic (Agent #5): the transport's entry lane was a bare
	# randf_range. CALL_RESUPPLY is a networked command, so the spawn must be a
	# pure function of already-synchronized state — the sim tick it executes on.
	var rs_key: int = _resupply_key(pid)
	var spawn_pos := Vector2(40.0,
		SimRand.randf_range_key(rs_key, WORLD_H * 0.25, WORLD_H * 0.75))

	# Spawn transport unit
	var owner_carrier: TUnit = _carrier_of(pid)
	var t := TUnit.new()
	t.id = _next_id; _next_id += 1
	t.team = owner_carrier.team if owner_carrier != null else 0
	t.faction = owner_carrier.faction if owner_carrier != null else 0
	t.owner_peer_id = pid
	t.unit_type = "transport"
	t.position = spawn_pos
	t.facing = 0.0
	t.hull = 1.0
	t.speed = 110.0
	t.accel = 80.0
	t.turn_rate = 1.0
	t.attack_power = 0.0
	t.defense = 0.30   # evasion — small unarmed transport, jinks under fire
	t.attack_range = 0.0
	t.detect_range = 200.0
	_units[t.id] = t
	_resupply_runs[pid] = {"transport": t.id, "done": false}
	_jump_in(spawn_pos)
	print("[Tactical] Resupply transport inbound.")

	_maybe_spawn_interceptor(spawn_pos, t.id, pid)


func _maybe_spawn_interceptor(spawn_pos: Vector2, transport_id: int,
		pid: int = 0) -> void:
	if _mission == null:
		return
	var target: SectorData = WarStateManager.sectors[_mission.target_sector_idx]
	if target.control != SectorData.SectorControl.CONTESTED:
		return
	# Deterministic (Agent #5): the whole interceptor roll — fire/no-fire, class,
	# offset, and the _new_enemy stat jitter — used global randf() plus an
	# rng.randomize(), making it the single most desync-prone spawn in the file.
	# All four now key off the same already-synchronized (sector, tick) tuple.
	# 0.55 spawn chance — the original was `if randf() > 0.55: return`, i.e. it
	# CONTINUED 55% of the time. Keep the probability on the continue side when
	# inverting the guard. (docs/tactical-ui.md § Resupply states 55%.)
	var ic_key: int = SimRand.mix([_resupply_key(pid), 1]) if pid != 0 \
		else SimRand.mix([_SALT_RESUPPLY, _sector_seed(), _sim_tick, 1])
	if not SimRand.chance(ic_key, 0.55):
		return

	var itype := "frigate" if SimRand.chance(SimRand.mix([ic_key, 2]), 0.6) \
		else "destroyer"
	var offset := Vector2(
		SimRand.randf_range_key(SimRand.mix([ic_key, 3]), -80.0, 80.0),
		SimRand.randf_range_key(SimRand.mix([ic_key, 4]), -80.0, 80.0))
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([ic_key, 5])
	var interceptor := _new_enemy(itype, spawn_pos + offset, rng)
	interceptor.ai_state = "pursue"
	interceptor.target_id = transport_id
	_jump_in(spawn_pos + offset)
	print("[Tactical] Interceptor launched: %s" % itype)


# Commander `pid`'s transport docked: refill THAT commander's stores (flat fields
# for the local commander, its PlayerState otherwise). The status line is local
# feedback for the local commander only.
func _do_resupply(pid: int) -> void:
	var run: Dictionary = _resupply_runs.get(pid, {})
	run["done"] = true
	_resupply_runs[pid] = run
	var cmdr: Object = CampaignCmds.commander(pid)
	if cmdr != null:
		GameManager.resupply_for(pid,
			1.0 - float(cmdr.fuel),
			1.0 - float(cmdr.rockets),
			1.0 - float(cmdr.torpedoes),
			1.0 - float(cmdr.munitions))
	var tid: int = int(run.get("transport", -1))
	if tid in _units:
		_units.erase(tid)
	run["transport"] = -1
	if pid == GameManager.local_peer_id:
		_resupply_msg     = "RESUPPLY COMPLETE"
		_resupply_msg_ttl = 3.0
	print("[Tactical] Resupply complete — all resources restored.")


# ---------------------------------------------------------------------------
# Command layer (multiplayer Phase 0 seam)
#
# Every state-MUTATING player action is expressed as a CommandData and routed
# through submit_command() → _apply_command(). Local-only actions (selection,
# camera, zoom, inspect, rosette, hover) stay direct in _input. See
# scripts/net/CommandData.gd and specs/multiplayer-plan.md §2.
# ---------------------------------------------------------------------------

# Single entry point for all state-mutating player actions. In single-player
# (no net session) it applies immediately. Under a live lockstep match the engine
# stamps peer+exec_tick, broadcasts the command, and applies it on the scheduled
# tick on every client (via apply_command_external) — never inline here.
func submit_command(cmd) -> void:
	# Route by the issuing view's sector (§11.3): the driver hands the command
	# to the instance for cmd.sector_idx, or drops it if that sector is gone.
	if int(cmd.sector_idx) < 0:
		cmd.sector_idx = _current_sector_idx
	if _lockstep != null and _lockstep.active:
		_lockstep.submit(cmd)
	else:
		_apply_command(cmd)


# LockstepEngine apply entry — runs a remote/scheduled command's mutation on the
# tick the engine has confirmed for it. Routes through the single _apply_command
# mutation path so all clients reach identical state. (Agent #2 hook.)
func apply_command_external(cmd) -> void:
	_apply_command(cmd)


# Advance exactly ONE GLOBAL tick: every live sector instance (this one
# included) in sector order, then the strategic round when due. Delegates to the
# sector driver, so calling it on any instance steps them all — the entry point
# tests and tools use to drive a mounted view by hand. (The lockstep engine is
# handed the driver itself; see _process.)
func sim_step_once() -> void:
	_get_driver().sim_step_once()


# The sector driver this instance is stepped by. The first instance to need one
# creates it and becomes its host (see SectorSimDriver).
func _get_driver():
	if _driver == null:
		_driver = SectorSimDriverScript.new(self)
	return _driver


# Mark this instance as a hidden live sector (or the visible one). Feedback-only:
# hides the canvas and silences notifs / overlays / war-tick chips; sound is
# muted by the driver while it steps. Input and process are the driver's call.
func set_hidden_instance(hidden: bool) -> void:
	_hidden = hidden
	visible = not hidden


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _driver != null:
		_driver.on_instance_deleted(self)


# Deterministic hash over the canonical sim state, exchanged every
# STATE_HASH_INTERVAL ticks to catch desync. Folds the sim clocks (_sim_tick,
# quantized _mission_time, the unit-id counter), then for every unit SORTED by
# id: identity (id, team), pose (rounded position, hull ×1000, facing ×1000),
# the in-system-jump channel, craft_idx, the ORDER/TARGET/DOCK state machine,
# ordnance counters, a per-hardpoint reload summary, ability charges and
# ability windows; then the projectile-id counter and every projectile in list
# order (pid, kind, target, rounded position).
#
# The selection rule — the thing to keep in mind when adding a field here:
#   • Fold state that gates a DISCRETE FUTURE EVENT (a relaunch, a salvo, a
#     wave spawn, a target switch). Those diverge silently; the mismatch only
#     reaches position/hull hundreds of ticks later, where it no longer points
#     at the cause.
#   • Don't bother folding state that feeds CONTINUOUS MOTION (velocity,
#     speed_mul, turn_rate, patrol_angle). Position already catches those on
#     the next tick or two, at a fraction of the cost.
#   • NEVER fold per-client state. Excluded for that reason: `stance_cursor`
#     (the [V] round-robin cursor, advanced locally in _input, not by the
#     STANCE_TOGGLE command), the lazy memos `capital_cached` /
#     `bs_threat_cache_*` / `pcc_cache_*` (derived values whose fill TIMING is
#     a caller-order detail, including any future render caller), `trail`,
#     `focus_pulse_until` (a one-frame render tell) and `dock_total` (read only
#     by the rearm progress bar). Folding any of those turns a correct match
#     into a reported desync — the one mistake here that is actively harmful.
# Spawn-time constants (unit_type, wing_idx, roster_idx, owner_peer_id, perks,
# max_* magazines, is_* role flags) are left out as well: they cannot drift
# without the spawn itself having drifted, which the id/pose fold catches on
# the same tick.
#
# Cheap rolling fold via SimRandom.mix. All clients running the identical sim
# must produce the identical value. (Agent #2 hook.)
func compute_state_hash() -> int:
	var ids: Array = _units.keys()
	ids.sort()
	# Quantize facing to 1/1000 rad brackets so float jitter below sim relevance
	# doesn't trip a false desync, mirroring the position/hull quantization.
	# _mission_time is folded because it is NOT derivable from _sim_tick (it
	# restarts at 0 on sector arrival), and every `*_until > _mission_time` gate
	# in the sim reads it; _next_id catches a spawn/despawn pair that leaves the
	# surviving id set identical.
	var h: int = SimRand.mix([
		_sim_tick, int(round(_mission_time * 100.0)), _next_id, ids.size()])
	for uid: int in ids:
		var u: TUnit = _units[uid] as TUnit
		if u == null:
			continue
		h = SimRand.mix([
			h,
			u.id,
			u.team,
			int(round(u.position.x)),
			int(round(u.position.y)),
			int(round(u.hull * 1000.0)),
			int(round(u.facing * 1000.0)),
			# Carrier in-system jump channel / cooldown (Agent #6) are sim state:
			# a client that disagrees about when a fleet teleports has desynced
			# even while every position still matches, so they must be hashed.
			int(round(u.insys_jump_remaining * 100.0)),
			int(round(u.insys_jump_cooldown * 100.0)),
			# craft_idx picks which branch of the wing state machine a craft
			# runs (_move_friendly / _move_enemy) and gates every passive
			# ability, and _wing_leader PROMOTES it in place. Any caller that
			# promotes off a per-client path — a draw pass, an input handler —
			# advances one client's sim a tick early. Unhashed, that surfaces
			# several ticks later as an unexplained position mismatch; hashed,
			# the harness points at the tick it happened.
			int(u.craft_idx),
			# Order / target / AI branch. `order` picks the _move_friendly
			# branch, `ai_state` the _move_enemy one, and the two target ids are
			# what every weapon and steering decision keys off. A dropped
			# SET_ORDER command or a target picked from a differently-ordered
			# candidate list is invisible for as long as both choices happen to
			# steer the same way.
			int(u.order),
			u.target_id,
			u.strike_target_id,
			u.ai_state.hash(),
			# Dock / rearm. A docked craft is out of the sim entirely, and
			# dock_timer decides the exact tick it comes back — a one-tick
			# disagreement there puts a whole wing in a different place later.
			# 1/100 s: a sim step is 1/30 s ≈ 3.3 brackets, so a real one-tick
			# gap is unmistakable while identical arithmetic never straddles one.
			1 if u.docked else 0,
			int(round(u.dock_timer * 100.0)),
			# Magazines. Already ints — no quantization needed. A client that
			# thinks a bomber still has a torpedo keeps firing one that the
			# others have spent.
			u.missiles,
			u.ammo,
			u.torpedoes,
			# Kill attribution feeds pilot XP at debrief, i.e. PERSISTENT
			# campaign state that never shows up in any position.
			u.kills,
			_weapon_cd_fold(u),
			_ability_charge_fold(u),
			_ability_state_fold(u),
			# Enemy carrier wave scheduling. The spawn itself changes ids.size()
			# and so trips the hash anyway — folding the countdown moves the
			# failure back to the tick the countdown diverged.
			int(round(u.launch_cooldown * 100.0)),
		])
		# Faction and per-unit trait state. Folded only when there is any, so an
		# all-Federation game adds no faction fold to the unit loop.
		if u.faction != 0 or not u.fstate.is_empty():
			h = SimRand.mix([h, u.faction, _fstate_hash(u.fstate)])
		# Queued movement orders. Only the head waypoint steers this tick, so a
		# divergent QUEUE stays invisible until the head is consumed — seconds
		# later. Guarded: the units that carry no waypoint pay nothing.
		if not u.waypoints.is_empty():
			var wp0: Vector2 = u.waypoints[0]
			h = SimRand.mix([
				h, u.waypoints.size(), int(round(wp0.x)), int(round(wp0.y))])
		# Per-wing stance toggles (AUTO-SALVO / AUTO-SIEGE / …). Set only by the
		# STANCE_TOGGLE command, so a dropped one is real sim divergence that
		# would otherwise only show the next time the gated ability declines to
		# fire. Guarded — the dict is empty until the player toggles something.
		if not u.stance.is_empty():
			h = SimRand.mix([h, _fstate_hash(u.stance)])
	# Projectiles in flight are sim state too: a missile, torpedo or bolt that
	# disagrees between peers decides later damage. Folded in list order (the
	# list is built and pruned identically on every peer), position rounded to
	# whole px like the units.
	h = SimRand.mix([h, _proj_next_id, _projectiles.size()])
	for p: Dictionary in _projectiles:
		var ppos: Vector2 = p["pos"]
		h = SimRand.mix([
			h,
			int(p["pid"]),
			String(p["kind"]).hash(),
			int(p["target_id"]),
			int(round(ppos.x)),
			int(round(ppos.y)),
		])
	return h


# Per-hardpoint reload state, summarised into ONE integer. A unit carries up to
# ~8 hardpoints and compute_state_hash runs over every unit, so folding each
# hardpoint as its own SimRand.mix part would triple the cost of the unit loop
# for no extra signal — the sum below already changes whenever any single
# cooldown does. Weighted by (slot + 1) so two hardpoints swapping cooldowns
# cannot cancel out, and seeded with the hardpoint count so a missing slot shows.
# Quantized to 1/100 s: a sim step is 1/30 s ≈ 3.3 brackets wide, so a genuine
# one-tick disagreement spans several brackets while identical arithmetic on two
# clients never lands on opposite sides of one.
func _weapon_cd_fold(u: TUnit) -> int:
	var ws: Array = u.weapons
	var acc: int = ws.size()
	for i in ws.size():
		var w: Dictionary = ws[i]
		acc += (i + 1) * int(round(float(w.get("cd", 0.0)) * 100.0))
	return acc


# One-shot ability charges packed into a single integer — nine counters, each
# 0..3 in practice, 3 bits apiece (27 bits total, well inside a 64-bit int).
# A charge one client has already spent is invisible in position and hull until
# the ability next tries to fire, which can be a whole sortie later.
func _ability_charge_fold(u: TUnit) -> int:
	return (u.ping_charges & 7) \
		| ((u.dive_charges & 7) << 3) \
		| ((u.salvo_charges & 7) << 6) \
		| ((u.flak_charges & 7) << 9) \
		| ((u.splits_charges & 7) << 12) \
		| ((u.cloak_charges & 7) << 15) \
		| ((u.surge_charges & 7) << 18) \
		| ((u.siege_charges & 7) << 21) \
		| ((u.pd_bubble_charges & 7) << 24)


# Ability WINDOWS and one-shot LATCHES packed into a single integer. Deliberately
# folds "is it active right now", not the raw `*_until` stamps: the stamps are
# floats that would each need their own quantized part (16+ extra mix calls per
# unit), while the bit is exactly the thing the sim branches on — whether this
# craft is cloaked, sieging, boosting, panicking or egressing this tick. The
# latches (strike_*, phantom_veil_used, …) decide mission OUTCOME tiers and are
# otherwise unobservable until the debrief.
func _ability_state_fold(u: TUnit) -> int:
	var t: float = _mission_time
	var b: int = 0
	if u.cloak_until > t:                b |= 1 << 0
	if u.cloak_decloak_until > t:        b |= 1 << 1
	if u.dive_until > t:                 b |= 1 << 2
	if u.extend_until > t:               b |= 1 << 3
	if u.splits_until > t:               b |= 1 << 4
	if u.splits_cooldown_until > t:      b |= 1 << 5
	if u.surge_until > t:                b |= 1 << 6
	if u.siege_until > t:                b |= 1 << 7
	if u.broadside_until > t:            b |= 1 << 8
	if u.pd_bubble_until > t:            b |= 1 << 9
	if u.panic_until > t:                b |= 1 << 10
	if u.jump_out_until > t:             b |= 1 << 11
	if u.lost_contact_until > t:         b |= 1 << 12
	if u.formation_compress_until > t:   b |= 1 << 13
	if u.bomber_egress_until > t:        b |= 1 << 14
	if u.hf_dive_armed:                  b |= 1 << 15
	if u.strike_runner:                  b |= 1 << 16
	if u.strike_crippled:                b |= 1 << 17
	if u.strike_armed_runner:            b |= 1 << 18
	if u.strike_repair_armed:            b |= 1 << 19
	if u.phantom_veil_used:              b |= 1 << 20
	if u.jump_out_threshold_triggered:   b |= 1 << 21
	if u.perk_veteran_crew_used:         b |= 1 << 22
	if u.first_wave_fired:               b |= 1 << 23
	return b | ((u.bomber_run_phase & 3) << 24)


# Order-independent-by-construction fold of a unit's trait state: keys sorted,
# floats quantized to 1/1000 like the rest of the state hash.
func _fstate_hash(fstate: Dictionary) -> int:
	if fstate.is_empty():
		return 0
	var keys: Array = fstate.keys()
	keys.sort()
	var h: int = keys.size()
	for k in keys:
		var v: Variant = fstate[k]
		var q: int = 0
		if v is bool:
			q = 1 if v else 0
		elif v is int:
			q = v
		elif v is float:
			q = int(round(float(v) * 1000.0))
		else:
			q = String(str(v)).hash()
		h = SimRand.mix([h, String(k).hash(), q])
	return h


# Executes a command's mutation. MUST be the only place these mutations happen,
# so all clients running the same command sequence reach identical state.
func _apply_command(cmd) -> void:
	var K := CommandDataScript.Kind

	# Resupply has no target unit — handle before the unit lookup/gate.
	if cmd.kind == K.CALL_RESUPPLY:
		if _can_call_resupply(cmd.peer_id):
			_call_resupply(cmd.peer_id)
		queue_redraw()
		return

	# Campaign-surface commands (spec §11.5) carry no unit either. They act on
	# the commander named by cmd.peer_id — GameManager's flat fields for the
	# local commander, its PlayerState for anyone else — never implicitly on
	# "the local player".
	if CampaignCmds.handles(cmd.kind):
		# DESIGNATE is a strategic-map pick, valid anywhere; every other
		# campaign surface is a base service.
		if cmd.kind == K.DESIGNATE_MISSION or _base_service_allowed(cmd.peer_id):
			CampaignCmds.apply(cmd, cmd.peer_id, _sim_tick)
		queue_redraw()
		return
	if cmd.kind == K.LOADOUT_COMMIT:
		if _base_service_allowed(cmd.peer_id):
			_reconcile_wings_to_loadout(cmd.peer_id)
		queue_redraw()
		return
	if cmd.kind == K.DRYDOCK_REPAIR:
		if _base_service_allowed(cmd.peer_id):
			_commit_drydock(cmd.peer_id, cmd.f0)
		queue_redraw()
		return

	var unit: TUnit = _units.get(cmd.unit_id) as TUnit
	if unit == null:
		return

	# Ownership gate — skipped for local/single-player (peer_id 0). A networked
	# command may only act on a unit the issuing peer owns.
	if cmd.peer_id != 0 and unit.owner_peer_id != cmd.peer_id:
		return

	match cmd.kind:
		K.SET_ORDER:
			_assign_order(unit, cmd.i0)
		K.SET_STRIKE_TARGET:
			unit.waypoints.clear()
			unit.order = WingOrder.STRIKE
			unit.strike_target_id = cmd.i0
		K.ADD_WAYPOINT:
			unit.waypoints.append(cmd.v0)
			if unit.is_wing:
				unit.order = WingOrder.WAYPOINT
		K.CLEAR_WAYPOINTS:
			unit.waypoints.clear()
			if unit.is_wing and unit.order == WingOrder.WAYPOINT:
				unit.order = WingOrder.ESCORT
		K.DELETE_WAYPOINT:
			if cmd.i0 >= 0 and cmd.i0 < unit.waypoints.size():
				unit.waypoints.remove_at(cmd.i0)
				# Preserve legacy behavior: a wing whose last waypoint is removed
				# drops back to ESCORT (matches the old _try_delete_waypoint).
				if unit.is_wing and unit.waypoints.is_empty() \
						and unit.order == WingOrder.WAYPOINT:
					unit.order = WingOrder.ESCORT
		K.STANCE_TOGGLE:
			_stance_toggle(unit, cmd.s0)
		K.LAUNCH_WING:
			if unit.is_wing and unit.docked:
				_launch_wing(unit)
		K.CARRIER_JUMP:
			_begin_insys_jump(unit, cmd.v0)
		K.TRAVEL_JUMP:
			_apply_travel_jump(unit, cmd.i0)
	queue_redraw()


# ---------------------------------------------------------------------------
# Carrier In-System Jump (Agent #6) — replaces the removed time-acceleration
# control. See the constant block near CARRIER_INSYS_JUMP_CHANNEL for the model.
# ---------------------------------------------------------------------------

# Clamp a requested destination onto the ability's reach. Pure function of two
# world points — identical on every client, so it is safe to call BEFORE the
# command is submitted (the clamped value is what travels on the wire).
func _clamp_insys_jump_dest(src: Vector2, dest: Vector2) -> Vector2:
	var d: Vector2 = dest - src
	var l: float = d.length()
	if l <= CARRIER_INSYS_JUMP_RANGE or l <= 0.001:
		return Vector2(clampf(dest.x, 0.0, WORLD_W), clampf(dest.y, 0.0, WORLD_H))
	var reached: Vector2 = src + d / l * CARRIER_INSYS_JUMP_RANGE
	return Vector2(clampf(reached.x, 0.0, WORLD_W), clampf(reached.y, 0.0, WORLD_H))


# CARRIER_JUMP command handler. Starts the uninterruptible channel on the issuing
# peer's carrier. Runs inside _apply_command, so it executes on the SAME sim tick
# on every client. Rejected (silently, like every other command gate) if the unit
# is not a live carrier, is already channeling, or is on cooldown.
func _begin_insys_jump(unit, dest: Vector2) -> void:
	var u: TUnit = unit as TUnit
	if u == null or not u.is_carrier or u.hull <= 0.0:
		return
	if u.insys_jump_remaining > 0.0 or u.insys_jump_cooldown > 0.0:
		return
	u.insys_jump_remaining = CARRIER_INSYS_JUMP_CHANNEL
	u.insys_jump_dest = _clamp_insys_jump_dest(u.position, dest)
	# Readability: the channel is visible to everyone (charge ring + chip), so the
	# notification is not an information leak — it is the telegraph.
	# Local-only cue + chip (Agent #8). The enemy's charge ring is the telegraph
	# everyone sees; the audio confirm belongs to the player who pressed it.
	if u.id == _carrier_id:
		_notif("IN-SYSTEM JUMP CHARGING — %ds" % int(CARRIER_INSYS_JUMP_CHANNEL), 3.0)
		SoundManager.jump_tone()


# Per-tick channel + cooldown advance for every carrier. Called from _sim_step so
# it only ever runs in whole SIM_DT steps (lockstep requirement). A carrier that
# dies mid-channel is the ONLY cancel — handled here by the hull test rather than
# in _apply_damage so the rule lives next to the timer it governs.
func _tick_insys_jumps(delta: float) -> void:
	for u: TUnit in _units.values():
		if not u.is_carrier:
			continue
		if u.insys_jump_cooldown > 0.0:
			u.insys_jump_cooldown = maxf(0.0, u.insys_jump_cooldown - delta)
		if u.insys_jump_remaining <= 0.0:
			continue
		if u.hull <= 0.0:
			# Death is the only cancel. No cooldown is charged — the carrier is gone.
			u.insys_jump_remaining = -1.0
			continue
		u.insys_jump_remaining -= delta
		if u.insys_jump_remaining <= 0.0:
			u.insys_jump_remaining = -1.0
			_resolve_insys_jump(u)


# Teleport the carrier and EVERY unit it owns (wings / escorts, airborne or
# docked) to the destination, preserving each unit's offset relative to the
# carrier so the fleet rematerialises in formation. Offsets beyond
# CARRIER_INSYS_JUMP_GATHER are collapsed onto that ring — a wing that was
# halfway across the map arrives with the fleet instead of an equal distance from
# the destination.
func _resolve_insys_jump(carrier: TUnit) -> void:
	var src: Vector2 = carrier.position
	var dest: Vector2 = carrier.insys_jump_dest
	spawn_jump_fx(src, "departure")

	for u: TUnit in _units.values():
		if u.hull <= 0.0:
			continue
		if u.id != carrier.id and not _jumps_with_carrier(u, carrier):
			continue
		var off: Vector2 = u.position - src
		var l: float = off.length()
		if l > CARRIER_INSYS_JUMP_GATHER:
			off = off / l * CARRIER_INSYS_JUMP_GATHER
		u.position = Vector2(
			clampf(dest.x + off.x, 0.0, WORLD_W),
			clampf(dest.y + off.y, 0.0, WORLD_H))
		# Momentum does not survive a hyperspace hop; the trail would otherwise
		# draw a map-long streak between origin and destination.
		u.velocity = Vector2.ZERO
		u.clear_trail()

	carrier.insys_jump_cooldown = CARRIER_INSYS_JUMP_COOLDOWN
	spawn_jump_fx(dest, "arrival")
	if carrier.id == _carrier_id:
		cam_pos = dest
		_notif("IN-SYSTEM JUMP COMPLETE", 2.5)


# Does this unit ride along on its carrier's in-system jump? Everything the same
# peer owns on the same side: wings, escort capitals, docked craft. NPC allies and
# mission props stay put — the ability redeploys YOUR fleet, not the sector.
func _jumps_with_carrier(u: TUnit, carrier: TUnit) -> bool:
	if u.team != carrier.team or u.owner_peer_id != carrier.owner_peer_id:
		return false
	return u.is_wing or u.is_carrier


# ---------------------------------------------------------------------------

func _assign_order(unit: TUnit, order: int) -> void:
	# Orders always run on the leader; followers fly formation around it.
	var lead: TUnit = _resolve_to_leader(unit)
	if lead == null:
		return
	unit = lead
	# Order-confirmation cue is LOCAL feedback, not sim state (Agent #8). Under
	# lockstep every client replays every peer's commands, so an ungated cue
	# would chirp whenever a teammate or opponent gave an order. Sim-identical
	# either way — only the speaker differs.
	if _is_local_unit(unit):
		SoundManager.wing_order()
	unit.waypoints.clear()
	unit.order = order
	match order:
		WingOrder.STRIKE:
			unit.strike_target_id = _primary_id
		WingOrder.PATROL:
			unit.patrol_center = unit.position
			# Deterministic (Agent #3): _assign_order is reachable through the
			# networked command path (SET_ORDER), so a replayed remote PATROL must
			# pick the same start angle on every peer. Key on the sim tick + unit id.
			unit.patrol_angle  = SimRand.randf_key(
				SimRand.mix([_sim_tick, unit.id, _SALT_PATROL_ANGLE])) * TAU
		WingOrder.RECALL:
			unit.strike_target_id = -1
		WingOrder.RECON:
			unit.patrol_center = unit.position
			unit.patrol_angle  = SimRand.randf_key(
				SimRand.mix([_sim_tick, unit.id, _SALT_PATROL_ANGLE])) * TAU


func _consume_carrier_ammo_on_dock(wing: TUnit) -> void:
	if wing.max_missiles == 0 and wing.max_ammo == 0 and wing.max_torpedoes == 0:
		return   # capital ship or shuttle — no carrier stores consumed
	var m_frac := float(wing.max_missiles  - wing.missiles)  / float(maxi(wing.max_missiles,  1))
	var a_frac := float(wing.max_ammo      - wing.ammo)      / float(maxi(wing.max_ammo,      1))
	var t_frac := float(wing.max_torpedoes - wing.torpedoes) / float(maxi(wing.max_torpedoes, 1))
	# Charge the wing's OWNER (Agent #8) — in a networked match each player burns
	# their own stores. Routes back to the flat GameManager path for the local
	# peer, so single-player is unchanged.
	GameManager.consume_resources_for(
		wing.owner_peer_id,
		Weapons.FUEL_COST_RTB,
		m_frac * Weapons.RELOAD_ROCKETS,
		t_frac * Weapons.RELOAD_TORPS,
		a_frac * Weapons.RELOAD_MUNITIONS
	)


func _nearest_enemy_to_carrier(carrier: TUnit, max_range: float) -> TUnit:
	if carrier.team == 0:
		return _bucket_nearest(carrier.position, 1, max_range, true)
	# A team-1 commander's carrier (PvP / bot): nearest team-0 unit its side
	# sees. _bucket_nearest's fog filter only knows team 0's view.
	var best: TUnit = null
	var best_d2 := INF
	var seen: Dictionary = _vis_set_for(carrier.team)
	for u: TUnit in _bucket_unit_candidates(carrier.position, 0, max_range):
		if not seen.has(u.id):
			continue
		var d2 := carrier.position.distance_squared_to(u.position)
		if d2 < best_d2:
			best_d2 = d2
			best = u
	return best


# Nearest opponent visible to `team` (default 0 — the single-player player
# side). Walks the per-side visible array rather than every unit in the sim:
# this is called per craft per tick, so an O(all units) scan here cost ~10k
# iterations a tick at match scale.
func _nearest_visible_enemy(from: Vector2, prefer_types: Array,
		team: int = 0) -> TUnit:
	var best: TUnit = null
	var best_d2 := INF
	for u: TUnit in _vis_units_for(team):
		if prefer_types.size() > 0 and not prefer_types.has(u.unit_type):
			continue
		var d2 := from.distance_squared_to(u.position)
		if d2 < best_d2:
			best_d2 = d2
			best = u
	return best


func _nearest_last_known_pos(from: Vector2, team: int, prefer_types: Array) -> Vector2:
	var best_pos := Vector2.ZERO
	var best_d2  := INF
	var mem: Dictionary = _last_known_for(team)
	for id: int in mem:
		var u: TUnit = _units.get(id) as TUnit
		if u != null and u.hull <= 0.0:
			continue
		var lk: Dictionary = mem[id]
		if prefer_types.size() > 0 and not prefer_types.has(lk["type"] as String):
			continue
		var lp: Vector2 = lk["pos"] as Vector2
		var d2 := from.distance_squared_to(lp)
		if d2 < best_d2:
			best_d2 = d2
			best_pos = lp
	return best_pos


func _nearest_enemy_to_pos(from: Vector2, max_dist: float) -> TUnit:
	# Mirror of _nearest_friendly_in_range for team-0 NPC capitals — finds the
	# closest live team-1 unit within range. Ignores fog (NPC capitals don't
	# share the player's sensor restrictions).
	return _bucket_nearest(from, 1, max_dist, false)


func _nearest_team_unit(from: Vector2, team: int) -> TUnit:
	# Closest live undocked unit on the given team (no range cap) — used by
	# the hunter ai_state to vector toward the player. Walks the per-tick team
	# roster (_team_roster) instead of all of _units; same _units order and the
	# same strict-< first-minimum, so the pick is identical.
	var best: TUnit = null
	var best_d2 := INF
	for u: TUnit in _team_roster(team):
		if u.hull <= 0.0 or u.docked:
			continue
		var d2 := from.distance_squared_to(u.position)
		if d2 < best_d2:
			best_d2 = d2
			best = u
	return best


# Every unit of `team` in _units iteration order, rebuilt lazily once per tick.
# hull / docked / position are NOT snapshotted — callers read them live — so
# only membership and order are cached. The key also carries _units.size() and
# _next_id: any spawn (fresh id) or erase in between rebuilds it, so the list
# always matches what a fresh `_units.values()` walk would visit. team is only
# written at spawn, before a unit enters _units.
var _team_roster_cache: Array = [[], []]
var _team_roster_key: Array = [Vector3i(-1, -1, -1), Vector3i(-1, -1, -1)]

func _team_roster(team: int) -> Array:
	var key := Vector3i(_sim_tick, _units.size(), _next_id)
	if _team_roster_key[team] != key:
		var arr: Array = []
		for u: TUnit in _units.values():
			if u.team == team:
				arr.append(u)
		_team_roster_cache[team] = arr
		_team_roster_key[team] = key
	return _team_roster_cache[team]


func _scan_nodes_centroid() -> Vector2:
	if _scan_nodes.is_empty():
		return Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
	var sum := Vector2.ZERO
	for node in _scan_nodes:
		sum += node["center"] as Vector2
	return sum / float(_scan_nodes.size())


func _nodes_done() -> int:
	var n := 0
	for node in _scan_nodes:
		if node["done"]:
			n += 1
	return n


# RECON node reveal pass — runs every frame while scan is active. Hidden nodes
# are surfaced by any of:
#   1. Any friendly unit physically entering the node's scan radius (touch).
#   2. A friendly sensor lead (detect_range > 700 — Scout 1000 / Stealth Fighter
#      800) crossing within its detect_range of the node.
#   3. An Active Ping ring whose centre is within PING_RADIUS of the node.
# Reveal is permanent; once revealed, the small "?" cleared and the standard
# scan-zone overlay draws.
const SCAN_REVEAL_DETECT_THRESHOLD := 700.0
# Sensor leads (Scout / Stealth Fighter) surface nodes from this range — wider
# than their raw detect_range so the now-further-apart (ring 2400) nodes stay
# findable by sweeping a lead near them.
const SCAN_REVEAL_DETECT_RADIUS := 1400.0


func _update_scan_node_reveals() -> void:
	if _scan_nodes.is_empty():
		return
	for node in _scan_nodes:
		if bool(node.get("revealed", false)):
			continue
		var npos: Vector2 = node["center"]
		var nradius: float = float(node.get("radius", SCAN_NODE_RADIUS))
		var found := false
		# Reveal triggers, in priority order:
		#   1. Any friendly unit physically touching the node (within scan radius).
		#   2. A sensor lead with detect_range > 700 (Scout / Stealth Fighter).
		for u: TUnit in _units.values():
			if u.team != 0 or u.hull <= 0.0 or u.docked:
				continue
			var d: float = u.position.distance_to(npos)
			if d <= nradius:
				found = true
				break
			if u.detect_range > SCAN_REVEAL_DETECT_THRESHOLD \
					and d <= maxf(u.detect_range, SCAN_REVEAL_DETECT_RADIUS):
				found = true
				break
		# Active Ping reveal — any live ping whose centre is within PING_RADIUS
		# of the node force-reveals it permanently.
		if not found and not _pings.is_empty():
			var pr2: float = PING_RADIUS * PING_RADIUS
			for ping: Dictionary in _pings:
				var ppos: Vector2 = ping["pos"]
				if ppos.distance_squared_to(npos) <= pr2:
					found = true
					break
		if found:
			node["revealed"] = true
			_notif("NODE LOCATED", 2.0)


func _nearest_friendly_in_range(from: Vector2, max_dist: float) -> TUnit:
	return _bucket_nearest(from, 0, max_dist, false)


# The pick radius follows each hull's drawn size (_unit_pick_px).
func _unit_at(world_pos: Vector2, team: int) -> TUnit:
	for u: TUnit in _units.values():
		if u.team != team or u.hull <= 0.0 or u.docked:
			continue
		var hit_r: float = _unit_pick_px(u) / cam_zoom
		if u.position.distance_squared_to(world_pos) <= hit_r * hit_r:
			return u
	return null


# ---------------------------------------------------------------------------
# Utilities
# ---------------------------------------------------------------------------

func w2s(world_pos: Vector2) -> Vector2:
	return (world_pos - cam_pos) * cam_zoom + Vector2(HALF_W, HALF_H)


func s2w(screen_pos: Vector2) -> Vector2:
	return (screen_pos - Vector2(HALF_W, HALF_H)) / cam_zoom + cam_pos


func _minimap_rect() -> Rect2:
	return Rect2(MM_X, MM_Y, MM_W, MM_H)


func _minimap_to_world(p: Vector2) -> Vector2:
	var wx: float = clampf((p.x - MM_X) / MM_W * WORLD_W, 0.0, WORLD_W)
	var wy: float = clampf((p.y - MM_Y) / MM_H * WORLD_H, 0.0, WORLD_H)
	return Vector2(wx, wy)


func _on_screen(sp: Vector2, margin: float) -> bool:
	return sp.x > -margin and sp.x < 1280.0 + margin \
		and sp.y > -margin and sp.y < 720.0 + margin


# Render cull margin (px) for shots: head sprite, trail and launch flash.
const PROJ_CULL_MARGIN: float = 48.0

# True when the screen segment a-b cannot touch the (margin-grown) viewport:
# both ends lie past the same edge. Conservative — never drops a crossing beam.
func _segment_off_screen(a: Vector2, b: Vector2, margin: float) -> bool:
	return (a.x < -margin and b.x < -margin) or (a.y < -margin and b.y < -margin) \
		or (a.x > 1280.0 + margin and b.x > 1280.0 + margin) \
		or (a.y > 720.0 + margin and b.y > 720.0 + margin)


# The nearest unit whose pick radius (_unit_pick_px) holds the point.
func _unit_at_any_team(world_pos: Vector2) -> TUnit:
	var best: TUnit = null
	var best_d: float = INF
	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked:
			continue
		if _fog_hidden(unit):
			continue
		var d: float = world_pos.distance_to(unit.position)
		if d < best_d and d <= _unit_pick_px(unit) / cam_zoom:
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

# Deterministic RandomNumberGenerator for anything built per sector-load
# (mission layouts, hazards, garrisons, jump points). Seeded from the sector
# index + the match seed + a per-purpose salt, so every lockstep peer builds the
# identical battlefield and a replay of the same sector is stable. Replaces the
# rng.randomize() calls these builders used to make — see
# specs/multiplayer-plan.md §3. (Agent #5 / #7.)
func _sector_rng(salt: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), salt])
	return rng


# The per-sector seed every builder derives from: the sector being loaded, mixed
# with the match seed so two matches on the same map still differ.
func _sector_seed() -> int:
	var tgt: int = _mission.target_sector_idx if _mission != null else _current_sector_idx
	# WarStateManager.campaign_seed is what gives single-player its per-campaign
	# variety: without it every campaign would lay the identical hazard field,
	# SWEEP pack and DEFEND wave pattern in sector N, because match_seed is 0
	# outside a networked match. Both seeds are already shared by every peer
	# (NetManager.start_match seeds the campaign from match_seed), so folding
	# both in costs no determinism.
	return SimRand.mix([_SALT_MISSION_BUILD, NetManager.match_seed,
		WarStateManager.campaign_seed, tgt, _current_sector_idx])


func _setup_jump_points() -> void:
	# 2–3 jump points on the right (enemy) edge — used by ambient stealth
	# encounters. DEFEND waves no longer read these: their origins are
	# bastion-relative (see _spawn_next_wave / _defend_bastion_pos).
	# Deterministic (Agent #5): was a bare randi_range, which gave every client a
	# different set of ambient encounter anchors.
	var count := SimRand.randi_range_key(
		SimRand.mix([_sector_seed(), _SALT_JUMP_POINTS]), 2, 3)
	for i in count:
		var y := WORLD_H * (float(i + 1) / float(count + 1))
		_jump_points.append(Vector2(WORLD_W - 80.0, y))


# Travel jump points (Part 2) — derive one edge anchor per adjacent sector of
# the current sector, placed by the *strategic* bearing from this sector to the
# neighbour (ray-box projection onto an inset rectangle). Deterministic — no
# RNG — so the same map always lays jump points at the same edge positions.
# Neighbours whose bearings land within ~2*radius are nudged apart by a fixed
# arc step in a stable (sorted-by-neighbour-index) order.
# Next-hop sector index on the shortest path from the current sector toward
# `target`. Returns the adjacent neighbour to jump to first (or `target` itself
# if it's directly adjacent), or -1 when unreachable / invalid. Used by the
# travel-JP objective highlight so the JP leading toward the designated mission
# reads as the route. BFS over WarStateManager.sectors[].adjacent_indices.
func _next_hop_toward(target: int) -> int:
	# -1 is this caller's "no route" value; SectorGraph takes it explicitly so
	# the convention sits next to the comparison that consumes it, rather than
	# being a magic number baked into the search.
	return SectorGraph.next_hop(WarStateManager.sectors, _current_sector_idx,
		target, -1)


func _setup_travel_jps() -> void:
	_travel_jps.clear()
	if _current_sector_idx < 0 or _current_sector_idx >= WarStateManager.sectors.size():
		return
	var s: SectorData = WarStateManager.sectors[_current_sector_idx]
	if s.adjacent_indices.is_empty():
		return
	var center := Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
	# Inset rectangle half-extents (margin keeps points off the literal edge so
	# blips + labels stay on the map).
	const MARGIN := 220.0
	var half_w: float = WORLD_W * 0.5 - MARGIN
	var half_h: float = WORLD_H * 0.5 - MARGIN
	# Stable ordering so the de-collision nudge is deterministic.
	var neighbors: Array = s.adjacent_indices.duplicate()
	neighbors.sort()
	# First pass: raw bearing per neighbour.
	var bearings: Array = []   # Array[float], parallel to `neighbors`
	for n_idx: int in neighbors:
		var ni: int = int(n_idx)
		var ang: float
		if ni >= 0 and ni < WarStateManager.sectors.size():
			var dir: Vector2 = (WarStateManager.sectors[ni].position - s.position)
			if dir.length_squared() < 0.001:
				dir = Vector2.RIGHT
			ang = atan2(dir.y, dir.x)
		else:
			ang = 0.0
		bearings.append(ang)
	# De-collision: any neighbour whose edge point would land within ~2*radius
	# of an already-placed one is bumped by a fixed arc step. Walk in stable
	# order so results don't depend on traversal randomness.
	const ARC_STEP := 0.18   # rad — fixed nudge increment
	const MIN_SEP := TRAVEL_JP_RADIUS * 2.0
	var placed: Array = []   # Array[Vector2]
	for i in neighbors.size():
		var ang: float = bearings[i]
		var pos := _edge_point_for_bearing(center, ang, half_w, half_h)
		# Nudge until clear of every previously-placed point (bounded retries).
		var tries := 0
		while tries < 32:
			var collided := false
			for p: Vector2 in placed:
				if pos.distance_to(p) < MIN_SEP:
					collided = true
					break
			if not collided:
				break
			ang += ARC_STEP
			pos = _edge_point_for_bearing(center, ang, half_w, half_h)
			tries += 1
		placed.append(pos)
		_travel_jps.append({"pos": pos, "neighbor_idx": int(neighbors[i])})


# Ray-box edge projection: cast a ray from `center` at `ang` onto the inset
# rectangle (half-extents half_w/half_h) and return the boundary hit point.
func _edge_point_for_bearing(center: Vector2, ang: float, half_w: float, half_h: float) -> Vector2:
	var d := Vector2(cos(ang), sin(ang))
	# Guard against axis-aligned division by zero.
	var tx: float = half_w / absf(d.x) if absf(d.x) > 0.0001 else INF
	var ty: float = half_h / absf(d.y) if absf(d.y) > 0.0001 else INF
	var t: float = minf(tx, ty)
	return center + d * t


# ---------------------------------------------------------------------------
# Starfield background
# ---------------------------------------------------------------------------

func _generate_starfield() -> void:
	_starfield.clear()
	_galaxies.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_STARFIELD])

	for i in _STARFIELD_PARALLAX.size():
		var p: float = _STARFIELD_PARALLAX[i]
		var n: int = _STARFIELD_COUNTS[i]
		var span_w := WORLD_W * p
		var span_h := WORLD_H * p
		var stars: Array = []
		stars.resize(n)
		var is_near := (i == _STARFIELD_PARALLAX.size() - 1)
		var is_deep := (i == 0)
		for k in n:
			var pos := Vector2(rng.randf() * span_w, rng.randf() * span_h)
			var r: float
			var col: Color
			if is_deep:
				r = 1.0
				col = Color(C_GRID.r, C_GRID.g, C_GRID.b, 0.22)
			elif is_near:
				r = rng.randf_range(1.4, 2.0)
				col = Color(C_TEXT.r, C_TEXT.g, C_TEXT.b, rng.randf_range(0.45, 0.75))
			else:
				r = 1.0 if rng.randf() < 0.7 else 1.4
				col = Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.36)
			stars[k] = {
				"pos": pos,
				"r": r,
				"col": col,
				"twinkle": rng.randf() * TAU,
			}
		_starfield.append({"p": p, "stars": stars, "near": is_near})

	var galaxy_count := rng.randi_range(4, 8)
	var gp := _GALAXY_PARALLAX
	var g_span_w := WORLD_W * gp
	var g_span_h := WORLD_H * gp
	for _gi in galaxy_count:
		var roll := rng.randf()
		var tint: Color
		if roll < 0.125:
			tint = C_GALAXY_WARM
		elif roll < 0.25:
			tint = C_GALAXY_COOL
		else:
			tint = Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.18)
		_galaxies.append({
			"pos": Vector2(rng.randf() * g_span_w, rng.randf() * g_span_h),
			"rx":  rng.randf_range(620.0, 1180.0),
			"ry":  rng.randf_range(160.0, 320.0),
			"rot": rng.randf() * TAU,
			"tint": tint,
		})


# Painted backdrop hook (scripts/render/SpaceBackdrop.gd). Render only: the
# region is cosmetic and the sim never reads it. Returns true when the
# backdrop covers the screen this frame.
func _backdrop_view() -> bool:
	if _backdrop == null:
		_backdrop = SpaceBackdrop.new()
		add_child(_backdrop)
	return _backdrop.update_view(cam_pos, cam_zoom, _current_sector_idx)


func _draw_starfield(painted: bool = false) -> void:
	# Galaxies (mid-depth, p = _GALAXY_PARALLAX). Hidden at strategic zoom — they
	# turn to noise at full-map view. Drawn UNDER stars so the bright cores +
	# near-layer stars sit on top of any galaxy they overlap. The painted
	# backdrop replaces them.
	if not painted and cam_zoom >= LOW_ZOOM_GATE and not _galaxies.is_empty():
		var gp := _GALAXY_PARALLAX
		var off := cam_pos * gp
		var center := Vector2(HALF_W, HALF_H)
		for g: Dictionary in _galaxies:
			var sp: Vector2 = (g.pos - off) * cam_zoom + center
			# Cull if galaxy bbox is fully offscreen (use rx as conservative radius).
			var r_screen: float = g.rx * cam_zoom
			if sp.x + r_screen < -32 or sp.x - r_screen > 1280 + 32 \
				or sp.y + r_screen < -32 or sp.y - r_screen > 720 + 32:
				continue
			var tint: Color = g.tint
			var rx: float = g.rx * cam_zoom
			var ry: float = g.ry * cam_zoom
			var rot: float = g.rot
			# 4 concentric ellipses, rising alpha. Use line polygons since Godot
			# lacks a direct draw_ellipse; 32 segments reads smooth at all zooms.
			_draw_galaxy_ellipse(sp, rx,        ry,        rot, Color(tint.r, tint.g, tint.b, tint.a * 0.3))
			_draw_galaxy_ellipse(sp, rx * 0.74, ry * 0.72, rot, Color(tint.r, tint.g, tint.b, tint.a * 0.55))
			_draw_galaxy_ellipse(sp, rx * 0.48, ry * 0.50, rot, Color(tint.r, tint.g, tint.b, tint.a * 0.85))
			_draw_galaxy_ellipse(sp, rx * 0.24, ry * 0.27, rot, Color(C_TEXT.r, C_TEXT.g, C_TEXT.b, 0.28))
			# Bright core (only at moderate+ zoom — disappears into a smear otherwise).
			if cam_zoom > 0.20:
				draw_circle(sp, 2.4, Color(1, 1, 1, 0.32))

	# Star layers (deep → mid → near). Per-layer parallax: deep barely moves
	# under camera pan; near tracks ~75% of cam motion.
	var center2 := Vector2(HALF_W, HALF_H)
	for layer: Dictionary in _starfield:
		var p: float = layer.p
		var is_near: bool = layer.near
		var off2 := cam_pos * p
		# Near-layer alpha modulates with _pulse for slow twinkle.
		for s: Dictionary in layer.stars:
			var sp2: Vector2 = (s.pos - off2) * cam_zoom + center2
			if sp2.x < -2 or sp2.x > 1282 or sp2.y < -2 or sp2.y > 722:
				continue
			var col: Color = s.col
			if is_near and not _paused:
				# 0.0 ± 0.18 alpha shimmer, per-star phase offset. Frozen on
				# pause so a paused frame reads as "stopped time".
				var t: float = sin(_pulse * 0.6 + s.twinkle) * 0.18
				col = Color(col.r, col.g, col.b, clampf(col.a + t, 0.0, 1.0))
			draw_circle(sp2, s.r, col)


func _draw_galaxy_ellipse(center: Vector2, rx: float, ry: float, rot: float, col: Color) -> void:
	# Draw a filled ellipse as a triangle fan via draw_colored_polygon. 28
	# segments — smooth enough at any zoom, cheap.
	var pts := PackedVector2Array()
	var cos_r := cos(rot)
	var sin_r := sin(rot)
	var seg := 28
	pts.resize(seg)
	for i in seg:
		var a := TAU * float(i) / float(seg)
		var x := cos(a) * rx
		var y := sin(a) * ry
		pts[i] = center + Vector2(x * cos_r - y * sin_r, x * sin_r + y * cos_r)
	draw_colored_polygon(pts, col)


# ---------------------------------------------------------------------------
# Hazards (nebulas + asteroid fields)
# ---------------------------------------------------------------------------

func _spawn_hazards() -> void:
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([_sector_seed(), 12])
	# Symmetric spawn corridors at both ends are kept hazard-free so neither
	# the player carrier (left) nor enemy capitals jumping in from the right
	# deploy inside a hazard. See docs/combat.md § Hazards.
	var x_min := 3680.0
	var x_max := WORLD_W - 3680.0
	var y_min := 1130.0
	var y_max := WORLD_H - 1130.0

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

	_asteroid_hazards.clear()
	for h in _hazards:
		if String(h["kind"]) == "asteroid":
			_asteroid_hazards.append(h)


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
		var rr := float(h["radius"]) * 1.05
		if pos.distance_squared_to(c) > rr * rr:
			continue
		for b in h["blobs"]:
			var br := float(b["r"])
			if pos.distance_squared_to(c + (b["off"] as Vector2)) < br * br:
				return true
	return false


# Single-pass decay+prune for ttl-keyed dicts (tracers/flashes/explosions/jumps).
# Walks the list backwards so remove_at doesn't disturb the surviving indices.
func _decay_ttl_list(list: Array, delta: float) -> void:
	for i in range(list.size() - 1, -1, -1):
		var item: Dictionary = list[i]
		var t := float(item["ttl"]) - delta
		if t <= 0.0:
			list.remove_at(i)
		else:
			item["ttl"] = t


# ===========================================================================
#  Overlay manager (Part 10)
#  Hosts an existing screen (WarMapDisplay / LoadoutScreen / DebriefScreen) as
#  a child CanvasLayer node added on open and freed on close (decision #4).
#  One overlay at a time; opening freezes the sim and dims the world.
# ===========================================================================

func _overlay_active() -> bool:
	return _overlay_kind != OverlayKind.NONE


# Open an overlay of the given kind, hosting `scene_or_node`. Accepts either a
# PackedScene / scene-path String to instantiate, or an already-built Node to
# host directly. Closes any open overlay first, then parents the hosted node
# under a fresh CanvasLayer (layer 50, below Main's fade layer 100), forces the
# sim to pause (saving the prior pause state), and plays the UI click.
# In a networked match the overlay does NOT pause (spec §11.5): one peer pausing
# would stall the lockstep barrier for everyone. Every overlay mutation is a
# command, so a non-pausing overlay stays deterministic.
func open_overlay(kind: int, scene_or_node) -> void:
	if kind == OverlayKind.NONE:
		return
	# A hidden instance never surfaces an overlay: its CanvasLayer would draw over
	# the visible sector. Free a caller-built panel so it doesn't leak.
	if _hidden:
		if scene_or_node is Node:
			(scene_or_node as Node).queue_free()
		return
	if _overlay_active():
		close_overlay()

	var node: Node = null
	if scene_or_node is PackedScene:
		node = (scene_or_node as PackedScene).instantiate()
	elif scene_or_node is String:
		var ps: PackedScene = load(scene_or_node) as PackedScene
		if ps != null:
			node = ps.instantiate()
	elif scene_or_node is Node:
		node = scene_or_node as Node
	if node == null:
		return

	_overlay_layer = CanvasLayer.new()
	_overlay_layer.layer = 50
	add_child(_overlay_layer)
	_overlay_layer.add_child(node)
	_overlay_kind = kind

	_was_paused_before_overlay = _paused
	if _overlay_pauses_sim():
		_paused = true
	if SoundManager:
		SoundManager.ui_click()
	queue_redraw()


# Tear down the open overlay: free the hosted node + its CanvasLayer, reset the
# overlay kind, and restore the pause state that was in effect before opening.
func close_overlay() -> void:
	if not _overlay_active():
		return
	if _overlay_layer != null:
		_overlay_layer.queue_free()
	_overlay_layer = null
	_overlay_kind = OverlayKind.NONE
	_paused = _was_paused_before_overlay
	queue_redraw()


# Overlays force-pause the sim in single-player only (see open_overlay).
func _overlay_pauses_sim() -> bool:
	return not _mp_active()


# Build and host the strategic-map overlay (Part 3). Constructs a
# StrategicOverlay (which mounts its own WarMapDisplay + regenerates the 3
# mission candidates in _ready), wires DESIGNATE → GameManager.designate_mission
# + close, and CLOSE/dismissed → close_overlay. No scene transition — the player
# flies to the designated target via travel jump points.
#
# StrategicOverlay replaced the old BaseScreen as the mission-designation
# surface (the pre-hub BASE → BRIEFING scene chain was removed).
const StrategicOverlayScene = preload("res://scripts/ui/StrategicOverlay.gd")
const DrydockOverlayScene = preload("res://scripts/ui/DrydockOverlay.gd")

func _open_strategic_overlay() -> void:
	var panel := StrategicOverlayScene.new()
	panel.designated.connect(_on_strategic_designated)
	panel.dismissed.connect(close_overlay)
	panel.quit_to_menu.connect(_on_strategic_quit_to_menu)
	open_overlay(OverlayKind.STRATEGIC, panel)


# SAVE & QUIT TO MENU handler — persist the campaign at the strategic overlay
# (a settled, mission-not-mid-resolution state), then exit to MainMenu. Mirrors
# the auto-save points (jump / drydock / shop / resolution) but here it's an
# explicit player-driven checkpoint before leaving the session.
func _on_strategic_quit_to_menu() -> void:
	SaveManager.save_game()   # no-op in a networked match
	close_overlay()
	if _mp_active():
		NetManager.leave()
	MainNav.go_to(self, GameManager.State.MENU)


# DESIGNATE handler — submit the pick as a DESIGNATE_MISSION command (the
# apply path regenerates the same candidate set from the synced war state and
# stamps it on the issuing commander), then close the overlay. Objective
# resolution happens on arrival (see _load_sector handoff).
func _on_strategic_designated(mission: MissionData) -> void:
	submit_command(CommandDataScript.designate_mission(
		mission.target_sector_idx, int(mission.mission_type)))
	close_overlay()
	queue_redraw()


# ===========================================================================
#  Base services (Part 6) — SHOP + DRYDOCK overlays
#  Reachable only while the carrier is docked at a friendly base. SHOP hands off
#  to the loadout/shop overlay (Part 7) when that landing exists, else a thin
#  placeholder. DRYDOCK repairs the carrier hull at the cost of war ticks.
# ===========================================================================

# SHOP — open the loadout/shop overlay (Part 7) if present, else a placeholder.
# Thin wrapper so the Part 6 button works before Part 7 lands.
func _open_shop_overlay() -> void:
	if has_method("open_loadout_overlay"):
		call("open_loadout_overlay")
		return
	# Placeholder Control until Part 7 wires the real LoadoutScreen overlay.
	var ph := Control.new()
	ph.set_anchors_preset(Control.PRESET_FULL_RECT)
	ph.mouse_filter = Control.MOUSE_FILTER_STOP
	var lbl := Label.new()
	lbl.text = "SHOP — (Part 7)\n\nEsc to close"
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.set_anchors_preset(Control.PRESET_CENTER)
	lbl.add_theme_color_override("font_color", C_ACCENT)
	ph.add_child(lbl)
	open_overlay(OverlayKind.SHOP, ph)


# ===========================================================================
#  Loadout / shop / armory overlay (Part 7)
#  Reuses the existing full-screen LoadoutScreen verbatim (loadout / buy /
#  armory / carrier-upgrade), hosted as a child CanvasLayer via the overlay
#  manager. The screen reads GameManager state and routes every write through
#  submit_command (command_sink); LAUNCH submits LOADOUT_COMMIT, which
#  reconciles the LIVE sector's player TUnits to the edited deploy/reserve
#  selection. Healing is NOT done here — base-docking already replenished
#  wings (Part 6); the overlay is loadout/buy/armory/upgrade only.
# ===========================================================================
const LoadoutScreenScene = preload("res://scenes/LoadoutScreen.tscn")
const DebriefScreenScene = preload("res://scenes/DebriefScreen.tscn")

func open_loadout_overlay() -> void:
	var panel := LoadoutScreenScene.instantiate()
	panel.command_sink = submit_command
	panel.closed.connect(_on_loadout_closed)
	open_overlay(OverlayKind.SHOP, panel)


# closed(launched): LAUNCH commits the loadout (LOADOUT_COMMIT reconciles live
# wings to match), BACK cancels (no reconcile). Either way the overlay tears down.
func _on_loadout_closed(launched: bool) -> void:
	if launched:
		submit_command(CommandDataScript.loadout_commit())
	close_overlay()
	queue_redraw()


# LOADOUT_COMMIT handler. Reconcile commander `pid`'s live wing TUnits to its
# persistent loadout (deployed_wing_indices / reserve_wing_indices on its
# commander target — GameManager for the local commander, else its PlayerState)
# after it edited the loadout / bought wings in the overlay. Robust to: wings already
# airborne (leave them), wings just bought (spawn their craft), and the carrier
# being mid-sector. Counts only ever grow (carrier upgrade adds bays) so no
# unit is stranded.
#
#   DEPLOY  — ensure craft exist (spawn airborne if freshly bought), and launch
#             any that are docked + ready.
#   RESERVE — ensure craft exist (spawn docked if freshly bought) and dock them.
#   STANDBY — (index in neither list) if live craft exist, dock them; never
#             spawn. STANDBY == docked + not auto-scrambled — same on-map state
#             as RESERVE, distinguished only by exclusion from the deploy set.
func _reconcile_wings_to_loadout(pid: int) -> void:
	var target: Object = CampaignCmds.commander(pid)
	var carrier: TUnit = _commander_carrier(pid)
	if target == null or carrier == null:
		return
	var roster: Array  = target.wings
	var deploy: Array  = target.deployed_wing_indices
	var reserve: Array = target.reserve_wing_indices
	# Roster index -> live wing_idx: in a networked match each player's wings
	# are offset so two players' indices don't collide (Agent #5). Both are 0 in
	# single-player. The side is the carrier's own — never _local_team, which is
	# view-only and would desync a remote commander's reconcile.
	var w_off: int = _peer_wing_offset(pid)
	var team: int = carrier.team

	for i in roster.size():
		var wdata: WingData = roster[i]
		if not wdata.is_operational():
			continue
		var in_deploy: bool  = deploy.has(i)
		var in_reserve: bool = reserve.has(i)
		var live: Array = _wing_craft(i + w_off, team)

		if live.is_empty():
			# No live TUnits yet — freshly bought (or never spawned) wing.
			# STANDBY wings are not spawned. DEPLOY spawns airborne, RESERVE
			# spawns docked.
			if not in_deploy and not in_reserve:
				continue
			_spawn_wing_craft_for_loadout(i, wdata, not in_deploy, carrier)
			continue

		# Wing already has live craft on the map.
		if in_deploy:
			# Launch any docked + ready craft; leave airborne craft alone.
			var leader: TUnit = _wing_leader(i + w_off, team)
			if leader != null and leader.docked \
					and _wing_all_ready_to_launch(i + w_off, team):
				_launch_wing(leader)
		else:
			# RESERVE or STANDBY — dock every airborne craft so it sits in the
			# bay. Dead craft are skipped by _wing_craft (hull > 0 filter).
			for c: TUnit in live:
				if not c.docked:
					_dock_wing_craft_for_loadout(c)


# Commander `pid`'s carrier on this map, or null. Resolved through _carrier_ids
# (never _carrier_id, which in a bot-only instance anchors on a bot's carrier).
func _commander_carrier(pid: int) -> TUnit:
	return _carrier_of(pid)


# Mint the TUnits for a wing that has no live craft yet (freshly bought in the
# overlay). Mirrors the per-craft mint loop in _spawn_wings. `start_docked`
# spawns the flight in the bay (RESERVE / STANDBY); otherwise airborne (DEPLOY).
# Side and owner come from `carrier`.
func _spawn_wing_craft_for_loadout(wing_idx: int, wdata: WingData,
		start_docked: bool, carrier: TUnit) -> void:
	var type_key: String = WingData.WingType.keys()[wdata.wing_type]
	var stats: Array = _wing_stats(type_key, wdata.faction)
	wdata.mission_iron_gut_used = false
	var craft_n: int = maxi(1, wdata.craft_count)
	for ci in craft_n:
		var u := _spawn_player_craft(wdata, wing_idx, type_key, stats, ci,
			0, 1, carrier, start_docked)
		_units[u.id] = u
		_register_wing_craft(u)


# Park a single airborne craft back in the bay — mirror the RTB dock landing so
# the craft becomes immediately relaunchable (no rearm penalty: the loadout edit
# is a between-engagement refit, not a combat RTB). Hull/ordnance already topped
# at base; just reset combat/momentum state.
func _dock_wing_craft_for_loadout(c: TUnit) -> void:
	c.docked = true
	c.dock_timer = 0.0
	c.repair_rate = 0.0
	c.velocity = Vector2.ZERO
	c.order = WingOrder.ESCORT
	c.strike_target_id = -1


# DRYDOCK — open the hull-repair overlay. CONFIRM raises the hull and advances
# the war; CANCEL / Esc just closes.
func _open_drydock_overlay() -> void:
	var panel := DrydockOverlayScene.new()
	panel.confirmed.connect(_on_drydock_confirmed)
	panel.dismissed.connect(close_overlay)
	open_overlay(OverlayKind.DRYDOCK, panel)


func _on_drydock_confirmed(target_hull: float) -> void:
	close_overlay()
	submit_command(CommandDataScript.drydock_repair(target_hull))
	queue_redraw()


# DRYDOCK_REPAIR handler. Repair commander `pid`'s carrier to target_hull and
# advance the war in proportion to the hull restored (decision #7 — drydock is
# the ONLY carrier repair path, and it costs war time — a shared resource, which
# is why this is a command). Surfaces a "+N TICKS — DRYDOCK" note for the local
# commander; sector-flip chips fire automatically off the war_advanced
# subscription (Part 10). Saves after commit (advance_war does not save on its
# own).
func _commit_drydock(pid: int, target_hull: float) -> void:
	var target: Object = CampaignCmds.commander(pid)
	if target == null:
		return
	target_hull = minf(target_hull, 1.0)
	var before: float = float(target.carrier_hull_pct)
	if target_hull <= before + 0.0001:
		return
	var ticks: int = WarStateManager.ticks_for_repair(before, target_hull)
	target.carrier_hull_pct = target_hull
	CampaignCmds.sync_local(target)
	var carrier: TUnit = _commander_carrier(pid)
	if carrier != null:
		carrier.hull = target_hull
	WarStateManager.advance_war(ticks, "drydock")
	# Local feedback and the autosave only — every client applies every peer's
	# repair. (SaveManager itself writes nothing in a networked match.)
	if pid != GameManager.local_peer_id:
		return
	SaveManager.save_game()
	_notif("HULL REPAIRED %.0f%% — WAR +%d TICK%s" % [
		target_hull * 100.0, ticks, ("" if ticks == 1 else "S")], 3.5)
	if SoundManager:
		SoundManager.success()


# ===========================================================================
#  Jump FX (Part 10) — world-anchored hyperspace burst
#  Reuses JumpTransition's radial-streak idea as a lightweight TTL transient.
# ===========================================================================

# Spawn a jump FX burst at a world position. kind="departure" (carrier leaving)
# or "arrival" (carrier dropping in). Plays the shared jump tone.
func spawn_jump_fx(world_pos: Vector2, kind: String) -> void:
	_jump_fx.append({
		"pos": world_pos,
		"ttl": JUMP_FX_LIFE,
		"life": JUMP_FX_LIFE,
		"kind": kind,
	})
	if SoundManager:
		SoundManager.jump_tone()


# Radial streak burst + expanding ring, world-anchored and scaled by cam_zoom.
# Mirrors the JumpTransition streak field (rays from a small central radius);
# arrival converges inward, departure flies outward. Drawn from _draw_world.
func _draw_jump_fx() -> void:
	for fx in _jump_fx:
		var sp := w2s(fx["pos"] as Vector2)
		if not _on_screen(sp, 220.0):
			continue
		var t: float = clampf(float(fx["ttl"]) / float(fx["life"]), 0.0, 1.0)  # 1→0
		var prog := 1.0 - t                                                    # 0→1
		var kind := String(fx["kind"])
		var col := C_ACCENT
		var z := cam_zoom
		# The jump_flash sprite under the streaks: a burst that blooms and fades.
		FxVisuals.draw_jump_flash(self, sp,
			maxf(36.0, 300.0 * z) * (0.55 + 0.6 * prog), t * t)
		# Radial streaks — 24 rays. Departure: streaks fly outward as prog rises.
		# Arrival: streaks rush inward (start far, converge on the point).
		var rays := 24
		var swirl := prog * 0.6
		for i in rays:
			var ang: float = (float(i) / float(rays)) * TAU + swirl
			var dir := Vector2(cos(ang), sin(ang))
			var inner_r: float
			var outer_r: float
			if kind == "arrival":
				# Rush in: outer edge collapses toward the centre.
				inner_r = (60.0 + (1.0 - prog) * 520.0) * z
				outer_r = inner_r + (140.0 * t + 30.0) * z
			else:
				# Fly out: streaks extend away from the centre.
				inner_r = (40.0 + prog * 420.0) * z
				outer_r = inner_r + (160.0 * t + 30.0) * z
			var a: float = t * (0.16 + float(i % 4) * 0.12)
			var p1 := sp + dir * inner_r
			var p2 := sp + dir * outer_r
			draw_line(p1, p2, Color(col.r, col.g, col.b, a), maxf(0.8, 1.4 * z * 6.0))
		# Expanding ring — bright early, fades out.
		var ring_r: float = (24.0 + prog * 220.0) * z
		draw_arc(sp, ring_r, 0.0, TAU, 40,
			Color(col.r, col.g, col.b, 0.55 * t), maxf(0.8, 1.2))
		# White core flash, strongest at spawn.
		draw_circle(sp, maxf(2.0, 14.0 * z) * (0.4 + t * 0.6),
			Color(1, 1, 1, 0.5 * t))


# ===========================================================================
#  War-tick feedback (Part 10)
#  Buffer sector control flips during a tick; flush a chip stack when the war
#  advances. Chips decay on the standard TTL path and stack below the top bar.
# ===========================================================================

func _on_sector_control_changed(sector_idx: int, new_control: int) -> void:
	if _hidden:
		return
	# Mid-fight flip of the OCCUPIED sector during an active mission (e.g.
	# SWEEP / INTERCEPT streaming capital kills soften the sector) — surface it
	# immediately with a (COMBAT) chip instead of buffering for the next
	# war-advance, so the player reads why the sector changed underfoot.
	# (Flip-suppressed missions never reach here on the occupied sector — their
	# flip is deferred to resolution.)
	if sector_idx == _current_sector_idx and _mission_state == "active":
		var name := "SECTOR"
		if sector_idx >= 0 and sector_idx < WarStateManager.sectors.size():
			name = String(WarStateManager.sectors[sector_idx].sector_name).to_upper()
		_push_wartick_chip("%s -> %s (COMBAT)" % [name, _control_label(new_control)],
			_control_color(new_control))
		return
	_wartick_pending_flips.append({"idx": sector_idx, "control": new_control})


func _on_war_advanced(count: int, reason: String) -> void:
	if _hidden:
		return
	var col := C_WARN
	var reason_lbl: String = reason.to_upper() if reason != "" else "WAR"
	_push_wartick_chip("WAR ADVANCED (%s)" % reason_lbl, col)

	# Up to WARTICK_FLIP_CHIPS explicit per-sector flip chips, then "+N more".
	var flips := _wartick_pending_flips
	var shown: int = mini(flips.size(), WARTICK_FLIP_CHIPS)
	for i in shown:
		var f: Dictionary = flips[i]
		var idx: int = int(f["idx"])
		var name := "SECTOR"
		if idx >= 0 and idx < WarStateManager.sectors.size():
			name = String(WarStateManager.sectors[idx].sector_name).to_upper()
		var ctrl_lbl := _control_label(int(f["control"]))
		var ctrl_col := _control_color(int(f["control"]))
		_push_wartick_chip("%s -> %s" % [name, ctrl_lbl], ctrl_col)
	if flips.size() > shown:
		_push_wartick_chip("+%d MORE SECTOR CHANGES" % (flips.size() - shown), C_DIM)
	_wartick_pending_flips.clear()
	if SoundManager:
		SoundManager.wave_alarm()
	queue_redraw()


func _push_wartick_chip(msg: String, col: Color) -> void:
	_wartick_chips.append({
		"msg": msg,
		"ttl": WARTICK_CHIP_LIFE,
		"life": WARTICK_CHIP_LIFE,
		"col": col,
	})
	# Cap the buffer so a flood doesn't accumulate; keep the most recent.
	while _wartick_chips.size() > WARTICK_CHIP_MAX_VISIBLE:
		_wartick_chips.remove_at(0)


func _control_label(control: int) -> String:
	match control:
		SectorData.SectorControl.FRIENDLY:  return "FRIENDLY"
		SectorData.SectorControl.CONTESTED: return "CONTESTED"
		SectorData.SectorControl.ENEMY:     return "ENEMY"
	return "UNKNOWN"


func _control_color(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return C_FRIENDLY
		SectorData.SectorControl.ENEMY:     return C_ENEMY
	return C_WARN


# War-tick chip stack — drawn below the top bar (and below the existing
# notification chips). Reuses the §11 chip chrome (slab + left stripe + text).
func _draw_wartick_chips(font: Font) -> void:
	if _wartick_chips.is_empty():
		return
	var y := 102.0   # below the general-notification chip band (76..98)
	# Visible cap: show the most-recent WARTICK_CHIP_VISIBLE chips, then roll the
	# remainder into a single "+N MORE" chip so the stack can't run off-screen.
	var total: int = _wartick_chips.size()
	var visible: int = mini(total, WARTICK_CHIP_VISIBLE)
	var start: int = total - visible
	for ci in range(start, total):
		var chip: Dictionary = _wartick_chips[ci]
		var a: float = clampf(float(chip["ttl"]) / float(chip["life"]), 0.0, 1.0)
		var col: Color = chip["col"]
		var msg: String = chip["msg"]
		_draw_chip(font, Vector2(640.0, y), msg, col, a, 12)
		y += 24.0
	if total > visible:
		var more := "+%d MORE" % (total - visible)
		_draw_chip(font, Vector2(640.0, y), more, C_DIM, 1.0, 11)


# Shared chip primitive — slab + 3px left accent stripe + centred label.
# `center_x` is the chip's horizontal centre; `y` its top.
func _draw_chip(font: Font, top_center: Vector2, msg: String, col: Color,
		a: float, size: int) -> void:
	var sz := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
	var w := sz.x + 30.0
	var x := top_center.x - w * 0.5
	var y := top_center.y
	draw_rect(Rect2(x, y, w, 20), Color(0.039, 0.086, 0.125, 0.88 * a))
	draw_rect(Rect2(x, y, w, 20), Color(col.r, col.g, col.b, a), false, 1.0)
	draw_rect(Rect2(x, y, 3.0, 20), Color(col.r, col.g, col.b, a))
	draw_string(font, Vector2(x + 16, y + 14), msg,
		HORIZONTAL_ALIGNMENT_LEFT, -1, size, Color(col.r, col.g, col.b, a))


# ---------------------------------------------------------------------------
# Wing-as-flight helpers — small-craft wings spawn as N craft per WingData
# (FIXED_CRAFT). craft_idx 0 = leader (runs the order machine), >0 = follower
# (formation flight + opportunistic engage). Capitals stay single-craft.
# ---------------------------------------------------------------------------
func _formation_offset(craft_idx: int) -> Vector2:
	if craft_idx < 0 or craft_idx >= _FORMATION_V.size():
		return Vector2.ZERO
	return _FORMATION_V[craft_idx]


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
func _register_wing_craft(u: TUnit) -> void:
	if not u.is_wing:
		return
	var key := Vector2i(u.team, u.wing_idx)
	var arr: Array = _wing_index.get(key, [])
	arr.append(u)
	_wing_index[key] = arr


func _wing_craft(wing_idx: int, team: int) -> Array:
	var out: Array = []
	# Enemy wings use wing_idx < 0 (unique per spawn); player wings use >= 0.
	# Both register into _wing_index — no longer reject negative idx here.
	var arr: Array = _wing_index.get(Vector2i(team, wing_idx), [])
	for u: TUnit in arr:
		if u.hull > 0.0:
			out.append(u)
	return out


# The wing's leader — craft_idx == 0 is canonical, but if it died we promote
# the lowest-craft_idx survivor in-place (so subsequent calls return the same
# unit). Returns null if every craft is dead.
func _wing_leader(wing_idx: int, team: int) -> TUnit:
	var craft: Array = _wing_craft(wing_idx, team)
	if craft.is_empty():
		return null
	var leader: TUnit = null
	for c: TUnit in craft:
		var cu: TUnit = c
		if cu.craft_idx == 0:
			return cu
		if leader == null or cu.craft_idx < leader.craft_idx:
			leader = cu
	# No craft_idx == 0 alive — promote the lowest survivor.
	if leader != null:
		leader.craft_idx = 0
	return leader


# Same lookup WITHOUT the promotion write. For render / HUD callers only.
#
# `craft_idx` selects which branch of the wing state machine a craft runs, so
# promoting from a draw pass puts sim state on a per-client schedule: a hidden
# instance has `visible = false` and never draws, so it would promote on a
# different tick than the instance that does — or never. The sim promotes via
# `_wing_leader` on its own cadence; drawing must only observe.
func _wing_leader_peek(wing_idx: int, team: int) -> TUnit:
	var craft: Array = _wing_craft(wing_idx, team)
	var leader: TUnit = null
	for c: TUnit in craft:
		var cu: TUnit = c
		if cu.craft_idx == 0:
			return cu
		if leader == null or cu.craft_idx < leader.craft_idx:
			leader = cu
	return leader


# If `u` is a follower in a multi-craft wing, return the wing's leader. Else
# return `u` itself. Used to normalise selection / order routing so the wing
# state machine always runs on the leader.
func _resolve_to_leader(u: TUnit) -> TUnit:
	if u == null or not u.is_wing or u.craft_idx == 0:
		return u
	var lead: TUnit = _wing_leader(u.wing_idx, u.team)
	return lead if lead != null else u


# Same resolution WITHOUT promoting. For local-only callers — selection,
# right-click, hotkeys — which run in _input off `_selected_id` and the mouse.
#
# `_resolve_to_leader` writes `craft_idx = 0`, and `craft_idx` is sim state:
# `_move_friendly` / `_move_enemy` branch leader-vs-follower on it, and the
# passive abilities gate on it. Promoting from an input handler therefore
# advances the sim on whichever client happened to click, one tick before the
# others — the same bug class as the draw-pass promotion, on the other
# per-client path. The sim still promotes, via `_assign_order`.
func _resolve_to_leader_peek(u: TUnit) -> TUnit:
	if u == null or not u.is_wing or u.craft_idx == 0:
		return u
	var lead: TUnit = _wing_leader_peek(u.wing_idx, u.team)
	return lead if lead != null else u


# Mean hull across all live craft of the wing. 0.0 if the wing is wiped.
func _wing_mean_hull(wing_idx: int, team: int) -> float:
	var craft: Array = _wing_craft(wing_idx, team)
	if craft.is_empty():
		return 0.0
	var sum := 0.0
	for c: TUnit in craft:
		sum += c.hull
	return sum / float(craft.size())


# Initialise per-airframe signature-ability charge counters. Charges live on
# the wing leader (craft_idx == 0) only; followers stay at 0. The passive
# ability triggers resolve to the leader, and leader promotion on death does
# NOT copy charges — so the originally-loaded leader is the sole carrier of
# the wing's once-per-sortie ability.
func _init_ability_charges(u: TUnit, type_key: String) -> void:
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
	var craft: Array = _wing_craft(wing_idx, team)
	var hi := 0.0
	for c: TUnit in craft:
		if c.docked and c.dock_timer > hi:
			hi = c.dock_timer
	return hi


# Max dock_total across docked craft of the wing — paired with
# _wing_max_dock_timer to drive the rearm progress bar with the correct
# divisor (a damaged wing's dock cycle is longer than REARM_TIME).
func _wing_max_dock_total(wing_idx: int, team: int) -> float:
	var craft: Array = _wing_craft(wing_idx, team)
	var hi := 0.0
	for c: TUnit in craft:
		if c.docked and c.dock_total > hi:
			hi = c.dock_total
	return hi


# True iff every live craft of the wing is docked AND finished its dock cycle.
# Used by the LAUNCH button gate so a partial-RTB wing can't relaunch piecemeal.
func _wing_all_ready_to_launch(wing_idx: int, team: int) -> bool:
	var craft: Array = _wing_craft(wing_idx, team)
	if craft.is_empty():
		return false
	for c: TUnit in craft:
		if not c.docked or c.dock_timer > 0.0:
			return false
	return true


# True iff every live craft of the wing is dry (no weapon can fire). Used by
# the WINCHESTER auto-RTB.
func _wing_all_dry(wing_idx: int, team: int) -> bool:
	var craft: Array = _wing_craft(wing_idx, team)
	if craft.is_empty():
		return false
	for c: TUnit in craft:
		if not _wing_is_dry(c):
			return false
	return true


func _is_capital(u: TUnit) -> bool:
	if u.capital_cached >= 0:
		return u.capital_cached == 1
	u.capital_cached = 1 if _compute_is_capital(u) else 0
	return u.capital_cached == 1


func _compute_is_capital(u: TUnit) -> bool:
	if u.is_carrier:
		return true
	if u.team == 1 and (u.unit_type == "carrier" or u.unit_type == "support_carrier"
			or u.unit_type == "cruiser" or u.unit_type == "destroyer"
			or u.unit_type == "frigate"):
		return true
	if u.is_npc_capital:
		return true
	if u.is_wing and (u.unit_type == "FRIGATE" or u.unit_type == "DESTROYER"
			or u.unit_type == "CRUISER"):
		return true
	return false


func _spawn_intercept(fleet: Dictionary) -> void:
	# Pure-frigate probe. Every frigate spawns at the right edge with ai_state
	# "probe" and a left-edge waypoint biased toward the friendly border sector
	# they're heading for. Probes only flip aggressive once a friendly enters
	# detect_range; reaching the waypoint counts as an escape (intel leaked).
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([_sector_seed(), 13])
	var frigates: int = maxi(int(fleet.get("frigates", 0)), 3)

	# Border sector — the friendly-controlled neighbour the probe is reporting
	# back to. Used both for biasing the waypoint y and (on escape) leaking
	# friendly losses into that sector's fleet.
	_intercept_border_sector = _resolve_intercept_border_sector()
	var waypoint_y: float = WORLD_H * 0.5
	if _intercept_border_sector >= 0:
		var hq_idx: int = _find_hq_sector()
		var bsec: SectorData = WarStateManager.sectors[_intercept_border_sector]
		# Bias the probe's left-edge waypoint y toward the friendly border
		# sector relative to HQ. We don't have a world-space mapping for sector
		# positions, so map the sector's y vs HQ.y to a fraction of WORLD_H.
		if hq_idx >= 0:
			var hq: SectorData = WarStateManager.sectors[hq_idx]
			# Normalise around HQ.y so the probe heads above/below the map
			# centre based on the border sector's offset from HQ. Magnitude is
			# capped so the waypoint stays inside the playable arena.
			var dy: float = bsec.position.y - hq.position.y
			waypoint_y = clampf(WORLD_H * 0.5 + dy, 200.0, WORLD_H - 200.0)
	var waypoint := Vector2(200.0, waypoint_y)

	_intercept_initial = frigates
	_intercept_escaped = 0
	_intercept_outcome_tier = -1

	# Stagger probes into 2–3 loose waves at progressively deeper X (each wave
	# ~2500 px further back) and widen the Y spread into a front, so the player
	# can't clear the whole threat in one pass at the goal line — catching the
	# early wave forward means committing wings, not camping (Hybrid: lean into
	# the border-defence geometry that already fits the 8x map).
	var wave_count: int = 2 if frigates <= 4 else 3
	for i in frigates:
		var wave: int = i % wave_count
		var spread := (float(i) - float(frigates - 1) * 0.5) * 520.0
		var pos := Vector2(
			WORLD_W - 570.0 - float(wave) * 2500.0 + rng.randf_range(-200, 0),
			waypoint_y + spread + rng.randf_range(-60, 60)
		)
		pos = pos.clamp(Vector2(WORLD_W - 8000.0, 285.0),
				Vector2(WORLD_W - 285.0, WORLD_H - 285.0))
		var u := _new_enemy("frigate", pos, rng)
		# Probe AI: steer toward destination, ignore the player until detected.
		# is_aggressive stays false so a probe that loses sight after engaging
		# falls back to "patrol" rather than "advance" (it isn't a hunter).
		u.ai_state = "probe"
		u.is_aggressive = false
		u.destination = waypoint
		# Face the waypoint immediately so the probe doesn't waste its first
		# seconds turning around — frigates spawn already pointed home.
		u.facing = (waypoint - pos).angle()
		if _primary_id == -1:
			u.is_primary_target = true
			_primary_id = u.id

	if _primary_id == -1:
		var u := _new_enemy("frigate", Vector2(WORLD_W - 300.0, waypoint_y), rng)
		u.ai_state = "probe"
		u.is_aggressive = false
		u.destination = waypoint
		u.facing = (waypoint - u.position).angle()
		u.is_primary_target = true
		_primary_id = u.id
		_intercept_initial = maxi(_intercept_initial, 1)


# Resolve the friendly-controlled border sector this probe is heading toward —
# the friendly neighbour of the target sector that lies closest to HQ. Returns
# -1 when no such neighbour exists (defensive — generator already required a
# friendly-adjacent target, but mission state can drift between scheduling and
# execution).
func _resolve_intercept_border_sector() -> int:
	if _mission == null:
		return -1
	var sectors: Array = WarStateManager.sectors
	var target_idx: int = _mission.target_sector_idx
	if target_idx < 0 or target_idx >= sectors.size():
		return -1
	var target: SectorData = sectors[target_idx]
	var hq_idx: int = _find_hq_sector()
	var hq_pos: Vector2 = sectors[hq_idx].position if hq_idx >= 0 else Vector2.ZERO
	var best: int = -1
	var best_dist: float = INF
	for nb_idx in target.adjacent_indices:
		var nb: SectorData = sectors[nb_idx]
		if nb.control != SectorData.SectorControl.FRIENDLY:
			continue
		var d: float = nb.position.distance_to(hq_pos) if hq_idx >= 0 else 0.0
		if d < best_dist:
			best_dist = d
			best = nb_idx
	return best


func _find_hq_sector() -> int:
	var sectors: Array = WarStateManager.sectors
	for i in sectors.size():
		if (sectors[i] as SectorData).is_hq:
			return i
	return -1


# Despawn a probe frigate that reached its escape waypoint. Counts toward the
# INTERCEPT escape penalty (war-state leak applied at _finish, mirroring the
# LOGISTIC_STRIKE production-debit pattern).
func _intercept_frigate_escape(unit: TUnit) -> void:
	_jump_in(unit.position)
	_intercept_escaped += 1
	# Hand the primary-target ring to another live probe, if any.
	if unit.is_primary_target:
		unit.is_primary_target = false
		for u: TUnit in _units.values():
			if u.team == 1 and u.unit_type == "frigate" and u.hull > 0.0 \
					and u.id != unit.id and u.ai_state == "probe":
				u.is_primary_target = true
				_primary_id = u.id
				break
	_units.erase(unit.id)
	_notif("PROBE FRIGATE JUMPED OUT", 2.5)


# SWEEP ambush acquisition floor — the in-cloud destroyer springs when a
# friendly closes within this range (or its own detect_range, whichever is
# larger). Wider than knife distance so the trap reads on the 8x map.
const SWEEP_AMBUSH_ACQUIRE := 600.0


# Spring the whole nebula nest at once: flip every ambusher sharing the
# triggering unit's nebula anchor to pursue the spotted target in the same
# frame, so the ambush reads as one beat rather than a staggered trickle.
func _wake_co_nebula_ambushers(trigger: TUnit, target_id: int) -> void:
	var nc: Vector2 = trigger.patrol_center
	for u: TUnit in _units.values():
		if u.team == trigger.team and u.ai_state == "ambush" \
				and u.patrol_center.distance_squared_to(nc) < 1.0:
			_make_aggressive(u)
			u.ai_state = "pursue"
			u.target_id = target_id


func _spawn_sweep(fleet: Dictionary) -> void:
	# Deterministic ambush roll seeded from the target sector — the same sector
	# always rolls the same ambush variant, so the player can recognise a
	# "this one likes to hide" picket if they re-attack it.
	var ambush_rng := RandomNumberGenerator.new()
	ambush_rng.seed = SimRand.mix([_sector_seed(), _SALT_SWEEP_AMBUSH])
	var ambush_nebula: Dictionary = {}
	if ambush_rng.randf() < 0.5:
		ambush_nebula = _pick_approach_nebula()

	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([_sector_seed(), 14])
	# Pack pulled left onto the approach axis (Hybrid): was 0.65·W (~12.9k px from
	# the x≈1415 arrival), now 0.52·W so contact comes in a shorter cruise.
	var cx := WORLD_W * 0.52
	var cy := WORLD_H * 0.5
	var destroyers: int = maxi(int(fleet.get("destroyers", 0)), 2)
	var frigates: int = int(fleet.get("frigates", 0))
	for i in destroyers:
		var u: TUnit
		if not ambush_nebula.is_empty():
			# Place the destroyer somewhere inside the nebula. Sample within the
			# blob silhouette; fall back to the centre if no inside sample lands
			# (shouldn't happen with the budget below, but keeps the spawn safe).
			var pos := _sample_inside_nebula(ambush_nebula, rng)
			u = _new_enemy("destroyer", pos, rng)
			# Override the standard "advance" assignment with ambush state and
			# re-anchor patrol_center to the nebula so the destroyer orbits its
			# hiding spot until acquired.
			u.ai_state = "ambush"
			u.is_aggressive = true
			var nc: Vector2 = ambush_nebula["center"]
			var nr: float   = ambush_nebula["radius"]
			u.patrol_center = nc
			# Orbit nearer the cloud edge (was 0.45/120/320) so the ambusher
			# acquires an approaching wing at a felt range on the 8x map instead
			# of only at knife distance.
			u.patrol_radius = clampf(nr * 0.55, 320.0, 700.0)
			u.patrol_angle = rng.randf() * TAU
		else:
			var spread := (float(i) - float(destroyers - 1) * 0.5) * 200.0
			var pos := Vector2(cx + rng.randf_range(-250, 250), cy + spread + rng.randf_range(-30, 30))
			pos = pos.clamp(Vector2(285, 285), Vector2(WORLD_W - 285, WORLD_H - 285))
			u = _new_enemy("destroyer", pos, rng)
			_make_aggressive(u)
		if _primary_id == -1:
			u.is_primary_target = true
			_primary_id = u.id
	# Frigate outriders stay outside the nebula — they're the visible tell. When
	# an ambush nebula is chosen, anchor them around IT (not the pack centre) so
	# they point the player at the right cloud; otherwise hold the pack line.
	var frig_cx: float = float(ambush_nebula["center"].x) if not ambush_nebula.is_empty() else cx
	var frig_cy: float = float(ambush_nebula["center"].y) if not ambush_nebula.is_empty() else cy
	for i in frigates:
		var spread := (float(i) - float(frigates - 1) * 0.5) * 160.0
		var pos := Vector2(frig_cx + rng.randf_range(-300, 300), frig_cy + spread + rng.randf_range(-30, 30))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		var f := _new_enemy("frigate", pos, rng)
		_make_aggressive(f)
	if _primary_id == -1:
		var u := _new_enemy("destroyer", Vector2(cx, cy), rng)
		_make_aggressive(u)
		u.is_primary_target = true
		_primary_id = u.id


# Pick the nebula nearest the carrier's APPROACH corridor — a point on the
# advance axis between arrival and the pack, biased so the ambush actually sits
# where the player will pass. Off-band clouds (far from the centre y-band) are
# rejected so the trap can't end up off to one side of the 8x map. Returns {}
# if no on-band nebula exists. Used by the SWEEP ambush variant.
func _pick_approach_nebula() -> Dictionary:
	var ref := Vector2(WORLD_W * 0.45, WORLD_H * 0.5)
	var y_band := WORLD_H * 0.18
	var best: Dictionary = {}
	var best_d := INF
	for h in _hazards:
		if String(h["kind"]) != "nebula":
			continue
		var hc: Vector2 = h["center"]
		if absf(hc.y - WORLD_H * 0.5) > y_band:
			continue   # off the advance band — player would never pass it
		var d: float = (hc - ref).length_squared()
		if d < best_d:
			best_d = d
			best = h
	return best


# Sample a position inside the nebula silhouette by rolling within the radius
# and confirming via _in_nebula. Caps attempts so this never spins forever;
# returns the nebula centre on exhaustion.
func _sample_inside_nebula(neb: Dictionary, rng: RandomNumberGenerator) -> Vector2:
	var c: Vector2 = neb["center"]
	var r: float   = neb["radius"]
	for _attempt in 24:
		var ang := rng.randf() * TAU
		var dist: float = sqrt(rng.randf()) * r * 0.8
		var p := c + Vector2(cos(ang), sin(ang)) * dist
		if _in_nebula(p):
			return p
	return c


func _spawn_defend() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_DEFEND_BUILD])
	# Bastion anchored left-of-centre (Hybrid pull-left): the carrier arrives at
	# x≈1415 and the station was pinned at world-centre (x≈9900) — ~8.5k px away,
	# so waves battered it before the player could arrive. DEFEND_BASTION_AX brings
	# the stand within a short cruise while leaving a "push in to relieve it" beat.
	var center := Vector2(WORLD_W * DEFEND_BASTION_AX, WORLD_H * 0.5)
	# Critical-DEFEND (HQ-adjacent under heavy push) is a fortified, four-wave
	# stand. Standard-DEFEND (any friendly sector losing ground) is the
	# baseline three-wave fight with thinner garrison.
	var is_critical: bool = _mission != null and _mission.is_critical

	# Stationary space station at sector centre. Critical-DEFEND adds 30%
	# to the station's effective hull pool — HQ approach is a fortified
	# bastion, not just a depot cluster.
	var st := TUnit.new()
	st.id = _next_id; _next_id += 1
	st.team = 0
	st.faction = _side_faction(0)
	st.unit_type = "station"
	st.is_station = true
	st.position = center
	st.hull = 1.0
	st.initial_hull = 1.0
	if is_critical:
		# Effective +30% hull. Hull is capped at 1.0 in repair logic, so we
		# scale incoming damage instead of raising the ceiling.
		st.hull_damage_mul = 1.0 / 1.3
	st.speed = 0.0
	st.accel = 0.0
	st.turn_rate = 0.0
	st.attack_power = 0.55
	st.defense = 0.04   # evasion — huge stationary fortress, very easy to hit
	st.attack_range = 180.0
	st.detect_range = 200.0
	_populate_weapons(st)
	_units[st.id] = st
	_station_id = st.id

	# Supply depots scattered around the station. Worth defending: more than
	# half lost = mission fail. Critical-DEFEND uses a tighter 2-depot ring
	# (HQ approach is fortified, not sprawling); standard uses 2-3.
	_depot_ids.clear()
	var depot_count: int = 2 if is_critical else rng.randi_range(2, 3)
	_depot_initial_count = depot_count
	for i in depot_count:
		var theta: float = rng.randf_range(0.0, TAU) + float(i) * TAU / float(depot_count)
		# Ring scaled up for 8x-map legibility (was 420–560 on the small map).
		var dist: float = rng.randf_range(1400.0, 1900.0)
		var dpos := center + Vector2(cos(theta), sin(theta)) * dist
		var d := TUnit.new()
		d.id = _next_id; _next_id += 1
		d.team = 0
		d.faction = _side_faction(0)
		d.unit_type = "transport"
		d.is_escort_target = true
		d.position = dpos
		d.destination = dpos
		d.hull = 1.0
		d.initial_hull = 1.0
		d.speed = 0.0
		d.accel = 0.0
		d.turn_rate = 0.0
		d.attack_power = 0.0
		d.defense = 0.10   # evasion — parked depot, sitting target
		d.attack_range = 0.0
		d.detect_range = 200.0
		_units[d.id] = d
		_depot_ids.append(d.id)

	# NPC garrison — sector's friendly fleet stages around the station.
	# Standard-DEFEND thins garrison ~30% (sector is being lost — fewer
	# survivors are still able to fight). Critical-DEFEND keeps full strength.
	var ffleet := _mission.friendly_fleet_snapshot if _mission else {}
	var garrison_thin: float = 1.0 if is_critical else 0.7
	var garrison_idx := 0
	for entry in [["cruisers", "cruiser"], ["destroyers", "destroyer"], ["frigates", "frigate"]]:
		var key: String = entry[0]
		var ftype: String = entry[1]
		var raw: int = int(ffleet.get(key, 0))
		var count: int = raw if is_critical else roundi(float(raw) * garrison_thin)
		for i in count:
			var theta: float = float(garrison_idx) * 0.9 + rng.randf_range(-0.2, 0.2)
			# Garrison ring scaled up for 8x-map legibility (was 220–360).
			var dist: float = rng.randf_range(750.0, 1100.0)
			var pos := center + Vector2(cos(theta), sin(theta)) * dist
			pos = pos.clamp(Vector2(200, 200), Vector2(WORLD_W - 200, WORLD_H - 200))
			_new_npc_friendly(ftype, pos, rng)
			garrison_idx += 1

	# Wave composition — derived from the sector's enemy fleet snapshot.
	# Critical-DEFEND distributes the same enemy count across 4 waves with a
	# heavier boss (cruiser + previous content); standard-DEFEND uses 3.
	_wave_data = _build_defend_waves(rng, is_critical)
	_wave_num = 0
	_wave_timer = 6.0   # First wave after 6 s
	_command_target_id = -1


func _build_defend_waves(_rng: RandomNumberGenerator, is_critical: bool = false) -> Array:
	# Pulls totals from the mission's enemy_fleet_snapshot, then distributes
	# them across waves. The final wave inherits any remainder so the climax
	# is always the heaviest. If the sector has no cruisers, a boss cruiser
	# is still spawned in the final wave as the command target (sector intel
	# guesses wrong — the enemy concentrated capitals for this assault).
	# Critical-DEFEND uses 4 waves (probe / push / pincer / boss) and bumps
	# the boss wave with an extra cruiser; standard-DEFEND uses 3.
	var efleet := _mission.enemy_fleet_snapshot if _mission else {}
	var f_total: int = maxi(int(efleet.get("frigates", 0)), 4)
	var d_total: int = maxi(int(efleet.get("destroyers", 0)), 2)
	var c_total: int = int(efleet.get("cruisers", 0))

	var waves: Array = []
	if is_critical:
		# 4-wave critical: probe / push / pincer / boss. Frigate split
		# 25/25/25/25, destroyers 0/0/50/50, cruisers all in boss + extra.
		waves = [
			{"frigates": 0, "destroyers": 0, "cruisers": 0},
			{"frigates": 0, "destroyers": 0, "cruisers": 0},
			{"frigates": 0, "destroyers": 0, "cruisers": 0},
			{"frigates": 0, "destroyers": 0, "cruisers": 0, "command": true},
		]
		var f0: int = maxi(f_total / 4, 1)
		var f1: int = maxi(f_total / 4, 1)
		var f2: int = maxi(f_total / 4, 1)
		waves[0]["frigates"] = f0
		waves[1]["frigates"] = f1
		waves[2]["frigates"] = f2
		waves[3]["frigates"] = maxi(f_total - f0 - f1 - f2, 1)
		var d2: int = maxi(d_total / 2, 1)
		waves[2]["destroyers"] = d2
		waves[3]["destroyers"] = maxi(d_total - d2, 1)
		# Boss wave: previous content + 1 extra cruiser (Phase-2 spec).
		waves[3]["cruisers"] = maxi(c_total, 1) + 1
		return waves

	# Standard 3-wave path (legacy behaviour preserved).
	waves = [
		{"frigates": 0, "destroyers": 0, "cruisers": 0},
		{"frigates": 0, "destroyers": 0, "cruisers": 0},
		{"frigates": 0, "destroyers": 0, "cruisers": 0, "command": true},
	]
	# Frigates: 30 / 30 / 40
	waves[0]["frigates"] = maxi(f_total / 3, 1)
	waves[1]["frigates"] = maxi(f_total / 3, 1)
	waves[2]["frigates"] = f_total - int(waves[0]["frigates"]) - int(waves[1]["frigates"])
	# Destroyers: 0 / 50 / 50
	waves[1]["destroyers"] = maxi(d_total / 2, 1)
	waves[2]["destroyers"] = maxi(d_total - int(waves[1]["destroyers"]), 1)
	# Cruisers: all in wave 3, plus the guaranteed command cruiser
	waves[2]["cruisers"] = maxi(c_total, 1)
	return waves


func _spawn_recon(fleet: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([_sector_seed(), 15])

	# Three scan nodes in an equilateral triangle, recentred left-of-centre
	# (Hybrid pull-left): was 0.60·W (~10.5k px from the x≈1415 arrival, so the
	# hidden-node reveal game only began after a long empty crawl). Ring widened
	# to ~2400 px so the three nodes are a deliberate patrol, not a clump.
	var center := Vector2(WORLD_W * 0.32, WORLD_H * 0.5)
	var ring_r := 2400.0
	var rotation := rng.randf_range(0.0, TAU)
	for i in 3:
		var theta: float = rotation + float(i) * TAU / 3.0
		var pos := center + Vector2(cos(theta), sin(theta)) * ring_r
		pos = pos.clamp(Vector2(1130, 1130), Vector2(WORLD_W - 1700, WORLD_H - 1130))
		_scan_nodes.append({
			"center": pos,
			"radius": SCAN_NODE_RADIUS,
			"progress": 0.0,
			"done": false,
			# Hidden by default — players must surface nodes by Scout/Stealth
			# Fighter detect sweep or Active Ping. Closest-to-carrier seed is
			# revealed below so the player has a starting handle.
			"revealed": false,
		})

	# Reveal the node closest to the player carrier so the mission has a
	# starting beacon. Other two stay hidden until detected or pinged.
	if _scan_nodes.size() > 0:
		var seed_pos := Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
		var seed_carrier: TUnit = _mission_owner_carrier()
		if seed_carrier != null:
			seed_pos = seed_carrier.position
		var nearest_idx := 0
		var nearest_d2: float = INF
		for i in _scan_nodes.size():
			var npos: Vector2 = _scan_nodes[i]["center"]
			var d2: float = seed_pos.distance_squared_to(npos)
			if d2 < nearest_d2:
				nearest_d2 = d2
				nearest_idx = i
		_scan_nodes[nearest_idx]["revealed"] = true

	# Hunters spawn in an arc on the cluster's FAR (deep-map) side so they read as
	# the sector closing on the scan from the interior — denser than the old
	# whole-map scatter (counts ×1.4), staggered via search_repath_timer into
	# loose waves the player threads rather than a wall. ai_state = "hunt".
	var hunt_x0: float = center.x
	var hunt_x1: float = WORLD_W * 0.75
	var hunt_y0: float = center.y - WORLD_H * 0.25
	var hunt_y1: float = center.y + WORLD_H * 0.25
	var frigates: int = maxi(roundi(float(maxi(int(fleet.get("frigates", 0)), 1)) * 1.4), 2)
	for i in frigates:
		var pos := Vector2(rng.randf_range(hunt_x0, hunt_x1), rng.randf_range(hunt_y0, hunt_y1))
		var u := _new_enemy("frigate", _clamp_world(pos), rng)
		u.is_stealth = true
		u.ai_state = "hunt"
		u.search_repath_timer = rng.randf_range(0.0, 4.0)  # phase-stagger
	var destroyers: int = roundi(float(int(fleet.get("destroyers", 0))) * 1.4)
	for i in destroyers:
		var pos := Vector2(rng.randf_range(hunt_x0, hunt_x1), rng.randf_range(hunt_y0, hunt_y1))
		var u := _new_enemy("destroyer", _clamp_world(pos), rng)
		u.ai_state = "hunt"
		u.search_repath_timer = rng.randf_range(0.0, 4.0)


# BATTLE archetype values (mirror MissionGenerator._try_battle classification):
#   BATTLE_MIXED_SCRAP (0) — fallback layout, mid-arena clash
#   BATTLE_CARRIER_DUEL (1) — both sides field a full carrier; long-range stage
#       so each carrier can launch its hangar before the lines meet. Primary
#       target is forced to the enemy carrier.
#   BATTLE_CRUISER_LINE (2) — no carriers, both sides ≥ 2 cruisers. Capitals
#       stack abreast (perpendicular to engagement axis) with frigates pushed
#       forward 400 px as outriders. Mid-range opening.
const BATTLE_MIXED_SCRAP := 0
const BATTLE_CARRIER_DUEL := 1
const BATTLE_CRUISER_LINE := 2

func _spawn_battle() -> void:
	# Fleet-on-fleet engagement. Enemies anchor on the right side (their usual
	# spawn corridor); friendly NPC capitals from the sector's friendly_fleet
	# stage in a forward line ahead of the carrier. The carrier and player
	# wings fly in from the left as normal. Archetype tweaks the layout —
	# CARRIER_DUEL widens the gap so carriers can launch first; CRUISER_LINE
	# stacks capitals abreast for a broadside engagement.
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_BATTLE_BUILD])

	var archetype: int = _mission.archetype if _mission else BATTLE_MIXED_SCRAP

	# Enemy side — same layout as _spawn_enemy_fleet, primary = first capital.
	var efleet := _cap_sector_fleet(_mission.enemy_fleet_snapshot if _mission \
		else {"cruisers": 1, "destroyers": 2, "frigates": 2})

	# Per-archetype anchor x (Hybrid pull-left). The lines used to anchor ~12.7–
	# 13.9k px apart (enemy at WORLD_W-1700 / 0.85·W, friendly at 5380 / 0.15·W),
	# so two capital lines crawled toward each other for ~200 s and the carrier
	# (far left) never joined. Now both stage in the left third near arrival:
	# MIXED/CRUISER ~2.8k px apart (legible "two walls collide"); CARRIER_DUEL
	# keeps a bounded ~4.1k px gap so force-launched wings actually arrive.
	var ex: float
	match archetype:
		BATTLE_CARRIER_DUEL:
			ex = 6500.0
		_:
			ex = 5200.0
	var ey := WORLD_H * 0.5
	var primary_set := false
	# Layout entries: [class_key, anchor_x, anchor_y, row_spread_y]
	# CRUISER_LINE flips to a broadside formation — capitals abreast on a
	# perpendicular line at the anchor x, frigates pushed 400 px forward as
	# outriders. Other archetypes use the legacy column layout (capitals near
	# the anchor, frigates trailing rear). row_spread_y controls the
	# perpendicular gap between same-class siblings.
	var enemy_layout: Array
	if archetype == BATTLE_CRUISER_LINE:
		enemy_layout = [
			["carriers",         ex,         ey, 360.0],
			["support_carriers", ex,         ey, 360.0],
			["cruisers",         ex,         ey, 360.0],
			["destroyers",       ex - 200.0, ey, 360.0],
			["frigates",         ex - 400.0, ey, 420.0],   # outriders ahead of the line
		]
	else:
		# Legacy MIXED_SCRAP / CARRIER_DUEL column layout. row_spread_y is 200
		# everywhere here (matches the pre-archetype hard-coded value).
		enemy_layout = [
			["carriers",         ex + 150.0, ey, 200.0],
			["support_carriers", ex +  75.0, ey, 200.0],
			["cruisers",         ex,         ey, 200.0],
			["destroyers",       ex - 300.0, ey, 200.0],
			["frigates",         ex - 550.0, ey, 200.0],
		]
	# Track every enemy carrier we mint so we can force-launch their hangars
	# in CARRIER_DUEL — we override the normal trigger-range gate so wings are
	# in the air at t=0 instead of waiting for the player line to close.
	var enemy_carriers: Array = []   # Array[TUnit] — plain Array because TUnit is an inner class
	# CARRIER_DUEL forces the carrier itself to be the primary target —
	# overrides the default "first capital spawned wins primary" pick.
	var force_primary_carrier := (archetype == BATTLE_CARRIER_DUEL)
	for u: TUnit in _lay_fleet_line(efleet, "enemy", enemy_layout, rng):
		_make_aggressive(u)   # close the gap and engage the friendly line
		if u.unit_type == "carrier":
			enemy_carriers.append(u)
		# Default primary pick: first capital. CARRIER_DUEL skips this so
		# the carrier itself can claim the slot below.
		if not primary_set and not force_primary_carrier:
			u.is_primary_target = true
			_primary_id = u.id
			primary_set = true
	# CARRIER_DUEL: promote the (first) enemy carrier to primary target.
	if force_primary_carrier and not enemy_carriers.is_empty():
		var carrier: TUnit = enemy_carriers[0]
		carrier.is_primary_target = true
		_primary_id = carrier.id
		primary_set = true
	if not primary_set:
		var u := _new_enemy("cruiser", Vector2(ex, ey), rng)
		u.ai_state = "advance"
		u.is_aggressive = true
		u.is_primary_target = true
		_primary_id = u.id

	# Friendly NPC line — staged just ahead of the carrier arrival (x≈1415) so
	# the carrier and its air wing are in support range of the clash (Hybrid
	# pull-left). Same anchor for all archetypes; the enemy ex sets the gap.
	var ffleet: Dictionary = _cap_sector_fleet(
		_mission.friendly_fleet_snapshot if _mission else {})
	var fx := 2400.0
	var fy := WORLD_H * 0.5
	var friendly_layout: Array
	if archetype == BATTLE_CRUISER_LINE:
		friendly_layout = [
			["carriers",         fx,         fy, 360.0],
			["support_carriers", fx,         fy, 360.0],
			["cruisers",         fx,         fy, 360.0],
			["destroyers",       fx + 200.0, fy, 360.0],
			["frigates",         fx + 400.0, fy, 420.0],   # outriders ahead of the line
		]
	else:
		# Legacy MIXED_SCRAP / CARRIER_DUEL column layout. row_spread_y = 200
		# matches the pre-archetype hard-coded value.
		friendly_layout = [
			["carriers",         fx - 150.0, fy, 200.0],
			["support_carriers", fx -  75.0, fy, 200.0],
			["cruisers",         fx,         fy, 200.0],
			["destroyers",       fx + 250.0, fy, 200.0],
			["frigates",         fx + 500.0, fy, 200.0],
		]
	_lay_fleet_line(ffleet, "friendly", friendly_layout, rng)

	# CARRIER_DUEL: force every enemy carrier to launch its full hangar at
	# t=0 instead of waiting for the standard trigger-range gate. The player
	# carrier (NPC carrier on the friendly side, if any) is left alone — its
	# hangar runs on its own schedule.
	if archetype == BATTLE_CARRIER_DUEL:
		for carrier: TUnit in enemy_carriers:
			_force_launch_enemy_hangar(carrier)


# Force-launch every docked wing on an enemy carrier immediately. Used by
# BATTLE_CARRIER_DUEL so both fleets meet with their hangars in the air.
func _force_launch_enemy_hangar(parent: TUnit) -> void:
	if parent.hull <= 0.0:
		return
	# Walk every wing leader (craft_idx == 0) parented to this carrier and
	# launch the whole flight via the existing launch path.
	var leaders: Array = []   # Array[TUnit] — plain Array because TUnit is an inner class
	for u: TUnit in _units.values():
		if u.team == 1 and u.is_wing and u.craft_idx == 0 \
				and u.parent_id == parent.id \
				and u.docked and u.hull > 0.0 and u.dock_timer <= 0.0:
			leaders.append(u)
	for wing: TUnit in leaders:
		_launch_enemy_wing(wing)
	# Subsequent launches (if hangar is somehow refilled) follow the normal
	# cadence; reset cooldown so the next natural launch isn't double-gated.
	parent.launch_cooldown = ENEMY_LAUNCH_INTERVAL


# Per-side ship cap on populated sector maps (BATTLE missions and ambient
# sector garrisons alike). Sector fleets can climb past 40 in a long campaign;
# spawning all of them turns a 30-fps tactical scene into a slideshow and drowns
# the player's intent. Cap each side at 40 ships, preserving capitals first
# (heaviest → lightest) and trimming the frigate swarm to fit. Win/loss
# conditions still key off the capital roster, so the strategic layer's
# bookkeeping is unaffected.
const SECTOR_FLEET_CAP := 40

func _cap_sector_fleet(fleet: Dictionary) -> Dictionary:
	var total: int = 0
	for k in fleet:
		total += int(fleet.get(k, 0))
	if total <= SECTOR_FLEET_CAP:
		return fleet
	var capped := {
		"carriers": 0, "support_carriers": 0, "cruisers": 0,
		"destroyers": 0, "frigates": 0,
	}
	var remaining: int = SECTOR_FLEET_CAP
	for k in ["carriers", "support_carriers", "cruisers", "destroyers", "frigates"]:
		var have: int = int(fleet.get(k, 0))
		var take: int = mini(have, remaining)
		capped[k] = take
		remaining -= take
		if remaining <= 0:
			break
	return capped


# Lay a fleet's capital line into the arena from a per-class layout table and
# mint one TUnit per ship. Extracted from the (previously triplicated) class→
# position loop in _spawn_enemy_fleet / _spawn_battle so ambient sector spawns
# (Part 4) reuse the exact same geometry.
#
#   fleet  — class-key → count dict (frigates / destroyers / cruisers /
#            support_carriers / carriers)
#   side   — "enemy" mints team-1 capitals via _new_enemy; "friendly" mints
#            team-0 is_npc_capital mirrors via _new_npc_friendly
#   layout — Array of [class_key, anchor_x, anchor_y, row_spread_y] entries; the
#            caller controls ordering (heaviest-first sets the primary pick) and
#            per-class anchors / spreads, preserving each call site's formation.
#   rng    — seeded generator shared with the caller for replay-stable jitter.
#
# Returns the spawned units in layout order (the caller decides primary /
# aggression / posture). Position jitter and the world-edge clamp match the
# legacy loop exactly so existing mission silhouettes are unchanged.
func _lay_fleet_line(fleet: Dictionary, side: String, layout: Array,
		rng: RandomNumberGenerator) -> Array:
	var spawned: Array = []   # Array[TUnit] — plain Array because TUnit is inner
	for entry in layout:
		var count: int = fleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * float(entry[3]) + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(285, 285), Vector2(WORLD_W - 285, WORLD_H - 285))
			var key: String = entry[0]
			var type: String
			if key == "support_carriers":
				type = "support_carrier"
			else:
				type = key.rstrip("s")
			var u: TUnit
			if side == "friendly":
				u = _new_npc_friendly(type, pos, rng)
			else:
				u = _new_enemy(type, pos, rng)
			spawned.append(u)
	return spawned


func _spawn_relieve() -> void:
	# RELIEVE: an allied fleet is already engaged and outnumbered. Friendlies
	# stage in mid-arena (closer to the player than BATTLE so the player can
	# reach them quickly); enemies are pushed forward right on top of the
	# friendly line, already inside detect range — combat is live the second
	# the carrier jumps in. Win = all enemies dead. Fail = all NPC friendlies
	# dead. Carrier-destroyed loss is universal (handled in _tick_mission).
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_RELIEVE_BUILD])

	# Wounded-start triage RNG — seeded from the sector index alone so replays of
	# the same sector show consistent triage state but different sectors feel
	# fresh. Kept separate from `rng` (which seeds positions) so adding/removing
	# wounding logic doesn't shift formation jitter.
	var triage_rng := RandomNumberGenerator.new()
	triage_rng.seed = SimRand.mix([_sector_seed(), _SALT_RELIEVE_TRIAGE])

	# Friendly NPC line — anchored just ahead of the carrier's arrival (Hybrid
	# pull-left). Was mid-arena (0.55·W ≈ 10.9k px) while the carrier arrives at
	# x≈1415, so the 25%-hull critical ally died long before the player could
	# reach it. Now the relief is a short cruise; the enemy line still spawns on
	# the deep-map side (fx + 700) pursuing toward the carrier.
	var ffleet: Dictionary = _mission.friendly_fleet_snapshot if _mission else {}
	var fx := 1415.0 + RELIEVE_ALLY_STANDOFF
	var fy := WORLD_H * 0.5
	var allies: Array = []
	for entry in [
		["carriers",         fx - 150.0, fy, 120.0],
		["support_carriers", fx -  75.0, fy, 150.0],
		["cruisers",         fx,         fy, 180.0],
		["destroyers",       fx + 200.0, fy, 240.0],
		["frigates",         fx + 400.0, fy, 320.0],
	]:
		var count: int = ffleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * 200.0 + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(285, 285), Vector2(WORLD_W - 285, WORLD_H - 285))
			var fkey: String = entry[0]
			var ftype: String
			if fkey == "support_carriers":
				ftype = "support_carrier"
			else:
				ftype = fkey.rstrip("s")
			allies.append(_new_npc_friendly(ftype, pos, rng))

	# Wounded-start state — allies are already engaged and bloodied. Most spawn
	# at 40–85% hull; one designated "critical" ally spawns at 25%. Critical pick
	# = highest-class ally (carrier > support_carrier > cruiser > destroyer >
	# frigate); ties broken by spawn order (first spawned wins).
	var critical_idx: int = -1
	var critical_rank: int = -1
	for i in allies.size():
		var rank: int = int(_RELIEVE_CRITICAL_RANK.get(allies[i].unit_type, 0))
		if rank > critical_rank:
			critical_rank = rank
			critical_idx = i
	for i in allies.size():
		var u: TUnit = allies[i]
		if i == critical_idx:
			u.hull = 0.25
			u.is_critical_ally = true
		else:
			u.hull = triage_rng.randf_range(0.4, 0.85)

	# Enemy line — pushed forward into the friendly formation. Already in
	# detect range, so they spawn straight into pursue/attack. Primary target
	# = first enemy capital so the briefing arrow has something to point at.
	var efleet := _mission.enemy_fleet_snapshot if _mission \
		else {"cruisers": 2, "destroyers": 4, "frigates": 4}
	var ex := fx + 700.0
	var ey := fy
	var primary_set := false
	for entry in [
		["carriers",         ex + 150.0, ey, 120.0],
		["support_carriers", ex +  75.0, ey, 150.0],
		["cruisers",         ex,         ey, 180.0],
		["destroyers",       ex - 250.0, ey, 280.0],
		["frigates",         ex - 450.0, ey, 400.0],
	]:
		var count: int = efleet.get(entry[0], 0)
		for i in count:
			var spread := float(i) - float(count - 1) * 0.5
			var pos := Vector2(
				float(entry[1]) + rng.randf_range(-60, 60),
				float(entry[2]) + spread * 200.0 + rng.randf_range(-40, 40)
			)
			pos = pos.clamp(Vector2(285, 285), Vector2(WORLD_W - 285, WORLD_H - 285))
			var ekey: String = entry[0]
			var etype: String
			if ekey == "support_carriers":
				etype = "support_carrier"
			else:
				etype = ekey.rstrip("s")
			var u := _new_enemy(etype, pos, rng)
			u.ai_state = "advance"
			u.is_aggressive = true
			if not primary_set:
				u.is_primary_target = true
				_primary_id = u.id
				primary_set = true
	if not primary_set:
		var u := _new_enemy("cruiser", Vector2(ex, ey), rng)
		u.ai_state = "advance"
		u.is_aggressive = true
		u.is_primary_target = true
		_primary_id = u.id


func _new_npc_friendly(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TUnit:
	# Mirrors _new_enemy but team 0 with is_npc_capital = true. Same stat table
	# (ENEMY_STATS) — capital ships of either side share the same tuning.
	var side_f: int = _side_faction(0)
	var stats: Array = _npc_stats(type, side_f)
	var u := TUnit.new()
	u.id = _next_id; _next_id += 1
	u.team = 0
	_stamp_faction(u, side_f)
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
	u.ai_state = "advance"   # active battle — close on the enemy line
	u.is_aggressive = true
	_populate_weapons(u)
	# Match _new_enemy: NPC capitals fight at their longest-weapon envelope.
	var longest_weapon_range: float = _max_weapon_range(u)
	if longest_weapon_range > u.attack_range:
		u.attack_range = longest_weapon_range
	_units[u.id] = u
	_faction_spawned(u)
	return u


func _spawn_escort(is_resupply: bool) -> void:
	if is_resupply:
		_spawn_escort_resupply()
		return

	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([_sector_seed(), 16])
	# Lane shortened to the left third (Hybrid): RESUPPLY_LANE_END_FRAC·W instead
	# of crossing the whole 19k-px map (a ~3-minute crawl that implicitly required
	# time-accel). Fictionally correct too — supply is pushed INTO the contested
	# sector, not across the entire enemy hemisphere.
	var start_pos := Vector2(620.0, WORLD_H * 0.5 + rng.randf_range(-100, 100))
	var dest_pos  := Vector2(WORLD_W * RESUPPLY_LANE_END_FRAC, WORLD_H * 0.5 + rng.randf_range(-80, 80))
	_escort_dest = dest_pos

	var et := TUnit.new()
	et.id = _next_id; _next_id += 1
	et.team = 0
	et.faction = _side_faction(0)
	et.unit_type = "transport"
	et.is_escort_target = true
	et.position = start_pos
	et.destination = dest_pos
	et.hull = 1.0
	et.initial_hull = 1.0
	et.speed = 130.0
	et.accel = 60.0
	et.turn_rate = 0.8
	et.attack_power = 0.0
	et.defense = 0.25   # evasion — moving freighter, modest jink under fire
	et.attack_range = 0.0
	et.detect_range = 200.0
	_units[et.id] = et
	_escort_id = et.id

	# Blocking enemy along the route (single block for ESCORT non-resupply)
	for i in 2:
		var t := float(i + 1) / 3.0
		var ex: float = lerp(start_pos.x, dest_pos.x, t)
		var pos := Vector2(ex, WORLD_H * 0.5 + rng.randf_range(-220, 220))
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		_new_enemy("destroyer" if i == 0 else "frigate", pos, rng)
	# Intercept frigates near destination. Deterministic count (Agent #5) — the
	# surrounding positions already draw from the sector-seeded `rng`; only the
	# count was a bare randi_range.
	for _i in SimRand.randi_range_key(SimRand.mix([_sector_seed(), 17]), 2, 3):
		var pos := Vector2(
			dest_pos.x + rng.randf_range(-400, -80),
			dest_pos.y + rng.randf_range(-300, 300)
		)
		pos = pos.clamp(Vector2(100, 100), Vector2(WORLD_W - 100, WORLD_H - 100))
		_new_enemy("frigate", pos, rng)


# ESCORT_RESUPPLY — 3-transport friendly convoy from the player corridor toward
# a destination jump point on the enemy side of the sector. Spawns enemies on a
# seeded ambush schedule keyed on the target sector index: half of the sector's
# nebulas hide a frigate at the edge nearest the route, plus a destroyer
# anchor block at the route midpoint and 2-3 frigates near the destination.
# When the map has no nebulas (rare; _spawn_hazards always tries) we fall back
# to the static block layout the legacy path used.
func _spawn_escort_resupply() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_ESCORT_RESUP])

	# Lane shortened to the left third (Hybrid) — see _spawn_escort. ~7.7k px at
	# ~130 px/s ≈ 60 s: a tense gauntlet, not a cross-map commute.
	var start_pos := Vector2(620.0, WORLD_H * 0.5 + rng.randf_range(-100, 100))
	var dest_pos  := Vector2(WORLD_W * RESUPPLY_LANE_END_FRAC, WORLD_H * 0.5 + rng.randf_range(-80, 80))
	_escort_dest = dest_pos

	# Spawn 3 transports in column, 220 px apart, all bound for the destination.
	# craft_idx == 0 is the lead — flagged is_escort_target so the existing
	# top-bar / minimap / inspect code targets the convoy as one entity.
	var dir := (dest_pos - start_pos).normalized()
	_resupply_transport_ids.clear()
	_resupply_delivered = 0
	for i in RESUPPLY_CONVOY_SIZE:
		var pos := start_pos - dir * float(i) * 220.0
		var t := TUnit.new()
		t.id = _next_id; _next_id += 1
		t.team = 0
		t.faction = _side_faction(0)
		t.unit_type = "transport"
		t.is_escort_target = true
		t.position = pos
		t.destination = dest_pos
		t.facing = dir.angle()
		t.hull = 1.0
		t.initial_hull = 1.0
		t.speed = 130.0   # outruns the carrier → forward-screen vs trail-guard choice
		t.accel = 60.0
		t.turn_rate = 0.8
		t.attack_power = 0.0
		t.defense = 0.25
		t.attack_range = 0.0
		t.detect_range = 200.0
		_units[t.id] = t
		_resupply_transport_ids.append(t.id)
	# Lead transport carries the legacy escort id so HUD primary-target tracking
	# (top bar, escort marker) keeps pointing at the convoy spearhead.
	_escort_id = _resupply_transport_ids[0]

	# Hazard-driven ambush schedule. Seeded RNG (above) so the same sector
	# always yields the same ambush layout; lets a player who failed once
	# learn the trap on a retry.
	var nebula_centers: Array[Vector2] = []
	var nebula_radii: Array[float] = []
	for h in _hazards:
		if String(h["kind"]) == "nebula":
			nebula_centers.append(h["center"] as Vector2)
			nebula_radii.append(float(h["radius"]))

	var any_nebula_ambush := false
	if not nebula_centers.is_empty():
		# For each nebula on the map, 50% chance to plant a frigate inside, at
		# the blob edge nearest the convoy route. The frigate detect range is
		# halved (mirrors the NEBULA_SENSOR_MULT obscuration the player gets)
		# so the convoy can slip past unless it strays close. ai_state stays
		# "patrol" with patrol_center inside the cloud — the existing capital
		# AI flips to pursue once detect_range catches a target, giving the
		# ambush the desired "lurk then pounce" feel without a new state.
		var nebula_ambush_count := 0
		for i in nebula_centers.size():
			if nebula_ambush_count >= 2:
				break   # cap nebula ambushers so difficulty-3 stays difficulty-3
			if rng.randf() >= 0.5:
				continue
			var nc: Vector2 = nebula_centers[i]
			var nr: float = nebula_radii[i]
			# Project the nebula centre onto the route line (start → dest).
			var route_pt := _closest_point_on_segment(start_pos, dest_pos, nc)
			# Lane-band guard: on the shortened lane most of the 8x map's nebulas
			# are nowhere near the route, so only ambush from clouds the convoy
			# actually passes through.
			if route_pt.distance_to(nc) > nr + 400.0:
				continue
			# Pick the edge point nearest the route. Clamp to a reduced radius so
			# the spawn lands solidly inside the cloud, not hugging the rim.
			var to_route := route_pt - nc
			var inset_r: float = maxf(0.0, nr - 80.0)
			var spawn_pos := nc
			if to_route.length() > 0.01:
				spawn_pos = nc + to_route.normalized() * inset_r
			spawn_pos = spawn_pos.clamp(Vector2(100, 100),
				Vector2(WORLD_W - 100, WORLD_H - 100))
			var f := _new_enemy("frigate", spawn_pos, rng)
			f.detect_range *= NEBULA_SENSOR_MULT
			f.patrol_center = spawn_pos
			f.patrol_radius = minf(f.patrol_radius, maxf(60.0, inset_r * 0.5))
			f.ai_state = "patrol"
			any_nebula_ambush = true
			nebula_ambush_count += 1

	if any_nebula_ambush:
		# Three staged pressure beats along the (now short) lane so the gauntlet
		# stays live between the nebula ambushes instead of one mid-route block:
		#   t≈0.30 — frigate pair (first contact)
		#   t≈0.55 — destroyer (the "punch through or screen" decision)
		#   t≈0.85 — 2-3 frigates as the final block at the destination
		for _i in 2:
			var b1 := start_pos.lerp(dest_pos, 0.30) \
				+ Vector2(rng.randf_range(-160.0, 160.0), rng.randf_range(-260.0, 260.0))
			_new_enemy("frigate", _clamp_world(b1), rng)
		var mid := start_pos.lerp(dest_pos, 0.55)
		mid.y += rng.randf_range(-220.0, 220.0)
		_new_enemy("destroyer", _clamp_world(mid), rng)
		var final_block := rng.randi_range(2, 3)
		for _i in final_block:
			var pos := dest_pos + Vector2(
				rng.randf_range(-400.0, -80.0),
				rng.randf_range(-300.0, 300.0)
			)
			_new_enemy("frigate", _clamp_world(pos), rng)
	else:
		# No nebulas on the map — fall back to the static block layout the
		# legacy escort path used so the mission still has bite.
		for i in 3:
			var t: float = float(i + 1) / 4.0
			var ex: float = lerp(start_pos.x, dest_pos.x, t)
			var pos := Vector2(ex, WORLD_H * 0.5 + rng.randf_range(-220.0, 220.0))
			pos = pos.clamp(Vector2(100, 100),
				Vector2(WORLD_W - 100, WORLD_H - 100))
			_new_enemy("destroyer" if i == 0 else "frigate", pos, rng)
		for _i in rng.randi_range(2, 3):
			var pos := Vector2(
				dest_pos.x + rng.randf_range(-400.0, -80.0),
				dest_pos.y + rng.randf_range(-300.0, 300.0)
			)
			pos = pos.clamp(Vector2(100, 100),
				Vector2(WORLD_W - 100, WORLD_H - 100))
			_new_enemy("frigate", pos, rng)


# Closest point on segment AB to P. Used by _spawn_escort_resupply to find the
# nebula-edge spawn point nearest the convoy route.
func _closest_point_on_segment(a: Vector2, b: Vector2, p: Vector2) -> Vector2:
	var ab := b - a
	var len2 := ab.length_squared()
	if len2 <= 0.0001:
		return a
	var t := clampf((p - a).dot(ab) / len2, 0.0, 1.0)
	return a + ab * t


# LOGISTIC_STRIKE — enemy supply convoy crossing the sector. The transports
# (team 1) move in column from a jump-in point on the right side toward a
# jump-out point further along the same enemy edge, escorted by a destroyer
# and a pair of frigates.
#
# Tiered outcome (see docs/mission-types.md #7):
# the mission ends as soon as every transport is gone (destroyed or escaped);
# the count of destroyed non-decoy transports drives outcome_tier 0–3 and the
# scaled production debit applied to the sector.
#
# Convoy composition is driven by `_mission.archetype`:
#   0 — 3× PLAIN
#   1 — 1× HEAVY  +  1× PLAIN +  1× FAST
#   2 — 1× HEAVY  +  1× ARMED +  1× DECOY
func _spawn_logistic_strike(_fleet: Dictionary) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), _SALT_LOGI_STRIKE])

	# Convoy lane CROSSES the player's front-left arc (Hybrid rework): the old
	# lane lived entirely in the right half and ran diagonally AWAY toward the
	# far corner, so intercepting it from the x≈1415 arrival was an unwinnable
	# stern-chase. Now it enters upper-left-of-centre and exits mid-right, cutting
	# across the carrier's launch arc — the decision becomes "cut the line off"
	# (perpendicular intercept), not "tail-chase". Lane ≈11.8k px at ~90 px/s
	# ≈ 130 s, ample to launch wings onto a crossing vector.
	var entry := Vector2(WORLD_W * 0.30, WORLD_H * 0.12)
	var exit  := Vector2(WORLD_W * 0.78, WORLD_H * 0.62)

	_logistic_transport_ids.clear()
	_logistic_escaped = 0

	var archetype: int = _mission.archetype if _mission else 0
	var variants: Array[String] = []
	match archetype:
		1:
			variants.assign(["HEAVY", "PLAIN", "FAST"])
		2:
			variants.assign(["HEAVY", "ARMED", "DECOY"])
		_:
			variants.assign(["PLAIN", "PLAIN", "PLAIN"])

	var dir := (exit - entry).normalized()
	for i in variants.size():
		var v: String = variants[i]
		# Column stagger — first transport at the front, others trail behind.
		var t: float = float(i) * 220.0
		var pos := entry - dir * t
		var u := TUnit.new()
		u.id = _next_id; _next_id += 1
		u.team = 1
		u.faction = _side_faction(1)
		u.unit_type = "transport"
		u.position = pos
		u.destination = exit
		u.facing = dir.angle()
		u.hull = 1.0
		u.initial_hull = 1.0
		u.speed = 90.0     # base; HEAVY/FAST scale off this below
		u.accel = 40.0
		u.turn_rate = 0.7
		u.attack_power = 0.0
		u.defense = 0.20   # evasion — convoy transport, light jink
		u.attack_range = 0.0
		u.detect_range = 0.0
		u.variant = v
		# Per-variant stat tweaks. ARMED also mounts a single rear-arc L_CANNON
		# below; DECOY flags itself out of the kill tally.
		match v:
			"HEAVY":
				u.hull = 2.0
				u.initial_hull = 2.0
				u.speed = 63.0    # 0.7× base
			"FAST":
				u.speed = 126.0   # 1.4× base
			"ARMED":
				# Rear cannon so the transport bites if a wing chases it on the
				# tail. Mirrors the wing rear-turret pattern from WEAPONS_TABLE
				# (see HEAVY_FIGHTER / BOMBER rear cannons). ordnance "none" —
				# the transport doesn't drain carrier stores. attack_power must
				# be > 0 for damage rolls to register.
				u.attack_power = 0.5
				u.attack_range = 240.0
				u.detect_range = 500.0
				u.weapons = [{
					"kind":         "cannon",
					"ordnance":     "none",
					"arc_center":   PI,
					"arc_half":     1.57080,   # ARC_REAR (180° total)
					"range":        240.0,
					"cd_max":       0.9,
					"cd":           0.0,
					"damage_mul":   0.5,
					"bias_capital": 1.0,
					"bias_fighter": 1.3,
					"hp_x":         0.0,
					"hp_y":         5.0,
					"torpedo_turn_mul": 1.0,
				}]
			"DECOY":
				u.is_decoy = true
		_units[u.id] = u
		_logistic_transport_ids.append(u.id)

	# Tag the lead transport as the primary mission marker so the HUD points
	# the player at the convoy.
	if not _logistic_transport_ids.is_empty():
		var lead: TUnit = _units[_logistic_transport_ids[0]]
		lead.is_primary_target = true
		_primary_id = lead.id

	# Escorts — one destroyer flying alongside the column plus two frigates
	# on flank. They patrol-aggro the player's wings as soon as they enter
	# detect range. Numbers are deliberately modest: the convoy is the prize,
	# not a fleet engagement.
	var escort_anchor := entry + (exit - entry) * 0.25
	var d := _new_enemy("destroyer", escort_anchor + Vector2(120.0, 0.0), rng)
	_make_aggressive(d)
	for j in 2:
		var fpos := escort_anchor + Vector2(
			rng.randf_range(-180.0, 180.0),
			rng.randf_range(-260.0, 260.0)
		)
		var f := _new_enemy("frigate", fpos, rng)
		_make_aggressive(f)


# ---------------------------------------------------------------------------
# Wave / encounter helpers
# ---------------------------------------------------------------------------

func _defend_bastion_pos() -> Vector2:
	# The live station position if spawned, else the deterministic bastion anchor.
	if _station_id in _units:
		return _units[_station_id].position
	return Vector2(WORLD_W * DEFEND_BASTION_AX, WORLD_H * 0.5)


func _clamp_world(p: Vector2) -> Vector2:
	return p.clamp(Vector2(285, 285), Vector2(WORLD_W - 285, WORLD_H - 285))


func _spawn_next_wave() -> void:
	if _wave_num >= _wave_data.size():
		_all_waves_spawned = true
		return
	var wave: Dictionary = _wave_data[_wave_num]
	_wave_num += 1
	_notif("WAVE %d INCOMING" % _wave_num, 4.0)

	# Deterministic (Agent #5): was rng.randomize(). Keyed on the WAVE NUMBER
	# rather than the sim tick — the wave timer already fires on the same tick on
	# every peer, and a wave-keyed stream keeps the layout stable if the timing
	# is ever re-tuned.
	var wave_key: int = SimRand.mix([_sector_seed(), _SALT_DEFEND_WAVE, _wave_num])
	var rng := RandomNumberGenerator.new()
	rng.seed = wave_key

	# Critical-DEFEND uses asymmetric origins to pressure the player from
	# multiple flanks: wave 1 right-edge (legacy), wave 2 opposite edge,
	# wave 3 pincer (two simultaneous origins), wave 4 boss single origin.
	# Standard-DEFEND keeps the single-origin-per-wave pattern.
	var is_critical_defend: bool = _mission != null \
			and _mission.is_critical \
			and _mission.mission_type == MissionData.MissionType.DEFEND
	var is_boss_wave: bool = bool(wave.get("command", false))

	# Wave origins are BASTION-RELATIVE (Hybrid pull-left): with the station at
	# 0.32·W, far-edge jump points would put waves ~13k px away. Standoff-ring the
	# bastion so waves jump in within carrier-serviceable range and the critical
	# pincer arms actually converge on the stand.
	var bastion := _defend_bastion_pos()
	if is_critical_defend and _wave_num == 3 and not is_boss_wave:
		# Pincer wave — split composition in half across the top + bottom flanks.
		var p0: Vector2 = bastion + Vector2(0.0, -DEFEND_WAVE_STANDOFF)
		var p1: Vector2 = bastion + Vector2(0.0,  DEFEND_WAVE_STANDOFF)
		_spawn_defend_wave_at(_split_wave(wave, 0), _clamp_world(p0), rng, is_boss_wave)
		_spawn_defend_wave_at(_split_wave(wave, 1), _clamp_world(p1), rng, is_boss_wave)
	else:
		var origin: Vector2
		if is_critical_defend and _wave_num == 2:
			# Opposite-flank push (top or bottom of the bastion).
			# Deterministic flank flip (Agent #5) — was a bare randi() % 2.
			var fy: float = -DEFEND_WAVE_STANDOFF \
				if SimRand.chance(SimRand.mix([wave_key, 1]), 0.5) \
				else DEFEND_WAVE_STANDOFF
			origin = bastion + Vector2(0.0, fy)
		else:
			# Enemy-side push (deeper map, right of the bastion). Used by standard
			# waves and critical wave 1 / boss. Jittered in y so repeats vary.
			# Deterministic jitter (Agent #5) — was a bare randf_range.
			origin = bastion + Vector2(DEFEND_WAVE_STANDOFF,
				SimRand.randf_range_key(SimRand.mix([wave_key, 2]),
					-WORLD_H * 0.18, WORLD_H * 0.18))
		_spawn_defend_wave_at(wave, _clamp_world(origin), rng, is_boss_wave)

	if _wave_num >= _wave_data.size():
		_all_waves_spawned = true


func _spawn_defend_wave_at(wave: Dictionary, origin: Vector2,
		rng: RandomNumberGenerator, is_boss_wave: bool) -> void:
	# Spawn one half-or-whole wave's units at a single origin. Extracted from
	# _spawn_next_wave so the pincer path can call it twice.
	var command_assigned := false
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
				u.is_aggressive = true
			# Boss wave: tag the first cruiser as the command target. Killing
			# it ends the mission in victory immediately.
			if is_boss_wave and not command_assigned and entry[1] == "cruiser":
				u.is_primary_target = true
				_command_target_id = u.id
				_primary_id = u.id
				command_assigned = true
				_notif("COMMAND CRUISER DETECTED", 4.0)


func _split_wave(wave: Dictionary, half_idx: int) -> Dictionary:
	# Returns half of the wave composition. half_idx 0 takes ceil-half of
	# every class (so an odd count goes to the first origin); half_idx 1
	# takes the remainder. Drops the "command" flag — pincer waves are not
	# boss waves in the critical-DEFEND timeline.
	var out: Dictionary = {}
	for key in ["frigates", "destroyers", "cruisers"]:
		var total: int = int(wave.get(key, 0))
		var first_half: int = (total + 1) / 2
		out[key] = first_half if half_idx == 0 else total - first_half
	return out


func _maybe_stealth_encounter() -> void:
	if _jump_points.is_empty():
		return
	# Deterministic (Agent #7): the encounter's FIRING tick is already a
	# SimRandom roll (see the _encounter_timer branch in _sim_step), but the
	# jump-point pick, the count and the per-frigate offsets were bare global
	# RNG plus an rng.randomize() — three ways for the same encounter to spawn
	# differently on each peer. All keyed on the firing tick.
	var enc_key: int = SimRand.mix([_sector_seed(), _SALT_STEALTH_PICK, _sim_tick])
	var jp: Vector2 = _jump_points[
		SimRand.randi_range_key(enc_key, 0, _jump_points.size() - 1)]
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([enc_key, 1])
	_notif("UNIDENTIFIED CONTACT", 3.0)
	for _i in SimRand.randi_range_key(SimRand.mix([enc_key, 2]), 1, 2):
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


# Base anchor for the current sector (Part 6). A sector holds the base of
# WHICHEVER SIDE CONTROLS IT — the rule is the exact mirror of the original
# "friendly sectors have a base", read through _side_control:
#
#   control == FRIENDLY -> side 0's base      (SectorData.has_friendly_base)
#   control == ENEMY    -> side 1's base      (new, §11.9 hazard 7)
#   control == CONTESTED-> no base for either
#
# Checked against SectorControl's semantics rather than assumed: the enum is
# absolute, not viewer-relative (FRIENDLY means side 0 holds it, ENEMY side 1),
# the three values are mutually exclusive so at most one base can exist here,
# and SectorMapGenerator gives the enemy origin ENEMY control at generation
# exactly as it gives HQ FRIENDLY — so side 1 opens the campaign with a base
# for the same structural reason side 0 does, and loses it the same way.
#
# Everything read here is synchronized war state: the sector index and that
# sector's control value. No _local_team, no _selected_id, no roster lookup —
# a client renders a sector it is not in and must agree about its base.
#
# Cleared (ZERO / -1) on a CONTESTED sector so the dock gates read false.
# Called from _spawn_sector_contents on every sector load.
func _spawn_sector_base() -> void:
	_base_pos = Vector2.ZERO
	_base_side = -1
	_docked_at_base.clear()
	if _current_sector_idx < 0 or _current_sector_idx >= WarStateManager.sectors.size():
		return
	var sec: SectorData = WarStateManager.sectors[_current_sector_idx]
	for side: int in [0, 1]:
		if sec.control == _side_control(side):
			_base_side = side
			_base_pos = _base_anchor(side)
			return


# Where side `side` keeps its base: in from ITS OWN map edge, outboard of its
# carrier arrival lane. The mirror of _carrier_spawn_anchor's `ax`, so the two
# sides' geometry is identical rather than side-0 shaped.
func _base_anchor(side: int) -> Vector2:
	var ax: float = BASE_EDGE_INSET if side == 0 else WORLD_W - BASE_EDGE_INSET
	return Vector2(ax, WORLD_H * 0.5)


# True when the LOCAL commander's own carrier is parked within DOCK_RADIUS of
# its OWN SIDE's base. Gate for the SHOP / DRYDOCK context buttons + the free
# wing-replenish dock, all of which act on the local commander's flat state.
# Resolved through _carrier_of, not _carrier_id: in a bot-only instance
# _carrier_id anchors on a bot's carrier, whose docking must not replenish the
# local roster (§11.9 hazard 3).
func _carrier_at_friendly_base() -> bool:
	return _commander_at_friendly_base(GameManager.local_peer_id)


# True when commander `pid`'s own carrier is parked within DOCK_RADIUS of the
# base belonging to pid's OWN SIDE. The sim-side form of the gate: the dock
# replenish and the base-service commands (§11.9 hazard 7) evaluate it for the
# commander that issued them, so it reads only synchronized state.
#
# The side test is relative, not "side 0 only" as it was: a commander docks at
# its own side's base and never at the other side's, whichever side that is.
# That is what makes the eight base-service commands reachable for an enemy-side
# human — before this, _base_service_allowed silently dropped every one of them
# and a side-1 roster could only degrade over a campaign.
func _commander_at_friendly_base(pid: int) -> bool:
	if _base_side < 0 or _base_pos == Vector2.ZERO:
		return false
	if CampaignCmds.side_of(pid) != _base_side:
		return false
	var c: TUnit = _carrier_of(pid)
	if c == null or c.hull <= 0.0:
		return false
	return c.position.distance_to(_base_pos) <= DOCK_RADIUS


# Free base-dock wing replenish for commander `pid` (its own roster — the flat
# GameManager fields for the local commander, its PlayerState for anyone else).
# Replacement pilots draw from a SimRandom key over synchronized state (match /
# campaign seed, sim tick, commander), so every lockstep client mints the same
# pilot. The notification is local feedback for the local commander only.
func _replenish_commander_at_base(pid: int) -> void:
	var target: Object = CampaignCmds.commander(pid)
	if target == null:
		return
	var key: int = SimRand.mix([_SALT_BASE_DOCK, NetManager.match_seed,
		WarStateManager.campaign_seed, _current_sector_idx, _sim_tick, pid])
	GameManager.replenish_roster_at_base(target.wings, key)
	CampaignCmds.sync_local(target)
	if pid == GameManager.local_peer_id:
		_notif("WINGS REPLENISHED — DOCK AT DRYDOCK TO REPAIR HULL", 3.0)


# Base-service commands (shop, loadout, armory, upgrade, drydock) re-check, on
# the tick they execute, that the issuing commander's carrier is docked at ITS
# OWN SIDE's base (§11.9 hazard 7). The UI gate is client-local and a command
# lands a few ticks after the click, so in a networked match the sim decides.
# Single-player keeps the UI gate alone (the command applies on the click).
# The gate is the same one for both sides — an enemy-side human parked at an
# ENEMY-controlled sector's base passes it exactly as a side-0 human does at a
# FRIENDLY one.
func _base_service_allowed(pid: int) -> bool:
	if not _mp_active():
		return true
	return _commander_at_friendly_base(pid)


# Travel/navigation gate (Part 8). Jumping between sectors is allowed while a
# mission is live ("active") OR after it has resolved ("resolved", post-debrief —
# pure navigation, no failure, no debrief). The brief success/failure banner
# window ("success" / "failure", before the debrief overlay opens) blocks travel.
func _can_navigate() -> bool:
	# Inter-sector travel is campaign-only (a TRAVEL_JUMP command, §11.4). A
	# skirmish has no strategic layer to travel on; _travel_jps is already empty
	# there (see _spawn_sector_contents) and this is the explicit second gate.
	if _mp_skirmish():
		return false
	return _mission_state == "active" or _mission_state == "resolved"


func _carrier_on_travel_jp() -> int:
	if not (_carrier_id in _units):
		return -1
	var c: TUnit = _units[_carrier_id]
	if c.hull <= 0.0:
		return -1
	for jp in _travel_jps:
		var jp_pos: Vector2 = jp["pos"]
		if c.position.distance_to(jp_pos) <= TRAVEL_JP_RADIUS:
			return int(jp["neighbor_idx"])
	return -1


# Control-state tint for a sector index — friendly green / contested amber /
# enemy red. Used to colour travel jump-point blips by destination.
func _sector_control_color(idx: int) -> Color:
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return C_DIM
	match WarStateManager.sectors[idx].control:
		SectorData.SectorControl.FRIENDLY:
			return C_FRIENDLY
		SectorData.SectorControl.CONTESTED:
			return C_WARN
		_:
			return C_ENEMY


# Display name for a sector index (fallback when out of range).
func _sector_name_for(idx: int) -> String:
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return "???"
	return WarStateManager.sectors[idx].sector_name


func _depots_lost() -> int:
	# Count depots that have been destroyed (either erased from _units or
	# hull <= 0). Used by DEFEND to fail when more than half are lost.
	var lost := 0
	for did in _depot_ids:
		if did in _units:
			var u: TUnit = _units[did]
			if u.hull <= 0.0:
				lost += 1
		else:
			lost += 1
	return lost


func _all_npc_friendlies_dead() -> bool:
	# Returns true once every NPC capital from the friendly fleet snapshot is
	# destroyed. Used by RELIEVE to fail the mission when there's nothing
	# left to relieve. Returns false if no NPC friendlies were ever spawned
	# (defensive — RELIEVE always spawns at least one).
	var any_spawned := false
	for u in _units.values():
		if u.is_npc_capital:
			any_spawned = true
			if u.hull > 0.0:
				return false
	return any_spawned


func _notif(msg: String, ttl: float) -> void:
	if _hidden:
		return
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
	for i in _scan_nodes.size():
		var node: Dictionary = _scan_nodes[i]
		# Hidden nodes draw nothing — no marker, no halo. The player must
		# surface them with Scout/Stealth Fighter detect or Active Ping.
		if not bool(node.get("revealed", false)):
			continue
		var ssp := w2s(node["center"] as Vector2)
		var sr: float  = float(node["radius"]) * cam_zoom
		var done: bool = node["done"]
		var amb: float = 0.06 if done else 0.12
		# Ambient ring
		draw_arc(ssp, sr, 0.0, TAU, 48,
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, amb), 1.0)
		# Progress arc — full ring when done
		if done:
			draw_arc(ssp, sr, 0.0, TAU, 48,
				Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.30), 1.5)
		else:
			var pct: float = float(node["progress"]) / SCAN_NODE_DURATION
			if pct > 0.0:
				draw_arc(ssp, sr, -PI * 0.5, -PI * 0.5 + pct * TAU, 48,
					Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.55 + abs(sin(_pulse)) * 0.2), 2.0)
		# Center dot
		draw_arc(ssp, 5.0, 0.0, TAU, 12,
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.5 if done else 1.0), 1.5)
		# Label
		if _on_screen(ssp, sr + 20.0):
			var label := "NODE %d  DONE" % (i + 1) if done else "NODE %d" % (i + 1)
			draw_string(ThemeDB.fallback_font, ssp + Vector2(sr + 4, 4),
				label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
