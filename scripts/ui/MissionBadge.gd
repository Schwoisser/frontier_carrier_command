extends RefCounted

# Draws the circular mission-type badge described in SPRITES.md §5
# ("Mission Type Icons", badges M1–M7).
# Each badge is a dark circular medallion with a 1 px accent border, a glyph
# at the center, and a threat-tier corner stripe.
#
# Usage from any CanvasItem _draw():
#   MissionBadge.draw(self, Vector2(40, 40),
#       MissionData.MissionType.STRIKE, "HIGH", 1.0)

const Pal = preload("res://scripts/render/TacticalPalette.gd")

const BADGE_R := 16.0   # base radius (32 px diameter)

# Palette tokens from TacticalPalette (RefactorPlan Phase 3). The threat tiers
# are local NAMES for shared colours: MED is the warn amber, HIGH the alert
# orange, CRIT the danger red. C_LOW is this file's own -- a lighter green
# that exists nowhere else, so it stays a literal.
const C_BG     := Pal.C_BG
const C_ACCENT := Pal.C_ACCENT
const C_DIM    := Pal.C_DIM_MENU
const C_LOW    := Color(0.40, 0.85, 0.55)
const C_MED    := Pal.C_WARN
const C_HIGH   := Pal.C_ALERT
const C_CRIT   := Pal.C_DANGER


static func draw(c: CanvasItem, center: Vector2, mission_type: int,
		threat: String = "", scale: float = 1.0) -> void:
	var s: float = scale
	var r: float = BADGE_R * s

	# Medallion body
	c.draw_circle(center, r, C_BG)
	c.draw_arc(center, r, 0.0, TAU, 32, C_ACCENT, 1.0)

	# Glyph inside (SVG glyph viewBox -24..24 → scale by r/24)
	var g := s * (BADGE_R / 24.0)
	match mission_type:
		MissionData.MissionType.CARRIER_STRIKE: _glyph_carrier_strike(c, center, g)
		MissionData.MissionType.DEFEND:         _glyph_defend(c, center, g)
		MissionData.MissionType.STRIKE:         _glyph_strike(c, center, g)
		MissionData.MissionType.SWEEP:          _glyph_sweep(c, center, g)
		MissionData.MissionType.ESCORT_RESUPPLY: _glyph_escort(c, center, g)
		MissionData.MissionType.ESCORT:         _glyph_escort(c, center, g)
		MissionData.MissionType.INTERCEPT:      _glyph_intercept(c, center, g)
		MissionData.MissionType.RECON:          _glyph_recon(c, center, g)
		_:                                       _glyph_recon(c, center, g)

	# Threat-tier corner stripe (upper-right wedge)
	if threat != "":
		var tcol := _threat_color(threat)
		var stripe := PackedVector2Array([
			center + Vector2(r * 0.55, -r * 0.95),
			center + Vector2(r * 0.95, -r * 0.55),
			center + Vector2(r * 0.95, -r * 0.20),
			center + Vector2(r * 0.20, -r * 0.95),
		])
		c.draw_colored_polygon(stripe, tcol)


# ─── glyphs (SVG viewBox -24..24, glyphs sized in SVG units) ────────────────

static func _glyph_carrier_strike(c: CanvasItem, p: Vector2, g: float) -> void:
	# Capital silhouette + crossed torpedoes
	var fill := Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.20)
	var rect := Rect2(p + Vector2(-10 * g, -2 * g), Vector2(20 * g, 14 * g))
	c.draw_rect(rect, fill)
	c.draw_rect(rect, C_ACCENT, false, 1.0)
	c.draw_line(p + Vector2(-10 * g, 5 * g), p + Vector2(10 * g, 5 * g), C_ACCENT, 0.8)
	c.draw_line(p + Vector2(-12 * g, -14 * g), p + Vector2(12 * g, 14 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2( 12 * g, -14 * g), p + Vector2(-12 * g, 14 * g), C_ACCENT, 1.2)


static func _glyph_defend(c: CanvasItem, p: Vector2, g: float) -> void:
	# Shield outline (5-sided pentagon-ish) + small carrier behind
	var shield := PackedVector2Array([
		p + Vector2(0,    -14 * g),
		p + Vector2(12 * g,  -8 * g),
		p + Vector2(12 * g,   4 * g),
		p + Vector2(0,    16 * g),
		p + Vector2(-12 * g,  4 * g),
		p + Vector2(-12 * g, -8 * g),
	])
	var loop := shield.duplicate()
	loop.append(loop[0])
	c.draw_polyline(loop, C_ACCENT, 1.2)
	# Inner carrier rect
	var ifill := Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.30)
	var ir := Rect2(p + Vector2(-5 * g, -2 * g), Vector2(10 * g, 6 * g))
	c.draw_rect(ir, ifill)
	c.draw_rect(ir, C_ACCENT, false, 0.8)


