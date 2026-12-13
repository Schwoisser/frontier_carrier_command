extends RefCounted

# ---------------------------------------------------------------------------
# MinimapVisuals — the bottom-right minimap instrument, its screen↔world
# mapping, and the mission scan-zone overlay, lifted out of TacticalView
# (RefactorPlan Phase 4, step 11). Reference it with
#
#     const MinimapVisuals = preload("res://scripts/render/MinimapVisuals.gd")
#
# RENDER ONLY, and deliberately BLIND TO `_local_team`.
#
# This is the point of the step. The original _draw_minimap called
# _fog_hidden(unit) and _side_color(unit), and BOTH branch on `_local_team` —
# a render-only value that differs per client by construction. A module that
# read it would be one `view.` hop away from a sim read, and CLAUDE.md names
# that as the one determinism rule the replay harness cannot check. So the
# view pre-builds the blip list (_minimap_blips) and the jump-point ring list
# (_minimap_jp_rings): everything team-dependent is resolved to a plain
# position + colour + radius BEFORE it crosses into this file. Nothing here
# knows which side is looking.
#
# minimap_rect() / minimap_to_world() live here too, next to the forward
# mapping they invert — TacticalView._input keeps one-line forwarders. Two
# copies of `MM_X + (x / WORLD_W) * MM_W` drifting apart would make a
# click-to-pan land somewhere other than where the blip is drawn.
#
# The bodies are byte-identical to the TacticalView originals apart from the
# mechanical transforms: `self` draws become `canvas.` draws, member reads
# become parameters, and the palette / layout tokens are read from Pal.
# ---------------------------------------------------------------------------

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# Minimap rect — one source, TacticalPalette §4 (parked there by Phase 3 for
# exactly this step). Aliased so the moved bodies read unchanged.
const MM_X := Pal.MM_X
const MM_Y := Pal.MM_Y
const MM_W := Pal.MM_W
const MM_H := Pal.MM_H

# Screen centre — the same values as TacticalView.HALF_W / HALF_H, which is
# what w2s / s2w project around.
const HALF_W := 640.0
const HALF_H := 360.0


static func _w2s(world_pos: Vector2, cam_pos: Vector2, cam_zoom: float) -> Vector2:
	return (world_pos - cam_pos) * cam_zoom + Vector2(HALF_W, HALF_H)


static func _s2w(screen_pos: Vector2, cam_pos: Vector2, cam_zoom: float) -> Vector2:
	return (screen_pos - Vector2(HALF_W, HALF_H)) / cam_zoom + cam_pos


static func _on_screen(sp: Vector2, margin: float) -> bool:
	return sp.x > -margin and sp.x < 1280.0 + margin \
		and sp.y > -margin and sp.y < 720.0 + margin


# ---------------------------------------------------------------------------
# Minimap
# ---------------------------------------------------------------------------

# `jps`   — Array of [Vector2 world_pos, Color ring_col]
# `blips` — Array of [Vector2 world_pos, Color col, float radius]
# Both are pre-resolved by the view; see the header note on _local_team.
static func draw_minimap(canvas: CanvasItem, font: Font, hazards: Array, jps: Array,
		blips: Array, cam_pos: Vector2, cam_zoom: float,
		world_w: float, world_h: float) -> void:
	canvas.draw_rect(Rect2(MM_X - 1, MM_Y - 1, MM_W + 2, MM_H + 2), Pal.C_HUD_BDR)
	canvas.draw_rect(Rect2(MM_X, MM_Y, MM_W, MM_H), Pal.C_HUD_BG)

	# Hazards beneath units
	for h in hazards:
		var hc: Vector2 = h["center"]
		var hr: float   = h["radius"]
		var mx := MM_X + (hc.x / world_w) * MM_W
		var my := MM_Y + (hc.y / world_h) * MM_H
		var mr := (hr / world_w) * MM_W
		if String(h["kind"]) == "nebula":
			canvas.draw_circle(Vector2(mx, my), mr, Color(0.45, 0.78, 0.92, 0.18))
		else:
			canvas.draw_circle(Vector2(mx, my), mr, Color(0.70, 0.58, 0.38, 0.30))
			canvas.draw_arc(Vector2(mx, my), mr, 0.0, TAU, 16,
				Color(0.70, 0.58, 0.38, 0.65), 0.6)

	# Travel jump points — small ring tinted by destination control color.
	for jp in jps:
		var jpos: Vector2 = jp[0]
		var jx := MM_X + (jpos.x / world_w) * MM_W
		var jy := MM_Y + (jpos.y / world_h) * MM_H
		var jcol: Color = jp[1]
		canvas.draw_arc(Vector2(jx, jy), 2.6, 0.0, TAU, 10,
			Color(jcol.r, jcol.g, jcol.b, 0.85), 0.8)

	for blip in blips:
		var upos: Vector2 = blip[0]
		var mx := MM_X + (upos.x / world_w) * MM_W
		var my := MM_Y + (upos.y / world_h) * MM_H
		var col: Color = blip[1]
		var r: float = blip[2]
		canvas.draw_circle(Vector2(mx, my), r, col)

	# Viewport rect on minimap. Top edge starts at y=44 to clear the 44 px top
	# bar; bottom stays at 648 to clear the 72 px docked-wing panel (720 - 72).
	var vt := _s2w(Vector2(0, 44), cam_pos, cam_zoom)
	var vb := _s2w(Vector2(1280, 648), cam_pos, cam_zoom)
	var vx  := MM_X + (vt.x / world_w) * MM_W
	var vy  := MM_Y + (vt.y / world_h) * MM_H
	var vw  := ((vb.x - vt.x) / world_w) * MM_W
	var vh  := ((vb.y - vt.y) / world_h) * MM_H
	canvas.draw_rect(Rect2(vx, vy, vw, vh), Color(1, 1, 1, 0.18), false, 0.8)

	# Corner reticle — two 1px C_ACCENT L-brackets framing the instrument.
	var br_len := 10.0
	canvas.draw_line(Vector2(MM_X, MM_Y + br_len), Vector2(MM_X, MM_Y), Pal.C_ACCENT, 1.0)
	canvas.draw_line(Vector2(MM_X, MM_Y), Vector2(MM_X + br_len, MM_Y), Pal.C_ACCENT, 1.0)
	canvas.draw_line(Vector2(MM_X + MM_W - br_len, MM_Y + MM_H),
		Vector2(MM_X + MM_W, MM_Y + MM_H), Pal.C_ACCENT, 1.0)
	canvas.draw_line(Vector2(MM_X + MM_W, MM_Y + MM_H),
		Vector2(MM_X + MM_W, MM_Y + MM_H - br_len), Pal.C_ACCENT, 1.0)

	# MAP header tab — filled C_PANEL_HI patch top-left with accent label.
	canvas.draw_rect(Rect2(MM_X, MM_Y, 40.0, 14.0), Pal.C_PANEL_HI)
	canvas.draw_string(font, Vector2(MM_X + 6.0, MM_Y + 11.0), "MAP",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Pal.C_ACCENT)


