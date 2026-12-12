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
# that name). Still the live path for the transport, the station and the
# SHUTTLE / default wing shapes, which have no sprite.
#
# Same shape as ShipVisuals / FxVisuals: every entry point is a
# `static func f(canvas: CanvasItem, ...)` calling `canvas.draw_*`, which is
# legal because the call still executes inside TacticalView's `_draw()`.
#
# RENDER ONLY, with ONE exception that matters:
#
#   SVG_S and svg_pt() are ALSO a sim input. TacticalView._hardpoint_world
#   maps a hardpoint's hull-local offset through svg_pt to get a projectile's
#   spawn position, and that position is hashed (lockstep). They live here as
#   the single definition; TacticalView aliases the constant and forwards the
#   function rather than keeping a second copy — two copies that drift would
#   desync the sim, not just move a pixel. tests/unit/TestStaticDraw.gd guards
#   that the alias and the forwarder still agree with this file.
#
# `pulse` is TacticalView._pulse, the shared wall-clock animation phase — the
# only view state any of this reads (stealth flicker, venting dots).
# ---------------------------------------------------------------------------

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# The three palette tokens the blips use, aliased the way UIChrome aliases
# them. Values are byte-identical to TacticalView's C_ENEMY / C_TRANSPORT /
# C_DIM, which is where they were read from before the move.
const C_ENEMY     = Pal.C_ENEMY_BLIP
const C_TRANSPORT = Pal.C_TRANSPORT
const C_DIM       = Pal.C_DIM


# The procedural Federation blip for a hull — the last step of
# ShipVisuals.draw_ship (scripts/render/ShipVisuals.gd), which is the one entry
# point every ship is drawn through. Never call a blip_* ship function from a
# draw site; add or swap a look in ShipVisuals instead.
static func draw_federation_ship(canvas: CanvasItem, unit_type: String, carrier_class: int,
		pos: Vector2, facing: float, col: Color, hull: float, variant: String,
		pulse: float = 0.0) -> void:
	match unit_type:
		"CARRIER":         blip_player_carrier(canvas, pos, col, hull, carrier_class, facing, pulse)
		"transport":       blip_transport(canvas, pos, col, variant == "decoy")
		"station":         blip_station(canvas, pos, col)
		"carrier":         blip_enemy_carrier(canvas, pos, col, facing)
		"support_carrier": blip_support_carrier(canvas, pos, col, facing)
		"cruiser":         blip_cruiser(canvas, pos, col, facing)
		"destroyer":       blip_destroyer(canvas, pos, col, facing)
		"frigate":         blip_frigate(canvas, pos, col, facing, variant == "stealth", pulse)
		_:                 blip_wing(canvas, pos, facing, unit_type, col)


# Wing blip shapes
#
# All silhouettes mirror the SVG sprite sheet (Frontier Carrier Command
# Sprites.html). SVG convention: nose points up (-y), +x is right of nose.
# SVG units are 2× the in-game pixel size, so we render at scale 0.5.

const SVG_S := 0.5

# Capital sprites render 2× larger than small craft to make the size hierarchy
# read at a glance. Applied by pre-scaling the (fwd, perp) basis vectors fed
# into svg_pt before drawing — every svg_*-helper call inherits the scale.
# draw_circle radii and dashed-poly dash widths in capital blip functions are
# multiplied by this constant manually since they don't go through the basis.
const CAP_SPRITE_SCALE := 2.0


# Map an SVG point into world space at center sp, given facing and forward/perp
# basis vectors. SVG -y → +fwd; SVG +x → +perp.
static func svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2,
		sx: float, sy: float) -> Vector2:
	return sp + perp * (sx * SVG_S) - fwd * (sy * SVG_S)


