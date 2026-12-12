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
# Factions (specs/factions.md §3): the human picks their own; friendly bots fly
# it too (their side's first human). The enemy side has no human, so it gets its
# own picker — a fixed faction, or RANDOM: a pick from the campaign seed that is
# never the player's faction. Every seat carries the result in its `faction` key.
#
# UI chrome only — plain Control nodes (like LobbyScreen), not the tactical draw
# layer. The radar palette is loosely mirrored; the node tree is built in code so
# the .tscn stays a thin root-Control stub.

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# Palette tokens from TacticalPalette (RefactorPlan Phase 3); all three were
# already the canonical values, so nothing moves on screen.
const C_BG     := Pal.C_BG
const C_TEXT   := Pal.C_TEXT
const C_ACCENT := Pal.C_ACCENT

# Campaign size tiers — mirror MainMenu's SMALL / MEDIUM / LARGE.
const SIZE_SMALL  := 18
const SIZE_MEDIUM := 35
const SIZE_LARGE  := 55
const SIZES := [SIZE_SMALL, SIZE_MEDIUM, SIZE_LARGE]
const SIZE_LABELS := ["SMALL (18)", "MEDIUM (35)", "LARGE (55)"]

const MAX_BOTS_PER_SIDE := 7   # 1 human + up to 7 bots fits an 8-commander side

const BotPeerBase := preload("res://scripts/net/NetManager.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionBrief = preload("res://scripts/ui/FactionBrief.gd")
const MainNav = preload("res://scripts/ui/MainNav.gd")

# Enemy-faction picker entries, index-aligned with the OptionButton: RANDOM
# first (the default), then the four factions in id order.
const ENEMY_CHOICES: Array[int] = [Factions.RANDOM, Factions.Id.FEDERATION,
	Factions.Id.CAVE_CATS, Factions.Id.LYCEUM, Factions.Id.LITANY]

var _size_pick: OptionButton
var _seed_edit: LineEdit
var _friendly_lbl: Label
var _enemy_lbl: Label
var _summary_lbl: Label
var _player_faction_pick: OptionButton
var _enemy_faction_pick: OptionButton
var _player_faction_info: Label
var _enemy_faction_info: Label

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
	_player_faction_pick = _make_faction_pick(false)
	root.add_child(_build_side_row("YOUR FACTION", _player_faction_pick,
		_friendly_lbl, _on_friendly_step))

	# ── Enemy side: bots only ──
	root.add_child(_make_section("ENEMY SIDE"))
	_enemy_lbl = _make_label("")
	_enemy_faction_pick = _make_faction_pick(true)
	root.add_child(_build_side_row("ENEMY FACTION", _enemy_faction_pick,
		_enemy_lbl, _on_enemy_step))

	# ── Faction briefs: yours on the left, the enemy's on the right ──
	var briefs := HBoxContainer.new()
	briefs.add_theme_constant_override("separation", 16)
	root.add_child(briefs)
	_player_faction_info = _make_faction_info()
	briefs.add_child(_wrap_panel(_player_faction_info))
	_enemy_faction_info = _make_faction_info()
	briefs.add_child(_wrap_panel(_enemy_faction_info))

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


# One side's row: its faction picker, then the bot-count stepper.
func _build_side_row(faction_caption: String, faction_pick: OptionButton,
		value_lbl: Label, step_cb: Callable) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)

	var caption := _make_label(faction_caption)
	caption.custom_minimum_size = Vector2(130, 32)
	row.add_child(caption)
	row.add_child(faction_pick)

	var bots_caption := _make_label("BOTS")
	bots_caption.custom_minimum_size = Vector2(70, 32)
	bots_caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(bots_caption)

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


# Faction picker. `with_random` puts RANDOM first (the enemy picker, whose
# entries line up with ENEMY_CHOICES); without it the index IS the faction id.
func _make_faction_pick(with_random: bool) -> OptionButton:
	var pick := OptionButton.new()
	if with_random:
		pick.add_item(FactionBrief.RANDOM_NAME)
	for id: int in Factions.COUNT:
		pick.add_item(FactionBrief.title(id))
	pick.selected = 0
	pick.custom_minimum_size = Vector2(220, 32)
	pick.item_selected.connect(func(_i: int) -> void: _refresh())
	return pick


