extends Node

# NOTE: no `class_name` — this script is registered as the `LockstepEngine`
# autoload (project.godot), and an autoload name is already a reserved global, so
# declaring `class_name LockstepEngine` would collide ("hides an autoload
# singleton"). Reference it as the `LockstepEngine` autoload, or preload the
# script by path in tests.

# ── Deterministic lockstep tick engine + command sync (multiplayer Phase 1) ──
#
# Owns simulation tick advancement under a network match. Only player *commands*
# cross the wire; every client runs the identical TacticalView simulation in
# tick-lock. See specs/multiplayer-plan.md §1, §3, work-package #2.
#
# In single-player (no active match) this engine is dormant: `active == false`,
# and TacticalView keeps its own local fixed-step accumulator (byte-for-byte the
# pre-multiplayer behaviour). The engine only takes over tick advancement once
# NetManager emits `match_started`.
#
# ── Tick barrier model ───────────────────────────────────────────────────────
# A command issued on tick N executes on tick N + INPUT_DELAY on EVERY client, so
# all clients hold it before they simulate that tick. The engine advances the next
# tick (`confirmed_tick + 1`) only once it has, from EVERY expected peer, EITHER
# that peer's command(s) for that exec_tick OR an explicit empty-tick marker
# (`_remote_tick_ready`). A tick with no commands still completes via the marker,
# so the barrier never blocks on "silent" peers. Commands within a tick execute in
# DETERMINISTIC order — sorted by peer_id, then by per-peer arrival sequence — so
# all clients apply the identical command sequence and reach identical state.
#
# ── Desync guard ─────────────────────────────────────────────────────────────
# Every STATE_HASH_INTERVAL ticks each client hashes its canonical sim state
# (TacticalView.compute_state_hash) and broadcasts it. A mismatch logs `DESYNC @
# tick N` and calls a `_request_resync()` STUB — full snapshot resync (host
# broadcasts serialized unit state, clients hard-resync) is a documented TODO for
# a later pass and is NOT implemented here.
#
# ── Dependency: NetManager (Agent #1, built in parallel to this exact shape) ──
# autoload `NetManager` with signals match_started(seed, players) /
# match_ended() / peer_dropped(peer_id); is_active() / is_host() / local_peer_id /
# match_seed / peer_ids(). The MultiplayerPeer is owned by NetManager; this engine
# only calls rpc(...). All autoloads share /root's MultiplayerAPI, so @rpc here
# routes over the peer NetManager set up.

# Preload over bare global name so it resolves on a cold headless boot regardless
# of the global_script_class_cache state (see docs/conventions.md § Naming).
const CommandDataScript = preload("res://scripts/net/CommandData.gd")

const INPUT_DELAY: int = 4          # ticks between submit and execution
const STATE_HASH_INTERVAL: int = 30 # ticks between state-hash cross-checks
# Catch-up cap. A client that falls behind must close the gap, but doing it in
# one frame is a hitch, and at match scale a hitch is expensive: a contested
# 4v4 tick costs ~23 ms, so a flat 8-tick burst is ~185 ms of frozen frame.
# Worse, that frame's own input is then late, which can feed the next stall.
#
# So catch-up is bounded by WALL-CLOCK BUDGET first and tick count second: keep
# stepping while the frame still has budget, up to a hard ceiling. The budget
# adapts automatically to how heavy the sim actually is, which a fixed tick
# count cannot.
#
# NOTE: this governs HOW MANY confirmed ticks are consumed per frame, never
# WHETHER a tick runs — a tick still only advances once every peer has
# reported. Pacing is local; the barrier decides correctness. Two clients
# choosing different budgets stay in lockstep, they just render differently.
const MAX_ADVANCES_PER_CALL: int = 8      # hard ceiling, budget permitting
const CATCHUP_BUDGET_USEC: int = 8000     # ~8 ms of a 16.7 ms frame

var active: bool = false
var confirmed_tick: int = 0         # highest tick fully simulated

# Command buffer: exec_tick -> Array of command dicts queued for that tick. Stored
# as plain dicts (CommandData.to_dict()) so local and remote commands are uniform;
# rebuilt into CommandData via from_dict() at apply time.
var _cmd_buffer: Dictionary = {}    # int exec_tick -> Array[Dictionary]

# Per-(tick, peer) completion ledger. `_tick_ready[exec_tick]` is a Dictionary set
# of peer_ids that have reported (a command OR an empty marker) for that tick. A
# tick is complete once every expected peer is present.
var _tick_ready: Dictionary = {}    # int exec_tick -> Dictionary(peer_id -> true)

# Deterministic intra-tick ordering. Each command carries a per-peer arrival
# sequence so two commands from the same peer on the same tick keep a stable order
# across clients (sort key: peer_id, then seq). Seq is per exec_tick per peer.
var _peer_seq: Dictionary = {}      # int exec_tick -> Dictionary(peer_id -> int)

