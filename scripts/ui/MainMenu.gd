extends Node2D

# ---------------------------------------------------------------------------
# Layout constants — mirrors `Frontier Carrier Command UI.html`
# ---------------------------------------------------------------------------
const SCREEN_W := 1280.0
const SCREEN_H := 720.0
const CENTER   := Vector2(640.0, 360.0)

# Palette — same vocabulary as BaseScreen.gd
const C_BG          := Color(0.04, 0.06, 0.10)
const C_BG_DEEP     := Color(0.02, 0.03, 0.06)
const C_GRID        := Color(0.08, 0.15, 0.12)
const C_GRID_FAINT  := Color(0.05, 0.10, 0.08)
const C_HEADER      := Color(0.24, 0.40, 0.32)
const C_DIM         := Color(0.35, 0.52, 0.43)
const C_TEXT        := Color(0.65, 0.88, 0.75)
const C_ACCENT      := Color(0.22, 0.92, 0.48)
const C_ACCENT_HOT  := Color(0.28, 1.00, 0.55)
const C_DANGER      := Color(0.92, 0.22, 0.22)
const C_DANGER_BDR  := Color(0.60, 0.20, 0.20)
const C_DANGER_TEXT := Color(1.00, 0.46, 0.46)

# Elevation-fill tiers + intel cyan (shared design-system additions).
const C_PANEL    := Color(0.039, 0.086, 0.125)
const C_PANEL_HI := Color(0.071, 0.133, 0.184)
const C_INTEL    := Color(0.310, 0.769, 0.878)

# Button geometry — seven stacked (3 size variants + LOAD + SKIRMISH + MULTIPLAYER + EXIT)
const BTN_W      := 480.0
const BTN_H      := 50.0
const BTN_GAP    := 10.0
const BTN_TOP_Y  := 286.0    # raised to fit seven rows above the footer
const BTN_X      := (SCREEN_W - BTN_W) * 0.5
const BTN_PAD_L  := 32.0       # chevron + label start (one baseline: ▸ label)
const BTN_STRIPE := 3.0

const CONFIRM_MS    := 4000     # overwrite confirm window
const LOAD_FLASH_MS := 1800     # "LOAD FAILED" flash duration

# Campaign size tiers — middle of each planned range (Small 15–20, Medium 30–40, Large 50–60).
const SIZE_SMALL  := 18
const SIZE_MEDIUM := 35
const SIZE_LARGE  := 55

enum BtnId { NEW_SMALL, NEW_MEDIUM, NEW_LARGE, LOAD_GAME, SKIRMISH, MULTIPLAYER, EXIT }

const BTN_COUNT := 7

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _btn_rects: Array[Rect2] = [Rect2(), Rect2(), Rect2(), Rect2(), Rect2(), Rect2(), Rect2()]
var _hover_idx: int = -1
var _confirm_until: int = -1      # msec; armed-for which BtnId (-1 = not armed)
var _confirm_btn: int = -1        # which NEW_* button armed the confirm
var _load_failed_until: int = 0   # msec
var _sweep_angle: float = 0.0


func _ready() -> void:
	set_process_input(true)


func _process(delta: float) -> void:
	_sweep_angle = fmod(_sweep_angle + delta * (TAU / 9.0), TAU)
	queue_redraw()


# ---------------------------------------------------------------------------
# Draw
# ---------------------------------------------------------------------------
func _draw() -> void:
	var font := ThemeDB.fallback_font

	# Background — flat then faint center vignette
	draw_rect(Rect2(0, 0, SCREEN_W, SCREEN_H), C_BG_DEEP)
	for r: float in [520.0, 380.0, 260.0]:
		var a: float = 0.06 + (520.0 - r) / 520.0 * 0.05
		draw_circle(CENTER, r, Color(0.05, 0.09, 0.15, a))

	_draw_grid()
	_draw_radar_rings()
	_draw_radar_sweep()
	_draw_corner_brackets()
	_draw_title(font)
	_draw_buttons(font)
	_draw_footer(font)
	_draw_load_failed(font)


