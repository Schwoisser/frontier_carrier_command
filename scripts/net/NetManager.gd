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
# ENet host/join, peer lifecycle, lobby roster sync, the lobby's host-only
# settings, and the host's start handshake. This is the TRANSPORT + LOBBY layer
# only — the deterministic lockstep tick engine (Agent #2's LockstepEngine.gd)
# is built against the public surface here:
#
#   match_started(seed, players) / match_ended() / peer_dropped(peer_id)
#   is_active() / is_host() / peer_ids() / team_of() / match_seed / local_peer_id
#
# TWO THINGS THIS FILE DELIBERATELY DOES NOT DO (RefactorPlan 5.4):
#   * It does not BUILD THE MATCH. Team assignment, the seat list, the per-side
#     faction rule, the match seed and the construction of the starting world
#     live in MatchBoot.gd; the statics below are thin delegations kept for the
#     callers (and tests) that already reach for them through this autoload.
#   * It does not NAVIGATE. `match_started` is emitted here and the caller that
#     started the match — LobbyScreen, the one screen live on host AND client
#     when the handshake lands — swaps the scene via MainNav. The transport does
#     not know about Main's state machine.
#
# Registered as the `NetManager` autoload (see project.godot). In single-player
# the singleton is dormant: local_peer_id == 0, is_active() == false, and nothing
# touches the multiplayer peer.
#
# Godot 4 high-level multiplayer: ENetMultiplayerPeer + multiplayer.peer_connected
# / peer_disconnected + @rpc methods for lobby roster sync and the start signal.
# LAN / direct-IP for v1 (specs/multiplayer-plan.md §8) — no relay / NAT punch.

# ── Signals (the surface LockstepEngine + UI consume) ───────────────────────
# players is an Array of Dictionaries: {peer_id:int, team:int, name:String,
# faction:int}. `faction` is a Factions.Id; read it with entry_faction(), which
# treats a missing key as the Federation.
signal match_started(seed: int, players: Array)
signal match_ended()
signal peer_dropped(peer_id: int)
signal lobby_changed()

# ── Constants ────────────────────────────────────────────────────────────────
const Factions = preload("res://scripts/data/Factions.gd")
const MatchBoot = preload("res://scripts/net/MatchBoot.gd")

const DEFAULT_PORT := 7755

# The match shape lives in MatchBoot; re-exported here because the lobby, the
# setup screen, the perf bench and several suites read them off this autoload.
# One definition, two names — never edit a value here.
const MAX_CLIENTS = MatchBoot.MAX_CLIENTS
const MODE_TEAMS = MatchBoot.MODE_TEAMS
const TEAM_AI = MatchBoot.TEAM_AI
const MATCH_MAP_SIZE = MatchBoot.MATCH_MAP_SIZE
const KIND_CAMPAIGN = MatchBoot.KIND_CAMPAIGN
const KIND_SKIRMISH = MatchBoot.KIND_SKIRMISH
const MATCH_KINDS = MatchBoot.MATCH_KINDS
const BOT_PEER_BASE = MatchBoot.BOT_PEER_BASE
const BOT_PEER_SPAN = MatchBoot.BOT_PEER_SPAN

# ── State ─────────────────────────────────────────────────────────────────────
var local_peer_id: int = 0      # multiplayer.get_unique_id() once connected; 0 single-player
var match_seed: int = 0
var match_mode: String = ""     # "1v1" | "2v2" | "4v4" | "coop"
# Co-op AI difficulty, 0 = Recruit / 1 = Veteran / 2 = Elite. Chosen by the host
# in the lobby and carried in the start handshake so every client scales the AI
# team identically (Agent #7). Meaningless outside match_mode == "coop".
var coop_difficulty: int = 1
# CAMPAIGN or SKIRMISH; chosen by the host in the lobby, synced with the roster
# and carried in the start handshake. Empty outside a lobby / match.
var match_kind: String = ""
# Campaign bot fill per side, chosen by the host. MatchBoot.build_seats tops
# each side up to this many bots (two-team modes cap it at the mode's per_team
# capacity).
var bots_per_team: int = 0
# Faction of a side with NO human player: the bot commanders and NPC fleets of a
# campaign side every human is playing against, the co-op AI team. Chosen by
# the host in the lobby; Factions.RANDOM (the default) leaves it to the match
# seed. Synced with the roster and carried in the start handshake, so every
# client resolves the same faction. No effect on a side that has a human.
var ai_side_faction: int = Factions.RANDOM
# The campaign's commander seats: humans first in roster order, then bot fill.
# Built on the host by MatchBoot.build_seats and carried VERBATIM in the start
# handshake, so every client boots start_multi_commander_campaign from identical
# input. Shape: {peer_id, side, team, is_bot, name, faction}.
var seats: Array = []
var players: Array = []         # authoritative on host: {peer_id, team, name, faction} dicts

