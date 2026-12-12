extends Control

# ── Multiplayer lobby screen (Phase 1 — Agent #1) ────────────────────────────
#
# Pre-match networked lobby: HOST / JOIN, match kind (CAMPAIGN — the shared
# multi-commander campaign, default — or SKIRMISH, the one-map battle), mode
# selector (1v1 / 2v2 / 4v4 / coop), campaign bot fill, co-op AI difficulty, the
# faction of a side with no human (host setting), player-name + address + port
# fields, a live roster list (connected players + team + faction tag), the
# local player's faction picker with its brief, and READY / START. Wires its
# controls to the NetManager autoload.
#
# THIS SCREEN OWNS THE HANDOFF into the tactical view (RefactorPlan 5.4). The
# transport announces the match with `match_started`; the swap to TacticalView is
# done here, because the lobby is the one screen live on the HOST (which started
# the match itself) and on every CLIENT (which learns about it from the start
# handshake) when the match begins.
#
# This is UI chrome, not the tactical draw layer — plain Control nodes are fine
# (per the work-package note). The radar palette is loosely mirrored. The node
# tree is built in code so the .tscn stays a thin root-Control stub; everything
# the player touches is created and laid out here in _ready.

const Pal = preload("res://scripts/render/TacticalPalette.gd")

# Palette tokens from TacticalPalette (RefactorPlan Phase 3). Every value here
# was already byte-identical to the canonical token, so this is an aliasing
# change with no visual effect.
const C_BG     := Pal.C_BG
const C_TEXT   := Pal.C_TEXT
const C_DIM    := Pal.C_DIM_MENU
const C_ACCENT := Pal.C_ACCENT
const C_DANGER := Pal.C_DANGER

const Factions = preload("res://scripts/data/Factions.gd")
const FactionBrief = preload("res://scripts/ui/FactionBrief.gd")
const MainNav = preload("res://scripts/ui/MainNav.gd")

const MODES := ["1v1", "2v2", "4v4", "coop"]
# Co-op AI difficulty, host-only. Index matches NetManager.coop_difficulty and
# TacticalView.COOP_DIFFICULTY_TIER / _SIZE (Agent #7/#8).
const DIFFICULTIES := ["RECRUIT", "VETERAN", "ELITE"]
# Match kind, index-aligned with the picker. CAMPAIGN first = the default.
const KINDS := [NetManager.KIND_CAMPAIGN, NetManager.KIND_SKIRMISH]
const KIND_LABELS := ["CAMPAIGN", "SKIRMISH"]
# Campaign bot commanders per side (NetManager.bots_per_team).
const MAX_BOTS_PER_SIDE := 4

var _name_edit: LineEdit
var _addr_edit: LineEdit
var _port_edit: LineEdit
var _kind_pick: OptionButton
var _mode_pick: OptionButton
var _bots_pick: OptionButton
var _bots_label: Label
var _diff_pick: OptionButton
var _diff_label: Label
var _ai_faction_pick: OptionButton
var _host_btn: Button
var _join_btn: Button
var _leave_btn: Button
var _ready_btn: Button
var _start_btn: Button
var _status_lbl: Label
var _roster_box: VBoxContainer
var _faction_pick: OptionButton
var _faction_info: Label

var _local_ready: bool = false


func _ready() -> void:
	_build_ui()
	_wire_net()
	_refresh()


func _exit_tree() -> void:
	# Tearing down the lobby (e.g. backing out) drops the connection cleanly so a
	# stale ENet peer never lingers into the tactical scene without a match.
	if NetManager.is_active() and GameManager.state == GameManager.State.MENU:
		NetManager.leave()


