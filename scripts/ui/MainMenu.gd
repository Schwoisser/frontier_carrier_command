extends Node2D

const Factions = preload("res://scripts/data/Factions.gd")
const FactionBrief = preload("res://scripts/ui/FactionBrief.gd")
const MainNav = preload("res://scripts/ui/MainNav.gd")
const Pal = preload("res://scripts/render/TacticalPalette.gd")
const UIChrome = preload("res://scripts/ui/UIChrome.gd")

# ---------------------------------------------------------------------------
# Layout constants — mirrors `Frontier Carrier Command UI.html`
# ---------------------------------------------------------------------------
const SCREEN_W := 1280.0
const SCREEN_H := 720.0
const CENTER   := Vector2(640.0, 360.0)

# Palette — tokens come from TacticalPalette (RefactorPlan Phase 3). Every one
# of these was already byte-identical to the canonical value, so aliasing them
# changes nothing on screen. C_ACCENT_HOT is this screen's name for the shared
# button-label green (Pal.C_BTN_TEXT).
const C_BG          := Pal.C_BG
const C_BG_DEEP     := Pal.C_BG_DEEP
const C_HEADER      := Pal.C_HEADER
const C_DIM         := Pal.C_DIM_MENU
const C_TEXT        := Pal.C_TEXT
const C_ACCENT      := Pal.C_ACCENT
const C_ACCENT_HOT  := Pal.C_BTN_TEXT
const C_DANGER      := Pal.C_DANGER
const C_PANEL       := Pal.C_PANEL
const C_PANEL_HI    := Pal.C_PANEL_HI

# File-specific. The two red chrome tints exist only here (the QUIT / overwrite
# ladder), and the menu backdrop grid is NOT the world radar grid that shares
# its name — see TacticalPalette section 2, which keeps the two deliberately
# apart. Left as literals so that documented split stays visible in a diff.
const C_GRID        := Color(0.08, 0.15, 0.12)
const C_GRID_FAINT  := Color(0.05, 0.10, 0.08)
const C_DANGER_BDR  := Color(0.60, 0.20, 0.20)
const C_DANGER_TEXT := Color(1.00, 0.46, 0.46)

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

# Faction panels — flank the button column: the player's on the left, the
# enemy's on the right. They apply to the three NEW GAME buttons; the SKIRMISH
# and MULTIPLAYER screens carry their own pickers. Each panel is a header band,
# a selector row (arrow box, NAME [TAG], arrow box), then the faction's blurb, strengths and weaknesses.
const FAC_W       := 320.0
const FAC_H       := 390.0     # stops above the footer line
const FAC_Y       := BTN_TOP_Y
const FAC_LEFT_X  := 60.0
const FAC_RIGHT_X := SCREEN_W - 60.0 - FAC_W
const FAC_PAD     := 12.0
const FAC_BAND_H  := 18.0
const FAC_ROW_Y   := 28.0      # selector row top, from the panel top
const FAC_ROW_H   := 26.0
const FAC_BODY_Y  := 66.0      # body text top, from the panel top
const FAC_INDENT  := 12.0      # list text indent past its + / − mark

# Enemy picker order. RANDOM (the default) is resolved from the campaign seed
# when the campaign starts, among the factions the player did not pick.
const ENEMY_CHOICES: Array[int] = [Factions.RANDOM, Factions.Id.FEDERATION,
	Factions.Id.CAVE_CATS, Factions.Id.LYCEUM, Factions.Id.LITANY]

enum FacHit { PLAYER_PREV, PLAYER_NEXT, ENEMY_PREV, ENEMY_NEXT }

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
var _btn_rects: Array[Rect2] = [Rect2(), Rect2(), Rect2(), Rect2(), Rect2(), Rect2(), Rect2()]
var _hover_idx: int = -1
var _confirm_until: int = -1      # msec; armed-for which BtnId (-1 = not armed)
var _confirm_btn: int = -1        # which NEW_* button armed the confirm
var _load_failed_until: int = 0   # msec
var _sweep_angle: float = 0.0

