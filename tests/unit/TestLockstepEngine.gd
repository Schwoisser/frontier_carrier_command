extends "res://tests/TestBase.gd"

# Determinism + barrier tests for the lockstep tick engine (Agent #2).
#
# These exercise the engine's OWN guarantees in isolation: the tick barrier
# (a tick advances only once every expected peer has reported), deterministic
# intra-tick command ordering (peer_id, then per-peer arrival seq), and that two
# engines fed the IDENTICAL command stream apply commands in the IDENTICAL order
# and step the sim the IDENTICAL number of times.
#
# The simulation's own determinism (compute_state_hash equality from identical
# inputs) needs a full TacticalView scene + spawned units — that lives in the
# replay-determinism harness (Agent #3 / tester follow-up), not here. This suite
# stays scene-free per the TestBase convention (no autoloads, inner-class fakes).

const LockstepEngineScript = preload("res://scripts/net/LockstepEngine.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")


func _init() -> void:
	super("LockstepEngine")


func run() -> void:
	_test_barrier_stalls_until_all_peers_report()
	_test_empty_marker_completes_silent_tick()
	_test_deterministic_command_order_by_peer()
	_test_deterministic_order_same_peer_by_seq()
	_test_two_engines_identical_apply_order()
	_test_state_hash_intervals_exchanged()
	_test_drive_paces_to_sim_dt()
	_test_drive_catches_up_owed_ticks()
	_test_mark_ahead_stays_below_submit_tick()


# Fake view: records the sequence of applied commands + step count. Stands in for
# TacticalView's apply_command_external / sim_step_once / compute_state_hash.
class FakeView:
	var applied: Array = []      # Array[Dictionary] in apply order
	var steps: int = 0
	var hash_calls: Array = []   # ticks at which compute_state_hash was invoked
	var _hash_seed: int = 1

	func apply_command_external(cmd) -> void:
		# Record a stable signature of the command so two runs can be compared.
		applied.append({"p": cmd.peer_id, "k": cmd.kind, "u": cmd.unit_id, "i": cmd.i0})

	func sim_step_once() -> void:
		steps += 1

	func compute_state_hash() -> int:
		hash_calls.append(steps)
		# Deterministic dummy value (the real hash is sim-state-driven elsewhere).
		return _hash_seed + steps


# Build an engine in the degenerate offline mode: no NetManager, but a forced
# expected-peer set so the barrier is actually exercised. We drive the buffers
# directly (bypassing submit/rpc, which require a live NetManager).
func _make_engine(expected: Array):
	var e = LockstepEngineScript.new()
	e._net = null
	e.active = true
	e.confirmed_tick = 0
	e._expected_peers = expected.duplicate()
	return e


# Enqueue a command dict for a peer on an exec_tick (mirrors what _remote_command
# / submit would buffer). Returns nothing — readiness is marked by _enqueue.
func _enqueue_cmd(e, peer_id: int, exec_tick: int, kind: int, unit_id: int, i0: int) -> void:
	var c := CommandDataScript._make(kind, unit_id)
	c.peer_id = peer_id
	c.exec_tick = exec_tick
	c.i0 = i0
	e._enqueue(c.to_dict())


# ---------------------------------------------------------------------------
# Barrier
# ---------------------------------------------------------------------------
func _test_barrier_stalls_until_all_peers_report() -> void:
	var e = _make_engine([1, 2])
	var view := FakeView.new()
	# Only peer 1 reports for tick 1 → barrier must stall (no advance).
	_enqueue_cmd(e, 1, 1, CommandDataScript.Kind.LAUNCH_WING, 10, 0)
	var advanced: int = e.try_advance(view)
	eq("stalls with one peer missing — advanced", advanced, 0)
	eq("stalls with one peer missing — confirmed_tick", e.confirmed_tick, 0)
	eq("stalls with one peer missing — no steps", view.steps, 0)
	# Peer 2 now reports (empty marker) → tick 1 completes, advances exactly one.
	e._mark_ready(1, 2)
	advanced = e.try_advance(view)
	eq("advances once both report — advanced", advanced, 1)
	eq("advances once both report — confirmed_tick", e.confirmed_tick, 1)
	eq("advances once both report — one command applied", view.applied.size(), 1)
	eq("advances once both report — one step", view.steps, 1)
	e.free()


