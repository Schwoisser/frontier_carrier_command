class_name StrategicOverlay
extends Control

# Strategic-map overlay (Part 3 of the persistent-tactical-hub refactor).
#
# Hosted on the TacticalView overlay CanvasLayer (layer 50) by open_overlay().
# Replaces the legacy BaseScreen as the surface where the player surveys the war
# and DESIGNATES a mission target. It does NOT swap scenes — designating sets
# GameManager.designated_* and closes the overlay; the player then physically
# flies sector-by-sector to the target via Part 2 travel jump points.
#
# Layout mirrors BaseScreen: a WarMapDisplay child on the left, a right-hand
# column with the 3 mission candidates (MissionGenerator.generate_mission_set)
# and a sector-intel panel. Most draw/format helpers are ported from BaseScreen.
#
# Input is captured locally — the TacticalView _input gate already blocks the
# world while an overlay is active, and the overlay manager consumes input
# before the WarMapDisplay child's _unhandled_input, so map hit-testing routes
# through WarMapDisplay.select_at_local() from this Control's own handler.

signal designated(mission: MissionData)   # DESIGNATE pressed with a valid pick
signal dismissed()                          # CLOSE / Esc — host just closes
signal quit_to_menu()                       # SAVE & MENU — persist, then exit to MainMenu

const MissionBadge = preload("res://scripts/ui/MissionBadge.gd")
const UIChrome     = preload("res://scripts/ui/UIChrome.gd")

# ---------------------------------------------------------------------------
# Layout constants (mirrors BaseScreen)
# ---------------------------------------------------------------------------
const MAP_OFFSET_X := 8.0
const MAP_OFFSET_Y := 8.0
const PANEL_X      := 896.0    # left edge of side panel
const PANEL_W      := 376.0    # side panel width
const SCREEN_H     := 720.0

# Palette (terminal green-on-dark radar look — matches BaseScreen / C_* set)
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

var _btn_designate := Rect2(0, 0, 0, 0)
var _btn_designate_hover := false
var _btn_close := Rect2(0, 0, 0, 0)
var _btn_close_hover := false
var _btn_quit := Rect2(0, 0, 0, 0)
var _btn_quit_hover := false

var _card_rects: Array[Rect2] = []
var _hover_card_idx: int = -1
var _pulse := 0.0


func _current_mission() -> MissionData:
	if _selected_idx < 0 or _selected_idx >= _mission_options.size():
		return null
	return _mission_options[_selected_idx]


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	_map = WarMapDisplay.new()
	_map.position = Vector2(MAP_OFFSET_X, MAP_OFFSET_Y)
	# The host's _input handler routes map clicks; the child's own
	# _unhandled_input never fires (the overlay manager consumes input first),
	# so select_at_local() is the only path that selects a sector.
	_map.sector_selected.connect(_on_sector_selected)
	add_child(_map)

	_map.set_current(GameManager.current_sector_idx)
	_regenerate_candidates()
	set_process_input(true)


