extends Node

# NOTE: registered as the `NetManager` autoload (project.godot), which is what
# all consuming code references — `NetManager.match_started`, `NetManager.is_active()`,
# etc. A `class_name NetManager` is intentionally OMITTED: Godot 4 forbids a
# class_name that collides with an autoload-singleton name ("hides an autoload
# singleton" parse error), and the autoload already exposes `NetManager` globally.
# This matches the project's own autoload convention (GameManager / WarStateManager
# carry no class_name either). The public surface below is otherwise verbatim per
# the work-package contract.

# ── Netcode transport + lobby (multiplayer Phase 1 — Agent #1) ───────────────
#
# ENet host/join, peer lifecycle, lobby roster sync, team assignment by match
# mode, match-seed generation, and the host's start handshake. This is the
# TRANSPORT layer only — the deterministic lockstep tick engine (Agent #2's
# LockstepEngine.gd) is built against the public surface here:
#
#   match_started(seed, players) / match_ended() / peer_dropped(peer_id)
#   is_active() / is_host() / peer_ids() / team_of() / match_seed / local_peer_id
#
# Registered as the `NetManager` autoload (see project.godot). In single-player
# the singleton is dormant: local_peer_id == 0, is_active() == false, and nothing
# touches the multiplayer peer.
#
# Godot 4 high-level multiplayer: ENetMultiplayerPeer + multiplayer.peer_connected
# / peer_disconnected + @rpc methods for lobby roster sync and the start signal.
# LAN / direct-IP for v1 (specs/multiplayer-plan.md §8) — no relay / NAT punch.

# ── Signals (the surface LockstepEngine + UI consume) ───────────────────────
# players is an Array of Dictionaries: {peer_id:int, team:int, name:String}.
signal match_started(seed: int, players: Array)
signal match_ended()
signal peer_dropped(peer_id: int)
signal lobby_changed()

# ── Constants ────────────────────────────────────────────────────────────────
const DEFAULT_PORT := 7755
const MAX_CLIENTS := 8

# Team count + per-team capacity per mode. coop = all humans on team 0; the AI
# enemy occupies the top team slot (TEAM_AI). 1v1/2v2/4v4 are two opposed teams.
const MODE_TEAMS := {
	"1v1":  {"teams": 2, "per_team": 1},
	"2v2":  {"teams": 2, "per_team": 2},
	"4v4":  {"teams": 2, "per_team": 4},
	"coop": {"teams": 1, "per_team": MAX_CLIENTS},  # humans share team 0
}
const TEAM_AI := 1  # in coop, the AI enemy sits on this team slot
# Sector count for a skirmish match. All peers build the SAME map from match_seed;
# v1 multiplayer is a single tactical battle, so a small map is plenty.
const MATCH_MAP_SIZE := 18

# Reserved high id range for VIRTUAL bot peer_ids (multi-commander campaign — M1).
# Bots get `BOT_PEER_BASE + deterministic_index` so every client computes the
# IDENTICAL bot id set from the shared seat array — no entropy, no per-client
# divergence. Real ENet peer_ids are small positive ints (1 = host), so the gap
# guarantees bot ids never collide with humans.
const BOT_PEER_BASE := 1_000_000

# ── State ─────────────────────────────────────────────────────────────────────
var local_peer_id: int = 0      # multiplayer.get_unique_id() once connected; 0 single-player
var match_seed: int = 0
var match_mode: String = ""     # "1v1" | "2v2" | "4v4" | "coop"
var players: Array = []         # authoritative on host: {peer_id, team, name} dicts
# Host-chosen bot fill per team (multi-commander — M1). After teams are finalized,
# _finalize_seats appends bot seats to bring each team up to its per_team capacity
# (and at least bots_per_team where humans fall short). Set via set_bots_per_team.
var bots_per_team: int = 0
# Finalized seat array broadcast at match start — Array of:
#   { peer_id, side, team, is_bot, name }
# Produced by _finalize_seats; consumed by start_multi_commander_campaign. Humans
# come first (join order), bots appended with virtual ids. Authoritative on host;
# clients receive it verbatim in _begin_match.
var seats: Array = []

