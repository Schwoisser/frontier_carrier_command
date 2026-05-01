extends Node2D

const UIChrome = preload("res://scripts/ui/UIChrome.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")

# =============================================================================
#  LoadoutScreen — select which wings deploy on the current mission.
#  Flow: BRIEFING → LOADOUT → JUMP
#
#  Left panel  : scrollable wing roster with toggle rows
#  Right panel : bay budget gauge, selected summary, mission note
#  Bottom bar  : LAUNCH  |  BACK
# =============================================================================

# ---------------------------------------------------------------------------
# Palette (matches project style)
# ---------------------------------------------------------------------------
const C_BG        := Color(0.04, 0.06, 0.10)
const C_BORDER    := Color(0.14, 0.26, 0.20)
const C_HEADER    := Color(0.24, 0.40, 0.32)
const C_TEXT      := Color(0.65, 0.88, 0.75)
const C_DIM       := Color(0.35, 0.52, 0.43)
const C_ACCENT    := Color(0.22, 0.92, 0.48)
const C_GOOD      := Color(0.22, 0.92, 0.48)
const C_WARN      := Color(0.92, 0.82, 0.12)
const C_DANGER    := Color(0.92, 0.22, 0.22)
const C_SEL_BG    := Color(0.06, 0.18, 0.10)
const C_UNSEL_BG  := Color(0.04, 0.07, 0.05)
const C_UNAVAIL   := Color(0.20, 0.24, 0.22)
const C_BTN_IDLE  := Color(0.06, 0.22, 0.14)
const C_BTN_HOV   := Color(0.10, 0.38, 0.22)
const C_BTN_BDR   := Color(0.22, 0.88, 0.48)
const C_BTN_TXT   := Color(0.28, 1.00, 0.55)
const C_LCH_IDLE  := Color(0.14, 0.10, 0.03)
const C_LCH_HOV   := Color(0.38, 0.26, 0.06)
const C_LCH_BDR   := Color(0.92, 0.82, 0.12)
const C_LCH_TXT   := Color(1.00, 0.92, 0.28)

# ---------------------------------------------------------------------------
# Layout
# ---------------------------------------------------------------------------
const TITLE_H     := 38.0
const BOTTOM_H    := 58.0
const LIST_X      := 24.0
const LIST_W      := 700.0
const LIST_Y      := TITLE_H + 8.0
const RIGHT_X     := 756.0
const RIGHT_W     := 500.0
const ROW_H       := 72.0
const ROW_PAD     := 4.0

# ---------------------------------------------------------------------------
# Wing shop — cost in score points
# ---------------------------------------------------------------------------
const WING_COSTS: Dictionary = {
	WingData.WingType.SCOUT:         150,
	WingData.WingType.FIGHTER:       250,
	WingData.WingType.HEAVY_FIGHTER: 400,
	WingData.WingType.BOMBER:        500,
	WingData.WingType.GUNSHIP:       450,
	WingData.WingType.SHUTTLE:       200,
	WingData.WingType.RECON:         300,
	WingData.WingType.FRIGATE:       700,
	WingData.WingType.DESTROYER:    1100,
	WingData.WingType.CRUISER:      2000,
}

# Refit / upgrade costs (point spend per wing — moved here from DebriefScreen)
const COST_REFILL_PER_CRAFT := 60     # per missing craft when refilling a wing
const COST_MODEL_OBS_TO_OUT := 120    # obsolete → outdated
const COST_MODEL_OUT_TO_CUR := 200    # outdated → current
const COST_CRAFT_ADD        := 180    # +1 max_craft permanent cap
const COST_PILOT_REPLACE    :=  80    # new pilot for empty slot

# Minimum carrier class required to buy (0=any, 1=Fleet+, 2=Super only)
const WING_MIN_CLASS: Dictionary = {
	WingData.WingType.CRUISER: 1,   # Fleet Carrier or better
}