# Build the 3 candidate set and seed the selection / map route. Called by the
# host on open so the candidates reflect the live war state each time.
func _regenerate_candidates() -> void:
	_mission_options = MissionGenerator.generate_mission_set(3)
	_selected_idx = 0
	var sel := _current_mission()
	if sel and _map:
		_map.set_selected(sel.target_sector_idx)
	queue_redraw()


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
	UIChrome.draw_panel_chrome(self, px, y, pw, stat_h)
	UIChrome.draw_kv_band(self, px, y, pw, "CARRIER STATUS", C_ACCENT)
	var sy := y + 22.0
	var class_labels := ["ESCORT CARRIER", "FLEET CARRIER", "SUPERCARRIER"]
	UIChrome.draw_stat_line(self, font, px, sy, pw, "CLASS",
		class_labels[GameManager.carrier_class], C_ACCENT); sy += 16
	UIChrome.draw_stat_line(self, font, px, sy, pw, "HULL",
		"%.0f%%" % (GameManager.carrier_hull_pct * 100),
		_pct_col(GameManager.carrier_hull_pct)); sy += 16
	UIChrome.draw_stat_line(self, font, px, sy, pw, "SCORE",
		"%d PTS" % GameManager.score, C_TEXT); sy += 16
	var tier := WarStateManager.supply_tier
	var tier_cols := [C_DANGER, C_DANGER, C_WARN, C_ACCENT, C_ACCENT]
	UIChrome.draw_stat_line(self, font, px, sy, pw, "SUPPLY",
		"TIER %d" % tier, tier_cols[tier - 1])
	y += stat_h + 6

	# ── LOCATION panel ──────────────────────────────────────────────────
	# Distinct from BaseScreen: surfaces the carrier's current sector + the
	# hop-count to the highlighted target so the player understands travel cost.
	var loc_h := 40.0
	UIChrome.draw_panel_chrome(self, px, y, pw, loc_h)
	UIChrome.draw_kv_band(self, px, y, pw, "LOCATION", C_ACCENT)
	var cur_name := _sector_name(GameManager.current_sector_idx)
	UIChrome.draw_stat_line(self, font, px, y + 22.0, pw, "SECTOR", cur_name, C_ACCENT)
	y += loc_h + 6

	# ── MISSION OPTIONS ───────────────────────────────────────────────────
	if not _mission_options.is_empty():
		y = _draw_mission_options(y, font)

	# ── SECTOR INTEL ─────────────────────────────────────────────────────
	y = _draw_sector_intel(y, font)

	# ── SAVE & QUIT TO MENU button (above the DESIGNATE/CLOSE strip) ─────
	# Persists the campaign and exits to MainMenu. Warn-tinted so it reads as
	# a session exit, not an in-overlay dismiss like CLOSE.
	_btn_quit = Rect2(PANEL_X, SCREEN_H - 62, PANEL_W - 4, 24)
	var q_bg: Color  = Color(0.14, 0.12, 0.03, 0.9) if _btn_quit_hover else Color(0.07, 0.07, 0.04, 0.85)
	var q_bdr: Color = C_WARN if _btn_quit_hover else Color(C_WARN.r, C_WARN.g, C_WARN.b, 0.45)
	var q_text: Color = C_WARN if _btn_quit_hover else Color(C_WARN.r, C_WARN.g, C_WARN.b, 0.8)
	draw_rect(_btn_quit, q_bg)
	draw_rect(_btn_quit, q_bdr, false, 1.0)
	draw_rect(Rect2(_btn_quit.position.x, _btn_quit.position.y, 2.0, _btn_quit.size.y), q_bdr)
	var q_lbl := "[ SAVE & QUIT TO MENU ]"
	var q_size := font.get_string_size(q_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, Vector2(
			_btn_quit.position.x + (_btn_quit.size.x - q_size.x) * 0.5,
			_btn_quit.position.y + 16.0),
		q_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, q_text)

	# ── DESIGNATE / CLOSE buttons (fixed bottom of panel) ────────────────
	var strip_w := PANEL_W - 4
	var half := (strip_w - 4.0) * 0.5
	_btn_designate = Rect2(PANEL_X, SCREEN_H - 32, half, 26)
	_btn_close     = Rect2(PANEL_X + half + 4.0, SCREEN_H - 32, half, 26)

	# DESIGNATE — accent green (disabled-look when no candidate selected)
	var have_pick := _current_mission() != null
	var dg_bg: Color
	var dg_bdr: Color
	var dg_text: Color
	if not have_pick:
		dg_bg = Color(0.04, 0.07, 0.06, 0.85)
		dg_bdr = C_BORDER
		dg_text = C_DIM
	elif _btn_designate_hover:
		dg_bg = C_BTN_HOVER
		dg_bdr = C_BTN_BORDER
		dg_text = C_BTN_TEXT
	else:
		dg_bg = C_BTN_IDLE
		dg_bdr = Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, 0.6)
		dg_text = C_ACCENT
	draw_rect(_btn_designate, dg_bg)
	draw_rect(_btn_designate, dg_bdr, false, 1.0)
	draw_rect(Rect2(_btn_designate.position.x, _btn_designate.position.y,
		2.0, _btn_designate.size.y), dg_bdr)
	var dg_lbl := "[ DESIGNATE ► ]"
	var dg_size := font.get_string_size(dg_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, Vector2(
			_btn_designate.position.x + (_btn_designate.size.x - dg_size.x) * 0.5,
			SCREEN_H - 14),
		dg_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, dg_text)

	# CLOSE — neutral
	var cl_bg: Color  = Color(0.06, 0.10, 0.08, 0.85) if _btn_close_hover else Color(0.04, 0.07, 0.06, 0.85)
	var cl_bdr: Color = C_DIM if _btn_close_hover else C_BORDER
	var cl_text: Color = C_TEXT if _btn_close_hover else C_DIM
	draw_rect(_btn_close, cl_bg)
	draw_rect(_btn_close, cl_bdr, false, 1.0)
	draw_rect(Rect2(_btn_close.position.x, _btn_close.position.y,
		2.0, _btn_close.size.y), C_DIM)
	var cl_lbl := "[ CLOSE ]"
	var cl_size := font.get_string_size(cl_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, Vector2(
			_btn_close.position.x + (_btn_close.size.x - cl_size.x) * 0.5,
			SCREEN_H - 14),
		cl_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, cl_text)