func _draw_grid() -> void:
	# Coarse grid — every 80px
	var gx := 80.0
	while gx < SCREEN_W:
		draw_line(Vector2(gx, 0), Vector2(gx, SCREEN_H), C_GRID_FAINT, 1.0)
		gx += 80.0
	var gy := 80.0
	while gy < SCREEN_H:
		draw_line(Vector2(0, gy), Vector2(SCREEN_W, gy), C_GRID_FAINT, 1.0)
		gy += 80.0
	# Center cross — slightly brighter
	draw_line(Vector2(CENTER.x, 0), Vector2(CENTER.x, SCREEN_H),
		Color(C_GRID.r, C_GRID.g, C_GRID.b, 0.6), 1.0)
	draw_line(Vector2(0, CENTER.y), Vector2(SCREEN_W, CENTER.y),
		Color(C_GRID.r, C_GRID.g, C_GRID.b, 0.6), 1.0)


func _draw_radar_rings() -> void:
	var col := Color(C_GRID.r, C_GRID.g, C_GRID.b, 0.55)
	draw_arc(CENTER, 120.0, 0.0, TAU, 96, col, 1.0)
	draw_arc(CENTER, 220.0, 0.0, TAU, 96, col, 1.0)
	# Dashed ring at 320 — emulate via short arc segments
	_draw_dashed_ring(320.0, 3.0, 5.0, col)
	# Faint outer dashed ring
	_draw_dashed_ring(420.0, 2.0, 8.0, Color(col.r, col.g, col.b, 0.4))


func _draw_dashed_ring(radius: float, dash_arc_deg: float, gap_arc_deg: float, col: Color) -> void:
	var step := deg_to_rad(dash_arc_deg + gap_arc_deg)
	var on   := deg_to_rad(dash_arc_deg)
	var a := 0.0
	while a < TAU:
		draw_arc(CENTER, radius, a, a + on, 6, col, 1.0)
		a += step


func _draw_radar_sweep() -> void:
	# Wedge from center spanning ~80° trailing the arm.
	var arm_len := 420.0
	var arm := Vector2.RIGHT.rotated(_sweep_angle) * arm_len
	# Filled wedge (cheap fan of segments) for the gradient feel.
	var slices := 28
	var span_deg := 80.0
	var span := deg_to_rad(span_deg)
	var step := span / slices
	for i in slices:
		var t0 := _sweep_angle - step * (i + 1)
		var t1 := _sweep_angle - step * i
		var alpha: float = 0.32 * (1.0 - float(i) / slices)
		var pts := PackedVector2Array([
			CENTER,
			CENTER + Vector2.RIGHT.rotated(t0) * arm_len,
			CENTER + Vector2.RIGHT.rotated(t1) * arm_len,
		])
		draw_colored_polygon(pts, Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, alpha))
	# Bright leading edge
	draw_line(CENTER, CENTER + arm, Color(C_ACCENT_HOT.r, C_ACCENT_HOT.g, C_ACCENT_HOT.b, 0.85), 1.0)
	# A few static distant blips for life
	var blips := [Vector2(940, 180), Vector2(240, 500), Vector2(380, 170), Vector2(1080, 540)]
	for p: Vector2 in blips:
		draw_circle(p, 1.6, C_HEADER)


func _draw_corner_brackets() -> void:
	var len := 36.0
	var pad := 18.0
	var col := Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.85)
	var w := 1.5
	# top-left
	draw_line(Vector2(pad, pad), Vector2(pad + len, pad), col, w)
	draw_line(Vector2(pad, pad), Vector2(pad, pad + len), col, w)
	# top-right
	draw_line(Vector2(SCREEN_W - pad, pad), Vector2(SCREEN_W - pad - len, pad), col, w)
	draw_line(Vector2(SCREEN_W - pad, pad), Vector2(SCREEN_W - pad, pad + len), col, w)
	# bottom-left
	draw_line(Vector2(pad, SCREEN_H - pad), Vector2(pad + len, SCREEN_H - pad), col, w)
	draw_line(Vector2(pad, SCREEN_H - pad), Vector2(pad, SCREEN_H - pad - len), col, w)
	# bottom-right
	draw_line(Vector2(SCREEN_W - pad, SCREEN_H - pad), Vector2(SCREEN_W - pad - len, SCREEN_H - pad), col, w)
	draw_line(Vector2(SCREEN_W - pad, SCREEN_H - pad), Vector2(SCREEN_W - pad, SCREEN_H - pad - len), col, w)


