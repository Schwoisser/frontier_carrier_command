class_name StrategicOverlay
extends Control

# Strategic-map overlay (Part 3 of the persistent-tactical-hub refactor).
#
# Hosted on the TacticalView overlay CanvasLayer (layer 50) by open_overlay().
# Replaces the legacy BaseScreen as the surface where the player surveys the war
# and DESIGNATES a mission target. It does NOT swap scenes and writes no state —
# DESIGNATE emits `designated`, the host submits a DESIGNATE_MISSION command
# (spec §11.5) and closes the overlay; the player then physically flies
# sector-by-sector to the target via Part 2 travel jump points.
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
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Factions     = preload("res://scripts/data/Factions.gd")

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
const C_PRIMARY    := Color(1.00, 0.70, 0.10)   # mission-target accent (orange)
const C_BTN_IDLE   := Color(0.06, 0.22, 0.14)
const C_BTN_HOVER  := Color(0.10, 0.38, 0.22)
const C_BTN_BORDER := Color(0.22, 0.88, 0.48)
const C_BTN_TEXT   := Color(0.28, 1.00, 0.55)
# Elevation-fill + intel tokens (board palette additions — draw-trivial tints).
const C_PANEL      := Color(0.039, 0.086, 0.125)
const C_PANEL_HI   := Color(0.071, 0.133, 0.184)
const C_INTEL      := Color(0.310, 0.769, 0.878)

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
# host on open so the candidates reflect the live war state each time. Same
# generator call the DESIGNATE_MISSION apply path uses, so the pick resolves to
# the same candidate on every client.
func _regenerate_candidates() -> void:
	_mission_options = CampaignCmds.mission_candidates(
		CampaignCmds.side_of(GameManager.local_peer_id))
	_selected_idx = 0
	var sel := _current_mission()
	if sel and _map:
		_map.set_selected(sel.target_sector_idx)
	queue_redraw()


