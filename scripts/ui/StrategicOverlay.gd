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

const SectorGraph = preload("res://scripts/data/SectorGraph.gd")
const MissionBadge = preload("res://scripts/ui/MissionBadge.gd")
const UIChrome     = preload("res://scripts/ui/UIChrome.gd")
const Pal          = preload("res://scripts/render/TacticalPalette.gd")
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

# Palette (terminal green-on-dark radar look) — aliased onto TacticalPalette
# (Phase 3). Every token here was already byte-identical to the shared value,
# so these aliases change nothing on screen; the local names stay so the
# references below read unchanged.
const C_BORDER     = Pal.C_BORDER
const C_TEXT       = Pal.C_TEXT
const C_DIM        = Pal.C_DIM
const C_ACCENT     = Pal.C_ACCENT
const C_WARN       = Pal.C_WARN
const C_DANGER     = Pal.C_DANGER
const C_PRIMARY    = Pal.C_PRIMARY       # mission-target accent (orange)
const C_ALERT      = Pal.C_ALERT         # HIGH threat / DIFF 4 orange
const C_BTN_IDLE   = Pal.C_BTN_IDLE
const C_BTN_HOVER  = Pal.C_BTN_HOVER
const C_BTN_BORDER = Pal.C_BTN_BDR
const C_BTN_TEXT   = Pal.C_BTN_TEXT
# Elevation-fill + intel tokens (board palette additions — draw-trivial tints).
const C_PANEL      = Pal.C_PANEL
const C_PANEL_HI   = Pal.C_PANEL_HI
const C_INTEL      = Pal.C_INTEL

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


func _current_mission() -> MissionData:
	if _selected_idx < 0 or _selected_idx >= _mission_options.size():
		return null
	return _mission_options[_selected_idx]