func _draw_title(font: Font) -> void:
	# Eyebrow (meta · 11) — centred above the title block.
	var eyebrow := "// FLEET COMMAND TERMINAL  ·  OPS-07"
	var ey_size := font.get_string_size(eyebrow, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, Vector2((SCREEN_W - ey_size.x) * 0.5, 96.0),
		eyebrow, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_HEADER)

	# Title (56) — two stacked lines: accent "FRONTIER" over text "CARRIER COMMAND".
	var title_size := 56
	var ttl_top := "FRONTIER"
	var ttl_top_size := font.get_string_size(ttl_top, HORIZONTAL_ALIGNMENT_LEFT, -1, title_size)
	draw_string(font, Vector2((SCREEN_W - ttl_top_size.x) * 0.5, 168.0),
		ttl_top, HORIZONTAL_ALIGNMENT_LEFT, -1, title_size, C_ACCENT_HOT)
	var t2 := "CARRIER COMMAND"
	var t2_size := font.get_string_size(t2, HORIZONTAL_ALIGNMENT_LEFT, -1, title_size)
	draw_string(font, Vector2((SCREEN_W - t2_size.x) * 0.5, 220.0),
		t2, HORIZONTAL_ALIGNMENT_LEFT, -1, title_size, C_TEXT)

	# Subtitle (12) — centred beneath the title.
	var sub := "PERSISTENT-HUB CAMPAIGN  ·  DYNAMIC WAR"
	var sub_size := font.get_string_size(sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
	draw_string(font, Vector2((SCREEN_W - sub_size.x) * 0.5, 250.0),
		sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_DIM)

	# Underline — gradient rule beneath subtitle (layered line segments).
	var ul_w := 540.0
	var ul_x := (SCREEN_W - ul_w) * 0.5
	var ul_y := 264.0
	var seg := 36
	for i in seg:
		var t0: float = float(i) / seg
		var t1: float = float(i + 1) / seg
		var ramp := func(t: float) -> float:
			if t < 0.2:    return t / 0.2
			if t > 0.8:    return (1.0 - t) / 0.2
			return 1.0
		var a: float = 0.55 * ramp.call((t0 + t1) * 0.5)
		draw_line(
			Vector2(ul_x + ul_w * t0, ul_y),
			Vector2(ul_x + ul_w * t1, ul_y),
			Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, a), 1.0)


func _draw_buttons(font: Font) -> void:
	var has_save := SaveManager.has_save()
	for i in BTN_COUNT:
		var rect := Rect2(BTN_X, BTN_TOP_Y + i * (BTN_H + BTN_GAP), BTN_W, BTN_H)
		_btn_rects[i] = rect
		_draw_button(font, i, rect, has_save)


