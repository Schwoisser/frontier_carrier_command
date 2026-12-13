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
