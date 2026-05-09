extends Node2D

const MissionBadge = preload("res://scripts/ui/MissionBadge.gd")
const UIChrome     = preload("res://scripts/ui/UIChrome.gd")

# ---------------------------------------------------------------------------
# Layout
# ---------------------------------------------------------------------------
const MAP_W    := 800.0
const MAP_H    := 720.0
const PANEL_X  := 810.0
const PANEL_W  := 462.0
const SCREEN_H := 720.0

# ---------------------------------------------------------------------------
# Palette
# ---------------------------------------------------------------------------
const C_BG        := Color(0.04, 0.06, 0.10)
const C_BORDER    := Color(0.14, 0.26, 0.20)
const C_HEADER    := Color(0.24, 0.40, 0.32)
const C_TEXT      := Color(0.65, 0.88, 0.75)
const C_DIM       := Color(0.35, 0.52, 0.43)
const C_ACCENT    := Color(0.22, 0.92, 0.48)
const C_WARN      := Color(0.92, 0.82, 0.12)
const C_DANGER    := Color(0.92, 0.22, 0.22)
const C_FRIENDLY  := Color(0.20, 0.90, 0.45)
const C_CONTESTED := Color(0.90, 0.80, 0.10)
const C_ENEMY     := Color(0.90, 0.22, 0.22)
const C_LANE      := Color(0.14, 0.22, 0.28, 0.60)
const C_TARGET_RING := Color(0.92, 0.92, 0.30)

# Button colours
const C_BTN_IDLE   := Color(0.06, 0.22, 0.14)
const C_BTN_HOVER  := Color(0.10, 0.38, 0.22)
const C_BTN_BORDER := Color(0.22, 0.88, 0.48)
const C_BTN_TEXT   := Color(0.28, 1.00, 0.55)
const C_LCH_IDLE   := Color(0.14, 0.10, 0.03)
const C_LCH_HOVER  := Color(0.38, 0.26, 0.06)
const C_LCH_BORDER := Color(0.92, 0.82, 0.12)
const C_LCH_TEXT   := Color(1.00, 0.92, 0.28)

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _mission: MissionData = null
var _zoom_offset := Vector2.ZERO
var _zoom_scale  := 1.0
var _pulse       := 0.0

var _btn_launch      := Rect2()
var _btn_back        := Rect2()
var _launch_hover    := false
var _back_hover      := false


func _ready() -> void:
	_mission = GameManager.current_mission
	if _mission == null:
		_mission = MissionGenerator.generate_mission()
	if _mission == null:
		push_error("[BriefingScreen] No mission available")
		return
	_compute_zoom()
	set_process_input(true)


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


func _draw() -> void:
	if _mission == null:
		return
	var font := ThemeDB.fallback_font

	# Full background
	draw_rect(Rect2(0, 0, 1280, 720), C_BG)

	_draw_map_panel(font)

	# Panel divider
	draw_line(Vector2(PANEL_X - 5, 0), Vector2(PANEL_X - 5, SCREEN_H), C_BORDER, 2.0)

	_draw_detail_panel(font)


# ---------------------------------------------------------------------------
# Map panel (left side)
# ---------------------------------------------------------------------------

