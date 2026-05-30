class_name DrydockOverlay
extends Control

# Drydock repair overlay (Part 6 of the persistent-tactical-hub refactor).
#
# Hosted on the TacticalView overlay CanvasLayer (layer 50) by open_overlay().
# Repairing the carrier hull costs WAR TICKS (decision #7): there is no free
# auto-repair anywhere outside drydock. The player picks a target hull from a
# set of discrete options; the overlay shows a live "+N TICKS" readout computed
# by WarStateManager.ticks_for_repair(current, target). CONFIRM raises the hull,
# advances the war, and saves; the host surfaces sector-flip chips via the
# existing war_advanced subscription, so no extra plumbing is needed here.
#
# Input is captured locally; the TacticalView _input gate already blocks the
# world while an overlay is active.

signal confirmed(target_hull: float)   # CONFIRM with a target above current hull
signal dismissed()                       # CLOSE / Esc / CANCEL — host just closes

const UIChrome = preload("res://scripts/ui/UIChrome.gd")

# Palette (matches StrategicOverlay / the radar C_* set).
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

# §UI-pass elevation + intel tokens (procedural fill tiers — no shadows).
const C_PANEL      := Color(0.039, 0.086, 0.125)
const C_PANEL_HI   := Color(0.071, 0.133, 0.184)
const C_INTEL      := Color(0.310, 0.769, 0.878)

# Discrete repair targets the player can pick from. Mirrors
# TacticalView.DRYDOCK_TARGETS; options at or below current hull render as
# already-satisfied and are not selectable.
const TARGETS := [0.25, 0.50, 0.75, 1.0]

# Panel geometry — centred modal card.
const PANEL_W := 420.0
const PANEL_H := 320.0
const SCREEN_W := 1280.0
const SCREEN_H := 720.0

var _current_hull: float = 1.0
var _target_hull: float = 1.0

var _opt_rects: Array[Rect2] = []
var _hover_opt: int = -1

var _btn_confirm := Rect2()
var _btn_confirm_hover := false
var _btn_cancel := Rect2()
var _btn_cancel_hover := false

var _pulse := 0.0


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_current_hull = GameManager.carrier_hull_pct
	# Default the selector to the first option above current hull (else full).
	_target_hull = 1.0
	for t in TARGETS:
		if t > _current_hull + 0.0001:
			_target_hull = t
			break
	set_process_input(true)


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


func _ticks_for(target: float) -> int:
	return WarStateManager.ticks_for_repair(_current_hull, target)


func _pct_col(p: float) -> Color:
	if p < 0.30:
		return C_DANGER
	elif p < 0.60:
		return C_WARN
	return C_ACCENT


