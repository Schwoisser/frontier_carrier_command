class_name WarMapDisplay
extends Node2D

signal sector_selected(idx: int)

# Source map dimensions (from SectorMapGenerator)
const SRC_W := 1800.0
const SRC_H := 1200.0

# Display area (excluding margin)
const DISP_W := 840.0
const DISP_H := 680.0
const MARGIN  := 20.0

# Geometry — hex node per SVG sprite sheet (sector blips S1–S5).
# Hexes are scaled up from the legacy 10 px for distance legibility (board 11):
# bigger silhouettes + ~1.8 px strokes read across the full map.
const BLIP_R      := 14.0   # hex circumradius
const HIT_R       := 20.0   # click hit radius
const RING_R      := 18.0   # dashed selection / HQ ring

# Palette
const C_BG        := Color(0.04, 0.06, 0.10)
const C_BORDER    := Color(0.14, 0.26, 0.20)
const C_FRIENDLY  := Color(0.22, 0.92, 0.48)
const C_CONTESTED := Color(0.92, 0.82, 0.12)
const C_ENEMY     := Color(0.92, 0.22, 0.22)
const C_LANE      := Color(0.14, 0.22, 0.28, 0.55)
const C_TEXT      := Color(0.65, 0.88, 0.75)
const C_SELECTED  := Color(1.00, 1.00, 0.55)
const C_DIM       := Color(0.30, 0.45, 0.38)
# Elevation-fill + intel tokens (board palette additions — draw-trivial tints).
const C_PANEL     := Color(0.039, 0.086, 0.125)
const C_PANEL_HI  := Color(0.071, 0.133, 0.184)
const C_INTEL     := Color(0.310, 0.769, 0.878)

# Hex fills (semantic per SVG)
const HEX_FILL_FRIENDLY  := Color(0.04, 0.06, 0.10)        # near-black
const HEX_FILL_CONTESTED := Color(0.10, 0.10, 0.04)        # dark amber
const HEX_FILL_ENEMY     := Color(0.23, 0.06, 0.06)        # dark red (#3A0E0E)
const HEX_FILL_HQ        := Color(0.22, 0.92, 0.48, 0.10)  # faint accent

var selected_idx: int = -1
# Carrier's current sector — drawn with a distinct "YOU ARE HERE" marker and
# used as the root of the active BFS route (falls back to HQ when -1).
var current_idx: int = -1
var _pulse: float = 0.0


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.2, TAU)
	queue_redraw()