func _draw_mission_options(y: float, font: Font) -> float:
	var px := PANEL_X - 4
	var pw := PANEL_W + 4

	UIChrome.draw_kv_band(self, px, y, pw, "MISSION OPTIONS", C_ACCENT)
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

		var card_bg: Color
		if is_sel:
			card_bg = Color(0.06, 0.14, 0.09)
		elif is_hov:
			card_bg = Color(0.05, 0.10, 0.07)
		else:
			card_bg = Color(0.03, 0.06, 0.05)
		draw_rect(rect, card_bg)

		var bdr_col: Color
		if is_sel:
			var pa: float = 0.55 + abs(sin(_pulse)) * 0.35
			bdr_col = Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, pa)
		elif is_hov:
			bdr_col = C_HEADER
		else:
			bdr_col = C_BORDER
		draw_rect(rect, bdr_col, false, 1.2 if is_sel else 1.0)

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

		# Row 2: sector name (left) + difficulty + hop count (right)
		var sec_col := Color(C_TEXT.r, C_TEXT.g, C_TEXT.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 12, rect.position.y + 34),
			s.sector_name, HORIZONTAL_ALIGNMENT_LEFT, pw - 130, 10, sec_col)
		var hops := _hops_to(m.target_sector_idx)
		var meta := "DIFF %d/5" % m.difficulty
		if hops >= 0:
			meta = "%d HOP%s · %s" % [hops, ("" if hops == 1 else "S"), meta]
		var dc := _diff_col(m.difficulty)
		dc.a = text_alpha
		var d_size := font.get_string_size(meta, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
		draw_string(font, Vector2(rect.position.x + rect.size.x - 12 - d_size.x,
			rect.position.y + 34), meta,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, dc)

		# Row 3: one-line objective (truncated)
		var obj_col := Color(C_DIM.r, C_DIM.g, C_DIM.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 12, rect.position.y + 49),
			m.primary_objective, HORIZONTAL_ALIGNMENT_LEFT, pw - 24, 9, obj_col)

		y += card_h + gap

	y += 4.0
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

	UIChrome.draw_panel_chrome(self, px, y, pw, panel_h)
	UIChrome.draw_kv_band(self, px, y, pw, "SECTOR INTEL", C_ACCENT)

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
		var badge := Rect2(x, ry - 10.0, 14.0, 12.0)
		var glyph_col: Color = C_DIM if count == 0 else value_col
		draw_rect(badge, Color(glyph_col.r, glyph_col.g, glyph_col.b, 0.10))
		draw_rect(badge, glyph_col, false, 0.9)
		draw_string(font, Vector2(x + 4.0, ry),
			glyph, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, glyph_col)
		var label: String = "—" if count == 0 else str(count)
		var lbl_col: Color = C_DIM if count == 0 else value_col
		draw_string(font, Vector2(x + 22.0, ry),
			label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, lbl_col)