const WING_ROLE: Dictionary = {
	WingData.WingType.SCOUT:         "Recon · reveals stealth",
	WingData.WingType.FIGHTER:       "Anti-fighter · missiles",
	WingData.WingType.HEAVY_FIGHTER: "Dual role · strike+escort",
	WingData.WingType.BOMBER:        "Anti-capital · torpedoes",
	WingData.WingType.GUNSHIP:       "Suppression · area denial",
	WingData.WingType.SHUTTLE:       "Utility · resupply assist",
	WingData.WingType.RECON:         "Long-range scout · stays outside sensor range",
	WingData.WingType.FRIGATE:       "Escort capital · anti-fighter screen",
	WingData.WingType.DESTROYER:     "Escort capital · anti-wing firepower",
	WingData.WingType.CRUISER:       "Heavy escort · fleet carrier only",
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _mission: MissionData = null
var _pulse   := 0.0

# Wing row click rects (indexed by wing index in GameManager.wings)
var _row_rects: Dictionary = {}    # wing_idx → Rect2

# Shop state
var _shop_mode    := false
var _upgrade_mode := false                   # third tab — only when upgrade unlocked
var _tab_loadout  := Rect2()
var _tab_shop     := Rect2()
var _tab_upgrade  := Rect2()
var _buy_btn_rects: Dictionary = {}   # WingData.WingType (int) → Rect2
var _buy_hover:    int         = -1
var _shop_scroll:      float = 0.0
var _shop_max_scroll:  float = 0.0
var _shop_visible_rect:  Rect2 = Rect2()

# Refit (per-wing upgrade) row hit-rects in the shop tab
var _refit_btn_rects: Array = []   # [{rect: Rect2, item: Dictionary}]
var _refit_hover:    int    = -1

# Upgrade-tab state
var _upgrade_accept_btn := Rect2()
var _upgrade_accept_hover := false

var _btn_launch := Rect2()
var _btn_back   := Rect2()
var _launch_hover := false
var _back_hover   := false

# Carrier class display names for the upgrade panel
const CARRIER_LABEL := ["ESCORT CARRIER", "FLEET CARRIER", "SUPERCARRIER"]


func _ready() -> void:
	_mission = GameManager.current_mission
	set_process_input(true)


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


# ---------------------------------------------------------------------------
# Draw
# ---------------------------------------------------------------------------

func _draw() -> void:
	var font := ThemeDB.fallback_font
	draw_rect(Rect2(0, 0, 1280, 720), C_BG)

	_draw_title(font)
	_draw_wing_list(font)
	_draw_right_panel(font)
	_draw_bottom_bar(font)


func _draw_title(font: Font) -> void:
	draw_rect(Rect2(0, 0, 1280, TITLE_H), C_HEADER)
	draw_string(font, Vector2(14, 23), "MISSION LOADOUT",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 16, C_ACCENT)
	var mt := _mission.type_label() if _mission else "UNKNOWN"
	draw_string(font, Vector2(240, 23), "— %s" % mt,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_TEXT)
	draw_string(font, Vector2(850, 23),
		"SELECT WINGS FOR DEPLOYMENT",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	draw_line(Vector2(0, TITLE_H), Vector2(1280, TITLE_H), C_BORDER, 1.0)


func _draw_wing_list(font: Font) -> void:
	var bays_total    := GameManager.carrier_bay_count()
	var bays_used     := _bays_used()
	var escorts_total := GameManager.carrier_escort_count()
	var escorts_used  := _escorts_used()
	_row_rects.clear()

	# Draw column header hint
	draw_string(font,
		Vector2(LIST_X + LIST_W - 130, LIST_Y - 4),
		"click to cycle: DEPLOY → RESERVE → STANDBY",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

	var ry := LIST_Y
	for i in GameManager.wings.size():
		var w: WingData = GameManager.wings[i]
		var deployed  := GameManager.deployed_wing_indices.has(i)
		var reserve   := GameManager.reserve_wing_indices.has(i)
		var available := w.is_operational()
		var fits: bool
		if w.is_capital():
			fits = deployed or reserve or \
				(escorts_used + w.escort_slots_used() <= escorts_total)
		else:
			fits = deployed or reserve or \
				(bays_used + w.bay_slots_used() <= bays_total)

		var row := Rect2(LIST_X, ry, LIST_W, ROW_H - ROW_PAD)
		_row_rects[i] = row

		# Row background
		var bg: Color
		if deployed:
			bg = C_SEL_BG
		elif reserve:
			bg = Color(0.08, 0.12, 0.04)
		elif not available:
			bg = Color(0.03, 0.05, 0.04)
		else:
			bg = C_UNSEL_BG
		draw_rect(row, bg)

		# Border colour per state
		var bdr_col: Color
		if deployed:
			bdr_col = Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b,
				0.55 + float(abs(sin(_pulse))) * 0.15)
		elif reserve:
			bdr_col = Color(C_WARN.r, C_WARN.g, C_WARN.b,
				0.50 + float(abs(sin(_pulse))) * 0.15)
		elif available and fits:
			bdr_col = C_BORDER
		else:
			bdr_col = Color(C_UNAVAIL.r, C_UNAVAIL.g, C_UNAVAIL.b, 0.4)
		draw_rect(row, bdr_col, false, 1.0)

		# State indicator square (left edge)
		var cb := Rect2(row.position.x + 8, row.position.y + row.size.y * 0.5 - 8, 16, 16)
		draw_rect(cb, Color(0.05, 0.08, 0.06))
		draw_rect(cb, bdr_col, false, 1.0)
		if deployed:
			# Checkmark
			draw_line(cb.position + Vector2(3, 8), cb.position + Vector2(7, 12), C_ACCENT, 1.5)
			draw_line(cb.position + Vector2(7, 12), cb.position + Vector2(13, 4), C_ACCENT, 1.5)
		elif reserve:
			# Anchor symbol (H shape)
			draw_line(cb.position + Vector2(8, 3), cb.position + Vector2(8, 13), C_WARN, 1.5)
			draw_line(cb.position + Vector2(3, 8), cb.position + Vector2(13, 8), C_WARN, 1.5)

		# Wing blip icon
		var bx := row.position.x + 36.0
		var by := row.position.y + row.size.y * 0.5
		var icon_col := C_ACCENT if deployed else \
			(C_WARN if reserve else (C_DIM if available else C_UNAVAIL))
		_draw_wing_blip(bx, by, w.wing_type, icon_col)

		# Wing type + bay slots
		var txt_col := C_TEXT if (deployed or reserve) else (C_DIM if available else C_UNAVAIL)
		draw_string(font, Vector2(bx + 22, by - 8),
			w.type_label().to_upper(),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, txt_col)
		var slot_label: String
		if w.is_capital():
			slot_label = "%d ESCORT SLOT%s" % [w.escort_slots_used(),
				"S" if w.escort_slots_used() > 1 else ""]
		else:
			slot_label = "%d BAY SLOT%s" % [w.bay_slots_used(),
				"S" if w.bay_slots_used() > 1 else ""]
		draw_string(font, Vector2(bx + 22, by + 8), slot_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

		# Craft count bar
		var bar_x := row.position.x + 200.0
		var craft_pct := float(w.craft_count) / float(maxi(w.max_craft, 1))
		draw_string(font, Vector2(bar_x, by - 8),
			"CRAFT: %d/%d" % [w.craft_count, w.max_craft],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, txt_col)
		draw_rect(Rect2(bar_x, by + 2, 90, 6), Color(0.08, 0.12, 0.08))
		draw_rect(Rect2(bar_x, by + 2, 90.0 * craft_pct, 6), _craft_col(craft_pct))

		# Model variant
		var model_col := C_WARN if w.model_variant > 0 else C_DIM
		draw_string(font, Vector2(row.position.x + 320, by - 8),
			w.model_label().to_upper(),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, model_col)

		# Pilot info — §08 portrait + callsign + skill
		var pilot_x := row.position.x + 420.0
		if w.pilot:
			PilotPortrait.draw(self, Vector2(pilot_x, by - 12), w.pilot, 0.7)
			draw_string(font, Vector2(pilot_x + 28, by - 8),
				w.pilot.callsign,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, txt_col)
			draw_string(font, Vector2(pilot_x + 28, by + 6),
				"SKL:%d" % w.pilot.skill_level,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		else:
			draw_string(font, Vector2(pilot_x, by - 8),
				"NO PILOT", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DANGER)

		# Status tag (right side of row)
		var status_str := ""
		var status_col := C_DIM
		if not available:
			if w.craft_count == 0:
				status_str = "NO CRAFT";  status_col = C_DANGER
			elif w.pilot == null:
				status_str = "NO PILOT";  status_col = C_DANGER
			else:
				status_str = "WOUNDED";   status_col = C_WARN
		elif not fits:
			status_str = "ESCORT FULL" if w.is_capital() else "BAY FULL"
			status_col = C_WARN
		elif deployed:
			status_str = "DEPLOY";        status_col = C_ACCENT
		elif reserve:
			status_str = "RESERVE";       status_col = C_WARN
		else:
			status_str = "STANDBY"
		draw_string(font, Vector2(row.position.x + LIST_W - 80, by - 4),
			status_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, status_col)

		ry += ROW_H


func _draw_right_panel(font: Font) -> void:
	var rx := RIGHT_X
	var ry := LIST_Y
	var ph := 720.0 - TITLE_H - BOTTOM_H - 8.0

	# Panel bg
	draw_rect(Rect2(rx, ry, RIGHT_W, ph), Color(0.03, 0.05, 0.04))
	draw_rect(Rect2(rx, ry, RIGHT_W, ph), C_BORDER, false, 1.0)

	# ── Tabs ─────────────────────────────────────────────────────────────
	# Third UPGRADE tab appears when carrier upgrade threshold met. The
	# chrome pulses to draw the eye to it. Clicking switches to that view.
	var has_upgrade := GameManager.can_upgrade_carrier()
	var tab_count := 3 if has_upgrade else 2
	var tab_w := RIGHT_W / float(tab_count)
	_tab_loadout = Rect2(rx,             ry, tab_w, 28)
	_tab_shop    = Rect2(rx + tab_w,     ry, tab_w, 28)
	_tab_upgrade = Rect2(rx + tab_w * 2, ry, tab_w, 28) if has_upgrade else Rect2()

	# If the upgrade tab disappeared (already accepted), drop back to loadout.
	if _upgrade_mode and not has_upgrade:
		_upgrade_mode = false

	var tabs := [
		[_tab_loadout, "LOADOUT", not _shop_mode and not _upgrade_mode, false],
		[_tab_shop,    "SHOP",    _shop_mode,                            false],
	]
	if has_upgrade:
		tabs.append([_tab_upgrade, "UPGRADE ★", _upgrade_mode, true])
	for tab in tabs:
		var rect: Rect2   = tab[0]
		var label: String = tab[1]
		var active: bool  = tab[2]
		var pulse: bool   = tab[3]
		var tbg: Color
		if active:
			tbg = Color(0.10, 0.30, 0.18) if pulse else Color(0.10, 0.22, 0.14)
		else:
			tbg = Color(0.06, 0.18, 0.10) if pulse else Color(0.03, 0.06, 0.04)
		draw_rect(rect, tbg)
		var bdr: Color
		if pulse:
			var pa: float = 0.65 + float(abs(sin(_pulse))) * 0.35
			bdr = Color(C_WARN.r, C_WARN.g, C_WARN.b, pa)
		else:
			bdr = C_ACCENT if active else C_BORDER
		draw_rect(rect, bdr, false, 1.0)
		var tx := rect.position.x + rect.size.x * 0.5 - float(label.length()) * 4.5
		var txt_col: Color = (C_WARN if pulse else C_ACCENT) if active \
			else (C_WARN if pulse else C_DIM)
		draw_string(font, Vector2(tx, rect.position.y + 18),
			label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, txt_col)

	ry += 34.0

	if _upgrade_mode and has_upgrade:
		_draw_upgrade_panel(font, rx, ry)
	elif _shop_mode:
		_draw_shop_panel(font, rx, ry)
	else:
		_draw_loadout_panel(font, rx, ry)


func _draw_loadout_panel(font: Font, rx: float, ry: float) -> void:
	var bays_total := GameManager.carrier_bay_count()
	var bays_used  := _bays_used()

	# kv-list header: STATUS overview
	_draw_kv_band(rx + 8, ry + 4, RIGHT_W - 16, "STATUS")
	ry += 22.0
	_draw_kv_row(rx + 8, ry, RIGHT_W - 16, "Score",
		"%d pts" % GameManager.score, C_ACCENT)
	ry += 18.0
	_draw_kv_row(rx + 8, ry, RIGHT_W - 16, "Carrier",
		CARRIER_LABEL[int(GameManager.carrier_class)] \
			if int(GameManager.carrier_class) < CARRIER_LABEL.size() else "",
		C_TEXT)
	ry += 22.0

	# Bay budget pill
	_draw_kv_band(rx + 8, ry + 4, RIGHT_W - 16, "BAY BUDGET")
	ry += 22.0
	var bay_pct := float(bays_used) / float(maxi(bays_total, 1))
	var pill_col := C_DANGER if bay_pct >= 1.0 \
		else (C_WARN if bay_pct >= 0.75 else C_ACCENT)
	_draw_bay_pill(rx + 8, ry, bays_used, bays_total, pill_col)
	ry += 28.0

	# Escort budget pill (capital ships)
	var escorts_total := GameManager.carrier_escort_count()
	var escorts_used  := _escorts_used()
	_draw_kv_band(rx + 8, ry + 4, RIGHT_W - 16, "ESCORT BUDGET")
	ry += 22.0
	var esc_pct := float(escorts_used) / float(maxi(escorts_total, 1))
	var esc_col := C_DANGER if esc_pct >= 1.0 \
		else (C_WARN if esc_pct >= 0.75 else C_ACCENT)
	_draw_bay_pill(rx + 8, ry, escorts_used, escorts_total, esc_col)
	ry += 28.0

	# Selected wings summary
	_draw_kv_band(rx + 8, ry + 4, RIGHT_W - 16, "WINGS DEPLOYING")
	ry += 22.0

	var deployed := GameManager.deployed_wing_indices
	var reserve  := GameManager.reserve_wing_indices
	if deployed.is_empty() and reserve.is_empty():
		draw_string(font, Vector2(rx + 12, ry + 14), "— NONE SELECTED —",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DANGER)
		ry += 22.0
	else:
		for i: int in deployed:
			var w: WingData = GameManager.wings[i]
			var pilot_str := w.pilot.callsign if w.pilot else "???"
			draw_string(font, Vector2(rx + 12, ry + 13),
				"▶ %s  [%s]" % [w.type_label().to_upper(), pilot_str],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
			ry += 18.0
		for i: int in reserve:
			var w: WingData = GameManager.wings[i]
			var pilot_str := w.pilot.callsign if w.pilot else "???"
			draw_string(font, Vector2(rx + 12, ry + 13),
				"⚓ %s  [%s]  RESERVE" % [w.type_label().to_upper(), pilot_str],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_WARN)
			ry += 18.0

	ry += 8.0

	# Mission-specific wing recommendation
	var tip := _mission_tip()
	if tip != "":
		_draw_kv_band(rx + 8, ry + 4, RIGHT_W - 16, "MISSION NOTES")
		ry += 24.0
		var words := tip.split(" ")
		var line  := ""
		for word: String in words:
			if (line + word).length() > 46:
				draw_string(font, Vector2(rx + 12, ry),
					line.strip_edges(), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
				ry += 14.0
				line = word + " "
			else:
				line += word + " "
		if line.strip_edges() != "":
			draw_string(font, Vector2(rx + 12, ry),
				line.strip_edges(), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)


func _draw_upgrade_panel(font: Font, rx: float, ry: float) -> void:
	# Ported from UpgradeScreen — current vs next class, deltas, accept button.
	var cur_cls: int = int(GameManager.carrier_class)
	var nxt_cls: int = clampi(cur_cls + 1, 0, 2)
	var cur: Dictionary = GameManager.CARRIER_STATS.get(cur_cls, {})
	var nxt: Dictionary = GameManager.CARRIER_STATS.get(nxt_cls, {})

	# Banner head
	draw_string(font, Vector2(rx + 12, ry + 14),
		"CARRIER TRANSFER AUTHORIZED",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_WARN)
	draw_string(font, Vector2(rx + 12, ry + 28),
		"Missions completed: %d" % GameManager.missions_succeeded,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
	ry += 42.0

	# Two columns: CURRENT | NEW — laid out side-by-side
	var col_w := (RIGHT_W - 36.0) * 0.5
	var col_h := 240.0
	var lx := rx + 12.0
	var rx2 := lx + col_w + 12.0
	_draw_upgrade_class_card(font, lx, ry, col_w, col_h, cur_cls, cur, false)
	_draw_upgrade_class_card(font, rx2, ry, col_w, col_h, nxt_cls, nxt, true)

	# Center arrow between cards
	var ax := rx + RIGHT_W * 0.5
	var ay := ry + col_h * 0.5
	var pulse_x: float = float(abs(sin(_pulse * 1.3))) * 4.0
	draw_line(Vector2(ax - 8 + pulse_x, ay), Vector2(ax + 8 + pulse_x, ay), C_WARN, 2.0)
	draw_line(Vector2(ax + 2 + pulse_x, ay - 5), Vector2(ax + 8 + pulse_x, ay), C_WARN, 2.0)
	draw_line(Vector2(ax + 2 + pulse_x, ay + 5), Vector2(ax + 8 + pulse_x, ay), C_WARN, 2.0)

	ry += col_h + 18.0

	# Stat deltas
	_draw_upgrade_delta_row(font, rx + 12, ry,
		"BAY SLOTS", "%d" % int(cur.get("bays", 0)),
		"%d" % int(nxt.get("bays", 0)),
		"+%d" % int(nxt.get("bays", 0) - cur.get("bays", 0)))
	ry += 22.0
	_draw_upgrade_delta_row(font, rx + 12, ry,
		"ATK POWER", "%.0f%%" % (float(cur.get("attack", 0.0)) * 100.0),
		"%.0f%%" % (float(nxt.get("attack", 0.0)) * 100.0),
		"+%.0f%%" % ((float(nxt.get("attack", 0.0)) - float(cur.get("attack", 0.0))) * 100.0))
	ry += 22.0
	_draw_upgrade_delta_row(font, rx + 12, ry,
		"DEFENSE", "%.0f%%" % (float(cur.get("defense", 0.0)) * 100.0),
		"%.0f%%" % (float(nxt.get("defense", 0.0)) * 100.0),
		"+%.0f%%" % ((float(nxt.get("defense", 0.0)) - float(cur.get("defense", 0.0))) * 100.0))
	ry += 28.0

	# Hint
	draw_string(font, Vector2(rx + 12, ry),
		"New bay slots can be filled at base after launch.",
		HORIZONTAL_ALIGNMENT_LEFT, int(RIGHT_W - 24), 9, C_DIM)
	ry += 22.0

	# ACCEPT TRANSFER button — pulsing accent border per UpgradeScreen original
	_upgrade_accept_btn = Rect2(rx + 12, ry + 4, RIGHT_W - 24, 40)
	var bg := Color(0.10, 0.38, 0.22) if _upgrade_accept_hover \
		else Color(0.06, 0.22, 0.14)
	draw_rect(_upgrade_accept_btn, bg)
	var bdr_a: float = 0.65 + float(abs(sin(_pulse))) * 0.35
	draw_rect(_upgrade_accept_btn,
		Color(C_BTN_BDR.r, C_BTN_BDR.g, C_BTN_BDR.b, bdr_a), false, 1.5)
	var lbl := "[ ACCEPT TRANSFER ]"
	var lbl_w: float = font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	draw_string(font,
		Vector2(_upgrade_accept_btn.position.x + (_upgrade_accept_btn.size.x - lbl_w) * 0.5,
			_upgrade_accept_btn.position.y + 27),
		lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_BTN_TXT)


func _draw_upgrade_class_card(font: Font, x: float, y: float, w: float, h: float,
		cls: int, stats: Dictionary, is_new: bool) -> void:
	var col       := C_ACCENT if is_new else C_DIM
	var label_col := C_ACCENT if is_new else C_TEXT
	var pulse_a: float = float(abs(sin(_pulse))) * 0.08 if is_new else 0.0

	draw_rect(Rect2(x, y, w, h), Color(col.r, col.g, col.b, 0.05))
	draw_rect(Rect2(x, y, w, h),
		Color(col.r, col.g, col.b, 0.30 + pulse_a), false, 1.2)

	var tag := "[ NEW ]" if is_new else "[ CURRENT ]"
	draw_string(font, Vector2(x + 8, y + 18), tag,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, col)

	var class_name_str: String = CARRIER_LABEL[cls] if cls < CARRIER_LABEL.size() else ""
	draw_string(font, Vector2(x + 8, y + 40), class_name_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, label_col)
	draw_line(Vector2(x + 8, y + 52), Vector2(x + w - 8, y + 52), C_BORDER, 1.0)

	# Carrier silhouette (centered in card)
	_draw_loadout_carrier_blip(x + w * 0.5, y + 110.0, cls, col)

	# Stats list
	var sy := y + 168.0
	var rows := [
		["BAY SLOTS", "%d" % int(stats.get("bays", 0))],
		["ATK", "%.0f%%" % (float(stats.get("attack", 0.0)) * 100.0)],
		["DEF", "%.0f%%" % (float(stats.get("defense", 0.0)) * 100.0)],
	]
	for row in rows:
		draw_string(font, Vector2(x + 8, sy + 12),
			row[0] + ":", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		draw_string(font, Vector2(x + 80, sy + 12),
			row[1], HORIZONTAL_ALIGNMENT_LEFT, -1, 11, label_col)
		sy += 18


func _draw_upgrade_delta_row(font: Font, x: float, y: float,
		label: String, cur_str: String, nxt_str: String, delta_str: String) -> void:
	draw_string(font, Vector2(x, y + 14), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	draw_string(font, Vector2(x + 110, y + 14), cur_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_TEXT)
	draw_string(font, Vector2(x + 180, y + 14), "→",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_DIM)
	draw_string(font, Vector2(x + 200, y + 14), nxt_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)
	draw_string(font, Vector2(x + 290, y + 14), delta_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_GOOD)


# Mini carrier silhouette for the upgrade-card preview.
func _draw_loadout_carrier_blip(cx: float, cy: float, cls: int, col: Color) -> void:
	match cls:
		0:
			var sz := 24.0
			draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz),
				Color(col.r, col.g, col.b, 0.18))
			draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz), col, false, 1.6)
			draw_line(Vector2(cx - sz * 0.4, cy), Vector2(cx + sz * 0.4, cy), col, 1.2)
			draw_line(Vector2(cx, cy - sz * 0.4), Vector2(cx, cy + sz * 0.4), col, 1.2)
		1:
			var sz := 30.0
			draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz),
				Color(col.r, col.g, col.b, 0.18))
			draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz), col, false, 1.8)
			var sz2 := sz * 0.55
			draw_rect(Rect2(cx - sz2 * 0.5, cy - sz2 * 0.5, sz2, sz2),
				col.darkened(0.35), false, 1.0)
			draw_line(Vector2(cx - sz * 0.45, cy), Vector2(cx + sz * 0.45, cy), col, 1.2)
			draw_line(Vector2(cx, cy - sz * 0.45), Vector2(cx, cy + sz * 0.45), col, 1.2)
		2:
			var sz := 36.0
			draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz),
				Color(col.r, col.g, col.b, 0.18))
			draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz), col, false, 2.0)
			draw_arc(Vector2(cx, cy), sz * 0.65, 0.0, TAU, 32,
				Color(col.r, col.g, col.b, 0.45), 1.0)
			draw_arc(Vector2(cx, cy), 8.0, 0.0, TAU, 16, col, 1.4)
			draw_line(Vector2(cx - sz * 0.48, cy), Vector2(cx + sz * 0.48, cy), col, 1.4)
			draw_line(Vector2(cx, cy - sz * 0.48), Vector2(cx, cy + sz * 0.48), col, 1.4)


