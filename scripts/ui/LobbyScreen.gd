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
# (per the work-package note), so there is no `_draw` here and none of this goes
# through UIChrome. The radar palette is loosely mirrored. The node tree is built
# in code so the .tscn stays a thin root-Control stub; everything the player
# touches is created in `_build_ui`'s five band builders, out of the node
# factories in ControlFactory.gd that this screen shares with MatchSetup.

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
const CF = preload("res://scripts/ui/ControlFactory.gd")

const MODES := ["1v1", "2v2", "4v4", "coop"]
# Co-op AI difficulty, host-only. Index matches NetManager.coop_difficulty and
# TacticalView.COOP_DIFFICULTY_TIER / _SIZE (Agent #7/#8).
const DIFFICULTIES := ["RECRUIT", "VETERAN", "ELITE"]
# Match kind, index-aligned with the picker. CAMPAIGN first = the default.
const KINDS := [NetManager.KIND_CAMPAIGN, NetManager.KIND_SKIRMISH]
const KIND_LABELS := ["CAMPAIGN", "SKIRMISH"]
# Campaign bot commanders per side (NetManager.bots_per_team).
const MAX_BOTS_PER_SIDE := 4
# Every button on this screen is the same size; the pickers and fields are not.
const BTN_SIZE := Vector2(160, 36)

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
# Five straight-line builders, one per band of the screen, top to bottom
# (RefactorPlan 5.6). Each is handed the root column, appends its own row(s) and
# assigns the member handles `_refresh` later drives — so the order the bands
# appear in on screen is the order they appear in here, and nothing else in
# `_build_ui` has to be read to know where a control lives. The repeated node
# boilerplate (a centred body-colour Label, an HBox with a separation override,
# a filled OptionButton) lives in ControlFactory, shared with MatchSetup.
func _build_ui() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(CF.background(C_BG))

	var root := CF.root_column(Vector2(80, 56), 1120, 14)
	add_child(root)
	root.add_child(CF.title("// MULTIPLAYER LOBBY"))

	_build_connection_row(root)
	_build_ai_faction_row(root)
	_build_action_row(root)
	_build_roster_and_faction(root)
	_build_ready_row(root)


# Band 1 — who and where: callsign, host address and port, then the host's
# match dials (KIND, MODE, the co-op AI difficulty, the campaign bot fill).
# The AI and BOTS controls GREY OUT rather than disappear when the kind or mode
# makes them meaningless, so the row never reflows; `_refresh` owns that.
func _build_connection_row(root: VBoxContainer) -> void:
	var conn := CF.hbox(12)
	root.add_child(conn)

	conn.add_child(CF.label("CALLSIGN"))
	_name_edit = CF.line_edit("PLAYER", Vector2(180, 32))
	conn.add_child(_name_edit)

	conn.add_child(CF.label("HOST ADDR"))
	_addr_edit = CF.line_edit("127.0.0.1", Vector2(160, 32))
	conn.add_child(_addr_edit)

	conn.add_child(CF.label("PORT"))
	_port_edit = CF.line_edit(str(NetManager.DEFAULT_PORT), Vector2(90, 32))
	conn.add_child(_port_edit)

	conn.add_child(CF.label("KIND"))
	_kind_pick = CF.option_button(KIND_LABELS, 0, Vector2(130, 32))  # CAMPAIGN
	_kind_pick.item_selected.connect(_on_kind_changed)
	conn.add_child(_kind_pick)

	conn.add_child(CF.label("MODE"))
	_mode_pick = CF.option_button(MODES, 0, Vector2(110, 32))
	_mode_pick.item_selected.connect(func(_i: int) -> void: _refresh())
	conn.add_child(_mode_pick)

	_diff_label = CF.label("AI")
	conn.add_child(_diff_label)
	_diff_pick = CF.option_button(DIFFICULTIES, 1, Vector2(120, 32))  # VETERAN
	_diff_pick.item_selected.connect(_on_difficulty_changed)
	conn.add_child(_diff_pick)

	_bots_label = CF.label("BOTS/SIDE")
	conn.add_child(_bots_label)
	_bots_pick = CF.option_button(range(MAX_BOTS_PER_SIDE + 1), 1, Vector2(70, 32))
	_bots_pick.item_selected.connect(_on_bots_changed)
	conn.add_child(_bots_pick)


# Band 2 — the faction of a side with no human. Its own row, right under the
# bot fill it belongs with, because the connection row above is full. The host
# sets it; a joiner sees the host's synced value, greyed out. RANDOM first, so
# the picker's indices are _ai_choice_of / _ai_index_of, not faction ids.
func _build_ai_faction_row(root: VBoxContainer) -> void:
	var ai_row := CF.hbox(12)
	root.add_child(ai_row)

	ai_row.add_child(CF.label("AI SIDE FACTION"))
	var choices: Array = [FactionBrief.choice_title(Factions.RANDOM)]
	for id: int in Factions.COUNT:
		choices.append(FactionBrief.choice_title(id))
	_ai_faction_pick = CF.option_button(choices, _ai_index_of(Factions.RANDOM),
		Vector2(220, 32))
	_ai_faction_pick.item_selected.connect(_on_ai_faction_changed)
	ai_row.add_child(_ai_faction_pick)
	ai_row.add_child(CF.label(FactionBrief.AI_SIDE_NOTE, C_DIM))


