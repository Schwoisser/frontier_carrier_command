extends Node2D

const UIChrome = preload("res://scripts/ui/UIChrome.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")

# =============================================================================
#  DebriedScreen — mission debrief + equipment shop
#  Left panel : mission outcome, pilot / wing reports, war state changes
#  Right panel: equipment shop (spend score on upgrades)
# =============================================================================

const LEFT_W    := 620.0
const DIVIDER_X := 628.0
const RIGHT_X   := 638.0
const RIGHT_W   := 634.0
const SCREEN_H  := 720.0

# ---------------------------------------------------------------------------
# Palette
# ---------------------------------------------------------------------------
const C_BG       := Color(0.04, 0.06, 0.10)
const C_BORDER   := Color(0.14, 0.26, 0.20)
const C_HEADER   := Color(0.24, 0.40, 0.32)
const C_TEXT     := Color(0.65, 0.88, 0.75)
const C_DIM      := Color(0.35, 0.52, 0.43)
const C_ACCENT   := Color(0.22, 0.92, 0.48)
const C_WARN     := Color(0.92, 0.82, 0.12)
const C_DANGER   := Color(0.92, 0.22, 0.22)
const C_SUCCESS  := Color(0.22, 0.92, 0.48)
const C_FAILURE  := Color(0.92, 0.22, 0.22)
const C_FRIENDLY := Color(0.20, 0.90, 0.45)
const C_CONTESTED:= Color(0.90, 0.80, 0.10)
const C_ENEMY    := Color(0.90, 0.22, 0.22)
const C_BTN_IDLE := Color(0.06, 0.22, 0.14)
const C_BTN_HOV  := Color(0.10, 0.38, 0.22)
const C_BTN_BDR  := Color(0.22, 0.88, 0.48)
const C_BTN_TXT  := Color(0.28, 1.00, 0.55)
const C_BUY_IDLE := Color(0.06, 0.16, 0.28)
const C_BUY_HOV  := Color(0.10, 0.28, 0.45)
const C_BUY_BDR  := Color(0.28, 0.65, 1.00)
const C_BUY_TXT  := Color(0.55, 0.85, 1.00)
const C_BUY_CANT := Color(0.20, 0.22, 0.24)

# Equipment costs
const COST_MODEL_OBS_TO_OUT := 120   # obsolete → outdated
const COST_MODEL_OUT_TO_CUR := 200   # outdated  → current
const COST_CRAFT_ADD        := 180   # +1 max_craft
const COST_PILOT_REPLACE    :=  80   # new pilot for empty slot

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _data: Dictionary = {}

# Shop
var _shop_items: Array  = []   # [{text, cost, action: Callable}]
var _shop_btns:  Array  = []   # Array[Rect2]
var _shop_hover: int    = -1

# Continue button
var _btn_cont       := Rect2()
var _cont_hover     := false

var _pulse := 0.0


# ---------------------------------------------------------------------------
# Ready
# ---------------------------------------------------------------------------

func _ready() -> void:
	_data = GameManager.debrief_data
	_rebuild_shop()
	set_process_input(true)


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


# ---------------------------------------------------------------------------
# Draw
# ---------------------------------------------------------------------------

func _draw() -> void:
	var font := ThemeDB.fallback_font
	draw_rect(Rect2(0, 0, 1280, SCREEN_H), C_BG)

	# §15 head bar — title + verdict, full width
	var head_y := _draw_head(font)

	_draw_left(font, head_y)
	draw_line(Vector2(DIVIDER_X, head_y), Vector2(DIVIDER_X, SCREEN_H - 56),
		C_BORDER, 1.5)
	_draw_right(font, head_y)
	_draw_continue(font)