# Expected peers for the barrier. Snapshot at match_started; a dropped peer is
# removed so the barrier doesn't deadlock waiting on it.
var _expected_peers: Array = []

# State-hash cross-check: tick -> Dictionary(peer_id -> hash). Local hash recorded
# alongside remote ones; compared once all expected peers have reported.
var _state_hashes: Dictionary = {}  # int tick -> Dictionary(peer_id -> int)

var _net = null  # cached NetManager autoload (null in pure single-player)


func _ready() -> void:
	_net = get_node_or_null("/root/NetManager")
	if _net != null:
		# Connect against the documented NetManager contract. Guarded so a build
		# without NetManager (pure single-player smoke test) still loads clean.
		if _net.has_signal("match_started"):
			_net.match_started.connect(_on_match_started)
		if _net.has_signal("match_ended"):
			_net.match_ended.connect(_on_match_ended)
		if _net.has_signal("peer_dropped"):
			_net.peer_dropped.connect(_on_peer_dropped)


# ── Match lifecycle ──────────────────────────────────────────────────────────

func _on_match_started(_seed: int, _players: Array) -> void:
	_reset_buffers()
	confirmed_tick = 0
	_expected_peers = _net.peer_ids().duplicate()
	active = true


func _on_match_ended() -> void:
	active = false
	_reset_buffers()


func _on_peer_dropped(peer_id: int) -> void:
	# Remove from the expected set so the tick barrier doesn't wait forever on a
	# peer that's gone. A production impl would vote-pause or resync; this is the
	# documented stub — just don't hang.
	_expected_peers.erase(peer_id)
	push_warning("LockstepEngine: peer %d dropped — removed from barrier" % peer_id)


func _reset_buffers() -> void:
	_cmd_buffer.clear()
	_tick_ready.clear()
	_peer_seq.clear()
	_state_hashes.clear()
	_expected_peers.clear()


# ── Command submission ───────────────────────────────────────────────────────

# Stamp a locally-issued command with its peer + execution tick, enqueue it
# locally, and broadcast it to peers. Mirrors onto the local buffer immediately so
# the local client doesn't wait on its own loopback.
func submit(cmd) -> void:
	cmd.peer_id = _local_peer_id()
	cmd.exec_tick = confirmed_tick + INPUT_DELAY
	var d: Dictionary = cmd.to_dict()
	_enqueue(d)
	if _net != null and _net.is_active():
		rpc("_remote_command", d)


# Each tick, every peer must report SOMETHING for its scheduled exec_tick so the
# barrier can complete. If the local player issued no command this frame for the
# tick that's about to be scheduled, the engine's drive sends an explicit empty
# marker. Callers that drive ticking should ensure a marker is sent for the local
# peer for the next-needed exec_tick when no command was issued.
func send_empty_marker(exec_tick: int) -> void:
	_mark_ready(exec_tick, _local_peer_id())
	if _net != null and _net.is_active():
		rpc("_remote_tick_ready", exec_tick, _local_peer_id())


@rpc("any_peer", "call_remote", "reliable")
func _remote_command(d: Dictionary) -> void:
	_enqueue(d)


@rpc("any_peer", "call_remote", "reliable")
func _remote_tick_ready(exec_tick: int, peer_id: int) -> void:
	_mark_ready(exec_tick, peer_id)


# ── Buffer plumbing ──────────────────────────────────────────────────────────

func _enqueue(d: Dictionary) -> void:
	var exec_tick: int = int(d.get("t", -1))
	var peer_id: int = int(d.get("p", 0))
	if exec_tick < 0:
		return
	# Stamp a deterministic per-(tick,peer) sequence so repeated commands from the
	# same peer keep a stable order across all clients.
	var seq_for_tick: Dictionary = _peer_seq.get(exec_tick, {})
	var seq: int = int(seq_for_tick.get(peer_id, 0))
	seq_for_tick[peer_id] = seq + 1
	_peer_seq[exec_tick] = seq_for_tick
	d["_seq"] = seq

	var arr: Array = _cmd_buffer.get(exec_tick, [])
	arr.append(d)
	_cmd_buffer[exec_tick] = arr
	# A command counts as that peer's completion report for the tick.
	_mark_ready(exec_tick, peer_id)


func _mark_ready(exec_tick: int, peer_id: int) -> void:
	var ready_set: Dictionary = _tick_ready.get(exec_tick, {})
	ready_set[peer_id] = true
	_tick_ready[exec_tick] = ready_set


func _tick_complete(exec_tick: int) -> bool:
	# A tick is complete once every expected peer has reported. With an empty
	# expected set (degenerate / single-peer host pre-join) treat as complete.
	if _expected_peers.is_empty():
		return true
	var ready_set: Dictionary = _tick_ready.get(exec_tick, {})
	for peer_id: int in _expected_peers:
		if not ready_set.has(peer_id):
			return false
	return true