var _active: bool = false
var _is_host: bool = false
var _local_name: String = ""
var _ready_set: Dictionary = {} # peer_id -> bool (host-side ready ledger)


func _ready() -> void:
	# Wire ENet peer lifecycle once. These fire on host and clients alike.
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_server)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_disconnected)


# ── Public query surface (consumed by LockstepEngine / UI) ───────────────────
func is_active() -> bool:
	return _active


func is_host() -> bool:
	return _is_host


# All participating peer_ids, including self. Empty in single-player.
func peer_ids() -> Array:
	var ids: Array = []
	for p in players:
		ids.append(int(p["peer_id"]))
	return ids


# Team slot for a peer_id; -1 if unknown.
func team_of(peer_id: int) -> int:
	for p in players:
		if int(p["peer_id"]) == peer_id:
			return int(p["team"])
	return -1


func player_count() -> int:
	return players.size()


func all_ready() -> bool:
	if players.is_empty():
		return false
	for p in players:
		if not bool(_ready_set.get(int(p["peer_id"]), false)):
			return false
	return true


func is_peer_ready(peer_id: int) -> bool:
	return bool(_ready_set.get(peer_id, false))


# ── Hosting / joining ────────────────────────────────────────────────────────
func host_game(port: int, mode: String, player_name: String) -> void:
	if _active:
		leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, MAX_CLIENTS)
	if err != OK:
		push_error("[NetManager] create_server failed (port %d): %d" % [port, err])
		return
	multiplayer.multiplayer_peer = peer
	_is_host = true
	_active = true
	match_mode = mode if MODE_TEAMS.has(mode) else "1v1"
	_local_name = _safe_name(player_name)
	local_peer_id = multiplayer.get_unique_id()  # 1 for the server

	# Seed the host roster with itself. Teams are finalized at start_match.
	players = [{"peer_id": local_peer_id, "team": 0, "name": _local_name}]
	_ready_set = {local_peer_id: false}
	lobby_changed.emit()


func join_game(address: String, port: int, player_name: String) -> void:
	if _active:
		leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(address, port)
	if err != OK:
		push_error("[NetManager] create_client failed (%s:%d): %d" % [address, port, err])
		return
	multiplayer.multiplayer_peer = peer
	_is_host = false
	_active = true
	_local_name = _safe_name(player_name)
	# local_peer_id + roster arrive once connected_to_server fires and the host
	# pushes the roster. Until then the client shows "connecting".
	lobby_changed.emit()


func leave() -> void:
	var was_active := _active
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	_active = false
	_is_host = false
	local_peer_id = 0
	players = []
	_ready_set = {}
	match_mode = ""
	match_seed = 0
	seats = []
	bots_per_team = 0
	if was_active:
		match_ended.emit()
	lobby_changed.emit()


# ── Lobby roster sync (RPCs) ─────────────────────────────────────────────────
# Host is authoritative on `players`. On any roster change the host broadcasts
# the full roster + ready ledger; clients overwrite their local copy.

func _on_peer_connected(id: int) -> void:
	if not _is_host:
		return
	# A client joined — register it (team assigned provisionally; finalized at
	# start_match) and push the updated roster to everyone.
	if team_of(id) == -1:
		players.append({"peer_id": id, "team": 0, "name": "PLAYER %d" % id})
		_ready_set[id] = false
	_broadcast_roster()
	lobby_changed.emit()


func _on_peer_disconnected(id: int) -> void:
	if _is_host:
		_remove_player(id)
		_broadcast_roster()
	peer_dropped.emit(id)
	lobby_changed.emit()
	# If the match was running and a peer dropped, the match can no longer be
	# kept in lockstep — surface the drop and end the networked match. (v1: no
	# reconnect-into-running-match — see spec §8.)
	if _active and not _is_host:
		pass  # client handles server loss via _on_server_disconnected


func _on_connected_to_server() -> void:
	local_peer_id = multiplayer.get_unique_id()
	# Tell the host our chosen name; the host folds it into the roster.
	_register_name.rpc_id(1, _local_name)
	lobby_changed.emit()


func _on_connection_failed() -> void:
	push_warning("[NetManager] connection failed")
	leave()


func _on_server_disconnected() -> void:
	# Host went away. End the match / lobby on the client side.
	leave()