func _draw_shop_panel(font: Font, rx: float, ry: float) -> void:
	_buy_btn_rects.clear()
	_refit_btn_rects.clear()
	var bays_total    := GameManager.carrier_bay_count()
	var bays_free     := bays_total - _bays_used()
	var escorts_total := GameManager.carrier_escort_count()
	var escorts_free  := escorts_total - _escorts_used()

	# kv-band header
	_draw_kv_band(rx + 6, ry + 4, RIGHT_W - 12, "WING SHOP")
	ry += 24.0
	# kv-rows for score + free bays + free escort slots
	_draw_kv_row(rx + 6, ry, RIGHT_W - 12, "SCORE",
		"%d PTS" % GameManager.score, C_ACCENT)
	ry += 16.0
	_draw_kv_row(rx + 6, ry, RIGHT_W - 12, "FREE BAYS",
		"%d / %d" % [bays_free, bays_total],
		C_WARN if bays_free == 0 else C_TEXT)
	ry += 16.0
	_draw_kv_row(rx + 6, ry, RIGHT_W - 12, "FREE ESCORTS",
		"%d / %d" % [escorts_free, escorts_total],
		C_WARN if escorts_free == 0 else C_TEXT)
	ry += 22.0

	# REFIT & UPGRADES — per-wing maintenance buys (refill, model, +cap, pilot)
	_draw_kv_band(rx + 6, ry + 4, RIGHT_W - 12, "REFIT & UPGRADES")
	ry += 22.0
	var refit_items := _build_refit_items()
	const REFIT_ROW_H := 26.0
	const REFIT_MAX_ROWS := 6
	if refit_items.is_empty():
		draw_string(font, Vector2(rx + 12, ry + 14),
			"// NO UPGRADES AVAILABLE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		ry += 22.0
	else:
		var shown: int = mini(refit_items.size(), REFIT_MAX_ROWS)
		for i in shown:
			var item: Dictionary = refit_items[i]
			var cost: int  = item["cost"]
			var afford     := GameManager.score >= cost
			var hovered    := _refit_hover == i
			var rrow := Rect2(rx + 6, ry, RIGHT_W - 12, REFIT_ROW_H - 2)
			var rbg: Color
			var rbdr: Color
			if hovered and afford:
				rbg  = Color(0.10, 0.38, 0.22, 0.22); rbdr = C_ACCENT
			elif afford:
				rbg  = Color(0.04, 0.08, 0.06, 0.85); rbdr = C_BORDER
			else:
				rbg  = Color(0.03, 0.05, 0.04, 0.7)
				rbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.35)
			draw_rect(rrow, rbg)
			draw_rect(rrow, rbdr, false, 0.8)
			if hovered and afford:
				draw_rect(Rect2(rrow.position.x, rrow.position.y, 2.0, rrow.size.y),
					C_ACCENT)
			var ttxt := C_TEXT if afford else C_DIM
			draw_string(font, Vector2(rx + 12, ry + 16),
				str(item["label"]), HORIZONTAL_ALIGNMENT_LEFT,
				int(RIGHT_W - 110), 10, ttxt)
			var cost_str := "%d" % cost
			var cost_col := C_ACCENT if afford else C_DIM
			var cs_size := font.get_string_size(cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
			draw_string(font, Vector2(rx + RIGHT_W - 38 - cs_size.x, ry + 17),
				cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, cost_col)
			draw_string(font, Vector2(rx + RIGHT_W - 36, ry + 17),
				"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
			_refit_btn_rects.append({"rect": rrow, "item": item})
			ry += REFIT_ROW_H
		if refit_items.size() > shown:
			draw_string(font, Vector2(rx + 12, ry + 12),
				"// +%d more" % (refit_items.size() - shown),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
			ry += 14.0
		ry += 6.0

	# PURCHASE WINGS header — separates refit list from new-wing cards
	_draw_kv_band(rx + 6, ry + 4, RIGHT_W - 12, "PURCHASE WINGS")
	ry += 22.0

	# Visible scroll viewport spans from here down to the panel bottom edge.
	const SHOP_ROW_H := 72.0
	var panel_bottom: float = LIST_Y + (720.0 - TITLE_H - BOTTOM_H - 8.0)
	var view_top:     float = ry
	var view_h:       float = panel_bottom - view_top
	_shop_visible_rect = Rect2(rx, view_top, RIGHT_W, view_h)

	var content_h: float = SHOP_ROW_H * float(WING_COSTS.size())
	# Snap max scroll to a row boundary so the bottom row lands flush at the
	# bottom of the viewport when scrolled all the way down.
	var visible_rows: int = int(floor(view_h / SHOP_ROW_H))
	var hidden_rows:  int = maxi(0, WING_COSTS.size() - visible_rows)
	_shop_max_scroll = float(hidden_rows) * SHOP_ROW_H
	_shop_scroll = clampf(_shop_scroll, 0.0, _shop_max_scroll)

	# One row per wing type, offset by scroll
	var row_idx := 0
	for wtype: int in WING_COSTS:
		var row_y: float = view_top + float(row_idx) * SHOP_ROW_H - _shop_scroll
		row_idx += 1

		var cost: int  = WING_COSTS[wtype]
		var is_cap     := WingData.ESCORT_SLOTS.has(wtype)
		var slots: int = WingData.ESCORT_SLOTS.get(wtype, 0) if is_cap \
			else WingData.BAY_SLOTS.get(wtype, 1)
		var min_class: int = WING_MIN_CLASS.get(wtype, 0)
		var class_ok   := int(GameManager.carrier_class) >= min_class
		var can_afford := GameManager.score >= cost
		var has_bays   := (escorts_free >= slots) if is_cap else (bays_free >= slots)
		var can_buy    := can_afford and has_bays and class_ok

		# Only render rows fully inside the viewport. Scroll step is one row,
		# so partial rows never appear.
		if row_y < view_top - 0.5 or row_y + SHOP_ROW_H - 4.0 > panel_bottom + 0.5:
			continue
		var fully_visible := true

		var row := Rect2(rx + 6, row_y, RIGHT_W - 12, SHOP_ROW_H - 4)
		var is_hov := _buy_hover == wtype

		# shop-item card chrome — subtle by default, accent on hover when buyable
		var rbg: Color
		var rbdr: Color
		if is_hov and can_buy:
			rbg  = Color(0.10, 0.38, 0.22, 0.22)
			rbdr = C_ACCENT
		elif can_buy:
			rbg  = Color(0.04, 0.08, 0.06, 0.85)
			rbdr = C_BORDER
		else:
			rbg  = Color(0.03, 0.05, 0.04, 0.7)
			rbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.35)
		draw_rect(row, rbg)
		draw_rect(row, rbdr, false, 0.8)
		# left accent stripe when hovered+buyable
		if is_hov and can_buy:
			draw_rect(Rect2(row.position.x, row.position.y, 2.0, row.size.y), C_ACCENT)

		# Blip icon
		var icon_col := C_ACCENT if can_buy else C_UNAVAIL
		_draw_wing_blip(rx + 22, row_y + SHOP_ROW_H * 0.5 - 2, wtype, icon_col)

		# Name + role
		var txt_col := C_TEXT if can_buy else C_UNAVAIL
		var wname := ""
		match wtype:
			WingData.WingType.SCOUT:         wname = "Scout"
			WingData.WingType.FIGHTER:       wname = "Fighter"
			WingData.WingType.HEAVY_FIGHTER: wname = "Heavy Fighter"
			WingData.WingType.BOMBER:        wname = "Bomber"
			WingData.WingType.GUNSHIP:       wname = "Gunship"
			WingData.WingType.SHUTTLE:       wname = "Shuttle"
			WingData.WingType.RECON:         wname = "Recon"
			WingData.WingType.FRIGATE:       wname = "Frigate"
			WingData.WingType.DESTROYER:     wname = "Destroyer"
			WingData.WingType.CRUISER:       wname = "Cruiser"
		draw_string(font, Vector2(rx + 40, row_y + 18),
			wname.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, txt_col)
		draw_string(font, Vector2(rx + 40, row_y + 32),
			WING_ROLE.get(wtype, ""),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		var slot_unit := "ESCORT" if is_cap else "BAY"
		draw_string(font, Vector2(rx + 40, row_y + 46),
			"%d %s%s" % [slots, slot_unit, "S" if slots > 1 else ""],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

		# Cost — right-aligned, large numeric, tiny PTS suffix
		var cost_col := C_DANGER if not can_afford else (C_WARN if not has_bays else C_ACCENT)
		var cost_str := "%d" % cost
		var cost_size := font.get_string_size(cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 16)
		draw_string(font, Vector2(rx + RIGHT_W - 22 - cost_size.x, row_y + 24),
			cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, cost_col)
		draw_string(font, Vector2(rx + RIGHT_W - 22, row_y + 24),
			"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		# Status / availability message
		var status_msg := ""
		if not class_ok:
			status_msg = "FLEET CARRIER REQ."
		elif not has_bays and can_afford:
			status_msg = "NO ESCORT SPACE" if is_cap else "NO BAY SPACE"
		elif not can_afford:
			status_msg = "%d PTS SHORT" % (cost - GameManager.score)
		if status_msg != "":
			var st_col := C_WARN if (class_ok and has_bays) or not class_ok else C_DANGER
			var st_size := font.get_string_size(status_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 8)
			draw_string(font, Vector2(rx + RIGHT_W - 18 - st_size.x, row_y + 40),
				status_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, st_col)

		# BUY action — whole row is the click target; [ BUY ] label echoes state
		if fully_visible and can_buy:
			_buy_btn_rects[wtype] = row
		var btn := Rect2(rx + RIGHT_W - 70, row_y + SHOP_ROW_H - 24, 56, 16)
		var btxt := C_ACCENT if (is_hov and can_buy) else (C_DIM if can_buy else C_UNAVAIL)
		var btn_label := "[ BUY ]" if can_buy else "[ — ]"
		draw_string(font, Vector2(btn.position.x + 6, btn.position.y + 12),
			btn_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, btxt)

	# Scrollbar indicator
	if _shop_max_scroll > 0.0:
		var sb_x: float = rx + RIGHT_W - 5.0
		var sb_track_h: float = view_h
		draw_rect(Rect2(sb_x, view_top, 3.0, sb_track_h), Color(0.06, 0.10, 0.07))
		var thumb_h: float = maxf(20.0, sb_track_h * (view_h / content_h))
		var thumb_y: float = view_top + (sb_track_h - thumb_h) * (_shop_scroll / _shop_max_scroll)
		draw_rect(Rect2(sb_x, thumb_y, 3.0, thumb_h), C_ACCENT)


func _draw_bottom_bar(font: Font) -> void:
	var by := 720.0 - BOTTOM_H
	draw_rect(Rect2(0, by, 1280, BOTTOM_H), Color(0.03, 0.05, 0.04, 0.95))
	draw_line(Vector2(0, by), Vector2(1280, by), C_BORDER, 1.0)

	# BACK button
	_btn_back = Rect2(24, by + 8, 160, 40)
	draw_rect(_btn_back, C_BTN_HOV if _back_hover else C_BTN_IDLE)
	draw_rect(_btn_back, C_BTN_BDR, false, 1.0)
	draw_string(font, Vector2(54, by + 33), "◄ BACK",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_BTN_TXT)

	# LAUNCH button (only active when ≥ 1 wing deployed)
	var can_launch := not (GameManager.deployed_wing_indices.is_empty() \
		and GameManager.reserve_wing_indices.is_empty())
	_btn_launch = Rect2(400, by + 6, 480, 44)
	var lbg  := C_LCH_HOV if (_launch_hover and can_launch) else C_LCH_IDLE
	var lbdr := C_LCH_BDR if can_launch else C_BORDER
	var ltxt := C_LCH_TXT if can_launch else C_DIM
	if can_launch:
		var pa: float = 0.65 + float(abs(sin(_pulse))) * 0.35
		lbdr = Color(C_LCH_BDR.r, C_LCH_BDR.g, C_LCH_BDR.b, pa)
	draw_rect(_btn_launch, lbg)
	draw_rect(_btn_launch, lbdr, false, 1.5)
	var lbl := "[ LAUNCH MISSION ]" if can_launch else "[ SELECT AT LEAST ONE WING ]"
	var lbl_w: float = font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	var lx: float = _btn_launch.position.x + (_btn_launch.size.x - lbl_w) * 0.5
	draw_string(font, Vector2(lx, by + 31), lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, ltxt)


# ---------------------------------------------------------------------------
# Wing blip icon (miniature, matches radar aesthetic)
# ---------------------------------------------------------------------------

func _draw_wing_blip(cx: float, cy: float, wtype: WingData.WingType,
		col: Color) -> void:
	match wtype:
		WingData.WingType.SCOUT:
			draw_circle(Vector2(cx, cy), 3.5, col)
			draw_line(Vector2(cx, cy), Vector2(cx - 10, cy + 3),
				Color(col.r, col.g, col.b, 0.5), 0.8)
		WingData.WingType.FIGHTER:
			var pts := PackedVector2Array([
				Vector2(cx + 8, cy),
				Vector2(cx - 6, cy - 5),
				Vector2(cx - 6, cy + 5),
			])
			draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.25))
			draw_polyline(pts + PackedVector2Array([pts[0]]), col, 1.0)
		WingData.WingType.HEAVY_FIGHTER:
			var pts := PackedVector2Array([
				Vector2(cx + 9, cy),
				Vector2(cx - 5, cy - 6),
				Vector2(cx - 5, cy + 6),
			])
			draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.25))
			draw_polyline(pts + PackedVector2Array([pts[0]]), col, 1.2)
			draw_line(Vector2(cx - 2, cy - 6), Vector2(cx - 2, cy - 11), col, 0.8)
			draw_line(Vector2(cx - 2, cy + 6), Vector2(cx - 2, cy + 11), col, 0.8)
		WingData.WingType.BOMBER:
			var pts := PackedVector2Array([
				Vector2(cx + 7, cy),
				Vector2(cx - 4, cy - 8),
				Vector2(cx - 7, cy - 4),
				Vector2(cx - 7, cy + 4),
				Vector2(cx - 4, cy + 8),
			])
			draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.25))
			draw_polyline(pts + PackedVector2Array([pts[0]]), col, 1.2)
		WingData.WingType.GUNSHIP:
			draw_rect(Rect2(cx - 7, cy - 7, 14, 14),
				Color(col.r, col.g, col.b, 0.18))
			draw_rect(Rect2(cx - 7, cy - 7, 14, 14), col, false, 1.2)
			draw_line(Vector2(cx - 7, cy), Vector2(cx - 11, cy), col, 0.8)
			draw_line(Vector2(cx + 7, cy), Vector2(cx + 11, cy), col, 0.8)
		WingData.WingType.SHUTTLE:
			var r := 7.0
			draw_arc(Vector2(cx, cy), r, 0.0, PI, 16, col, 1.2)
			draw_line(Vector2(cx - r, cy), Vector2(cx + r, cy), col, 1.0)
		WingData.WingType.RECON:
			draw_circle(Vector2(cx, cy), 2.5, col)
			draw_line(Vector2(cx - 9, cy), Vector2(cx + 9, cy), col, 0.9)
			draw_line(Vector2(cx, cy - 9), Vector2(cx, cy + 9), col, 0.9)
		WingData.WingType.FRIGATE:
			var pts := PackedVector2Array([
				Vector2(cx + 11, cy), Vector2(cx, cy - 5),
				Vector2(cx - 7, cy), Vector2(cx, cy + 5),
			])
			draw_colored_polygon(pts, Color(col.r, col.g, col.b, 0.2))
			draw_polyline(pts + PackedVector2Array([pts[0]]), col, 1.2)
		WingData.WingType.DESTROYER:
			draw_rect(Rect2(cx - 8, cy - 5, 16, 10),
				Color(col.r, col.g, col.b, 0.2))
			draw_rect(Rect2(cx - 8, cy - 5, 16, 10), col, false, 1.2)
		WingData.WingType.CRUISER:
			draw_rect(Rect2(cx - 10, cy - 8, 20, 16),
				Color(col.r, col.g, col.b, 0.2))
			draw_rect(Rect2(cx - 10, cy - 8, 20, 16), col, false, 1.5)
			draw_line(Vector2(cx - 10, cy), Vector2(cx + 10, cy), col, 1.0)


