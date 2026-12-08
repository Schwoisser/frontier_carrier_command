extends SceneTree

# ── Two-client local lockstep smoke test ─────────────────────────────────────
#
# The §7 gate: "run the determinism harness and a 2-client local smoke test" at
# each integration step. This is the second half — two REAL processes, a real
# ENet connection, the real lobby handshake, and the real lockstep barrier.
# TestDeterminism proves one machine replays itself; this proves two machines
# agree.
#
# Run (from the project root, host first):
#   godot --headless --path . --script res://tests/tools/MpMatchTest.gd -- host [mode] [players] [seconds]
#   godot --headless --path . --script res://tests/tools/MpMatchTest.gd -- join
#   godot --headless --path . --script res://tests/tools/MpMatchTest.gd -- join-drop
#
# `join-drop` joins, plays for DROP_AFTER seconds, then leaves cleanly — the
# peer-loss path. The remaining peers must REMOVE it from the tick barrier and
# keep simulating; a barrier that waits forever on a departed peer is the
# failure this exercises. (A hard kill -9 instead exercises ENet's connection
# timeout, which is tens of seconds — during that window the barrier is
# *supposed* to stall, and the HUD says WAITING FOR PLAYERS.)
#
# `mode` and `players` are host-side only and default to `1v1` / 2. The host
# waits for `players` peers (itself included) before starting, so the same tool
# covers 2v2 and 4v4 by launching more guests. `coop` exercises the AI opponent
# path (humans share team 0, the AI fields team 1). Those three are SKIRMISH
# matches (one shared map). `campaign` boots the shared multi-commander campaign
# instead (§11.7 WP4a): 2v2 seats with one bot per side, every human's sector
# live at once, the strategic clock running (the run is long enough to cross one
# STRATEGIC_TICK_INTERVAL round), and one scripted TRAVEL_JUMP by the host. The
# hash is then the driver's combined hash (strategic state + every live sector),
# since each client's root view is a different sector.
#
# Faction: each process takes its own from the MPTEST_FACTION environment
# variable (a tag FED / CAT / LYC / LIT or an id 0-3; unset = Federation), picks
# it through the lobby path (NetManager.set_faction) before hosting / joining,
# and checks at the end that its commander booted with it. mp_match_test.sh
# fans MPTEST_FACTIONS=CAT,LYC out over the processes, host first.
#
# AI side faction: the HOST alone reads MPTEST_AI_FACTION (a tag, an id, or
# RANDOM / unset) and sets it through the lobby path
# (NetManager.set_ai_side_faction). Every process prints one SIDES line with
# the two side factions it booted and the setting as it received it;
# mp_match_test.sh fails the run when a guest's SIDES line differs from the
# host's. The host also checks that an explicit choice landed on every side
# with no human.
#
# Each side prints a HASH line every HASH_EVERY confirmed ticks. The test passes
# when the two logs' hash lines are byte-identical for every shared tick — diff
# them. Each side also prints its own PASS/FAIL for the local invariants it can
# check alone (connected, match started, ticks advanced).

const Factions = preload("res://scripts/data/Factions.gd")

# Default port. MPTEST_PORT overrides it, so two runs can share a machine.
const PORT: int = 7799
var _port: int = PORT
var _save_path: String = ""
var RUN_SECONDS: float = 14.0
# When _role == "join-drop", leave the match this far into the run.
const DROP_AFTER: float = 6.0
const HASH_EVERY: int = 30
# Campaign run: long enough to cross one strategic round (600 ticks) with margin
# for the lockstep barrier running below 30 ticks/s headless.
const CAMPAIGN_SECONDS: float = 40.0
const CAMPAIGN_BOTS: int = 1
const TRAVEL_AT_TICK: int = 150

var _role: String = "host"
var _view: Node = null
var _elapsed: float = 0.0
var _last_hashed_tick: int = -1
# _elapsed at the first confirmed tick; the report prints the tick rate since.
var _first_tick_elapsed: float = -1.0
var _started: bool = false
# Campaign: latched at TRAVEL_AT_TICK on every client from the same sim state.
# 2 when the host's jump lands in a sector no human holds (a new instance
# spawns), 1 when every neighbour is held and the jump merges two instances.
var _travel_planned: bool = false
var _expect_instances: int = 2


var _setup_done: bool = false
# Latched the first time the peer is live. Checked instead of is_active() at
# report time: the two processes are started a few seconds apart, so whichever
# finishes first tears down the peer and the other would read "not connected"
# purely as a harness artefact.
var _was_connected: bool = false
var _mode_arg: String = "1v1"
var _expect_players: int = 2
var _faction: int = Factions.DEFAULT
# Host only: the lobby's AI side faction, from MPTEST_AI_FACTION.
var _ai_faction: int = Factions.RANDOM


