extends RefCounted

# Shared §14/§15 chrome helpers used by every menu screen
# (LoadoutScreen, DebriefScreen, StrategicOverlay, DrydockOverlay).
# All functions are static and take the CanvasItem to draw onto as `ci`.

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# Tokens come from TacticalPalette now; the local names stay so the four
# screens that already call into this file compile untouched. Every value
# below is byte-identical to what UIChrome declared before, so this is an
# aliasing change with no visual effect. (The old literals had already
# drifted from TacticalView's palette -- see TacticalPalette section 2.)
const C_BG       = Pal.C_BG
const C_BORDER   = Pal.C_BORDER
const C_HEADER   = Pal.C_HEADER
const C_TEXT     = Pal.C_TEXT
const C_DIM      = Pal.C_DIM_MENU
const C_ACCENT   = Pal.C_ACCENT
const C_WARN     = Pal.C_WARN
const C_DANGER   = Pal.C_DANGER
const C_PANEL    = Pal.C_PANEL
const C_PANEL_HI = Pal.C_PANEL_HI


# §15 panel chrome — faint inner fill + 1 px border
static func draw_panel_chrome(ci: CanvasItem,
		x: float, y: float, w: float, h: float) -> void:
	ci.draw_rect(Rect2(x, y, w, h), Color(C_BG.r, C_BG.g, C_BG.b, 0.6))
	ci.draw_rect(Rect2(x, y, w, h), C_BORDER, false, 1.0)


# §15 kv-band header — 16 px tall accent stripe with label
static func draw_kv_band(ci: CanvasItem,
		x: float, y: float, w: float, label: String,
		text_col: Color = C_ACCENT) -> void:
	var font: Font = ThemeDB.fallback_font
	ci.draw_rect(Rect2(x, y, w, 16), C_HEADER)
	ci.draw_string(font, Vector2(x + 8, y + 12), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, text_col)


