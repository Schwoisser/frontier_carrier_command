class_name WarMapDisplay
extends Node2D

signal sector_selected(idx: int)

const SectorGraph = preload("res://scripts/data/SectorGraph.gd")
const UIChrome    = preload("res://scripts/ui/UIChrome.gd")
const Pal         = preload("res://scripts/render/TacticalPalette.gd")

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

# Palette — aliased onto TacticalPalette (Phase 3). Local names stay so the
# ~90 references below read unchanged.
#
# C_FRIENDLY / C_CONTESTED / C_ENEMY are the war map's local names for the HUD
# SEMANTIC trio (accent / warn / danger) and always were — they are byte-
# identical to it. The strategic surfaces paint sector control in the semantic
# trio; the tactical surfaces use the deeper blip trio. See TacticalPalette §3.
const C_BG        = Pal.C_BG
const C_BORDER    = Pal.C_BORDER
const C_FRIENDLY  = Pal.C_ACCENT
const C_CONTESTED = Pal.C_WARN
const C_ENEMY     = Pal.C_DANGER
const C_LANE      = Pal.C_LANE
const C_TEXT      = Pal.C_TEXT
# Unified drift (Phase 3 owner decision): was (1.00, 1.00, 0.55) here.
const C_SELECTED  = Pal.C_SELECT
# Unified drift (Phase 3 owner decision): was (0.30, 0.45, 0.38) here — the
# darkest of the three C_DIM values. Sector-name labels lift slightly.
const C_DIM       = Pal.C_DIM
# Elevation-fill + intel tokens (board palette additions — draw-trivial tints).
const C_PANEL     = Pal.C_PANEL
const C_PANEL_HI  = Pal.C_PANEL_HI

# Hex fills (semantic per SVG)
const HEX_FILL_FRIENDLY  = Pal.HEX_FILL_FRIENDLY    # near-black
const HEX_FILL_CONTESTED = Pal.HEX_FILL_CONTESTED   # dark amber
const HEX_FILL_ENEMY     = Pal.HEX_FILL_ENEMY       # dark red (#3A0E0E)
const HEX_FILL_HQ        = Pal.HEX_FILL_HQ          # faint accent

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
			UIChrome.draw_dashed_line(self, a, b, C_LANE, 1.5, 7.0, 5.0)

	# NPC fleet formations — directional arrows along migration edges, drawn over
	# the static jump lanes but under the sector blips (M5 legibility layer).
	_draw_migration_formations(sectors)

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
			UIChrome.draw_dashed_ring(self, sp, RING_R, C_FRIENDLY, 1.6, 3.0, 3.0)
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
			UIChrome.draw_dashed_ring(self, sp, RING_R, sel, 1.5, 3.0, 3.0)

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

	# Commander markers — every human/bot carrier at its current sector, drawn
	# on top of the hexes so co-located commanders read at a glance (M5).
	_draw_commanders(sectors)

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
			sector_selected.emit(idx)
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
		sector_selected.emit(idx)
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


# Strategic surface -> the semantic trio (TacticalPalette §3). Out-of-range
# now falls back to C_TEXT (the shared helper's default) instead of white;
# SectorControl only ever produces 0-2, so no live call reaches it.
func _control_color(control: int) -> Color:
	return UIChrome.control_color(control, Pal.CTRL_STRATEGIC)


func _hex_fill(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return HEX_FILL_FRIENDLY
		SectorData.SectorControl.CONTESTED: return HEX_FILL_CONTESTED
		SectorData.SectorControl.ENEMY:     return HEX_FILL_ENEMY
	return HEX_FILL_FRIENDLY


# ---------------------------------------------------------------------------
# §10 chrome
# ---------------------------------------------------------------------------

# L-shaped reticles at each corner (14-px arms, 8 px inset, 0.6 alpha accent).
func _draw_corner_reticles(w: float, h: float) -> void:
	var inset := 8.0
	UIChrome.draw_corner_reticles(self,
		Rect2(inset, inset, w - inset * 2.0, h - inset * 2.0),
		Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b, 0.6), 14.0, 0.8)


