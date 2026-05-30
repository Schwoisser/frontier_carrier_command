extends Node2D

const UIChrome = preload("res://scripts/ui/UIChrome.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")

# Emitted when the player leaves this screen.  `launched == true` means the
# LAUNCH button was pressed (commit the loadout); `false` means BACK (cancel).
# When hosted as a TacticalView overlay (Part 7) the host listens for this and
# tears the overlay down; the legacy linear scene flow used Main.go_to instead.
signal closed(launched: bool)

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
const C_UNAVAIL   := Color(0.20, 0.24, 0.22)
const C_BTN_IDLE  := Color(0.06, 0.22, 0.14)
const C_BTN_HOV   := Color(0.10, 0.38, 0.22)
const C_BTN_BDR   := Color(0.22, 0.88, 0.48)
const C_BTN_TXT   := Color(0.28, 1.00, 0.55)
const C_LCH_IDLE  := Color(0.14, 0.10, 0.03)
const C_LCH_HOV   := Color(0.38, 0.26, 0.06)
const C_LCH_BDR   := Color(0.92, 0.82, 0.12)
const C_LCH_TXT   := Color(1.00, 0.92, 0.28)
# ── Session-2 design-system additions (elevation fills + intel cyan) ──
const C_PANEL    := Color(0.039, 0.086, 0.125)   # base panel fill (tier 1)
const C_PANEL_HI := Color(0.071, 0.133, 0.184)   # raised / selected fill (tier 2)
const C_INTEL    := Color(0.310, 0.769, 0.878)   # purchase / scan / info cyan
const C_STEEL    := Color(0.23, 0.31, 0.28)      # standby state-rail (neutral)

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
	WingData.WingType.RECON:         300,
	WingData.WingType.FRIGATE:       700,
	WingData.WingType.DESTROYER:    1100,
	WingData.WingType.CRUISER:      2000,
}

# Refit / upgrade costs (point spend per wing — moved here from DebriefScreen)
const COST_REFILL_PER_CRAFT := 60     # per missing craft when refilling a wing
const COST_MODEL_OBS_TO_OUT := 120    # obsolete → outdated
const COST_MODEL_OUT_TO_CUR := 200    # outdated → current
const COST_PILOT_REPLACE    :=  80    # new pilot for empty slot
const COST_CAPTAIN_REPLACE  := 200    # senior officer for empty capital slot

# Minimum carrier class required to buy (0=any, 1=Fleet+, 2=Super only)
const WING_MIN_CLASS: Dictionary = {
	WingData.WingType.CRUISER: 1,   # Fleet Carrier or better
}