func _make_faction_info() -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", 12)
	l.add_theme_color_override("font_color", C_TEXT)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.custom_minimum_size = Vector2(520, 224)
	l.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	return l


func _wrap_panel(content: Control) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.add_child(content)
	return panel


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
	MainNav.go_to(self, GameManager.State.MENU)


func _on_start() -> void:
	SoundManager.ui_click()
	# Local single-player: the local human is the canonical local commander.
	GameManager.local_peer_id = 0
	GameManager.players.clear()
	var sector_count: int = SIZES[_size_pick.selected]
	var seed_val: int = _read_seed()
	var seats: Array = build_seats(_friendly_bots, _enemy_bots,
		_player_faction(), _enemy_choice(), seed_val)
	GameManager.start_multi_commander_campaign(sector_count, seed_val, seats)
	MainNav.go_to(self, GameManager.State.TACTICAL)


# ── Seat array ─────────────────────────────────────────────────────────────────
# Build the shared seat array: one local human friendly commander (peer_id 0),
# then friendly bots, then enemy bots. Bot ids use the reserved virtual range so
# the shape matches MatchBoot.build_seats' output.
#
# Factions follow the lobby's rule (MatchBoot.side_factions_of): friendly bots
# fly the human's faction; the human-less enemy side flies `enemy_choice`, or on
# Factions.RANDOM a pick from `seed_val` that is never the player's faction.
# Static on its inputs so tests can build seats without the screen.
static func build_seats(friendly_bots: int, enemy_bots: int, player_faction: int,
		enemy_choice: int, seed_val: int) -> Array:
	var friendly_faction: int = player_faction if Factions.is_valid(player_faction) \
		else Factions.DEFAULT
	var enemy_faction: int = Factions.resolve_choice(enemy_choice, seed_val, 1,
		friendly_faction)
	var out: Array = []
	out.append({
		"peer_id": 0,
		"side": 0,
		"team": 0,
		"is_bot": false,
		"name": "COMMANDER",
		"faction": friendly_faction,
	})
	var bot_idx := 0
	for _i in friendly_bots:
		out.append(_bot_seat(0, bot_idx, friendly_faction))
		bot_idx += 1
	for _i in enemy_bots:
		out.append(_bot_seat(1, bot_idx, enemy_faction))
		bot_idx += 1
	return out


static func _bot_seat(side: int, bot_idx: int, faction: int) -> Dictionary:
	return {
		"peer_id": BotPeerBase.BOT_PEER_BASE + bot_idx,
		"side": side,
		"team": side,
		"is_bot": true,
		"name": "BOT %d" % (bot_idx + 1),
		"faction": faction,
	}


func _player_faction() -> int:
	return _player_faction_pick.selected


func _enemy_choice() -> int:
	return ENEMY_CHOICES[_enemy_faction_pick.selected]


func _refresh() -> void:
	_friendly_lbl.text = str(_friendly_bots)
	_enemy_lbl.text = str(_enemy_bots)
	var friendly_total := 1 + _friendly_bots
	var enemy_choice: int = _enemy_choice()
	var enemy_tag: String = FactionBrief.RANDOM_NAME if enemy_choice == Factions.RANDOM \
		else Factions.tag(enemy_choice)
	_summary_lbl.text = "%d FRIENDLY [%s]  vs  %d ENEMY [%s]   ·   1 HUMAN + %d BOTS" % [
		friendly_total, Factions.tag(_player_faction()), _enemy_bots, enemy_tag,
		_friendly_bots + _enemy_bots]
	_player_faction_info.text = FactionBrief.text(_player_faction())
	_enemy_faction_info.text = FactionBrief.random_text(_player_faction()) \
		if enemy_choice == Factions.RANDOM else FactionBrief.text(enemy_choice)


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