static func _glyph_strike(c: CanvasItem, p: Vector2, g: float) -> void:
	# Concentric reticle + downward arrow
	c.draw_arc(p, 10 * g, 0.0, TAU, 32, C_ACCENT, 1.0)
	c.draw_arc(p, 5 * g, 0.0, TAU, 24, C_ACCENT, 0.9)
	c.draw_circle(p, 1.0 * g, C_ACCENT)
	c.draw_line(p + Vector2(0, -18 * g), p + Vector2(0, 14 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2(-3 * g, 11 * g), p + Vector2(0, 14 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2( 3 * g, 11 * g), p + Vector2(0, 14 * g), C_ACCENT, 1.2)


static func _glyph_sweep(c: CanvasItem, p: Vector2, g: float) -> void:
	# Three triangles in arrow formation
	_tri_outline(c, [
		p + Vector2(0, -12 * g), p + Vector2(6 * g, 0), p + Vector2(-6 * g, 0)
	], C_ACCENT, 1.0)
	_tri_outline(c, [
		p + Vector2(-10 * g, 4 * g), p + Vector2(-4 * g, 16 * g), p + Vector2(-16 * g, 16 * g)
	], C_ACCENT, 1.0)
	_tri_outline(c, [
		p + Vector2(10 * g, 4 * g), p + Vector2(16 * g, 16 * g), p + Vector2(4 * g, 16 * g)
	], C_ACCENT, 1.0)


static func _glyph_escort(c: CanvasItem, p: Vector2, g: float) -> void:
	# Shuttle + flanking arcs
	var fill := Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.20)
	var rect := Rect2(p + Vector2(-8 * g, -6 * g), Vector2(16 * g, 12 * g))
	c.draw_rect(rect, fill)
	c.draw_rect(rect, C_ACCENT, false, 1.0)
	# Left flanking arc (open right)
	c.draw_arc(p + Vector2(-12 * g, 0), 6 * g, -PI * 0.5, PI * 0.5, 12, C_ACCENT, 1.0)
	c.draw_arc(p + Vector2( 12 * g, 0), 6 * g,  PI * 0.5, PI * 1.5, 12, C_ACCENT, 1.0)


static func _glyph_intercept(c: CanvasItem, p: Vector2, g: float) -> void:
	# Two crossed converging arrows
	c.draw_line(p + Vector2(-14 * g, -10 * g), p + Vector2(14 * g, 10 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2( 10 * g, 8 * g), p + Vector2(14 * g, 10 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2( 14 * g, 10 * g), p + Vector2(12 * g, 6 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2( 14 * g, -10 * g), p + Vector2(-14 * g, 10 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2(-10 * g, 8 * g), p + Vector2(-14 * g, 10 * g), C_ACCENT, 1.2)
	c.draw_line(p + Vector2(-14 * g, 10 * g), p + Vector2(-12 * g, 6 * g), C_ACCENT, 1.2)


static func _glyph_recon(c: CanvasItem, p: Vector2, g: float) -> void:
	# Radar cone (60° wedge) + center dot
	var cone := PackedVector2Array([
		p,
		p + Vector2(-10 * g, -16 * g),
		p + Vector2(  0,   -18 * g),
		p + Vector2( 10 * g, -16 * g),
	])
	var fill := Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.18)
	c.draw_colored_polygon(cone, fill)
	var loop := cone.duplicate()
	loop.append(loop[0])
	c.draw_polyline(loop, C_ACCENT, 1.0)
	c.draw_circle(p, 1.6 * g, C_ACCENT)


static func _tri_outline(c: CanvasItem, pts: Array, col: Color, w: float) -> void:
	var pv := PackedVector2Array()
	for p in pts:
		pv.append(p)
	pv.append(pv[0])
	c.draw_polyline(pv, col, w)


static func _threat_color(threat: String) -> Color:
	match threat:
		"CRITICAL": return C_CRIT
		"HIGH":     return C_HIGH
		"MEDIUM":   return C_MED
		"LOW":      return C_LOW
	return C_DIM