const WING_ROLE: Dictionary = {
	WingData.WingType.SCOUT:         "Sensor scout · reveals stealth",
	WingData.WingType.FIGHTER:       "Anti-fighter · missiles",
	WingData.WingType.HEAVY_FIGHTER: "Dual role · strike+escort",
	WingData.WingType.BOMBER:        "Anti-capital · torpedoes",
	WingData.WingType.GUNSHIP:       "Suppression · area denial",
	WingData.WingType.RECON:         "Stealth strike · cloaked deep-strike infiltrator",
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

# Wing-list scroll state — viewport spans LIST_Y down to the bottom-bar gap.
var _list_scroll:       float = 0.0
var _list_max_scroll:   float = 0.0
var _list_visible_rect: Rect2 = Rect2()

# Refit (per-wing upgrade) row hit-rects in the shop tab
var _refit_btn_rects: Array = []   # [{rect: Rect2, item: Dictionary}]
var _refit_hover:    int    = -1

# Frame mod buy hit-rects in the shop tab
var _mod_btn_rects: Array = []   # [{rect: Rect2, mod_id: String, cost: int}]
var _mod_hover:    int    = -1

# Upgrade-tab state
var _upgrade_accept_btn := Rect2()
var _upgrade_accept_hover := false

var _btn_launch := Rect2()
var _btn_back   := Rect2()
var _launch_hover := false
var _back_hover   := false

# Carrier class display names for the upgrade panel
const CARRIER_LABEL := ["ESCORT CARRIER", "FLEET CARRIER", "SUPERCARRIER"]

# ── Armory sub-screen ─────────────────────────────────────────────────────
# When `_armory_open` is true the screen swaps to a full-page armory view
# editing wing index `_armory_wing_idx`. Snapshots capture the wing/pilot
# state at open; pending arrays are mutated by clicks. APPLY commits +
# deducts pending cost; CANCEL discards.
const Weapons = preload("res://scripts/data/Weapons.gd")

# Slot labels per airframe — parallel to WING_SLOT_CLASS in Weapons.gd.
const ARMORY_HP_LABELS: Dictionary = {
	"SCOUT":         ["Light Cannon",   "Missile Rack"],
	"FIGHTER":       ["Medium Cannon",  "Missile Rack"],
	"HEAVY_FIGHTER": ["Medium Cannon",  "Missile Rack", "Torpedo Bay", "Rear Turret"],
	"BOMBER":        ["Heavy Cannon",   "Torpedo Bay",  "Rear Turret"],
	"GUNSHIP":       ["Turret FL",      "Turret FR",    "Turret RL",   "Turret RR"],
	"RECON":         ["Light Cannon",   "Light Cannon",  "Missile Rack",  "Torpedo Bay"],
	# Capital escorts — labels match WING_SLOT_CLASS order in Weapons.gd
	"FRIGATE":       ["Fore Cannon",    "Aft Cannon",    "Port AA Sponson", "AA Missile Rack"],
	"DESTROYER":     ["Fore Battery",   "Aft Battery",   "Port AA Sponson", "Stbd AA Sponson","Tube 1",    "Tube 2",    "Tube 3",   "Tube 4"],
	"CRUISER":       ["Fore Turret L",  "Fore Turret R", "Bow Turret",      "Port Broadside","Stbd Broadside","Missile Rack 1", "Missile Rack 2"],
}

var _armory_open:           bool  = false
var _armory_wing_idx:       int   = -1
var _armory_selected_slot:  int   = 0
# Pending state — initialized from the wing on open, mutated by clicks.
var _armory_pending_choices: Array = []   # variant id per hardpoint
var _armory_pending_mods:    Array = []   # mod ids on this wing
var _armory_pending_perks:   Array = []   # perk ids on this pilot
# Snapshot — what we revert to on cancel; used to compute pending cost too.
var _armory_snapshot_choices: Array = []
var _armory_snapshot_mods:    Array = []
var _armory_snapshot_perks:   Array = []
var _armory_snapshot_picks:   int   = 0
# Hit-rects rebuilt every frame in _draw_armory.
var _armory_btn_rects:    Dictionary = {}   # wing_idx → Rect2 (in main list)
var _armory_slot_rects:   Array      = []   # [{rect, slot_idx}]
var _armory_var_rects:    Array      = []   # [{rect, slot_idx, variant_id}]
var _armory_mod_rects:    Array      = []   # [{rect, mod_id, equipped}]
var _armory_perk_rects:   Array      = []   # [{rect, perk_id, equipped}]
var _armory_apply_rect:   Rect2      = Rect2()
var _armory_cancel_rect:  Rect2      = Rect2()
var _armory_reset_rect:   Rect2      = Rect2()
var _armory_apply_hover:  bool       = false
var _armory_cancel_hover: bool       = false
var _armory_reset_hover:  bool       = false
# Hover index for ARMORY buttons in the wing list (-1 = none).
var _armory_btn_hover:    int        = -1
# Per-panel scroll state inside the armory sub-screen.
var _armory_slot_scroll:  float = 0.0
var _armory_slot_max:     float = 0.0
var _armory_slot_rect:    Rect2 = Rect2()
var _armory_var_scroll:   float = 0.0
var _armory_var_max:      float = 0.0
var _armory_var_rect:     Rect2 = Rect2()
var _armory_mod_scroll:   float = 0.0
var _armory_mod_max:      float = 0.0
var _armory_mod_rect:     Rect2 = Rect2()
var _armory_perk_scroll:  float = 0.0
var _armory_perk_max:     float = 0.0
var _armory_perk_rect:    Rect2 = Rect2()


func _ready() -> void:
	_mission = GameManager.current_mission
	set_process_input(true)
	# Pre-populate hit-rects so the very first click after the fade-in works
	# even if it arrives before the first _draw pass (otherwise the click
	# would land in an empty rect dictionary and silently no-op).
	_seed_input_rects()


# Compute the same hit-rects that _draw_wing_list and _draw_bottom_bar build,
# but without drawing. Called from _ready so input works on the first frame.
func _seed_input_rects() -> void:
	_armory_btn_rects.clear()
	_row_rects.clear()
	var view_top:    float = LIST_Y
	var view_bottom: float = LIST_Y + (720.0 - TITLE_H - BOTTOM_H - 8.0)
	var ry := view_top
	for i in GameManager.wings.size():
		var w: WingData = GameManager.wings[i]
		if ry + ROW_H - ROW_PAD > view_bottom + 0.5:
			break
		var row := Rect2(LIST_X, ry, LIST_W, ROW_H - ROW_PAD)
		_row_rects[i] = row
		if w.wing_type != WingData.WingType.SHUTTLE \
				and ARMORY_HP_LABELS.has(_wing_type_key(w.wing_type)):
			# Mirror _draw_wing_list: line-2 ARMORY button at row right edge.
			_armory_btn_rects[i] = Rect2(row.position.x + LIST_W - 86.0,
				row.position.y + 33.0, 70, 22)
		ry += ROW_H
	# Bottom-bar buttons (their geometry is constant — match _draw_bottom_bar).
	var by_bb: float = 720.0 - BOTTOM_H
	_btn_back   = Rect2(24, by_bb + 8, 160, 40)
	_btn_launch = Rect2(400, by_bb + 6, 480, 44)


func _process(delta: float) -> void:
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


# ---------------------------------------------------------------------------
# Draw
# ---------------------------------------------------------------------------

func _draw() -> void:
	var font := ThemeDB.fallback_font
	draw_rect(Rect2(0, 0, 1280, 720), C_BG)

	if _armory_open:
		_draw_armory(font)
		return

	_draw_title(font)
	_draw_wing_list(font)
	_draw_right_panel(font)
	_draw_bottom_bar(font)


func _draw_title(font: Font) -> void:
	draw_rect(Rect2(0, 0, 1280, TITLE_H), C_HEADER)
	# At a friendly base (no active mission) this is the carrier hangar / shop;
	# in the legacy linear flow it's the pre-mission loadout screen.
	var title := "MISSION LOADOUT" if _mission else "CARRIER HANGAR"
	draw_string(font, Vector2(14, 23), title,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 16, C_ACCENT)
	if _mission:
		draw_string(font, Vector2(240, 23), "— %s" % _mission.type_label(),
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
	_armory_btn_rects.clear()

	# Draw column header hint
	draw_string(font,
		Vector2(LIST_X + LIST_W - 130, LIST_Y - 4),
		"click to deploy / undeploy",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

	# Scroll viewport: list spans from LIST_Y down to the panel bottom edge
	# (matches the right panel so the two columns end at the same y).
	var view_top:    float = LIST_Y
	var view_bottom: float = LIST_Y + (720.0 - TITLE_H - BOTTOM_H - 8.0)
	var view_h:      float = view_bottom - view_top
	var content_h:   float = float(GameManager.wings.size()) * ROW_H
	# Snap max scroll to a row boundary so rows always land flush, matching the
	# shop panel's behavior (one row per scroll step, no partial rows).
	var visible_rows: int = int(floor(view_h / ROW_H))
	var hidden_rows:  int = maxi(0, GameManager.wings.size() - visible_rows)
	_list_max_scroll = float(hidden_rows) * ROW_H
	_list_scroll = clampf(_list_scroll, 0.0, _list_max_scroll)
	_list_visible_rect = Rect2(LIST_X, view_top, LIST_W, view_h)

	var ry := view_top - _list_scroll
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

		# Only render rows fully inside the viewport. Scroll snaps to ROW_H so
		# rows never appear half-clipped at the top or bottom edge.
		if ry < view_top - 0.5 or ry + ROW_H - ROW_PAD > view_bottom + 0.5:
			ry += ROW_H
			continue

		var row := Rect2(LIST_X, ry, LIST_W, ROW_H - ROW_PAD)
		_row_rects[i] = row

		# ── Two-line cell: 6px state rail + line 1 (type/craft/pilot) +
		#    line 2 (slots/model + status pill + ARMORY). ──
		var avail_txt := available
		var rail_col: Color
		if deployed:
			rail_col = C_ACCENT
		elif reserve:
			rail_col = C_WARN
		else:
			rail_col = C_STEEL

		# Row fill — selected/deployed rows raise to C_PANEL_HI.
		var bg: Color = C_PANEL_HI if (deployed or reserve) else C_PANEL
		if not avail_txt:
			bg = Color(C_PANEL.r * 0.7, C_PANEL.g * 0.7, C_PANEL.b * 0.7, 1.0)
		draw_rect(row, bg)

		# Border per state (deploy/reserve pulse faintly).
		var bdr_col: Color
		if deployed:
			bdr_col = Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b,
				0.55 + float(abs(sin(_pulse))) * 0.15)
		elif reserve:
			bdr_col = Color(C_WARN.r, C_WARN.g, C_WARN.b,
				0.50 + float(abs(sin(_pulse))) * 0.15)
		elif avail_txt and fits:
			bdr_col = C_BORDER
		else:
			bdr_col = Color(C_UNAVAIL.r, C_UNAVAIL.g, C_UNAVAIL.b, 0.4)
		draw_rect(row, bdr_col, false, 1.5 if (deployed or reserve) else 1.0)

		# 6px state rail (left edge).
		draw_rect(Rect2(row.position.x, row.position.y, 6.0, row.size.y), rail_col)

		var txt_col := C_TEXT if (deployed or reserve) else (C_DIM if avail_txt else C_UNAVAIL)
		var l1 := row.position.y + 22.0
		var l2 := row.position.y + 46.0

		# Line 1: blip icon + wing type.
		var bx := row.position.x + 34.0
		var icon_col := C_ACCENT if deployed else \
			(C_WARN if reserve else (C_DIM if avail_txt else C_UNAVAIL))
		_draw_wing_blip(bx, l1 - 4.0, w.wing_type, icon_col)
		draw_string(font, Vector2(bx + 22, l1),
			w.type_label().to_upper(),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, txt_col)

		# Line 1: craft SEGMENTED GAUGE.
		var craft_pct := float(w.craft_count) / float(maxi(w.max_craft, 1))
		var cg_col := _craft_col(craft_pct) if avail_txt else C_UNAVAIL
		draw_string(font, Vector2(row.position.x + 230, l1 - 10.0),
			"CRAFT", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		_draw_segmented_gauge(font, row.position.x + 230, l1 - 4.0,
			w.craft_count, w.max_craft, cg_col, 8.0, 11.0, 2.0)

		# Line 1: pilot portrait + callsign + rank.
		var pilot_x := row.position.x + 430.0
		if w.pilot:
			PilotPortrait.draw(self, Vector2(pilot_x, l1 - 14.0), w.pilot, 0.7)
			draw_string(font, Vector2(pilot_x + 28, l1 - 2.0),
				"\"%s\"" % w.pilot.callsign,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, txt_col)
			draw_string(font, Vector2(pilot_x + 28, l1 + 12.0),
				"%s · SKL %d" % [w.pilot.rank_label().to_upper(), w.pilot.skill_level],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		else:
			draw_string(font, Vector2(pilot_x, l1),
				"NO PILOT", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_DANGER)

		# Line 2: slot count + model sub-label (OUTDATED/OBSOLETE in C_WARN).
		var slot_label: String
		if w.is_capital():
			slot_label = "%d ESCORT%s" % [w.escort_slots_used(),
				"S" if w.escort_slots_used() > 1 else ""]
		else:
			slot_label = "%d BAY%s" % [w.bay_slots_used(),
				"S" if w.bay_slots_used() > 1 else ""]
		var model_col := C_WARN if w.model_variant > 0 else C_DIM
		var sub_pre := "%s · MODEL: " % slot_label
		draw_string(font, Vector2(bx + 22, l2),
			sub_pre, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		var pre_w: float = font.get_string_size(sub_pre, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
		draw_string(font, Vector2(bx + 22 + pre_w, l2),
			w.model_label().to_upper(),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, model_col)

		# Line 2: status PILL.
		var status_str := ""
		var status_col := C_STEEL
		if not avail_txt:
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
			status_str = "STANDBY";       status_col = C_STEEL
		var pill_w: float = maxf(72.0,
			font.get_string_size(status_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x + 22.0)
		var pill_r := Rect2(row.position.x + 430.0, l2 - 13.0, pill_w, 18.0)
		_draw_pill(font, pill_r, status_str, status_col,
			deployed or reserve or not avail_txt)

		# Line 2: ARMORY button — any wing with hardpoints (skip Shuttle).
		if w.wing_type != WingData.WingType.SHUTTLE \
				and ARMORY_HP_LABELS.has(_wing_type_key(w.wing_type)):
			var ab := Rect2(row.position.x + LIST_W - 86.0, l2 - 13.0, 70, 22)
			var ab_state: int = 1 if _armory_btn_hover == i else 0
			_draw_button(font, ab, "ARMORY", ab_state, C_ACCENT, "", 9)
			_armory_btn_rects[i] = ab

		ry += ROW_H

	# Scrollbar (mirrors shop panel style)
	if _list_max_scroll > 0.0:
		var sb_x: float = LIST_X + LIST_W - 5.0
		var sb_track_h: float = view_h
		draw_rect(Rect2(sb_x, view_top, 3.0, sb_track_h), Color(0.06, 0.10, 0.07))
		var thumb_h: float = maxf(20.0, sb_track_h * (view_h / content_h))
		var thumb_y: float = view_top + (sb_track_h - thumb_h) \
			* (_list_scroll / _list_max_scroll)
		draw_rect(Rect2(sb_x, thumb_y, 3.0, thumb_h), C_ACCENT)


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

	# STATUS overview — header band + zebra kv rows.
	_draw_header_band(font, rx + 8, ry, RIGHT_W - 16, "STATUS")
	ry += 24.0
	draw_rect(Rect2(rx + 8, ry, RIGHT_W - 16, 18.0), _zebra_col(0))
	_draw_kv_row(rx + 8, ry, RIGHT_W - 16, "Score",
		"%d PTS" % GameManager.score, C_ACCENT)
	ry += 18.0
	draw_rect(Rect2(rx + 8, ry, RIGHT_W - 16, 18.0), _zebra_col(1))
	_draw_kv_row(rx + 8, ry, RIGHT_W - 16, "Carrier",
		CARRIER_LABEL[int(GameManager.carrier_class)] \
			if int(GameManager.carrier_class) < CARRIER_LABEL.size() else "",
		C_TEXT)
	ry += 24.0

	# Bay budget — segmented gauge.
	_draw_header_band(font, rx + 8, ry, RIGHT_W - 16, "BAY BUDGET")
	ry += 26.0
	var bay_pct := float(bays_used) / float(maxi(bays_total, 1))
	var bay_col := C_DANGER if bay_pct >= 1.0 \
		else (C_WARN if bay_pct >= 0.75 else C_ACCENT)
	_draw_segmented_gauge(font, rx + 14, ry, bays_used, bays_total, bay_col,
		18.0, 14.0, 3.0)
	ry += 28.0

	# Escort budget — segmented gauge.
	var escorts_total := GameManager.carrier_escort_count()
	var escorts_used  := _escorts_used()
	_draw_header_band(font, rx + 8, ry, RIGHT_W - 16, "ESCORT BUDGET")
	ry += 26.0
	var esc_pct := float(escorts_used) / float(maxi(escorts_total, 1))
	var esc_col := C_DANGER if esc_pct >= 1.0 \
		else (C_WARN if esc_pct >= 0.75 else C_ACCENT)
	_draw_segmented_gauge(font, rx + 14, ry, escorts_used, escorts_total, esc_col,
		18.0, 14.0, 3.0)
	ry += 28.0

	# DEPLOYING — zebra rows (▶ deploy / ⚓ reserve).
	_draw_header_band(font, rx + 8, ry, RIGHT_W - 16, "DEPLOYING")
	ry += 24.0

	var deployed := GameManager.deployed_wing_indices
	var reserve  := GameManager.reserve_wing_indices
	if deployed.is_empty() and reserve.is_empty():
		draw_string(font, Vector2(rx + 12, ry + 14), "— NONE SELECTED —",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DANGER)
		ry += 22.0
	else:
		var z := 0
		for i: int in deployed:
			var w: WingData = GameManager.wings[i]
			var pilot_str := w.pilot.callsign if w.pilot else "???"
			draw_rect(Rect2(rx + 8, ry, RIGHT_W - 16, 18.0), _zebra_col(z))
			draw_string(font, Vector2(rx + 14, ry + 13),
				"▶ %s" % w.type_label().to_upper(),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_ACCENT)
			var ps_w: float = font.get_string_size("\"%s\"" % pilot_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
			draw_string(font, Vector2(rx + RIGHT_W - 16 - ps_w, ry + 13),
				"\"%s\"" % pilot_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
			ry += 18.0
			z += 1
		for i: int in reserve:
			var w: WingData = GameManager.wings[i]
			draw_rect(Rect2(rx + 8, ry, RIGHT_W - 16, 18.0), _zebra_col(z))
			draw_string(font, Vector2(rx + 14, ry + 13),
				"⚓ %s" % w.type_label().to_upper(),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_WARN)
			var rs_w: float = font.get_string_size("RESERVE",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
			draw_string(font, Vector2(rx + RIGHT_W - 16 - rs_w, ry + 13),
				"RESERVE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
			ry += 18.0
			z += 1

	ry += 8.0

	# Mission-specific wing recommendation
	var tip := _mission_tip()
	if tip != "":
		_draw_header_band(font, rx + 8, ry, RIGHT_W - 16, "MISSION NOTES")
		ry += 26.0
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

	# Stat deltas — zebra rows, each `label · A → B · +Δ` with Δ as the hero.
	_draw_upgrade_delta_row(font, rx + 12, ry, 0,
		"BAY SLOTS", "%d" % int(cur.get("bays", 0)),
		"%d" % int(nxt.get("bays", 0)),
		"+%d" % int(nxt.get("bays", 0) - cur.get("bays", 0)))
	ry += 22.0
	_draw_upgrade_delta_row(font, rx + 12, ry, 1,
		"ATK POWER", "%.0f%%" % (float(cur.get("attack", 0.0)) * 100.0),
		"%.0f%%" % (float(nxt.get("attack", 0.0)) * 100.0),
		"+%.0f%%" % ((float(nxt.get("attack", 0.0)) - float(cur.get("attack", 0.0))) * 100.0))
	ry += 22.0
	_draw_upgrade_delta_row(font, rx + 12, ry, 2,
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
	var pulse_a: float = float(abs(sin(_pulse))) * 0.20 if is_new else 0.0

	# New card raises to C_PANEL_HI + accent border; current card is tier-1 fill.
	draw_rect(Rect2(x, y, w, h), C_PANEL_HI if is_new else C_PANEL)
	if is_new:
		draw_rect(Rect2(x, y, 4.0, h), C_ACCENT)
	draw_rect(Rect2(x, y, w, h),
		Color(col.r, col.g, col.b, (0.65 + pulse_a) if is_new else 0.45),
		false, 1.5 if is_new else 1.0)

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


func _draw_upgrade_delta_row(font: Font, x: float, y: float, zidx: int,
		label: String, cur_str: String, nxt_str: String, delta_str: String) -> void:
	draw_rect(Rect2(x - 4, y, RIGHT_W - 16, 20.0), _zebra_col(zidx))
	draw_string(font, Vector2(x + 4, y + 14), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	# A → B centred; +Δ is the hero, right-aligned in C_ACCENT.
	var ab := "%s → %s" % [cur_str, nxt_str]
	var ab_w: float = font.get_string_size(ab, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
	draw_string(font, Vector2(x + (RIGHT_W - 16) * 0.5 - ab_w * 0.5, y + 14), ab,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_TEXT)
	var d_w: float = font.get_string_size(delta_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	draw_string(font, Vector2(x + RIGHT_W - 24 - d_w, y + 15), delta_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, C_ACCENT)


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
	_mod_btn_rects.clear()
	var bays_total    := GameManager.carrier_bay_count()
	var bays_free     := bays_total - _bays_used()
	var escorts_total := GameManager.carrier_escort_count()
	var escorts_free  := escorts_total - _escorts_used()

	# Header band + status zebra rows (score / free bays / free escorts).
	_draw_header_band(font, rx + 6, ry, RIGHT_W - 12, "WING SHOP")
	ry += 24.0
	draw_rect(Rect2(rx + 6, ry, RIGHT_W - 12, 16.0), _zebra_col(0))
	_draw_kv_row(rx + 6, ry, RIGHT_W - 12, "SCORE",
		"%d PTS" % GameManager.score, C_ACCENT)
	ry += 16.0
	draw_rect(Rect2(rx + 6, ry, RIGHT_W - 12, 16.0), _zebra_col(1))
	_draw_kv_row(rx + 6, ry, RIGHT_W - 12, "FREE BAYS",
		"%d / %d" % [bays_free, bays_total],
		C_WARN if bays_free == 0 else C_TEXT)
	ry += 16.0
	draw_rect(Rect2(rx + 6, ry, RIGHT_W - 12, 16.0), _zebra_col(2))
	_draw_kv_row(rx + 6, ry, RIGHT_W - 12, "FREE ESCORTS",
		"%d / %d" % [escorts_free, escorts_total],
		C_WARN if escorts_free == 0 else C_TEXT)
	ry += 22.0

	# REFIT & UPGRADES — per-wing maintenance buys (refill, model, +cap, pilot)
	_draw_header_band(font, rx + 6, ry, RIGHT_W - 12, "REFIT & UPGRADES")
	ry += 24.0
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

	# FRAME MODS — bought once into GameManager.owned_mods, then slotted in
	# the per-wing armory.
	_draw_header_band(font, rx + 6, ry, RIGHT_W - 12, "FRAME MODS")
	ry += 24.0
	const MOD_ROW_H := 24.0
	var mod_keys: Array = Weapons.MOD_DEFS.keys()
	for mi in mod_keys.size():
		var mid: String = mod_keys[mi]
		var mdef: Dictionary = Weapons.MOD_DEFS[mid]
		var mcost: int = int(mdef.get("cost", 0))
		var owned := GameManager.owned_mods.has(mid)
		var afford := GameManager.score >= mcost
		var hovered := _mod_hover == mi
		var mrow := Rect2(rx + 6, ry, RIGHT_W - 12, MOD_ROW_H - 2)
		var mbg: Color
		var mbdr: Color
		if owned:
			mbg = Color(0.04, 0.12, 0.06, 0.7); mbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.6)
		elif hovered and afford:
			mbg = Color(0.10, 0.38, 0.22, 0.22); mbdr = C_ACCENT
		elif afford:
			mbg = Color(0.04, 0.08, 0.06, 0.85); mbdr = C_BORDER
		else:
			mbg = Color(0.03, 0.05, 0.04, 0.7)
			mbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.35)
		draw_rect(mrow, mbg)
		draw_rect(mrow, mbdr, false, 0.8)
		if hovered and afford and not owned:
			draw_rect(Rect2(mrow.position.x, mrow.position.y, 2.0, mrow.size.y),
				C_ACCENT)
		var ttxt := C_TEXT if (afford or owned) else C_DIM
		if owned:
			ttxt = C_DIM
		draw_string(font, Vector2(rx + 12, ry + 10),
			String(mdef["name"]).to_upper(),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, ttxt)
		draw_string(font, Vector2(rx + 12, ry + 21),
			String(mdef.get("desc", "")),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		if owned:
			var owned_lbl := "OWNED"
			var ow_w: float = font.get_string_size(owned_lbl,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			draw_string(font, Vector2(rx + RIGHT_W - 18 - ow_w, ry + 16),
				owned_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_GOOD)
		else:
			var cost_str := "%d" % mcost
			var cost_col := C_ACCENT if afford else C_DIM
			var cs_size := font.get_string_size(cost_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
			draw_string(font, Vector2(rx + RIGHT_W - 38 - cs_size.x, ry + 16),
				cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, cost_col)
			draw_string(font, Vector2(rx + RIGHT_W - 36, ry + 16),
				"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		_mod_btn_rects.append({"rect": mrow, "mod_id": mid, "cost": mcost})
		ry += MOD_ROW_H
	ry += 6.0

	# PURCHASE WINGS header — separates refit list from new-wing cards
	_draw_header_band(font, rx + 6, ry, RIGHT_W - 12, "PURCHASE WINGS")
	ry += 24.0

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
			WingData.WingType.RECON:         wname = "Stealth Fighter"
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

		# Cost — right-aligned, hero numeric (size 22), colour-coded by
		# affordability; the BUY button / gating reason sit in the slot below.
		var cost_col := C_DANGER if not can_afford else (C_WARN if not has_bays else C_ACCENT)
		var cost_str := "%d" % cost
		var cost_size := font.get_string_size(cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 22)
		draw_string(font, Vector2(rx + RIGHT_W - 28 - cost_size.x, row_y + 30),
			cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, cost_col)
		draw_string(font, Vector2(rx + RIGHT_W - 26, row_y + 30),
			"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

		# BUY button slot — affordable: C_INTEL transaction button; gated rows
		# render the FULL-SIZE reason in the same slot.
		var slot := Rect2(rx + RIGHT_W - 168.0, row_y + SHOP_ROW_H - 30.0, 154.0, 22.0)
		if can_buy:
			if fully_visible:
				_buy_btn_rects[wtype] = row
			var buy_state: int = 1 if is_hov else 0
			_draw_button(font, slot, "[ BUY ]", buy_state, C_INTEL, "", 11)
		else:
			var reason := ""
			var reason_col := C_WARN
			if not class_ok:
				reason = "REQUIRES FLEET CARRIER"; reason_col = C_WARN
			elif not has_bays and can_afford:
				reason = "NO ESCORT SPACE" if is_cap else "NO BAY SPACE"
				reason_col = C_WARN
			else:
				reason = "%d PTS SHORT" % (cost - GameManager.score)
				reason_col = C_DANGER
			# Render as a static disabled-state slab carrying its reason.
			draw_rect(slot, Color(reason_col.r * 0.12, reason_col.g * 0.12,
				reason_col.b * 0.12, 1.0))
			draw_rect(slot, Color(reason_col.r, reason_col.g, reason_col.b, 0.55),
				false, 1.0)
			var rsz := font.get_string_size(reason, HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
			draw_string(font,
				Vector2(slot.position.x + (slot.size.x - rsz.x) * 0.5,
					slot.position.y + 15.0),
				reason, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, reason_col)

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
	var commit_lbl := "[ LAUNCH MISSION ]" if _mission else "[ CONFIRM LOADOUT ]"
	var lbl := commit_lbl if can_launch else "[ SELECT AT LEAST ONE WING ]"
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
	# Armory sub-screen owns input while open.
	if _armory_open:
		_armory_input(event)
		return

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
		var prev_mh := _mod_hover
		_mod_hover = -1
		for mi in _mod_btn_rects.size():
			if ((_mod_btn_rects[mi] as Dictionary)["rect"] as Rect2).has_point(p):
				_mod_hover = mi
				break
		var prev_ah := _armory_btn_hover
		_armory_btn_hover = -1
		for wing_idx: int in _armory_btn_rects:
			if (_armory_btn_rects[wing_idx] as Rect2).has_point(p):
				_armory_btn_hover = wing_idx
				break
		if prev_lh != _launch_hover or prev_bh != _back_hover \
				or prev_bh2 != _buy_hover or prev_uh != _upgrade_accept_hover \
				or prev_rh != _refit_hover or prev_mh != _mod_hover \
				or prev_ah != _armory_btn_hover:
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
			and _list_visible_rect.has_point(event.position):
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_list_scroll = maxf(0.0, _list_scroll - ROW_H)
			queue_redraw()
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_list_scroll = minf(_list_max_scroll, _list_scroll + ROW_H)
			queue_redraw()
			return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var p: Vector2 = event.position
		var can_launch := not (GameManager.deployed_wing_indices.is_empty() \
			and GameManager.reserve_wing_indices.is_empty())
		if _btn_launch.has_point(p) and can_launch:
			# Hosted-overlay exit (Part 7) — TacticalView reconciles wings on launch.
			closed.emit(true)
		elif _btn_back.has_point(p):
			# Hosted-overlay exit (Part 7) — BACK cancels with no reconcile.
			closed.emit(false)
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
	# Armory buttons take priority — they sit on top of the row hit-area.
	for wing_idx: int in _armory_btn_rects:
		if (_armory_btn_rects[wing_idx] as Rect2).has_point(p):
			_open_armory(wing_idx)
			return
	for wing_idx: int in _row_rects:
		if not _row_rects[wing_idx].has_point(p):
			continue
		var w: WingData = GameManager.wings[wing_idx]
		if not w.is_operational():
			return
		var deployed := GameManager.deployed_wing_indices
		var reserve  := GameManager.reserve_wing_indices
		# Toggle: STANDBY ↔ DEPLOY. A click on a deployed wing drops it
		# straight to STANDBY (frees the bay) so the player can immediately
		# deploy a different wing in its place. Wings that started in
		# RESERVE (via auto-loadout) also collapse straight to STANDBY.
		if deployed.has(wing_idx):
			deployed.erase(wing_idx)
		elif reserve.has(wing_idx):
			reserve.erase(wing_idx)
		else:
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
	# Frame mod buy rows
	for mi in _mod_btn_rects.size():
		var mentry: Dictionary = _mod_btn_rects[mi]
		if not (mentry["rect"] as Rect2).has_point(p):
			continue
		var mid: String = String(mentry["mod_id"])
		var mcost: int  = int(mentry["cost"])
		if GameManager.owned_mods.has(mid):
			return
		if GameManager.score < mcost:
			return
		GameManager.score -= mcost
		GameManager.owned_mods.append(mid)
		print("[Shop] Bought mod %s for %d pts." % [mid, mcost])
		queue_redraw()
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
	var fixed: int = WingData.FIXED_CRAFT.get(wtype, 5)
	w.craft_count = fixed
	w.max_craft   = fixed
	w.model_variant = 0

	# Fresh pilot or captain (capital wings get a captain)
	var used_names: Dictionary = {}
	var used_cs:    Dictionary = {}
	for ow: WingData in GameManager.wings:
		if ow.pilot:
			used_names[ow.pilot.pilot_name] = true
			used_cs[ow.pilot.callsign]      = true
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	w.pilot = GameManager._new_pilot(rng, used_names, used_cs, w.is_capital())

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
		# Replacement pilot/captain (capitals cost more — senior officer)
		if w.pilot == null:
			var role_lbl: String = "captain" if w.is_capital() else "pilot"
			var role_cost: int = COST_CAPTAIN_REPLACE if w.is_capital() else COST_PILOT_REPLACE
			items.append({
				"kind": "pilot", "wing_idx": i,
				"label": "[%s] Assign replacement %s" % [w.type_label(), role_lbl],
				"cost": role_cost,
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
		"pilot":
			var used_names: Dictionary = {}
			var used_cs:    Dictionary = {}
			for ow: WingData in GameManager.wings:
				if ow.pilot:
					used_names[ow.pilot.pilot_name] = true
					used_cs[ow.pilot.callsign]      = true
			var rng := RandomNumberGenerator.new()
			rng.randomize()
			w.pilot = GameManager._new_pilot(rng, used_names, used_cs, w.is_capital())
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


# kv-row per SPRITES.md §14 — dim key on left, body value on right of width w.
func _draw_kv_row(x: float, y: float, w: float, key: String, value: String,
		v_col: Color = C_TEXT) -> void:
	var font := ThemeDB.fallback_font
	draw_string(font, Vector2(x + 12, y + 13),
		key.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	var v_w := font.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
	draw_string(font, Vector2(x + w - v_w - 12, y + 13),
		value, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, v_col)


# ---------------------------------------------------------------------------
# Session-2 design-system recipes (component library)
# ---------------------------------------------------------------------------

# BUTTON — idle / hover / active(selected) / disabled. `accent` recolours the
# stroke + label hue (C_ACCENT default, pass C_INTEL for buy, C_DANGER etc.).
# `hint` draws a second small line below the label (e.g. disabled reason).
# Returns nothing — callers store the rect themselves.
func _draw_button(font: Font, rect: Rect2, label: String,
		state: int, accent: Color = C_ACCENT, hint: String = "",
		label_size: int = 13) -> void:
	# state: 0 idle · 1 hover · 2 active · 3 disabled
	var fill: Color
	var bdr: Color
	var txt: Color
	var bw := 1.0
	match state:
		1:   # hover
			fill = Color(accent.r, accent.g, accent.b, 0.12)
			bdr  = accent
			txt  = accent
		2:   # active / selected
			fill = C_PANEL_HI
			bdr  = accent
			txt  = accent
			bw   = 1.5
		3:   # disabled
			fill = Color(C_PANEL.r * 0.7, C_PANEL.g * 0.7, C_PANEL.b * 0.7, 1.0)
			bdr  = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.45)
			txt  = C_DIM
		_:   # idle
			fill = C_PANEL
			bdr  = C_BORDER
			txt  = Color(accent.r, accent.g, accent.b, 0.78)
	draw_rect(rect, fill)
	draw_rect(rect, bdr, false, bw)
	if state == 2:
		draw_rect(Rect2(rect.position.x, rect.position.y, 3.0, rect.size.y), accent)
	var lw: float = font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, label_size).x
	var ly := rect.position.y + rect.size.y * 0.5 + label_size * 0.36
	if hint != "":
		ly = rect.position.y + rect.size.y * 0.5 - 1.0
	draw_string(font,
		Vector2(rect.position.x + (rect.size.x - lw) * 0.5, ly),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, label_size, txt)
	if hint != "":
		var hw: float = font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 7).x
		draw_string(font,
			Vector2(rect.position.x + (rect.size.x - hw) * 0.5,
				rect.position.y + rect.size.y * 0.5 + 11.0),
			hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 7,
			Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.8))


# HEADER BAND — filled raised strip + left accent stripe + label (section 16).
func _draw_header_band(font: Font, x: float, y: float, w: float,
		label: String, col: Color = C_ACCENT, band_h: float = 22.0) -> void:
	draw_rect(Rect2(x, y, w, band_h), C_PANEL_HI)
	draw_rect(Rect2(x, y, 3.0, band_h), col)
	draw_string(font, Vector2(x + 12, y + band_h * 0.5 + 4.0),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, col)


# PILL — stroked stadium capsule with a semantic tint + centred label (size 9).
# `filled` paints a faint raised fill (used for the active/selected pill).
func _draw_pill(font: Font, rect: Rect2, label: String, col: Color,
		filled: bool = false) -> void:
	if filled:
		draw_rect(rect, Color(col.r, col.g, col.b, 0.14))
	var r := rect.size.y * 0.5
	# stadium = mid rect + two end caps
	draw_rect(Rect2(rect.position.x + r, rect.position.y,
		rect.size.x - r * 2.0, rect.size.y),
		Color(col.r, col.g, col.b, 0.14) if filled else Color(0, 0, 0, 0))
	draw_arc(Vector2(rect.position.x + r, rect.position.y + r), r,
		PI * 0.5, PI * 1.5, 10, col, 1.0)
	draw_arc(Vector2(rect.position.x + rect.size.x - r, rect.position.y + r), r,
		-PI * 0.5, PI * 0.5, 10, col, 1.0)
	draw_line(Vector2(rect.position.x + r, rect.position.y),
		Vector2(rect.position.x + rect.size.x - r, rect.position.y), col, 1.0)
	draw_line(Vector2(rect.position.x + r, rect.position.y + rect.size.y),
		Vector2(rect.position.x + rect.size.x - r, rect.position.y + rect.size.y), col, 1.0)
	var lw: float = font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	draw_string(font,
		Vector2(rect.position.x + (rect.size.x - lw) * 0.5, rect.position.y + rect.size.y * 0.5 + 3.0),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, col)


# SEGMENTED GAUGE — one filled C_ACCENT rect per used slot + one stroked empty
# rect per free slot, then "used/total" text. Replaces tiny 5px tick markers.
func _draw_segmented_gauge(font: Font, x: float, y: float,
		used: int, total: int, col: Color,
		seg_w: float = 13.0, seg_h: float = 13.0, gap: float = 3.0) -> float:
	var sx := x
	for i in maxi(total, 0):
		var r := Rect2(sx, y, seg_w, seg_h)
		if i < used:
			draw_rect(r, col)
		else:
			draw_rect(r, Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.7), false, 1.0)
		sx += seg_w + gap
	var lbl := "%d/%d" % [used, total]
	draw_string(font, Vector2(sx + 4.0, y + seg_h - 2.0),
		lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_TEXT)
	var lw: float = font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
	return sx + 4.0 + lw   # right edge x


# ZEBRA ROW — alternate C_PANEL / C_PANEL_HI by index for scannable lists.
func _zebra_col(idx: int) -> Color:
	return C_PANEL_HI if (idx % 2 == 1) else C_PANEL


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
			return "Protect the supply convoy. Fighters on escort duty; " \
				+ "Gunships to screen the transport."
		MissionData.MissionType.RECON:
			return "Intelligence gathering. Scouts to sweep the sector. " \
				+ "Light escort for protection."
	return ""


# ===========================================================================
# Armory sub-screen — per-wing weapon variants, frame mods, pilot perks.
# ===========================================================================

func _wing_type_key(wt: int) -> String:
	match wt:
		WingData.WingType.SCOUT:         return "SCOUT"
		WingData.WingType.FIGHTER:       return "FIGHTER"
		WingData.WingType.HEAVY_FIGHTER: return "HEAVY_FIGHTER"
		WingData.WingType.BOMBER:        return "BOMBER"
		WingData.WingType.GUNSHIP:       return "GUNSHIP"
		WingData.WingType.SHUTTLE:       return "SHUTTLE"
		WingData.WingType.RECON:         return "RECON"
		WingData.WingType.FRIGATE:       return "FRIGATE"
		WingData.WingType.DESTROYER:     return "DESTROYER"
		WingData.WingType.CRUISER:       return "CRUISER"
	return ""


func _armory_slot_classes() -> Array:
	if _armory_wing_idx < 0 or _armory_wing_idx >= GameManager.wings.size():
		return []
	var w: WingData = GameManager.wings[_armory_wing_idx]
	return Weapons.WING_SLOT_CLASS.get(_wing_type_key(w.wing_type), [])


func _armory_slot_labels() -> Array:
	if _armory_wing_idx < 0 or _armory_wing_idx >= GameManager.wings.size():
		return []
	var w: WingData = GameManager.wings[_armory_wing_idx]
	return ARMORY_HP_LABELS.get(_wing_type_key(w.wing_type), [])


func _armory_stock_id(slot_class: String) -> String:
	var variants: Array = Weapons.WEAPON_VARIANTS.get(slot_class, [])
	if variants.is_empty():
		return ""
	return String((variants[0] as Dictionary)["id"])


func _armory_find_variant(slot_class: String, vid: String) -> Dictionary:
	var variants: Array = Weapons.WEAPON_VARIANTS.get(slot_class, [])
	for v in variants:
		if String((v as Dictionary)["id"]) == vid:
			return v
	return {}


# Variants unlock once globally per (slot_class, variant_id) and can then be
# equipped freely on any matching slot. Pending cost = sum of unique unowned
# (and non-stock) variants referenced anywhere in pending choices.
func _armory_pending_cost() -> int:
	var total := 0
	var seen: Dictionary = {}   # "<class>|<vid>" -> true (dedup across slots)
	var classes := _armory_slot_classes()
	for i in classes.size():
		var slot_class: String = classes[i]
		var stock: String = _armory_stock_id(slot_class)
		var pending: String = ""
		if i < _armory_pending_choices.size():
			pending = String(_armory_pending_choices[i])
		if pending == "" or pending == stock:
			continue
		if GameManager.is_variant_owned(slot_class, pending):
			continue
		var key := slot_class + "|" + pending
		if seen.has(key):
			continue
		seen[key] = true
		var v: Dictionary = _armory_find_variant(slot_class, pending)
		if not v.is_empty():
			total += int(v.get("cost", 0))
	return total


func _open_armory(idx: int) -> void:
	if idx < 0 or idx >= GameManager.wings.size():
		return
	var w: WingData = GameManager.wings[idx]
	if w.wing_type == WingData.WingType.SHUTTLE:
		return
	if not ARMORY_HP_LABELS.has(_wing_type_key(w.wing_type)):
		return
	_armory_wing_idx      = idx
	_armory_open          = true
	_armory_selected_slot = 0
	_armory_slot_scroll   = 0.0
	_armory_var_scroll    = 0.0
	_armory_mod_scroll    = 0.0
	_armory_perk_scroll   = 0.0

	# Snapshot — pad weapon_choices to slot count, fill missing with "".
	var classes := Weapons.WING_SLOT_CLASS.get(
		_wing_type_key(w.wing_type), []) as Array
	var snap: Array = []
	for i in classes.size():
		var v_id := ""
		if i < w.weapon_choices.size():
			v_id = String(w.weapon_choices[i])
		snap.append(v_id)
	_armory_snapshot_choices = snap
	_armory_pending_choices  = snap.duplicate()
	_armory_snapshot_mods    = w.mods.duplicate()
	_armory_pending_mods     = w.mods.duplicate()
	if w.pilot:
		_armory_snapshot_perks = w.pilot.perks.duplicate()
		_armory_pending_perks  = w.pilot.perks.duplicate()
		_armory_snapshot_picks = w.pilot.perk_picks_available
	else:
		_armory_snapshot_perks = []
		_armory_pending_perks  = []
		_armory_snapshot_picks = 0
	queue_redraw()


func _close_armory(apply_changes: bool) -> void:
	if apply_changes and _armory_wing_idx >= 0 \
			and _armory_wing_idx < GameManager.wings.size():
		var cost := _armory_pending_cost()
		if GameManager.score >= cost:
			var w: WingData = GameManager.wings[_armory_wing_idx]
			GameManager.score -= cost
			# Unlock any newly-purchased variants globally before equipping.
			var classes_apply := _armory_slot_classes()
			for i in classes_apply.size():
				var slot_class: String = classes_apply[i]
				var stock_id: String = _armory_stock_id(slot_class)
				var vid: String = ""
				if i < _armory_pending_choices.size():
					vid = String(_armory_pending_choices[i])
				if vid == "" or vid == stock_id:
					continue
				if not GameManager.is_variant_owned(slot_class, vid):
					GameManager.unlock_variant(slot_class, vid)
			w.weapon_choices = _armory_pending_choices.duplicate()
			w.mods           = _armory_pending_mods.duplicate()
			if w.pilot:
				w.pilot.perks = _armory_pending_perks.duplicate()
				var picks_used := maxi(0,
					_armory_pending_perks.size() - _armory_snapshot_perks.size())
				w.pilot.perk_picks_available = maxi(0,
					_armory_snapshot_picks - picks_used)
			print("[Armory] Applied loadout to wing %d (cost %d)" % [
				_armory_wing_idx, cost])
	_armory_open = false
	_armory_wing_idx = -1
	_armory_pending_choices.clear()
	_armory_pending_mods.clear()
	_armory_pending_perks.clear()
	_armory_snapshot_choices.clear()
	_armory_snapshot_mods.clear()
	_armory_snapshot_perks.clear()
	queue_redraw()


func _draw_armory(font: Font) -> void:
	_armory_slot_rects.clear()
	_armory_var_rects.clear()
	_armory_mod_rects.clear()
	_armory_perk_rects.clear()

	var w: WingData = GameManager.wings[_armory_wing_idx]
	var pilot: PilotData = w.pilot

	# Title bar
	draw_rect(Rect2(0, 0, 1280, TITLE_H), C_HEADER)
	draw_string(font, Vector2(14, 23),
		"ARMORY  —  %s" % w.type_label().to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 16, C_ACCENT)
	var pilot_str := pilot.callsign if pilot else "NO PILOT"
	draw_string(font, Vector2(360, 23),
		"PILOT: %s" % pilot_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_TEXT)
	draw_string(font, Vector2(960, 23),
		"SCORE: %d PTS" % GameManager.score,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_ACCENT)
	draw_line(Vector2(0, TITLE_H), Vector2(1280, TITLE_H), C_BORDER, 1.0)

	var area_y := TITLE_H + 8.0
	var area_h := 720.0 - TITLE_H - BOTTOM_H - 16.0

	# Live pending-cost chip, top-right of the title bar.
	var pend := _armory_pending_cost()
	if pend > 0:
		var pc_lbl := "PENDING: −%d PTS" % pend
		var pc_w: float = font.get_string_size(pc_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
		draw_string(font, Vector2(1266 - pc_w, 23), pc_lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
			C_WARN if GameManager.score >= pend else C_DANGER)

	var classes := _armory_slot_classes()
	var labels  := _armory_slot_labels()

	# Bottom strip (FRAME MODS + PERKS) is fixed; master/detail share the
	# vertical band above it.
	var strip_h := 152.0
	var strip_y := area_y + area_h - strip_h
	var md_h := strip_y - area_y - 8.0   # height of master + detail panels

	# ── MASTER: hardpoint list (left, selectable, scrollable) ───────────
	var c1_x := 24.0
	var c1_w := 420.0
	_draw_armory_panel(c1_x, area_y, c1_w, md_h, "HARDPOINTS")
	var c1_view_top:    float = area_y + 24.0
	var c1_view_bottom: float = area_y + md_h - 4.0
	_armory_slot_rect = Rect2(c1_x, c1_view_top, c1_w, c1_view_bottom - c1_view_top)
	const SLOT_RH := 44.0
	var c1_content_h:   float = float(classes.size()) * SLOT_RH
	_armory_slot_max = maxf(0.0,
		c1_content_h - (c1_view_bottom - c1_view_top - 4.0))
	_armory_slot_scroll = clampf(_armory_slot_scroll, 0.0, _armory_slot_max)
	var slot_y  := c1_view_top + 4.0 - _armory_slot_scroll
	for i in classes.size():
		var slot_class: String = classes[i]
		var pending_id: String = ""
		if i < _armory_pending_choices.size():
			pending_id = String(_armory_pending_choices[i])
		var resolved_id: String = pending_id if pending_id != "" \
			else _armory_stock_id(slot_class)
		var v: Dictionary = _armory_find_variant(slot_class, resolved_id)
		var label: String = "Slot %d" % (i + 1)
		if i < labels.size():
			label = labels[i]
		var slot_r := Rect2(c1_x + 8, slot_y, c1_w - 16, SLOT_RH - 4.0)
		if slot_r.position.y + slot_r.size.y < c1_view_top - 0.5 \
				or slot_r.position.y > c1_view_bottom + 0.5:
			slot_y += SLOT_RH
			continue
		var sel := (i == _armory_selected_slot)
		# Active-style for selected (C_PANEL_HI + accent stripe), zebra otherwise.
		draw_rect(slot_r, C_PANEL_HI if sel else _zebra_col(i))
		var bdr: Color = C_ACCENT if sel else C_BORDER
		draw_rect(slot_r, bdr, false, 1.5 if sel else 1.0)
		if sel:
			draw_rect(Rect2(slot_r.position.x, slot_r.position.y, 4.0, slot_r.size.y),
				C_ACCENT)
		draw_string(font, Vector2(slot_r.position.x + 12, slot_r.position.y + 16),
			label.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
			C_TEXT if sel else C_TEXT)
		# Sub-line: class · variant. Pending-changed variants in C_WARN.
		var v_name: String = "STOCK"
		if not v.is_empty():
			v_name = String(v["name"]).to_upper()
		var snap_id: String = ""
		if i < _armory_snapshot_choices.size():
			snap_id = String(_armory_snapshot_choices[i])
		var pend_diff := pending_id != snap_id
		var class_tag := slot_class.replace("_", " ")
		var sub := "%s · %s" % [class_tag, v_name]
		if pend_diff:
			sub += " (pending)"
		draw_string(font, Vector2(slot_r.position.x + 12, slot_r.position.y + 31),
			sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			C_WARN if pend_diff else (C_INTEL if v_name != "STOCK" else C_DIM))
		if sel:
			draw_string(font,
				Vector2(slot_r.position.x + slot_r.size.x - 16, slot_r.position.y + 22),
				"▸", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)
		_armory_slot_rects.append({"rect": slot_r, "slot_idx": i})
		slot_y += SLOT_RH

	# ── DETAIL: variant catalog for the selected slot (right, one scroll) ─
	var c2_x := 464.0
	var c2_w := 792.0
	var sel_class_lbl := ""
	if _armory_selected_slot >= 0 and _armory_selected_slot < labels.size():
		sel_class_lbl = String(labels[_armory_selected_slot]).to_upper()
	var cat_title := "VARIANT CATALOG"
	if sel_class_lbl != "" and _armory_selected_slot < classes.size():
		cat_title = "%s — %s" % [sel_class_lbl,
			String(classes[_armory_selected_slot]).replace("_", " ")]
	_draw_armory_panel(c2_x, area_y, c2_w, md_h, cat_title)
	var c2_view_top:    float = area_y + 24.0
	var c2_view_bottom: float = area_y + md_h - 4.0
	_armory_var_rect = Rect2(c2_x, c2_view_top, c2_w, c2_view_bottom - c2_view_top)
	if _armory_selected_slot >= 0 and _armory_selected_slot < classes.size():
		var sel_class: String = classes[_armory_selected_slot]
		var variants: Array = Weapons.WEAPON_VARIANTS.get(sel_class, [])
		var stock_id: String = _armory_stock_id(sel_class)
		var pending_id_sel: String = ""
		if _armory_selected_slot < _armory_pending_choices.size():
			pending_id_sel = String(_armory_pending_choices[_armory_selected_slot])
		var resolved_id: String = pending_id_sel if pending_id_sel != "" else stock_id

		const VAR_RH := 56.0
		var c2_content_h: float = float(variants.size()) * VAR_RH
		_armory_var_max = maxf(0.0,
			c2_content_h - (c2_view_bottom - c2_view_top - 4.0))
		_armory_var_scroll = clampf(_armory_var_scroll, 0.0, _armory_var_max)
		var vy := c2_view_top + 4.0 - _armory_var_scroll
		var vidx := 0
		for v_var in variants:
			var v: Dictionary = v_var
			var vid: String = String(v["id"])
			var equipped := vid == resolved_id
			var owned := (vid == stock_id) \
				or GameManager.is_variant_owned(sel_class, vid)
			var rect_v := Rect2(c2_x + 8, vy, c2_w - 16, VAR_RH - 4.0)
			vidx += 1
			if rect_v.position.y + rect_v.size.y < c2_view_top - 0.5 \
					or rect_v.position.y > c2_view_bottom + 0.5:
				vy += VAR_RH
				continue
			# Selected = active style; else zebra.
			draw_rect(rect_v, C_PANEL_HI if equipped else _zebra_col(vidx - 1))
			var bdr2: Color = C_ACCENT if equipped else C_BORDER
			draw_rect(rect_v, bdr2, false, 1.5 if equipped else 1.0)
			if equipped:
				draw_rect(Rect2(rect_v.position.x, rect_v.position.y, 4.0, rect_v.size.y),
					C_ACCENT)
			draw_string(font, Vector2(rect_v.position.x + 12, rect_v.position.y + 20),
				String(v["name"]).to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 12,
				C_ACCENT if equipped else C_TEXT)
			# One-line stat strip (label size).
			var stat_strs: Array = []
			var rm := float(v.get("range_mul", 1.0))
			var cm := float(v.get("cd_mul", 1.0))
			var dm := float(v.get("damage_mul", 1.0))
			if abs(rm - 1.0) > 0.001:
				stat_strs.append("RNG %+.0f%%" % ((rm - 1.0) * 100.0))
			if abs(cm - 1.0) > 0.001:
				stat_strs.append("RPM %+.0f%%" % ((1.0 / cm - 1.0) * 100.0))
			if abs(dm - 1.0) > 0.001:
				stat_strs.append("DMG %+.0f%%" % ((dm - 1.0) * 100.0))
			var bcm := float(v.get("bias_capital_mul", 1.0))
			if abs(bcm - 1.0) > 0.001:
				stat_strs.append("vsCAP %+.0f%%" % ((bcm - 1.0) * 100.0))
			var ttm := float(v.get("torpedo_turn_mul", 1.0))
			if abs(ttm - 1.0) > 0.001:
				stat_strs.append("TURN %+.0f%%" % ((ttm - 1.0) * 100.0))
			var strip := " · ".join(stat_strs) if not stat_strs.is_empty() \
				else String(v.get("desc", ""))
			draw_string(font, Vector2(rect_v.position.x + 12, rect_v.position.y + 40),
				strip, HORIZONTAL_ALIGNMENT_LEFT, int(c2_w - 200), 9, C_DIM)
			# Cost as a C_INTEL buy chip / OWNED / STOCK tag, right-aligned.
			var cost_int: int = int(v.get("cost", 0))
			if cost_int == 0:
				var stk := "STOCK"
				var stk_w: float = font.get_string_size(stk,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
				draw_string(font,
					Vector2(rect_v.position.x + rect_v.size.x - 14 - stk_w,
						rect_v.position.y + 30),
					stk, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_DIM)
			elif owned:
				var own := "OWNED"
				var own_w: float = font.get_string_size(own,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
				draw_string(font,
					Vector2(rect_v.position.x + rect_v.size.x - 14 - own_w,
						rect_v.position.y + 30),
					own, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_GOOD)
			else:
				var afford := GameManager.score >= cost_int
				var chip := Rect2(rect_v.position.x + rect_v.size.x - 110.0,
					rect_v.position.y + (rect_v.size.y - 26.0) * 0.5, 96.0, 26.0)
				var chip_col := C_INTEL if afford else C_DANGER
				draw_rect(chip, Color(chip_col.r * 0.12, chip_col.g * 0.12,
					chip_col.b * 0.12, 1.0))
				draw_rect(chip, chip_col, false, 1.0)
				var chip_lbl := "%d PTS" % cost_int
				var cl_w: float = font.get_string_size(chip_lbl,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
				draw_string(font,
					Vector2(chip.position.x + (chip.size.x - cl_w) * 0.5,
						chip.position.y + 17.0),
					chip_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, chip_col)
			_armory_var_rects.append({
				"rect": rect_v, "slot_idx": _armory_selected_slot,
				"variant_id": vid,
			})
			vy += VAR_RH

	# ── FIXED STRIP: FRAME MODS (left) + PILOT/CAPTAIN PERKS (right) ─────
	# No scroll: both lists fit the strip via flow rows. Scroll rects are
	# parked on the strip with max=0 so the wheel router is a harmless no-op.
	var is_cap_wing: bool = (
		_armory_wing_idx >= 0 and _armory_wing_idx < GameManager.wings.size()
		and (GameManager.wings[_armory_wing_idx] as WingData).is_capital()
	)
	var picks_left := _armory_snapshot_picks - maxi(0,
		_armory_pending_perks.size() - _armory_snapshot_perks.size())
	var slots_total: int = pilot.perk_slots() if pilot else 0

	var strip_left_x := 24.0
	var strip_left_w := 600.0
	var strip_right_x := 640.0
	var strip_right_w := 616.0

	# FRAME MODS panel.
	_draw_armory_panel(strip_left_x, strip_y, strip_left_w, strip_h,
		"FRAME MODS  (%d/%d SLOTS)" % [_armory_pending_mods.size(),
			WingData.MAX_MOD_SLOTS])
	_armory_mod_rect = Rect2(strip_left_x, strip_y, strip_left_w, strip_h)
	_armory_mod_max = 0.0
	_armory_mod_scroll = 0.0
	var mod_keys: Array = Weapons.MOD_DEFS.keys()
	# Two columns of compact mod chips inside the strip.
	var mod_cols := 2
	var mod_cw := (strip_left_w - 24.0) / float(mod_cols)
	var mod_rh := 28.0
	var mod_x0 := strip_left_x + 12.0
	var mod_y0 := strip_y + 30.0
	for mi in mod_keys.size():
		var mid_s: String = mod_keys[mi]
		var mdef: Dictionary = Weapons.MOD_DEFS[mid_s]
		var equipped := _armory_pending_mods.has(mid_s)
		var owned := GameManager.owned_mods.has(mid_s)
		var col_i := mi % mod_cols
		var row_i := floori(float(mi) / float(mod_cols))
		var rect_m := Rect2(mod_x0 + float(col_i) * mod_cw,
			mod_y0 + float(row_i) * (mod_rh + 4.0), mod_cw - 8.0, mod_rh)
		var bg3: Color
		var bdr3: Color
		if equipped:
			bg3 = C_PANEL_HI; bdr3 = C_ACCENT
		elif owned:
			bg3 = C_PANEL; bdr3 = C_BORDER
		else:
			bg3 = C_PANEL
			bdr3 = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.4)
		draw_rect(rect_m, bg3)
		draw_rect(rect_m, bdr3, false, 1.5 if equipped else 1.0)
		if equipped:
			draw_rect(Rect2(rect_m.position.x, rect_m.position.y, 3.0, rect_m.size.y),
				C_ACCENT)
		var mname: String = String(mdef["name"]).to_upper()
		var mcol := C_ACCENT if equipped else (C_TEXT if owned else C_UNAVAIL)
		draw_string(font, Vector2(rect_m.position.x + 10, rect_m.position.y + 12),
			mname, HORIZONTAL_ALIGNMENT_LEFT, int(mod_cw - 70), 10, mcol)
		var tag_str := ""
		var tag_col := C_DIM
		if equipped:
			tag_str = "SLOTTED"; tag_col = C_ACCENT
		elif not owned:
			tag_str = "%d · SHOP" % int(mdef.get("cost", 0))
			tag_col = Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.85)
		elif _armory_pending_mods.size() < WingData.MAX_MOD_SLOTS:
			tag_str = "+ SLOT"; tag_col = C_GOOD
		else:
			tag_str = "FULL"; tag_col = C_DIM
		draw_string(font, Vector2(rect_m.position.x + 10, rect_m.position.y + 24),
			tag_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, tag_col)
		_armory_mod_rects.append({
			"rect": rect_m, "mod_id": mid_s,
			"equipped": equipped, "owned": owned,
		})

	# PILOT / CAPTAIN PERKS panel.
	var perk_panel_label: String = "CAPTAIN PERKS" if is_cap_wing else "PILOT PERKS"
	var perk_suffix := ""
	if pilot:
		perk_suffix = "  ·  \"%s\"  %d/%d  ·  %d PICKS" % [
			pilot.callsign, _armory_pending_perks.size(), slots_total, picks_left]
	_draw_armory_panel(strip_right_x, strip_y, strip_right_w, strip_h,
		perk_panel_label + perk_suffix)
	_armory_perk_rect = Rect2(strip_right_x, strip_y, strip_right_w, strip_h)
	_armory_perk_max = 0.0
	_armory_perk_scroll = 0.0
	var perk_catalog: Dictionary = (
		Weapons.CAPITAL_PERK_DEFS if is_cap_wing else Weapons.PERK_DEFS
	)
	var perk_keys: Array = perk_catalog.keys()
	var perk_cols := 2
	var perk_cw := (strip_right_w - 24.0) / float(perk_cols)
	var perk_rh := 28.0
	var perk_x0 := strip_right_x + 12.0
	var perk_y0 := strip_y + 30.0
	for pi in perk_keys.size():
		var pid_s: String = perk_keys[pi]
		var pdef: Dictionary = perk_catalog[pid_s]
		var equipped := _armory_pending_perks.has(pid_s)
		var rank_req: int = int(pdef.get("rank_req", 1))
		var rank_ok := pilot != null and pilot.skill_level >= rank_req
		var col_i := pi % perk_cols
		var row_i := floori(float(pi) / float(perk_cols))
		var rect_p := Rect2(perk_x0 + float(col_i) * perk_cw,
			perk_y0 + float(row_i) * (perk_rh + 4.0), perk_cw - 8.0, perk_rh)
		var bgp: Color
		var bdrp: Color
		if equipped:
			bgp = C_PANEL_HI; bdrp = C_ACCENT
		elif rank_ok:
			bgp = C_PANEL; bdrp = C_BORDER
		else:
			bgp = C_PANEL
			bdrp = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.4)
		draw_rect(rect_p, bgp)
		draw_rect(rect_p, bdrp, false, 1.5 if equipped else 1.0)
		if equipped:
			draw_rect(Rect2(rect_p.position.x, rect_p.position.y, 3.0, rect_p.size.y),
				C_ACCENT)
		var pname: String = String(pdef["name"]).to_upper()
		var pcol := C_ACCENT if equipped else (C_TEXT if rank_ok else C_UNAVAIL)
		draw_string(font, Vector2(rect_p.position.x + 10, rect_p.position.y + 12),
			pname, HORIZONTAL_ALIGNMENT_LEFT, int(perk_cw - 80), 10, pcol)
		var ptag := ""
		var ptag_col := C_DIM
		if equipped:
			ptag = "EQUIPPED"; ptag_col = C_ACCENT
		elif not rank_ok:
			ptag = "RANK %d REQ" % rank_req
			ptag_col = Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.85)
		elif picks_left > 0 and _armory_pending_perks.size() < slots_total:
			ptag = "+ EQUIP"; ptag_col = C_GOOD
		else:
			ptag = "NO PICKS" if picks_left <= 0 else "FULL"
			ptag_col = C_WARN
		draw_string(font, Vector2(rect_p.position.x + 10, rect_p.position.y + 24),
			ptag, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, ptag_col)
		_armory_perk_rects.append({
			"rect": rect_p, "perk_id": pid_s,
			"equipped": equipped, "rank_ok": rank_ok,
		})

	# ── Bottom bar ──────────────────────────────────────────────────────
	var by := 720.0 - BOTTOM_H
	draw_rect(Rect2(0, by, 1280, BOTTOM_H), Color(0.03, 0.05, 0.04, 0.95))
	draw_line(Vector2(0, by), Vector2(1280, by), C_BORDER, 1.0)

	# RESET — neutral.
	_armory_reset_rect = Rect2(24, by + 8, 160, 40)
	_draw_button(font, _armory_reset_rect, "RESET",
		1 if _armory_reset_hover else 0, C_TEXT)

	# Live pending cost (centered).
	var cost := _armory_pending_cost()
	var cost_str := "PENDING COST: %d PTS" % cost
	var cost_col: Color
	if cost == 0:
		cost_col = C_DIM
	elif GameManager.score >= cost:
		cost_col = C_ACCENT
	else:
		cost_col = C_DANGER
	var csz: float = font.get_string_size(cost_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
	draw_string(font, Vector2(640.0 - csz * 0.5, by + 35),
		cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, cost_col)

	# CANCEL — neutral.
	_armory_cancel_rect = Rect2(880, by + 8, 160, 40)
	_draw_button(font, _armory_cancel_rect, "CANCEL",
		1 if _armory_cancel_hover else 0, C_TEXT)

	# APPLY — primary action, shows the live pending cost ("APPLY −80").
	_armory_apply_rect = Rect2(1064, by + 6, 192, 44)
	var can_apply := cost == 0 or GameManager.score >= cost
	var abg := C_LCH_HOV if (_armory_apply_hover and can_apply) else C_LCH_IDLE
	var abdr := C_LCH_BDR if can_apply else C_BORDER
	var atxt := C_LCH_TXT if can_apply else C_DIM
	if can_apply:
		var pa: float = 0.65 + float(abs(sin(_pulse))) * 0.35
		abdr = Color(C_LCH_BDR.r, C_LCH_BDR.g, C_LCH_BDR.b, pa)
	draw_rect(_armory_apply_rect, abg)
	draw_rect(_armory_apply_rect, abdr, false, 1.5)
	var albl := "[ APPLY −%d ]" % cost if cost > 0 else "[ APPLY ]"
	var albl_w: float = font.get_string_size(albl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	draw_string(font,
		Vector2(_armory_apply_rect.position.x \
			+ (_armory_apply_rect.size.x - albl_w) * 0.5,
			by + 31),
		albl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, atxt)


func _draw_armory_panel(x: float, y: float, w: float, h: float,
		title: String) -> void:
	draw_rect(Rect2(x, y, w, h), C_PANEL)
	draw_rect(Rect2(x, y, w, h), C_BORDER, false, 1.0)
	# Header band: raised fill + left accent stripe + label.
	draw_rect(Rect2(x, y, w, 22), C_PANEL_HI)
	draw_rect(Rect2(x, y, 3.0, 22), C_ACCENT)
	draw_line(Vector2(x, y + 22), Vector2(x + w, y + 22), C_BORDER, 1.0)
	draw_string(ThemeDB.fallback_font, Vector2(x + 12, y + 16),
		title, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)


func _armory_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var p: Vector2 = event.position
		var prev_a := _armory_apply_hover
		var prev_c := _armory_cancel_hover
		var prev_r := _armory_reset_hover
		_armory_apply_hover  = _armory_apply_rect.has_point(p)
		_armory_cancel_hover = _armory_cancel_rect.has_point(p)
		_armory_reset_hover  = _armory_reset_rect.has_point(p)
		if prev_a != _armory_apply_hover or prev_c != _armory_cancel_hover \
				or prev_r != _armory_reset_hover:
			queue_redraw()

	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_close_armory(false)
		return

	# Scroll wheel — routed by which panel the cursor is over.
	if event is InputEventMouseButton and event.pressed \
			and (event.button_index == MOUSE_BUTTON_WHEEL_UP \
				or event.button_index == MOUSE_BUTTON_WHEEL_DOWN):
		var dir: float = -1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0
		var p: Vector2 = event.position
		if _armory_var_rect.has_point(p):
			_armory_var_scroll = clampf(
				_armory_var_scroll + dir * 60.0, 0.0, _armory_var_max)
			queue_redraw()
			return
		if _armory_slot_rect.has_point(p):
			_armory_slot_scroll = clampf(
				_armory_slot_scroll + dir * 44.0, 0.0, _armory_slot_max)
			queue_redraw()
			return
		if _armory_mod_rect.has_point(p):
			_armory_mod_scroll = clampf(
				_armory_mod_scroll + dir * 33.0, 0.0, _armory_mod_max)
			queue_redraw()
			return
		if _armory_perk_rect.has_point(p):
			_armory_perk_scroll = clampf(
				_armory_perk_scroll + dir * 33.0, 0.0, _armory_perk_max)
			queue_redraw()
			return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		_handle_armory_click(event.position)


func _handle_armory_click(p: Vector2) -> void:
	# Bottom-bar buttons
	if _armory_apply_rect.has_point(p):
		var cost := _armory_pending_cost()
		if cost == 0 or GameManager.score >= cost:
			_close_armory(true)
		return
	if _armory_cancel_rect.has_point(p):
		_close_armory(false)
		return
	if _armory_reset_rect.has_point(p):
		_armory_pending_choices = _armory_snapshot_choices.duplicate()
		_armory_pending_mods    = _armory_snapshot_mods.duplicate()
		_armory_pending_perks   = _armory_snapshot_perks.duplicate()
		queue_redraw()
		return

	# Hardpoint slot rows — select
	for sr in _armory_slot_rects:
		var entry: Dictionary = sr
		if (entry["rect"] as Rect2).has_point(p):
			_armory_selected_slot = int(entry["slot_idx"])
			_armory_var_scroll = 0.0
			queue_redraw()
			return

	# Variant rows — equip (bounded by score for unowned variants)
	for vr in _armory_var_rects:
		var entry: Dictionary = vr
		if not (entry["rect"] as Rect2).has_point(p):
			continue
		var slot_idx: int = int(entry["slot_idx"])
		var variant_id: String = String(entry["variant_id"])
		var classes := _armory_slot_classes()
		if slot_idx >= classes.size():
			return
		var slot_class: String = classes[slot_idx]
		var stock_id: String = _armory_stock_id(slot_class)
		var owned := (variant_id == stock_id) \
			or GameManager.is_variant_owned(slot_class, variant_id)
		var prev_choice: String = String(_armory_pending_choices[slot_idx])
		_armory_pending_choices[slot_idx] = variant_id
		if not owned:
			var new_cost := _armory_pending_cost()
			if GameManager.score < new_cost:
				_armory_pending_choices[slot_idx] = prev_choice
				return
		queue_redraw()
		return

	# Mod rows — slot/unslot
	for mr in _armory_mod_rects:
		var entry: Dictionary = mr
		if not (entry["rect"] as Rect2).has_point(p):
			continue
		var mod_id: String = String(entry["mod_id"])
		var equipped: bool = bool(entry["equipped"])
		var owned: bool    = bool(entry["owned"])
		if equipped:
			_armory_pending_mods.erase(mod_id)
		elif owned and _armory_pending_mods.size() < WingData.MAX_MOD_SLOTS:
			_armory_pending_mods.append(mod_id)
		queue_redraw()
		return

	# Perk rows — slot/unslot
	if _armory_wing_idx < 0 or _armory_wing_idx >= GameManager.wings.size():
		return
	var pilot: PilotData = GameManager.wings[_armory_wing_idx].pilot
	if pilot == null:
		return
	for pr in _armory_perk_rects:
		var entry: Dictionary = pr
		if not (entry["rect"] as Rect2).has_point(p):
			continue
		var perk_id: String = String(entry["perk_id"])
		var equipped: bool = bool(entry["equipped"])
		var rank_ok: bool  = bool(entry["rank_ok"])
		if equipped:
			_armory_pending_perks.erase(perk_id)
		elif rank_ok:
			var picks_used := maxi(0,
				_armory_pending_perks.size() - _armory_snapshot_perks.size())
			var picks_left := _armory_snapshot_picks - picks_used
			if picks_left > 0 \
					and _armory_pending_perks.size() < pilot.perk_slots():
				_armory_pending_perks.append(perk_id)
		queue_redraw()
		return