func _draw_map_panel(font: Font) -> void:
	var sectors := WarStateManager.sectors
	var target_idx := _mission.target_sector_idx
	var target: SectorData = sectors[target_idx]
	var tsp := _ms(target.position)   # target screen pos

	# Collect neighbor indices
	var nb_indices: Array[int] = []
	for idx in target.adjacent_indices:
		nb_indices.append(idx)

	# Map background + border
	draw_rect(Rect2(0, 0, MAP_W, MAP_H), C_BG)
	draw_rect(Rect2(0, 0, MAP_W, MAP_H), C_BORDER, false, 1.5)

	# Jump lanes (target → neighbors)
	for nb_idx in nb_indices:
		var nb: SectorData = sectors[nb_idx]
		_draw_dashed(tsp, _ms(nb.position), C_LANE, 1.5, 8.0, 5.0)

	# Also lanes between neighbors
	for i in nb_indices.size():
		for j in range(i + 1, nb_indices.size()):
			var a: SectorData = sectors[nb_indices[i]]
			var b: SectorData = sectors[nb_indices[j]]
			if a.adjacent_indices.has(nb_indices[j]):
				_draw_dashed(_ms(a.position), _ms(b.position),
					Color(C_LANE.r, C_LANE.g, C_LANE.b, 0.28), 1.0, 6.0, 6.0)

	# Neighbor sector blips
	for nb_idx in nb_indices:
		var nb: SectorData = sectors[nb_idx]
		var sp := _ms(nb.position)
		var col := _ctrl_col(nb.control)
		draw_circle(sp, 6.0, col.darkened(0.35))
		draw_arc(sp, 6.0, 0.0, TAU, 24, col, 1.0)
		var nb_w: float = font.get_string_size(nb.sector_name,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
		var nb_x: float = sp.x + 9.0
		if nb_x + nb_w > MAP_W - 4.0:
			nb_x = sp.x - 9.0 - nb_w
		draw_string(font, Vector2(nb_x, sp.y + 4.0),
			nb.sector_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		# Small control badge
		var badge: String = ["F", "C", "E"][nb.control]
		draw_string(font, sp + Vector2(-3.5, 4.0),
			badge, HORIZONTAL_ALIGNMENT_LEFT, -1, 7, col)

	# Target sector — pulsing triple ring
	var ring_a: Color = C_TARGET_RING.lerp(Color.WHITE, float(abs(sin(_pulse))) * 0.3)
	draw_arc(tsp, 22.0 + abs(sin(_pulse)) * 3.0, 0.0, TAU, 48, ring_a.darkened(0.5), 1.0)
	draw_arc(tsp, 16.0, 0.0, TAU, 48, ring_a, 1.5)
	draw_circle(tsp, 8.0, _ctrl_col(target.control))
	draw_arc(tsp, 8.0, 0.0, TAU, 24, _ctrl_col(target.control).lightened(0.4), 1.0)

	# HQ / enemy origin marker
	if target.is_hq:
		_draw_hq(tsp, C_FRIENDLY)
	elif target.is_enemy_origin:
		_draw_x(tsp, C_ENEMY)

	# Fleet formation around the target
	_draw_fleet_formation(tsp, target.enemy_fleet,   C_ENEMY,    false)
	_draw_fleet_formation(tsp, target.friendly_fleet, C_FRIENDLY, true)

	# Target label — center under the blip and clamp to map bounds
	var ctrl_label := target.control_label()
	var thr_label  := target.threat_level()
	var label_y    := tsp.y + 34.0
	var name_w: float = font.get_string_size(target.sector_name,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
	var sub_str := ctrl_label + "  |  " + thr_label
	var sub_w: float = font.get_string_size(sub_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
	var name_x: float = clamp(tsp.x - name_w * 0.5, 4.0, MAP_W - name_w - 4.0)
	var sub_x: float  = clamp(tsp.x - sub_w * 0.5,  4.0, MAP_W - sub_w - 4.0)
	draw_string(font, Vector2(name_x, label_y),
		target.sector_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_TEXT)
	draw_string(font, Vector2(sub_x, label_y + 14),
		sub_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, _ctrl_col(target.control))

	# Intel reveal tag — set by SWEEP full-clear. When the target sector has
	# an active intel reveal we surface the live enemy fleet roster instead of
	# the captured snapshot, and flag it with a small accent tag under the
	# control/threat sub-line so the player can tell stale intel from fresh.
	if WarStateManager.is_sector_intel_revealed(target_idx):
		var tag := "[ INTEL: REVEALED ]"
		var tag_w: float = font.get_string_size(tag,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
		var tag_x: float = clamp(tsp.x - tag_w * 0.5, 4.0, MAP_W - tag_w - 4.0)
		var tag_a: float = 0.65 + abs(sin(_pulse * 1.4)) * 0.35
		draw_string(font, Vector2(tag_x, label_y + 28),
			tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, tag_a))

	# Map kv-band header
	_draw_kv_band(0, 0, MAP_W, "SECTOR INTELLIGENCE")
	_draw_legend(font)


func _draw_fleet_formation(center: Vector2, fleet: Dictionary,
		col: Color, friendly: bool) -> void:
	# Angle offset so enemy and friendly don't overlap on contested sectors
	var base_angle := 0.0 if not friendly else PI

	# Carriers (ring 1, radius 50)
	var carriers: int = fleet.get("carriers", 0)
	for i in carriers:
		var pos := _ring_pos(center, 50.0, i, carriers, base_angle - PI * 0.25)
		_draw_carrier_blip(pos, col)

	# Support carriers (ring 1.5, radius 65) — between fleet carrier and cruiser
	var sk: int = fleet.get("support_carriers", 0)
	for i in sk:
		var pos := _ring_pos(center, 65.0, i, sk, base_angle - PI * 0.05)
		_draw_carrier_blip(pos, col, 8.5)

	# Cruisers (ring 2, radius 80)
	var cruisers: int = fleet.get("cruisers", 0)
	for i in cruisers:
		var pos := _ring_pos(center, 80.0, i, cruisers, base_angle + PI * 0.1)
		_draw_cruiser_blip(pos, col)

	# Destroyers (ring 3, radius 115)
	var destroyers: int = fleet.get("destroyers", 0)
	for i in destroyers:
		var pos := _ring_pos(center, 115.0, i, destroyers, base_angle - PI * 0.15)
		_draw_destroyer_blip(pos, col)

	# Frigates (ring 4, radius 150) — flickering
	var frigates: int = fleet.get("frigates", 0)
	for i in frigates:
		var pos := _ring_pos(center, 150.0, i, frigates, base_angle + PI * 0.05)
		_draw_frigate_blip(pos, col)


func _draw_legend(font: Font) -> void:
	var lx := 8.0
	var ly := MAP_H - 40.0
	for entry in [["●", C_FRIENDLY, "FRIENDLY"], ["●", C_CONTESTED, "CONTESTED"], ["●", C_ENEMY, "ENEMY"]]:
		draw_string(font, Vector2(lx, ly), entry[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, entry[1])
		draw_string(font, Vector2(lx + 12, ly), entry[2], HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		lx += 82.0


# ---------------------------------------------------------------------------
# Detail panel (right side)
# ---------------------------------------------------------------------------

func _draw_detail_panel(font: Font) -> void:
	var m     := _mission
	var target: SectorData = WarStateManager.sectors[m.target_sector_idx]
	var y     := 12.0
	var px    := PANEL_X - 4
	var pw    := PANEL_W + 4

	# ── HEAD: title + threat verdict ─────────────────────────────────────
	# Mission badge + accent-coloured title
	MissionBadge.draw(self, Vector2(px + 18, y + 22),
		m.mission_type, m.threat_level, 0.7)
	draw_string(font, Vector2(px + 40, y + 28),
		m.type_label(), HORIZONTAL_ALIGNMENT_LEFT, -1, 18, C_ACCENT)
	# Subtitle — sector + difficulty in dim caps
	var sub := "// %s · DIFF %d/5" % [target.sector_name.to_upper(), m.difficulty]
	draw_string(font, Vector2(px + 40, y + 46),
		sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
	# Threat badge — right-aligned pulsing box
	var thr_col := _threat_col(m.threat_level)
	var t_w := 92.0
	var t_x := px + pw - t_w - 6.0
	var t_rect := Rect2(t_x, y + 8, t_w, 28)
	var pulse_a: float = 0.65 + abs(sin(_pulse)) * 0.35
	draw_rect(t_rect, Color(thr_col.r, thr_col.g, thr_col.b, 0.12))
	draw_rect(t_rect, Color(thr_col.r, thr_col.g, thr_col.b, pulse_a), false, 1.2)
	var t_size := font.get_string_size(m.threat_level, HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
	draw_string(font, Vector2(t_x + (t_w - t_size.x) * 0.5, y + 26),
		m.threat_level, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, thr_col)
	y += 60
	# Dashed bottom rule
	var dx := px + 4.0
	while dx < px + pw - 4.0:
		var x2 := minf(dx + 6.0, px + pw - 4.0)
		draw_line(Vector2(dx, y), Vector2(x2, y), C_BORDER, 1.0)
		dx += 10.0
	y += 10.0

	# ── SECTOR panel ─────────────────────────────────────────────────────
	var sec_h := 76.0
	_draw_panel_chrome(px, y, pw, sec_h)
	_draw_kv_band(px, y, pw, "SECTOR")
	var sy := y + 22.0
	_stat_line(font, px, sy, pw, "NAME", target.sector_name, C_TEXT); sy += 16
	_stat_line(font, px, sy, pw, "STATUS",
		target.control_label(), _ctrl_col(target.control)); sy += 16
	_stat_line(font, px, sy, pw, "THREAT",
		m.threat_level, _threat_col(m.threat_level))
	y += sec_h + 8

	# ── OBJECTIVES panel ─────────────────────────────────────────────────
	var obj_lines: Array[String] = _wrap(m.primary_objective, 56)
	var obj_secondary: Array[String] = []
	if m.secondary_objective != "":
		obj_secondary = _wrap(m.secondary_objective, 56)
	var obj_h: float = 30.0 + float(obj_lines.size()) * 14.0
	if obj_secondary.size() > 0:
		obj_h += 22.0 + float(obj_secondary.size()) * 14.0
	_draw_panel_chrome(px, y, pw, obj_h)
	_draw_kv_band(px, y, pw, "OBJECTIVES")
	var oy := y + 22.0
	draw_string(font, Vector2(px + 12, oy + 9),
		"PRIMARY", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
	oy += 14
	for line: String in obj_lines:
		draw_string(font, Vector2(px + 18, oy + 10),
			line, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_TEXT)
		oy += 14
	if obj_secondary.size() > 0:
		oy += 4
		draw_string(font, Vector2(px + 12, oy + 9),
			"SECONDARY", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		oy += 14
		for line: String in obj_secondary:
			draw_string(font, Vector2(px + 18, oy + 10),
				line, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_DIM.lightened(0.15))
			oy += 14
	y += obj_h + 8

	# ── ENEMY INTEL panel ────────────────────────────────────────────────
	# Prefer the live sector roster when intel is freshly revealed (SWEEP
	# full-clear); fall back to the briefing snapshot otherwise.
	var fleet: Dictionary
	var intel_revealed := WarStateManager.is_sector_intel_revealed(m.target_sector_idx)
	if intel_revealed:
		fleet = target.enemy_fleet
	else:
		fleet = m.enemy_fleet_snapshot
	var intel_rows: Array = []
	for ship_type: Array in [["carriers",         "CARRIER"],
							 ["support_carriers", "SUPPORT CARRIER"],
							 ["cruisers",         "CRUISER"],
							 ["destroyers",       "DESTROYER"],
							 ["frigates",         "FRIGATE"]]:
		var count: int = fleet.get(ship_type[0], 0)
		if count > 0:
			intel_rows.append([ship_type[1], count])
	var intel_h: float = 28.0 + maxf(1.0, float(intel_rows.size())) * 18.0
	_draw_panel_chrome(px, y, pw, intel_h)
	var intel_label := "ENEMY INTEL · LIVE" if intel_revealed else "ENEMY INTEL"
	_draw_kv_band(px, y, pw, intel_label)
	var iy := y + 24.0
	if intel_rows.is_empty():
		draw_string(font, Vector2(px + 14, iy + 12),
			"// NO CONTACTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	else:
		for row: Array in intel_rows:
			_draw_intel_row(row[0], row[1], iy + 13, font)
			iy += 18
	y += intel_h + 8

	# ── RECOMMENDED WINGS panel ──────────────────────────────────────────
	var rec_str := ", ".join(m.recommended_wings) if m.recommended_wings.size() > 0 else "—"
	var rec_lines: Array[String] = _wrap(rec_str, 56)
	var rec_h: float = 22.0 + float(rec_lines.size()) * 14.0 + 4.0
	_draw_panel_chrome(px, y, pw, rec_h)
	_draw_kv_band(px, y, pw, "RECOMMENDED WINGS")
	var ry := y + 22.0
	for line: String in rec_lines:
		draw_string(font, Vector2(px + 14, ry + 10),
			line, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_TEXT.darkened(0.1))
		ry += 14
	y += rec_h + 8

	# ── REASON (flavour) ─────────────────────────────────────────────────
	if m.generated_reason != "":
		var reason_lines: Array[String] = _wrap(m.generated_reason, 60)
		for line: String in reason_lines:
			if y > SCREEN_H - 110.0:
				break
			draw_string(font, Vector2(px + 6, y + 10),
				"// " + line, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
			y += 13
		y += 6

	# ── CARRIER READINESS ───────────────────────────────────────────────
	y = SCREEN_H - 90.0
	var op_wings := GameManager.available_wings().size()
	var total_wings := GameManager.wings.size()
	var ready_col: Color = C_ACCENT if op_wings > 0 else C_DANGER
	_stat_line(font, px, y, pw, "WINGS READY",
		"%d / %d" % [op_wings, total_wings], ready_col)
	y += 24

	# ── BUTTONS ──────────────────────────────────────────────────────────
	var btn_h := 36.0
	var btn_half: float = (pw - 8.0) * 0.5

	# BACK button — accent green chrome
	_btn_back = Rect2(px, y, btn_half, btn_h)
	var bk_bg := C_BTN_HOVER if _back_hover else C_BTN_IDLE
	var bk_bdr: Color = C_BTN_BORDER
	if _back_hover:
		bk_bdr = Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, pulse_a)
	draw_rect(_btn_back, bk_bg)
	draw_rect(_btn_back, bk_bdr, false, 1.2)
	draw_rect(Rect2(_btn_back.position.x, _btn_back.position.y, 2.0, _btn_back.size.y),
		C_BTN_BORDER)
	_draw_btn_label("[ ◄ BACK ]", _btn_back, font, C_BTN_TEXT)

	# LAUNCH button — gold/warn chrome with pulsing border
	_btn_launch = Rect2(px + btn_half + 8, y, btn_half, btn_h)
	var lc_bg := C_LCH_HOVER if _launch_hover else C_LCH_IDLE
	var lc_bdr: Color = C_LCH_BORDER
	var lpulse: float = 0.65 + abs(sin(_pulse)) * 0.35
	lc_bdr = Color(C_LCH_BORDER.r, C_LCH_BORDER.g, C_LCH_BORDER.b, lpulse)
	draw_rect(_btn_launch, lc_bg)
	draw_rect(_btn_launch, lc_bdr, false, 1.4)
	draw_rect(Rect2(_btn_launch.position.x, _btn_launch.position.y, 2.0, _btn_launch.size.y),
		C_LCH_BORDER)
	_draw_btn_label("[ LAUNCH ► ]", _btn_launch, font, C_LCH_TEXT)


func _draw_intel_row(ship_type: String, count: int, y: float, font: Font) -> void:
	# Mini ship icon placeholder (small rect for the ship class visual)
	var icon_x := PANEL_X + 2.0
	var icon_w := 10.0
	var icon_h := 8.0
	var iy     := y - 7.0
	match ship_type:
		"CARRIER":
			draw_rect(Rect2(icon_x, iy, icon_w, icon_h), C_ENEMY.darkened(0.3))
			draw_rect(Rect2(icon_x, iy, icon_w, icon_h), C_ENEMY, false, 1.0)
			draw_line(Vector2(icon_x + icon_w * 0.5, iy), Vector2(icon_x + icon_w * 0.5, iy + icon_h), C_ENEMY, 0.8)
		"CRUISER":
			draw_rect(Rect2(icon_x, iy + 1, icon_w, icon_h - 2), C_ENEMY.darkened(0.3))
			draw_rect(Rect2(icon_x, iy + 1, icon_w, icon_h - 2), C_ENEMY, false, 1.0)
		"DESTROYER":
			var pts := PackedVector2Array([
				Vector2(icon_x + icon_w * 0.5, iy),
				Vector2(icon_x + icon_w, iy + icon_h * 0.5),
				Vector2(icon_x + icon_w * 0.5, iy + icon_h),
				Vector2(icon_x, iy + icon_h * 0.5),
			])
			draw_colored_polygon(pts, C_ENEMY.darkened(0.3))
			for i in 4:
				draw_line(pts[i], pts[(i + 1) % 4], C_ENEMY, 0.8)
		"FRIGATE":
			var flicker_col := Color(C_ENEMY.r, C_ENEMY.g, C_ENEMY.b,
				0.4 + abs(sin(_pulse * 1.7)) * 0.55)
			draw_arc(Vector2(icon_x + 5, iy + 4), 4.0, 0.0, TAU, 10, flicker_col, 1.0)
	draw_string(font, Vector2(icon_x + 18, y),
		"%d× %s" % [count, ship_type], HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_TEXT)


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var p: Vector2 = event.position
		var was_l := _launch_hover
		var was_b := _back_hover
		_launch_hover = _btn_launch.has_point(p)
		_back_hover   = _btn_back.has_point(p)
		if was_l != _launch_hover or was_b != _back_hover:
			queue_redraw()

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var p: Vector2 = event.position
		if _btn_launch.has_point(p):
			_do_launch()
		elif _btn_back.has_point(p):
			_do_back()


func _do_back() -> void:
	get_node("/root/Main").go_to(GameManager.State.BASE)


func _do_launch() -> void:
	print("[Briefing] LAUNCH — %s in %s" % [
		_mission.type_label(),
		WarStateManager.sectors[_mission.target_sector_idx].sector_name
	])
	SoundManager.ui_click()
	GameManager.set_default_loadout()
	get_node("/root/Main").go_to(GameManager.State.LOADOUT)


# ---------------------------------------------------------------------------
# Zoom helpers
# ---------------------------------------------------------------------------

func _compute_zoom() -> void:
	var sectors := WarStateManager.sectors
	var target: SectorData = sectors[_mission.target_sector_idx]

	var positions: Array[Vector2] = [target.position]
	for nb_idx in target.adjacent_indices:
		positions.append(sectors[nb_idx].position)

	var min_p: Vector2 = positions[0]
	var max_p: Vector2 = positions[0]
	for p in positions:
		min_p = Vector2(minf(min_p.x, p.x), minf(min_p.y, p.y))
		max_p = Vector2(maxf(max_p.x, p.x), maxf(max_p.y, p.y))

	# Guarantee a minimum window of 500 map units around target
	var pad := 250.0
	min_p = Vector2(minf(min_p.x, target.position.x - pad),
					minf(min_p.y, target.position.y - pad))
	max_p = Vector2(maxf(max_p.x, target.position.x + pad),
					maxf(max_p.y, target.position.y + pad))

	# Extra margin so blips at edges don't clip
	min_p -= Vector2(120.0, 120.0)
	max_p += Vector2(120.0, 120.0)

	var bbox := max_p - min_p
	_zoom_scale  = minf((MAP_W - 20) / bbox.x, (MAP_H - 20) / bbox.y)
	_zoom_offset = Vector2(MAP_W, MAP_H) * 0.5 - (min_p + max_p) * 0.5 * _zoom_scale


func _ms(map_pos: Vector2) -> Vector2:
	return map_pos * _zoom_scale + _zoom_offset


# ---------------------------------------------------------------------------
# Ship blip drawers
# ---------------------------------------------------------------------------

func _draw_carrier_blip(pos: Vector2, col: Color, sz: float = 11.0) -> void:
	draw_rect(Rect2(pos - Vector2(sz, sz) * 0.5, Vector2(sz, sz)), col.darkened(0.4))
	draw_rect(Rect2(pos - Vector2(sz, sz) * 0.5, Vector2(sz, sz)), col, false, 1.5)
	draw_line(pos - Vector2(sz * 0.4, 0), pos + Vector2(sz * 0.4, 0), col, 0.9)
	draw_line(pos - Vector2(0, sz * 0.4), pos + Vector2(0, sz * 0.4), col, 0.9)


func _draw_cruiser_blip(pos: Vector2, col: Color, sz: float = 8.5) -> void:
	draw_rect(Rect2(pos - Vector2(sz, sz) * 0.5, Vector2(sz, sz)), col.darkened(0.45))
	draw_rect(Rect2(pos - Vector2(sz, sz) * 0.5, Vector2(sz, sz)), col, false, 1.2)


func _draw_destroyer_blip(pos: Vector2, col: Color, r: float = 6.5) -> void:
	var pts := PackedVector2Array([
		pos + Vector2(0, -r),
		pos + Vector2(r,  0),
		pos + Vector2(0,  r),
		pos + Vector2(-r, 0),
	])
	draw_colored_polygon(pts, col.darkened(0.45))
	for i in 4:
		draw_line(pts[i], pts[(i + 1) % 4], col, 1.0)


func _draw_frigate_blip(pos: Vector2, col: Color, r: float = 5.0) -> void:
	var flicker: float = float(abs(sin(_pulse * 1.7 + pos.x * 0.01)))
	var fc := Color(col.r, col.g, col.b, 0.35 + flicker * 0.60)
	for i in 3:
		var a0 := float(i) / 3.0 * TAU
		draw_arc(pos, r, a0, a0 + TAU / 4.5, 6, fc, 1.2)


# ---------------------------------------------------------------------------
# Ring layout
# ---------------------------------------------------------------------------

func _ring_pos(center: Vector2, radius: float, idx: int,
		total: int, angle_offset: float) -> Vector2:
	if total == 0:
		return center
	var a := angle_offset + (float(idx) / maxf(total, 1)) * TAU
	return center + Vector2(cos(a), sin(a)) * radius


# ---------------------------------------------------------------------------
# Draw helpers
# ---------------------------------------------------------------------------

func _draw_panel_chrome(x: float, y: float, w: float, h: float) -> void:
	UIChrome.draw_panel_chrome(self, x, y, w, h)


func _draw_kv_band(x: float, y: float, w: float, label: String,
		text_col: Color = C_ACCENT) -> void:
	UIChrome.draw_kv_band(self, x, y, w, label, text_col)


func _stat_line(font: Font, x: float, y: float, w: float,
		key: String, value: String, val_col: Color = C_TEXT) -> void:
	UIChrome.draw_stat_line(self, font, x, y, w, key, value, val_col)


func _draw_btn_label(label: String, rect: Rect2, font: Font, col: Color) -> void:
	var lw: float = font.get_string_size(label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	var lx  := rect.position.x + (rect.size.x - lw) * 0.5
	var ly  := rect.position.y + rect.size.y * 0.65
	draw_string(font, Vector2(lx, ly), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)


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


func _draw_hq(pos: Vector2, col: Color) -> void:
	var bright: Color = col.lightened(float(abs(sin(_pulse))) * 0.5)
	var r: float = 20.0 + float(abs(sin(_pulse))) * 2.0
	draw_line(pos + Vector2(-r, 0), pos + Vector2(r, 0), bright, 1.5)
	draw_line(pos + Vector2(0, -r), pos + Vector2(0, r), bright, 1.5)


func _draw_x(pos: Vector2, col: Color) -> void:
	var r := 18.0
	draw_line(pos + Vector2(-r, -r), pos + Vector2(r,  r), col, 1.5)
	draw_line(pos + Vector2( r, -r), pos + Vector2(-r, r), col, 1.5)


func _ctrl_col(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return C_FRIENDLY
		SectorData.SectorControl.CONTESTED: return C_CONTESTED
		SectorData.SectorControl.ENEMY:     return C_ENEMY
	return Color.WHITE


func _threat_col(threat: String) -> Color:
	match threat:
		"CRITICAL": return C_DANGER
		"HIGH":     return Color(0.95, 0.52, 0.12)
		"MEDIUM":   return C_WARN
		"LOW":      return C_TEXT
	return C_DIM


func _diff_col(diff: int) -> Color:
	if diff >= 5: return C_DANGER
	if diff >= 4: return Color(0.95, 0.52, 0.12)
	if diff >= 3: return C_WARN
	return C_ACCENT


func _wrap(text: String, max_chars: int) -> Array[String]:
	var words := text.split(" ")
	var lines: Array[String] = []
	var cur := ""
	for word in words:
		if cur.length() + word.length() + 1 > max_chars:
			if cur != "":
				lines.append(cur)
			cur = word
		else:
			cur = (cur + " " + word).strip_edges()
	if cur != "":
		lines.append(cur)
	return lines
