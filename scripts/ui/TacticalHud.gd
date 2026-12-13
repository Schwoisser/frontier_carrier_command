class_name TacticalHud
extends RefCounted

# ---------------------------------------------------------------------------
# TacticalHud — the tactical HUD, peeled off TacticalView (RefactorPlan
# Phase 4, step 15).
#
#     const TacticalHud = preload("res://scripts/ui/TacticalHud.gd")
#
# STATELESS BY CONSTRUCTION. Every entry is a `static func` taking the canvas
# and plain data; this module holds no state at all.
#
# That is not a style preference. SectorSimDriver keeps several live
# TacticalView instances at once, so a static member here would be SHARED
# between them — the same cross-instance trap that kept CombatResolution's
# `_wcand*` scratch buffers on the view. In particular the nine HUD hit rects
# (`_btn_strategic`, `_btn_shop`, `_btn_drydock`, `_btn_insysjump`,
# `_btn_jump`, `_btn_resupply`, `_order_btn_rects`, `_btn_launch_wing`,
# `_hangar_row_rects`) STAY per-view members, because `_input` and
# `_handle_left_click` stay on the view and read them there.
#
# ENTRY SHAPE — `static func draw_x(canvas: CanvasItem, …plain data…)`.
# Two reasons, both load-bearing:
#   * tests/unit/TestStaticDraw.gd discovers an entry by finding `: CanvasItem`
#     in its signature and then FAILS unless a hand-written case covers it. A
#     `(view, …)` signature — the convention for the sim modules under
#     scripts/sim — is invisible to that scan, so taking the view would give
#     up the only free gate this step has.
#   * Resolving the data view-side keeps `_local_team` from crossing into a
#     render module, which is the invariant step 11 established for
#     MinimapVisuals (see `_minimap_blips` / `_minimap_jp_rings`).
#
# WHAT IS COVERED. tests/unit/TestTacticalHud.gd (177 assertions) pins the
# hit-rect contract: each rect's geometry, then the ROUND TRIP — click the
# rect the draw pass produced and assert the command or overlay that results.
# Anything peeled here that writes a rect is gated by that suite.
# tests/unit/TestStaticDraw.gd smoke-covers every entry below.
#
# A NOTE ON THE GUARD THAT NEARLY WENT BLIND.
# TestMultiplayerSim._test_draw_paths_do_not_mutate_sim_state walks the draw
# call graph asserting nothing reachable mints a leader or a player record. It
# used to scan the literal path "res://scripts/ui/TacticalView.gd", so moving
# draw code into this file would have left it PASSING over a shrinking root
# set. It now scans both files. Any future HUD file must be added there too.
# ---------------------------------------------------------------------------

const Pal = preload("res://scripts/render/TacticalPalette.gd")


# ---------------------------------------------------------------------------
# F3 performance overlay
# ---------------------------------------------------------------------------

# Fixed bottom-left, three compact lines of live rolling means. TacticalView
# draws this LAST so the overlay's own cost is excluded from the draw_hud
# measurement, and gates it on `_perf_hud_visible` before calling.
#
# `mean_us` is a Callable (phase name -> microseconds); the phase lists live
# here rather than on the view so the labels and their order are owned in one
# place. Passing the lookup instead of a pre-built Dictionary is what keeps
# the view from having to know the phase names at all.
static func draw_perf_hud(canvas: CanvasItem, font: Font, mean_us: Callable,
		unit_count: int, proj_count: int, zoom: float) -> void:
	var compute_phases: Array = ["ai_friendly", "ai_enemy", "hazard", "weapons",
		"projectiles", "fog", "dock_repair", "mission"]
	var draw_phases: Array = ["draw_hazards", "draw_units", "draw_ghosts",
		"draw_detect_arcs", "draw_trails", "draw_projectiles", "draw_effects",
		"draw_hud", "draw_minimap"]
	var line1 := "P "
	for ph: String in compute_phases:
		line1 += "%s %.1f " % [ph.substr(0, 4), float(mean_us.call(ph)) / 1000.0]
	var line2 := "D "
	for ph: String in draw_phases:
		var tag: String = ph.replace("draw_", "")
		line2 += "%s %.1f " % [tag.substr(0, 4), float(mean_us.call(ph)) / 1000.0]
	var total_us: float = float(mean_us.call("process_total")) \
		+ float(mean_us.call("draw_total"))
	var total_ms: float = total_us / 1000.0
	var fps: float = (1000.0 / total_ms) if total_ms > 0.0 else 0.0
	var line3 := "TOT %.2f ms (%.1f fps) units=%d proj=%d zoom=%.3f" \
		% [total_ms, fps, unit_count, proj_count, zoom]
	var bg_h: float = 44.0
	var y0: float = 720.0 - bg_h - 6.0
	canvas.draw_rect(Rect2(4, y0, 1100, bg_h), Color(0, 0, 0, 0.55))
	canvas.draw_string(font, Vector2(8, y0 + 12), line1,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_TEXT)
	canvas.draw_string(font, Vector2(8, y0 + 24), line2,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_TEXT)
	canvas.draw_string(font, Vector2(8, y0 + 38), line3,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_ACCENT)