# Compute a draw_circle radius in capital-blip world space. draw_circle radii
# bypass the (fwd, perp) basis (which is already pre-scaled by CAP_SPRITE_SCALE
# in capital blip functions), so the SVG-authored radius is multiplied by the
# SVG-to-pixel ratio AND the capital scale. The literal `* 2.0` mirrors the
# 2× capital-render convention shared with the basis pre-scale.
static func cap_radius(r: float) -> float:
	return r * SVG_S * 2.0 * CAP_SPRITE_SCALE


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
	# Player capitals share this dispatcher with small craft but render at the
	# capital sprite scale — pre-scale the basis so every routed svg_pt point
	# doubles in world space (matches the enemy capital silhouette size).
	if wtype == "FRIGATE" or wtype == "DESTROYER" or wtype == "CRUISER":
		fwd *= CAP_SPRITE_SCALE
		perp *= CAP_SPRITE_SCALE
	var fill_30 := Color(col.r, col.g, col.b, 0.30)
	var fill_10 := Color(col.r, col.g, col.b, 0.10)

	match wtype:
		"SCOUT":
			# 6-dot fading tail behind nose, then center dot, then nose tick
			for i in 6:
				var p := svg_pt(sp, fwd, perp, 0.0, 4.0 + float(i) * 3.5)
				var r: float = (1.6 - float(i) * 0.18) * SVG_S
				var a: float = 0.85 - float(i) * 0.13
				canvas.draw_circle(p, r, Color(col.r, col.g, col.b, a))
			canvas.draw_circle(sp, 2.6 * SVG_S, col)
			svg_line(canvas, sp, fwd, perp, 0, -3, 0, -6, col, 0.8)

		"FIGHTER":
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(0, -12), Vector2(10, 8), Vector2(-10, 8)
			], col, 1.2)
			svg_line(canvas, sp, fwd, perp, 0, -12, 0, -16, col, 1.0)

		"HEAVY_FIGHTER":
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(0, -15), Vector2(12, 11), Vector2(-12, 11)
			], col, 1.2)
			svg_line(canvas, sp, fwd, perp, -12, 11, -18, 11, col, 1.2)
			svg_line(canvas, sp, fwd, perp,  12, 11,  18, 11, col, 1.2)
			svg_line(canvas, sp, fwd, perp, 0, -15, 0, -19, col, 1.0)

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

		"FRIGATE":
			# Elongated hex hull, central spine, hardpoint pips, engine bloom
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(0, -20), Vector2(7, -13), Vector2(7, 13),
				Vector2(0,  20), Vector2(-7, 13), Vector2(-7, -13)
			], col, 1.4, fill_10)
			svg_line(canvas, sp, fwd, perp, 0, -17, 0, 17, col, 1.0)
			svg_line(canvas, sp, fwd, perp, 0, -20, 0, -25, col, 1.0)
			svg_line(canvas, sp, fwd, perp,  7, 0,  10, 0, col, 0.9)
			svg_line(canvas, sp, fwd, perp, -7, 0, -10, 0, col, 0.9)
			canvas.draw_circle(svg_pt(sp, fwd, perp,  2.5, 18), cap_radius(1.2), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp, -2.5, 18), cap_radius(1.2), col)

		"DESTROYER":
			# Chamfered octagon hull, spine, deck divider, 4 turret pips, bridge
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(0, -28), Vector2(8, -22), Vector2(11, -12),
				Vector2(11,  12), Vector2(8,  22), Vector2(0,  28),
				Vector2(-8,  22), Vector2(-11, 12), Vector2(-11, -12),
				Vector2(-8, -22)
			], col, 1.6, fill_10)
			svg_line(canvas, sp, fwd, perp, 0, -25, 0, 25, col, 1.0)
			svg_line(canvas, sp, fwd, perp, -11, 0, 11, 0, col, 0.9)
			svg_line(canvas, sp, fwd, perp, 0, -28, 0, -34, col, 1.0)
			canvas.draw_circle(svg_pt(sp, fwd, perp,  6, -12), cap_radius(1.6), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp, -6, -12), cap_radius(1.6), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp,  6,  12), cap_radius(1.6), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp, -6,  12), cap_radius(1.6), col)
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(-2, -3), Vector2(2, -3),
				Vector2(2,  3),  Vector2(-2, 3)
			], col, 0.8, col)

		"CRUISER":
			# Long chamfered octagon, thick spine, 2 deck dividers,
			# 6 turret pips, bridge bar — apex friendly escort
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(0, -38), Vector2(10, -30), Vector2(15, -18),
				Vector2(15,  18), Vector2(10,  30), Vector2(0,  38),
				Vector2(-10, 30), Vector2(-15, 18), Vector2(-15, -18),
				Vector2(-10, -30)
			], col, 1.6, fill_10)
			svg_line(canvas, sp, fwd, perp, 0, -34, 0, 34, col, 1.4)
			svg_line(canvas, sp, fwd, perp, -15, -12, 15, -12, col, 0.9)
			svg_line(canvas, sp, fwd, perp, -15,  12, 15,  12, col, 0.9)
			svg_line(canvas, sp, fwd, perp, 0, -38, 0, -44, col, 1.2)
			canvas.draw_circle(svg_pt(sp, fwd, perp,  8, -22), cap_radius(1.8), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp, -8, -22), cap_radius(1.8), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp,  8,   0), cap_radius(1.8), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp, -8,   0), cap_radius(1.8), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp,  8,  22), cap_radius(1.8), col)
			canvas.draw_circle(svg_pt(sp, fwd, perp, -8,  22), cap_radius(1.8), col)
			svg_poly(canvas, sp, fwd, perp, [
				Vector2(-3, -5), Vector2(3, -5),
				Vector2(3,  5),  Vector2(-3, 5)
			], col, 0.8, col)

		_:
			canvas.draw_circle(sp, 5.0, col)