func _draw() -> void:
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		return

	var total_w := DISP_W + MARGIN * 2
	var total_h := DISP_H + MARGIN * 2

	# Background + border
	draw_rect(Rect2(0, 0, total_w, total_h), C_BG)
	draw_rect(Rect2(0, 0, total_w, total_h), C_BORDER, false, 1.5)

	# Corner reticles — L-shaped accent marks at each corner
	_draw_corner_reticles(total_w, total_h)

	# Header chip — top-left §10 ops label
	_draw_header_chip()

	# Jump lanes (drawn first, beneath blips)
	for i in sectors.size():
		var a := _map_to_screen(sectors[i].position)
		for j in sectors[i].adjacent_indices:
			if j <= i:
				continue
			var b := _map_to_screen(sectors[j].position)
			_draw_dashed(a, b, C_LANE, 1.5, 7.0, 5.0)

	# Active jump route — HQ → selected target, in accent green
	_draw_active_route(sectors)

	# Sector blips — hexagonal nodes per SVG spec
	for i in sectors.size():
		var s: SectorData = sectors[i]
		var sp := _map_to_screen(s.position)
		var stroke_col := _control_color(s.control)
		var fill_col := _hex_fill(s.control)

		# HQ override: faint accent fill, accent stroke regardless of control
		if s.is_hq:
			stroke_col = C_FRIENDLY
			fill_col = HEX_FILL_HQ

		var hex := _hex_points(sp, BLIP_R)
		draw_colored_polygon(hex, fill_col)
		# Stroke — ~1.8 px for distance legibility (board 11)
		var hex_loop := hex.duplicate()
		hex_loop.append(hex_loop[0])
		draw_polyline(hex_loop, stroke_col, 1.8)

		# Contested overlay: two arcs forming infinity pattern
		if s.control == SectorData.SectorControl.CONTESTED:
			draw_arc(sp + Vector2(0, -3), 5.0, PI, TAU, 12, C_CONTESTED, 1.2)
			draw_arc(sp + Vector2(0,  3), 5.0, 0.0, PI, 12, C_CONTESTED, 1.2)

		# HQ overlay: dashed outer ring + "HQ" text centered
		if s.is_hq:
			_draw_dashed_ring(sp, RING_R, C_FRIENDLY, 1.6, 3.0, 3.0)
			var hq_sz := ThemeDB.fallback_font.get_string_size(
				"HQ", HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
			draw_string(ThemeDB.fallback_font,
				sp + Vector2(-hq_sz.x * 0.5, 3),
				"HQ", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_FRIENDLY)
		# Enemy origin X (kept distinct from skull glyph)
		elif s.is_enemy_origin:
			_draw_x_marker(sp, C_ENEMY)
		# Skull glyph for enemy-controlled non-origin sectors
		elif s.control == SectorData.SectorControl.ENEMY:
			_draw_skull_glyph(sp + Vector2(4, -5), C_ENEMY)

		# Scan marker — small dashed crescent above any enemy hex whose
		# roster has been revealed by a successful RECON.
		if s.control == SectorData.SectorControl.ENEMY and s.scanned:
			_draw_scan_marker(sp)

		# "YOU ARE HERE" marker — carrier's current sector. A double ring + four
		# chevrons in friendly green, visually distinct from the dashed yellow
		# selection ring so the player reads location vs target at a glance even
		# when both land on the same hex.
		if i == current_idx:
			_draw_current_marker(sp)

		# Selection ring (dashed, on top of everything else)
		if i == selected_idx:
			var pulse_alpha: float = 0.7 + 0.3 * float(abs(sin(_pulse)))
			var sel := Color(C_SELECTED.r, C_SELECTED.g, C_SELECTED.b, pulse_alpha)
			_draw_dashed_ring(sp, RING_R, sel, 1.5, 3.0, 3.0)

		# Threat pulse brackets on high-threat sectors
		var thr := s.threat_level()
		if thr == "CRITICAL" or thr == "HIGH":
			var pulse_col: Color = C_ENEMY.lerp(Color.WHITE, float(abs(sin(_pulse))) * 0.45)
			var br := BLIP_R + 11.0
			draw_arc(sp, br, -0.45, 0.45, 6, pulse_col, 1.3)
			draw_arc(sp, br, PI - 0.45, PI + 0.45, 6, pulse_col, 1.3)

		# Sector name (right of hex, kept compact for war-map density)
		draw_string(ThemeDB.fallback_font,
			sp + Vector2(BLIP_R + 4.0, 4.0),
			s.sector_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# Legend — bottom-left chrome box
	_draw_legend(total_w, total_h)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var local := to_local(event.global_position)
		var idx := _sector_at(local)
		if idx != -1:
			selected_idx = idx
			queue_redraw()
			emit_signal("sector_selected", idx)
			get_viewport().set_input_as_handled()


func set_selected(idx: int) -> void:
	selected_idx = idx
	queue_redraw()


# Carrier's current sector. Roots the active route and draws the YOU-ARE-HERE
# marker. Set by the strategic overlay host on open from GameManager.current_sector_idx.
func set_current(idx: int) -> void:
	current_idx = idx
	queue_redraw()


# Hit-test a sector at a node-local position and (if hit) select it + emit
# sector_selected. Returns the hit index (or -1). The overlay manager consumes
# input before the child's _unhandled_input, so the host calls this directly
# from its own input handler with a local-space cursor.
func select_at_local(local_pos: Vector2) -> int:
	var idx := _sector_at(local_pos)
	if idx != -1:
		selected_idx = idx
		queue_redraw()
		emit_signal("sector_selected", idx)
	return idx


# ---------------------------------------------------------------------------
# Coordinate helpers
# ---------------------------------------------------------------------------

func _map_to_screen(map_pos: Vector2) -> Vector2:
	return Vector2(
		MARGIN + (map_pos.x / SRC_W) * DISP_W,
		MARGIN + (map_pos.y / SRC_H) * DISP_H
	)


func _sector_at(local_pos: Vector2) -> int:
	var sectors: Array = WarStateManager.sectors
	for i in sectors.size():
		if local_pos.distance_to(_map_to_screen(sectors[i].position)) <= HIT_R:
			return i
	return -1


# ---------------------------------------------------------------------------
# Draw helpers
# ---------------------------------------------------------------------------

func _draw_dashed(a: Vector2, b: Vector2, col: Color,
		width: float, dash: float, gap: float) -> void:
	var total := a.distance_to(b)
	if total < 1.0:
		return
	var dir := (b - a) / total
	var t := 0.0
	var on := true
	while t < total:
		var seg := dash if on else gap
		if on:
			draw_line(a + dir * t, a + dir * minf(t + seg, total), col, width)
		t += seg
		on = !on


# "YOU ARE HERE" — carrier location marker. Glow-ring motif (three concentric
# arcs at 0.20 / 0.40 / 0.85 alpha) plus four outward chevrons, gently pulsing.
# Distinct from the dashed selection ring (single dashed yellow loop) and the
# dashed HQ ring so location vs target vs HQ read apart even when stacked.
func _draw_current_marker(center: Vector2) -> void:
	_draw_glow_ring(center, BLIP_R + 6.0, C_FRIENDLY)
	var pulse: float = 0.6 + abs(sin(_pulse)) * 0.4
	var col := Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, pulse)
	# Four chevrons at the cardinal points, pointing inward at the hex.
	var r_out := BLIP_R + 11.0
	for k in 4:
		var a: float = float(k) * (PI * 0.5)
		var dir := Vector2(cos(a), sin(a))
		var perp := Vector2(-dir.y, dir.x)
		var tip: Vector2 = center + dir * (r_out + 2.0)
		draw_line(tip, tip - dir * 5.0 + perp * 4.0, col, 1.4)
		draw_line(tip, tip - dir * 5.0 - perp * 4.0, col, 1.4)


# Glow-ring motif — three concentric arcs at rising alpha (0.20 / 0.40 / 0.85)
# and shrinking radius (r / r-5 / r-10). Shared depth tell across the UI.
func _draw_glow_ring(center: Vector2, r: float, col: Color) -> void:
	draw_arc(center, r,        0.0, TAU, 28, Color(col.r, col.g, col.b, 0.20), 1.0)
	draw_arc(center, r - 5.0,  0.0, TAU, 24, Color(col.r, col.g, col.b, 0.40), 1.0)
	draw_arc(center, r - 10.0, 0.0, TAU, 20, Color(col.r, col.g, col.b, 0.85), 1.4)


# Enemy-origin starburst (✶) — six radial spokes, kept distinct from the
# ordinary-enemy skull glyph so the war's source reads at a glance.
func _draw_x_marker(pos: Vector2, col: Color) -> void:
	var r := BLIP_R * 0.5
	for k in 6:
		var a: float = float(k) * (PI / 3.0)
		var dir := Vector2(cos(a), sin(a))
		draw_line(pos - dir * r, pos + dir * r, col, 1.5)


# Pointy-top hexagon (first vertex straight up), matches SVG hex(r) helper.
func _hex_points(center: Vector2, r: float) -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in 6:
		var a: float = -PI * 0.5 + float(i) * (PI / 3.0)
		pts.append(center + Vector2(cos(a), sin(a)) * r)
	return pts


# Dashed circular ring around a center.
func _draw_dashed_ring(center: Vector2, r: float, col: Color, w: float,
		dash_arc_deg: float, gap_arc_deg: float) -> void:
	var dash_a: float = deg_to_rad(dash_arc_deg)
	var gap_a:  float = deg_to_rad(gap_arc_deg)
	var step: float = dash_a + gap_a
	var t: float = 0.0
	while t < TAU:
		var seg_end: float = minf(t + dash_a, TAU)
		draw_arc(center, r, t, seg_end, 6, col, w)
		t += step


# Small dashed scan crescent — sits above the hex on scanned enemy sectors
# and lightly pulses to read as "intel locked, fleet visible in the panel".
func _draw_scan_marker(center: Vector2) -> void:
	var pulse_a: float = 0.55 + abs(sin(_pulse * 1.3)) * 0.35
	var col := Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, pulse_a)
	var arc_center: Vector2 = center + Vector2(0, -BLIP_R - 4.0)
	# Three short ticks forming a radar sweep arc above the hex.
	for i in 3:
		var ang: float = -PI * 0.5 + float(i - 1) * 0.55
		var inner: Vector2 = arc_center + Vector2(cos(ang), sin(ang)) * 3.0
		var outer: Vector2 = arc_center + Vector2(cos(ang), sin(ang)) * 6.0
		draw_line(inner, outer, col, 0.9)


