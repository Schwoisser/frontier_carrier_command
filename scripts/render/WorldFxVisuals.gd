extends RefCounted

# ---------------------------------------------------------------------------
# WorldFxVisuals — world-anchored hazard and jump-burst drawing, lifted out of
# TacticalView (RefactorPlan Phase 4, step 9). Reference it with
#
#     const WorldFxVisuals = preload("res://scripts/render/WorldFxVisuals.gd")
#
# RENDER ONLY. Every function here reads the hazard / jump-fx dictionaries and
# the camera and emits draw commands; nothing writes sim state and nothing the
# sim reads is derived here. The hazard dictionaries themselves ARE sim state
# (built by _spawn_hazards, read by _apply_hazard_pushback / _in_nebula) — this
# module only looks at them.
#
# The bodies are byte-identical to the TacticalView originals apart from the
# mechanical transforms: `self` draws become `canvas.` draws, the member reads
# (`_hazards`, `_jump_fx`, `cam_pos`, `cam_zoom`) become parameters, and
# `w2s()` becomes the static `_w2s()` below.
# ---------------------------------------------------------------------------

const Pal = preload("res://scripts/render/TacticalPalette.gd")
const FxVisuals = preload("res://scripts/render/FxVisuals.gd")

# Screen centre — the same values as TacticalView.HALF_W / HALF_H, which is
# what `w2s` projects around. Kept here so the module needs no view reference;
# the surrounding bodies already hard-code the 1280x720 screen bounds they cull
# against, so this is the same constant family, not a new one.
const HALF_W := 640.0
const HALF_H := 360.0

# Mirrors TacticalView.LOW_ZOOM_GATE: below this zoom the per-rock asteroid
# pass collapses to pixel noise and is skipped.
const LOW_ZOOM_GATE := 0.10


# World → screen, the static form of TacticalView.w2s.
static func _w2s(world_pos: Vector2, cam_pos: Vector2, cam_zoom: float) -> Vector2:
	return (world_pos - cam_pos) * cam_zoom + Vector2(HALF_W, HALF_H)


static func _on_screen(sp: Vector2, margin: float) -> bool:
	return sp.x > -margin and sp.x < 1280.0 + margin \
		and sp.y > -margin and sp.y < 720.0 + margin


# ---------------------------------------------------------------------------
# Hazards (nebulas + asteroid fields)
# ---------------------------------------------------------------------------

static func draw_hazards(canvas: CanvasItem, hazards: Array, cam_pos: Vector2, cam_zoom: float) -> void:
	# Nebulas first (gas clouds), then asteroid fields on top.
	for h in hazards:
		var kind: String = h["kind"]
		var center: Vector2 = h["center"]
		var radius: float   = h["radius"]
		var csp := _w2s(center, cam_pos, cam_zoom)
		# Cull hazards whose bounding circle is fully off-screen.
		if csp.x + radius * cam_zoom < -40.0 or csp.x - radius * cam_zoom > 1320.0:
			continue
		if csp.y + radius * cam_zoom < -40.0 or csp.y - radius * cam_zoom > 760.0:
			continue
		if kind == "nebula":
			draw_nebula(canvas, h, cam_pos, cam_zoom)
		elif kind == "asteroid":
			draw_asteroid_field(canvas, h, cam_pos, cam_zoom)


static func draw_nebula(canvas: CanvasItem, h: Dictionary, cam_pos: Vector2, cam_zoom: float) -> void:
	var center: Vector2 = h["center"]
	# Soft greenish-purple gas — three layered hues so it reads as gas, not fog.
	var fill_a := Color(0.18, 0.42, 0.55, 0.10)
	var fill_b := Color(0.32, 0.18, 0.50, 0.08)
	var rim    := Color(0.45, 0.78, 0.92, 0.55)
	for b in h["blobs"]:
		var bp: Vector2 = center + (b["off"] as Vector2)
		var br: float = float(b["r"])
		var bsp := _w2s(bp, cam_pos, cam_zoom)
		var sr := br * cam_zoom
		# Two filled passes for layered colour
		canvas.draw_circle(bsp, sr,        fill_a)
		canvas.draw_circle(bsp, sr * 0.70, fill_b)
	# Dashed rim along each blob's perimeter (subtle — keeps "gas not fortress")
	for b in h["blobs"]:
		var bp: Vector2 = center + (b["off"] as Vector2)
		var br: float = float(b["r"])
		var bsp := _w2s(bp, cam_pos, cam_zoom)
		var sr := br * cam_zoom
		var dash_n := 36
		for k in dash_n:
			if k % 2 == 1:
				continue
			var a0 := TAU * float(k) / float(dash_n)
			var a1 := TAU * float(k + 1) / float(dash_n)
			canvas.draw_arc(bsp, sr, a0, a1, 4, rim, 1.0)