func _init() -> void:
	# Autoloads are not mounted yet during a custom SceneTree's _init; one frame
	# of slack makes NetManager / LockstepEngine resolvable.
	await process_frame
	# A match ending saves the campaign: keep that off the player's real save.
	# One file per process — the clients of one run share a user:// dir.
	_save_path = "user://mptest_save_%d.json" % OS.get_process_id()
	root.get_node("SaveManager").save_path = _save_path
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_role = String(args[0]).to_lower()
	if args.size() > 1:
		_mode_arg = String(args[1]).to_lower()
	if args.size() > 2:
		_expect_players = maxi(2, int(args[2]))
	if args.size() > 3:
		RUN_SECONDS = maxf(4.0, float(args[3]))
	_faction = _faction_from_env()
	var port_env: String = OS.get_environment("MPTEST_PORT")
	if port_env.is_valid_int():
		_port = int(port_env)
	print("[MPTEST] role=%s port=%d faction=%s" % [_role, _port, Factions.tag(_faction)])

	var net: Node = root.get_node("NetManager")
	net.match_started.connect(_on_match_started)
	# Before host / join, as the lobby screen does: the pick rides in with the
	# roster entry, ahead of the ready flag.
	net.set_faction(_faction)

	if _role == "host":
		var kind: String = net.KIND_CAMPAIGN if _is_campaign() else net.KIND_SKIRMISH
		net.host_game(_port, _mode(), "HOST", kind)
		if _is_campaign():
			net.set_bots_per_team(CAMPAIGN_BOTS)
		_ai_faction = _ai_faction_from_env()
		net.set_ai_side_faction(_ai_faction)
		print("[MPTEST] host ai_side_faction=%s" % _choice_tag(_ai_faction))
	else:
		net.join_game("127.0.0.1", _port, "GUEST%d" % (Time.get_ticks_msec() % 1000))
	_setup_done = true


# This process's faction from MPTEST_FACTION: a tag or an id, the Federation
# when unset. An unknown value is a harness failure, not a silent default.
func _faction_from_env() -> int:
	var raw: String = OS.get_environment("MPTEST_FACTION").strip_edges().to_upper()
	if raw.is_empty():
		return Factions.DEFAULT
	for id: int in Factions.COUNT:
		if raw == Factions.tag(id) or raw == str(id):
			return id
	_check("MPTEST_FACTION '%s' names a faction" % raw, false)
	return Factions.DEFAULT


# The host's AI side faction from MPTEST_AI_FACTION: a tag or an id; RANDOM
# when unset or "RANDOM". An unknown value is a harness failure.
func _ai_faction_from_env() -> int:
	var raw: String = OS.get_environment("MPTEST_AI_FACTION").strip_edges().to_upper()
	if raw.is_empty() or raw == "RANDOM":
		return Factions.RANDOM
	for id: int in Factions.COUNT:
		if raw == Factions.tag(id) or raw == str(id):
			return id
	_check("MPTEST_AI_FACTION '%s' names a faction or RANDOM" % raw, false)
	return Factions.RANDOM


func _choice_tag(choice: int) -> String:
	return Factions.tag(choice) if Factions.is_valid(choice) else "RANDOM"


# True when no roster entry sits on `side`: its faction is the AI side's.
func _side_has_no_human(side: int) -> bool:
	for p: Dictionary in root.get_node("NetManager").players:
		if int(p["team"]) == side:
			return false
	return true


func _is_campaign() -> bool:
	return _mode_arg == "campaign"


# Lobby team mode. A campaign runs 2v2 seats so one bot joins each side.
func _mode() -> String:
	return "2v2" if _is_campaign() else _mode_arg


# Skirmish: the one shared map. Campaign: strategic state + every live sector,
# because each client's root view is its own commander's sector.
func _state_hash() -> int:
	if root.get_node("NetManager").is_campaign():
		return _view._get_driver().compute_state_hash()
	return _view.compute_state_hash()


func _on_match_started(seed_val: int, players: Array) -> void:
	_started = true
	var lk: Node = root.get_node("LockstepEngine")
	if not lk.tick_confirmed.is_connected(_on_tick_confirmed):
		lk.tick_confirmed.connect(_on_tick_confirmed)
	# Guests learn the match kind only from the start handshake.
	if root.get_node("NetManager").is_campaign():
		RUN_SECONDS = maxf(RUN_SECONDS, _elapsed + CAMPAIGN_SECONDS)
	print("[MPTEST] match_started seed=%d players=%d" % [seed_val, players.size()])
	# No /root/Main in a --script run, so mount the tactical view by hand.
	_view = load("res://scenes/TacticalView.tscn").instantiate()
	root.add_child(_view)
	var sides: Array = []
	for p in players:
		sides.append("%s:T%d:%s" % [String(p["name"]), int(p["team"]),
			root.get_node("NetManager").entry_faction_tag(p)])
	print("[MPTEST] view up: units=%d local_team=%d carrier=%d roster=[%s]"
		% [_view._units.size(), _view._local_team, _view._carrier_id,
			", ".join(sides)])
	# Byte-identical on every client or the match is not the same match.
	var side_f: Array = root.get_node("WarStateManager").side_factions
	print("[MPTEST] SIDES %s vs %s ai=%s" % [Factions.tag(int(side_f[0])),
		Factions.tag(int(side_f[1])),
		_choice_tag(root.get_node("NetManager").ai_side_faction)])


