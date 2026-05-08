extends Node2D

const MissionBadge   = preload("res://scripts/ui/MissionBadge.gd")
const UIChrome       = preload("res://scripts/ui/UIChrome.gd")

# ---------------------------------------------------------------------------
# Layout constants
# ---------------------------------------------------------------------------
const MAP_OFFSET_X := 8.0
const MAP_OFFSET_Y := 8.0
const PANEL_X      := 896.0    # left edge of side panel
const PANEL_W      := 376.0    # side panel width
const SCREEN_H     := 720.0

# Palette (terminal green-on-dark radar look)
const C_BG         := Color(0.04, 0.06, 0.10)
const C_BORDER     := Color(0.14, 0.26, 0.20)
const C_HEADER     := Color(0.24, 0.40, 0.32)
const C_TEXT       := Color(0.65, 0.88, 0.75)
const C_DIM        := Color(0.35, 0.52, 0.43)
const C_ACCENT     := Color(0.22, 0.92, 0.48)
const C_WARN       := Color(0.92, 0.82, 0.12)
const C_DANGER     := Color(0.92, 0.22, 0.22)
const C_BTN_IDLE   := Color(0.06, 0.22, 0.14)
const C_BTN_HOVER  := Color(0.10, 0.38, 0.22)
const C_BTN_BORDER := Color(0.22, 0.88, 0.48)
const C_BTN_TEXT   := Color(0.28, 1.00, 0.55)

var _map: WarMapDisplay
var _mission_options: Array[MissionData] = []
var _selected_idx: int = 0
var _btn_rect     := Rect2(0, 0, 0, 0)
var _btn_hovered  := false
var _btn_save_rect  := Rect2(0, 0, 0, 0)
var _btn_save_hover := false
var _btn_menu_rect  := Rect2(0, 0, 0, 0)
var _btn_menu_hover := false
var _save_flash_until: int = 0      # msec — show "SAVED" until this time

const SAVE_FLASH_MS := 1500
# Clickable card rects (one per mission option) — set during _draw, read in _input.
var _card_rects: Array[Rect2] = []
var _hover_card_idx: int = -1
var _pulse        := 0.0


func _current_mission() -> MissionData:
	if _selected_idx < 0 or _selected_idx >= _mission_options.size():
		return null
	return _mission_options[_selected_idx]


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


func _ready() -> void:
	# Campaign creation/load is owned by MainMenu now. Reaching BaseScreen
	# without a live campaign is a programming error.
	assert(not WarStateManager.sectors.is_empty(),
		"BaseScreen entered without an active campaign — must come via MainMenu")

	_mission_options = MissionGenerator.generate_mission_set(3)
	_selected_idx = 0

	_map = WarMapDisplay.new()
	_map.position = Vector2(MAP_OFFSET_X, MAP_OFFSET_Y)
	_map.sector_selected.connect(_on_sector_selected)
	add_child(_map)

	var sel := _current_mission()
	if sel:
		_map.set_selected(sel.target_sector_idx)

	set_process_input(true)


