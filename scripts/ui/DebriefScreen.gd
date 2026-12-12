extends Node2D

const UIChrome = preload("res://scripts/ui/UIChrome.gd")
const Pal = preload("res://scripts/render/TacticalPalette.gd")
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
# Palette — aliased onto TacticalPalette (Phase 3). Every token here was
# already byte-identical to the shared value, so the aliases change nothing.
#
# The sector-control trio moved out: the debrief is a TACTICAL surface, so it
# reads Pal.CTRL_TACTICAL (blip green / C_WARN / blip red) through
# UIChrome.control_color. Its old contested yellow (0.90, 0.80, 0.10) was a
# fourth value existing nowhere else and is gone (owner decision).
# ---------------------------------------------------------------------------
const C_BG       = Pal.C_BG
const C_BORDER   = Pal.C_BORDER
const C_TEXT     = Pal.C_TEXT
const C_DIM      = Pal.C_DIM
const C_ACCENT   = Pal.C_ACCENT
const C_WARN     = Pal.C_WARN
const C_DANGER   = Pal.C_DANGER
const C_SUCCESS  = Pal.C_SUCCESS
const C_FAILURE  = Pal.C_FAILURE
const C_BTN_IDLE = Pal.C_BTN_IDLE
const C_BTN_HOV  = Pal.C_BTN_HOVER
const C_BTN_BDR  = Pal.C_BTN_BDR
const C_BTN_TXT  = Pal.C_BTN_TEXT

# §UI-pass elevation + intel tokens (procedural fill tiers — no shadows).
const C_PANEL    = Pal.C_PANEL
const C_PANEL_HI = Pal.C_PANEL_HI
const C_INTEL    = Pal.C_INTEL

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
	UIChrome.draw_dashed_rule(self, 20.0, 1260.0, y, C_BORDER)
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
	var hull_col := UIChrome.pct_col(hull_pct)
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
			# The producer (TacticalView._evaluate_wing_reports) supplies "tag" from
			# WingData.tag(). The fallback is a positional label only — never a guess
			# derived from "wing_type", which is a faction hull name.
			var tag: String = str(wr.get("tag", "W%d" % (i + 1)))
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
	var hull_col: Color = UIChrome.pct_col(hull_pct)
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
	var border_col: Color = C_BTN_BDR
	if _cont_hover:
		var pa: float = 0.65 + abs(sin(_pulse)) * 0.35
		border_col = Color(border_col.r, border_col.g, border_col.b, pa)
	# The 2 px stripe is drawn in BOTH states and stays at the solid token
	# while the border alpha pulses on hover — so stripe_col is named and only
	# `bdr` carries the pulse. border_w 1.4 and the y = fy + 33 baseline
	# (rect mid + 5, where the size-13 default would be mid + 4.68) are this
	# button's own: both reproduced, neither normalised.
	UIChrome.draw_button(self, font, _btn_cont, "[ RESUME — STILL IN SECTOR ]",
		UIChrome.BtnState.HOVER if _cont_hover else UIChrome.BtnState.IDLE,
		C_ACCENT, "", 13, {
			"fill": C_BTN_HOV if _cont_hover else C_BTN_IDLE,
			"bdr": border_col,
			"txt": C_BTN_TXT,
			"border_w": 1.4,
			"stripe_w": 2.0,
			"stripe_states": UIChrome.STRIPE_ALWAYS,
			"stripe_col": C_BTN_BDR,
			"baseline_pad": 5.0,
		})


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


# §UI-pass section header band — C_PANEL_HI fill + 3 px left accent stripe.
# 18 px band, size-11 label at x + 12, baseline y + h/2 + 4 — unchanged.
func _draw_section_band(font: Font, x: float, y: float, w: float,
		label: String) -> void:
	UIChrome.draw_header_band(self, font, x, y, w, label, C_ACCENT, 18.0, 11)


# §UI-pass zebra-row fill — alternating C_PANEL / C_PANEL_HI per index.
# CHANGED (Phase 3 owner decision): the canonical parity raises the ODD rows,
# so every table on this screen is striped the other way round from before.
# UIChrome.draw_zebra_row(..., false) restores the old parity.
func _zebra_fill(x: float, y: float, w: float, h: float, idx: int) -> void:
	UIChrome.draw_zebra_row(self, Rect2(x, y, w, h), idx)


# §UI-pass stadium pill — stroked capsule with semantic tint + centred label 9.
# No fill, 14-point arcs, baseline cy + 3.5 — unchanged.
func _draw_pill(font: Font, x: float, y: float, w: float, h: float,
		label: String, tint: Color) -> void:
	UIChrome.draw_pill(self, font, Rect2(x, y, w, h), label, tint,
		0.0, 9, 14, 3.5)


# Stat-line is +2 px lower in DebriefScreen than the shared default;
# wrap with a thin shim that adds 2 px to y for vertical alignment.
func _stat_line(font: Font, x: float, y: float, w: float,
		key: String, value: String, val_col: Color = C_TEXT) -> void:
	UIChrome.draw_stat_line(self, font, x, y + 2.0, w, key, value, val_col)


# Tactical surface -> the deeper BLIP trio (TacticalPalette §3). CHANGED:
# contested now reads C_WARN (0.92, 0.82, 0.12) instead of this screen's own
# (0.90, 0.80, 0.10), and an out-of-range control falls back to C_TEXT rather
# than C_DIM — SectorControl only ever produces 0-2, so nothing live hits it.
func _ctrl_col(control: int) -> Color:
	return UIChrome.control_color(control, Pal.CTRL_TACTICAL)


func _ctrl_lbl(control: int) -> String:
	match control:
		0: return "FRIENDLY"
		1: return "CONTESTED"
		2: return "ENEMY"
	return "?"
