extends RefCounted

# Draws the pilot portrait monogram tile per SPRITES.md §8
# ("Pilot Portrait Glyphs").
# A 32-px square box with a 1-px accent border and a 2-letter monogram
# centered inside. Border colour shifts by pilot status:
#   ACTIVE  → accent green
#   WOUNDED → warn amber
#   KIA     → danger red (with diagonal cross overlay)
#
# Usage from any CanvasItem _draw():
#   PilotPortrait.draw(self, Vector2(x, y), pilot, 1.0)

const Pal = preload("res://scripts/render/TacticalPalette.gd")

const TILE := 32.0

# Palette tokens come from TacticalPalette (RefactorPlan Phase 3); the local
# names stay so the draw body below is untouched.
# C_DANGER was the one outlier in the whole repo at (0.95, 0.22, 0.22) -- a
# 3 % red lift on one 32 px widget against eleven other uses of the same
# semantic red. Unified on the owner's call, so the KIA border and cross are
# very slightly less red than before.
const C_BG     := Pal.C_BG
const C_ACCENT := Pal.C_ACCENT
const C_BODY   := Pal.C_TEXT
const C_WARN   := Pal.C_WARN
const C_DANGER := Pal.C_DANGER


static func draw(c: CanvasItem, top_left: Vector2, pilot: PilotData,
		scale: float = 1.0) -> void:
	var s: float = TILE * scale
	var rect := Rect2(top_left, Vector2(s, s))

	# Background slab
	c.draw_rect(rect, C_BG)

	# Border tinted by status
	var border_col: Color = C_ACCENT
	var label_col:  Color = C_BODY
	if pilot != null:
		match pilot.status:
			PilotData.Status.WOUNDED:
				border_col = C_WARN
			PilotData.Status.KIA:
				border_col = C_DANGER
				label_col  = C_DANGER
	c.draw_rect(rect, border_col, false, 1.0)

	# Monogram glyph
	var mono: String = pilot.monogram() if pilot != null else "??"
	var font: Font = ThemeDB.fallback_font
	var pt_size: int = int(round(11.0 * scale))
	var m_size := font.get_string_size(mono,
		HORIZONTAL_ALIGNMENT_LEFT, -1, pt_size)
	var center := top_left + Vector2(s, s) * 0.5
	c.draw_string(font,
		center + Vector2(-m_size.x * 0.5, m_size.y * 0.32),
		mono, HORIZONTAL_ALIGNMENT_LEFT, -1, pt_size, label_col)

	# KIA cross overlay
	if pilot != null and pilot.status == PilotData.Status.KIA:
		var pad: float = 4.0 * scale
		c.draw_line(top_left + Vector2(pad, pad),
			top_left + Vector2(s - pad, s - pad),
			Color(C_DANGER.r, C_DANGER.g, C_DANGER.b, 0.55), 1.0)
		c.draw_line(top_left + Vector2(s - pad, pad),
			top_left + Vector2(pad, s - pad),
			Color(C_DANGER.r, C_DANGER.g, C_DANGER.b, 0.55), 1.0)