# Capital ship blips
#
# Geometry mirrors the SVG sprite sheet. Capital ships use a fixed orientation
# (no facing rotation) — fwd/perp are world-aligned.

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


# Player carrier — sized by class (Escort / Fleet / Super), with deck lines,
# dock notches, optional superstructure / antenna, hull-damage cracks, and
# venting flicker dots.
static func blip_player_carrier(canvas: CanvasItem, sp: Vector2, col: Color, hull: float,
		class_idx: int, facing: float, pulse: float = 0.0) -> void:
	# Player-carrier sprite has SVG +x as the long axis (forward); rotate the
	# basis so SVG +x aligns with `facing` and SVG -y is 90° left of nose.
	var c := cos(facing)
	var s := sin(facing)
	var perp := Vector2(c, s) * CAP_SPRITE_SCALE
	var fwd  := Vector2(s, -c) * CAP_SPRITE_SCALE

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
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-w * 0.5, -h * 0.5), Vector2( w * 0.5, -h * 0.5),
		Vector2( w * 0.5,  h * 0.5), Vector2(-w * 0.5,  h * 0.5),
	], col, 1.4, fill_12)

	# Deck lines — horizontal strips inset 2 SVG units from each edge
	for i in decks:
		var y: float = -h * 0.5 + float(i + 1) * (h / float(decks + 1))
		svg_line(canvas, sp, fwd, perp, -w * 0.5 + 2.0, y, w * 0.5 - 2.0, y, col, 0.9)

	# Dock notches — short ticks projecting from the top edge
	for i in notches:
		var x: float = -w * 0.5 + float(i + 1) * (w / float(notches + 1))
		svg_line(canvas, sp, fwd, perp, x, -h * 0.5, x, -h * 0.5 + 4.0, col, 1.0)

	# Superstructure block
	if supr:
		var supr_col := Color(col.r, col.g, col.b, 0.5 * col.a)
		svg_poly(canvas, sp, fwd, perp, [
			Vector2(w * 0.5 - 12.0, h * 0.5 - 2.0),
			Vector2(w * 0.5 - 2.0,  h * 0.5 - 2.0),
			Vector2(w * 0.5 - 2.0,  h * 0.5 + 4.0),
			Vector2(w * 0.5 - 12.0, h * 0.5 + 4.0),
		], col, 0.6, supr_col)

	# Antenna mast (Supercarrier only)
	if antenna:
		svg_line(canvas, sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5,
			-w * 0.5 + 4.0, -h * 0.5 - 8.0, col, 0.8)
		svg_line(canvas, sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5 - 8.0,
			-w * 0.5 + 1.0, -h * 0.5 - 10.0, col, 0.8)
		svg_line(canvas, sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5 - 8.0,
			-w * 0.5 + 7.0, -h * 0.5 - 10.0, col, 0.8)

	# Hull-damage cracks (red zigzags, hull < 0.6)
	if hull < 0.6:
		var crack_col := C_ENEMY
		var p0 := svg_pt(sp, fwd, perp, -w * 0.5 +  6.0,  0.0)
		var p1 := svg_pt(sp, fwd, perp, -w * 0.5 + 10.0, -3.0)
		var p2 := svg_pt(sp, fwd, perp, -w * 0.5 + 14.0,  2.0)
		var p3 := svg_pt(sp, fwd, perp, -w * 0.5 + 18.0, -2.0)
		canvas.draw_polyline(PackedVector2Array([p0, p1, p2, p3]), crack_col, 1.0)
		var q0 := svg_pt(sp, fwd, perp, 0.0, -h * 0.5 + 4.0)
		var q1 := svg_pt(sp, fwd, perp, 4.0, -h * 0.5 + 8.0)
		var q2 := svg_pt(sp, fwd, perp, -2.0, -h * 0.5 + 12.0)
		canvas.draw_polyline(PackedVector2Array([q0, q1, q2]), crack_col, 1.0)

	# Venting flicker dots (hull < 0.3)
	if hull < 0.3:
		var flick: float = 0.4 + 0.6 * float(abs(sin(pulse * 3.5 + sp.x * 0.01)))
		var dot := Color(C_ENEMY.r, C_ENEMY.g, C_ENEMY.b, flick)
		canvas.draw_circle(svg_pt(sp, fwd, perp,  w * 0.5 - 4.0, -3.0), cap_radius(1.0), dot)
		canvas.draw_circle(svg_pt(sp, fwd, perp, -w * 0.5 + 4.0,  6.0), cap_radius(1.0), dot)
		canvas.draw_circle(svg_pt(sp, fwd, perp,  0.0, h * 0.5 - 2.0),  cap_radius(1.0), dot)