# §15 head: title (sector · mission_type) + verdict badge, dashed bottom rule
func _draw_head(font: Font) -> float:
	var y := 12.0
	var sector: String       = _data.get("sector_name",  "—")
	var mission: String      = _data.get("mission_type", "—")
	var outcome: String      = _data.get("outcome", "unknown")
	var won := outcome == "success"
	var vc := C_SUCCESS if won else C_FAILURE
	var verdict := "VICTORY" if won else "DEFEAT"

	# Title: SECTOR · MISSION_TYPE (accent, large)
	var title := "%s · %s" % [sector.to_upper(), mission.to_upper()]
	draw_string(font, Vector2(20, y + 22), title,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 22, C_ACCENT)
	# Subtitle — light gray meta
	var sub := "// MISSION DEBRIEF · WAR TICK %d · DURATION %s" % [
		_data.get("war_ticks", 0), _format_duration(_data.get("duration", 0.0))]
	draw_string(font, Vector2(20, y + 42), sub,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)

	# Verdict badge — right-aligned, accent or danger box
	var v_w := 180.0
	var v_x := 1280.0 - 20.0 - v_w
	var v_rect := Rect2(v_x, y + 6, v_w, 40)
	var pulse_a: float = 0.65 + abs(sin(_pulse)) * 0.35
	draw_rect(v_rect, Color(vc.r, vc.g, vc.b, 0.12))
	draw_rect(v_rect, Color(vc.r, vc.g, vc.b, pulse_a), false, 1.4)
	var v_size := font.get_string_size(verdict, HORIZONTAL_ALIGNMENT_LEFT, -1, 18)
	draw_string(font, Vector2(v_x + (v_w - v_size.x) * 0.5, y + 32),
		verdict, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, vc)

	y += 60
	# Dashed bottom rule — segments of 6 px on, 4 off
	var dx := 20.0
	while dx < 1260.0:
		var x2: float = minf(dx + 6.0, 1260.0)
		draw_line(Vector2(dx, y), Vector2(x2, y), C_BORDER, 1.0)
		dx += 10.0
	return y + 12.0


func _format_duration(secs: float) -> String:
	if secs <= 0.0:
		return "—"
	var m := int(secs) / 60
	var s := int(secs) % 60
	return "%02d:%02d" % [m, s]


# ---------------------------------------------------------------------------
# Left panel — mission summary
# ---------------------------------------------------------------------------