static func draw_asteroid_field(canvas: CanvasItem, h: Dictionary, cam_pos: Vector2, cam_zoom: float) -> void:
	var center: Vector2 = h["center"]
	var radius: float   = h["radius"]
	var csp := _w2s(center, cam_pos, cam_zoom)
	# Faint dashed boundary so the player can see the no-go zone for capitals.
	var rim := Color(0.52, 0.42, 0.28, 0.55)
	var dash_n := 64
	for k in dash_n:
		if k % 2 == 1:
			continue
		var a0 := TAU * float(k) / float(dash_n)
		var a1 := TAU * float(k + 1) / float(dash_n)
		canvas.draw_arc(csp, radius * cam_zoom, a0, a1, 3, rim, 1.0)
	# Individual asteroid blips — flat ochre dots. Each field can carry dozens
	# of rocks; at strategic zoom they collapse to a single-pixel cluster, so
	# skip the per-rock pass and rely on the rim arc above to read the field.
	if cam_zoom >= LOW_ZOOM_GATE:
		var rock_col      := Color(0.70, 0.58, 0.38, 0.95)
		var rock_dim      := Color(0.50, 0.42, 0.28, 0.85)
		for r in h["rocks"]:
			var rp: Vector2 = center + (r["off"] as Vector2)
			var rsp := _w2s(rp, cam_pos, cam_zoom)
			# Skip rocks well outside the screen
			if rsp.x < -8.0 or rsp.x > 1288.0 or rsp.y < -8.0 or rsp.y > 728.0:
				continue
			var rad: float = float(r["r"]) * cam_zoom
			canvas.draw_circle(rsp, rad, rock_col)
			# Tiny shadow dot offset by 1 px gives the field a textured look
			canvas.draw_circle(rsp + Vector2(0.6, 0.6), maxf(0.5, rad * 0.55), rock_dim)
	# Centre tag
	if cam_zoom >= 0.4:
		canvas.draw_string(ThemeDB.fallback_font, csp + Vector2(-22, -radius * cam_zoom - 6),
			"AST FIELD", HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(rim.r, rim.g, rim.b, 0.75))


# ---------------------------------------------------------------------------
# Jump FX
# ---------------------------------------------------------------------------

# Radial streak burst + expanding ring, world-anchored and scaled by cam_zoom.
# Mirrors the JumpTransition streak field (rays from a small central radius);
# arrival converges inward, departure flies outward. Drawn from _draw_world.
static func draw_jump_fx(canvas: CanvasItem, jump_fx: Array, cam_pos: Vector2, cam_zoom: float) -> void:
	for fx in jump_fx:
		var sp := _w2s(fx["pos"] as Vector2, cam_pos, cam_zoom)
		if not _on_screen(sp, 220.0):
			continue
		var t: float = clampf(float(fx["ttl"]) / float(fx["life"]), 0.0, 1.0)  # 1→0
		var prog := 1.0 - t                                                    # 0→1
		var kind := String(fx["kind"])
		var col := Pal.C_ACCENT
		var z := cam_zoom
		# The jump_flash sprite under the streaks: a burst that blooms and fades.
		FxVisuals.draw_jump_flash(canvas, sp,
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
			canvas.draw_line(p1, p2, Color(col.r, col.g, col.b, a), maxf(0.8, 1.4 * z * 6.0))
		# Expanding ring — bright early, fades out.
		var ring_r: float = (24.0 + prog * 220.0) * z
		canvas.draw_arc(sp, ring_r, 0.0, TAU, 40,
			Color(col.r, col.g, col.b, 0.55 * t), maxf(0.8, 1.2))
		# White core flash, strongest at spawn.
		canvas.draw_circle(sp, maxf(2.0, 14.0 * z) * (0.4 + t * 0.6),
			Color(1, 1, 1, 0.5 * t))