# Band 3 — the connection verbs, and the one status line under them that says
# what the lobby is currently doing (or which peer just dropped).
func _build_action_row(root: VBoxContainer) -> void:
	var actions := CF.hbox(12)
	root.add_child(actions)

	_host_btn = CF.button("HOST GAME", BTN_SIZE)
	_host_btn.pressed.connect(_on_host)
	actions.add_child(_host_btn)

	_join_btn = CF.button("JOIN GAME", BTN_SIZE)
	_join_btn.pressed.connect(_on_join)
	actions.add_child(_join_btn)

	_leave_btn = CF.button("LEAVE", BTN_SIZE)
	_leave_btn.pressed.connect(_on_leave)
	actions.add_child(_leave_btn)

	var back_btn := CF.button("BACK TO MENU", BTN_SIZE)
	back_btn.pressed.connect(_on_back)
	actions.add_child(back_btn)

	_status_lbl = CF.label("OFFLINE — host or join to begin", C_DIM)
	root.add_child(_status_lbl)


# Band 4 — the roster list on the left, the local player's own faction picker
# and its brief on the right. Only the two panels' contents change at runtime:
# the roster box is rebuilt by `_rebuild_roster`, the brief re-texted on a pick.
# Every player picks their own faction, before or after connecting, until the
# match starts; the pick is synced on the roster like the ready flag.
func _build_roster_and_faction(root: VBoxContainer) -> void:
	var mid := CF.hbox(16)
	root.add_child(mid)

	var roster_col := CF.vbox(14)
	mid.add_child(roster_col)
	var roster_hdr := CF.label("CONNECTED PLAYERS", C_ACCENT)
	roster_hdr.custom_minimum_size = Vector2(0, 32)
	roster_col.add_child(roster_hdr)
	_roster_box = CF.vbox(6)
	roster_col.add_child(CF.panel(_roster_box, Vector2(560, 240)))

	var faction_col := CF.vbox(14)
	mid.add_child(faction_col)
	var faction_row := CF.hbox(12)
	faction_col.add_child(faction_row)
	faction_row.add_child(CF.label("YOUR FACTION", C_ACCENT))
	var names: Array = []
	for id: int in Factions.COUNT:
		names.append(FactionBrief.title(id))
	_faction_pick = CF.option_button(names, Factions.DEFAULT, Vector2(220, 32))
	_faction_pick.item_selected.connect(_on_faction_changed)
	faction_row.add_child(_faction_pick)

	_faction_info = CF.body_label(Vector2(500, 0))
	faction_col.add_child(CF.panel(_faction_info, Vector2(520, 240)))


# Band 5 — the two buttons that end the lobby: READY (any peer, toggles) and
# START MATCH (host only, refused until every peer is ready).
func _build_ready_row(root: VBoxContainer) -> void:
	var ready_row := CF.hbox(12)
	root.add_child(ready_row)

	_ready_btn = CF.button("READY", BTN_SIZE)
	_ready_btn.pressed.connect(_on_ready)
	ready_row.add_child(_ready_btn)

	_start_btn = CF.button("START MATCH  (HOST)", BTN_SIZE)
	_start_btn.pressed.connect(_on_start)
	ready_row.add_child(_start_btn)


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
		_roster_box.add_child(CF.label("  (no players)", C_DIM))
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
		_roster_box.add_child(CF.label("  %s  %s  %s  %s  %s%s" % [
			ready_tag, team_tag, NetManager.entry_faction_tag(p), nm,
			("(HOST)" if pid == 1 else "PEER %d" % pid), self_tag],
			C_ACCENT if is_self else C_TEXT))

	if NetManager.is_campaign() and NetManager.bots_per_team > 0:
		_roster_box.add_child(CF.label(
			"  [ BOT ]  up to %d bot commander(s) per side" % NetManager.bots_per_team,
			C_DIM))
		_roster_box.add_child(CF.label(
			"           faction: their side's first player's, else the AI side faction (%s)" %
			FactionBrief.choice_tag(NetManager.ai_side_faction), C_DIM))

	if NetManager.is_coop():
		_roster_box.add_child(CF.label("  [ AI ]   HOSTILE  %s FLEET  ·  faction %s" % [
			DIFFICULTIES[clampi(NetManager.coop_difficulty, 0, 2)],
			FactionBrief.choice_tag(NetManager.ai_side_faction)], C_DANGER))


func _kind_tag() -> String:
	return "CAMPAIGN" if NetManager.is_campaign() else "SKIRMISH"