# ---------------------------------------------------------------------------
# Input
# ---------------------------------------------------------------------------

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var p: Vector2 = event.position
		var prev_lh := _launch_hover
		var prev_bh := _back_hover
		var prev_bh2 := _buy_hover
		var prev_uh := _upgrade_accept_hover
		_launch_hover = _btn_launch.has_point(p)
		_back_hover   = _btn_back.has_point(p)
		_upgrade_accept_hover = _upgrade_mode \
			and _upgrade_accept_btn.has_point(p)
		_buy_hover = -1
		for wtype: int in _buy_btn_rects:
			if (_buy_btn_rects[wtype] as Rect2).has_point(p):
				_buy_hover = wtype
				break
		var prev_rh := _refit_hover
		_refit_hover = -1
		for ri in _refit_btn_rects.size():
			if ((_refit_btn_rects[ri] as Dictionary)["rect"] as Rect2).has_point(p):
				_refit_hover = ri
				break
		if prev_lh != _launch_hover or prev_bh != _back_hover \
				or prev_bh2 != _buy_hover or prev_uh != _upgrade_accept_hover \
				or prev_rh != _refit_hover:
			queue_redraw()

	if event is InputEventMouseButton and event.pressed and _shop_mode \
			and _shop_visible_rect.has_point(event.position):
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_shop_scroll = maxf(0.0, _shop_scroll - 72.0)
			queue_redraw()
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_shop_scroll = minf(_shop_max_scroll, _shop_scroll + 72.0)
			queue_redraw()
			return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var p: Vector2 = event.position
		var can_launch := not (GameManager.deployed_wing_indices.is_empty() \
			and GameManager.reserve_wing_indices.is_empty())
		if _btn_launch.has_point(p) and can_launch:
			get_node("/root/Main").go_to(GameManager.State.JUMP)
		elif _btn_back.has_point(p):
			get_node("/root/Main").go_to(GameManager.State.BRIEFING)
		elif _upgrade_mode and _upgrade_accept_btn.has_point(p):
			GameManager.upgrade_carrier()
			_upgrade_mode = false
			queue_redraw()
		elif _tab_loadout.has_point(p):
			_shop_mode = false
			_upgrade_mode = false
			queue_redraw()
		elif _tab_shop.has_point(p):
			_shop_mode = true
			_upgrade_mode = false
			queue_redraw()
		elif GameManager.can_upgrade_carrier() and _tab_upgrade.has_point(p):
			_upgrade_mode = true
			_shop_mode = false
			queue_redraw()
		elif _upgrade_mode:
			pass   # clicks inside upgrade panel handled above
		elif _shop_mode:
			_handle_shop_click(p)
		else:
			_handle_row_click(p)