func _draw_recon_required(x: float, y_top: float, w: float, font: Font) -> void:
	var box := Rect2(x, y_top - 8.0, w, 5.0 * 14.0 - 4.0)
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


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var was_d := _btn_designate_hover
		var was_c := _btn_close_hover
		var was_q := _btn_quit_hover
		var was_h := _hover_card_idx
		_btn_designate_hover = _btn_designate.has_point(event.position)
		_btn_close_hover     = _btn_close.has_point(event.position)
		_btn_quit_hover      = _btn_quit.has_point(event.position)
		_hover_card_idx = -1
		for i in _card_rects.size():
			if _card_rects[i].has_point(event.position):
				_hover_card_idx = i
				break
		if was_d != _btn_designate_hover or was_c != _btn_close_hover \
				or was_q != _btn_quit_hover or was_h != _hover_card_idx:
			queue_redraw()
		return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		# Buttons first.
		if _btn_designate.has_point(event.position):
			_on_designate()
			get_viewport().set_input_as_handled()
			return
		if _btn_close.has_point(event.position):
			SoundManager.ui_click()
			emit_signal("dismissed")
			get_viewport().set_input_as_handled()
			return
		if _btn_quit.has_point(event.position):
			SoundManager.ui_click()
			emit_signal("quit_to_menu")
			get_viewport().set_input_as_handled()
			return
		# Candidate cards.
		for i in _card_rects.size():
			if _card_rects[i].has_point(event.position):
				_select_card(i)
				get_viewport().set_input_as_handled()
				return
		# Map hit-test — route through the child's local space. Clicking a hex
		# that backs a candidate also selects that card.
		if _map != null:
			var local: Vector2 = _map.to_local(event.global_position)
			var idx := _map.select_at_local(local)
			if idx != -1:
				_sync_card_to_sector(idx)
				get_viewport().set_input_as_handled()
				return

	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		# The host also closes on Esc, but emit so a direct host that didn't
		# wire the global gate still tears down cleanly.
		emit_signal("dismissed")


func _select_card(i: int) -> void:
	if i == _selected_idx:
		return
	_selected_idx = i
	var sel := _current_mission()
	if sel and _map:
		_map.set_selected(sel.target_sector_idx)
	SoundManager.ui_click()
	queue_redraw()


# When a map hex is clicked, select the matching candidate card if one targets
# that sector so the cards and map stay in sync.
func _sync_card_to_sector(sector_idx: int) -> void:
	for i in _mission_options.size():
		if _mission_options[i].target_sector_idx == sector_idx:
			_select_card(i)
			return
	# No candidate at that sector — just leave the selection ring on the map.
	queue_redraw()


func _on_sector_selected(_idx: int) -> void:
	queue_redraw()


func _on_designate() -> void:
	var m := _current_mission()
	if m == null:
		return
	SoundManager.ui_click()
	emit_signal("designated", m)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# BFS hop count from the carrier's current sector to a target. Returns -1 when
# unreachable / unknown. Mirrors WarMapDisplay's route BFS for the card readout.
func _hops_to(target_idx: int) -> int:
	var sectors: Array = WarStateManager.sectors
	var root := GameManager.current_sector_idx
	if root < 0 or root >= sectors.size() or target_idx < 0 or target_idx >= sectors.size():
		return -1
	if root == target_idx:
		return 0
	var dist: Dictionary = {root: 0}
	var queue: Array[int] = [root]
	while queue.size() > 0:
		var cur: int = queue.pop_front()
		for nb in sectors[cur].adjacent_indices:
			if not dist.has(nb):
				dist[nb] = int(dist[cur]) + 1
				if nb == target_idx:
					return int(dist[nb])
				queue.append(nb)
	return -1


func _sector_name(idx: int) -> String:
	var sectors: Array = WarStateManager.sectors
	if idx < 0 or idx >= sectors.size():
		return "—"
	return sectors[idx].sector_name


func _control_color(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return C_ACCENT
		SectorData.SectorControl.CONTESTED: return C_WARN
		SectorData.SectorControl.ENEMY:     return C_DANGER
	return C_TEXT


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