# ---------------------------------------------------------------------------
# Minimap geometry — the forward mapping above and its inverse, one source.
# ---------------------------------------------------------------------------

static func minimap_rect() -> Rect2:
	return Rect2(MM_X, MM_Y, MM_W, MM_H)


static func minimap_to_world(p: Vector2, world_w: float, world_h: float) -> Vector2:
	var wx: float = clampf((p.x - MM_X) / MM_W * world_w, 0.0, world_w)
	var wy: float = clampf((p.y - MM_Y) / MM_H * world_h, 0.0, world_h)
	return Vector2(wx, wy)


# ---------------------------------------------------------------------------
# Scan zone (RECON mission nodes)
# ---------------------------------------------------------------------------

static func draw_scan_zone(canvas: CanvasItem, scan_nodes: Array, cam_pos: Vector2,
		cam_zoom: float, pulse: float, scan_node_duration: float) -> void:
	for i in scan_nodes.size():
		var node: Dictionary = scan_nodes[i]
		# Hidden nodes draw nothing — no marker, no halo. The player must
		# surface them with Scout/Stealth Fighter detect or Active Ping.
		if not bool(node.get("revealed", false)):
			continue
		var ssp := _w2s(node["center"] as Vector2, cam_pos, cam_zoom)
		var sr: float  = float(node["radius"]) * cam_zoom
		var done: bool = node["done"]
		var amb: float = 0.06 if done else 0.12
		# Ambient ring
		canvas.draw_arc(ssp, sr, 0.0, TAU, 48,
			Color(Pal.C_ACCENT.r, Pal.C_ACCENT.g, Pal.C_ACCENT.b, amb), 1.0)
		# Progress arc — full ring when done
		if done:
			canvas.draw_arc(ssp, sr, 0.0, TAU, 48,
				Color(Pal.C_ACCENT.r, Pal.C_ACCENT.g, Pal.C_ACCENT.b, 0.30), 1.5)
		else:
			var pct: float = float(node["progress"]) / scan_node_duration
			if pct > 0.0:
				canvas.draw_arc(ssp, sr, -PI * 0.5, -PI * 0.5 + pct * TAU, 48,
					Color(Pal.C_ACCENT.r, Pal.C_ACCENT.g, Pal.C_ACCENT.b, 0.55 + abs(sin(pulse)) * 0.2), 2.0)
		# Center dot
		canvas.draw_arc(ssp, 5.0, 0.0, TAU, 12,
			Color(Pal.C_ACCENT.r, Pal.C_ACCENT.g, Pal.C_ACCENT.b, 0.5 if done else 1.0), 1.5)
		# Label
		if _on_screen(ssp, sr + 20.0):
			var label := "NODE %d  DONE" % (i + 1) if done else "NODE %d" % (i + 1)
			canvas.draw_string(ThemeDB.fallback_font, ssp + Vector2(sr + 4, 4),
				label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Pal.C_DIM)
