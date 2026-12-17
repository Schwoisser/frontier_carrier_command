extends RefCounted

# Camera, palette, display thresholds and weapon appearance.

# Seconds a missile / torpedo / bolt shows a launch flash at its muzzle.
const PROJ_MUZZLE_TIME: float = 0.08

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

const _STARFIELD_PARALLAX := [0.15, 0.45, 0.75]
const _STARFIELD_COUNTS   := [80,   120,  80]
const _GALAXY_PARALLAX    := 0.35

# Minimap rect
const MM_X := 1110.0
const MM_Y :=  590.0
const MM_W :=  162.0
const MM_H :=  122.0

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

# Far-zoom clutter control for the per-unit hull bar (render only):
#   below HULL_BAR_FOLLOWER_ZOOM a wing follower draws none (its leader's
#   bar stands for the wing); below HULL_BAR_DAMAGED_ZOOM only a damaged hull
#   draws one. The selected unit always keeps its bar.
const HULL_BAR_FOLLOWER_ZOOM: float = 0.30
const HULL_BAR_DAMAGED_ZOOM: float = 0.10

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

# Capital sprites render 2× larger than small craft to make the size hierarchy
# read at a glance. Applied by pre-scaling the (fwd, perp) basis vectors fed
# into _svg_pt before drawing — every _svg_*-helper call inherits the scale.
# draw_circle radii and dashed-poly dash widths in capital blip functions are
# multiplied by this constant manually since they don't go through the basis.
const _CAP_SPRITE_SCALE := 2.0

# Capital ship blips
#
# Geometry mirrors the SVG sprite sheet. Capital ships use a fixed orientation
# (no facing rotation) — fwd/perp are world-aligned.

const _CAP_FWD  := Vector2(0, -1)   # SVG -y → world up
const _CAP_PERP := Vector2(1,  0)   # SVG +x → world right

# Order rosette geometry (§16)
const ROSETTE_R_OUT := 92.0
const ROSETTE_R_IN  := 32.0
const ROSETTE_SLICES := 6
const ROSETTE_LABELS := ["ESCORT", "ATTACK", "STRIKE",
	"PATROL", "RECALL", "RECON"]

# Render cull margin (px) for shots: head sprite, trail and launch flash.
const PROJ_CULL_MARGIN: float = 48.0


# Returns the role overlay for a variant_id, or {} for stock / unmapped.
static func _variant_fx(variant_id: String) -> Dictionary:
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
static func _variant_tint(base: Color, fx: Dictionary) -> Color:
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


static func percentage_color(pct: float) -> Color:
	if pct > 0.6: return C_ACCENT
	if pct > 0.3: return C_WARN
	return C_DANGER
