extends Node2D

const UIChrome = preload("res://scripts/ui/UIChrome.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")

# =============================================================================
#  DebriefScreen — mission debrief
#  Single full-width panel: mission outcome, pilot / wing reports, war state.
#  Refit/upgrades and shop now live in LoadoutScreen.
#
#  Persistent-hub flow (Part 8): hosted as an in-tactical overlay. The Continue
#  button no longer swaps to the BASE scene — it emits `dismissed`, which the
#  TacticalView host uses to close the overlay and leave the player IN the live
#  sector (no auto-repair; hull is shown + a drydock hint).
# =============================================================================

# Emitted when the player presses RESUME — the overlay host closes the debrief
# and the player stays in the current sector (no scene swap, no repair).
signal dismissed

const LEFT_W    := 1248.0   # full-width single panel — refit/upgrades moved to LoadoutScreen shop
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

# §UI-pass elevation + intel tokens (procedural fill tiers — no shadows).
const C_PANEL    := Color(0.039, 0.086, 0.125)
const C_PANEL_HI := Color(0.071, 0.133, 0.184)
const C_INTEL    := Color(0.310, 0.769, 0.878)

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _data: Dictionary = {}

# Continue button
var _btn_cont       := Rect2()
var _cont_hover     := false

var _pulse := 0.0


# ---------------------------------------------------------------------------
# Ready
# ---------------------------------------------------------------------------

func _ready() -> void:
	_data = GameManager.debrief_data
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
	_draw_continue(font)