# Capital-ship facing → SVG basis: SVG -y is forward (nose), SVG +x is right of
# nose. `facing` is the in-world heading angle (radians); 0 = +x. Pre-scaled by
# `CAP_SPRITE_SCALE` so every svg_pt call routed through this basis renders
# capitals 2× larger than small craft (which use unit basis vectors).
static func cap_basis(facing: float) -> Array:
	var fwd  := Vector2(cos(facing),  sin(facing)) * CAP_SPRITE_SCALE
	var perp := Vector2(-sin(facing), cos(facing)) * CAP_SPRITE_SCALE
	return [fwd, perp]


# Enemy carrier — boss silhouette with tapered prow and broad rear flight deck.
# 80 SVG long × 56 SVG wide → 40×28 px in-game. Heavily asymmetric so the
# heading reads instantly: pointed nose, four corner gun pips, stern hangar
# slit, central spine and cross-bar.
static func blip_enemy_carrier(canvas: CanvasItem, sp: Vector2, col: Color, facing: float) -> void:
	var basis := cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(0, -40), Vector2(16, -28), Vector2(28, -10),
		Vector2(28,  24), Vector2(20,  34),
		Vector2(-20, 34), Vector2(-28, 24),
		Vector2(-28, -10), Vector2(-16, -28),
	], col, 1.6, fill_20)
	# Central spine (forward to mid-stern)
	svg_line(canvas, sp, fwd, perp, 0, -36, 0, 30, col, 1.4)
	# Bulkhead crossbars
	svg_line(canvas, sp, fwd, perp, -28,  -12, 28,  -12, col, 1.0)
	svg_line(canvas, sp, fwd, perp, -28,    8, 28,    8, col, 1.2)
	svg_line(canvas, sp, fwd, perp, -24,   22, 24,   22, col, 1.0)
	# 4 corner turret squares
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-22, -22), Vector2(-18, -22),
		Vector2(-18, -18), Vector2(-22, -18),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2( 18, -22), Vector2( 22, -22),
		Vector2( 22, -18), Vector2( 18, -18),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-22,  18), Vector2(-18,  18),
		Vector2(-18,  22), Vector2(-22,  22),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2( 18,  18), Vector2( 22,  18),
		Vector2( 22,  22), Vector2( 18,  22),
	], col, 0.8, col)
	# Stern hangar slit
	svg_line(canvas, sp, fwd, perp, -12, 30, 12, 30, col, 1.2)
	# Forward sensor tick beyond the prow
	svg_line(canvas, sp, fwd, perp, 0, -40, 0, -48, col, 1.2)