func _handle_row_click(p: Vector2) -> void:
	for wing_idx: int in _row_rects:
		if not _row_rects[wing_idx].has_point(p):
			continue
		var w: WingData = GameManager.wings[wing_idx]
		if not w.is_operational():
			return
		var deployed := GameManager.deployed_wing_indices
		var reserve  := GameManager.reserve_wing_indices
		# Cycle: STANDBY → DEPLOY → RESERVE → STANDBY
		if deployed.has(wing_idx):
			# DEPLOY → RESERVE
			deployed.erase(wing_idx)
			reserve.append(wing_idx)
		elif reserve.has(wing_idx):
			# RESERVE → STANDBY
			reserve.erase(wing_idx)
		else:
			# STANDBY → DEPLOY (only if bay/escort budget permits)
			if w.is_capital():
				if _escorts_used() + w.escort_slots_used() <= GameManager.carrier_escort_count():
					deployed.append(wing_idx)
			else:
				if _bays_used() + w.bay_slots_used() <= GameManager.carrier_bay_count():
					deployed.append(wing_idx)
		queue_redraw()
		return


func _handle_shop_click(p: Vector2) -> void:
	# Refit rows take priority — they sit above the wing-purchase scroll area.
	for ri in _refit_btn_rects.size():
		var entry: Dictionary = _refit_btn_rects[ri]
		if (entry["rect"] as Rect2).has_point(p):
			_apply_refit(entry["item"] as Dictionary)
			return
	for wtype: int in _buy_btn_rects:
		if not (_buy_btn_rects[wtype] as Rect2).has_point(p):
			continue
		var cost: int  = WING_COSTS.get(wtype, 999)
		var is_cap     := WingData.ESCORT_SLOTS.has(wtype)
		var slots: int = WingData.ESCORT_SLOTS.get(wtype, 0) if is_cap \
			else WingData.BAY_SLOTS.get(wtype, 1)
		if GameManager.score < cost:
			return
		if is_cap:
			if GameManager.carrier_escort_count() - _escorts_used() < slots:
				return
		else:
			if GameManager.carrier_bay_count() - _bays_used() < slots:
				return
		_buy_wing(wtype, cost)
		queue_redraw()
		return


