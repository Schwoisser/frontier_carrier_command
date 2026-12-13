extends RefCounted

# ---------------------------------------------------------------------------
# BlipVisuals — the legacy procedural blips (RefactorPlan Phase 4, step 4).
#
#     const BlipVisuals = preload("res://scripts/render/BlipVisuals.gd")
#
# These are the FALLBACK silhouettes, not the target look: a ship with a
# sprite is drawn by ShipVisuals, and only a hull with no sprite and no
# faction placeholder reaches `draw_federation_ship` here (ShipVisuals calls
# it duck-typed on the canvas, so TacticalView keeps a one-line forwarder of
# that name).
#
# WHAT IS STILL LIVE. Every faction now ships a PNG for every role it rosters
# (assets/sprites/ships/<faction>/<role>.png), and ShipVisuals.key_chain routes
# carrier_escort / carrier_super / support_carrier onto <faction>/carrier.png —
# so no carrier, cruiser, destroyer, frigate, scout, fighter or heavy fighter
# can reach this file any more, and those blips were deleted (RefactorPlan
# Phase 4 step 5). What remains is reachable because no sprite exists for it:
#   blip_transport   "transport" — no transport.png for any faction
#   blip_station     "station"   — no station.png for any faction
#   blip_wing        SHUTTLE (no shuttle.png) and the `_` catch-all circle,
#                    plus BOMBER / GUNSHIP / RECON, which a faction that does
#                    not roster them has no art for
# Add a sprite and the matching arm here becomes dead — delete it then, not
# before: a hull with missing art still has to draw as something.
#
# Same shape as ShipVisuals / FxVisuals: every entry point is a
# `static func f(canvas: CanvasItem, ...)` calling `canvas.draw_*`, which is
# legal because the call still executes inside TacticalView's `_draw()`.
#
# RENDER ONLY, with ONE exception that matters:
#
#   SVG_S and svg_pt() are ALSO a sim input. Projectiles.hardpoint_world
#   (reached as TacticalView._hardpoint_world, which is now a forwarder) maps
#   a hardpoint's hull-local offset through svg_pt to get a projectile's
#   spawn position, and that position is hashed (lockstep). They live here as
#   the single definition; TacticalView aliases the constant and forwards the
#   function rather than keeping a second copy — two copies that drift would
#   desync the sim, not just move a pixel. tests/unit/TestStaticDraw.gd guards
#   that the alias and the forwarder still agree with this file.
#
# Nothing left here reads view state: the `pulse` argument on
# draw_federation_ship survives only to keep the ship-draw argument list whole
# (the stealth flicker and venting dots that used it went with their blips).
# ---------------------------------------------------------------------------

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# The two palette tokens the blips use, aliased the way UIChrome aliases them.
# Values are byte-identical to TacticalView's C_TRANSPORT / C_DIM, which is
# where they were read from before the move.
const C_TRANSPORT = Pal.C_TRANSPORT
const C_DIM       = Pal.C_DIM


# The procedural Federation blip for a hull — the last step of
# ShipVisuals.draw_ship (scripts/render/ShipVisuals.gd), which is the one entry
# point every ship is drawn through. Never call a blip_* ship function from a
# draw site; add or swap a look in ShipVisuals instead.
#
# The signature keeps the full ship-draw argument list (TacticalView forwards
# it positionally, and ShipVisuals calls it duck-typed), but the hulls that
# used `carrier_class` / `hull` / `pulse` all have sprites now — see the
# "what is still live" note at the top of this file.
static func draw_federation_ship(canvas: CanvasItem, unit_type: String, _carrier_class: int,
		pos: Vector2, facing: float, col: Color, _hull: float, variant: String,
		_pulse: float = 0.0) -> void:
	match unit_type:
		"transport":       blip_transport(canvas, pos, col, variant == "decoy")
		"station":         blip_station(canvas, pos, col)
		_:                 blip_wing(canvas, pos, facing, unit_type, col)


# Wing blip shapes
#
# All silhouettes mirror the SVG sprite sheet (Frontier Carrier Command
# Sprites.html). SVG convention: nose points up (-y), +x is right of nose.
# SVG units are 2× the in-game pixel size, so we render at scale 0.5.

const SVG_S := 0.5


# Map an SVG point into world space at center sp, given facing and forward/perp
# basis vectors. SVG -y → +fwd; SVG +x → +perp.
static func svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2,
		sx: float, sy: float) -> Vector2:
	return sp + perp * (sx * SVG_S) - fwd * (sy * SVG_S)


# Stroke a closed polygon defined by SVG points. Optional translucent fill.
static func svg_poly(canvas: CanvasItem, sp: Vector2, fwd: Vector2, perp: Vector2,
		svg_pts: Array, col: Color, stroke_w: float, fill: Color = Color(0,0,0,0)) -> void:
	var pts := PackedVector2Array()
	for p in svg_pts:
		var v: Vector2 = p
		pts.append(svg_pt(sp, fwd, perp, v.x, v.y))
	if fill.a > 0.0:
		canvas.draw_colored_polygon(pts, fill)
	pts.append(pts[0])
	canvas.draw_polyline(pts, col, stroke_w)


# Stroke a single line between two SVG points.
static func svg_line(canvas: CanvasItem, sp: Vector2, fwd: Vector2, perp: Vector2,
		ax: float, ay: float, bx: float, by: float,
		col: Color, w: float) -> void:
	canvas.draw_line(
		svg_pt(sp, fwd, perp, ax, ay),
		svg_pt(sp, fwd, perp, bx, by),
		col, w)