# §15 head: title (sector · mission_type) + verdict badge, dashed bottom rule
func _draw_head(font: Font) -> float:
	var y := 12.0
	var sector: String       = _data.get("sector_name",  "—")
	var mission: String      = _data.get("mission_type", "—")
	var outcome: String      = _data.get("outcome", "unknown")
	var won := outcome == "success"
	var vc := C_SUCCESS if won else C_FAILURE

	# Title: SECTOR · MISSION_TYPE (accent, large)
	var title := "%s · %s" % [sector.to_upper(), mission.to_upper()]
	draw_string(font, Vector2(20, y + 22), title,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 22, C_ACCENT)
	# Subtitle — light gray meta
	var sub := "// MISSION DEBRIEF · WAR TICK %d · DURATION %s" % [
		_data.get("war_ticks", 0), _format_duration(_data.get("duration", 0.0))]
	draw_string(font, Vector2(20, y + 42), sub,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)

	# Verdict badge — right-aligned, accent (success) or danger (failure) box
	# with a GLOW-RING pulse (three concentric draw_arc rings, alpha 0.20/0.40/0.85).
	var v_label := "VICTORY" if won else "DEFEAT"
	var v_w := 180.0
	var v_x := 1280.0 - 20.0 - v_w
	var v_rect := Rect2(v_x, y + 6, v_w, 40)
	var pulse_a: float = 0.65 + abs(sin(_pulse)) * 0.35
	draw_rect(v_rect, Color(vc.r, vc.g, vc.b, 0.12))
	draw_rect(v_rect, Color(vc.r, vc.g, vc.b, pulse_a), false, 1.5)
	# Glow ring centred on the badge's left margin — concentric alpha arcs.
	var ring_c := Vector2(v_x + 22.0, v_rect.position.y + v_rect.size.y * 0.5)
	var rb: float = 0.55 + abs(sin(_pulse)) * 0.45
	draw_arc(ring_c, 16.0, 0.0, TAU, 28, Color(vc.r, vc.g, vc.b, 0.20 * rb), 1.0)
	draw_arc(ring_c, 11.0, 0.0, TAU, 24, Color(vc.r, vc.g, vc.b, 0.40 * rb), 1.0)
	draw_arc(ring_c, 6.5, 0.0, TAU, 20, Color(vc.r, vc.g, vc.b, 0.85 * rb), 1.4)
	var v_size := font.get_string_size(v_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 18)
	draw_string(font, Vector2(v_x + 40.0 + (v_w - 40.0 - v_size.x) * 0.5, y + 32),
		v_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, vc)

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
	_draw_section_band(font, px, y, pw, "OUTCOMES")
	var sy := y + 22.0
	var ri := 0   # zebra index
	var st: int = _data.get("supply_tier", 1)
	var st_bef: int = _data.get("supply_tier_before", 1)
	var st_col := C_ACCENT if st >= st_bef else C_DANGER
	var st_str := "T%d" % st if st == st_bef else "T%d -> T%d" % [st_bef, st]
	var won: bool = str(_data.get("outcome", "")) == "success"
	var primary: String = "DESTROYED" if won else "SURVIVED"
	var primary_col := C_ACCENT if won else C_DANGER
	_zebra_fill(px, sy, pw, 18.0, ri); ri += 1
	_stat_line(font, px, sy, pw, "PRIMARY TARGET", primary, primary_col); sy += 18
	_zebra_fill(px, sy, pw, 18.0, ri); ri += 1
	_stat_line(font, px, sy, pw, "SCORE GAINED",
		"+%d" % int(_data.get("score_gained", 0)), C_ACCENT); sy += 18
	_zebra_fill(px, sy, pw, 18.0, ri); ri += 1
	_stat_line(font, px, sy, pw, "TOTAL SCORE",
		"%d PTS" % int(_data.get("total_score", 0)), C_TEXT); sy += 18
	_zebra_fill(px, sy, pw, 18.0, ri); ri += 1
	_stat_line(font, px, sy, pw, "SUPPLY TIER", st_str, st_col); sy += 18
	var hull_pct := float(_data.get("hull_pct_at_rtb", 1.0))
	var hull_col := C_ACCENT if hull_pct >= 0.6 else (C_WARN if hull_pct >= 0.3 else C_DANGER)
	_zebra_fill(px, sy, pw, 18.0, ri); ri += 1
	_stat_line(font, px, sy, pw, "CARRIER HULL",
		"%.0f%%" % (hull_pct * 100.0), hull_col); sy += 18
	var losses: int = int(_data.get("friendly_losses", 0))
	_zebra_fill(px, sy, pw, 18.0, ri); ri += 1
	_stat_line(font, px, sy, pw, "FRIENDLY LOSSES",
		"%d" % losses, C_DANGER if losses > 0 else C_TEXT); sy += 18
	var killed: Dictionary = _data.get("enemy_killed", {})
	var k_total: int = (int(killed.get("frigates", 0))
		+ int(killed.get("destroyers", 0))
		+ int(killed.get("cruisers", 0))
		+ int(killed.get("support_carriers", 0))
		+ int(killed.get("carriers", 0)))
	var k_str: String
	if k_total == 0:
		k_str = "NONE"
	else:
		var parts: Array = []
		if int(killed.get("frigates", 0))         > 0: parts.append("%dF" % int(killed["frigates"]))
		if int(killed.get("destroyers", 0))       > 0: parts.append("%dD" % int(killed["destroyers"]))
		if int(killed.get("cruisers", 0))         > 0: parts.append("%dC" % int(killed["cruisers"]))
		if int(killed.get("support_carriers", 0)) > 0: parts.append("%dS" % int(killed["support_carriers"]))
		if int(killed.get("carriers", 0))         > 0: parts.append("%dK" % int(killed["carriers"]))
		k_str = " ".join(parts)
	_zebra_fill(px, sy, pw, 18.0, ri)
	_stat_line(font, px, sy, pw, "ENEMY DESTROYED", k_str,
		C_ACCENT if k_total > 0 else C_DIM)

	# WING PERFORMANCE panel
	var wp_y := y + outcomes_h + 12.0
	var wp_h := 220.0
	_draw_panel_chrome(px, wp_y, pw, wp_h)
	_draw_section_band(font, px, wp_y, pw, "WING PERFORMANCE")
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
			# Zebra fill behind the full 22 px row.
			_zebra_fill(px, ry, pw, 22.0, i)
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
	_draw_section_band(font, px, war_y, pw, "WAR UPDATE")
	var wy := war_y + 22.0
	var changes: Array = _data.get("sector_changes", [])
	if changes.is_empty():
		draw_string(font, Vector2(px + 12, wy + 16),
			"// NO CONTROL CHANGES",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	else:
		var wi := 0   # zebra index
		var row_h := 22.0
		for ch: Dictionary in changes:
			if wy + row_h > war_y + war_h - 4.0:
				break
			_zebra_fill(px, wy, pw, row_h, wi); wi += 1
			var from_col: Color  = _ctrl_col(ch.get("from", 0))
			var to_col: Color    = _ctrl_col(ch.get("to", 0))
			var from_lbl: String = _ctrl_lbl(ch.get("from", 0))
			var to_lbl: String   = _ctrl_lbl(ch.get("to", 0))
			# Sector name — left, label tier.
			draw_string(font, Vector2(px + 12, wy + 15),
				str(ch.get("name", "?")).to_upper(),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TEXT)
			# Control shift as two pills + arrow, right-aligned in the row.
			var pill_h := 16.0
			var pill_y := wy + (row_h - pill_h) * 0.5
			var to_w := maxf(font.get_string_size(to_lbl,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x + 22.0, 60.0)
			var from_w := maxf(font.get_string_size(from_lbl,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x + 22.0, 60.0)
			var to_x := px + pw - 12.0 - to_w
			var arrow_x := to_x - 24.0
			var from_x := arrow_x - 12.0 - from_w
			_draw_pill(font, from_x, pill_y, from_w, pill_h, from_lbl, from_col)
			draw_string(font, Vector2(arrow_x, wy + 15),
				">", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
			_draw_pill(font, to_x, pill_y, to_w, pill_h, to_lbl, to_col)
			wy += row_h


# ---------------------------------------------------------------------------
# Continue button
# ---------------------------------------------------------------------------

func _draw_continue(font: Font) -> void:
	# Footer bar with top border
	var fy := SCREEN_H - 56.0
	draw_rect(Rect2(0, fy, 1280, 56), Color(0.03, 0.05, 0.04, 0.95))
	draw_line(Vector2(0, fy), Vector2(1280, fy), C_BORDER, 1.0)

	# Persistent-hub: no auto-repair. Surface the carrier's current hull and a
	# drydock hint on the left of the footer so the player knows to repair at a
	# friendly base — the mission ending no longer heals the carrier.
	# Hull status is colour-coded; the repair hint is promoted to C_INTEL.
	var hull_pct := float(_data.get("hull_pct_at_rtb", GameManager.carrier_hull_pct))
	var hull_col: Color = C_ACCENT if hull_pct >= 0.6 else (C_WARN if hull_pct >= 0.3 else C_DANGER)
	var hull_tag: String
	if hull_pct >= 0.6:
		hull_tag = "NOMINAL"
	elif hull_pct >= 0.3:
		hull_tag = "BELOW NOMINAL"
	else:
		hull_tag = "CRITICAL"
	draw_string(font, Vector2(20, fy + 23),
		"CARRIER HULL %.0f%% — %s" % [hull_pct * 100.0, hull_tag],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hull_col)
	draw_string(font, Vector2(20, fy + 40),
		"> REPAIR AT DRYDOCK (FRIENDLY BASE) BEFORE THE NEXT STRIKE",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_INTEL)

	# Continue / resume button — stays in the live sector (no scene swap).
	_btn_cont = Rect2(420, fy + 8, 540, 40)
	var bg  := C_BTN_HOV if _cont_hover else C_BTN_IDLE
	var border_col: Color = C_BTN_BDR
	if _cont_hover:
		var pa: float = 0.65 + abs(sin(_pulse)) * 0.35
		border_col = Color(border_col.r, border_col.g, border_col.b, pa)
	draw_rect(_btn_cont, bg)
	draw_rect(_btn_cont, border_col, false, 1.4)
	# Left accent stripe
	draw_rect(Rect2(_btn_cont.position.x, _btn_cont.position.y, 2.0, _btn_cont.size.y),
		C_BTN_BDR)

	var lbl := "[ RESUME — STILL IN SECTOR ]"
	var lbl_col: Color = C_BTN_TXT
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
		if prev_cont != _cont_hover:
			queue_redraw()

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var p: Vector2 = event.position
		if _btn_cont.has_point(p):
			# Persistent-hub: leave the debrief overlay (host closes it) and stay
			# in the live sector. No scene swap, no carrier repair.
			dismissed.emit()
			return


# ---------------------------------------------------------------------------
# Draw helpers
# ---------------------------------------------------------------------------

func _draw_panel_chrome(x: float, y: float, w: float, h: float) -> void:
	UIChrome.draw_panel_chrome(self, x, y, w, h)


func _draw_kv_band(x: float, y: float, w: float, label: String,
		text_col: Color = C_ACCENT) -> void:
	UIChrome.draw_kv_band(self, x, y, w, label, text_col)


# §UI-pass section header band — C_PANEL_HI fill + 3 px left accent stripe.
func _draw_section_band(font: Font, x: float, y: float, w: float,
		label: String) -> void:
	draw_rect(Rect2(x, y, w, 18.0), C_PANEL_HI)
	draw_rect(Rect2(x, y, 3.0, 18.0), C_ACCENT)
	draw_string(font, Vector2(x + 12.0, y + 13.0), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)


# §UI-pass zebra-row fill — alternating C_PANEL / C_PANEL_HI per index.
func _zebra_fill(x: float, y: float, w: float, h: float, idx: int) -> void:
	draw_rect(Rect2(x, y, w, h), C_PANEL_HI if (idx % 2 == 0) else C_PANEL)


# §UI-pass stadium pill — stroked capsule with semantic tint + centred label 9.
func _draw_pill(font: Font, x: float, y: float, w: float, h: float,
		label: String, tint: Color) -> void:
	var r := h * 0.5
	var cy := y + r
	# Stroked capsule outline — two side arcs + top/bottom lines (fill: none).
	draw_arc(Vector2(x + r, cy), r, PI * 0.5, PI * 1.5, 14, tint, 1.0)
	draw_arc(Vector2(x + w - r, cy), r, -PI * 0.5, PI * 0.5, 14, tint, 1.0)
	draw_line(Vector2(x + r, y), Vector2(x + w - r, y), tint, 1.0)
	draw_line(Vector2(x + r, y + h), Vector2(x + w - r, y + h), tint, 1.0)
	var s := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	draw_string(font, Vector2(x + (w - s.x) * 0.5, cy + 3.5),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, tint)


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
