extends Control

# ── Single-player multi-commander match setup (M1) ───────────────────────────
#
# Local setup screen reached from MainMenu's CAMPAIGN / SKIRMISH entry. Picks map
# size, a campaign seed, and per-side bot counts, then builds the SHARED seat
# array and boots the unified campaign via GameManager.start_multi_commander_campaign.
#
# Two sides only: friendly (side 0 / team 0) and enemy (side 1 / team 1). In
# single-player the local human is always exactly one friendly commander
# (peer_id == 0); bots fill the rest of both sides. Bot peer_ids use the same
# reserved virtual range (NetManager.BOT_PEER_BASE + index) the MP lobby uses, so
# the seat-array shape is identical across both entry paths.
#
# UI chrome only — plain Control nodes (like LobbyScreen), not the tactical draw
# layer. The radar palette is loosely mirrored; the node tree is built in code so
# the .tscn stays a thin root-Control stub.

const C_BG     := Color(0.04, 0.06, 0.10)
const C_PANEL  := Color(0.039, 0.086, 0.125)
const C_BDR    := Color(0.24, 0.40, 0.32)
const C_TEXT   := Color(0.65, 0.88, 0.75)
const C_DIM    := Color(0.35, 0.52, 0.43)
const C_ACCENT := Color(0.22, 0.92, 0.48)

# Campaign size tiers — mirror MainMenu's SMALL / MEDIUM / LARGE.
const SIZE_SMALL  := 18
const SIZE_MEDIUM := 35
const SIZE_LARGE  := 55
const SIZES := [SIZE_SMALL, SIZE_MEDIUM, SIZE_LARGE]
const SIZE_LABELS := ["SMALL (18)", "MEDIUM (35)", "LARGE (55)"]

const MAX_BOTS_PER_SIDE := 7   # 1 human + up to 7 bots fits an 8-commander side

const BotPeerBase := preload("res://scripts/net/NetManager.gd")

var _size_pick: OptionButton
var _seed_edit: LineEdit
var _friendly_lbl: Label
var _enemy_lbl: Label
var _summary_lbl: Label

# Local human is always 1 friendly commander; these are the BOT counts per side.
var _friendly_bots: int = 0
var _enemy_bots: int = 1


func _ready() -> void:
	_build_ui()
	_refresh()


# ── UI construction ──────────────────────────────────────────────────────────
func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = C_BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var root := VBoxContainer.new()
	root.position = Vector2(80, 64)
	root.custom_minimum_size = Vector2(1120, 0)
	root.add_theme_constant_override("separation", 16)
	add_child(root)

	root.add_child(_make_title("// CAMPAIGN / SKIRMISH SETUP  ·  TWO SIDES, MANY COMMANDERS"))

	# ── Map + seed row ──
	var cfg := HBoxContainer.new()
	cfg.add_theme_constant_override("separation", 12)
	root.add_child(cfg)

	cfg.add_child(_make_label("MAP SIZE"))
	_size_pick = OptionButton.new()
	for s in SIZE_LABELS:
		_size_pick.add_item(s)
	_size_pick.selected = 0
	_size_pick.custom_minimum_size = Vector2(150, 32)
	cfg.add_child(_size_pick)

	cfg.add_child(_make_label("SEED"))
	_seed_edit = LineEdit.new()
	_seed_edit.text = str(_fresh_seed())
	_seed_edit.custom_minimum_size = Vector2(180, 32)
	cfg.add_child(_seed_edit)

	var reroll := _make_button("REROLL")
	reroll.custom_minimum_size = Vector2(110, 32)
	reroll.pressed.connect(_on_reroll)
	cfg.add_child(reroll)

	# ── Friendly side: 1 human + bots ──
	root.add_child(_make_section("FRIENDLY SIDE  (YOUR SIDE)"))
	_friendly_lbl = _make_label("")
	root.add_child(_build_bot_stepper(_friendly_lbl, _on_friendly_step))

	# ── Enemy side: bots only ──
	root.add_child(_make_section("ENEMY SIDE"))
	_enemy_lbl = _make_label("")
	root.add_child(_build_bot_stepper(_enemy_lbl, _on_enemy_step))

	# ── Summary ──
	_summary_lbl = _make_label("")
	_summary_lbl.add_theme_color_override("font_color", C_ACCENT)
	root.add_child(_summary_lbl)

	# ── Action row ──
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 12)
	root.add_child(actions)

	var start_btn := _make_button("START CAMPAIGN")
	start_btn.custom_minimum_size = Vector2(200, 40)
	start_btn.pressed.connect(_on_start)
	actions.add_child(start_btn)

	var back_btn := _make_button("BACK TO MENU")
	back_btn.custom_minimum_size = Vector2(160, 40)
	back_btn.pressed.connect(_on_back)
	actions.add_child(back_btn)