# Tiny skull glyph: head + 2 eye sockets + mouth bar.
func _draw_skull_glyph(center: Vector2, col: Color) -> void:
	# Head: dark fill outlined
	draw_circle(center, 3.0, C_BG)
	draw_arc(center, 3.0, 0.0, TAU, 16, col, 0.9)
	# Eye dots
	draw_circle(center + Vector2(-1.0, -0.6), 0.6, col)
	draw_circle(center + Vector2( 1.0, -0.6), 0.6, col)
	# Mouth bar
	draw_rect(Rect2(center.x - 0.8, center.y + 0.6, 1.6, 0.8), col)


func _control_color(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return C_FRIENDLY
		SectorData.SectorControl.CONTESTED: return C_CONTESTED
		SectorData.SectorControl.ENEMY:     return C_ENEMY
	return Color.WHITE


func _hex_fill(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return HEX_FILL_FRIENDLY
		SectorData.SectorControl.CONTESTED: return HEX_FILL_CONTESTED
		SectorData.SectorControl.ENEMY:     return HEX_FILL_ENEMY
	return HEX_FILL_FRIENDLY


# ---------------------------------------------------------------------------
# §10 chrome
# ---------------------------------------------------------------------------

# L-shaped reticles at each corner (12-px arms, 0.6 alpha accent)
func _draw_corner_reticles(w: float, h: float) -> void:
	var col := Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.6)
	var arm := 14.0
	var inset := 8.0
	# Top-left
	draw_line(Vector2(inset, inset + arm), Vector2(inset, inset), col, 0.8)
	draw_line(Vector2(inset, inset), Vector2(inset + arm, inset), col, 0.8)
	# Top-right
	draw_line(Vector2(w - inset - arm, inset), Vector2(w - inset, inset), col, 0.8)
	draw_line(Vector2(w - inset, inset), Vector2(w - inset, inset + arm), col, 0.8)
	# Bottom-left
	draw_line(Vector2(inset, h - inset - arm), Vector2(inset, h - inset), col, 0.8)
	draw_line(Vector2(inset, h - inset), Vector2(inset + arm, h - inset), col, 0.8)
	# Bottom-right
	draw_line(Vector2(w - inset - arm, h - inset), Vector2(w - inset, h - inset), col, 0.8)
	draw_line(Vector2(w - inset, h - inset - arm), Vector2(w - inset, h - inset), col, 0.8)


# Top-left ops label chip — header-band motif (C_PANEL_HI fill + 3 px accent
# left stripe + label).
func _draw_header_chip() -> void:
	var x := MARGIN
	var y := MARGIN
	var chip_w := 200.0
	var chip_h := 18.0
	draw_rect(Rect2(x, y, chip_w, chip_h), C_PANEL_HI)
	draw_rect(Rect2(x, y, 3.0, chip_h), C_FRIENDLY)
	var ticks := WarStateManager.supply_tier
	var label := "FRONTIER MAP // OPS-%02d" % ticks
	draw_string(ThemeDB.fallback_font, Vector2(x + 10, y + 13),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_FRIENDLY)


# BFS shortest path from the carrier's current sector → selected_idx (falls
# back to HQ when current_idx is unset); draw as accent-green dashed polyline.
func _draw_active_route(sectors: Array) -> void:
	if selected_idx < 0 or selected_idx >= sectors.size():
		return
	var root_idx := current_idx
	if root_idx < 0 or root_idx >= sectors.size():
		# Fall back to HQ when the carrier's location is unknown.
		for i in sectors.size():
			if sectors[i].is_hq:
				root_idx = i
				break
	if root_idx == -1 or root_idx == selected_idx:
		return

	# BFS — record predecessor map
	var prev: Dictionary = {root_idx: -1}
	var queue: Array[int] = [root_idx]
	while queue.size() > 0:
		var cur: int = queue.pop_front()
		if cur == selected_idx:
			break
		for nb in sectors[cur].adjacent_indices:
			if not prev.has(nb):
				prev[nb] = cur
				queue.append(nb)
	if not prev.has(selected_idx):
		return

	# Reconstruct path
	var path: Array[int] = []
	var node: int = selected_idx
	while node != -1:
		path.push_front(node)
		node = prev[node]

	# Draw thicker accent-green dashed segments along the route
	var route_col := Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b,
		0.65 + abs(sin(_pulse)) * 0.30)
	for i in path.size() - 1:
		var a: Vector2 = _map_to_screen(sectors[path[i]].position)
		var b: Vector2 = _map_to_screen(sectors[path[i + 1]].position)
		_draw_dashed(a, b, route_col, 2.2, 8.0, 4.0)