func _buy_wing(wtype: int, cost: int) -> void:
	GameManager.score -= cost

	var is_cap := WingData.ESCORT_SLOTS.has(wtype)
	# Find the next free bay/escort index (independent sequences)
	var used_idx: Dictionary = {}
	for w: WingData in GameManager.wings:
		if w.is_capital() == is_cap:
			var span: int = w.escort_slots_used() if is_cap else w.bay_slots_used()
			for b in maxi(span, 1):
				used_idx[w.bay_index + b] = true
	var idx_cursor := 0
	while used_idx.has(idx_cursor):
		idx_cursor += 1

	var w := WingData.new()
	w.wing_type   = wtype as WingData.WingType
	w.bay_index   = idx_cursor
	var range_arr: Array = WingData.STARTING_CRAFT.get(wtype, [2, 3])
	var cnt: int = randi_range(range_arr[0], range_arr[1])
	w.craft_count = cnt
	w.max_craft   = cnt
	w.model_variant = 0

	# Fresh pilot
	var used_names: Dictionary = {}
	var used_cs:    Dictionary = {}
	for ow: WingData in GameManager.wings:
		if ow.pilot:
			used_names[ow.pilot.pilot_name] = true
			used_cs[ow.pilot.callsign]      = true
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	w.pilot = GameManager._new_pilot(rng, used_names, used_cs)

	GameManager.wings.append(w)

	# Auto-deploy if budget allows
	var new_idx := GameManager.wings.size() - 1
	if w.is_capital():
		if _escorts_used() + w.escort_slots_used() <= GameManager.carrier_escort_count():
			GameManager.deployed_wing_indices.append(new_idx)
	else:
		if _bays_used() + w.bay_slots_used() <= GameManager.carrier_bay_count():
			GameManager.deployed_wing_indices.append(new_idx)

	print("[Loadout] Bought %s wing for %d pts." % [w.type_label(), cost])


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _build_refit_items() -> Array:
	# One row per available refit action — refill missing craft, restore model
	# variant, raise max-craft cap, replace KIA pilot.
	var items: Array = []
	for i in GameManager.wings.size():
		var w: WingData = GameManager.wings[i]
		# Refill craft (cost scales with missing count)
		if w.craft_count < w.max_craft:
			var missing: int = w.max_craft - w.craft_count
			items.append({
				"kind": "refill", "wing_idx": i,
				"label": "[%s] Refill %d→%d craft" % [
					w.type_label(), w.craft_count, w.max_craft],
				"cost": COST_REFILL_PER_CRAFT * missing,
			})
		# Model upgrade
		if w.model_variant > 0:
			var mc: int = COST_MODEL_OUT_TO_CUR if w.model_variant == 1 \
				else COST_MODEL_OBS_TO_OUT
			var to_lbl: String = "Current" if w.model_variant == 1 else "Outdated"
			items.append({
				"kind": "model", "wing_idx": i,
				"label": "[%s] Model: %s → %s" % [
					w.type_label(), w.model_label(), to_lbl],
				"cost": mc,
			})
		# +1 max_craft cap (bounded by STARTING_CRAFT max)
		var cap: int = WingData.STARTING_CRAFT[w.wing_type][1]
		if w.max_craft < cap:
			items.append({
				"kind": "cap", "wing_idx": i,
				"label": "[%s] +1 max craft (%d/%d)" % [
					w.type_label(), w.max_craft, cap],
				"cost": COST_CRAFT_ADD,
			})
		# Replacement pilot
		if w.pilot == null:
			items.append({
				"kind": "pilot", "wing_idx": i,
				"label": "[%s] Assign replacement pilot" % w.type_label(),
				"cost": COST_PILOT_REPLACE,
			})
	return items