func _build_bot_stepper(value_lbl: Label, step_cb: Callable) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)

	row.add_child(_make_label("BOTS"))

	var minus := _make_button("−")
	minus.custom_minimum_size = Vector2(40, 32)
	minus.pressed.connect(step_cb.bind(-1))
	row.add_child(minus)

	value_lbl.custom_minimum_size = Vector2(40, 32)
	value_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(value_lbl)

	var plus := _make_button("+")
	plus.custom_minimum_size = Vector2(40, 32)
	plus.pressed.connect(step_cb.bind(1))
	row.add_child(plus)

	return row


func _make_title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 22)
	l.add_theme_color_override("font_color", C_TEXT)
	return l


func _make_section(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 15)
	l.add_theme_color_override("font_color", C_ACCENT)
	return l


func _make_label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", C_TEXT)
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return l


func _make_button(text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(120, 32)
	return b


# ── Handlers ───────────────────────────────────────────────────────────────────
func _on_friendly_step(delta: int) -> void:
	_friendly_bots = clampi(_friendly_bots + delta, 0, MAX_BOTS_PER_SIDE)
	SoundManager.ui_click()
	_refresh()


func _on_enemy_step(delta: int) -> void:
	# At least one enemy commander must exist for a meaningful match.
	_enemy_bots = clampi(_enemy_bots + delta, 1, MAX_BOTS_PER_SIDE + 1)
	SoundManager.ui_click()
	_refresh()


func _on_reroll() -> void:
	_seed_edit.text = str(_fresh_seed())
	SoundManager.ui_click()
	_refresh()


func _on_back() -> void:
	SoundManager.ui_click()
	get_node("/root/Main").go_to(GameManager.State.MENU)


func _on_start() -> void:
	SoundManager.ui_click()
	# Local single-player: the local human is the canonical local commander.
	GameManager.local_peer_id = 0
	GameManager.players.clear()
	var sector_count: int = SIZES[_size_pick.selected]
	var seed_val: int = _read_seed()
	var seats := _build_seats()
	GameManager.start_multi_commander_campaign(sector_count, seed_val, seats)
	get_node("/root/Main").go_to(GameManager.State.TACTICAL)


# ── Seat array ─────────────────────────────────────────────────────────────────
# Build the shared seat array: one local human friendly commander (peer_id 0),
# then friendly bots, then enemy bots. Bot ids use the reserved virtual range so
# the shape matches the MP lobby's _finalize_seats output.
func _build_seats() -> Array:
	var out: Array = []
	out.append({
		"peer_id": 0,
		"side": 0,
		"team": 0,
		"is_bot": false,
		"name": "COMMANDER",
	})
	var bot_idx := 0
	for _i in _friendly_bots:
		out.append(_bot_seat(0, bot_idx))
		bot_idx += 1
	for _i in _enemy_bots:
		out.append(_bot_seat(1, bot_idx))
		bot_idx += 1
	return out


func _bot_seat(side: int, bot_idx: int) -> Dictionary:
	return {
		"peer_id": BotPeerBase.BOT_PEER_BASE + bot_idx,
		"side": side,
		"team": side,
		"is_bot": true,
		"name": "BOT %d" % (bot_idx + 1),
	}


func _refresh() -> void:
	_friendly_lbl.text = str(_friendly_bots)
	_enemy_lbl.text = str(_enemy_bots)
	var friendly_total := 1 + _friendly_bots
	_summary_lbl.text = "%d FRIENDLY  vs  %d ENEMY   ·   1 HUMAN + %d BOTS" % [
		friendly_total, _enemy_bots, _friendly_bots + _enemy_bots]


func _read_seed() -> int:
	var t := _seed_edit.text.strip_edges()
	if t.is_valid_int():
		return absi(int(t))
	# Non-numeric seed text → hash it so the player can type a word as a seed.
	return absi(hash(t))


func _fresh_seed() -> int:
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	return absi(rng.randi())
