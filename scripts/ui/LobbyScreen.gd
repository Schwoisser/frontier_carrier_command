extends Control

# ── Multiplayer lobby screen (Phase 1 — Agent #1) ────────────────────────────
#
# Pre-match networked lobby: HOST / JOIN, mode selector (1v1 / 2v2 / 4v4 / coop),
# player-name + address + port fields, a live roster list (connected players +
# team), and READY / START. Wires its controls to the NetManager autoload; on
# match start NetManager hands off to the tactical view via Main.
#
# This is UI chrome, not the tactical draw layer — plain Control nodes are fine
# (per the work-package note). The radar palette is loosely mirrored. The node
# tree is built in code so the .tscn stays a thin root-Control stub; everything
# the player touches is created and laid out here in _ready.

const C_BG     := Color(0.04, 0.06, 0.10)
const C_PANEL  := Color(0.039, 0.086, 0.125)
const C_BDR    := Color(0.24, 0.40, 0.32)
const C_TEXT   := Color(0.65, 0.88, 0.75)
const C_DIM    := Color(0.35, 0.52, 0.43)
const C_ACCENT := Color(0.22, 0.92, 0.48)
const C_DANGER := Color(0.92, 0.22, 0.22)

const MODES := ["1v1", "2v2", "4v4", "coop"]
# Co-op AI difficulty, host-only. Index matches NetManager.coop_difficulty and
# TacticalView.COOP_DIFFICULTY_TIER / _SIZE (Agent #7/#8).
const DIFFICULTIES := ["RECRUIT", "VETERAN", "ELITE"]

var _name_edit: LineEdit
var _addr_edit: LineEdit
var _port_edit: LineEdit
var _mode_pick: OptionButton
var _diff_pick: OptionButton
var _diff_label: Label
var _host_btn: Button
var _join_btn: Button
var _leave_btn: Button
var _ready_btn: Button
var _start_btn: Button
var _status_lbl: Label
var _roster_box: VBoxContainer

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

	root.add_child(_make_title("// MULTIPLAYER LOBBY  ·  TACTICAL SKIRMISH"))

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

	# ── Roster panel ──
	var roster_hdr := _make_label("CONNECTED PLAYERS")
	roster_hdr.add_theme_color_override("font_color", C_ACCENT)
	root.add_child(roster_hdr)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(560, 240)
	root.add_child(panel)
	_roster_box = VBoxContainer.new()
	_roster_box.add_theme_constant_override("separation", 6)
	panel.add_child(_roster_box)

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
	# match_started transitions the scene from inside NetManager; nothing to do
	# here beyond letting Main swap to TacticalView.


func _on_host() -> void:
	var port := _read_port()
	NetManager.coop_difficulty = _diff_pick.selected
	NetManager.host_game(port, MODES[_mode_pick.selected], _name_edit.text)
	SoundManager.ui_click()
	_refresh()


func _on_join() -> void:
	var port := _read_port()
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
	get_node("/root/Main").go_to(GameManager.State.MENU)


# Host-only. The chosen difficulty is carried to every client in the start
# handshake (NetManager._begin_match), so all peers scale the AI identically.
func _on_difficulty_changed(idx: int) -> void:
	if NetManager.is_host() or not NetManager.is_active():
		NetManager.coop_difficulty = idx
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
	# Difficulty is a host-side, co-op-only dial; it stays settable until the
	# match starts so the host can retune after players join.
	var is_coop_mode: bool = (NetManager.match_mode if active \
		else MODES[_mode_pick.selected]) == "coop"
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

	if active:
		if host:
			var mode_tag: String = NetManager.match_mode
			if NetManager.is_coop():
				mode_tag += " / " + DIFFICULTIES[clampi(NetManager.coop_difficulty, 0, 2)]
			_status_lbl.text = "HOSTING  ·  %s  ·  %d/%d PLAYERS  ·  %s" % [
				mode_tag, NetManager.player_count(),
				NetManager.MAX_CLIENTS,
				("ALL READY" if NetManager.all_ready() else "WAITING FOR READY")]
		elif NetManager.local_peer_id != 0:
			_status_lbl.text = "CONNECTED  ·  %s  ·  PEER %d" % [
				NetManager.match_mode, NetManager.local_peer_id]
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
		var self_tag := "  ◂ YOU" if is_self else ""
		var team_tag: String = "TEAM %d" % team
		if NetManager.is_coop():
			team_tag = "ALLIED"
		var row := _make_label("  %s  %s  %s  %s%s" % [
			ready_tag, team_tag, nm,
			("(HOST)" if pid == 1 else "PEER %d" % pid), self_tag])
		row.add_theme_color_override("font_color", C_ACCENT if is_self else C_TEXT)
		_roster_box.add_child(row)

	if NetManager.is_coop():
		var ai_row := _make_label("  [ AI ]   HOSTILE  %s FLEET" % DIFFICULTIES[
			clampi(NetManager.coop_difficulty, 0, 2)])
		ai_row.add_theme_color_override("font_color", C_DANGER)
		_roster_box.add_child(ai_row)