# ---------------------------------------------------------------------------
# Order rosette (§16)
# ---------------------------------------------------------------------------
#
# Geometry is pure trig around a centre point `_input` supplies, so unlike the
# rest of the HUD the rosette has NO draw->input dependency: nothing here
# writes a hit rect. `rosette_slice_at` is the inverse of
# `rosette_slice_angle`, and TacticalView calls it straight out of `_input`
# through a forwarder — the same shape `_svg_pt` keeps for `BlipVisuals`.
# tests/unit/TestStaticDraw.gd pins the two against each other, as it already
# does for `MinimapVisuals.minimap_rect` / `minimap_to_world`; a drift between
# them is a "clicked ATTACK, got PATROL" bug.
#
# Palette note: the hover/idle label colour is `Pal.C_FRIENDLY_BLIP`, which is
# TacticalView's `C_FRIENDLY` under the palette's own name — identical value
# (0.20, 0.90, 0.45), see TacticalPalette's C_FRIENDLY_BLIP comment.

const ROSETTE_R_OUT := 92.0
const ROSETTE_R_IN  := 32.0
const ROSETTE_SLICES := 6
const ROSETTE_LABELS := ["ESCORT", "ATTACK", "STRIKE",
	"PATROL", "RECALL", "RECON"]


static func rosette_slice_angle(i: int) -> float:
	# Slice 0 sits at top (-π/2). Increases CW.
	return -PI * 0.5 + (float(i) / float(ROSETTE_SLICES)) * TAU

static func rosette_slice_at(screen_pos: Vector2, center: Vector2) -> int:
	var d: Vector2 = screen_pos - center
	var dist: float = d.length()
	if dist < ROSETTE_R_IN or dist > ROSETTE_R_OUT + 22.0:
		return -1
	var ang: float = atan2(d.y, d.x)
	# Snap angle into [-π/2, 3π/2] so slice 0 (top) is the first range
	var rel: float = fposmod(ang - (-PI * 0.5 - PI / float(ROSETTE_SLICES)), TAU)
	return int(rel / (TAU / float(ROSETTE_SLICES))) % ROSETTE_SLICES