# Support carrier — compact mini-carrier (~70 % of the fleet carrier).
# 56 SVG long × 36 wide → 28×18 px in-game. Tapered prow, two stern-corner
# turret pips, smaller hangar slit, central spine. Reads as "hangar boss
# escorting the line", not a fleet flagship.
static func blip_support_carrier(canvas: CanvasItem, sp: Vector2, col: Color, facing: float) -> void:
	var basis := cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(0, -28), Vector2(12, -20), Vector2(18, -8),
		Vector2(18,  16), Vector2(14,  24),
		Vector2(-14, 24), Vector2(-18, 16),
		Vector2(-18, -8), Vector2(-12, -20),
	], col, 1.4, fill_20)
	# Central spine
	svg_line(canvas, sp, fwd, perp, 0, -24, 0, 20, col, 1.2)
	# Single bulkhead crossbar
	svg_line(canvas, sp, fwd, perp, -18, 4, 18, 4, col, 1.0)
	# Two stern-corner turret pips
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-16, 12), Vector2(-12, 12),
		Vector2(-12, 16), Vector2(-16, 16),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2( 12, 12), Vector2( 16, 12),
		Vector2( 16, 16), Vector2( 12, 16),
	], col, 0.8, col)
	# Stern hangar slit (narrower than fleet carrier)
	svg_line(canvas, sp, fwd, perp, -8, 22, 8, 22, col, 1.1)
	# Forward sensor tick
	svg_line(canvas, sp, fwd, perp, 0, -28, 0, -34, col, 1.0)


# Enemy cruiser — long predatory hull with pointed prow, splayed sponsons,
# and bulkhead-divided compartments. 88 SVG long × 52 wide → 44×26 px in-game
# (was 22×32 vertical fortress; reoriented so the long axis aligns with motion).
static func blip_cruiser(canvas: CanvasItem, sp: Vector2, col: Color, facing: float) -> void:
	var basis := cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(0, -44), Vector2(12, -32), Vector2(22, -12),
		Vector2(26,   6), Vector2(24,  22), Vector2(16,  32),
		Vector2(-16, 32), Vector2(-24, 22), Vector2(-26, 6),
		Vector2(-22, -12), Vector2(-12, -32),
	], col, 1.6, fill_20)
	# Bulkhead dividers — fore / mid / aft compartments
	svg_line(canvas, sp, fwd, perp, -22, -16, 22, -16, col, 1.0)
	svg_line(canvas, sp, fwd, perp, -26,   4, 26,   4, col, 1.2)
	svg_line(canvas, sp, fwd, perp, -22,  24, 22,  24, col, 1.0)
	# Central spine (prow → stern)
	svg_line(canvas, sp, fwd, perp, 0, -40, 0, 30, col, 1.4)
	# Bridge fill (forward, just behind prow)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-4, -20), Vector2(4, -20),
		Vector2(4,  -12), Vector2(-4, -12),
	], col, 0.8, col)
	# 6 turret pips — fore-corner, mid-sponson, aft-corner per side
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-22, -24), Vector2(-18, -24),
		Vector2(-18, -20), Vector2(-22, -20),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2( 18, -24), Vector2( 22, -24),
		Vector2( 22, -20), Vector2( 18, -20),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-26,  10), Vector2(-22,  10),
		Vector2(-22,  14), Vector2(-26,  14),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2( 22,  10), Vector2( 26,  10),
		Vector2( 26,  14), Vector2( 22,  14),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-18,  26), Vector2(-14,  26),
		Vector2(-14,  30), Vector2(-18,  30),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2( 14,  26), Vector2( 18,  26),
		Vector2( 18,  30), Vector2( 14,  30),
	], col, 0.8, col)
	# Forward sensor tick
	svg_line(canvas, sp, fwd, perp, 0, -44, 0, -52, col, 1.2)