func _draw() -> void:
	var font := ThemeDB.fallback_font

	# Side panel background
	draw_rect(Rect2(PANEL_X - 6, 0, PANEL_W + 6, SCREEN_H), C_BG)
	draw_line(Vector2(PANEL_X - 6, 0), Vector2(PANEL_X - 6, SCREEN_H), C_BORDER, 2.0)

	var px := PANEL_X - 4
	var pw := PANEL_W + 4
	var y := 8.0

	# ── CARRIER STATUS panel ─────────────────────────────────────────────
	var stat_h := 96.0
	_draw_panel_chrome(px, y, pw, stat_h)
	_draw_kv_band(px, y, pw, "CARRIER STATUS")
	var sy := y + 22.0
	var class_labels := ["ESCORT CARRIER", "FLEET CARRIER", "SUPERCARRIER"]
	_stat_line(font, px, sy, pw, "CLASS",
		class_labels[GameManager.carrier_class], C_ACCENT); sy += 16
	_stat_line(font, px, sy, pw, "HULL",
		"%.0f%%" % (GameManager.carrier_hull_pct * 100),
		_pct_col(GameManager.carrier_hull_pct)); sy += 16
	_stat_line(font, px, sy, pw, "SCORE",
		"%d PTS" % GameManager.score, C_TEXT); sy += 16
	var tier := WarStateManager.supply_tier
	var tier_cols := [C_DANGER, C_DANGER, C_WARN, C_ACCENT, C_ACCENT]
	_stat_line(font, px, sy, pw, "SUPPLY",
		"TIER %d" % tier, tier_cols[tier - 1])
	y += stat_h + 6

	# ── RESOURCES panel ──────────────────────────────────────────────────
	var res_h := 22.0 + 4 * 16.0 + 6.0
	_draw_panel_chrome(px, y, pw, res_h)
	_draw_kv_band(px, y, pw, "RESOURCES")
	var ry := y + 22.0
	ry = _resbar(font, px, ry, pw, "FUEL",      GameManager.fuel)
	ry = _resbar(font, px, ry, pw, "ROCKETS",   GameManager.rockets)
	ry = _resbar(font, px, ry, pw, "TORPEDOES", GameManager.torpedoes)
	ry = _resbar(font, px, ry, pw, "AMMO",      GameManager.munitions)
	y += res_h + 6

	# ── MISSION OPTIONS ───────────────────────────────────────────────────
	if not _mission_options.is_empty():
		y = _draw_mission_options(y, font)

	# ── SECTOR INTEL ─────────────────────────────────────────────────────
	y = _draw_sector_intel(y, font)

	# ── SAVE GAME / EXIT TO MENU buttons (fixed bottom of panel) ─────────
	var strip_w := PANEL_W - 4
	var half := (strip_w - 4.0) * 0.5
	_btn_save_rect = Rect2(PANEL_X, SCREEN_H - 32, half, 26)
	_btn_menu_rect = Rect2(PANEL_X + half + 4.0, SCREEN_H - 32, half, 26)

	var save_flashing := Time.get_ticks_msec() < _save_flash_until

	# SAVE GAME — radar green
	var sv_bg: Color
	var sv_bdr: Color
	var sv_text: Color
	if save_flashing:
		sv_bg = Color(0.10, 0.38, 0.22, 0.85)
		sv_bdr = C_BTN_BORDER
		sv_text = C_BTN_TEXT
	elif _btn_save_hover:
		sv_bg = C_BTN_HOVER
		sv_bdr = C_BTN_BORDER
		sv_text = C_BTN_TEXT
	else:
		sv_bg = C_BTN_IDLE
		sv_bdr = Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, 0.6)
		sv_text = C_ACCENT
	draw_rect(_btn_save_rect, sv_bg)
	draw_rect(_btn_save_rect, sv_bdr, false, 1.0)
	draw_rect(Rect2(_btn_save_rect.position.x, _btn_save_rect.position.y,
		2.0, _btn_save_rect.size.y), C_BTN_BORDER)
	var sv_lbl := "[ SAVED ]" if save_flashing else "[ SAVE GAME ]"
	var sv_size := font.get_string_size(sv_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, Vector2(
			_btn_save_rect.position.x + (_btn_save_rect.size.x - sv_size.x) * 0.5,
			SCREEN_H - 14),
		sv_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, sv_text)

	# EXIT TO MENU — neutral
	var em_bg: Color  = Color(0.06, 0.10, 0.08, 0.85) if _btn_menu_hover else Color(0.04, 0.07, 0.06, 0.85)
	var em_bdr: Color = C_DIM if _btn_menu_hover else C_BORDER
	var em_text: Color = C_TEXT if _btn_menu_hover else C_DIM
	draw_rect(_btn_menu_rect, em_bg)
	draw_rect(_btn_menu_rect, em_bdr, false, 1.0)
	draw_rect(Rect2(_btn_menu_rect.position.x, _btn_menu_rect.position.y,
		2.0, _btn_menu_rect.size.y), C_DIM)
	var em_lbl := "[ EXIT TO MENU ]"
	var em_size := font.get_string_size(em_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, Vector2(
			_btn_menu_rect.position.x + (_btn_menu_rect.size.x - em_size.x) * 0.5,
			SCREEN_H - 14),
		em_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, em_text)