static func draw_rosette(canvas: CanvasItem, font: Font, center: Vector2, hover: int, wing_idx: int, class_label: String) -> void:
	var c := center
	# Backdrop dim ring + crosshairs (mirrors §16 grid)
	canvas.draw_arc(c, ROSETTE_R_OUT + 18.0, 0.0, TAU, 64,
		Color(0.14, 0.26, 0.20, 0.55), 0.6)
	canvas.draw_line(c + Vector2(-ROSETTE_R_OUT - 28.0, 0),
		c + Vector2(ROSETTE_R_OUT + 28.0, 0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)
	canvas.draw_line(c + Vector2(0, -ROSETTE_R_OUT - 28.0),
		c + Vector2(0,  ROSETTE_R_OUT + 28.0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)

	var step: float = TAU / float(ROSETTE_SLICES)

	# Slice donut wedges
	for i in ROSETTE_SLICES:
		var a0: float = rosette_slice_angle(i) - step * 0.5
		var a1: float = rosette_slice_angle(i) + step * 0.5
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
		var hi: bool = (i == hover)
		# Hover slice lifts toward C_SELECT (UI.html board 2); idle stays a
		# faint panel-green wedge.
		var fill: Color = Color(Pal.C_SELECT.r, Pal.C_SELECT.g, Pal.C_SELECT.b, 0.28) if hi \
			else Color(0.06, 0.22, 0.12, 0.55)
		canvas.draw_colored_polygon(pts, fill)
		pts.append(pts[0])
		canvas.draw_polyline(pts, Pal.C_SELECT if hi else Pal.C_ACCENT, 1.4 if hi else 1.0)

		# Glyph at radial midpoint
		var mid_a: float = rosette_slice_angle(i)
		var mid_r: float = (ROSETTE_R_OUT + ROSETTE_R_IN) * 0.5
		var gp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * mid_r
		rosette_glyph(canvas, gp, i)

		# Outer label
		var lp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (ROSETTE_R_OUT + 14.0)
		var lab: String = ROSETTE_LABELS[i]
		var l_size := font.get_string_size(lab,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
		var l_col: Color = Pal.C_SELECT if hi else Pal.C_FRIENDLY_BLIP
		canvas.draw_string(font, lp - Vector2(l_size.x * 0.5, -3.5),
			lab, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, l_col)

		# Inner key digit
		var kp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (ROSETTE_R_IN + 12.0)
		canvas.draw_string(font, kp + Vector2(-3, 4),
			"%d" % (i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Pal.C_DIM)

	# Center hub: bay tag + class
	canvas.draw_circle(c, ROSETTE_R_IN, Color(0.04, 0.06, 0.10, 0.95))
	canvas.draw_arc(c, ROSETTE_R_IN, 0.0, TAU, 48, Pal.C_ACCENT, 1.4)
	var bay_lbl := "B%d" % (wing_idx + 1)
	var bay_size := font.get_string_size(bay_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	canvas.draw_string(font, c + Vector2(-bay_size.x * 0.5, -2),
		bay_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Pal.C_ACCENT)
	var cls_lbl: String = class_label
	var cls_size := font.get_string_size(cls_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	canvas.draw_string(font, c + Vector2(-cls_size.x * 0.5, 12),
		cls_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Pal.C_FRIENDLY_BLIP)

static func rosette_glyph(canvas: CanvasItem, p: Vector2, slice_idx: int) -> void:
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
			canvas.draw_polyline(pts, Pal.C_ACCENT, 1.2)
		1:   # ATTACK — solid triangle
			var pts := PackedVector2Array([
				p + Vector2( 0, -7),
				p + Vector2( 6,  5),
				p + Vector2(-6,  5),
			])
			canvas.draw_colored_polygon(pts, Pal.C_ACCENT)
		2:   # STRIKE — circle + crosshair line
			canvas.draw_arc(p, 6.0, 0.0, TAU, 24, Pal.C_ACCENT, 1.2)
			canvas.draw_line(p + Vector2(0, -9), p + Vector2(0, 6), Pal.C_ACCENT, 1.2)
		3:   # PATROL — dashed circle + center dot
			var seg := 12
			for k in seg:
				if k % 2 == 0:
					var a0: float = float(k) / float(seg) * TAU
					var a1: float = float(k + 1) / float(seg) * TAU
					canvas.draw_line(
						p + Vector2(cos(a0), sin(a0)) * 6.0,
						p + Vector2(cos(a1), sin(a1)) * 6.0,
						Pal.C_ACCENT, 1.0)
			canvas.draw_circle(p, 1.4, Pal.C_ACCENT)
		4:   # RECALL — chevron + downstroke
			canvas.draw_line(p + Vector2(-6, -4), p + Vector2(0, 2), Pal.C_ACCENT, 1.4)
			canvas.draw_line(p + Vector2(0, 2), p + Vector2(6, -4), Pal.C_ACCENT, 1.4)
			canvas.draw_line(p + Vector2(0, 2), p + Vector2(0, 9), Pal.C_ACCENT, 1.4)
		5:   # RECON — cross + center dot
			canvas.draw_line(p + Vector2(0, -7), p + Vector2(0, 7), Pal.C_ACCENT, 1.2)
			canvas.draw_line(p + Vector2(-7, 0), p + Vector2(7, 0), Pal.C_ACCENT, 1.2)
			canvas.draw_circle(p, 1.4, Pal.C_ACCENT)