var _active: bool = false
var _is_host: bool = false
var _local_name: String = ""
# The local player's faction pick (Factions.Id). Kept here so a pick made before
# hosting / joining is carried into the roster entry once there is one.
var _local_faction: int = Factions.DEFAULT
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


# Faction (Factions.Id) of a roster entry. An entry without the key — or with an
# id no faction has — reads as the Federation. Delegates to MatchBoot, which
# owns the roster/faction rules; kept here because the roster is this autoload's
# public surface and the HUD, lobby and suites read it through that name.
static func entry_faction(entry: Dictionary) -> int:
	return MatchBoot.entry_faction(entry)


# Three-letter faction tag of a roster entry, for rosters and HUD rows.
static func entry_faction_tag(entry: Dictionary) -> String:
	return MatchBoot.entry_faction_tag(entry)


# Faction of a peer in the roster; the Federation if the peer is unknown.
func faction_of(peer_id: int) -> int:
	for p: Dictionary in players:
		if int(p["peer_id"]) == peer_id:
			return entry_faction(p)
	return Factions.DEFAULT


# Round-trip time to a peer in milliseconds, or -1 when unknown.
#
# ENet tracks RTT per CONNECTION, and a star topology only has the connections
# it actually made: the host holds one per client, a client holds exactly one —
# to the server. `multiplayer.get_peers()` is NOT the right gate here: it lists
# every peer the MultiplayerAPI knows about, so on a client it includes the
# other clients, which ENet has never connected to. Asking for one of those
# makes get_peer() log `Condition "!peers.has(p_id)" is true` — once per call,
# which from a per-frame HUD read is thousands of engine errors a minute (found
# by the 4-client run of tests/tools/MpMatchTest.gd).
#
# So: the host may query any peer the API reports; a client may query only the
# server. Everything else returns -1 and the HUD simply omits the number.
# Purely informational — lockstep correctness never depends on it.
const SERVER_PEER_ID := 1

# `connected` lets a caller drawing several rows pass multiplayer.get_peers()
# once instead of rebuilding that array per row; omit it for a one-off query.
func peer_rtt_ms(peer_id: int, connected: Array = []) -> int:
	if not _active or peer_id == local_peer_id:
		return -1
	if _is_host:
		var peers: Array = connected if not connected.is_empty() \
			else multiplayer.get_peers()
		if not peers.has(peer_id):
			return -1
	elif peer_id != SERVER_PEER_ID:
		return -1
	var peer := multiplayer.multiplayer_peer as ENetMultiplayerPeer
	if peer == null:
		return -1
	var pp := peer.get_peer(peer_id)
	if pp == null:
		return -1
	return int(pp.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME))


# True when the match pits the human roster against an AI-commanded team in a
# SKIRMISH. A coop-mode campaign has no co-op AI team: its enemy side is bot
# commanders, so the skirmish-only coop paths (AI fleet, tuning, elimination)
# stay off.
func is_coop() -> bool:
	return _active and match_mode == "coop" and not is_campaign()


# True in a networked CAMPAIGN match (or its lobby). Gates every campaign surface
# that skirmish keeps off: travel, strategic clock, bots, overlays, friendly base.
func is_campaign() -> bool:
	return _active and match_kind == KIND_CAMPAIGN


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
func host_game(port: int, mode: String, player_name: String,
		kind: String = KIND_CAMPAIGN) -> void:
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
	match_kind = kind if MATCH_KINDS.has(kind) else KIND_CAMPAIGN
	_local_name = _safe_name(player_name)
	local_peer_id = multiplayer.get_unique_id()  # 1 for the server

	# Seed the host roster with itself. Teams are finalized at start_match.
	players = [{"peer_id": local_peer_id, "team": 0, "name": _local_name,
		"faction": _local_faction}]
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
	match_kind = ""
	match_seed = 0
	seats = []
	bots_per_team = 0
	ai_side_faction = Factions.RANDOM
	if was_active:
		match_ended.emit()
	lobby_changed.emit()


# ── Lobby roster sync (RPCs) ─────────────────────────────────────────────────
# Host is authoritative on `players`. On any roster change the host broadcasts
# the full roster + ready ledger; clients overwrite their local copy.

