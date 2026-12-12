extends RefCounted

# Shared Control-node factories for the two plain-Control screens — the
# multiplayer LobbyScreen and the single-player MatchSetup (RefactorPlan 5.6).
# Reference it with:
#   const CF = preload("res://scripts/ui/ControlFactory.gd")
#
# NOT UIChrome. UIChrome's helpers are `draw_*(ci, …)` calls into a CanvasItem's
# `_draw()`; these two screens have no draw layer at all — they build a node
# tree in `_build_ui` and let Godot's Control system render it. So this file is
# NODE CONSTRUCTION, and the only thing it shares with UIChrome is the habit of
# being a RefCounted bag of statics with no state of its own.
#
# Scope: the boilerplate both screens repeated verbatim — "a Label in the body
# colour, vertically centred", "an HBox with a separation override", "an
# OptionButton filled from a list with a minimum size". Anything ONE screen
# does (a faction picker's RANDOM-first entry, a bot stepper's clamp, which
# signal a control is wired to) stays on that screen: a factory that grows a
# parameter per caller has stopped being one.
#
# Every helper returns an UNPARENTED node with its signals unconnected, so the
# caller still decides where it goes and what it does.

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# Palette tokens, same aliasing both screens already used.
const C_BG     := Pal.C_BG
const C_TEXT   := Pal.C_TEXT
const C_ACCENT := Pal.C_ACCENT

# The three type sizes the screens use. Anything else is a one-off and belongs
# at its call site.
const TITLE_SIZE := 22    # the screen's "// HEADING" line
const SECTION_SIZE := 15  # an accent-coloured group header
const BODY_SIZE := 12     # the small wrapped prose of a faction brief


# ── Containers ───────────────────────────────────────────────────────────────

# Full-rect backdrop. Mouse-transparent so it never eats a click meant for the
# controls stacked on top of it.
static func background(col: Color = C_BG) -> ColorRect:
	var bg := ColorRect.new()
	bg.color = col
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return bg


# The screen's root column: a VBox parked at a fixed offset with a fixed width,
# which is how both screens lay themselves out (no anchoring, no theme).
static func root_column(pos: Vector2, width: float, separation: int) -> VBoxContainer:
	var col := VBoxContainer.new()
	col.position = pos
	col.custom_minimum_size = Vector2(width, 0)
	col.add_theme_constant_override("separation", separation)
	return col


static func vbox(separation: int) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", separation)
	return box


static func hbox(separation: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", separation)
	return row


# Bordered panel around one child. `min_size` of ZERO leaves the panel to the
# child's own minimum.
static func panel(content: Control, min_size: Vector2 = Vector2.ZERO) -> PanelContainer:
	var p := PanelContainer.new()
	p.custom_minimum_size = min_size
	p.add_child(content)
	return p


# ── Text ─────────────────────────────────────────────────────────────────────

static func title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", TITLE_SIZE)
	l.add_theme_color_override("font_color", C_TEXT)
	return l


static func section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", SECTION_SIZE)
	l.add_theme_color_override("font_color", C_ACCENT)
	return l


# A row label: body colour, vertically centred so it sits level with the
# OptionButtons and LineEdits it shares an HBox with.
static func label(text: String, col: Color = C_TEXT) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", col)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


# A block of wrapped prose (the faction briefs): small type, top-aligned, and
# sized by `min_size` because the text length varies per faction and the panel
# around it must not resize as the picker changes.
static func body_label(min_size: Vector2, col: Color = C_TEXT) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", BODY_SIZE)
	l.add_theme_color_override("font_color", col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = min_size
	l.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	return l


# ── Interactive ──────────────────────────────────────────────────────────────

static func button(text: String, min_size: Vector2) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = min_size
	return b


static func line_edit(text: String, min_size: Vector2) -> LineEdit:
	var e := LineEdit.new()
	e.text = text
	e.custom_minimum_size = min_size
	return e


# Dropdown filled from `items` in order; each entry is stringified, so a caller
# may pass labels, ints, or a range(). `selected` is the initial index.
static func option_button(items: Array, selected: int, min_size: Vector2) -> OptionButton:
	var pick := OptionButton.new()
	for it in items:
		pick.add_item(str(it))
	pick.selected = selected
	pick.custom_minimum_size = min_size
	return pick