var _player_faction: int = Factions.DEFAULT
var _enemy_choice_idx: int = 0    # index into ENEMY_CHOICES (0 = RANDOM)
# Click targets, indexed by FacHit. The name between a panel's arrows also
# steps forward, so the NEXT rects cover it.
var _fac_rects: Array[Rect2] = [Rect2(), Rect2(), Rect2(), Rect2()]
var _fac_hover: int = -1          # FacHit under the cursor, -1 = none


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
	_draw_faction_panels(font)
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
	# Dashed rings at 320 / 420 — short arc segments, 6 points each.
	# The local copy this replaced never clamped its final dash to TAU, so the
	# loop (which accumulates in radians while the call sites divide 360 evenly
	# in DEGREES) always landed a few ULPs short and drew one extra dash over
	# the first one: a double-bright nick at 3 o'clock on both rings.
	# UIChrome.draw_dashed_ring clamps, so that nick is gone.
	UIChrome.draw_dashed_ring(self, CENTER, 320.0, col, 1.0, 3.0, 5.0, 6)
	UIChrome.draw_dashed_ring(self, CENTER, 420.0,
		Color(col.r, col.g, col.b, 0.4), 1.0, 2.0, 8.0, 6)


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
	# Eight L-brackets inset from the screen edge. The shared helper takes the
	# already-inset rect and the already-alpha'd colour, so the geometry and
	# the draw order are byte-for-byte what the local copy produced.
	var pad := 18.0
	UIChrome.draw_corner_reticles(self,
		Rect2(pad, pad, SCREEN_W - pad * 2.0, SCREEN_H - pad * 2.0),
		Color(C_ACCENT.r, C_ACCENT.g, C_ACCENT.b, 0.85), 36.0, 1.5)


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
	var chev := ">"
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


# ---------------------------------------------------------------------------
# Faction panels
# ---------------------------------------------------------------------------
func _draw_faction_panels(font: Font) -> void:
	_draw_faction_panel(font, FAC_LEFT_X, "YOUR FACTION", "F",
		_player_faction, false, FacHit.PLAYER_PREV)
	_draw_faction_panel(font, FAC_RIGHT_X, "ENEMY FACTION", "E",
		_enemy_choice(), true, FacHit.ENEMY_PREV)