func _test_empty_marker_completes_silent_tick() -> void:
	var e = _make_engine([1, 2])
	var view := FakeView.new()
	# Neither peer issues a command; both send empty markers for tick 1.
	e._mark_ready(1, 1)
	e._mark_ready(1, 2)
	var advanced: int = e.try_advance(view)
	eq("silent tick completes via markers — advanced", advanced, 1)
	eq("silent tick applies zero commands", view.applied.size(), 0)
	eq("silent tick still steps the sim", view.steps, 1)
	e.free()


# ---------------------------------------------------------------------------
# Deterministic ordering
# ---------------------------------------------------------------------------
func _test_deterministic_command_order_by_peer() -> void:
	var e = _make_engine([1, 2])
	var view := FakeView.new()
	# Enqueue peer 2's command BEFORE peer 1's, on the same tick. Apply order must
	# still be peer 1 then peer 2 (sorted by peer_id), independent of arrival order.
	_enqueue_cmd(e, 2, 1, CommandDataScript.Kind.SET_ORDER, 20, 2)
	_enqueue_cmd(e, 1, 1, CommandDataScript.Kind.SET_ORDER, 10, 1)
	e.try_advance(view)
	eq("two commands applied", view.applied.size(), 2)
	eq("peer 1 applied first (lower peer_id)", int(view.applied[0]["p"]), 1)
	eq("peer 2 applied second", int(view.applied[1]["p"]), 2)
	e.free()


func _test_deterministic_order_same_peer_by_seq() -> void:
	var e = _make_engine([1])
	var view := FakeView.new()
	# Same peer, same tick, three commands — must apply in arrival (seq) order.
	_enqueue_cmd(e, 1, 1, CommandDataScript.Kind.SET_ORDER, 10, 100)
	_enqueue_cmd(e, 1, 1, CommandDataScript.Kind.SET_ORDER, 10, 200)
	_enqueue_cmd(e, 1, 1, CommandDataScript.Kind.SET_ORDER, 10, 300)
	e.try_advance(view)
	eq("three commands applied", view.applied.size(), 3)
	eq("seq order preserved 1st", int(view.applied[0]["i"]), 100)
	eq("seq order preserved 2nd", int(view.applied[1]["i"]), 200)
	eq("seq order preserved 3rd", int(view.applied[2]["i"]), 300)
	e.free()


# ---------------------------------------------------------------------------
# Cross-engine determinism — the core lockstep guarantee
# ---------------------------------------------------------------------------
func _test_two_engines_identical_apply_order() -> void:
	# Two engines (two "clients") receive the SAME command stream but in DIFFERENT
	# arrival orders across ticks. Both must apply commands in the identical order
	# and step the identical number of times.
	var ea = _make_engine([1, 2])
	var eb = _make_engine([1, 2])
	var va := FakeView.new()
	var vb := FakeView.new()

	# Tick 1: peer 1 + peer 2 each one command. Different arrival order per engine.
	_enqueue_cmd(ea, 1, 1, CommandDataScript.Kind.SET_ORDER, 10, 1)
	_enqueue_cmd(ea, 2, 1, CommandDataScript.Kind.SET_ORDER, 20, 2)
	_enqueue_cmd(eb, 2, 1, CommandDataScript.Kind.SET_ORDER, 20, 2)
	_enqueue_cmd(eb, 1, 1, CommandDataScript.Kind.SET_ORDER, 10, 1)
	# Tick 2: peer 1 command; peer 2 silent (marker).
	_enqueue_cmd(ea, 1, 2, CommandDataScript.Kind.LAUNCH_WING, 11, 0)
	ea._mark_ready(2, 2)
	eb._mark_ready(2, 2)
	_enqueue_cmd(eb, 1, 2, CommandDataScript.Kind.LAUNCH_WING, 11, 0)

	ea.try_advance(va)
	eb.try_advance(vb)

	eq("both engines advanced to same tick", ea.confirmed_tick, eb.confirmed_tick)
	eq("both engines stepped equally", va.steps, vb.steps)
	eq("both applied the same count", va.applied.size(), vb.applied.size())
	var same := true
	for i in va.applied.size():
		if va.applied[i] != vb.applied[i]:
			same = false
	ok("both engines applied identical command sequence", same)
	ea.free()
	eb.free()