# Client → host: announce display name. Host updates the roster entry it minted
# in _on_peer_connected (which used a placeholder name) and rebroadcasts.
@rpc("any_peer", "reliable")
func _register_name(name: String) -> void:
	if not _is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	for p in players:
		if int(p["peer_id"]) == sender:
			p["name"] = _safe_name(name)
			break
	_broadcast_roster()
	lobby_changed.emit()


# Host → all clients: full authoritative roster + ready ledger.
@rpc("authority", "call_remote", "reliable")
func _sync_roster(roster: Array, ready_ledger: Dictionary, mode: String) -> void:
	players = roster
	_ready_set = ready_ledger
	match_mode = mode
	lobby_changed.emit()


func _broadcast_roster() -> void:
	# call_remote: clients receive it; host already holds the authoritative copy.
	_sync_roster.rpc(players, _ready_set, match_mode)


func _remove_player(id: int) -> void:
	var keep: Array = []
	for p in players:
		if int(p["peer_id"]) != id:
			keep.append(p)
	players = keep
	_ready_set.erase(id)


# ── Ready handshake ──────────────────────────────────────────────────────────
# Any peer toggles its own ready flag; the host is authoritative and rebroadcasts.

func set_ready(value: bool) -> void:
	if not _active:
		return
	if _is_host:
		_ready_set[local_peer_id] = value
		_broadcast_roster()
		lobby_changed.emit()
	else:
		_set_ready_rpc.rpc_id(1, value)


@rpc("any_peer", "call_remote", "reliable")
func _set_ready_rpc(value: bool) -> void:
	if not _is_host:
		return
	var sender := multiplayer.get_remote_sender_id()
	_ready_set[sender] = value
	_broadcast_roster()
	lobby_changed.emit()


# ── Match start (host-only) ──────────────────────────────────────────────────
# Host picks the seed (the ONE sanctioned entropy source), finalizes team
# assignment per mode, RPCs all peers to begin, emits match_started locally, and
# transitions into the tactical match via Main.
func start_match() -> void:
	if not _is_host or not _active:
		return
	# Match seed — derived from a non-deterministic source AT LOBBY TIME. This is
	# the single place entropy is allowed (spec §3); every peer shares this seed
	# so all clients generate identically thereafter.
	match_seed = _generate_seed()
	_finalize_teams()
	_finalize_seats()
	# Broadcast begin to clients, then begin locally. The finalized seat array is
	# the authoritative match input — clients consume it verbatim.
	_begin_match.rpc(match_seed, players, seats)
	_begin_local(match_seed, players, seats)


# Host-chosen bot fill per team. Clamped to a sane range; clients don't call this
# (the host owns the seat array and broadcasts it). Lobby steppers drive it.
func set_bots_per_team(n: int) -> void:
	bots_per_team = clampi(n, 0, MAX_CLIENTS)
	lobby_changed.emit()


# Host → clients: the finalized seed + roster + seat array; begin the match.
@rpc("authority", "call_remote", "reliable")
func _begin_match(seed: int, roster: Array, seat_arr: Array) -> void:
	match_seed = seed
	players = roster
	seats = seat_arr
	_begin_local(seed, roster, seat_arr)


# Shared begin path (host + clients): boot the multi-commander campaign from the
# shared seat array, emit match_started, and hand off to the tactical view via Main.
func _begin_local(seed: int, roster: Array, seat_arr: Array) -> void:
	match_seed = seed
	players = roster
	seats = seat_arr

	# All peers build the IDENTICAL sector map + commander registry from the shared
	# match seed and seat array (SectorMapGenerator + the SimRandom placement picks
	# are deterministic) — the world MUST be byte-identical across clients for
	# lockstep. start_multi_commander_campaign resets the local human's flat fields,
	# populates a PlayerState per seat (humans + bots, both sides), and places each
	# commander on a side-appropriate starting sector. Sets local_peer_id first so
	# the boot can mirror the local human's commander into the flat fields.
	GameManager.local_peer_id = local_peer_id
	GameManager.start_multi_commander_campaign(MATCH_MAP_SIZE, seed, seat_arr)

	match_started.emit(seed, roster)

	# Hand off to the SAME TacticalView scene used in single-player (spec §5 — do
	# not fork it). Main owns the scene swap; LockstepEngine (Agent #2) drives the
	# tick once the scene is live.
	var main := get_node_or_null("/root/Main")
	if main != null:
		main.go_to(GameManager.State.TACTICAL)