# ── UI construction ──────────────────────────────────────────────────────────
func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)

	var bg := ColorRect.new()
	bg.color = C_BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var root := VBoxContainer.new()
	root.position = Vector2(80, 56)
	root.custom_minimum_size = Vector2(1120, 0)
	root.add_theme_constant_override("separation", 14)
	add_child(root)

	root.add_child(_make_title("// MULTIPLAYER LOBBY"))

	# ── Connection row: name, address, port, mode ──
	var conn := HBoxContainer.new()
	conn.add_theme_constant_override("separation", 12)
	root.add_child(conn)

	conn.add_child(_make_label("CALLSIGN"))
	_name_edit = LineEdit.new()
	_name_edit.text = "PLAYER"
	_name_edit.custom_minimum_size = Vector2(180, 32)
	conn.add_child(_name_edit)

	conn.add_child(_make_label("HOST ADDR"))
	_addr_edit = LineEdit.new()
	_addr_edit.text = "127.0.0.1"
	_addr_edit.custom_minimum_size = Vector2(160, 32)
	conn.add_child(_addr_edit)

	conn.add_child(_make_label("PORT"))
	_port_edit = LineEdit.new()
	_port_edit.text = str(NetManager.DEFAULT_PORT)
	_port_edit.custom_minimum_size = Vector2(90, 32)
	conn.add_child(_port_edit)

	conn.add_child(_make_label("KIND"))
	_kind_pick = OptionButton.new()
	for k in KIND_LABELS:
		_kind_pick.add_item(k)
	_kind_pick.selected = 0   # CAMPAIGN
	_kind_pick.custom_minimum_size = Vector2(130, 32)
	_kind_pick.item_selected.connect(_on_kind_changed)
	conn.add_child(_kind_pick)

	conn.add_child(_make_label("MODE"))
	_mode_pick = OptionButton.new()
	for m in MODES:
		_mode_pick.add_item(m)
	_mode_pick.custom_minimum_size = Vector2(110, 32)
	_mode_pick.item_selected.connect(func(_i: int) -> void: _refresh())
	conn.add_child(_mode_pick)

	# AI difficulty — only meaningful in co-op, so the control greys out (rather
	# than disappearing) in the PvP modes to keep the row from reflowing.
	_diff_label = _make_label("AI")
	conn.add_child(_diff_label)
	_diff_pick = OptionButton.new()
	for d in DIFFICULTIES:
		_diff_pick.add_item(d)
	_diff_pick.selected = 1   # VETERAN
	_diff_pick.custom_minimum_size = Vector2(120, 32)
	_diff_pick.item_selected.connect(_on_difficulty_changed)
	conn.add_child(_diff_pick)

	# Bot commanders per side — campaign only (greys out in skirmish).
	_bots_label = _make_label("BOTS/SIDE")
	conn.add_child(_bots_label)
	_bots_pick = OptionButton.new()
	for n in MAX_BOTS_PER_SIDE + 1:
		_bots_pick.add_item(str(n))
	_bots_pick.selected = 1
	_bots_pick.custom_minimum_size = Vector2(70, 32)
	_bots_pick.item_selected.connect(_on_bots_changed)
	conn.add_child(_bots_pick)

	# ── Host setting row: the faction of a side with no human ──
	# Its own row, right under the bot stepper: the connection row is full. The
	# host sets it; a joiner sees the host's value, greyed out. RANDOM first.
	var ai_row := HBoxContainer.new()
	ai_row.add_theme_constant_override("separation", 12)
	root.add_child(ai_row)

	ai_row.add_child(_make_label("AI SIDE FACTION"))
	_ai_faction_pick = OptionButton.new()
	_ai_faction_pick.add_item(FactionBrief.choice_title(Factions.RANDOM))
	for id: int in Factions.COUNT:
		_ai_faction_pick.add_item(FactionBrief.choice_title(id))
	_ai_faction_pick.selected = _ai_index_of(Factions.RANDOM)
	_ai_faction_pick.custom_minimum_size = Vector2(220, 32)
	_ai_faction_pick.item_selected.connect(_on_ai_faction_changed)
	ai_row.add_child(_ai_faction_pick)
	var ai_note := _make_label(FactionBrief.AI_SIDE_NOTE)
	ai_note.add_theme_color_override("font_color", C_DIM)
	ai_row.add_child(ai_note)

	# ── Action row: HOST / JOIN / LEAVE ──
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", 12)
	root.add_child(actions)

	_host_btn = _make_button("HOST GAME")
	_host_btn.pressed.connect(_on_host)
	actions.add_child(_host_btn)

	_join_btn = _make_button("JOIN GAME")
	_join_btn.pressed.connect(_on_join)
	actions.add_child(_join_btn)

	_leave_btn = _make_button("LEAVE")
	_leave_btn.pressed.connect(_on_leave)
	actions.add_child(_leave_btn)

	var back_btn := _make_button("BACK TO MENU")
	back_btn.pressed.connect(_on_back)
	actions.add_child(back_btn)

	# ── Status line ──
	_status_lbl = _make_label("OFFLINE — host or join to begin")
	_status_lbl.add_theme_color_override("font_color", C_DIM)
	root.add_child(_status_lbl)

	# ── Roster (left) + the local player's faction (right) ──
	var mid := HBoxContainer.new()
	mid.add_theme_constant_override("separation", 16)
	root.add_child(mid)

	var roster_col := VBoxContainer.new()
	roster_col.add_theme_constant_override("separation", 14)
	mid.add_child(roster_col)

	var roster_hdr := _make_label("CONNECTED PLAYERS")
	roster_hdr.add_theme_color_override("font_color", C_ACCENT)
	roster_hdr.custom_minimum_size = Vector2(0, 32)
	roster_col.add_child(roster_hdr)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(560, 240)
	roster_col.add_child(panel)
	_roster_box = VBoxContainer.new()
	_roster_box.add_theme_constant_override("separation", 6)
	panel.add_child(_roster_box)

	# Every player picks their own faction, before or after connecting, until
	# the match starts. The pick is synced on the roster like the ready flag.
	var faction_col := VBoxContainer.new()
	faction_col.add_theme_constant_override("separation", 14)
	mid.add_child(faction_col)

	var faction_row := HBoxContainer.new()
	faction_row.add_theme_constant_override("separation", 12)
	faction_col.add_child(faction_row)
	var faction_hdr := _make_label("YOUR FACTION")
	faction_hdr.add_theme_color_override("font_color", C_ACCENT)
	faction_row.add_child(faction_hdr)
	_faction_pick = OptionButton.new()
	for id: int in Factions.COUNT:
		_faction_pick.add_item(FactionBrief.title(id))
	_faction_pick.selected = Factions.DEFAULT
	_faction_pick.custom_minimum_size = Vector2(220, 32)
	_faction_pick.item_selected.connect(_on_faction_changed)
	faction_row.add_child(_faction_pick)

	var faction_panel := PanelContainer.new()
	faction_panel.custom_minimum_size = Vector2(520, 240)
	faction_col.add_child(faction_panel)
	_faction_info = Label.new()
	_faction_info.add_theme_font_size_override("font_size", 12)
	_faction_info.add_theme_color_override("font_color", C_TEXT)
	_faction_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_faction_info.custom_minimum_size = Vector2(500, 0)
	_faction_info.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	faction_panel.add_child(_faction_info)

	# ── Ready / Start row ──
	var ready_row := HBoxContainer.new()
	ready_row.add_theme_constant_override("separation", 12)
	root.add_child(ready_row)

	_ready_btn = _make_button("READY")
	_ready_btn.pressed.connect(_on_ready)
	ready_row.add_child(_ready_btn)

	_start_btn = _make_button("START MATCH  (HOST)")
	_start_btn.pressed.connect(_on_start)
	ready_row.add_child(_start_btn)


