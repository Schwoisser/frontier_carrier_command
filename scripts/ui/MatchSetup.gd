extends Control

# ── Single-player multi-commander match setup (M1) ───────────────────────────
#
# Local setup screen reached from MainMenu's CAMPAIGN / SKIRMISH entry. Picks map
# size, a campaign seed, and per-side bot counts, then builds the SHARED seat
# array and boots the unified campaign via GameManager.start_multi_commander_campaign.
#
# Two sides only: friendly (side 0 / team 0) and enemy (side 1 / team 1). In
# single-player the local human is always exactly one friendly commander
# (peer_id == 0); bots fill the rest of both sides. The seat array itself is
# built by MatchBoot.seats_for — the same function the MP lobby's seats come
# from — so the two entry paths cannot drift (RefactorPlan 5.5).
#
# Factions (specs/factions.md §3): the human picks their own; friendly bots fly
# it too (their side's first human). The enemy side has no human, so it gets its
# own picker — a fixed faction, or RANDOM: a pick from the campaign seed that is
# never the player's faction. Every seat carries the result in its `faction` key.
#
# UI chrome only — plain Control nodes (like LobbyScreen), not the tactical draw
# layer, so there is no `_draw` here and nothing goes through UIChrome. The radar
# palette is loosely mirrored; the node tree is built in code (out of the shared
# factories in ControlFactory.gd) so the .tscn stays a thin root-Control stub.

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# Palette tokens from TacticalPalette (RefactorPlan Phase 3); all three were
# already the canonical values, so nothing moves on screen. C_TEXT is the body
# colour ControlFactory already defaults every Label to, so it is named here
# only for a call site that wants to be explicit about it.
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

# Both faction briefs are this size so the two panels stay level and neither
# resizes as the picker changes the (variable-length) blurb inside it.
const BRIEF_SIZE := Vector2(520, 224)

