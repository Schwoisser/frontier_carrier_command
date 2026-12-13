extends RefCounted

# ---------------------------------------------------------------------------
# StarfieldVisuals — the procedural parallax starfield and its galaxy layer,
# lifted out of TacticalView (RefactorPlan Phase 4, step 9). Reference it with
#
#     const StarfieldVisuals = preload("res://scripts/render/StarfieldVisuals.gd")
#
# RENDER ONLY, but DETERMINISTIC: generate_starfield() is seeded by the caller
# from _sector_seed(), so every client and every reload of a sector paints the
# same sky. Nothing here is read by the sim, nothing here writes sim state, and
# the starfield is not part of compute_state_hash. The seed is an input, not
# something this module derives.
#
# ── Static functions, not a child node ─────────────────────────────────────
#
# The plan calls for the static-func form and it is the right one: the star
# layers are drawn INSIDE TacticalView's own _draw_world(), between the
# painted backdrop and the radar grid. A CanvasItem child is ordered either
# wholly behind its parent (show_behind_parent) or wholly in front of it —
# there is no "between two of the parent's own draw calls" slot — and the
# behind-parent slot is already taken by SpaceBackdrop, which the starfield
# must draw ON TOP of. A child node would therefore have to re-order the whole
# background pass; a static call does not move a single draw command.
#
# The bodies are byte-identical to the TacticalView originals apart from the
# mechanical transforms: `self` draws become `canvas.` draws, the member reads
# (_starfield, _galaxies, cam_pos, cam_zoom, _pulse, _paused) and the two world
# dimensions become parameters, and the palette tokens are read from Pal.
# ---------------------------------------------------------------------------

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# Screen centre — the same values as TacticalView.HALF_W / HALF_H, which is
# what the projection below centres on. Mirrors TacticalView.LOW_ZOOM_GATE:
# below that zoom the galaxy layer turns to noise and is skipped.
const HALF_W := 640.0
const HALF_H := 360.0
const LOW_ZOOM_GATE := 0.10

# Parallax factors and star counts per layer, deep → near, and the galaxy
# layer's own parallax. Moved verbatim from TacticalView; nothing outside this
# module ever read them.
const _STARFIELD_PARALLAX := [0.15, 0.45, 0.75]
const _STARFIELD_COUNTS   := [80,   120,  80]
const _GALAXY_PARALLAX    := 0.35


# `stars_out` / `galaxies_out` are filled in place (the view's _starfield /
# _galaxies). `seed_value` comes from the caller's _sector_seed() mix.
static func generate_starfield(seed_value: int, world_w: float, world_h: float, stars_out: Array, galaxies_out: Array) -> void:
	stars_out.clear()
	galaxies_out.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value

	for i in _STARFIELD_PARALLAX.size():
		var p: float = _STARFIELD_PARALLAX[i]
		var n: int = _STARFIELD_COUNTS[i]
		var span_w := world_w * p
		var span_h := world_h * p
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
				col = Color(Pal.C_GRID.r, Pal.C_GRID.g, Pal.C_GRID.b, 0.22)
			elif is_near:
				r = rng.randf_range(1.4, 2.0)
				col = Color(Pal.C_TEXT.r, Pal.C_TEXT.g, Pal.C_TEXT.b, rng.randf_range(0.45, 0.75))
			else:
				r = 1.0 if rng.randf() < 0.7 else 1.4
				col = Color(Pal.C_DIM.r, Pal.C_DIM.g, Pal.C_DIM.b, 0.36)
			stars[k] = {
				"pos": pos,
				"r": r,
				"col": col,
				"twinkle": rng.randf() * TAU,
			}
		stars_out.append({"p": p, "stars": stars, "near": is_near})

	var galaxy_count := rng.randi_range(4, 8)
	var gp := _GALAXY_PARALLAX
	var g_span_w := world_w * gp
	var g_span_h := world_h * gp
	for _gi in galaxy_count:
		var roll := rng.randf()
		var tint: Color
		if roll < 0.125:
			tint = Pal.C_GALAXY_WARM
		elif roll < 0.25:
			tint = Pal.C_GALAXY_COOL
		else:
			tint = Color(Pal.C_DIM.r, Pal.C_DIM.g, Pal.C_DIM.b, 0.18)
		galaxies_out.append({
			"pos": Vector2(rng.randf() * g_span_w, rng.randf() * g_span_h),
			"rx":  rng.randf_range(620.0, 1180.0),
			"ry":  rng.randf_range(160.0, 320.0),
			"rot": rng.randf() * TAU,
			"tint": tint,
		})


static func draw_starfield(canvas: CanvasItem, starfield: Array, galaxies: Array, cam_pos: Vector2, cam_zoom: float, pulse: float, paused: bool, painted: bool = false) -> void:
	# Galaxies (mid-depth, p = _GALAXY_PARALLAX). Hidden at strategic zoom — they
	# turn to noise at full-map view. Drawn UNDER stars so the bright cores +
	# near-layer stars sit on top of any galaxy they overlap. The painted
	# backdrop replaces them.
	if not painted and cam_zoom >= LOW_ZOOM_GATE and not galaxies.is_empty():
		var gp := _GALAXY_PARALLAX
		var off := cam_pos * gp
		var center := Vector2(HALF_W, HALF_H)
		for g: Dictionary in galaxies:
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
			draw_galaxy_ellipse(canvas, sp, rx,        ry,        rot, Color(tint.r, tint.g, tint.b, tint.a * 0.3))
			draw_galaxy_ellipse(canvas, sp, rx * 0.74, ry * 0.72, rot, Color(tint.r, tint.g, tint.b, tint.a * 0.55))
			draw_galaxy_ellipse(canvas, sp, rx * 0.48, ry * 0.50, rot, Color(tint.r, tint.g, tint.b, tint.a * 0.85))
			draw_galaxy_ellipse(canvas, sp, rx * 0.24, ry * 0.27, rot, Color(Pal.C_TEXT.r, Pal.C_TEXT.g, Pal.C_TEXT.b, 0.28))
			# Bright core (only at moderate+ zoom — disappears into a smear otherwise).
			if cam_zoom > 0.20:
				canvas.draw_circle(sp, 2.4, Color(1, 1, 1, 0.32))

	# Star layers (deep → mid → near). Per-layer parallax: deep barely moves
	# under camera pan; near tracks ~75% of cam motion.
	var center2 := Vector2(HALF_W, HALF_H)
	for layer: Dictionary in starfield:
		var p: float = layer.p
		var is_near: bool = layer.near
		var off2 := cam_pos * p
		# Near-layer alpha modulates with _pulse for slow twinkle.
		for s: Dictionary in layer.stars:
			var sp2: Vector2 = (s.pos - off2) * cam_zoom + center2
			if sp2.x < -2 or sp2.x > 1282 or sp2.y < -2 or sp2.y > 722:
				continue
			var col: Color = s.col
			if is_near and not paused:
				# 0.0 ± 0.18 alpha shimmer, per-star phase offset. Frozen on
				# pause so a paused frame reads as "stopped time".
				var t: float = sin(pulse * 0.6 + s.twinkle) * 0.18
				col = Color(col.r, col.g, col.b, clampf(col.a + t, 0.0, 1.0))
			canvas.draw_circle(sp2, s.r, col)


static func draw_galaxy_ellipse(canvas: CanvasItem, center: Vector2, rx: float, ry: float, rot: float, col: Color) -> void:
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
	canvas.draw_colored_polygon(pts, col)
