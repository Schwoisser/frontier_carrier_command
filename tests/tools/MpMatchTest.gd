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
# Each side prints a HASH line every HASH_EVERY confirmed ticks. The test passes
# when the two logs' hash lines are byte-identical for every shared tick — diff
# them. Each side also prints its own PASS/FAIL for the local invariants it can
# check alone (connected, match started, ticks advanced).

const PORT: int = 7799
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
var _started: bool = false


var _setup_done: bool = false
# Latched the first time the peer is live. Checked instead of is_active() at
# report time: the two processes are started a few seconds apart, so whichever
# finishes first tears down the peer and the other would read "not connected"
# purely as a harness artefact.
var _was_connected: bool = false
var _mode_arg: String = "1v1"
var _expect_players: int = 2


func _init() -> void:
	# Autoloads are not mounted yet during a custom SceneTree's _init; one frame
	# of slack makes NetManager / LockstepEngine resolvable.
	await process_frame
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_role = String(args[0]).to_lower()
	if args.size() > 1:
		_mode_arg = String(args[1]).to_lower()
	if args.size() > 2:
		_expect_players = maxi(2, int(args[2]))
	if args.size() > 3:
		RUN_SECONDS = maxf(4.0, float(args[3]))
	print("[MPTEST] role=%s port=%d" % [_role, PORT])

	var net: Node = root.get_node("NetManager")
	net.match_started.connect(_on_match_started)

	if _role == "host":
		var kind: String = net.KIND_CAMPAIGN if _is_campaign() else net.KIND_SKIRMISH
		net.host_game(PORT, _mode(), "HOST", kind)
		if _is_campaign():
			net.set_bots_per_team(CAMPAIGN_BOTS)
	else:
		net.join_game("127.0.0.1", PORT, "GUEST%d" % (Time.get_ticks_msec() % 1000))
	_setup_done = true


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
	# Guests learn the match kind only from the start handshake.
	if root.get_node("NetManager").is_campaign():
		RUN_SECONDS = maxf(RUN_SECONDS, _elapsed + CAMPAIGN_SECONDS)
	print("[MPTEST] match_started seed=%d players=%d" % [seed_val, players.size()])
	# No /root/Main in a --script run, so mount the tactical view by hand.
	_view = load("res://scenes/TacticalView.tscn").instantiate()
	root.add_child(_view)
	var sides: Array = []
	for p in players:
		sides.append("%s:T%d" % [String(p["name"]), int(p["team"])])
	print("[MPTEST] view up: units=%d local_team=%d carrier=%d roster=[%s]"
		% [_view._units.size(), _view._local_team, _view._carrier_id,
			", ".join(sides)])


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

	# Issue one scripted command mid-run so the barrier actually carries input
	# (an all-empty-marker run would pass even if command sync were broken).
	if _view != null and not _view._units.is_empty():
		var lk: Node = root.get_node("LockstepEngine")
		if lk.confirmed_tick == 90:
			var C = load("res://scripts/net/CommandData.gd")
			_view.submit_command(C.set_order(_view._carrier_id + 1, 1))
		# Campaign: the host's carrier hops to the HQ's first neighbour, so a
		# sector instance spawns mid-match on every client.
		if _role == "host" and net.is_campaign() \
				and lk.confirmed_tick == TRAVEL_AT_TICK:
			var C = load("res://scripts/net/CommandData.gd")
			var src: int = int(_view._current_sector_idx)
			var adj: Array = root.get_node("WarStateManager").sectors[src].adjacent_indices
			if not adj.is_empty() and _view._carrier_id >= 0:
				print("[MPTEST] travel jump %d -> %d" % [src, int(adj[0])])
				_view.submit_command(C.travel_jump(_view._carrier_id, int(adj[0])))
		if lk.confirmed_tick > _last_hashed_tick \
				and lk.confirmed_tick % HASH_EVERY == 0:
			_last_hashed_tick = lk.confirmed_tick
			print("[MPTEST] HASH tick=%d %d"
				% [lk.confirmed_tick, _state_hash()])

	if _elapsed >= RUN_SECONDS:
		_report()
		return true
	return false


func _report() -> void:
	var lk: Node = root.get_node("LockstepEngine")
	_check("connected", _was_connected)
	_check("match started", _started)
	_check("view mounted", _view != null)
	_check("ticks advanced", lk.confirmed_tick > 0)
	_check("units spawned", _view != null and _view._units.size() > 0)
	if _view != null and root.get_node("NetManager").is_campaign():
		_check("campaign: sector instances live",
			_view._get_driver().instance_count() >= 2)
	print("[MPTEST] %s done — confirmed_tick=%d" % [_role, lk.confirmed_tick])


func _check(label: String, cond: bool) -> void:
	print("[MPTEST] %s %s" % ["PASS" if cond else "FAIL", label])