# Enemy destroyer — pointed gunship hull: sharp prow, broad shoulders, tapered
# stern with twin engine pips. 72 SVG long × 32 wide → 36×16 px in-game
# (was 56×26 SVG → 28×13).
static func blip_destroyer(canvas: CanvasItem, sp: Vector2, col: Color, facing: float) -> void:
	var basis := cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_18 := Color(col.r, col.g, col.b, 0.18 * col.a)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(0, -36), Vector2(10, -22), Vector2(16,  -4),
		Vector2(14,  18), Vector2(8,  28),
		Vector2(-8, 28), Vector2(-14, 18),
		Vector2(-16, -4), Vector2(-10, -22),
	], col, 1.5, fill_18)
	# Spine
	svg_line(canvas, sp, fwd, perp, 0, -30, 0, 24, col, 1.0)
	# Forward bridge fill
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-3, -14), Vector2(3, -14),
		Vector2(3,   -8), Vector2(-3, -8),
	], col, 0.8, col)
	# 2 turret pips per side, fore + aft of the bridge
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-12, 2), Vector2(-8, 2),
		Vector2(-8,  6), Vector2(-12, 6),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(  8, 2), Vector2( 12, 2),
		Vector2( 12, 6), Vector2(  8, 6),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(-10, 16), Vector2(-6, 16),
		Vector2(-6,  20), Vector2(-10, 20),
	], col, 0.8, col)
	svg_poly(canvas, sp, fwd, perp, [
		Vector2(  6, 16), Vector2( 10, 16),
		Vector2( 10, 20), Vector2(  6, 20),
	], col, 0.8, col)
	# Twin stern engine pips
	canvas.draw_circle(svg_pt(sp, fwd, perp, -4, 26), cap_radius(1.2), col)
	canvas.draw_circle(svg_pt(sp, fwd, perp,  4, 26), cap_radius(1.2), col)
	# Forward sensor tick
	svg_line(canvas, sp, fwd, perp, 0, -36, 0, -42, col, 1.0)


# Enemy frigate — sleek dart silhouette, dashed (stealth-capable). Asymmetric
# arrowhead with flared aft wings, twin stern engine pips, central crosshair.
# 50 SVG long × 22 wide → 25×11 px in-game (was 40×18 → 20×9).
# Stealth mode: visibility cycles in and out of phase, so the silhouette
# flickers between fully visible and gone.
static func blip_frigate(canvas: CanvasItem, sp: Vector2, col: Color, facing: float,
		stealth: bool = false, pulse: float = 0.0) -> void:
	var basis := cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var dart := [
		Vector2(0, -25), Vector2(8, -8), Vector2(11,  10),
		Vector2(5,  22), Vector2(-5, 22), Vector2(-11, 10),
		Vector2(-8, -8),
	]
	if stealth:
		var stealth_phase: float = float(sin(pulse * 0.65 + sp.y * 0.004))
		if stealth_phase < -0.25:
			return   # off-phase — invisible
		var flicker: float = float(abs(sin(pulse * 2.4 + sp.x * 0.007))) \
			* (0.5 + stealth_phase * 0.5)
		var fc := Color(col.r, col.g, col.b, 0.20 + flicker * 0.55)
		svg_dashed_poly(canvas, sp, fwd, perp, dart, fc, 1.2,
			3.0 * CAP_SPRITE_SCALE, 3.0 * CAP_SPRITE_SCALE)
		svg_line(canvas, sp, fwd, perp, 0, -22, 0, 20, fc, 0.9)
		svg_line(canvas, sp, fwd, perp, -3, -2, 3, -2, fc, 0.9)
		svg_line(canvas, sp, fwd, perp, 0, -25, 0, -30, fc, 0.9)
		return
	svg_dashed_poly(canvas, sp, fwd, perp, dart, col, 1.4,
		3.0 * CAP_SPRITE_SCALE, 3.0 * CAP_SPRITE_SCALE)
	svg_line(canvas, sp, fwd, perp, 0, -22, 0, 20, col, 1.0)
	svg_line(canvas, sp, fwd, perp, -3, -2, 3, -2, col, 0.9)
	# Twin stern engine pips
	canvas.draw_circle(svg_pt(sp, fwd, perp, -3, 19), cap_radius(1.0), col)
	canvas.draw_circle(svg_pt(sp, fwd, perp,  3, 19), cap_radius(1.0), col)
	# Forward sensor tick
	svg_line(canvas, sp, fwd, perp, 0, -25, 0, -30, col, 1.0)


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
