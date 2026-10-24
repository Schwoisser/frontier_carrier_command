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
#   godot --headless --path . --script res://tests/tools/MpTwoClient.gd -- host [mode]
#   godot --headless --path . --script res://tests/tools/MpTwoClient.gd -- join
#
# `mode` is host-side only and defaults to 1v1; pass `coop` to exercise the AI
# opponent path instead (humans share team 0, the AI fields team 1).
#
# Each side prints a HASH line every HASH_EVERY confirmed ticks. The test passes
# when the two logs' hash lines are byte-identical for every shared tick — diff
# them. Each side also prints its own PASS/FAIL for the local invariants it can
# check alone (connected, match started, ticks advanced).

const PORT: int = 7799
const RUN_SECONDS: float = 14.0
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


func _init() -> void:
	# Autoloads are not mounted yet during a custom SceneTree's _init; one frame
	# of slack makes NetManager / LockstepEngine resolvable.
	await process_frame
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_role = String(args[0]).to_lower()
	if args.size() > 1:
		_mode_arg = String(args[1]).to_lower()
	print("[MP2] role=%s port=%d" % [_role, PORT])

	var net: Node = root.get_node("NetManager")
	net.match_started.connect(_on_match_started)

	if _role == "host":
		net.host_game(PORT, _mode(), "HOST")
	else:
		net.join_game("127.0.0.1", PORT, "GUEST")
	_setup_done = true


func _mode() -> String:
	return _mode_arg


func _on_match_started(seed_val: int, players: Array) -> void:
	_started = true
	print("[MP2] match_started seed=%d players=%d" % [seed_val, players.size()])
	# No /root/Main in a --script run, so mount the tactical view by hand.
	_view = load("res://scenes/TacticalView.tscn").instantiate()
	root.add_child(_view)
	print("[MP2] view up: units=%d local_team=%d carrier=%d"
		% [_view._units.size(), _view._local_team, _view._carrier_id])


func _process(delta: float) -> bool:
	if not _setup_done:
		return false
	_elapsed += delta
	var net: Node = root.get_node("NetManager")
	if net.is_active():
		_was_connected = true

	# Host: once the guest is in, ready both sides and start.
	if _role == "host" and not _started and net.is_active():
		if net.player_count() >= 2:
			net.set_ready(true)
			if net.all_ready():
				print("[MP2] all ready — starting")
				net.start_match()
	elif _role == "join" and not _started and net.is_active() \
			and net.local_peer_id != 0:
		net.set_ready(true)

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
			print("[MP2] HASH tick=%d %d"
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
	print("[MP2] %s done — confirmed_tick=%d" % [_role, lk.confirmed_tick])


func _check(label: String, cond: bool) -> void:
	print("[MP2] %s %s" % ["PASS" if cond else "FAIL", label])