func _apply_refit(item: Dictionary) -> void:
	var cost: int = item["cost"]
	if GameManager.score < cost:
		return
	var idx: int = item["wing_idx"]
	if idx < 0 or idx >= GameManager.wings.size():
		return
	GameManager.score -= cost
	var w: WingData = GameManager.wings[idx]
	match str(item["kind"]):
		"refill":
			w.craft_count = w.max_craft
		"model":
			w.model_variant = maxi(0, w.model_variant - 1)
		"cap":
			w.max_craft  += 1
			w.craft_count = mini(w.craft_count + 1, w.max_craft)
		"pilot":
			var used_names: Dictionary = {}
			var used_cs:    Dictionary = {}
			for ow: WingData in GameManager.wings:
				if ow.pilot:
					used_names[ow.pilot.pilot_name] = true
					used_cs[ow.pilot.callsign]      = true
			var rng := RandomNumberGenerator.new()
			rng.randomize()
			w.pilot = GameManager._new_pilot(rng, used_names, used_cs)
	queue_redraw()


func _bays_used() -> int:
	var total := 0
	for i: int in GameManager.deployed_wing_indices:
		total += (GameManager.wings[i] as WingData).bay_slots_used()
	for i: int in GameManager.reserve_wing_indices:
		total += (GameManager.wings[i] as WingData).bay_slots_used()
	return total