func _on_peer_connected(id: int) -> void:
	if not _is_host:
		return
	# The bot-commander id window is RESERVED (MatchBoot.is_reserved_peer_id),
	# and an ENet client draws its OWN id rather than being handed one by the
	# server — so a joiner can in principle land inside it and collide with a
	# bot seat, which would give two commanders one registry key. Refuse the
	# connection; the peer reconnects with a fresh draw. ~16 ids out of 2^31,
	# so this branch is not expected to ever run in practice.
	if MatchBoot.is_reserved_peer_id(id):
		push_warning("[NetManager] peer %d falls in the reserved bot-id window — refusing" % id)
		var enet := multiplayer.multiplayer_peer as ENetMultiplayerPeer
		if enet != null:
			enet.disconnect_peer(id)
		return
	# A client joined — register it (team assigned provisionally; finalized at
	# start_match) and push the updated roster to everyone.
	if team_of(id) == -1:
		players.append({"peer_id": id, "team": 0, "name": "PLAYER %d" % id,
			"faction": Factions.DEFAULT})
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
	# ...and the faction picked before joining, if it is not the default the host
	# minted the entry with.
	if _local_faction != Factions.DEFAULT:
		_set_faction_rpc.rpc_id(1, _local_faction)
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
func _sync_roster(roster: Array, ready_ledger: Dictionary, mode: String,
		kind: String, bots: int, ai_faction: int) -> void:
	players = roster
	_ready_set = ready_ledger
	match_mode = mode
	match_kind = kind
	bots_per_team = bots
	ai_side_faction = MatchBoot.clean_ai_choice(ai_faction)
	lobby_changed.emit()


func _broadcast_roster() -> void:
	# call_remote: clients receive it; host already holds the authoritative copy.
	_sync_roster.rpc(players, _ready_set, match_mode, match_kind, bots_per_team,
		ai_side_faction)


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


# ── Faction pick ─────────────────────────────────────────────────────────────
# Same shape as the ready flag: any peer sets its OWN faction, the host writes it
# into that peer's roster entry and rebroadcasts. Callable before hosting /
# joining, where it only records the pick for the roster entry to come. The
# roster carries it in both match kinds; a campaign copies it into the seats.

func set_faction(id: int) -> void:
	if not Factions.is_valid(id):
		return
	_local_faction = id
	if not _active:
		return
	if _is_host:
		if _apply_faction(local_peer_id, id):
			_broadcast_roster()
			lobby_changed.emit()
	elif local_peer_id != 0:
		_set_faction_rpc.rpc_id(1, id)


@rpc("any_peer", "call_remote", "reliable")
func _set_faction_rpc(id: int) -> void:
	if not _is_host:
		return
	if _apply_faction(multiplayer.get_remote_sender_id(), id):
		_broadcast_roster()
		lobby_changed.emit()


# Host-side write of one peer's faction into its roster entry. Returns true when
# the roster changed. An id no faction has, or a peer not in the roster, is
# ignored, and so is any pick after the match seed is drawn: the roster is sim
# input from then on, and a late pick would change it on the host alone. The
# ready ledger is left alone: nothing else in the lobby un-readies a player
# (there is no team change to mirror).
func _apply_faction(peer_id: int, id: int) -> bool:
	if not Factions.is_valid(id) or match_seed != 0:
		return false
	for p: Dictionary in players:
		if int(p["peer_id"]) == peer_id:
			if entry_faction(p) == id:
				return false
			p["faction"] = id
			return true
	return false


# ── Match start (host-only) ──────────────────────────────────────────────────
# Host draws the seed (the ONE sanctioned entropy source), finalizes team
# assignment and the seat list per mode, RPCs all peers to begin, and emits
# match_started locally. The SCENE SWAP is the caller's (LobbyScreen listens for
# match_started) — see the header.
func start_match() -> void:
	if not _is_host or not _active:
		return
	# Match seed — drawn from a non-deterministic source AT LOBBY TIME. This is
	# the single place entropy is allowed (spec §3); every peer shares this seed
	# so all clients generate identically thereafter.
	match_seed = MatchBoot.generate_seed()
	MatchBoot.assign_teams(players, match_mode)
	seats = []
	if match_kind == KIND_CAMPAIGN:
		# Humans in roster order, then the bot fill per side. Built ONCE, here,
		# and shipped verbatim in the handshake below: no client re-derives it.
		seats = MatchBoot.build_seats(players, match_mode, bots_per_team,
			match_seed, ai_side_faction)
	# Broadcast begin to clients, then begin locally.
	_begin_match.rpc(match_seed, players, coop_difficulty, match_kind, seats,
		ai_side_faction)
	_begin_local(match_seed, players)