func _draw() -> void:
	var font := ThemeDB.fallback_font

	# Centred panel — C_PANEL fill + corner reticles + header band.
	var px := (SCREEN_W - PANEL_W) * 0.5
	var py := (SCREEN_H - PANEL_H) * 0.5
	draw_rect(Rect2(px, py, PANEL_W, PANEL_H), C_PANEL)
	draw_rect(Rect2(px, py, PANEL_W, PANEL_H), C_BORDER, false, 1.0)
	_draw_corner_reticles(px, py, PANEL_W, PANEL_H)
	_draw_header_band(font, px, py, PANEL_W, "DRYDOCK — HULL REPAIR")

	var ix := px + 16.0
	var iw := PANEL_W - 32.0
	var y := py + 36.0

	# Current hull line.
	UIChrome.draw_stat_line(self, font, px, y, PANEL_W, "CURRENT HULL",
		"%.0f%%" % (_current_hull * 100.0), _pct_col(_current_hull))
	y += 24.0

	UIChrome.draw_dashed_rule(self, ix, ix + iw, y, C_BORDER)
	y += 10.0

	# Section label (10 · label).
	draw_string(font, Vector2(ix, y + 10.0), "REPAIR TARGET",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)
	y += 18.0

	# Target-hull option rows. Already-met options are inert: no border/fill
	# state, no per-row cost; they read "ALREADY MET". Selected = active button
	# style (C_PANEL_HI + stripe + 1.5 px border). Each selectable row shows its
	# own inline "+N TICKS" cost in C_WARN.
	_opt_rects.clear()
	var opt_h := 30.0
	var gap := 6.0
	for i in TARGETS.size():
		var t: float = TARGETS[i]
		var rect := Rect2(ix, y, iw, opt_h)
		_opt_rects.append(rect)

		var satisfied: bool = t <= _current_hull + 0.0001
		var is_sel: bool = (not satisfied) and abs(t - _target_hull) < 0.001
		var is_hov: bool = (i == _hover_opt) and not satisfied

		if satisfied:
			# Inert — flat panel fill, dim border, no selectable styling.
			draw_rect(rect, C_PANEL)
			draw_rect(rect, C_BORDER, false, 1.0)
			draw_string(font, Vector2(rect.position.x + 12.0, rect.position.y + 20.0),
				"REPAIR TO %.0f%% — ALREADY MET" % (t * 100.0),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_DIM)
			y += opt_h + gap
			continue

		var bg: Color
		var bdr: Color
		var txt: Color
		var bw := 1.0
		if is_sel:
			var pa: float = 0.55 + abs(sin(_pulse)) * 0.35
			bg = C_PANEL_HI
			bdr = Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, pa)
			txt = C_BTN_TEXT
			bw = 1.5
		elif is_hov:
			bg = C_BTN_HOVER
			bdr = C_ACCENT
			txt = C_ACCENT
		else:
			bg = C_PANEL_HI
			bdr = C_BORDER
			txt = C_TEXT
		draw_rect(rect, bg)
		draw_rect(rect, bdr, false, bw)
		# Active left accent stripe.
		if is_sel:
			draw_rect(Rect2(rect.position.x, rect.position.y, 3.0, rect.size.y),
				C_BTN_BORDER)

		draw_string(font, Vector2(rect.position.x + 12.0, rect.position.y + 20.0),
			"REPAIR TO %.0f%%" % (t * 100.0),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 11, txt)

		var ot := _ticks_for(t)
		var ot_str := "+%d TICK%s" % [ot, ("" if ot == 1 else "S")]
		var ot_size := font.get_string_size(ot_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
		draw_string(font, Vector2(
				rect.position.x + rect.size.x - 10.0 - ot_size.x,
				rect.position.y + 20.0),
			ot_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_WARN)

		y += opt_h + gap

	# CONFIRM / CANCEL strip (bottom of panel).
	var strip_y := py + PANEL_H - 38.0
	var half := (iw - 8.0) * 0.5
	_btn_confirm = Rect2(ix, strip_y, half, 30.0)
	_btn_cancel  = Rect2(ix + half + 8.0, strip_y, half, 30.0)

	# CONFIRM — echoes the live cost. Disabled when target ≤ current hull.
	var confirm_ticks := _ticks_for(_target_hull)
	var can_confirm := confirm_ticks > 0
	var cf_bg: Color
	var cf_bdr: Color
	var cf_txt: Color
	var cf_bw := 1.0
	if not can_confirm:
		cf_bg = C_PANEL
		cf_bdr = C_BORDER
		cf_txt = C_DIM
	elif _btn_confirm_hover:
		cf_bg = C_BTN_HOVER
		cf_bdr = C_BTN_BORDER
		cf_txt = C_BTN_TEXT
		cf_bw = 1.5
	else:
		cf_bg = C_BTN_IDLE
		cf_bdr = C_BTN_BORDER
		cf_txt = C_ACCENT
		cf_bw = 1.5
	draw_rect(_btn_confirm, cf_bg)
	draw_rect(_btn_confirm, cf_bdr, false, cf_bw)
	var cf_lbl: String
	if can_confirm:
		cf_lbl = "[ CONFIRM · +%d TICK%s ]" % [
			confirm_ticks, ("" if confirm_ticks == 1 else "S")]
	else:
		cf_lbl = "[ ALREADY REPAIRED ]"
	var cf_size := font.get_string_size(cf_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13)
	draw_string(font, Vector2(
			_btn_confirm.position.x + (_btn_confirm.size.x - cf_size.x) * 0.5,
			strip_y + 20.0),
		cf_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, cf_txt)

	# CANCEL — neutral.
	var cl_bg: Color  = C_PANEL_HI if _btn_cancel_hover else C_PANEL
	var cl_bdr: Color = C_DIM if _btn_cancel_hover else C_BORDER
	var cl_txt: Color = C_TEXT if _btn_cancel_hover else C_DIM
	draw_rect(_btn_cancel, cl_bg)
	draw_rect(_btn_cancel, cl_bdr, false, 1.0)
	var cl_lbl := "CANCEL"
	var cl_size := font.get_string_size(cl_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13)
	draw_string(font, Vector2(
			_btn_cancel.position.x + (_btn_cancel.size.x - cl_size.x) * 0.5,
			strip_y + 20.0),
		cl_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, cl_txt)


# §UI-pass header band — C_PANEL_HI fill + 3 px left accent stripe + label.
func _draw_header_band(font: Font, x: float, y: float, w: float,
		label: String) -> void:
	draw_rect(Rect2(x, y, w, 24.0), C_PANEL_HI)
	draw_rect(Rect2(x, y, 3.0, 24.0), C_ACCENT)
	draw_string(font, Vector2(x + 12.0, y + 17.0), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 22, C_ACCENT)


# §UI-pass corner reticles — L-brackets framing the panel edges.
func _draw_corner_reticles(x: float, y: float, w: float, h: float) -> void:
	var s := 12.0
	var col := Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.8)
	# Top-left
	draw_line(Vector2(x, y), Vector2(x + s, y), col, 1.0)
	draw_line(Vector2(x, y), Vector2(x, y + s), col, 1.0)
	# Top-right
	draw_line(Vector2(x + w, y), Vector2(x + w - s, y), col, 1.0)
	draw_line(Vector2(x + w, y), Vector2(x + w, y + s), col, 1.0)
	# Bottom-left
	draw_line(Vector2(x, y + h), Vector2(x + s, y + h), col, 1.0)
	draw_line(Vector2(x, y + h), Vector2(x, y + h - s), col, 1.0)
	# Bottom-right
	draw_line(Vector2(x + w, y + h), Vector2(x + w - s, y + h), col, 1.0)
	draw_line(Vector2(x + w, y + h), Vector2(x + w, y + h - s), col, 1.0)