# Bottom-left legend chrome box — C_PANEL fill, header-band title, control
# swatches + the enemy-origin starburst tell + the active-route dash style.
func _draw_legend(_total_w: float, total_h: float) -> void:
	var lx := MARGIN + 4.0
	var ly := total_h - MARGIN - 80.0
	var lw := 240.0
	var lh := 72.0
	draw_rect(Rect2(lx, ly, lw, lh), C_PANEL)
	draw_rect(Rect2(lx, ly, lw, lh), C_BORDER, false, 1.0)
	var font := ThemeDB.fallback_font
	draw_rect(Rect2(lx, ly, lw, 16.0), C_PANEL_HI)
	draw_rect(Rect2(lx, ly, 3.0, 16.0), C_FRIENDLY)
	draw_string(font, Vector2(lx + 10, ly + 12),
		"LEGEND", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_FRIENDLY)

	# Two columns of control swatches
	var rows := [
		[Vector2(20, 34), HEX_FILL_FRIENDLY,  C_FRIENDLY,  "FRIENDLY"],
		[Vector2(120, 34), HEX_FILL_CONTESTED, C_CONTESTED, "CONTESTED"],
		[Vector2(20, 54), HEX_FILL_ENEMY,     C_ENEMY,     "ENEMY · ✶ ORIGIN"],
	]
	for r: Array in rows:
		var p: Vector2 = Vector2(lx, ly) + r[0]
		var fill: Color = r[1]
		var stroke: Color = r[2]
		var lbl: String = r[3]
		var hex := _hex_points(p, 6.0)
		draw_colored_polygon(hex, fill)
		var loop := hex.duplicate()
		loop.append(loop[0])
		draw_polyline(loop, stroke, 1.0)
		draw_string(font, p + Vector2(14, 3),
			lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			C_TEXT if lbl == "FRIENDLY" else stroke)
	# Active-route swatch (brighter/thicker dash, matches _draw_active_route)
	var jp := Vector2(lx, ly) + Vector2(120, 54)
	_draw_dashed(jp, jp + Vector2(24, 0), C_FRIENDLY, 2.2, 6.0, 3.0)
	draw_string(font, jp + Vector2(30, 3),
		"ROUTE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_TEXT)
