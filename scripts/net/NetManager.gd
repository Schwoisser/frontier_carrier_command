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
# players is an Array of Dictionaries: {peer_id:int, team:int, name:String,
# faction:int}. `faction` is a Factions.Id; read it with entry_faction(), which
# treats a missing key as the Federation.
signal match_started(seed: int, players: Array)
signal match_ended()
signal peer_dropped(peer_id: int)
signal lobby_changed()

# ── Constants ────────────────────────────────────────────────────────────────
const Factions = preload("res://scripts/data/Factions.gd")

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
# Match kinds. CAMPAIGN (the default) boots the shared multi-commander campaign
# (specs/multiplayer-plan.md §11): every human is a commander on the strategic
# map, the war runs on the lockstep strategic clock, and bot commanders fill the
# seats. SKIRMISH is the original one-map tactical battle (§8), unchanged.
const KIND_CAMPAIGN := "campaign"
const KIND_SKIRMISH := "skirmish"
const MATCH_KINDS := [KIND_CAMPAIGN, KIND_SKIRMISH]
# Bot commanders carry virtual peer ids BOT_PEER_BASE + index — far above any
# ENet id range — so every client mints the same ids from the same seat list.
# MatchSetup (single-player multi-commander setup) shares the range.
const BOT_PEER_BASE := 1_000_000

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
# Campaign bot fill per side, chosen by the host. _finalize_seats tops each side
# up to this many bots (two-team modes cap it at the mode's per_team capacity).
var bots_per_team: int = 0
# Faction of a side with NO human player: the bot commanders and NPC fleets of a
# campaign side every human is playing against, the co-op AI team. Chosen by
# the host in the lobby; Factions.RANDOM (the default) leaves it to the match
# seed. Synced with the roster and carried in the start handshake, so every
# client resolves the same faction. No effect on a side that has a human.
var ai_side_faction: int = Factions.RANDOM
# The campaign's commander seats: humans first in roster order, then bot fill.
# Built on the host by _finalize_seats and carried VERBATIM in the start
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
# id no faction has — reads as the Federation.
static func entry_faction(entry: Dictionary) -> int:
	var f: int = int(entry.get("faction", Factions.DEFAULT))
	return f if Factions.is_valid(f) else Factions.DEFAULT


# Three-letter faction tag of a roster entry, for rosters and HUD rows.
static func entry_faction_tag(entry: Dictionary) -> String:
	return Factions.tag(entry_faction(entry))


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


# The side the AI commands in co-op. Humans share team 0; the AI holds TEAM_AI.
func ai_team() -> int:
	return TEAM_AI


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
	ai_side_faction = _clean_ai_choice(ai_faction)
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
	seats = _finalize_seats() if match_kind == KIND_CAMPAIGN else []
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


# A received ai_side_faction: a faction id as is, anything else RANDOM.
static func _clean_ai_choice(choice: int) -> int:
	return choice if Factions.is_valid(choice) else Factions.RANDOM


# Host → clients: the finalized seed + roster (+ campaign seats); begin the match.
@rpc("authority", "call_remote", "reliable")
func _begin_match(seed: int, roster: Array, difficulty: int, kind: String,
		seat_arr: Array, ai_faction: int) -> void:
	match_seed = seed
	players = roster
	coop_difficulty = difficulty
	match_kind = kind
	seats = seat_arr
	ai_side_faction = _clean_ai_choice(ai_faction)
	_begin_local(seed, roster)


# Shared begin path (host + clients): build the match's world + commander
# registry, emit match_started, and hand off to the tactical view via Main.
func _begin_local(seed: int, roster: Array) -> void:
	match_seed = seed
	players = roster
	boot_match_state(seed, roster)
	_enter_tactical(seed, roster)