# §15 stat-line: dim left key + right-aligned value
static func draw_stat_line(ci: CanvasItem, font: Font,
		x: float, y: float, w: float,
		key: String, value: String,
		val_col: Color = C_TEXT) -> void:
	ci.draw_string(font, Vector2(x + 12, y + 12),
		key.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
	var v_size: Vector2 = font.get_string_size(value,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	ci.draw_string(font, Vector2(x + w - 12 - v_size.x, y + 12),
		value, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, val_col)


# Dashed horizontal rule (used for head separators)
static func draw_dashed_rule(ci: CanvasItem,
		x1: float, x2: float, y: float, col: Color,
		dash: float = 6.0, gap: float = 4.0,
		width: float = 1.0) -> void:
	var dx := x1
	while dx < x2:
		var nx: float = minf(dx + dash, x2)
		ci.draw_line(Vector2(dx, y), Vector2(nx, y), col, width)
		dx += dash + gap


# ===========================================================================
# Shared chrome — RefactorPlan Phase 3, "one chrome module".
#
# Everything below is a DESTINATION. No call site has been migrated yet; each
# helper is written to reproduce its existing copies exactly, with the places
# the copies disagree exposed as optional parameters rather than averaged
# away. The per-helper comments name every call site and every delta, so a
# migration commit can say what it changes on screen before it changes it.
#
# Adding a public static here that takes a CanvasItem makes
# tests/unit/TestStaticDraw.gd fail until that entry point is called from its
# _draw_everything body. That is intentional; see the report that landed with
# this file for the list to add.
# ===========================================================================


# ---------------------------------------------------------------------------
# Header band
#
# Existing copies (6): LoadoutScreen._draw_header_band, a sixth copy inlined
# in LoadoutScreen's armory panel, DrydockOverlay._draw_header_band,
# DebriefScreen._draw_section_band, WarMapDisplay._draw_header_chip,
# and the older `draw_kv_band` above (solid C_HEADER fill, no stripe — a
# different motif, kept as-is).
#
# Shape, identical in all five band copies: C_PANEL_HI slab + a 3 px accent
# stripe down its left edge + the label. What differs is only band height,
# text size and the label inset, so all three are parameters:
#
#   call site                       band_h  size  text_dx  baseline
#   LoadoutScreen (default)          22      11     12      y + h/2 + 4
#   DebriefScreen._draw_section_band 18      11     12      y + 13   == y+h/2+4
#   WarMapDisplay._draw_header_chip  18       9     10      y + 13   == y+h/2+4
#   DrydockOverlay                   24      22*    12      y + 17   == y+h/2+5
#
# * DrydockOverlay really does draw a size-22 label inside a 24 px band, and
#   its baseline is 1 px lower than the formula every other copy uses. Both
#   are reachable through the parameters; both look like accidents worth
#   raising separately rather than preserving forever.
static func draw_header_band(ci: CanvasItem, font: Font,
		x: float, y: float, w: float, label: String,
		col: Color = C_ACCENT, band_h: float = 22.0,
		text_size: int = 11, text_dx: float = 12.0,
		baseline_pad: float = 4.0, stripe_w: float = 3.0) -> void:
	ci.draw_rect(Rect2(x, y, w, band_h), C_PANEL_HI)
	ci.draw_rect(Rect2(x, y, stripe_w, band_h), col)
	ci.draw_string(font, Vector2(x + text_dx, y + band_h * 0.5 + baseline_pad),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, text_size, col)


# ---------------------------------------------------------------------------
# Dashed line
#
# Existing copies (4): StrategicOverlay._dashed_line,
# WarMapDisplay._draw_dashed, TacticalView._draw_dashed_line, and
# `draw_dashed_rule` above (horizontal-only). All four compute the same
# result — draw [t, min(t + dash, end)] every (dash + gap) — so this is a
# pure consolidation with two small guards reconciled:
#
#   • `min_len`: StrategicOverlay and WarMapDisplay bail under 1.0 px,
#     TacticalView under 0.5. Parameterised; TacticalView should pass 0.5 to
#     stay byte-exact on sub-pixel segments.
#   • the step floor: only TacticalView guards `maxf(1.0, dash + gap)`
#     against a hang when both are 0. Kept — it is a no-op for every existing
#     call site (the smallest live dash + gap is 3 + 3).
static func draw_dashed_line(ci: CanvasItem, a: Vector2, b: Vector2,
		col: Color, width: float = 1.0,
		dash: float = 6.0, gap: float = 4.0,
		min_len: float = 1.0) -> void:
	var total: float = a.distance_to(b)
	if total < min_len:
		return
	var dir: Vector2 = (b - a) / total
	var step: float = maxf(1.0, dash + gap)
	var t: float = 0.0
	while t < total:
		ci.draw_line(a + dir * t, a + dir * minf(t + dash, total), col, width)
		t += step


# Dashed rectangle outline. One copy today: StrategicOverlay._dashed_rect
# (the recon-locked mission card). Edges are walked clockwise from the top
# left, same as the original.
static func draw_dashed_rect(ci: CanvasItem, r: Rect2, col: Color,
		dash: float = 4.0, gap: float = 3.0, width: float = 1.0) -> void:
	var tl: Vector2 = r.position
	var tr: Vector2 = r.position + Vector2(r.size.x, 0.0)
	var br: Vector2 = r.position + r.size
	var bl: Vector2 = r.position + Vector2(0.0, r.size.y)
	draw_dashed_line(ci, tl, tr, col, width, dash, gap)
	draw_dashed_line(ci, tr, br, col, width, dash, gap)
	draw_dashed_line(ci, br, bl, col, width, dash, gap)
	draw_dashed_line(ci, bl, tl, col, width, dash, gap)


# ---------------------------------------------------------------------------
# Dashed ring
#
# Existing copies (2): WarMapDisplay._draw_dashed_ring and
# MainMenu._draw_dashed_ring.
#
# *** The MainMenu copy has the defect. *** It never clamps the final dash:
#
#     while a < TAU:
#         draw_arc(CENTER, radius, a, a + on, 6, col, 1.0)   # no min(.., TAU)
#
# so whenever (dash + gap) does not divide 360 exactly the last stitch runs
# past 0 rad and overprints the first one — a double-bright nick at 3
# o'clock. Its two live calls (320 px at 3+5 deg, 420 px at 2+8 deg) both
# happen to divide evenly in DEGREES, but the loop accumulates in RADIANS by
# repeated addition, so the final step lands a few ULPs short of TAU and
# draws a 46th / 37th dash anyway. WarMapDisplay's copy clamps with
# `minf(t + dash_a, TAU)`. This helper takes the clamped version.
static func draw_dashed_ring(ci: CanvasItem, center: Vector2, radius: float,
		col: Color, width: float = 1.0,
		dash_deg: float = 3.0, gap_deg: float = 3.0,
		arc_pts: int = 6) -> void:
	var dash_a: float = deg_to_rad(dash_deg)
	var gap_a: float = deg_to_rad(gap_deg)
	var step: float = maxf(0.0001, dash_a + gap_a)
	var t: float = 0.0
	while t < TAU:
		ci.draw_arc(center, radius, t, minf(t + dash_a, TAU), arc_pts, col, width)
		t += step


# ---------------------------------------------------------------------------
# Pill (stroked stadium capsule)
#
# Existing copies (3): LoadoutScreen._draw_pill,
# DebriefScreen._draw_pill, StrategicOverlay._draw_pill.
#
# Same capsule everywhere: two end arcs + top and bottom lines + a centred
# size-9 label in the tint. Deltas, all parameterised:
#
#   call site          fill alpha  arc pts  baseline
#   LoadoutScreen      0.14 when `filled`   10   y + h/2 + 3.0
#   DebriefScreen      none (stroke only)   14   y + h/2 + 3.5
#   StrategicOverlay   0.10 always          10   mid_y + 3.0
#
# Found while reconciling: LoadoutScreen's filled pill paints the 0.14 tint
# TWICE over the middle span — once as the full rect, once as the "mid rect"
# — so its centre section is roughly 0.26 effective while its end caps are
# 0.14. This helper fills once. Migrating that call site will very slightly
# flatten the active pill; that is a bug fix, but it is a visible one.
static func draw_pill(ci: CanvasItem, font: Font, rect: Rect2,
		label: String, col: Color,
		fill_alpha: float = 0.0, label_size: int = 9,
		arc_pts: int = 10, baseline_pad: float = 3.0) -> void:
	var r: float = rect.size.y * 0.5
	var cy: float = rect.position.y + r
	if fill_alpha > 0.0:
		ci.draw_rect(rect, Color(col.r, col.g, col.b, fill_alpha))
	ci.draw_arc(Vector2(rect.position.x + r, cy), r,
		PI * 0.5, PI * 1.5, arc_pts, col, 1.0)
	ci.draw_arc(Vector2(rect.position.x + rect.size.x - r, cy), r,
		-PI * 0.5, PI * 0.5, arc_pts, col, 1.0)
	ci.draw_line(Vector2(rect.position.x + r, rect.position.y),
		Vector2(rect.position.x + rect.size.x - r, rect.position.y), col, 1.0)
	ci.draw_line(Vector2(rect.position.x + r, rect.position.y + rect.size.y),
		Vector2(rect.position.x + rect.size.x - r, rect.position.y + rect.size.y),
		col, 1.0)
	var lw: float = font.get_string_size(label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, label_size).x
	ci.draw_string(font,
		Vector2(rect.position.x + (rect.size.x - lw) * 0.5, cy + baseline_pad),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, label_size, col)


# Right-anchored pill, sized to its own label — StrategicOverlay's form.
# Returns the pill's left edge so callers can chain pills right to left.
static func draw_pill_right(ci: CanvasItem, font: Font,
		right_x: float, mid_y: float, label: String, col: Color,
		fill_alpha: float = 0.10, label_size: int = 9,
		pad_x: float = 14.0, height: float = 15.0) -> float:
	var lw: float = font.get_string_size(label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, label_size).x
	var pw: float = lw + pad_x
	var rect := Rect2(right_x - pw, mid_y - height * 0.5, pw, height)
	draw_pill(ci, font, rect, label, col, fill_alpha, label_size)
	return rect.position.x


# ---------------------------------------------------------------------------
# Button ladder
#
# Copies this serves: LoadoutScreen._draw_button, ArmoryScreen._draw_button and
# ShopPanel's BUY (all three already forward here on the defaults),
# StrategicOverlay's SAVE & QUIT / DESIGNATE / CLOSE, DrydockOverlay's repair
# rows + CONFIRM / CANCEL, DebriefScreen's RESUME, and — when Phase 4 step 15
# peels the HUD — TacticalView._draw_button_state + _draw_button_disabled.
#
# The DEFAULT ladder is LoadoutScreen's, unchanged:
#   idle     C_PANEL fill + 1 px C_BORDER + accent label @ 0.78
#   hover    accent @ 0.12 fill + 1 px accent border + accent label
#   active   C_PANEL_HI fill + 1.5 px accent border + 3 px accent left stripe
#   disabled C_PANEL * 0.7 fill + C_BORDER @ 0.45 + C_DIM label
# State is never signalled by alpha alone.
#
# ── Why there is a `style` Dictionary and not fifteen more parameters ───────
#
# GDScript has no keyword arguments, so an optional parameter can only be
# reached by spelling out every parameter before it. The real buttons need
# between four and eight overrides each, and no two need the same ones — as
# positional parameters that is a 16-argument call at every site. `style` is
# therefore a bag of documented keys; `STYLE_KEYS` + the assert below turn a
# typo into a loud failure in every debug / test build.
#
# An override always wins over the ladder, and the ladder still supplies
# everything the caller does not name. The call sites that pass `{}` (the
# three forwarders above) draw byte-identically to before this parameter set
# existed.
#
#   key                 default                       what it is
#   ──────────────────  ────────────────────────────  ─────────────────────────
#   fill                from the state ladder         rect fill, THIS draw
#   bdr                 from the state ladder         border colour, THIS draw
#   txt                 from the state ladder         label colour, THIS draw
#   border_w            1.0 (1.5 when ACTIVE)         border stroke width
#   stripe_w            3.0                           left stripe width
#   stripe_states       STRIPE_ACTIVE                 bitmask of BtnState
#   stripe_col          the resolved `bdr`            left stripe colour
#   baseline_pad        label_size * 0.36             label baseline, from mid
#                       (-1.0 when a hint is drawn)
#   hint_pad            11.0                          hint baseline, from mid
#   hint_col            C_DIM @ 0.8                   hint colour
#   idle_label_alpha    0.78                          IDLE label alpha
#   hover_fill          accent @ 0.12                 HOVER fill
#   disabled_fill       C_PANEL * 0.7                 DISABLED fill
#   disabled_bdr        C_BORDER @ 0.45               DISABLED border
#
# `fill` / `bdr` / `txt` are per-DRAW, not per-state: the caller already has
# to decide which state it is drawing in order to pass `state`, so one trio
# covers what a per-state table would need twelve entries for. The four
# state-keyed keys at the bottom are kept for the opposite shape — a wrapper
# like TacticalView._draw_button_state that takes `hover` / `active` as flags
# and would rather hand over a constant than branch.
#
# Deltas the real buttons exercise, so the list stays honest:
#   • the left stripe is NOT an ACTIVE-only motif. DESIGNATE draws it in all
#     three of its states (in the state's own border colour), CLOSE and
#     SAVE & QUIT draw a 2 px one always, RESUME draws a 2 px one always.
#     Hence `stripe_states` (a mask) + `stripe_w` + `stripe_col`.
#   • `stripe_col` defaults to the RESOLVED BORDER COLOUR, not to `accent`.
#     In the default ladder the stripe is only drawn when ACTIVE, and ACTIVE's
#     border is `accent`, so this is the same pixel as before. It also gets
#     DESIGNATE's "stripe follows the border" for free, and lets RESUME and
#     the selected drydock row pin the stripe to a solid colour while their
#     BORDER alpha pulses off `_pulse` — which is all the "pulsing border" case
#     needs: the caller passes the pulsed colour as `bdr`.
#   • border width is 1.4 (RESUME), 1.5-when-a-candidate-is-picked
#     (DESIGNATE), and 1.5-for-both-idle-and-hover (CONFIRM). `border_w` is a
#     scalar the caller computes, because the state alone does not predict it.
#   • the fills are the C_BTN_* ladder on four of the six real buttons, and
#     three different (idle border, idle label) pairs across them — so there
#     is no second ladder worth naming, just `fill` / `bdr` / `txt`.
#   • label baselines are hand-pinned at every real site and land 0.04–1.04 px
#     off `label_size * 0.36`. `baseline_pad` reproduces each one exactly; see
#     the per-call-site comments, which flag them as accidents rather than
#     normalising them.
#   • the hint: LoadoutScreen's layout is the default (label lifted to
#     y + h/2 - 1, hint at y + h/2 + 11 in C_DIM @ 0.8). TacticalView pins its
#     hint to y + h - 4 in C_STEEL — reachable as
#     `hint_pad = rect.size.y * 0.5 - 4.0`, `hint_col = C_STEEL`. Its
#     "only when the rect is 26 px tall, else draw the hint AS the label" gate
#     stays caller-side: that is a layout decision, not a chrome parameter.
#   • an empty `label` draws no string, so a row that needs its own
#     left/right-aligned text (the drydock repair rows) can still share the
#     fill + border + stripe recipe.
enum BtnState { IDLE, HOVER, ACTIVE, DISABLED }

# `stripe_states` masks, indexed by BtnState.
const STRIPE_NONE   := 0
const STRIPE_ACTIVE := 1 << BtnState.ACTIVE   # the default — today's behaviour
const STRIPE_ALWAYS := 0xF

const STYLE_KEYS := ["fill", "bdr", "txt", "border_w", "stripe_w",
	"stripe_states", "stripe_col", "baseline_pad", "hint_pad", "hint_col",
	"idle_label_alpha", "hover_fill", "disabled_fill", "disabled_bdr"]


static func _sty_col(style: Dictionary, key: String, fallback: Color) -> Color:
	if not style.has(key):
		return fallback
	var v: Color = style[key]
	return v


static func _sty_num(style: Dictionary, key: String, fallback: float) -> float:
	if not style.has(key):
		return fallback
	var v: float = style[key]
	return v


static func draw_button(ci: CanvasItem, font: Font, rect: Rect2,
		label: String, state: int,
		accent: Color = C_ACCENT, hint: String = "",
		label_size: int = 13, style: Dictionary = {}) -> void:
	for k: Variant in style.keys():
		assert(STYLE_KEYS.has(k),
			"UIChrome.draw_button: unknown style key '%s'" % str(k))
	var st: int = state if (state >= 0 and state <= int(BtnState.DISABLED)) \
		else int(BtnState.IDLE)
	var fill: Color
	var bdr: Color
	var txt: Color
	var bw := 1.0
	match st:
		BtnState.HOVER:
			fill = _sty_col(style, "hover_fill",
				Color(accent.r, accent.g, accent.b, 0.12))
			bdr = accent
			txt = accent
		BtnState.ACTIVE:
			fill = C_PANEL_HI
			bdr = accent
			txt = accent
			bw = 1.5
		BtnState.DISABLED:
			fill = _sty_col(style, "disabled_fill", Color(
				C_PANEL.r * 0.7, C_PANEL.g * 0.7, C_PANEL.b * 0.7, 1.0))
			bdr = _sty_col(style, "disabled_bdr", Color(
				C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.45))
			txt = C_DIM
		_:
			fill = C_PANEL
			bdr = C_BORDER
			txt = Color(accent.r, accent.g, accent.b,
				_sty_num(style, "idle_label_alpha", 0.78))
	fill = _sty_col(style, "fill", fill)
	bdr = _sty_col(style, "bdr", bdr)
	txt = _sty_col(style, "txt", txt)
	bw = _sty_num(style, "border_w", bw)

	ci.draw_rect(rect, fill)
	ci.draw_rect(rect, bdr, false, bw)
	# The stripe goes ON TOP of the border, as every live copy draws it — it
	# matters wherever the stripe and the border are not the same colour (the
	# pulsing-border cases, and CLOSE's dim stripe).
	var mask: int = int(_sty_num(style, "stripe_states", float(STRIPE_ACTIVE)))
	if ((mask >> st) & 1) != 0:
		ci.draw_rect(Rect2(rect.position.x, rect.position.y,
			_sty_num(style, "stripe_w", 3.0), rect.size.y),
			_sty_col(style, "stripe_col", bdr))

	var mid_y: float = rect.position.y + rect.size.y * 0.5
	if label != "":
		var lw: float = font.get_string_size(label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, label_size).x
		var pad: float = -1.0 if hint != "" else label_size * 0.36
		ci.draw_string(font,
			Vector2(rect.position.x + (rect.size.x - lw) * 0.5,
				mid_y + _sty_num(style, "baseline_pad", pad)),
			label, HORIZONTAL_ALIGNMENT_LEFT, -1, label_size, txt)
	if hint != "":
		var hw: float = font.get_string_size(hint,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 7).x
		ci.draw_string(font,
			Vector2(rect.position.x + (rect.size.x - hw) * 0.5,
				mid_y + _sty_num(style, "hint_pad", 11.0)),
			hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 7,
			_sty_col(style, "hint_col", Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.8)))


# ---------------------------------------------------------------------------
# Corner reticles
#
# Existing copies (3): DrydockOverlay._draw_corner_reticles,
# WarMapDisplay._draw_corner_reticles, MainMenu._draw_corner_brackets.
# Same eight L-bracket lines; only arm length, inset, alpha and stroke width
# differ, and the inset is expressible as a shrunk rect:
#
#   call site        rect              arm   width  alpha
#   DrydockOverlay   panel rect         12    1.0    0.80 of C_ACCENT
#   WarMapDisplay    (0,0,w,h) inset 8  14    0.8    0.60 of C_ACCENT
#   MainMenu         full screen pad 18 36    1.5    0.85 of C_ACCENT
#
# The caller passes the already-inset rect and the already-alpha'd colour, so
# no copy needs to change behaviour to adopt this.
static func draw_corner_reticles(ci: CanvasItem, rect: Rect2, col: Color,
		arm: float = 12.0, width: float = 1.0) -> void:
	var x0: float = rect.position.x
	var y0: float = rect.position.y
	var x1: float = rect.position.x + rect.size.x
	var y1: float = rect.position.y + rect.size.y
	ci.draw_line(Vector2(x0, y0), Vector2(x0 + arm, y0), col, width)
	ci.draw_line(Vector2(x0, y0), Vector2(x0, y0 + arm), col, width)
	ci.draw_line(Vector2(x1, y0), Vector2(x1 - arm, y0), col, width)
	ci.draw_line(Vector2(x1, y0), Vector2(x1, y0 + arm), col, width)
	ci.draw_line(Vector2(x0, y1), Vector2(x0 + arm, y1), col, width)
	ci.draw_line(Vector2(x0, y1), Vector2(x0, y1 - arm), col, width)
	ci.draw_line(Vector2(x1, y1), Vector2(x1 - arm, y1), col, width)
	ci.draw_line(Vector2(x1, y1), Vector2(x1, y1 - arm), col, width)


# ---------------------------------------------------------------------------
# Zebra rows
#
# *** The two copies stripe OPPOSITE rows. ***
#
#   LoadoutScreen._zebra_col    C_PANEL_HI when idx % 2 == 1  (odd rows)
#   DebriefScreen._zebra_fill   C_PANEL_HI when idx % 2 == 0  (even rows)
#
# Both lists start at index 0, so the first row of a loadout list sits on the
# base fill while the first row of a debrief list sits on the raised fill —
# the two screens' tables are inverted relative to each other.
#
# RECOMMENDATION: canonical is `raise the ODD rows` (LoadoutScreen's). Index 0
# is the first row and should sit on the base panel fill, so the stripe reads
# as "every other row is lifted" rather than "the table starts lifted"; it
# also keeps a single-row list from being drawn on the raised tier for no
# reason. `stripe_odd = false` keeps DebriefScreen's behaviour exactly, so the
# owner can override per screen instead of relanding the old copy.
static func zebra_col(idx: int, stripe_odd: bool = true) -> Color:
	var raised: bool = (idx % 2 == 1) if stripe_odd else (idx % 2 == 0)
	return C_PANEL_HI if raised else C_PANEL


static func draw_zebra_row(ci: CanvasItem, rect: Rect2, idx: int,
		stripe_odd: bool = true) -> void:
	ci.draw_rect(rect, zebra_col(idx, stripe_odd))


# ---------------------------------------------------------------------------
# Percentage -> colour
#
# *** The copies disagree at exactly 0.60 and exactly 0.30. ***
#
#   site                              form            @0.60    @0.30
#   TacticalView._pct_col             pct > 0.6/0.3   WARN     DANGER
#   StrategicOverlay._pct_col         pct > 0.6/0.3   WARN     DANGER
#   DrydockOverlay._pct_col           p < 0.30/0.60   ACCENT   WARN
#   DebriefScreen (2 inline copies)   pct >= 0.6/0.3  ACCENT   WARN
#   LoadoutScreen._craft_col          pct >= 0.66/0.33  (a different ladder)
#
# Six sites, three behaviours. The exclusive (`>`) and inclusive (`>=`) forms
# are the same function everywhere except on the boundary itself, where they
# disagree by a whole step: a carrier at exactly 60 % hull reads AMBER in the
# tactical top bar and on the strategic overlay, and GREEN in the drydock
# overlay and the debrief.
#
# RECOMMENDATION: the inclusive form, as implemented below. It is the
# majority by site count (3 of 5 on the 0.60/0.30 ladder), and it is the
# defensible reading: a value sitting exactly on the "healthy" threshold
# should read healthy. Migrating TacticalView and StrategicOverlay onto it
# changes nothing except at those two exact values.
#
# `warn_at` / `danger_at` keep the odd one out available: pass 0.66 / 0.33 for
# LoadoutScreen._craft_col, which is a deliberately different ladder (thirds
# of a craft count) and should NOT be folded into the hull ladder.
#
# Measured while reconciling, because it decides how much this matters: the
# obvious exact-boundary consumer, _pct_col(GameManager.fuel), turns out NOT
# to hit it. Fuel steps down by JUMP_FUEL_COST = 0.10 from 1.0 by repeated
# subtraction, and the accumulated float error lands the fourth hop on
# 0.6000000000000001 and the seventh on 0.30000000000000016 — above both
# thresholds either way. The disagreement is reachable from ratios of small
# integers instead (3 of 5 craft is exactly 0.6) and from any designer-set
# constant.
static func pct_col(pct: float, warn_at: float = 0.60,
		danger_at: float = 0.30) -> Color:
	if pct >= warn_at:
		return C_ACCENT
	if pct >= danger_at:
		return C_WARN
	return C_DANGER


# ---------------------------------------------------------------------------
# Sector control -> colour
#
# Five implementations across three colour sets:
# StrategicOverlay._control_color, WarMapDisplay._control_color,
# TacticalView._control_color,
# TacticalView._sector_control_color, DebriefScreen._ctrl_col.
# They sort into two deliberate families — see TacticalPalette section 3 for
# why the war map's "C_FRIENDLY" really is the HUD accent green. Pass the
# trio that matches the surface; do not average them.
static func control_color(control: int,
		trio: Array = Pal.CTRL_STRATEGIC) -> Color:
	if control < 0 or control >= trio.size():
		return C_TEXT
	var c: Color = trio[control]
	return c