func _draw_left(font: Font, y: float) -> void:
	# OUTCOMES panel
	var px := 16.0
	var pw := LEFT_W - 24.0
	var outcomes_h := 168.0
	_draw_panel_chrome(px, y, pw, outcomes_h)
	_draw_kv_band(px, y, pw, "OUTCOMES")
	var sy := y + 22.0
	var st: int = _data.get("supply_tier", 1)
	var st_bef: int = _data.get("supply_tier_before", 1)
	var st_col := C_ACCENT if st >= st_bef else C_DANGER
	var st_str := "T%d" % st if st == st_bef else "T%d → T%d" % [st_bef, st]
	var won: bool = str(_data.get("outcome", "")) == "success"
	var primary: String = "DESTROYED" if won else "SURVIVED"
	var primary_col := C_ACCENT if won else C_DANGER
	_stat_line(font, px, sy, pw, "PRIMARY TARGET", primary, primary_col); sy += 18
	_stat_line(font, px, sy, pw, "SCORE GAINED",
		"+%d" % int(_data.get("score_gained", 0)), C_ACCENT); sy += 18
	_stat_line(font, px, sy, pw, "TOTAL SCORE",
		"%d PTS" % int(_data.get("total_score", 0)), C_TEXT); sy += 18
	_stat_line(font, px, sy, pw, "SUPPLY TIER", st_str, st_col); sy += 18
	var hull_pct := float(_data.get("hull_pct_at_rtb", 1.0))
	var hull_col := C_ACCENT if hull_pct >= 0.6 else (C_WARN if hull_pct >= 0.3 else C_DANGER)
	_stat_line(font, px, sy, pw, "CARRIER HULL",
		"%.0f%%" % (hull_pct * 100.0), hull_col); sy += 18
	var losses: int = int(_data.get("friendly_losses", 0))
	_stat_line(font, px, sy, pw, "FRIENDLY LOSSES",
		"%d" % losses, C_DANGER if losses > 0 else C_TEXT)

	# WING PERFORMANCE panel
	var wp_y := y + outcomes_h + 12.0
	var wp_h := 220.0
	_draw_panel_chrome(px, wp_y, pw, wp_h)
	_draw_kv_band(px, wp_y, pw, "WING PERFORMANCE")
	var ry := wp_y + 22.0
	var pilot_reps: Array = _data.get("pilot_reports", [])
	var wing_reps:  Array = _data.get("wing_reports",  [])
	if pilot_reps.is_empty():
		draw_string(font, Vector2(px + 12, ry + 16),
			"// NO WINGS DEPLOYED",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	else:
		for i in mini(pilot_reps.size(), wing_reps.size()):
			if ry + 22.0 > wp_y + wp_h - 6.0:
				break
			var pr: Dictionary = pilot_reps[i]
			var wr: Dictionary = wing_reps[i]
			var dead   := bool(pr.get("kia", false))
			var wound  := bool(pr.get("wounded", false))
			# §08 portrait monogram tile (synthesise transient PilotData from report)
			var p := PilotData.new()
			p.callsign    = str(pr.get("callsign", ""))
			p.pilot_name  = str(pr.get("pilot_name", ""))
			if dead:
				p.status = PilotData.Status.KIA
			elif wound:
				p.status = PilotData.Status.WOUNDED
			PilotPortrait.draw(self, Vector2(px + 8, ry - 2), p, 0.6)
			# Tag (Wing letter+idx) — accent or danger if KIA
			var tag: String = str(wr.get("tag", "%s%d" % [_wing_tag_letter(str(wr.get("wing_type", "?"))), i + 1]))
			var tag_col: Color = C_DANGER if dead else C_ACCENT
			var alpha := 0.55 if dead else 1.0
			draw_string(font, Vector2(px + 36, ry + 13), tag,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10,
				Color(tag_col.r, tag_col.g, tag_col.b, alpha))
			# Class · "callsign"
			var cls_str := "%s · \"%s\"" % [
				wr.get("wing_type", "?"), pr.get("callsign", "—")]
			draw_string(font, Vector2(px + 76, ry + 13), cls_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
				Color(C_TEXT.r, C_TEXT.g, C_TEXT.b, alpha))
			# Kills (right-aligned-ish)
			var k: int = int(pr.get("kills", 0))
			draw_string(font, Vector2(px + pw - 132, ry + 13),
				"%dK" % k, HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
				Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, alpha))
			# Status badge
			var status := "—"
			var s_col := C_DIM
			if dead:
				status = "KIA"
				s_col = C_DANGER
			elif wound:
				status = "WOUND"
				s_col = C_WARN
			elif wr.get("craft_lost", 0) > 0:
				status = "−%d CRAFT" % int(wr["craft_lost"])
				s_col = C_WARN
			var s_size := font.get_string_size(status, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
			draw_string(font, Vector2(px + pw - 16 - s_size.x, ry + 13),
				status, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, s_col)
			ry += 22

	# WAR UPDATE panel
	var war_y := wp_y + wp_h + 12.0
	var war_h := SCREEN_H - 56 - war_y - 12.0
	_draw_panel_chrome(px, war_y, pw, war_h)
	_draw_kv_band(px, war_y, pw, "WAR UPDATE")
	var wy := war_y + 22.0
	var changes: Array = _data.get("sector_changes", [])
	if changes.is_empty():
		draw_string(font, Vector2(px + 12, wy + 16),
			"// NO CONTROL CHANGES",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	else:
		for ch: Dictionary in changes:
			if wy + 16.0 > war_y + war_h - 4.0:
				break
			var from_col: Color  = _ctrl_col(ch.get("from", 0))
			var to_col: Color    = _ctrl_col(ch.get("to", 0))
			var from_lbl: String = _ctrl_lbl(ch.get("from", 0))
			var to_lbl: String   = _ctrl_lbl(ch.get("to", 0))
			draw_string(font, Vector2(px + 12, wy + 12),
				str(ch.get("name", "?")).to_upper(),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
			draw_string(font, Vector2(px + pw - 200, wy + 12),
				from_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, from_col)
			draw_string(font, Vector2(px + pw - 110, wy + 12),
				"→", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
			draw_string(font, Vector2(px + pw - 92, wy + 12),
				to_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, to_col)
			wy += 16


# ---------------------------------------------------------------------------
# Right panel — equipment shop
# ---------------------------------------------------------------------------

func _draw_right(font: Font, y: float) -> void:
	_shop_btns.clear()

	var px := RIGHT_X
	var pw := RIGHT_W - 8.0

	# REFIT panel — chrome + kv-band header
	var panel_h := SCREEN_H - 56 - y - 12.0
	_draw_panel_chrome(px, y, pw, panel_h)
	_draw_kv_band(px, y, pw, "REFIT & UPGRADES")
	var ry := y + 22.0

	# Score header — kv-row
	_stat_line(font, px, ry, pw, "AVAILABLE",
		"%d PTS" % GameManager.score, C_ACCENT)
	ry += 22.0
	# Dashed inline divider
	var dx := px + 8.0
	while dx < px + pw - 8.0:
		var x2 := minf(dx + 5.0, px + pw - 8.0)
		draw_line(Vector2(dx, ry), Vector2(x2, ry), C_BORDER, 0.8)
		dx += 9.0
	ry += 10.0

	if _shop_items.is_empty():
		draw_string(font, Vector2(px + 12, ry + 14),
			"// NO UPGRADES AVAILABLE",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
		return

	const ROW_H := 36.0
	for i in _shop_items.size():
		if ry + ROW_H > y + panel_h - 6.0:
			break
		var item: Dictionary = _shop_items[i]
		var cost: int = item.get("cost", 0)
		var can_afford := GameManager.score >= cost
		var is_hover   := _shop_hover == i

		# Row chrome — shop-item style
		var row := Rect2(px + 6, ry, pw - 12, ROW_H - 4)
		var rbg: Color
		var rbdr: Color
		if is_hover and can_afford:
			rbg  = Color(0.10, 0.38, 0.22, 0.22)
			rbdr = C_ACCENT
		elif can_afford:
			rbg  = Color(0.04, 0.08, 0.06, 0.85)
			rbdr = C_BORDER
		else:
			rbg  = Color(0.03, 0.05, 0.04, 0.7)
			rbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.35)
		draw_rect(row, rbg)
		draw_rect(row, rbdr, false, 0.8)
		if is_hover and can_afford:
			draw_rect(Rect2(row.position.x, row.position.y, 2.0, row.size.y), C_ACCENT)

		# Item text
		var item_col := C_TEXT if can_afford else C_DIM
		draw_string(font, Vector2(px + 14, ry + 14),
			item.get("text", ""), HORIZONTAL_ALIGNMENT_LEFT, pw - 100, 10, item_col)

		# Cost (right-aligned, large) + tiny PTS suffix
		var cost_str := "%d" % cost
		var cost_col := C_ACCENT if can_afford else C_DIM
		var cost_size := font.get_string_size(cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 13)
		draw_string(font, Vector2(px + pw - 38 - cost_size.x, ry + 16),
			cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, cost_col)
		draw_string(font, Vector2(px + pw - 38, ry + 16),
			"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

		# Hidden BUY hit-rect — whole row hot-tracks
		_shop_btns.append(row)

		ry += ROW_H


# ---------------------------------------------------------------------------
# Continue button
# ---------------------------------------------------------------------------

func _draw_continue(font: Font) -> void:
	# Footer bar with top border
	var fy := SCREEN_H - 56.0
	draw_rect(Rect2(0, fy, 1280, 56), Color(0.03, 0.05, 0.04, 0.95))
	draw_line(Vector2(0, fy), Vector2(1280, fy), C_BORDER, 1.0)

	# Carrier upgrade is offered in the LoadoutScreen tab strip — flag it here
	# so the player knows to look for it after returning to base.
	var has_upgrade := GameManager.can_upgrade_carrier()
	_btn_cont = Rect2(360, fy + 8, 560, 40)
	var bg  := C_BTN_HOV if _cont_hover else C_BTN_IDLE
	var border_col: Color = C_WARN if has_upgrade else C_BTN_BDR
	if _cont_hover:
		var pa: float = 0.65 + abs(sin(_pulse)) * 0.35
		border_col = Color(border_col.r, border_col.g, border_col.b, pa)
	draw_rect(_btn_cont, bg)
	draw_rect(_btn_cont, border_col, false, 1.4)
	# Left accent stripe
	draw_rect(Rect2(_btn_cont.position.x, _btn_cont.position.y, 2.0, _btn_cont.size.y),
		C_WARN if has_upgrade else C_BTN_BDR)

	var lbl := "[ CARRIER UPGRADE READY — RETURN TO BASE ]" \
		if has_upgrade else "[ CONTINUE TO BASE ]"
	var lbl_col: Color = C_WARN if has_upgrade else C_BTN_TXT
	var lbl_w: float = font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	var lx: float = _btn_cont.position.x + (_btn_cont.size.x - lbl_w) * 0.5
	draw_string(font, Vector2(lx, fy + 33),
		lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, lbl_col)


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var p: Vector2 = event.position
		var prev_cont := _cont_hover
		_cont_hover   = _btn_cont.has_point(p)
		var prev_shop := _shop_hover
		_shop_hover   = -1
		for i in _shop_btns.size():
			if _shop_btns[i].has_point(p):
				_shop_hover = i
				break
		if prev_cont != _cont_hover or prev_shop != _shop_hover:
			queue_redraw()

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var p: Vector2 = event.position
		if _btn_cont.has_point(p):
			get_node("/root/Main").go_to(GameManager.State.BASE)
			return
		for i in _shop_btns.size():
			if _shop_btns[i].has_point(p):
				var item: Dictionary = _shop_items[i]
				if GameManager.score >= item.get("cost", 0):
					(item.get("action") as Callable).call()
				return


# ---------------------------------------------------------------------------
# Shop item builders
# ---------------------------------------------------------------------------

func _rebuild_shop() -> void:
	_shop_items.clear()
	for i in GameManager.wings.size():
		var w: WingData = GameManager.wings[i]

		# Model upgrade
		if w.model_variant > 0:
			var cost := COST_MODEL_OUT_TO_CUR if w.model_variant == 1 \
				else COST_MODEL_OBS_TO_OUT
			var to_lbl: String = ["Current", "Outdated"][w.model_variant - 1]
			_shop_items.append({
				"text":   "[%s]  Model: %s → %s" % [w.type_label(), w.model_label(), to_lbl],
				"cost":   cost,
				"action": func(): _buy_model(i),
			})

		# +1 max_craft (cap at STARTING_CRAFT max for this type)
		var cap: int = WingData.STARTING_CRAFT[w.wing_type][1]
		if w.max_craft < cap:
			_shop_items.append({
				"text":   "[%s]  +1 max craft  (%d / %d)" % [
					w.type_label(), w.max_craft, cap],
				"cost":   COST_CRAFT_ADD,
				"action": func(): _buy_craft(i),
			})

		# Replace KIA / missing pilot
		if w.pilot == null:
			_shop_items.append({
				"text":   "[%s]  Assign replacement pilot" % w.type_label(),
				"cost":   COST_PILOT_REPLACE,
				"action": func(): _buy_pilot(i),
			})


func _buy_model(wing_idx: int) -> void:
	var w: WingData = GameManager.wings[wing_idx]
	var cost := COST_MODEL_OUT_TO_CUR if w.model_variant == 1 else COST_MODEL_OBS_TO_OUT
	if GameManager.score < cost:
		return
	GameManager.score -= cost
	w.model_variant -= 1
	print("[Debrief] Upgraded %s model to %s" % [w.type_label(), w.model_label()])
	_rebuild_shop()
	queue_redraw()


func _buy_craft(wing_idx: int) -> void:
	if GameManager.score < COST_CRAFT_ADD:
		return
	GameManager.score -= COST_CRAFT_ADD
	var w: WingData = GameManager.wings[wing_idx]
	w.max_craft   += 1
	w.craft_count  = mini(w.craft_count + 1, w.max_craft)
	print("[Debrief] Restored craft to %s (%d/%d)" % [
		w.type_label(), w.craft_count, w.max_craft])
	_rebuild_shop()
	queue_redraw()


func _buy_pilot(wing_idx: int) -> void:
	if GameManager.score < COST_PILOT_REPLACE:
		return
	GameManager.score -= COST_PILOT_REPLACE
	var used_names: Dictionary = {}
	var used_cs: Dictionary = {}
	for w in GameManager.wings:
		if w.pilot:
			used_names[w.pilot.pilot_name] = true
			used_cs[w.pilot.callsign]      = true
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	GameManager.wings[wing_idx].pilot = GameManager._new_pilot(rng, used_names, used_cs)
	var p: PilotData = GameManager.wings[wing_idx].pilot
	print("[Debrief] New pilot assigned: %s '%s'" % [p.pilot_name, p.callsign])
	_rebuild_shop()
	queue_redraw()


# ---------------------------------------------------------------------------
# Draw helpers
# ---------------------------------------------------------------------------

func _draw_panel_chrome(x: float, y: float, w: float, h: float) -> void:
	UIChrome.draw_panel_chrome(self, x, y, w, h)


func _draw_kv_band(x: float, y: float, w: float, label: String,
		text_col: Color = C_ACCENT) -> void:
	UIChrome.draw_kv_band(self, x, y, w, label, text_col)


# Stat-line is +2 px lower in DebriefScreen than the shared default;
# wrap with a thin shim that adds 2 px to y for vertical alignment.
func _stat_line(font: Font, x: float, y: float, w: float,
		key: String, value: String, val_col: Color = C_TEXT) -> void:
	UIChrome.draw_stat_line(self, font, x, y + 2.0, w, key, value, val_col)


func _wing_tag_letter(wing_type_str: String) -> String:
	match wing_type_str.to_upper():
		"SCOUT":         return "A"
		"FIGHTER":       return "B"
		"HEAVY FIGHTER": return "C"
		"BOMBER":        return "D"
		"GUNSHIP":       return "E"
		"SHUTTLE":       return "F"
		"RECON":         return "R"
		"FRIGATE":       return "G"
		"DESTROYER":     return "H"
		"CRUISER":       return "I"
	return "W"


func _ctrl_col(control: int) -> Color:
	match control:
		0: return C_FRIENDLY
		1: return C_CONTESTED
		2: return C_ENEMY
	return C_DIM


func _ctrl_lbl(control: int) -> String:
	match control:
		0: return "FRIENDLY"
		1: return "CONTESTED"
		2: return "ENEMY"
	return "?"