func _process(delta: float) -> bool:
	if not _setup_done:
		return false
	_elapsed += delta
	var net: Node = root.get_node("NetManager")
	if net.is_active():
		_was_connected = true

	# Host: once the guest is in, ready both sides and start.
	if _role == "host" and not _started and net.is_active():
		if net.player_count() >= _expect_players:
			net.set_ready(true)
			if net.all_ready():
				print("[MPTEST] all ready — starting")
				net.start_match()
	elif _role != "host" and not _started and net.is_active() \
			and net.local_peer_id != 0:
		net.set_ready(true)

	# Scripted clean departure — the peer-loss path.
	if _role == "join-drop" and _started and _elapsed >= DROP_AFTER:
		print("[MPTEST] leaving the match cleanly at %.1fs" % _elapsed)
		net.leave()
		_report()
		return true

	if _elapsed >= RUN_SECONDS:
		_report()
		return true
	return false


# The host's sector and its travel destination: the first neighbour, in
# adjacency order, that no human commander holds. With none free the host jumps
# to the first neighbour anyway and the two instances merge, so only one is
# expected to be live.
# Per confirmed tick (LockstepEngine.tick_confirmed). The engine paces ticks to
# wall-clock time and can consume several in one frame, so per-tick actions hang
# off this hook rather than polling confirmed_tick once per frame.
func _on_tick_confirmed(tick: int) -> void:
	if _view == null or _view._units.is_empty():
		return
	var net: Node = root.get_node("NetManager")
	if _first_tick_elapsed < 0.0:
		_first_tick_elapsed = _elapsed
	# Issue one scripted command mid-run so the barrier actually carries input
	# (an all-empty-marker run would pass even if command sync were broken).
	if tick == 90:
		var C = load("res://scripts/net/CommandData.gd")
		_view.submit_command(C.set_order(_view._carrier_id + 1, 1))
	# Campaign: the host's carrier hops to the first neighbour no human
	# holds, so a sector instance spawns mid-match on every client. Every
	# client works out the same pick (sim state only) to set its expectation.
	if net.is_campaign() and not _travel_planned and tick == TRAVEL_AT_TICK:
		_travel_planned = true
		_plan_travel(net)
	if tick > _last_hashed_tick and tick % HASH_EVERY == 0:
		_last_hashed_tick = tick
		print("[MPTEST] HASH tick=%d %d" % [tick, _state_hash()])


func _plan_travel(net: Node) -> void:
	var host_ps = null
	var held: Dictionary = {}
	for ps in root.get_node("GameManager").commanders():
		if ps.is_bot:
			continue
		held[int(ps.current_sector_idx)] = true
		if int(ps.peer_id) == 1:
			host_ps = ps
	if host_ps == null:
		return
	var src: int = int(host_ps.current_sector_idx)
	var adj: Array = root.get_node("WarStateManager").sectors[src].adjacent_indices
	if adj.is_empty():
		return
	var dest: int = -1
	for a in adj:
		if not held.has(int(a)):
			dest = int(a)
			break
	if dest < 0:
		dest = int(adj[0])
		_expect_instances = 1
	print("[MPTEST] travel plan %d -> %d (expect %d instances)"
		% [src, dest, _expect_instances])
	if _role == "host" and _view._carrier_id >= 0:
		var C = load("res://scripts/net/CommandData.gd")
		_view.submit_command(C.travel_jump(_view._carrier_id, dest))


func _report() -> void:
	var lk: Node = root.get_node("LockstepEngine")
	_check("connected", _was_connected)
	_check("match started", _started)
	_check("view mounted", _view != null)
	_check("ticks advanced", lk.confirmed_tick > 0)
	_check("units spawned", _view != null and _view._units.size() > 0)
	_check("faction %s carried to the local commander" % Factions.tag(_faction),
		_started and root.get_node("GameManager").faction == _faction)
	if _role == "host" and _started and Factions.is_valid(_ai_faction):
		var side_f: Array = root.get_node("WarStateManager").side_factions
		for side: int in [0, 1]:
			if _side_has_no_human(side):
				_check("AI side faction %s is side %d's (no human there)"
					% [Factions.tag(_ai_faction), side], int(side_f[side]) == _ai_faction)
	if _view != null and root.get_node("NetManager").is_campaign():
		_check("campaign: sector instances live (>= %d)" % _expect_instances,
			_view._get_driver().instance_count() >= _expect_instances)
	var run_s: float = _elapsed - _first_tick_elapsed if _first_tick_elapsed >= 0.0 else 0.0
	print("[MPTEST] %s done — confirmed_tick=%d over %.1fs (%.1f ticks/s)"
		% [_role, lk.confirmed_tick, run_s, lk.confirmed_tick / run_s if run_s > 0.0 else 0.0])


func _check(label: String, cond: bool) -> void:
	print("[MPTEST] %s %s" % ["PASS" if cond else "FAIL", label])


func _finalize() -> void:
	if _save_path != "":
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_save_path))