const MatchBoot = preload("res://scripts/net/MatchBoot.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionBrief = preload("res://scripts/ui/FactionBrief.gd")
const MainNav = preload("res://scripts/ui/MainNav.gd")
const CF = preload("res://scripts/ui/ControlFactory.gd")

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
# Node construction only — this screen has no `_draw`, so the shared
# boilerplate comes from ControlFactory (RefactorPlan 5.6), not UIChrome. What
# stays here is what is specific to this screen: which rows exist, the bot
# steppers, and the two faction pickers' differing entry lists.
func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(CF.background(C_BG))

	var root := CF.root_column(Vector2(80, 64), 1120, 16)
	add_child(root)

	root.add_child(CF.title("// CAMPAIGN / SKIRMISH SETUP  ·  TWO SIDES, MANY COMMANDERS"))

	# ── Map + seed row ──
	var cfg := CF.hbox(12)
	root.add_child(cfg)

	cfg.add_child(CF.label("MAP SIZE"))
	_size_pick = CF.option_button(SIZE_LABELS, 0, Vector2(150, 32))
	cfg.add_child(_size_pick)

	cfg.add_child(CF.label("SEED"))
	_seed_edit = CF.line_edit(str(_fresh_seed()), Vector2(180, 32))
	cfg.add_child(_seed_edit)

	var reroll := CF.button("REROLL", Vector2(110, 32))
	reroll.pressed.connect(_on_reroll)
	cfg.add_child(reroll)

	# ── Friendly side: 1 human + bots ──
	root.add_child(CF.section("FRIENDLY SIDE  (YOUR SIDE)"))
	_friendly_lbl = CF.label("")
	_player_faction_pick = _make_faction_pick(false)
	root.add_child(_build_side_row("YOUR FACTION", _player_faction_pick,
		_friendly_lbl, _on_friendly_step))

	# ── Enemy side: bots only ──
	root.add_child(CF.section("ENEMY SIDE"))
	_enemy_lbl = CF.label("")
	_enemy_faction_pick = _make_faction_pick(true)
	root.add_child(_build_side_row("ENEMY FACTION", _enemy_faction_pick,
		_enemy_lbl, _on_enemy_step))

	# ── Faction briefs: yours on the left, the enemy's on the right ──
	var briefs := CF.hbox(16)
	root.add_child(briefs)
	_player_faction_info = CF.body_label(BRIEF_SIZE)
	briefs.add_child(CF.panel(_player_faction_info))
	_enemy_faction_info = CF.body_label(BRIEF_SIZE)
	briefs.add_child(CF.panel(_enemy_faction_info))

	# ── Summary ──
	_summary_lbl = CF.label("", C_ACCENT)
	root.add_child(_summary_lbl)

	# ── Action row ──
	var actions := CF.hbox(12)
	root.add_child(actions)

	var start_btn := CF.button("START CAMPAIGN", Vector2(200, 40))
	start_btn.pressed.connect(_on_start)
	actions.add_child(start_btn)

	var back_btn := CF.button("BACK TO MENU", Vector2(160, 40))
	back_btn.pressed.connect(_on_back)
	actions.add_child(back_btn)


# One side's row: its faction picker, then the bot-count stepper.
func _build_side_row(faction_caption: String, faction_pick: OptionButton,
		value_lbl: Label, step_cb: Callable) -> HBoxContainer:
	var row := CF.hbox(10)

	var caption := CF.label(faction_caption)
	caption.custom_minimum_size = Vector2(130, 32)
	row.add_child(caption)
	row.add_child(faction_pick)

	var bots_caption := CF.label("BOTS")
	bots_caption.custom_minimum_size = Vector2(70, 32)
	bots_caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(bots_caption)

	var minus := CF.button("−", Vector2(40, 32))
	minus.pressed.connect(step_cb.bind(-1))
	row.add_child(minus)

	value_lbl.custom_minimum_size = Vector2(40, 32)
	value_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(value_lbl)

	var plus := CF.button("+", Vector2(40, 32))
	plus.pressed.connect(step_cb.bind(1))
	row.add_child(plus)

	return row


# Faction picker. `with_random` puts RANDOM first (the enemy picker, whose
# entries line up with ENEMY_CHOICES); without it the index IS the faction id.
func _make_faction_pick(with_random: bool) -> OptionButton:
	var names: Array = []
	if with_random:
		names.append(FactionBrief.RANDOM_NAME)
	for id: int in Factions.COUNT:
		names.append(FactionBrief.title(id))
	var pick := CF.option_button(names, 0, Vector2(220, 32))
	pick.item_selected.connect(func(_i: int) -> void: _refresh())
	return pick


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
# This screen's seats, built by the ONE seat builder every entry path shares
# (MatchBoot.seats_for — RefactorPlan 5.5). There is no second copy of the seat
# shape, the seat order or the bot-id numbering here: the three things that make
# this path single-player are its INPUTS.
#
#   * The human roster is exactly ONE entry — the local commander, peer_id 0,
#     named "COMMANDER", flying the player's pick. The pick is validated the way
#     any roster entry's is (MatchBoot.entry_faction: an id no faction has reads
#     as the Federation), so no validation happens here either.
#   * The fill is LITERAL, [friendly_bots, enemy_bots]: there is no mode here to
#     cap it against (the lobby caps its own with MatchBoot.bot_fill_for_mode).
#     friendly_bots == 0 is exactly the lobby's co-op shape — side 0 unfilled,
#     so BOT_PEER_BASE + 0 lands on side 1.
#   * `enemy_choice` goes in as the ai_choice, and side_factions_of resolves it
#     for the human-less side 1 by the lobby's own rule: friendly bots take the
#     human's faction, a fixed enemy id is used as given, and Factions.RANDOM
#     becomes a pick from `seed_val` that is never the player's faction.
#
# Static on its inputs so tests can build seats without the screen.
static func build_seats(friendly_bots: int, enemy_bots: int, player_faction: int,
		enemy_choice: int, seed_val: int) -> Array:
	var roster: Array = [{
		"peer_id": 0,
		"team": 0,
		"name": "COMMANDER",
		"faction": player_faction,
	}]
	return MatchBoot.seats_for(roster, [friendly_bots, enemy_bots], seed_val,
		enemy_choice)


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