func _draw_mission_options(y: float, font: Font) -> float:
	var px := PANEL_X - 4
	var pw := PANEL_W + 4

	# Header band
	_draw_kv_band(px, y, pw, "MISSION OPTIONS")
	y += 22.0

	_card_rects.clear()

	var card_h := 56.0
	var gap := 4.0
	for i in _mission_options.size():
		var m: MissionData = _mission_options[i]
		var s: SectorData = WarStateManager.sectors[m.target_sector_idx]
		var rect := Rect2(PANEL_X, y, PANEL_W - 4, card_h)
		_card_rects.append(rect)

		var is_sel := (i == _selected_idx)
		var is_hov := (i == _hover_card_idx)

		# Card background — selected stays bright, others dim
		var card_bg: Color
		if is_sel:
			card_bg = Color(0.06, 0.14, 0.09)
		elif is_hov:
			card_bg = Color(0.05, 0.10, 0.07)
		else:
			card_bg = Color(0.03, 0.06, 0.05)
		draw_rect(rect, card_bg)

		# Border — pulsing accent on selected, dim on unselected
		var bdr_col: Color
		if is_sel:
			var pa: float = 0.55 + abs(sin(_pulse)) * 0.35
			bdr_col = Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, pa)
		elif is_hov:
			bdr_col = C_HEADER
		else:
			bdr_col = C_BORDER
		draw_rect(rect, bdr_col, false, 1.2 if is_sel else 1.0)

		# Left stripe — accent for selected, dim for others
		draw_rect(Rect2(rect.position.x, rect.position.y, 2.0, rect.size.y),
			C_BTN_BORDER if is_sel else C_BORDER)

		var text_alpha: float = 1.0 if is_sel else 0.65

		# Row 1: badge + mission type label + threat badge (right)
		MissionBadge.draw(self, Vector2(rect.position.x + 16, rect.position.y + 14),
			m.mission_type, m.threat_level, 0.55)
		var type_col := Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 34, rect.position.y + 17),
			m.type_label(), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, type_col)
		var thr_col := _threat_col(m.threat_level)
		thr_col.a = text_alpha
		var thr_size := font.get_string_size(m.threat_level, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
		var thr_w := thr_size.x + 12.0
		var thr_x := rect.position.x + rect.size.x - 8.0 - thr_w
		var thr_rect := Rect2(thr_x, rect.position.y + 6, thr_w, 14)
		draw_rect(thr_rect, Color(thr_col.r, thr_col.g, thr_col.b, 0.10))
		draw_rect(thr_rect, thr_col, false, 1.0)
		draw_string(font, Vector2(thr_x + 6, rect.position.y + 16),
			m.threat_level, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, thr_col)

		# Row 2: sector name (left) + difficulty bar (right)
		var sec_col := Color(C_TEXT.r, C_TEXT.g, C_TEXT.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 12, rect.position.y + 34),
			s.sector_name, HORIZONTAL_ALIGNMENT_LEFT, pw - 110, 10, sec_col)
		var dc := _diff_col(m.difficulty)
		dc.a = text_alpha
		var diff_str := "DIFF %d/5" % m.difficulty
		var d_size := font.get_string_size(diff_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
		draw_string(font, Vector2(rect.position.x + rect.size.x - 12 - d_size.x,
			rect.position.y + 34), diff_str,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, dc)

		# Row 3: one-line objective (truncated)
		var obj_col := Color(C_DIM.r, C_DIM.g, C_DIM.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 12, rect.position.y + 49),
			m.primary_objective, HORIZONTAL_ALIGNMENT_LEFT, pw - 24, 9, obj_col)

		y += card_h + gap

	y += 4.0

	# Accept button — accent green chrome with pulsing border + left stripe
	var btn_h := 32.0
	_btn_rect = Rect2(PANEL_X, y, PANEL_W - 4, btn_h)
	var bg := C_BTN_HOVER if _btn_hovered else C_BTN_IDLE
	draw_rect(_btn_rect, bg)
	var pulse_a: float = 0.65 + abs(sin(_pulse)) * 0.35
	var bdr := Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, pulse_a)
	draw_rect(_btn_rect, bdr, false, 1.4)
	draw_rect(Rect2(_btn_rect.position.x, _btn_rect.position.y, 2.0, _btn_rect.size.y),
		C_BTN_BORDER)
	var label := "[ ACCEPT MISSION ► ]"
	var lbl_size := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
	var lx: float = _btn_rect.position.x + (_btn_rect.size.x - lbl_size.x) * 0.5
	draw_string(font, Vector2(lx, y + 21.0), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_BTN_TEXT)
	y += btn_h + 6

	return y


const FLEET_CLASSES := [
	["frigates",         "F"],
	["destroyers",       "D"],
	["cruisers",         "C"],
	["support_carriers", "S"],
	["carriers",         "K"],
]