# Top-left ops label chip — header-band motif (C_PANEL_HI fill + 3 px accent
# left stripe + label).
func _draw_header_chip() -> void:
	var x := MARGIN
	var y := MARGIN
	var chip_w := 200.0
	var ticks := WarStateManager.supply_tier
	var label := "FRONTIER MAP // OPS-%02d" % ticks
	UIChrome.draw_header_band(self, ThemeDB.fallback_font, x, y, chip_w, label,
		C_FRIENDLY, 18.0, 9, 10.0)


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

	# Shared BFS: unreachable is ABSENCE from the map, never a sentinel that
	# could leak into a comparison.
	var prev: Dictionary = SectorGraph.prev_map(sectors, root_idx)
	if not prev.has(selected_idx):
		return
	var path: Array = SectorGraph.path_via_prev(prev, root_idx, selected_idx)
	path.push_front(root_idx)   # the draw loop wants the root included

	# Draw thicker accent-green dashed segments along the route
	var route_col := Color(C_FRIENDLY.r, C_FRIENDLY.g, C_FRIENDLY.b,
		0.65 + abs(sin(_pulse)) * 0.30)
	for i in path.size() - 1:
		var a: Vector2 = _map_to_screen(sectors[path[i]].position)
		var b: Vector2 = _map_to_screen(sectors[path[i + 1]].position)
		UIChrome.draw_dashed_line(self, a, b, route_col, 2.2, 8.0, 4.0)


# ---------------------------------------------------------------------------
# Migration formations (M5) — directional task-force arrows
# ---------------------------------------------------------------------------

# Per-size-class arrow weight: line width + arrowhead size scale with the task
# force size so a LARGE column reads heavier than a lone SMALL frigate run.
const _MIG_WIDTH  := {1: 1.6, 2: 2.6, 3: 3.6}
const _MIG_HEAD   := {1: 5.0, 2: 7.0, 3: 9.0}

# Draw a directional arrow along each active migration edge. Tinted by side
# (friendly green / enemy red), sized by size_class, with a flowing dash that
# travels in the migration direction (pulsed) so the player reads WHERE forces
# are massing and WHICH WAY they flow. Reads at strategic zoom because the
# arrowheads are anchored at the destination sector hex.
func _draw_migration_formations(sectors: Array) -> void:
	var events: Array = WarStateManager.migration_events
	if events.is_empty():
		return
	for e: Dictionary in events:
		var from_idx: int = int(e["from"])
		var to_idx: int = int(e["to"])
		if from_idx < 0 or from_idx >= sectors.size() or to_idx < 0 or to_idx >= sectors.size():
			continue
		var size_class: int = int(e.get("size_class", 1))
		var side: int = int(e.get("side", 0))
		var base_col: Color = C_FRIENDLY if side == 0 else C_ENEMY
		var a := _map_to_screen(sectors[from_idx].position)
		var b := _map_to_screen(sectors[to_idx].position)
		_draw_formation_arrow(a, b, base_col, size_class)


# A single task-force arrow from a → b. The shaft stops short of the destination
# hex so the arrowhead lands on the hex rim; a short pulsed dash slides along
# the shaft in the travel direction as a motion tell.
func _draw_formation_arrow(a: Vector2, b: Vector2, col: Color, size_class: int) -> void:
	var total := a.distance_to(b)
	if total < 4.0:
		return
	var dir := (b - a) / total
	var perp := Vector2(-dir.y, dir.x)
	var width: float = _MIG_WIDTH.get(size_class, 1.6)
	var head: float = _MIG_HEAD.get(size_class, 5.0)
	# Stop the shaft a little short of both hex rims.
	var start := a + dir * (BLIP_R + 2.0)
	var tip := b - dir * (BLIP_R + 2.0)
	var shaft_len := start.distance_to(tip)
	if shaft_len < 2.0:
		return

	# Faint full shaft so the lane reads even between dash beats.
	draw_line(start, tip, Color(col.r, col.g, col.b, 0.30), width)

	# Flowing dash — a bright segment sliding from start toward the tip, driven
	# by _pulse so the arrow visibly "moves" toward the destination.
	var phase: float = fmod(_pulse / TAU, 1.0)
	var dash_len: float = minf(shaft_len * 0.35, 22.0)
	var d0: float = phase * (shaft_len + dash_len) - dash_len
	var ds: float = clampf(d0, 0.0, shaft_len)
	var de: float = clampf(d0 + dash_len, 0.0, shaft_len)
	if de > ds:
		draw_line(start + dir * ds, start + dir * de,
			Color(col.r, col.g, col.b, 0.95), width)

	# Solid arrowhead at the destination rim.
	var back := tip - dir * head
	var hpts := PackedVector2Array([tip, back + perp * (head * 0.6), back - perp * (head * 0.6)])
	draw_colored_polygon(hpts, col)