func _make_title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 22)
	l.add_theme_color_override("font_color", C_TEXT)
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
	b.custom_minimum_size = Vector2(160, 36)
	return b


# ── NetManager wiring ────────────────────────────────────────────────────────
func _wire_net() -> void:
	NetManager.lobby_changed.connect(_refresh)
	NetManager.match_ended.connect(_refresh)
	NetManager.peer_dropped.connect(_on_peer_dropped)
	# Connected LAST of the lobby's handlers, and after the LockstepEngine
	# autoload's: NetManager emits match_started once the world is built, the
	# engine arms on it, and only then does the scene swap below start.
	NetManager.match_started.connect(_on_match_started)


# Both start paths land here — the host's own start_match() and a client's
# _begin_match handshake — so neither can end up in a match without its screen.
# NetManager has already built the match's world and armed the LockstepEngine by
# now; Main's fade keeps this screen alive until the swap, so leaving the match
# announcement and the navigation in one frame matches the old ordering exactly.
func _on_match_started(_seed: int, _players: Array) -> void:
	MainNav.go_to(self, GameManager.State.TACTICAL)


func _on_host() -> void:
	var port := _read_port()
	NetManager.coop_difficulty = _diff_pick.selected
	# Recorded first: host_game mints the host's roster entry with it.
	NetManager.set_faction(_faction_pick.selected)
	NetManager.host_game(port, MODES[_mode_pick.selected], _name_edit.text,
		KINDS[_kind_pick.selected])
	NetManager.set_bots_per_team(_bots_pick.selected)
	NetManager.set_ai_side_faction(_ai_choice_of(_ai_faction_pick.selected))
	SoundManager.ui_click()
	_refresh()