static func blip_wing(canvas: CanvasItem, sp: Vector2, facing: float, wtype: String, col: Color) -> void:
	var fwd  := Vector2(cos(facing), sin(facing))
	var perp := Vector2(-sin(facing), cos(facing))
	var fill_30 := Color(col.r, col.g, col.b, 0.30)

	match wtype:
		"BOMBER":
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(0, -10), Vector2(16, 10), Vector2(-16, 10)
			], col, 1.2, fill_30)
			# Cockpit detail
			svg_line(canvas, sp, fwd, perp, -6, -7, 6, -7,
				Color(col.r, col.g, col.b, 0.6), 0.8)
			svg_line(canvas, sp, fwd, perp, 0, -10, 0, -14, col, 1.0)

		"GUNSHIP":
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(0, -12), Vector2(12, 0), Vector2(0, 12), Vector2(-12, 0)
			], col, 1.2)
			# Outward ticks at each diamond vertex
			svg_line(canvas, sp, fwd, perp, 0, -12, 0, -17, col, 1.0)
			svg_line(canvas, sp, fwd, perp, 0,  12, 0,  17, col, 1.0)
			svg_line(canvas, sp, fwd, perp, -12, 0, -17, 0, col, 1.0)
			svg_line(canvas, sp, fwd, perp,  12, 0,  17, 0, col, 1.0)

		"SHUTTLE":
			# Rounded square (approximated as a plain rect at this scale)
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(-10, -10), Vector2(10, -10),
				Vector2(10, 10),   Vector2(-10, 10)
			], col, 1.2)
			# Faint horizontal bisect
			svg_line(canvas, sp, fwd, perp, -6, 0, 6, 0,
				Color(col.r, col.g, col.b, 0.5), 0.6)

		"RECON":
			svg_line(canvas, sp, fwd, perp, 0, -12, 0, 12, col, 1.2)
			svg_line(canvas, sp, fwd, perp, -12, 0, 12, 0, col, 1.2)
			canvas.draw_circle(sp, 1.8 * SVG_S, col)

		_:
			canvas.draw_circle(sp, 5.0, col)


# Capital-blip basis constants
#
# SVG convention for a world-aligned (unrotated) silhouette: SVG -y is forward,
# SVG +x is right of the nose. The blips that used these are gone — the only
# live reader is the fog-of-war ghost's tracking bracket in
# TacticalView._draw_world, an SVG-authored diamond stroked through
# svg_dashed_poly with this basis.

const CAP_FWD  := Vector2(0, -1)   # SVG -y → world up
const CAP_PERP := Vector2(1,  0)   # SVG +x → world right


# Stroke a single edge between two SVG points with a dash pattern.
# dash_on/dash_off are SVG units (matches stroke-dasharray="N M").
static func svg_dashed_edge(canvas: CanvasItem, sp: Vector2, fwd: Vector2, perp: Vector2,
		ax: float, ay: float, bx: float, by: float,
		col: Color, w: float, dash_on: float, dash_off: float) -> void:
	var a := svg_pt(sp, fwd, perp, ax, ay)
	var b := svg_pt(sp, fwd, perp, bx, by)
	var total := a.distance_to(b)
	if total <= 0.0:
		return
	var dir := (b - a) / total
	var step: float = (dash_on + dash_off) * SVG_S
	var on_len: float = dash_on * SVG_S
	var t: float = 0.0
	while t < total:
		var seg_end: float = minf(t + on_len, total)
		canvas.draw_line(a + dir * t, a + dir * seg_end, col, w)
		t += step


# Stroke the perimeter of a polygon with a dash pattern (SVG units).
static func svg_dashed_poly(canvas: CanvasItem, sp: Vector2, fwd: Vector2, perp: Vector2,
		svg_pts: Array, col: Color, w: float,
		dash_on: float, dash_off: float) -> void:
	var n: int = svg_pts.size()
	for i in n:
		var a: Vector2 = svg_pts[i]
		var b: Vector2 = svg_pts[(i + 1) % n]
		svg_dashed_edge(canvas, sp, fwd, perp, a.x, a.y, b.x, b.y, col, w, dash_on, dash_off)


static func blip_transport(canvas: CanvasItem, sp: Vector2, col: Color = C_TRANSPORT, decoy: bool = false) -> void:
	var sz := 9.0
	# DECOY tell: desaturate the hull toward C_DIM and drop the solid centre dot
	# (hollow signature) — a faint "this one reads wrong" cue that's learnable at
	# blip range without a blaring label. Real transports keep the bright fill+dot.
	var blip_col := col
	if decoy:
		blip_col = Color(col.r, col.g, col.b).lerp(C_DIM, 0.55)
	# Hollow square (shuttle-style)
	canvas.draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		Color(blip_col.r, blip_col.g, blip_col.b, 0.12 if decoy else 0.25))
	canvas.draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		blip_col, false, 1.4)
	# Centre dot — solid for a real transport, omitted for a decoy (the read).
	if not decoy:
		canvas.draw_circle(sp, 2.0, blip_col)
	# "S" label
	canvas.draw_string(ThemeDB.fallback_font, sp + Vector2(8, 4),
		"SUPPLY", HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
		Color(blip_col.r, blip_col.g, blip_col.b, 0.85))


static func blip_station(canvas: CanvasItem, sp: Vector2, col: Color) -> void:
	# Outer hexagonal ring
	canvas.draw_arc(sp, 16.0, 0.0, TAU, 6, col, 1.8)
	# Inner ring
	canvas.draw_arc(sp, 8.0, 0.0, TAU, 6, col.darkened(0.3), 1.2)
	# Crosshairs
	canvas.draw_line(sp + Vector2(-12, 0), sp + Vector2(12, 0), col, 1.0)
	canvas.draw_line(sp + Vector2(0, -12), sp + Vector2(0, 12), col, 1.0)
	# Label
	canvas.draw_string(ThemeDB.fallback_font, sp + Vector2(18, 4),
		"STN", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, col)