# Host-only lobby setting: campaign bot fill per side. Rebroadcast so every
# lobby shows it; the seats themselves are only built at start_match.
func set_bots_per_team(n: int) -> void:
	if not _is_host:
		return
	bots_per_team = clampi(n, 0, MAX_CLIENTS)
	_broadcast_roster()
	lobby_changed.emit()


# Host-only lobby setting: CAMPAIGN or SKIRMISH.
func set_match_kind(kind: String) -> void:
	if not _is_host or not MATCH_KINDS.has(kind):
		return
	match_kind = kind
	_broadcast_roster()
	lobby_changed.emit()


# Host-only lobby setting: the faction of a side with no human (a faction id,
# or Factions.RANDOM for the seeded pick). Rebroadcast so every lobby shows it.
# There is no client → host request for it: a joiner's call stops here.
func set_ai_side_faction(choice: int) -> void:
	if _apply_ai_side_faction(choice):
		_broadcast_roster()
		lobby_changed.emit()


# The write behind set_ai_side_faction. Returns true when the setting changed.
# Refused off the host, for a value that is neither a faction nor RANDOM, and
# once the match seed is drawn: from then on it is sim input, and the clients
# already hold the value the match started with.
func _apply_ai_side_faction(choice: int) -> bool:
	if not _is_host or match_seed != 0:
		return false
	if choice != Factions.RANDOM and not Factions.is_valid(choice):
		return false
	if choice == ai_side_faction:
		return false
	ai_side_faction = choice
	return true


# Host → clients: the finalized seed + roster (+ campaign seats); begin the match.
@rpc("authority", "call_remote", "reliable")
func _begin_match(seed: int, roster: Array, difficulty: int, kind: String,
		seat_arr: Array, ai_faction: int) -> void:
	match_seed = seed
	players = roster
	coop_difficulty = difficulty
	match_kind = kind
	seats = seat_arr
	ai_side_faction = MatchBoot.clean_ai_choice(ai_faction)
	_begin_local(seed, roster)


# Shared begin path (host + clients): record the handshake values, build the
# match's world + commander registry, then announce the match.
#
# NO SCENE SWAP HAPPENS HERE. match_started is the announcement; whoever started
# the match (LobbyScreen on both host and client) owns the navigation. Emitting
# LAST also keeps the old ordering: LockstepEngine arms against a world that is
# already built.
func _begin_local(seed: int, roster: Array) -> void:
	match_seed = seed
	players = roster
	boot_match_state(seed, roster)
	match_started.emit(seed, roster)


# Build the sim's starting state for this match. Thin wrapper over
# MatchBoot.boot that spells out which of this autoload's fields are boot
# inputs — the handshake values (kind, seats, ai_side_faction) plus the one
# per-client value, local_peer_id. Kept public: the campaign/faction suites boot
# a "client" through it without emitting match_started (which arms the
# LockstepEngine).
func boot_match_state(seed: int, roster: Array) -> void:
	MatchBoot.boot(seed, roster, match_kind, seats, local_peer_id, ai_side_faction)


# ── Match-shape delegations ──────────────────────────────────────────────────
# The rules themselves live in MatchBoot (pure statics). These forwarders exist
# because the seat array and the per-side faction pair are read off this
# autoload by the setup screen and by TestCampaignMatch / TestFactionChoice.

static func build_seats(roster: Array, mode: String, bots: int,
		seed_val: int = 0, ai_choice: int = Factions.RANDOM) -> Array:
	return MatchBoot.build_seats(roster, mode, bots, seed_val, ai_choice)


# True for a peer id inside the reserved bot-commander window. Re-exported
# because the lobby and the suites reach for the match shape through this
# autoload; the rule (and why the window needs defending) lives in MatchBoot.
static func is_reserved_peer_id(peer_id: int) -> bool:
	return MatchBoot.is_reserved_peer_id(peer_id)


static func side_factions_of(roster: Array, seed_val: int,
		ai_choice: int = Factions.RANDOM) -> Array[int]:
	return MatchBoot.side_factions_of(roster, seed_val, ai_choice)


# ── Helpers ───────────────────────────────────────────────────────────────────
func _safe_name(name: String) -> String:
	var n := name.strip_edges()
	if n.is_empty():
		n = "PLAYER"
	return n.substr(0, 16)