# One panel. `choice` is a Factions.Id or Factions.RANDOM. `hostile` tints the
# chrome red: colour says which SIDE the panel is about, never which faction.
# `prev_hit` is the FacHit of this panel's left arrow; the right arrow's is the
# one after it.
func _draw_faction_panel(font: Font, x: float, heading: String, key: String,
		choice: int, hostile: bool, prev_hit: int) -> void:
	var edge: Color = C_DANGER_BDR if hostile else C_HEADER
	var mark: Color = C_DANGER if hostile else C_ACCENT
	var hot: Color = C_DANGER_TEXT if hostile else C_ACCENT_HOT
	var is_random: bool = choice == Factions.RANDOM

	var rect := Rect2(x, FAC_Y, FAC_W, FAC_H)
	draw_rect(rect, Color(C_PANEL.r, C_PANEL.g, C_PANEL.b, 0.92))
	draw_rect(rect, edge, false, 1.0)

	# Header band — stripe + heading (left), hotkey (right). The band is the
	# shared motif: FAC_BAND_H (18) tall, size-10 label at FAC_PAD, baseline
	# y + h/2 + 4 — exactly what the helper's parameters express.
	UIChrome.draw_header_band(self, font, x, FAC_Y, FAC_W, heading, mark,
		FAC_BAND_H, 10, FAC_PAD, 4.0, BTN_STRIPE)
	var key_lbl := "[%s] NEXT" % key
	var key_w := font.get_string_size(key_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	draw_string(font, Vector2(x + FAC_W - FAC_PAD - key_w, FAC_Y + 13.0), key_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

	# Selector row — left arrow box, centred NAME [TAG], right arrow box.
	var row_y := FAC_Y + FAC_ROW_Y
	var prev_rect := Rect2(x + FAC_PAD, row_y, FAC_ROW_H, FAC_ROW_H)
	var next_rect := Rect2(x + FAC_W - FAC_PAD - FAC_ROW_H, row_y, FAC_ROW_H, FAC_ROW_H)
	_fac_rects[prev_hit] = prev_rect
	_fac_rects[prev_hit + 1] = Rect2(prev_rect.end.x, row_y,
		next_rect.end.x - prev_rect.end.x, FAC_ROW_H)
	_draw_faction_arrow(prev_rect, -1.0, _fac_hover == prev_hit, edge, mark, hot)
	_draw_faction_arrow(next_rect, 1.0, _fac_hover == prev_hit + 1, edge, mark, hot)

	var fname: String = FactionBrief.RANDOM_NAME if is_random \
		else Factions.display_name(choice).to_upper()
	var ftag: String = "" if is_random else "[%s]" % Factions.tag(choice)
	var name_w := font.get_string_size(fname, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
	var tag_w := 0.0 if ftag.is_empty() \
		else font.get_string_size(ftag, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 8.0
	var name_x := x + (FAC_W - name_w - tag_w) * 0.5
	var name_base := row_y + FAC_ROW_H * 0.5 + 15.0 * 0.36
	draw_string(font, Vector2(name_x, name_base), fname,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 15, hot)
	if not ftag.is_empty():
		draw_string(font, Vector2(name_x + name_w + 8.0, name_base), ftag,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)

	# Body — blurb, then the two lists (or the candidate pool on RANDOM).
	var tx := x + FAC_PAD
	var tw := FAC_W - FAC_PAD * 2.0
	var y := FAC_Y + FAC_BODY_Y
	if is_random:
		y = _draw_wrapped(font, tx, y, tw, FactionBrief.RANDOM_BLURB, 11, C_TEXT) + 10.0
		var pool: Array = []
		for id: int in FactionBrief.random_pool(_player_faction):
			pool.append(FactionBrief.title(id))
		_draw_faction_list(font, tx, y, tw, "CANDIDATES", "?", pool, mark, C_TEXT)
		return
	var d: Dictionary = Factions.def(choice)
	y = _draw_wrapped(font, tx, y, tw, String(d["blurb"]), 11, C_TEXT) + 10.0
	y = _draw_faction_list(font, tx, y, tw, "STRENGTHS", "+",
		d["strengths"] as Array, mark, C_TEXT) + 8.0
	_draw_faction_list(font, tx, y, tw, "WEAKNESSES", "−",
		d["weaknesses"] as Array, C_DIM, C_DIM)


# Arrow box of a selector row: a drawn triangle (no glyph), pointing left for
# `dir` -1 and right for +1.
func _draw_faction_arrow(rect: Rect2, dir: float, hover: bool,
		edge: Color, mark: Color, hot: Color) -> void:
	draw_rect(rect, Color(mark.r, mark.g, mark.b, 0.16) if hover else C_BG)
	draw_rect(rect, mark if hover else edge, false, 1.0)
	var c := rect.get_center()
	draw_colored_polygon(PackedVector2Array([
		c + Vector2(4.0 * dir, 0.0),
		c + Vector2(-3.0 * dir, -5.0),
		c + Vector2(-3.0 * dir, 5.0),
	]), hot if hover else mark)


# A small-caps section label and its marked, word-wrapped items. `top` is the
# top edge; returns the y just below the last item.
func _draw_faction_list(font: Font, x: float, top: float, width: float,
		label: String, item_mark: String, items: Array,
		label_col: Color, text_col: Color) -> float:
	draw_string(font, Vector2(x, top + 9.0), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, label_col)
	var y := top + 15.0
	for item: String in items:
		draw_string(font, Vector2(x, y + font.get_ascent(11)), item_mark,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 11, label_col)
		y = _draw_wrapped(font, x + FAC_INDENT, y, width - FAC_INDENT, item, 11, text_col) + 2.0
	return y


# Word-wrapped text with its top edge at `top`; returns the y just below it.
func _draw_wrapped(font: Font, x: float, top: float, width: float,
		text: String, size: int, col: Color) -> float:
	draw_multiline_string(font, Vector2(x, top + font.get_ascent(size)), text,
		HORIZONTAL_ALIGNMENT_LEFT, width, size, -1, col)
	return top + font.get_multiline_string_size(text,
		HORIZONTAL_ALIGNMENT_LEFT, width, size).y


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
		var mtime := FileAccess.get_modified_time(SaveManager.save_path)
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
		var prev_fac := _fac_hover
		_fac_hover = _faction_hit(event.position)
		if _hover_idx != prev or _fac_hover != prev_fac:
			queue_redraw()
		return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		var fac_hit := _faction_hit(event.position)
		if fac_hit >= 0:
			_step_faction(fac_hit)
			return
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
			# Faction pickers: F / E step forward, with Shift backward.
			KEY_F:
				_step_faction(FacHit.PLAYER_PREV if event.shift_pressed
					else FacHit.PLAYER_NEXT)
			KEY_E:
				_step_faction(FacHit.ENEMY_PREV if event.shift_pressed
					else FacHit.ENEMY_NEXT)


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
	# The campaign seed is this screen's one entropy draw; a RANDOM enemy is then
	# a pure function of it (and never the player's own faction).
	var seed_val: int = randi()
	var enemy_faction: int = Factions.resolve_choice(_enemy_choice(), seed_val, 1,
		_player_faction)
	GameManager.new_campaign(size, seed_val, _player_faction, enemy_faction)
	# Persistent-hub flow: boot straight into the tactical view (HQ sector).
	MainNav.go_to(self, GameManager.State.TACTICAL)


func _on_load_game() -> void:
	if not SaveManager.has_save():
		return
	if SaveManager.load_game():
		SoundManager.ui_click()
		# Persistent-hub flow: resume into the carrier's current sector.
		MainNav.go_to(self, GameManager.State.TACTICAL)
	else:
		SoundManager.failure()
		_load_failed_until = Time.get_ticks_msec() + LOAD_FLASH_MS
		queue_redraw()


func _on_skirmish() -> void:
	# Single-player multi-commander setup — pick map size, seed, and per-side bot
	# counts, then boot the unified campaign. Reached via go_to(State.MATCH_SETUP).
	SoundManager.ui_click()
	MainNav.go_to(self, GameManager.State.MATCH_SETUP)


func _on_multiplayer() -> void:
	# Hand off to the in-game lobby (Agent #1). The lobby itself drives HOST /
	# JOIN via NetManager and, on match start, loads the same TacticalView scene.
	SoundManager.ui_click()
	MainNav.go_to(self, GameManager.State.LOBBY)


# ---------------------------------------------------------------------------
# Faction pickers
# ---------------------------------------------------------------------------
func _enemy_choice() -> int:
	return ENEMY_CHOICES[_enemy_choice_idx]


# FacHit under a screen point, -1 for none.
func _faction_hit(pos: Vector2) -> int:
	for i in _fac_rects.size():
		if _fac_rects[i].has_point(pos):
			return i
	return -1


func _step_faction(hit: int) -> void:
	match hit:
		FacHit.PLAYER_PREV:
			_player_faction = wrapi(_player_faction - 1, 0, Factions.COUNT)
		FacHit.PLAYER_NEXT:
			_player_faction = wrapi(_player_faction + 1, 0, Factions.COUNT)
		FacHit.ENEMY_PREV:
			_enemy_choice_idx = wrapi(_enemy_choice_idx - 1, 0, ENEMY_CHOICES.size())
		FacHit.ENEMY_NEXT:
			_enemy_choice_idx = wrapi(_enemy_choice_idx + 1, 0, ENEMY_CHOICES.size())
		_:
			return
	SoundManager.ui_click()
	queue_redraw()


func _confirm_armed() -> bool:
	return _confirm_until >= 0 and Time.get_ticks_msec() < _confirm_until