# ── Per-frame drive ──────────────────────────────────────────────────────────

# Called once per render frame from TacticalView._process when a match is active.
# Reports the local peer ready for the next-to-simulate tick (so the barrier can
# complete even when the local player issued no command this frame), then advances
# every fully-confirmed tick available. Commands issued this frame were already
# enqueued + broadcast by submit(); the empty marker here only covers the silent
# case. Sending an extra marker for a tick a command already filled is harmless
# (the ready-set is idempotent), so there is no double-report hazard.
func drive(view) -> int:
	var next_tick: int = confirmed_tick + 1
	var ready_set: Dictionary = _tick_ready.get(next_tick, {})
	if not ready_set.has(_local_peer_id()):
		send_empty_marker(next_tick)
	return try_advance(view)


# ── Tick advancement (the barrier) ───────────────────────────────────────────

# Advance as many fully-confirmed ticks as are ready, up to MAX_ADVANCES_PER_CALL.
# Stalls (returns) the moment the next tick is missing a peer's input — the local
# player keeps sending its own commands/markers regardless. Returns the number of
# ticks advanced this call (0 == stalled / waiting for players).
func try_advance(view) -> int:
	var advanced: int = 0
	var started_usec: int = Time.get_ticks_usec()
	while advanced < MAX_ADVANCES_PER_CALL:
		# Spend at most CATCHUP_BUDGET_USEC per frame on catch-up. Always allow
		# the FIRST tick through regardless — the sim must advance even when a
		# single tick already blows the budget, or a heavy match would stop
		# dead instead of merely running slow.
		if advanced > 0 and Time.get_ticks_usec() - started_usec >= CATCHUP_BUDGET_USEC:
			break
		var next_tick: int = confirmed_tick + 1
		if not _tick_complete(next_tick):
			break  # stall — waiting on a peer's input for next_tick

		# Apply this tick's commands in deterministic order, then step the sim.
		var cmds: Array = _cmd_buffer.get(next_tick, [])
		cmds.sort_custom(_cmd_order_lt)
		for d: Dictionary in cmds:
			view.apply_command_external(CommandDataScript.from_dict(d))
		view.sim_step_once()
		confirmed_tick = next_tick
		advanced += 1

		# Release this tick's buffers — they're consumed and never revisited.
		_cmd_buffer.erase(next_tick)
		_tick_ready.erase(next_tick)
		_peer_seq.erase(next_tick)

		# Periodic desync cross-check.
		if confirmed_tick % STATE_HASH_INTERVAL == 0:
			_exchange_state_hash(view, confirmed_tick)

	return advanced


# Deterministic command ordering: peer_id ascending, then per-peer arrival seq.
func _cmd_order_lt(a: Dictionary, b: Dictionary) -> bool:
	var pa: int = int(a.get("p", 0))
	var pb: int = int(b.get("p", 0))
	if pa != pb:
		return pa < pb
	return int(a.get("_seq", 0)) < int(b.get("_seq", 0))


# ── Desync guard ─────────────────────────────────────────────────────────────

func _exchange_state_hash(view, tick: int) -> void:
	var h: int = view.compute_state_hash()
	_record_state_hash(tick, _local_peer_id(), h)
	if _net != null and _net.is_active():
		rpc("_remote_state_hash", tick, _local_peer_id(), h)


@rpc("any_peer", "call_remote", "reliable")
func _remote_state_hash(tick: int, peer_id: int, h: int) -> void:
	_record_state_hash(tick, peer_id, h)


func _record_state_hash(tick: int, peer_id: int, h: int) -> void:
	var by_peer: Dictionary = _state_hashes.get(tick, {})
	by_peer[peer_id] = h
	_state_hashes[tick] = by_peer
	_check_state_hash(tick)


func _check_state_hash(tick: int) -> void:
	var by_peer: Dictionary = _state_hashes.get(tick, {})
	# Only judge once every expected peer has reported a hash for this tick.
	for peer_id: int in _expected_peers:
		if not by_peer.has(peer_id):
			return
	var reference: int = 0
	var have_ref: bool = false
	for peer_id: int in by_peer.keys():
		var h: int = int(by_peer[peer_id])
		if not have_ref:
			reference = h
			have_ref = true
		elif h != reference:
			push_error("DESYNC @ tick %d (peer %d hash %d != %d)" % [tick, peer_id, h, reference])
			_request_resync()
			break
	_state_hashes.erase(tick)


# STUB — full snapshot resync (host serializes all unit state, broadcasts it,
# clients hard-reset to it) is a documented TODO for a later pass. Do NOT
# implement full unit serialization here. See specs/multiplayer-plan.md §1.
func _request_resync() -> void:
	push_warning("LockstepEngine: resync requested — full snapshot resync is a TODO (not implemented)")


# ── Helpers ──────────────────────────────────────────────────────────────────

func _local_peer_id() -> int:
	if _net != null:
		return _net.local_peer_id
	return 0