func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var was_cf := _btn_confirm_hover
		var was_cl := _btn_cancel_hover
		var was_h := _hover_opt
		_btn_confirm_hover = _btn_confirm.has_point(event.position)
		_btn_cancel_hover  = _btn_cancel.has_point(event.position)
		_hover_opt = -1
		for i in _opt_rects.size():
			if _opt_rects[i].has_point(event.position):
				_hover_opt = i
				break
		if was_cf != _btn_confirm_hover or was_cl != _btn_cancel_hover \
				or was_h != _hover_opt:
			queue_redraw()
		return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		if _btn_confirm.has_point(event.position):
			if _ticks_for(_target_hull) > 0:
				SoundManager.ui_click()
				emit_signal("confirmed", _target_hull)
			get_viewport().set_input_as_handled()
			return
		if _btn_cancel.has_point(event.position):
			SoundManager.ui_click()
			emit_signal("dismissed")
			get_viewport().set_input_as_handled()
			return
		for i in _opt_rects.size():
			if _opt_rects[i].has_point(event.position):
				var t: float = TARGETS[i]
				if t > _current_hull + 0.0001:
					_target_hull = t
					SoundManager.ui_click()
					queue_redraw()
				get_viewport().set_input_as_handled()
				return

	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		emit_signal("dismissed")