# Build the sim's starting state for this match from synced inputs only. Split
# from _begin_local so tests can boot a "client" without emitting match_started
# (which arms the LockstepEngine).
func boot_match_state(seed: int, roster: Array) -> void:
	GameManager.local_peer_id = local_peer_id

	if match_kind == KIND_CAMPAIGN:
		# Shared multi-commander campaign (§11). Every client boots from the SAME
		# inputs — the match seed and the host's seat list (humans in roster
		# order, teams, bot fill) — so the war map, every commander's roster and
		# start sector are identical everywhere. Only local_peer_id differs, and it
		# only picks which commander the flat GameManager fields mirror. The
		# registry is cleared first: its insertion order is the seat order, and
		# BattleSpecs list commanders in that order.
		GameManager.players.clear()
		GameManager.start_multi_commander_campaign(MATCH_MAP_SIZE, seed, seats)
		# start_multi_commander_campaign takes each side's NPC faction from its
		# first seat, which is side_factions_of for every seated side. A side
		# with no seat at all (co-op with no bots) has none to read, so the pair
		# is pinned here and the campaign and the skirmish follow one rule.
		var camp_f: Array[int] = side_factions_of(roster, seed, ai_side_faction)
		WarStateManager.side_factions = [camp_f[0], camp_f[1]]
		return

	# Skirmish. All peers build the IDENTICAL sector map from the shared match
	# seed (SectorMapGenerator is deterministic) — the world MUST be
	# byte-identical across clients for lockstep. Without this the tactical view
	# boots into an empty WarStateManager and MissionGenerator fails in _ready.
	# new_campaign also parks the carrier in the HQ sector with no designated
	# mission (ambient), which is the correct skirmish start. Runs before the
	# registry bridge below because new_campaign resets GameManager's flat
	# (local-player) fields but leaves local_peer_id and the players registry
	# untouched.
	# The two sides' NPC factions come from the roster, the seed and the host's
	# ai_side_faction (all three synced by the start handshake), in absolute
	# side order (never "mine / theirs"), so every client agrees.
	var side_f: Array[int] = side_factions_of(roster, seed, ai_side_faction)
	GameManager.new_campaign(MATCH_MAP_SIZE, seed, side_f[0], side_f[1])

	# Bridge into GameManager's per-peer registry (Agent #4) and mint one
	# deterministic skirmish fleet per player (Agent #5). Every client builds
	# ALL players' rosters from the shared seed, so TacticalView can spawn N
	# carriers identically without any roster sync on the wire.
	GameManager.init_skirmish_players(seed, roster)


func _enter_tactical(seed: int, roster: Array) -> void:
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


# Build the campaign seat list from the finalized roster. Humans come first in
# roster (join) order on their finalized team; bot seats follow with virtual ids
# BOT_PEER_BASE + running index, filling side 0 then side 1. Coop keeps side 0
# humans-only (the bots are the enemy); two-team modes cap the fill at the mode's
# per_team capacity. The host builds this once and ships it verbatim, so clients
# never re-derive it. Static on its inputs so tests can call it directly.
#
# Factions: a human seat carries its roster entry's faction; a bot seat carries
# its side's faction from side_factions_of (the side's first human's, else
# `ai_choice`, the host's ai_side_faction, resolved against `seed_val`, the
# match seed).
func _finalize_seats() -> Array:
	return build_seats(players, match_mode, bots_per_team, match_seed,
		ai_side_faction)


static func build_seats(roster: Array, mode: String, bots: int,
		seed_val: int = 0, ai_choice: int = Factions.RANDOM) -> Array:
	var out: Array = []
	var cfg: Dictionary = MODE_TEAMS.get(mode, MODE_TEAMS["1v1"])
	var per_team: int = int(cfg["per_team"])
	var human_on_team := {0: 0, 1: 0}
	var side_f: Array[int] = side_factions_of(roster, seed_val, ai_choice)
	for p: Dictionary in roster:
		var team: int = clampi(int(p["team"]), 0, 1)
		out.append({
			"peer_id": int(p["peer_id"]),
			"side": team,
			"team": team,
			"is_bot": false,
			"name": String(p["name"]),
			"faction": entry_faction(p),
		})
		human_on_team[team] = int(human_on_team[team]) + 1
	var bot_idx := 0
	for team: int in [0, 1]:
		if mode == "coop" and team == 0:
			continue
		var want: int = bots
		if mode != "coop":
			want = mini(bots, per_team - int(human_on_team[team]))
		for _i in maxi(0, want):
			out.append({
				"peer_id": BOT_PEER_BASE + bot_idx,
				"side": team,
				"team": team,
				"is_bot": true,
				"name": "BOT %d" % (bot_idx + 1),
				"faction": side_f[team],
			})
			bot_idx += 1
	return out


# The faction of each side, [side 0, side 1], for everything on that side no
# human picked for: bot commanders, NPC fleets, the co-op AI team. A side takes
# its FIRST human's faction (roster order). A side with no human takes
# `ai_choice`, the host's ai_side_faction: a faction id is used as given (the
# opposing side's own faction included: a mirror match is a legal choice), and
# Factions.RANDOM becomes a seeded pick that is never the opposing side's
# faction. Inputs are the synced roster (finalized teams), the match seed and
# the synced host setting only, so every client gets the same pair.
static func side_factions_of(roster: Array, seed_val: int,
		ai_choice: int = Factions.RANDOM) -> Array[int]:
	var out: Array[int] = [-1, -1]
	for p: Dictionary in roster:
		var team: int = clampi(int(p["team"]), 0, 1)
		if out[team] < 0:
			out[team] = entry_faction(p)
	for side: int in [0, 1]:
		if out[side] < 0:
			out[side] = Factions.resolve_choice(ai_choice, seed_val, side, out[1 - side])
	return out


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
