extends RefCounted

# Shared §14/§15 chrome helpers used by every menu screen
# (LoadoutScreen, DebriefScreen, StrategicOverlay, DrydockOverlay).
# All functions are static and take the CanvasItem to draw onto as `ci`.

const C_BG     := Color(0.04, 0.06, 0.10)
const C_BORDER := Color(0.14, 0.26, 0.20)
const C_HEADER := Color(0.24, 0.40, 0.32)
const C_TEXT   := Color(0.65, 0.88, 0.75)
const C_DIM    := Color(0.35, 0.52, 0.43)
const C_ACCENT := Color(0.22, 0.92, 0.48)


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