func _draw_sector_intel(y: float, font: Font) -> float:
	var sectors: Array = WarStateManager.sectors
	var idx: int = _map.selected_idx if _map else -1
	if idx < 0 or idx >= sectors.size():
		return y
	var s: SectorData = sectors[idx]

	var px := PANEL_X - 4
	var pw := PANEL_W + 4
	var panel_h := 144.0

	_draw_panel_chrome(px, y, pw, panel_h)
	_draw_kv_band(px, y, pw, "SECTOR INTEL")

	# Row 1: sector name (left) + scan-status pill (right)
	var row_y := y + 32.0
	draw_string(font, Vector2(px + 12, row_y),
		s.sector_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)
	var pill := "SCANNED" if s.scanned else "NO INTEL"
	var pill_col: Color = C_ACCENT if s.scanned else C_WARN
	if not s.scanned and s.control == SectorData.SectorControl.ENEMY:
		pill_col = C_DANGER
	var pill_size := font.get_string_size(pill, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	var pill_w := pill_size.x + 12.0
	var pill_x: float = px + pw - 12.0 - pill_w
	var pill_rect := Rect2(pill_x, row_y - 10.0, pill_w, 14.0)
	draw_rect(pill_rect, Color(pill_col.r, pill_col.g, pill_col.b, 0.10))
	draw_rect(pill_rect, pill_col, false, 1.0)
	draw_string(font, Vector2(pill_x + 6.0, row_y),
		pill, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, pill_col)

	# Row 2: control · strategic value
	row_y += 14.0
	var ctrl_col: Color = _control_color(s.control)
	draw_string(font, Vector2(px + 12, row_y),
		"%s · SV %d" % [s.control_label(), s.strategic_value],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, ctrl_col)

	# Row 3: column headers
	row_y += 16.0
	var col_w: float = (pw - 24.0) * 0.5
	var col_friendly_x: float = px + 12.0
	var col_enemy_x: float = px + 12.0 + col_w
	draw_string(font, Vector2(col_friendly_x, row_y),
		"FRIENDLY", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_ACCENT)
	draw_string(font, Vector2(col_enemy_x, row_y),
		"ENEMY", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DANGER)
	# Faint vertical divider between columns
	draw_line(
		Vector2(col_enemy_x - 6.0, row_y - 10.0),
		Vector2(col_enemy_x - 6.0, row_y + 70.0),
		C_BORDER, 1.0)

	# Rows 4–8: per-class fleet rosters
	row_y += 12.0
	if s.enemy_intel_visible():
		_draw_fleet_column(font, col_friendly_x, row_y, s.friendly_fleet, C_TEXT)
		_draw_fleet_column(font, col_enemy_x,    row_y, s.enemy_fleet,    C_TEXT)
	else:
		_draw_fleet_column(font, col_friendly_x, row_y, s.friendly_fleet, C_TEXT)
		_draw_recon_required(col_enemy_x, row_y, col_w - 12.0, font)

	return y + panel_h + 6.0


func _draw_fleet_column(font: Font, x: float, y_top: float,
		fleet: Dictionary, value_col: Color) -> void:
	var row_h := 14.0
	for i in FLEET_CLASSES.size():
		var key: String = FLEET_CLASSES[i][0]
		var glyph: String = FLEET_CLASSES[i][1]
		var count: int = int(fleet.get(key, 0))
		var ry: float = y_top + float(i) * row_h
		# Glyph badge: 12-px square with class letter
		var badge := Rect2(x, ry - 10.0, 14.0, 12.0)
		var glyph_col: Color = C_DIM if count == 0 else value_col
		draw_rect(badge, Color(glyph_col.r, glyph_col.g, glyph_col.b, 0.10))
		draw_rect(badge, glyph_col, false, 0.9)
		draw_string(font, Vector2(x + 4.0, ry),
			glyph, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, glyph_col)
		# Count + dotted leader
		var label: String = "—" if count == 0 else str(count)
		var lbl_col: Color = C_DIM if count == 0 else value_col
		draw_string(font, Vector2(x + 22.0, ry),
			label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, lbl_col)


func _draw_recon_required(x: float, y_top: float, w: float, font: Font) -> void:
	var box := Rect2(x, y_top - 8.0, w, 5.0 * 14.0 - 4.0)
	# Dashed border to signal "no intel" without being noisy
	_dashed_rect(box, C_WARN, 3.0, 3.0)
	var msg := "REQUIRES RECON"
	var sz := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	draw_string(font, Vector2(box.position.x + (box.size.x - sz.x) * 0.5,
		box.position.y + box.size.y * 0.5 + 3.0),
		msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_WARN)


func _dashed_rect(r: Rect2, col: Color, dash: float, gap: float) -> void:
	var pts := [
		[r.position, r.position + Vector2(r.size.x, 0)],
		[r.position + Vector2(r.size.x, 0), r.position + r.size],
		[r.position + r.size, r.position + Vector2(0, r.size.y)],
		[r.position + Vector2(0, r.size.y), r.position],
	]
	for p in pts:
		_dashed_line(p[0], p[1], col, 1.0, dash, gap)


func _dashed_line(a: Vector2, b: Vector2, col: Color,
		width: float, dash: float, gap: float) -> void:
	var total := a.distance_to(b)
	if total < 1.0:
		return
	var dir := (b - a) / total
	var t := 0.0
	var on := true
	while t < total:
		var seg: float = dash if on else gap
		if on:
			draw_line(a + dir * t, a + dir * minf(t + seg, total), col, width)
		t += seg
		on = !on


func _control_color(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return C_ACCENT
		SectorData.SectorControl.CONTESTED: return C_WARN
		SectorData.SectorControl.ENEMY:     return C_DANGER
	return C_TEXT


func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var was_m := _btn_hovered
		var was_s := _btn_save_hover
		var was_e := _btn_menu_hover
		var was_h := _hover_card_idx
		_btn_hovered    = _btn_rect.has_point(event.position)
		_btn_save_hover = _btn_save_rect.has_point(event.position)
		_btn_menu_hover = _btn_menu_rect.has_point(event.position)
		_hover_card_idx = -1
		for i in _card_rects.size():
			if _card_rects[i].has_point(event.position):
				_hover_card_idx = i
				break
		if was_m != _btn_hovered or was_s != _btn_save_hover \
				or was_e != _btn_menu_hover or was_h != _hover_card_idx:
			queue_redraw()

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		# Card click: select that mission option
		for i in _card_rects.size():
			if _card_rects[i].has_point(event.position):
				if i != _selected_idx:
					_selected_idx = i
					var sel := _current_mission()
					if sel and _map:
						_map.set_selected(sel.target_sector_idx)
					SoundManager.ui_click()
					queue_redraw()
				return
		if _btn_rect.has_point(event.position) and _current_mission() != null:
			_accept_mission()
			return
		if _btn_save_rect.has_point(event.position):
			_on_save_game()
			return
		if _btn_menu_rect.has_point(event.position):
			_on_exit_to_menu()
			return


func _on_sector_selected(idx: int) -> void:
	queue_redraw()


func _on_save_game() -> void:
	SaveManager.save_game()
	_save_flash_until = Time.get_ticks_msec() + SAVE_FLASH_MS
	SoundManager.ui_click()
	queue_redraw()


func _on_exit_to_menu() -> void:
	SoundManager.ui_click()
	get_node("/root/Main").go_to(GameManager.State.MENU)


func _accept_mission() -> void:
	var m := _current_mission()
	if m == null:
		return
	var s: SectorData = WarStateManager.sectors[m.target_sector_idx]
	print("[BaseScreen] Mission accepted: %s in %s" % [
		m.type_label(), s.sector_name
	])
	SoundManager.ui_click()
	GameManager.current_mission = m
	get_node("/root/Main").go_to(GameManager.State.BRIEFING)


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


# Resbar: short label left, fixed-width track + fill, percentage right
func _resbar(font: Font, x: float, y: float, w: float,
		label: String, pct: float) -> float:
	draw_string(font, Vector2(x + 12, y + 12),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
	var bw := 160.0
	var bh := 7.0
	var bx: float = x + w - 56.0 - bw
	var by: float = y + 5.0
	draw_rect(Rect2(bx, by, bw, bh), Color(0.06, 0.10, 0.08))
	draw_rect(Rect2(bx, by, bw * pct, bh), _pct_col(pct))
	draw_rect(Rect2(bx, by, bw, bh), C_BORDER, false, 0.8)
	# Tick marks at 25/50/75
	for tx_pct in [0.25, 0.5, 0.75]:
		var tx: float = bx + bw * float(tx_pct)
		draw_line(Vector2(tx, by), Vector2(tx, by + 2.0),
			Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.6), 0.7)
	# Percentage right
	var pct_str := "%d%%" % int(pct * 100)
	var p_size := font.get_string_size(pct_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	draw_string(font, Vector2(x + w - 12 - p_size.x, y + 12),
		pct_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, _pct_col(pct))
	return y + 16.0


func _diff_col(diff: int) -> Color:
	if diff >= 5: return C_DANGER
	if diff >= 4: return Color(0.95, 0.52, 0.12)
	if diff >= 3: return C_WARN
	return C_ACCENT


func _pct_col(pct: float) -> Color:
	if pct > 0.6:  return C_ACCENT
	if pct > 0.3:  return C_WARN
	return C_DANGER


func _threat_col(threat: String) -> Color:
	match threat:
		"CRITICAL": return C_DANGER
		"HIGH":     return Color(0.95, 0.52, 0.12)
		"MEDIUM":   return C_WARN
		"LOW":      return C_TEXT
	return C_DIM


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