func _test_state_hash_intervals_exchanged() -> void:
	# With STATE_HASH_INTERVAL ticks all complete, compute_state_hash fires once at
	# each multiple of the interval. Drive a single-peer engine straight through.
	var interval: int = LockstepEngineScript.STATE_HASH_INTERVAL
	var e = _make_engine([1])
	var view := FakeView.new()
	# Mark the first `interval` ticks ready (empty markers) and advance in chunks
	# (try_advance caps at MAX_ADVANCES_PER_CALL, so loop until reached).
	for t in range(1, interval + 1):
		e._mark_ready(t, 1)
	while e.confirmed_tick < interval:
		var adv: int = e.try_advance(view)
		if adv == 0:
			break
	eq("advanced through one full interval", e.confirmed_tick, interval)
	eq("state hash exchanged once at interval boundary", view.hash_calls.size(), 1)
	eq("hash fired at the interval tick", int(view.hash_calls[0]), interval)
	e.free()


# ---------------------------------------------------------------------------
# Wall-clock pacing (drive)
# ---------------------------------------------------------------------------
# Peer 0 is the local peer when no NetManager is attached (_local_peer_id).
func _test_drive_paces_to_sim_dt() -> void:
	# At 60 fps a frame owes half a tick: the match must step every OTHER frame,
	# not every frame (the old one-tick-per-frame bug ran it at 2x speed).
	var e = _make_engine([0])
	var view := FakeView.new()
	var dt: float = LockstepEngineScript.SIM_DT
	for i in 60:
		e.drive(view, 1.0 / 60.0)
	ok("60 frames at 60 fps step ~30 ticks (got %d)" % view.steps,
		view.steps >= 29 and view.steps <= 30)
	e.drive(view, dt * 0.25)
	ok("a frame that owes no tick is not a stall", not e.is_stalled())
	e.free()


func _test_drive_catches_up_owed_ticks() -> void:
	# A slow frame owes several ticks: drive() consumes them in one call (the
	# catch-up path), capped at MAX_ADVANCES_PER_CALL.
	var e = _make_engine([0])
	var view := FakeView.new()
	var dt: float = LockstepEngineScript.SIM_DT
	var adv: int = e.drive(view, dt * 5.5)
	eq("a 5.5-tick frame advances 5 in one call", adv, 5)
	# Debt is capped: a 10 s hitch never turns into a 300-tick fast-forward.
	e.drive(view, 10.0)
	ok("owed time capped at MAX_ADVANCES_PER_CALL ticks",
		e._accum <= LockstepEngineScript.MAX_OWED_SEC + 1e-9)
	e.free()


func _test_mark_ahead_stays_below_submit_tick() -> void:
	# The local peer may report ticks empty ahead of time, but never the tick a
	# submit() made now would target (confirmed + INPUT_DELAY): a remote peer
	# could otherwise run that tick before the command arrives and desync.
	var delay: int = LockstepEngineScript.INPUT_DELAY
	var e = _make_engine([0, 7])  # peer 7 never reports: the barrier stalls
	var view := FakeView.new()
	var bad := false
	for i in 10:
		e.drive(view, 0.1)
		if e._marked_through >= e.confirmed_tick + delay:
			bad = true
		if (e._tick_ready.get(e.confirmed_tick + delay, {}) as Dictionary).has(0):
			bad = true
	ok("markers never reach confirmed_tick + INPUT_DELAY", not bad)
	eq("marked exactly up to confirmed + INPUT_DELAY - 1", e._marked_through, delay - 1)
	ok("missing peer input is reported as a stall", e.is_stalled())
	eq("no tick ran without peer 7", view.steps, 0)
	# Peer 7 catches up through tick 2: two ticks run, and the local marks move
	# up with confirmed_tick but still stop one short of the submit tick.
	e._mark_ready(1, 7)
	e._mark_ready(2, 7)
	e.drive(view, 0.1)
	eq("two ticks ran once peer 7 reported", e.confirmed_tick, 2)
	eq("marks follow confirmed_tick", e._marked_through, 2 + delay - 1)
	e.free()