# ---------------------------------------------------------------------------
# Commander markers (M5)
# ---------------------------------------------------------------------------

# Draw a marker for every commander (human or bot) at its current sector. Markers
# are side-colored (friendly green / enemy red), carry a human (◇) or bot (□)
# glyph, and the local human's marker pulses + gets a bright ring. Co-located
# commanders fan out around the hex so a joint battle reads as a cluster.
func _draw_commanders(sectors: Array) -> void:
	var commanders: Array = GameManager.commander_views()
	if commanders.is_empty():
		return
	# Group by sector so co-located commanders fan out instead of stacking.
	var by_sector: Dictionary = {}
	for c: Dictionary in commanders:
		var si: int = int(c.get("sector", -1))
		if si < 0 or si >= sectors.size():
			continue
		if not by_sector.has(si):
			by_sector[si] = []
		by_sector[si].append(c)

	for si: int in by_sector:
		var here: Array = by_sector[si]
		var center := _map_to_screen(sectors[si].position)
		var n := here.size()
		for k in n:
			var c: Dictionary = here[k]
			var off := Vector2.ZERO
			if n > 1:
				var ang: float = float(k) / float(n) * TAU - PI * 0.5
				off = Vector2(cos(ang), sin(ang)) * (BLIP_R + 9.0)
			_draw_commander_marker(center + off, c)


func _draw_commander_marker(pos: Vector2, c: Dictionary) -> void:
	var side: int = int(c.get("side", 0))
	var is_bot: bool = bool(c.get("is_bot", false))
	var is_local: bool = bool(c.get("is_local", false))
	var col: Color = C_FRIENDLY if side == 0 else C_ENEMY
	var r := 5.0

	# Small backing disc so the glyph reads over a busy hex.
	draw_circle(pos, r + 1.5, C_BG)

	if is_bot:
		# Bot — square chassis.
		var sq := r * 0.8
		var box := PackedVector2Array([
			pos + Vector2(-sq, -sq), pos + Vector2(sq, -sq),
			pos + Vector2(sq, sq), pos + Vector2(-sq, sq), pos + Vector2(-sq, -sq)])
		draw_polyline(box, col, 1.5)
	else:
		# Human — diamond chassis.
		var dpts := PackedVector2Array([
			pos + Vector2(0, -r), pos + Vector2(r, 0),
			pos + Vector2(0, r), pos + Vector2(-r, 0), pos + Vector2(0, -r)])
		draw_polyline(dpts, col, 1.5)

	# Centre dot — the carrier hull.
	draw_circle(pos, 1.6, col)

	# Local human — bright pulsing ring so "that's me" reads instantly.
	if is_local:
		var pulse: float = 0.55 + abs(sin(_pulse)) * 0.45
		draw_arc(pos, r + 4.0, 0.0, TAU, 18,
			Color(C_SELECTED.r, C_SELECTED.g, C_SELECTED.b, pulse), 1.4)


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
	UIChrome.draw_header_band(self, font, lx, ly, lw, "LEGEND",
		C_FRIENDLY, 16.0, 9, 10.0)

	# Two columns of control swatches
	var rows := [
		[Vector2(20, 34), HEX_FILL_FRIENDLY,  C_FRIENDLY,  "FRIENDLY"],
		[Vector2(120, 34), HEX_FILL_CONTESTED, C_CONTESTED, "CONTESTED"],
		[Vector2(20, 54), HEX_FILL_ENEMY,     C_ENEMY,     "ENEMY · * ORIGIN"],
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
	UIChrome.draw_dashed_line(self, jp, jp + Vector2(24, 0),
		C_FRIENDLY, 2.2, 6.0, 3.0)
	draw_string(font, jp + Vector2(30, 3),
		"ROUTE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_TEXT)