func _draw_button(font: Font, idx: int, rect: Rect2, has_save: bool) -> void:
	var disabled := (idx == BtnId.LOAD_GAME and not has_save)
	var hover := (_hover_idx == idx) and not disabled
	# QUIT carries the danger tint at rest; a NEW_* overwrite-confirm also goes danger.
	var danger := (idx == BtnId.EXIT) \
		or (_is_new_game_btn(idx) and _confirm_armed() and _confirm_btn == idx)

	var bg: Color
	var bdr: Color
	var stripe: Color           # left accent stripe (drawn only when stripe_on)
	var stripe_on := false
	var text_col: Color
	var label: String

	match idx:
		BtnId.NEW_SMALL:  label = "NEW GAME   —   SMALL   (%d SECTORS)" % SIZE_SMALL
		BtnId.NEW_MEDIUM: label = "NEW GAME   —   MEDIUM  (%d SECTORS)" % SIZE_MEDIUM
		BtnId.NEW_LARGE:  label = "NEW GAME   —   LARGE   (%d SECTORS)" % SIZE_LARGE
		BtnId.LOAD_GAME:  label = "LOAD GAME"
		BtnId.SKIRMISH:   label = "CAMPAIGN / SKIRMISH   —   N vs N + BOTS"
		BtnId.MULTIPLAYER: label = "MULTIPLAYER"
		BtnId.EXIT:       label = "QUIT"

	if disabled:
		# Disabled — panel fill, dim border, carries its reason inline.
		bg = Color(C_BG.r, C_BG.g, C_BG.b, 0.7)
		bdr = C_GRID
		text_col = C_DIM
		label = "%s   —   NO SAVE" % label
	elif _is_new_game_btn(idx) and _confirm_armed() and _confirm_btn == idx:
		# Overwrite confirm — danger fill + red border + red stripe.
		bg = Color(0.141, 0.031, 0.031)
		bdr = C_DANGER
		stripe = C_DANGER
		stripe_on = true
		text_col = C_DANGER_TEXT
		label = "OVERWRITE?  CLICK AGAIN"
	elif danger:
		# QUIT at rest — dark-red fill + red border, brighter on hover.
		bg = Color(0.102, 0.031, 0.031) if not hover else Color(0.157, 0.039, 0.039)
		bdr = C_DANGER_BDR if not hover else C_DANGER
		text_col = C_DIM if not hover else C_DANGER_TEXT
		if hover:
			stripe = C_DANGER
			stripe_on = true
	elif hover:
		# Hover — faint green fill + 1px accent border + 3px accent left stripe.
		bg = Color(0.051, 0.141, 0.090)
		bdr = C_ACCENT
		stripe = C_ACCENT
		stripe_on = true
		text_col = C_ACCENT_HOT
	else:
		# Idle — panel fill + 1px dim border, no stripe.
		bg = C_PANEL
		bdr = C_HEADER
		text_col = C_TEXT

	draw_rect(rect, bg)
	draw_rect(rect, bdr, false, 1.0)
	if stripe_on:
		draw_rect(Rect2(rect.position.x, rect.position.y, BTN_STRIPE, rect.size.y), stripe)

	# One shared baseline: ▸ chevron + label (left) and index "0N" (right).
	var label_size := 16
	var baseline := rect.position.y + rect.size.y * 0.5 + label_size * 0.36
	var chev_col := text_col if not disabled else C_DIM
	var chev := "▸"
	var chev_w := font.get_string_size(chev, HORIZONTAL_ALIGNMENT_LEFT, -1, label_size).x
	draw_string(font,
		Vector2(rect.position.x + BTN_PAD_L, baseline),
		chev, HORIZONTAL_ALIGNMENT_LEFT, -1, label_size, chev_col)
	draw_string(font,
		Vector2(rect.position.x + BTN_PAD_L + chev_w + 12.0, baseline),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, label_size, text_col)

	# Right-aligned index marker on the same baseline.
	var idx_lbl := "0%d" % (idx + 1)
	var idx_size := font.get_string_size(idx_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	var idx_col := C_DANGER_BDR if (danger and not disabled) else C_HEADER
	draw_string(font,
		Vector2(rect.position.x + rect.size.x - idx_size.x - 18.0, baseline),
		idx_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, idx_col)


func _draw_footer(font: Font) -> void:
	var fy := SCREEN_H - 26.0
	# Build-tag (left) and save-status (right) with fixed 60px safe margins so a
	# long save name never crowds the build-tag.
	var build := "BUILD 0.42.0  ·  GODOT 4.6  ·  PERSISTENT-HUB"
	draw_string(font, Vector2(60.0, fy), build,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_HEADER)

	var status: String
	var status_col := C_DIM
	if SaveManager.has_save():
		var mtime := FileAccess.get_modified_time(SaveManager.SAVE_PATH)
		var dt := Time.get_datetime_dict_from_unix_time(mtime)
		status = "LAST SAVE  %04d·%02d·%02d  ·  %02d:%02d" % [
			dt.year, dt.month, dt.day, dt.hour, dt.minute
		]
		status_col = C_ACCENT
	else:
		status = "NO ACTIVE CAMPAIGN"
		status_col = C_DIM

	var status_size := font.get_string_size(status, HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
	draw_string(font, Vector2(SCREEN_W - 60.0 - status_size.x, fy),
		status, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, status_col)


func _draw_load_failed(font: Font) -> void:
	if Time.get_ticks_msec() >= _load_failed_until:
		return
	var msg := "LOAD FAILED — SAVE FILE UNREADABLE"
	var size := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
	var x: float = (SCREEN_W - size.x) * 0.5
	var y := BTN_TOP_Y + BTN_COUNT * (BTN_H + BTN_GAP) + 8.0
	draw_string(font, Vector2(x, y), msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_DANGER_TEXT)


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------
func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var prev := _hover_idx
		_hover_idx = -1
		for i in BTN_COUNT:
			if _btn_rects[i].has_point(event.position):
				_hover_idx = i
				break
		if _hover_idx != prev:
			queue_redraw()
		return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		for i in BTN_COUNT:
			if _btn_rects[i].has_point(event.position):
				_activate(i)
				return

	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_ESCAPE:
				if _confirm_armed():
					_confirm_until = -1
					_confirm_btn = -1
					queue_redraw()
			KEY_ENTER, KEY_KP_ENTER:
				_activate(BtnId.LOAD_GAME if SaveManager.has_save() else BtnId.NEW_MEDIUM)
			KEY_1: _activate(BtnId.NEW_SMALL)
			KEY_2: _activate(BtnId.NEW_MEDIUM)
			KEY_3: _activate(BtnId.NEW_LARGE)
			KEY_4: _activate(BtnId.LOAD_GAME)
			KEY_5: _activate(BtnId.SKIRMISH)
			KEY_6: _activate(BtnId.MULTIPLAYER)
			KEY_7: _activate(BtnId.EXIT)


func _activate(idx: int) -> void:
	match idx:
		BtnId.NEW_SMALL:  _on_new_game(idx, SIZE_SMALL)
		BtnId.NEW_MEDIUM: _on_new_game(idx, SIZE_MEDIUM)
		BtnId.NEW_LARGE:  _on_new_game(idx, SIZE_LARGE)
		BtnId.LOAD_GAME:
			_on_load_game()
		BtnId.SKIRMISH:
			_on_skirmish()
		BtnId.MULTIPLAYER:
			_on_multiplayer()
		BtnId.EXIT:
			SoundManager.ui_click()
			get_tree().quit()


func _is_new_game_btn(idx: int) -> bool:
	return idx == BtnId.NEW_SMALL or idx == BtnId.NEW_MEDIUM or idx == BtnId.NEW_LARGE


func _on_new_game(idx: int, size: int) -> void:
	# Two-stage confirm only if a save exists. The confirm is bound to the
	# specific size button — clicking a different size restarts the confirm
	# so the player can't accidentally start a different size than they armed.
	if SaveManager.has_save() and not (_confirm_armed() and _confirm_btn == idx):
		_confirm_until = Time.get_ticks_msec() + CONFIRM_MS
		_confirm_btn = idx
		SoundManager.ui_click()
		queue_redraw()
		return
	_confirm_until = -1
	_confirm_btn = -1
	SoundManager.ui_click()
	SaveManager.delete_save()
	GameManager.new_campaign(size, randi())
	# Persistent-hub flow: boot straight into the tactical view (HQ sector).
	get_node("/root/Main").go_to(GameManager.State.TACTICAL)


func _on_load_game() -> void:
	if not SaveManager.has_save():
		return
	if SaveManager.load_game():
		SoundManager.ui_click()
		# Persistent-hub flow: resume into the carrier's current sector.
		get_node("/root/Main").go_to(GameManager.State.TACTICAL)
	else:
		SoundManager.failure()
		_load_failed_until = Time.get_ticks_msec() + LOAD_FLASH_MS
		queue_redraw()


func _on_skirmish() -> void:
	# Single-player multi-commander setup — pick map size, seed, and per-side bot
	# counts, then boot the unified campaign. Reached via go_to(State.MATCH_SETUP).
	SoundManager.ui_click()
	get_node("/root/Main").go_to(GameManager.State.MATCH_SETUP)


func _on_multiplayer() -> void:
	# Hand off to the in-game lobby (Agent #1). The lobby itself drives HOST /
	# JOIN via NetManager and, on match start, loads the same TacticalView scene.
	SoundManager.ui_click()
	get_node("/root/Main").go_to(GameManager.State.LOBBY)


func _confirm_armed() -> bool:
	return _confirm_until >= 0 and Time.get_ticks_msec() < _confirm_until