# Finalize team slots: walk the roster in join order and assign teams per mode.
# 1v1/2v2/4v4 alternate fill across the two teams; coop puts all humans on team 0.
func _finalize_teams() -> void:
	var cfg: Dictionary = MODE_TEAMS.get(match_mode, MODE_TEAMS["1v1"])
	var team_count := int(cfg["teams"])
	var per_team := int(cfg["per_team"])

	if match_mode == "coop":
		for p in players:
			p["team"] = 0  # all humans share team 0; AI enemy is TEAM_AI
		return

	# Two-team modes: fill team 0 to capacity, then team 1, by join order. This
	# keeps a deterministic, readable assignment (host first on team 0).
	var counts := {}
	for t in team_count:
		counts[t] = 0
	for p in players:
		var assigned := -1
		for t in team_count:
			if int(counts[t]) < per_team:
				assigned = t
				counts[t] = int(counts[t]) + 1
				break
		if assigned == -1:
			# Over capacity for the mode — fall back to the least-full team.
			assigned = 0
			var best := int(counts[0])
			for t in team_count:
				if int(counts[t]) < best:
					best = int(counts[t])
					assigned = t
			counts[assigned] = int(counts[assigned]) + 1
		p["team"] = assigned


# Build the finalized seat array (multi-commander — M1). Runs AFTER _finalize_teams
# so each human carries its team. Two sides only: side == team (friendly side 0 /
# enemy side 1; coop humans on team 0, the enemy side 1 is all bots). Humans come
# first (join order), then bot seats are appended with deterministic virtual ids
# (BOT_PEER_BASE + running index) to fill each team up to its per_team capacity
# (bounded by the host-chosen bots_per_team). Every client receives this verbatim,
# so the bot id set is identical across all peers.
func _finalize_seats() -> void:
	seats = []
	var cfg: Dictionary = MODE_TEAMS.get(match_mode, MODE_TEAMS["1v1"])
	var per_team: int = int(cfg["per_team"])

	# Humans first, in roster (join) order — preserves the readable host-first slot.
	var human_on_team := {0: 0, 1: 0}
	for p in players:
		var team: int = int(p["team"])
		seats.append({
			"peer_id": int(p["peer_id"]),
			"side": team,
			"team": team,
			"is_bot": false,
			"name": String(p["name"]),
		})
		human_on_team[team] = int(human_on_team.get(team, 0)) + 1

	# Bot fill. Deterministic virtual ids count up from BOT_PEER_BASE across both
	# teams so the set is stable for every client. In coop the enemy side (team 1)
	# has no humans, so it fills entirely from bots_per_team.
	var bot_idx := 0
	for team in [0, 1]:
		if match_mode == "coop" and team == 0:
			continue  # coop friendly side is humans-only; no bot fill
		var want: int = bots_per_team
		if match_mode != "coop":
			# Two-team modes: don't exceed the mode's per_team capacity.
			want = mini(bots_per_team, per_team - int(human_on_team.get(team, 0)))
		want = maxi(0, want)
		for _i in want:
			seats.append({
				"peer_id": BOT_PEER_BASE + bot_idx,
				"side": team,
				"team": team,
				"is_bot": true,
				"name": "BOT %d" % (bot_idx + 1),
			})
			bot_idx += 1


# ── Helpers ───────────────────────────────────────────────────────────────────
func _generate_seed() -> int:
	# Non-deterministic at lobby time (the one allowed entropy source). Mix the
	# unix time, ticks, and a fresh randomize() draw so back-to-back matches differ.
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var t := Time.get_unix_time_from_system()
	var mixed := int(t) ^ int(Time.get_ticks_usec()) ^ int(rng.randi())
	# Keep it positive and well-mixed.
	return abs(hash(mixed))


func _safe_name(name: String) -> String:
	var n := name.strip_edges()
	if n.is_empty():
		n = "PLAYER"
	return n.substr(0, 16)