func _draw() -> void:
	var font := ThemeDB.fallback_font

	# Side panel background — C_PANEL elevation tier over the world scrim.
	draw_rect(Rect2(PANEL_X - 6, 0, PANEL_W + 6, SCREEN_H), C_PANEL)
	draw_line(Vector2(PANEL_X - 6, 0), Vector2(PANEL_X - 6, SCREEN_H), C_BORDER, 2.0)

	var px := PANEL_X - 4
	var pw := PANEL_W + 4
	var y := 8.0

	# ── CARRIER STATUS panel ─────────────────────────────────────────────
	var stat_h := 96.0
	UIChrome.draw_panel_chrome(self, px, y, pw, stat_h)
	UIChrome.draw_kv_band(self, px, y, pw, "CARRIER STATUS", C_ACCENT)
	_draw_side_factions(font, px + pw - 8.0, y + 12.0)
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
	var cur_idx := GameManager.current_sector_idx
	var cur_name := _sector_name(cur_idx)
	var cur_label := cur_name
	var loc_col := C_ACCENT
	var sectors_arr: Array = WarStateManager.sectors
	if cur_idx >= 0 and cur_idx < sectors_arr.size():
		var cs: SectorData = sectors_arr[cur_idx]
		cur_label = "%s (%s)" % [cur_name, cs.control_label()]
		loc_col = _control_color(cs.control)
	UIChrome.draw_stat_line(self, font, px, y + 22.0, pw, "SECTOR", cur_label, loc_col)
	y += loc_h + 6

	# ── MISSION OPTIONS ───────────────────────────────────────────────────
	if not _mission_options.is_empty():
		y = _draw_mission_options(y, font)

	# ── SECTOR INTEL ─────────────────────────────────────────────────────
	y = _draw_sector_intel(y, font)

	# FLEET MOVEMENTS (M5 — largest current NPC task forces)
	y = _draw_fleet_movements(y, font)

	# COMMANDERS (M5 — per-commander side / sector / mission)
	y = _draw_commanders_panel(y, font)

	# ── SAVE & QUIT TO MENU button (above the DESIGNATE/CLOSE strip) ─────
	# Persists the campaign and exits to MainMenu. Warn-tinted so it reads as
	# a session exit, not an in-overlay dismiss like CLOSE.
	_btn_quit = Rect2(PANEL_X, SCREEN_H - 62, PANEL_W - 4, 24)
	var q_bg: Color  = Color(0.14, 0.12, 0.03, 0.9) if _btn_quit_hover else C_PANEL_HI
	var q_bdr: Color = C_WARN if _btn_quit_hover else Color(C_WARN.r, C_WARN.g, C_WARN.b, 0.55)
	var q_text: Color = C_WARN if _btn_quit_hover else Color(C_WARN.r, C_WARN.g, C_WARN.b, 0.85)
	draw_rect(_btn_quit, q_bg)
	draw_rect(_btn_quit, q_bdr, false, 1.0)
	draw_rect(Rect2(_btn_quit.position.x, _btn_quit.position.y, 2.0, _btn_quit.size.y), q_bdr)
	# A networked match never writes the save (SaveManager), so don't promise it.
	var q_lbl := "[ LEAVE MATCH ]" if NetManager.is_active() \
		else "[ SAVE & QUIT TO MENU ]"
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
	draw_rect(_btn_designate, dg_bdr, false, 1.5 if have_pick else 1.0)
	draw_rect(Rect2(_btn_designate.position.x, _btn_designate.position.y,
		3.0, _btn_designate.size.y), dg_bdr)
	var dg_lbl := "[ DESIGNATE > ]"
	var dg_size := font.get_string_size(dg_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	draw_string(font, Vector2(
			_btn_designate.position.x + (_btn_designate.size.x - dg_size.x) * 0.5,
			SCREEN_H - 14),
		dg_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, dg_text)

	# CLOSE — neutral idle button (C_PANEL idle / C_PANEL_HI hover)
	var cl_bg: Color  = C_PANEL_HI if _btn_close_hover else C_PANEL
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
		# A candidate targeting an enemy sector we have no intel on reads as
		# recon-locked: dashed-border card + centred REQUIRES RECON (purely a
		# visual cue — selection / designation still work).
		var recon_locked := not s.enemy_intel_visible()

		# ── Card fill + border — three-state ladder ──────────────────────────
		if is_sel:
			draw_rect(rect, C_PANEL_HI)
		else:
			draw_rect(rect, C_PANEL)

		if recon_locked and not is_sel:
			# Dashed dim border signals "scout this first".
			_dashed_rect(rect, C_DIM if not is_hov else C_ACCENT, 4.0, 3.0)
		elif is_sel:
			draw_rect(rect, C_ACCENT, false, 1.5)
			# 3 px accent left stripe.
			draw_rect(Rect2(rect.position.x, rect.position.y, 3.0, rect.size.y), C_ACCENT)
		elif is_hov:
			draw_rect(rect, C_ACCENT, false, 1.0)
		else:
			draw_rect(rect, C_BORDER, false, 1.0)

		var text_alpha: float = 1.0 if (is_sel or is_hov) else 0.78

		if recon_locked:
			# Type label dimmed + centred REQUIRES RECON, no detail rows.
			MissionBadge.draw(self, Vector2(rect.position.x + 18, rect.position.y + 14),
				m.mission_type, m.threat_level, 0.55)
			draw_string(font, Vector2(rect.position.x + 36, rect.position.y + 18),
				m.type_label(), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_DIM)
			var rl := "REQUIRES RECON"
			var rl_sz := font.get_string_size(rl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
			draw_string(font, Vector2(
					rect.position.x + (rect.size.x - rl_sz.x) * 0.5,
					rect.position.y + 44),
				rl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_WARN)
			y += card_h + gap
			continue

		# Row 1: badge + mission type label + threat PILL (right)
		MissionBadge.draw(self, Vector2(rect.position.x + 18, rect.position.y + 14),
			m.mission_type, m.threat_level, 0.55)
		var type_col: Color
		if m.is_critical:
			type_col = Color(C_PRIMARY.r, C_PRIMARY.g, C_PRIMARY.b, text_alpha)
		else:
			type_col = Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, text_alpha) if is_sel \
				else Color(C_TEXT.r, C_TEXT.g, C_TEXT.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 36, rect.position.y + 18),
			m.type_label(), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, type_col)
		_draw_pill(font, rect.position.x + rect.size.x - 8.0, rect.position.y + 14.0,
			m.threat_level, _threat_col(m.threat_level))

		# Row 2: sector name (left) + difficulty + hop count (right)
		var sec_col := Color(C_TEXT.r, C_TEXT.g, C_TEXT.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 12, rect.position.y + 36),
			s.sector_name, HORIZONTAL_ALIGNMENT_LEFT, pw - 130, 10, sec_col)
		var hops := _hops_to(m.target_sector_idx)
		var meta := "DIFF %d/5" % m.difficulty
		if hops >= 0:
			meta = "%d HOP%s · %s" % [hops, ("" if hops == 1 else "S"), meta]
		var dc := _diff_col(m.difficulty)
		dc.a = text_alpha
		var d_size := font.get_string_size(meta, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
		draw_string(font, Vector2(rect.position.x + rect.size.x - 12 - d_size.x,
			rect.position.y + 36), meta,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, dc)

		# Row 3: one-line objective (truncated)
		var obj_col := Color(C_DIM.r, C_DIM.g, C_DIM.b, text_alpha)
		draw_string(font, Vector2(rect.position.x + 12, rect.position.y + 50),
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


# ── FLEET MOVEMENTS panel (M5) ──────────────────────────────────────────────
# Lists the largest current NPC task forces (this tick's migration formations,
# largest first). Each row reads "FROM → TO" with a side-tinted SMALL/MEDIUM/
# LARGE pill so the player sees where the war is massing without parsing fleet
# counts. Renders nothing (zero-height) when no migration is in flight.
const MOVE_ROWS_MAX := 3

func _draw_fleet_movements(y: float, font: Font) -> float:
	var forms: Array = WarStateManager.top_migration_formations(MOVE_ROWS_MAX)
	if forms.is_empty():
		return y
	var px := PANEL_X - 4
	var pw := PANEL_W + 4
	var row_h := 16.0
	var panel_h := 24.0 + float(forms.size()) * row_h + 6.0

	UIChrome.draw_panel_chrome(self, px, y, pw, panel_h)
	UIChrome.draw_kv_band(self, px, y, pw, "FLEET MOVEMENTS", C_ACCENT)

	var ry := y + 30.0
	for f: Dictionary in forms:
		var from_name := _sector_name(int(f["from"]))
		var to_name := _sector_name(int(f["to"]))
		var side: int = int(f.get("side", 0))
		var sc: int = int(f.get("size_class", 1))
		var label: String = str(f.get("size_label", "SMALL"))
		var side_col: Color = C_ACCENT if side == 0 else C_DANGER
		# Route text — "FROM → TO", side-tinted, truncated to leave room for the pill.
		var route := "%s -> %s" % [from_name, to_name]
		draw_string(font, Vector2(px + 12, ry), route,
			HORIZONTAL_ALIGNMENT_LEFT, pw - 96, 9, side_col)
		# Size pill, right-anchored.
		_draw_pill(font, px + pw - 12.0, ry - 4.0, label, _move_size_col(sc, side_col))
		ry += row_h
	return y + panel_h + 6.0


# Size-class pill colour: dim the side colour for SMALL, full for LARGE so the
# pill brightness itself reads as task-force weight.
func _move_size_col(size_class: int, side_col: Color) -> Color:
	match size_class:
		3: return side_col
		2: return Color(side_col.r, side_col.g, side_col.b, 0.82)
	return Color(side_col.r, side_col.g, side_col.b, 0.55)


# The war's two side factions, "FED vs CAT", right-aligned to `right_x` on the
# baseline `base_y`: the local commander's side first in the friendly accent,
# the opposing side in the hostile one. Colour is the side, the tag the faction.
func _draw_side_factions(font: Font, right_x: float, base_y: float) -> void:
	var sides: Array = WarStateManager.side_factions
	if sides.size() < 2:
		return
	var mine: int = clampi(CampaignCmds.side_of(GameManager.local_peer_id), 0, 1)
	var parts: Array = [
		[Factions.tag(int(sides[mine])), C_ACCENT],
		["  vs  ", C_DIM],
		[Factions.tag(int(sides[1 - mine])), C_DANGER],
	]
	var total := 0.0
	for part: Array in parts:
		total += font.get_string_size(String(part[0]), HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	var x := right_x - total
	for part: Array in parts:
		var txt: String = String(part[0])
		var col: Color = part[1]
		draw_string(font, Vector2(x, base_y), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, col)
		x += font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x


# ── COMMANDERS panel (M5) ───────────────────────────────────────────────────
# One row per commander (human/bot, both sides): side tag, sector, and the
# commander's designated mission. Sectors holding ≥2 commanders earn a JOINT
# BATTLE badge. Reads the M0 commander registry when present; otherwise falls
# back to the single local human commander.
func _draw_commanders_panel(y: float, font: Font) -> float:
	var commanders: Array = _read_commanders()
	if commanders.is_empty():
		return y
	var px := PANEL_X - 4
	var pw := PANEL_W + 4
	var row_h := 16.0
	# Count commanders per sector for the JOINT BATTLE badge.
	var per_sector: Dictionary = {}
	for c: Dictionary in commanders:
		var si: int = int(c.get("sector", -1))
		per_sector[si] = int(per_sector.get(si, 0)) + 1

	var panel_h := 24.0 + float(commanders.size()) * row_h + 6.0
	UIChrome.draw_panel_chrome(self, px, y, pw, panel_h)
	UIChrome.draw_kv_band(self, px, y, pw, "COMMANDERS", C_ACCENT)

	var ry := y + 30.0
	for c: Dictionary in commanders:
		var side: int = int(c.get("side", 0))
		var is_bot: bool = bool(c.get("is_bot", false))
		var is_local: bool = bool(c.get("is_local", false))
		var si: int = int(c.get("sector", -1))
		var side_col: Color = C_ACCENT if side == 0 else C_DANGER
		# Glyph + name — ◇ human / □ bot, "(YOU)" suffix on the local human.
		var glyph := "[BOT]" if is_bot else "[HUM]"
		var nm: String = str(c.get("name", ""))
		if nm.is_empty():
			nm = "BOT" if is_bot else "CMDR"
		var who := "%s %s %s" % [glyph, Factions.tag(int(c.get("faction", Factions.DEFAULT))), nm]
		if is_local:
			who += " (YOU)"
		var name_col: Color = C_PRIMARY if is_local else side_col
		draw_string(font, Vector2(px + 12, ry), who,
			HORIZONTAL_ALIGNMENT_LEFT, pw - 140, 9, name_col)
		# Sector + JOINT BATTLE badge (right side).
		var sec_name := _sector_name(si)
		if int(per_sector.get(si, 0)) >= 2:
			var pill_left := _draw_pill(font, px + pw - 12.0, ry - 4.0, "JOINT BATTLE", C_WARN)
			var sz := font.get_string_size(sec_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
			draw_string(font, Vector2(pill_left - 6.0 - sz.x, ry), sec_name,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		else:
			var sz := font.get_string_size(sec_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
			draw_string(font, Vector2(px + pw - 12.0 - sz.x, ry), sec_name,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		ry += row_h
	return y + panel_h + 6.0


# Defensive commander reader — mirrors WarMapDisplay._read_commanders. Uses the
# M0 registry (GameManager.commanders()) when available, else synthesizes the
# single local human commander from the flat fields. Each entry:
# {sector, side, is_bot, is_local, name, designation, faction}.
func _read_commanders() -> Array:
	if GameManager.has_method("commanders"):
		var raw: Array = GameManager.commanders()
		var out: Array = []
		for ps in raw:
			out.append({
				"sector": _cmd_field(ps, "current_sector_idx", -1),
				"side": _cmd_field(ps, "side", 0),
				"is_bot": _cmd_field(ps, "is_bot", false),
				"is_local": int(_cmd_field(ps, "peer_id", -1)) == GameManager.local_peer_id,
				"name": str(_cmd_field(ps, "display_name", "")),
				"designation": int(_cmd_field(ps, "designated_mission_type", 0)),
				"faction": int(_cmd_field(ps, "faction", Factions.DEFAULT)),
			})
		return out
	return [{
		"sector": GameManager.current_sector_idx,
		"side": 0,
		"is_bot": false,
		"is_local": true,
		"name": "CMDR",
		"designation": GameManager.designated_mission_type,
		"faction": GameManager.faction,
	}]


func _cmd_field(ps: Object, field: String, fallback: Variant) -> Variant:
	if ps != null and field in ps:
		return ps.get(field)
	return fallback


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
	UIChrome.draw_kv_band(self, px, y, pw, "SECTOR INTEL — %s" % s.sector_name, C_ACCENT)

	# Row 1: control · strategic value (left) + scan / REVEALED pill (right)
	var row_y := y + 32.0
	var ctrl_col: Color = _control_color(s.control)
	draw_string(font, Vector2(px + 12, row_y),
		"%s · SV %d" % [s.control_label(), s.strategic_value],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, ctrl_col)
	# A live intel-reveal (RECON / SWEEP reward) shows a cyan [ REVEALED ] pill;
	# otherwise the scan-status pill (SCANNED / NO INTEL).
	if WarStateManager.is_sector_intel_revealed(idx):
		_draw_pill(font, px + pw - 12.0, row_y - 4.0, "REVEALED", C_INTEL)
	else:
		var pill := "SCANNED" if s.scanned else "NO INTEL"
		var pill_col: Color = C_ACCENT if s.scanned else C_WARN
		if not s.scanned and s.control == SectorData.SectorControl.ENEMY:
			pill_col = C_DANGER
		_draw_pill(font, px + pw - 12.0, row_y - 4.0, pill, pill_col)

	# Row 2: explicit FRIENDLY / ENEMY column heads + 1 px divider
	row_y += 18.0
	var col_w: float = (pw - 24.0) * 0.5
	var col_friendly_x: float = px + 12.0
	var col_enemy_x: float = px + 12.0 + col_w
	draw_string(font, Vector2(col_friendly_x, row_y),
		"FRIENDLY", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_ACCENT)
	draw_string(font, Vector2(col_enemy_x, row_y),
		"ENEMY", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DANGER)

	# Zebra fleet rows — alternating C_PANEL / C_PANEL_HI fill per class.
	var rows_top := row_y + 6.0
	var row_h := 16.0
	var rows_w: float = pw - 24.0
	var intel := s.enemy_intel_visible()
	for i in FLEET_CLASSES.size():
		var key: String = FLEET_CLASSES[i][0]
		var ry: float = rows_top + float(i) * row_h
		var zebra: Color = C_PANEL_HI if (i % 2 == 0) else C_PANEL
		draw_rect(Rect2(px + 8.0, ry, rows_w + 8.0, row_h), zebra)
		var label_y := ry + 12.0
		# Class label (left of the friendly column).
		draw_string(font, Vector2(col_friendly_x, label_y),
			key.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		# Friendly count (right-aligned within the friendly column).
		var f_count: int = int(s.friendly_fleet.get(key, 0))
		_draw_fleet_count(font, col_enemy_x - 14.0, label_y, f_count,
			C_TEXT if f_count > 0 else C_DIM)
		# Enemy count (right-aligned at the panel edge) — gated by intel.
		if intel:
			var e_count: int = int(s.enemy_fleet.get(key, 0))
			var e_col: Color = C_TEXT if e_count > 0 else C_DIM
			if key == "carriers" and e_count > 0:
				e_col = C_PRIMARY
			_draw_fleet_count(font, px + pw - 12.0, label_y, e_count, e_col)
		else:
			_draw_fleet_count(font, px + pw - 12.0, label_y, -1, C_DIM)

	# 1 px divider between the two count columns.
	draw_line(
		Vector2(col_enemy_x - 6.0, row_y - 8.0),
		Vector2(col_enemy_x - 6.0, rows_top + FLEET_CLASSES.size() * row_h),
		C_BORDER, 1.0)

	# REQUIRES RECON banner across the enemy column when there's no intel.
	if not intel:
		var box := Rect2(col_enemy_x + 6.0, rows_top,
			col_w - 18.0, FLEET_CLASSES.size() * row_h - 2.0)
		_dashed_rect(box, C_WARN, 4.0, 3.0)
		var msg := "REQUIRES RECON"
		var sz := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
		draw_string(font, Vector2(box.position.x + (box.size.x - sz.x) * 0.5,
			box.position.y + box.size.y * 0.5 + 3.0),
			msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_WARN)

	return y + panel_h + 6.0


# Right-aligned fleet count at right_x. A negative count renders as a dim "·"
# placeholder (used for the intel-gated enemy column).
func _draw_fleet_count(font: Font, right_x: float, baseline_y: float,
		count: int, col: Color) -> void:
	var label: String = "·" if count < 0 else ("—" if count == 0 else str(count))
	var sz := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
	draw_string(font, Vector2(right_x - sz.x, baseline_y),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)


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


# Stroked-capsule PILL — 1 px outline tinted by the semantic colour, a faint
# fill of the same hue, and a centred label at size 9. Right-anchored at
# (right_x, mid_y); returns the pill's left edge so callers can chain pills.
func _draw_pill(font: Font, right_x: float, mid_y: float,
		label: String, col: Color) -> float:
	var sz := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	var pw := sz.x + 14.0
	var ph := 15.0
	var x := right_x - pw
	var y := mid_y - ph * 0.5
	var rect := Rect2(x, y, pw, ph)
	draw_rect(rect, Color(col.r, col.g, col.b, 0.10))
	# Stadium caps — two arcs + a connecting body rect read as a capsule.
	var rad := ph * 0.5
	draw_arc(Vector2(x + rad, mid_y), rad, PI * 0.5, PI * 1.5, 10, col, 1.0)
	draw_arc(Vector2(x + pw - rad, mid_y), rad, -PI * 0.5, PI * 0.5, 10, col, 1.0)
	draw_line(Vector2(x + rad, y), Vector2(x + pw - rad, y), col, 1.0)
	draw_line(Vector2(x + rad, y + ph), Vector2(x + pw - rad, y + ph), col, 1.0)
	draw_string(font, Vector2(x + (pw - sz.x) * 0.5, mid_y + 3.0),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, col)
	return x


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