func _on_join() -> void:
	var port := _read_port()
	# Recorded first: sent to the host as soon as the connection is up.
	NetManager.set_faction(_faction_pick.selected)
	NetManager.join_game(_addr_edit.text.strip_edges(), port, _name_edit.text)
	SoundManager.ui_click()
	_refresh()


func _on_leave() -> void:
	NetManager.leave()
	_local_ready = false
	SoundManager.ui_click()
	_refresh()


func _on_back() -> void:
	if NetManager.is_active():
		NetManager.leave()
	SoundManager.ui_click()
	MainNav.go_to(self, GameManager.State.MENU)


# Host-only. The chosen difficulty is carried to every client in the start
# handshake (NetManager._begin_match), so all peers scale the AI identically.
func _on_difficulty_changed(idx: int) -> void:
	if NetManager.is_host() or not NetManager.is_active():
		NetManager.coop_difficulty = idx
	_refresh()


# Host-only while hosting (synced to clients with the roster); before hosting it
# just records the choice host_game will use.
func _on_kind_changed(idx: int) -> void:
	if NetManager.is_active() and NetManager.is_host():
		NetManager.set_match_kind(KINDS[idx])
	_refresh()


func _on_bots_changed(idx: int) -> void:
	if NetManager.is_active() and NetManager.is_host():
		NetManager.set_bots_per_team(idx)
	_refresh()


# Host-only while hosting (synced to clients with the roster); before hosting it
# just records the choice _on_host will send.
func _on_ai_faction_changed(idx: int) -> void:
	if NetManager.is_active() and NetManager.is_host():
		NetManager.set_ai_side_faction(_ai_choice_of(idx))
	_refresh()


# The AI SIDE FACTION picker lists RANDOM first, then the factions in id order.
func _ai_choice_of(idx: int) -> int:
	return Factions.RANDOM if idx <= 0 else idx - 1


func _ai_index_of(choice: int) -> int:
	return choice + 1 if Factions.is_valid(choice) else 0


# Any player, any time before the match starts. Offline it only records the
# pick; in a lobby the host writes it into the roster and every client sees it.
func _on_faction_changed(idx: int) -> void:
	NetManager.set_faction(idx)
	SoundManager.ui_click()
	_refresh()


func _on_ready() -> void:
	_local_ready = not _local_ready
	NetManager.set_ready(_local_ready)
	SoundManager.ui_click()
	_refresh()


func _on_start() -> void:
	if not NetManager.is_host():
		return
	if not NetManager.all_ready():
		_status_lbl.text = "ALL PLAYERS MUST BE READY TO START"
		_status_lbl.add_theme_color_override("font_color", C_DANGER)
		return
	SoundManager.ui_click()
	NetManager.start_match()


func _on_peer_dropped(peer_id: int) -> void:
	_status_lbl.text = "PEER %d DROPPED" % peer_id
	_status_lbl.add_theme_color_override("font_color", C_DANGER)
	_refresh()


func _read_port() -> int:
	var p := int(_port_edit.text.strip_edges())
	if p <= 0 or p > 65535:
		p = NetManager.DEFAULT_PORT
	return p


