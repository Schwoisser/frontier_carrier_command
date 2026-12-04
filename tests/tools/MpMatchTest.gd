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
# path (humans share team 0, the AI fields team 1).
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
		net.host_game(PORT, _mode(), "HOST")
	else:
		net.join_game("127.0.0.1", PORT, "GUEST%d" % (Time.get_ticks_msec() % 1000))
	_setup_done = true


func _mode() -> String:
	return _mode_arg


func _on_match_started(seed_val: int, players: Array) -> void:
	_started = true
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
		if lk.confirmed_tick > _last_hashed_tick \
				and lk.confirmed_tick % HASH_EVERY == 0:
			_last_hashed_tick = lk.confirmed_tick
			print("[MPTEST] HASH tick=%d %d"
				% [lk.confirmed_tick, _view.compute_state_hash()])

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
	print("[MPTEST] %s done — confirmed_tick=%d" % [_role, lk.confirmed_tick])


func _check(label: String, cond: bool) -> void:
	print("[MPTEST] %s %s" % ["PASS" if cond else "FAIL", label])