func _escorts_used() -> int:
	var total := 0
	for i: int in GameManager.deployed_wing_indices:
		total += (GameManager.wings[i] as WingData).escort_slots_used()
	for i: int in GameManager.reserve_wing_indices:
		total += (GameManager.wings[i] as WingData).escort_slots_used()
	return total


func _craft_col(pct: float) -> Color:
	if pct >= 0.66:
		return C_GOOD
	if pct >= 0.33:
		return C_WARN
	return C_DANGER


# kv-band per SPRITES.md §14 — uppercase header strip used as a section divider.
func _draw_kv_band(x: float, y: float, w: float, label: String,
		text_col: Color = C_ACCENT) -> void:
	UIChrome.draw_kv_band(self, x, y, w, label, text_col)


# bay-pill per SPRITES.md §14 — tick markers indicate budget usage at a glance.
func _draw_bay_pill(x: float, y: float, used: int, total: int,
		col: Color) -> void:
	var pill_w := 92.0 + float(total) * 7.0
	var pill_h := 18.0
	# Pill body: rounded-ish via slim accent border on a dim-fill rect
	draw_rect(Rect2(x, y, pill_w, pill_h), Color(0.06, 0.22, 0.12, 0.40))
	draw_rect(Rect2(x, y, pill_w, pill_h), col, false, 1.0)
	# Label
	var label := "BAYS %d/%d" % [used, total]
	draw_string(ThemeDB.fallback_font, Vector2(x + 8, y + 13),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, col)
	# Ticks: 5×5 squares, filled = used, hollow grid-bordered = free
	var tx := x + 78.0
	var ty := y + 6.0
	for i in total:
		var rect := Rect2(tx, ty, 5.0, 5.0)
		if i < used:
			draw_rect(rect, col)
		else:
			draw_rect(rect, C_BORDER, false, 1.0)
		tx += 7.0


# kv-row per SPRITES.md §14 — dim key on left, body value on right of width w.
func _draw_kv_row(x: float, y: float, w: float, key: String, value: String,
		v_col: Color = C_TEXT) -> void:
	var font := ThemeDB.fallback_font
	draw_string(font, Vector2(x + 12, y + 13),
		key.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	var v_w := font.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
	draw_string(font, Vector2(x + w - v_w - 12, y + 13),
		value, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, v_col)


func _mission_tip() -> String:
	if _mission == null:
		return ""
	match _mission.mission_type:
		MissionData.MissionType.CARRIER_STRIKE:
			return "Enemy carrier present. Bring Bombers for torpedo runs. " \
				+ "Fighters protect against escort wings."
		MissionData.MissionType.STRIKE:
			return "Cruiser in system. Bombers and Heavy Fighters recommended. " \
				+ "Watch for destroyer screens."
		MissionData.MissionType.SWEEP:
			return "Destroyer screen blocking advance. Fighters and " \
				+ "Heavy Fighters clear the lane efficiently."
		MissionData.MissionType.DEFEND:
			return "Defensive engagement. Gunships for area denial. " \
				+ "Fighters intercept incoming strikes."
		MissionData.MissionType.INTERCEPT:
			return "Frigate raid in progress. Fast Fighters and Scouts " \
				+ "to run down stealth contacts."
		MissionData.MissionType.ESCORT_RESUPPLY:
			return "Protect the supply convoy. Shuttle for utility support. " \
				+ "Fighters on escort duty."
		MissionData.MissionType.RECON:
			return "Intelligence gathering. Scouts to sweep the sector. " \
				+ "Light escort for protection."
	return ""