# ── Refresh (driven by lobby_changed) ────────────────────────────────────────
func _refresh() -> void:
	var active := NetManager.is_active()
	var host := NetManager.is_host()

	_host_btn.disabled = active
	_join_btn.disabled = active
	_mode_pick.disabled = active or not host
	# Kind, bot fill and the AI side faction are host dials that stay settable
	# until the match starts; a client's pickers mirror the host's synced values.
	if active and not host:
		var k: int = KINDS.find(NetManager.match_kind)
		if k >= 0:
			_kind_pick.selected = k
		_bots_pick.selected = clampi(NetManager.bots_per_team, 0, MAX_BOTS_PER_SIDE)
		_ai_faction_pick.selected = _ai_index_of(NetManager.ai_side_faction)
	_kind_pick.disabled = active and not host
	_ai_faction_pick.disabled = active and not host
	var is_campaign: bool = KINDS[_kind_pick.selected] == NetManager.KIND_CAMPAIGN
	_bots_pick.disabled = not is_campaign or (active and not host)
	_bots_label.add_theme_color_override("font_color",
		C_TEXT if is_campaign else C_DIM)
	# Difficulty is a host-side, skirmish-co-op-only dial (a campaign's enemy is
	# bot commanders, not the tiered co-op AI fleet).
	var is_coop_mode: bool = (NetManager.match_mode if active \
		else MODES[_mode_pick.selected]) == "coop" and not is_campaign
	_diff_pick.disabled = not is_coop_mode or (active and not host)
	_diff_label.add_theme_color_override("font_color",
		C_TEXT if is_coop_mode else C_DIM)
	_addr_edit.editable = not active
	_port_edit.editable = not active
	_name_edit.editable = not active
	_leave_btn.disabled = not active
	_ready_btn.disabled = not active
	_start_btn.disabled = not (active and host)
	_ready_btn.text = "UNREADY" if _local_ready else "READY"
	_faction_info.text = FactionBrief.text(_faction_pick.selected)

	if active:
		if host:
			var mode_tag: String = _kind_tag() + " " + NetManager.match_mode
			if NetManager.is_coop():
				mode_tag += " / " + DIFFICULTIES[clampi(NetManager.coop_difficulty, 0, 2)]
			_status_lbl.text = "HOSTING  ·  %s  ·  %d/%d PLAYERS  ·  %s" % [
				mode_tag, NetManager.player_count(),
				NetManager.MAX_CLIENTS,
				("ALL READY" if NetManager.all_ready() else "WAITING FOR READY")]
		elif NetManager.local_peer_id != 0:
			_status_lbl.text = "CONNECTED  ·  %s %s  ·  PEER %d" % [
				_kind_tag(), NetManager.match_mode, NetManager.local_peer_id]
		else:
			_status_lbl.text = "CONNECTING…"
		_status_lbl.add_theme_color_override("font_color", C_ACCENT)
	else:
		_status_lbl.text = "OFFLINE — host or join to begin"
		_status_lbl.add_theme_color_override("font_color", C_DIM)

	_rebuild_roster()


func _rebuild_roster() -> void:
	for child in _roster_box.get_children():
		child.queue_free()

	if not NetManager.is_active() or NetManager.players.is_empty():
		var empty := _make_label("  (no players)")
		empty.add_theme_color_override("font_color", C_DIM)
		_roster_box.add_child(empty)
		return

	for p in NetManager.players:
		var pid := int(p["peer_id"])
		var nm := String(p["name"])
		var team := int(p["team"])
		var is_self := pid == NetManager.local_peer_id
		var ready_tag := "[READY]" if NetManager.is_peer_ready(pid) else "[    ]"
		var self_tag := "  < YOU" if is_self else ""
		var team_tag: String = "TEAM %d" % team
		if NetManager.is_coop():
			team_tag = "ALLIED"
		var row := _make_label("  %s  %s  %s  %s  %s%s" % [
			ready_tag, team_tag, NetManager.entry_faction_tag(p), nm,
			("(HOST)" if pid == 1 else "PEER %d" % pid), self_tag])
		row.add_theme_color_override("font_color", C_ACCENT if is_self else C_TEXT)
		_roster_box.add_child(row)

	if NetManager.is_campaign() and NetManager.bots_per_team > 0:
		var bot_row := _make_label("  [ BOT ]  up to %d bot commander(s) per side" %
			NetManager.bots_per_team)
		bot_row.add_theme_color_override("font_color", C_DIM)
		_roster_box.add_child(bot_row)
		var bot_faction_row := _make_label(
			"           faction: their side's first player's, else the AI side faction (%s)" %
			FactionBrief.choice_tag(NetManager.ai_side_faction))
		bot_faction_row.add_theme_color_override("font_color", C_DIM)
		_roster_box.add_child(bot_faction_row)

	if NetManager.is_coop():
		var ai_row := _make_label("  [ AI ]   HOSTILE  %s FLEET  ·  faction %s" % [
			DIFFICULTIES[clampi(NetManager.coop_difficulty, 0, 2)],
			FactionBrief.choice_tag(NetManager.ai_side_faction)])
		ai_row.add_theme_color_override("font_color", C_DANGER)
		_roster_box.add_child(ai_row)


func _kind_tag() -> String:
	return "CAMPAIGN" if NetManager.is_campaign() else "SKIRMISH"