func _process(_delta: float) -> void:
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
		UIChrome.pct_col(GameManager.carrier_hull_pct)); sy += 16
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
	# A networked match never writes the save (SaveManager), so don't promise it.
	var q_lbl := "[ LEAVE MATCH ]" if NetManager.is_active() \
		else "[ SAVE & QUIT TO MENU ]"
	# The 2 px stripe is drawn in EVERY state, in the state's own border
	# colour — hence STRIPE_ALWAYS and no stripe_col (it defaults to the
	# resolved border). baseline_pad 4.0 reproduces the hand-pinned y + 16 on
	# this 24 px rect; the helper's size-11 default would land at 3.96, i.e.
	# 0.04 px higher. Preserved rather than normalised, but it is an accident.
	var q_bdr: Color = C_WARN if _btn_quit_hover \
		else Color(C_WARN.r, C_WARN.g, C_WARN.b, 0.55)
	var q_txt: Color = C_WARN if _btn_quit_hover \
		else Color(C_WARN.r, C_WARN.g, C_WARN.b, 0.85)
	UIChrome.draw_button(self, font, _btn_quit, q_lbl,
		UIChrome.BtnState.HOVER if _btn_quit_hover else UIChrome.BtnState.IDLE,
		C_WARN, "", 11, {
			"fill": Color(0.14, 0.12, 0.03, 0.9) if _btn_quit_hover else C_PANEL_HI,
			"bdr": q_bdr,
			"txt": q_txt,
			"stripe_w": 2.0,
			"stripe_states": UIChrome.STRIPE_ALWAYS,
			"baseline_pad": 4.0,
		})

	# ── DESIGNATE / CLOSE buttons (fixed bottom of panel) ────────────────
	var strip_w := PANEL_W - 4
	var half := (strip_w - 4.0) * 0.5
	_btn_designate = Rect2(PANEL_X, SCREEN_H - 32, half, 26)
	_btn_close     = Rect2(PANEL_X + half + 4.0, SCREEN_H - 32, half, 26)

	# DESIGNATE — accent green (disabled-look when no candidate selected).
	# The C_BTN_* ladder, not the C_PANEL one, so every colour is an override;
	# what the helper carries is the geometry: fill, border, the 3 px stripe in
	# ALL THREE states (in that state's border colour), and the centred label.
	# Border width is 1.5 only while a candidate is picked, which the state
	# alone does not say — hence the explicit border_w.
	var have_pick := _current_mission() != null
	var dg_state: int
	var dg_style: Dictionary
	if not have_pick:
		dg_state = UIChrome.BtnState.DISABLED
		# Darker than the ladder's C_PANEL * 0.7, and a full-alpha border.
		dg_style = {"fill": Color(0.04, 0.07, 0.06, 0.85), "bdr": C_BORDER}
	elif _btn_designate_hover:
		dg_state = UIChrome.BtnState.HOVER
		dg_style = {"fill": C_BTN_HOVER, "bdr": C_BTN_BORDER, "txt": C_BTN_TEXT}
	else:
		dg_state = UIChrome.BtnState.IDLE
		dg_style = {
			"fill": C_BTN_IDLE,
			"bdr": Color(C_BTN_BORDER.r, C_BTN_BORDER.g, C_BTN_BORDER.b, 0.6),
			"txt": C_ACCENT,
		}
	dg_style["border_w"] = 1.5 if have_pick else 1.0
	dg_style["stripe_states"] = UIChrome.STRIPE_ALWAYS
	# y = SCREEN_H - 14 on a rect at SCREEN_H - 32, h 26 → mid + 5. The size-11
	# default would be mid + 3.96. Preserved; see the note on SAVE & QUIT.
	dg_style["baseline_pad"] = 5.0
	UIChrome.draw_button(self, font, _btn_designate, "[ DESIGNATE > ]",
		dg_state, C_ACCENT, "", 11, dg_style)

	# CLOSE — neutral idle button (C_PANEL idle / C_PANEL_HI hover). Its 2 px
	# stripe is C_DIM in both states, independent of the border, so it is the
	# one site that names stripe_col.
	UIChrome.draw_button(self, font, _btn_close, "[ CLOSE ]",
		UIChrome.BtnState.HOVER if _btn_close_hover else UIChrome.BtnState.IDLE,
		C_ACCENT, "", 11, {
			"fill": C_PANEL_HI if _btn_close_hover else C_PANEL,
			"bdr": C_DIM if _btn_close_hover else C_BORDER,
			"txt": C_TEXT if _btn_close_hover else C_DIM,
			"stripe_w": 2.0,
			"stripe_states": UIChrome.STRIPE_ALWAYS,
			"stripe_col": C_DIM,
			"baseline_pad": 5.0,
		})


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
			UIChrome.draw_dashed_rect(self, rect,
				C_DIM if not is_hov else C_ACCENT, 4.0, 3.0)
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
		UIChrome.draw_pill_right(self, font,
			rect.position.x + rect.size.x - 8.0, rect.position.y + 14.0,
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
		var label: String = _move_size_label(sc)
		var side_col: Color = C_ACCENT if side == 0 else C_DANGER
		# Route text — "FROM → TO", side-tinted, truncated to leave room for the pill.
		var route := "%s -> %s" % [from_name, to_name]
		draw_string(font, Vector2(px + 12, ry), route,
			HORIZONTAL_ALIGNMENT_LEFT, pw - 96, 9, side_col)
		# Size pill, right-anchored.
		UIChrome.draw_pill_right(self, font, px + pw - 12.0, ry - 4.0,
			label, _move_size_col(sc, side_col))
		ry += row_h
	return y + panel_h + 6.0


# SMALL / MEDIUM / LARGE wording for a 1-3 size_class. Pairs with
# _move_size_col — both map the sim's numeric size class to presentation, which
# is why the wording lives here and not on WarStateManager (a sim autoload has
# no business returning UI strings, let alone stamping them into sim data).
func _move_size_label(size_class: int) -> String:
	match size_class:
		3: return "LARGE"
		2: return "MEDIUM"
	return "SMALL"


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
	var commanders: Array = GameManager.commander_views()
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
			var pill_left := UIChrome.draw_pill_right(self, font,
				px + pw - 12.0, ry - 4.0, "JOINT BATTLE", C_WARN)
			var sz := font.get_string_size(sec_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
			draw_string(font, Vector2(pill_left - 6.0 - sz.x, ry), sec_name,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		else:
			var sz := font.get_string_size(sec_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
			draw_string(font, Vector2(px + pw - 12.0 - sz.x, ry), sec_name,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		ry += row_h
	return y + panel_h + 6.0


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
		UIChrome.draw_pill_right(self, font, px + pw - 12.0, row_y - 4.0,
			"REVEALED", C_INTEL)
	else:
		var pill := "SCANNED" if s.scanned else "NO INTEL"
		var pill_col: Color = C_ACCENT if s.scanned else C_WARN
		if not s.scanned and s.control == SectorData.SectorControl.ENEMY:
			pill_col = C_DANGER
		UIChrome.draw_pill_right(self, font, px + pw - 12.0, row_y - 4.0,
			pill, pill_col)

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
		# Canonical zebra parity raises the ODD rows (Phase 3 owner decision);
		# this copy used to raise the even ones, so the intel table's striping
		# is inverted from before. UIChrome.zebra_col(i, false) restores it.
		draw_rect(Rect2(px + 8.0, ry, rows_w + 8.0, row_h), UIChrome.zebra_col(i))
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
		UIChrome.draw_dashed_rect(self, box, C_WARN, 4.0, 3.0)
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
			dismissed.emit()
			get_viewport().set_input_as_handled()
			return
		if _btn_quit.has_point(event.position):
			SoundManager.ui_click()
			quit_to_menu.emit()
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
		dismissed.emit()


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
	designated.emit(m)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# BFS hop count from the carrier's current sector to a target. Returns -1 when
# unreachable / unknown. Mirrors WarMapDisplay's route BFS for the card readout.
func _hops_to(target_idx: int) -> int:
	# -1 means "no route" here — the caller tests `hops >= 0`.
	return SectorGraph.hops(WarStateManager.sectors,
		GameManager.current_sector_idx, target_idx, -1)


func _sector_name(idx: int) -> String:
	var sectors: Array = WarStateManager.sectors
	if idx < 0 or idx >= sectors.size():
		return "—"
	return sectors[idx].sector_name


# Strategic surface -> the semantic trio (TacticalPalette §3); the out-of-range
# fallback is C_TEXT either way.
func _control_color(control: int) -> Color:
	return UIChrome.control_color(control, Pal.CTRL_STRATEGIC)


func _diff_col(diff: int) -> Color:
	if diff >= 5: return C_DANGER
	if diff >= 4: return C_ALERT
	if diff >= 3: return C_WARN
	return C_ACCENT


func _threat_col(threat: String) -> Color:
	match threat:
		"CRITICAL": return C_DANGER
		"HIGH":     return C_ALERT
		"MEDIUM":   return C_WARN
		"LOW":      return C_TEXT
	return C_DIM
