class_name SectorSimDriver
extends RefCounted

# ── Sector sim driver — one global tick over K live sectors ──────────────────
#
# Campaign multiplayer (specs/multiplayer-plan.md §11.2 / §11.3, work package 1).
# Every client simulates every LIVE sector (one holding a human carrier) in
# lockstep, one TacticalView instance per sector. This driver owns the per-tick
# order so every client agrees on it:
#
#   1. apply this tick's confirmed commands, each routed to the instance that
#      holds the issuing commander's carrier (apply_command_external),
#   2. step every instance once, in ascending sector_idx,
#   3. every StrategicConductor.STRATEGIC_TICK_INTERVAL ticks, advance ONE
#      strategic round, then let each instance pick up commanders that moved
#      into its sector (_sync_co_located_battle), again in sector order.
#   4. sector transitions (§11.4, work package 2): every TRAVEL_JUMP validated
#      this tick moves its commander, in command-apply order.
#
# It exposes the same duck-typed surface LockstepEngine already drives a view
# through (apply_command_external / sim_step_once / compute_state_hash), so the
# barrier hands the driver over in place of a view and still advances exactly
# one global tick per confirmed tick. Single-player is K = 1: the driver wraps
# the one TacticalView and the behaviour is the old _sim_step with the
# strategic round moved from the start of the tick to its end.
#
# WHO OWNS IT. The driver is a plain RefCounted shared by every instance it
# steps (each holds it in TacticalView._driver). The HOST is the instance the
# local player looks at: it is visible, takes input, and its _process pumps the
# driver (realtime accumulator in single-player, LockstepEngine.drive in a
# match). Every other instance is HIDDEN — not drawn, no input, no process, no
# sound (SoundManager.muted is held while it steps), no notifs / overlays /
# war-tick chips (TacticalView._hidden gates). Hidden instances are tree
# SIBLINGS of the host, so switching which instance is visible (work package 2)
# never has to reparent anything.
#
# DETERMINISM. Instance order, routing and the strategic gate read only
# synchronized state (each instance's _current_sector_idx, _carrier_ids, the
# command's peer_id, the global tick). Which instance is the host differs per
# client, so nothing here may branch on it for sim purposes — the one exception
# is the single-player-only overlay gate in _strategic_live(), which a
# networked match never reaches.
#
# TRANSITIONS (§11.4). A TRAVEL_JUMP command only validates and queues; the move
# runs in step 4, so every sector has stepped before units change hands. A
# commander leaving a sector is written back to its PlayerState and removed; it
# then joins the destination's running instance, or a new instance is spawned
# for it. A sector no human holds any more is settled (one BattleResult) and
# released. Single-player keeps the old in-place swap: with no other human in
# the sector and nobody live at the destination, the same instance reloads as
# the destination (TacticalView._travel_in_place).
#
# The ROOT instance (the one that created the driver) is owned by whoever
# mounted it — Main's current screen, or a test. It is never freed here: when
# its sector empties it goes dormant (hidden, not stepped) and its owner frees
# it as before, which takes every other instance with it.

const SimRand = preload("res://scripts/net/SimRandom.gd")
# Loaded lazily (not preloaded): TacticalView preloads this script, so a
# preload of the scene here would be a scene <-> script preload cycle.
const TACTICAL_SCENE_PATH: String = "res://scenes/TacticalView.tscn"

const SIM_DT: float = 1.0 / 30.0
# Spiral-of-death cap for the single-player realtime accumulator.
const MAX_REALTIME_STEPS: int = 5

# Global sim tick. Every instance's own _sim_tick tracks it (an instance spawned
# mid-run starts at the current value), so SimRandom keys and the strategic
# cadence agree across sectors.
var tick: int = 0

var _host: Node = null
var _root: Node = null
var _instances: Array = []   # live instances; this order is NOT the step order
# Per-instance identity for the step-order tie-break, stamped at creation by
# _register. Held as node metadata rather than a TacticalView field so the
# driver owns its own bookkeeping.
#   _META_BIRTH_SECTOR — the sector the instance was CREATED for. This is the
#     one label that names the SAME instance on every client (see
#     _sector_order_lt); a position in _instances is not, and neither is a bare
#     creation counter.
#   _META_SEQ — this driver's monotonic creation counter. Last-resort tie-break
#     for two instances born in the same sector.
const _META_BIRTH_SECTOR := "sim_birth_sector"
const _META_SEQ := "sim_instance_seq"
var _next_seq: int = 0
var _accum: float = 0.0
# Travels validated this tick, in command-apply order: {view, pid, dest}.
var _transitions: Array = []


func _init(host: Node) -> void:
	_host = host
	_root = host
	tick = int(host._sim_tick)
	_register(host, int(host._current_sector_idx))


func host() -> Node:
	return _host


func instance_count() -> int:
	return _instances.size()


# Live instances in the global step order: ascending sector_idx. Read live off
# each instance rather than cached, because single-player travel swaps a
# sector in place (_load_sector) without telling the driver.
func instances_in_order() -> Array:
	var ordered: Array = _instances.duplicate()
	ordered.sort_custom(_sector_order_lt)
	return ordered


func instance_for_sector(sector_idx: int) -> Node:
	for view: Node in _instances:
		if int(view._current_sector_idx) == sector_idx:
			return view
	return null


# Create a second (third, …) live sector as a HIDDEN instance next to the host.
# `spec` (a BattleSpec) seeds the commanders to spawn, exactly as the
# co-located battle does on boot; with no spec the instance boots like a
# fresh sector load. The new instance starts on the current global tick.
#
# _travel calls this when a human enters a sector nobody holds, always with a
# spec (StrategicConductor.build_sector_spec) so every commander there spawns.
func spawn_instance(sector_idx: int, spec = null) -> Node:
	if instance_for_sector(sector_idx) != null:
		push_error("SectorSimDriver: sector %d is already live" % sector_idx)
		return null
	var parent: Node = _host.get_parent()
	if parent == null:
		push_error("SectorSimDriver: host is not in the tree")
		return null
	var packed: PackedScene = load(TACTICAL_SCENE_PATH) as PackedScene
	var view: Node = packed.instantiate()
	view._driver = self
	view._host_sector_idx = sector_idx
	view._sim_tick = tick
	view.set_hidden_instance(true)
	if spec != null:
		view.begin_battle(spec)   # before _ready, so _spawn_all consumes it
	var was_muted: bool = SoundManager.muted
	SoundManager.muted = true
	parent.add_child(view)
	SoundManager.muted = was_muted
	# Entering the tree re-enables both (_process / _input are overridden, and
	# _ready ends with set_process_input(true)). A hidden instance must neither
	# pump the driver nor take input, so switch them off after the fact.
	view.set_process(false)
	view.set_process_input(false)
	_register(view, sector_idx)
	return view


# Put an externally-created instance into the step order with the same identity
# stamp spawn_instance gives one. Nothing in the driver creates instances
# outside spawn_instance today — this is the seam a test drives it with
# stand-ins through, and the entry point any future creation path must use so
# the step order stays client-independent.
func add_instance(view: Node) -> void:
	if view == null:
		return
	_register(view, int(view._current_sector_idx))


# Drop an instance from the step order without freeing it (the caller owns
# teardown). The host cannot be removed — it pumps the driver.
func remove_instance(view: Node) -> void:
	if view == _host:
		return
	_instances.erase(view)


# TacticalView NOTIFICATION_PREDELETE hook. A hidden instance just leaves the
# order; the root or the host going away (scene swap, test unmount) takes every
# other instance with it, since nothing else would ever step or free them.
func on_instance_deleted(view: Node) -> void:
	_instances.erase(view)
	if view != _host and view != _root:
		return
	var others: Array = _instances.duplicate()
	if _root != null and _root != view and not others.has(_root):
		others.append(_root)
	for other: Node in others:
		if is_instance_valid(other) and other != _root:
			other._driver = null
			other.queue_free()
	if _root != null and _root != view and is_instance_valid(_root):
		_root._driver = null
	_instances.clear()
	_host = null
	_root = null


# Make `view` the instance this client looks at (§11.4: the local view follows
# its own carrier). The old host goes hidden and stops pumping / taking input;
# the new one takes over the pump only if the old one was pumping (tests drive
# the driver by hand with process off). Local-only — which instance is visible
# never feeds the sim.
func set_visible_instance(view: Node) -> void:
	if view == null or view == _host:
		return
	var pumping: bool = _host != null and is_instance_valid(_host) and _host.is_processing()
	if _host != null and is_instance_valid(_host):
		_host.set_hidden_instance(true)
		_host.set_process(false)
		_host.set_process_input(false)
	_host = view
	view.set_hidden_instance(false)
	view.set_process(pumping)
	view.set_process_input(true)
	view.focus_local_carrier()


# Single-player frame pump: fixed-timestep accumulator, whole SIM_DT steps,
# capped per frame and dropping the excess on a long hitch (byte-for-byte the
# accumulator TacticalView._process ran before the driver existed).
func advance_realtime(delta: float) -> void:
	_accum += delta
	var steps: int = 0
	while _accum >= SIM_DT and steps < MAX_REALTIME_STEPS:
		_accum -= SIM_DT
		steps += 1
		sim_step_once()
	if _accum >= SIM_DT:
		_accum = 0.0


# ── LockstepEngine surface (duck-typed, same as a TacticalView) ──────────────

# Route one confirmed command to the instance that holds the issuing
# commander's carrier. K = 1 always routes to the lone instance, exactly as
# before. With K > 1 a command whose commander has no carrier in any live
# sector is dropped — the same answer on every client, since _carrier_ids and
# peer_id are both synchronized.
func apply_command_external(cmd) -> void:
	var view: Node = _route(cmd)
	if view != null:
		_run_feedback_safe(view, Callable(view, "apply_command_external").bind(cmd))


# One global tick: every instance in sector order, then the strategic round,
# then this tick's sector transitions.
func sim_step_once() -> void:
	tick += 1
	var ordered: Array = instances_in_order()
	for view: Node in ordered:
		_run_feedback_safe(view, Callable(view, "_sim_step"))
	if _strategic_live() and tick % StrategicConductor.STRATEGIC_TICK_INTERVAL == 0:
		StrategicConductor.advance_strategic_round(1, "realtime")
		# A bot commander may have just moved into a live sector.
		for view: Node in ordered:
			_run_feedback_safe(view, Callable(view, "_sync_co_located_battle"))
	process_transitions()


# ── Sector transitions (§11.4, work package 2) ───────────────────────────────

# Queue commander `pid` (carrier in `view`) to travel to sector `dest`. Called by
# TacticalView._apply_command on a validated TRAVEL_JUMP. Under lockstep the move
# runs at the end of the current global tick; without it (single-player, tests)
# there is no tick barrier to wait for, so it runs now — the jump lands on the
# click exactly as the old local _begin_jump did.
func queue_travel(view: Node, pid: int, dest: int) -> void:
	_transitions.append({"view": view, "pid": pid, "dest": dest})
	if not LockstepEngine.active:
		process_transitions()


# Run every queued travel in queue order (= command-apply order, identical on
# every client).
func process_transitions() -> void:
	while not _transitions.is_empty():
		var t: Dictionary = _transitions.pop_front()
		_travel(t["view"] as Node, int(t["pid"]), int(t["dest"]))


# The strategic hash folded with every live instance's state hash in sector
# order (§11.3). The strategic part is folded only while the strategic layer is
# part of this sim — the same gate as the round itself — so a v1 skirmish
# (strategic layer off) never reports a desync over leftover campaign state.
func compute_state_hash() -> int:
	var h: int = 0
	if _strategic_live():
		h = StrategicConductor.compute_strategic_hash()
	for view: Node in instances_in_order():
		h = SimRand.mix([h, int(view._current_sector_idx), int(view.compute_state_hash())])
	return h


# ── Internals ────────────────────────────────────────────────────────────────

# One commander's move. Every decision reads synchronized state only (which
# instances are live, who holds a carrier where); the one client-local branch —
# switching the visible instance when the traveller is the local commander —
# never feeds the sim.
func _travel(src: Node, pid: int, dest: int) -> void:
	if src == null or not is_instance_valid(src) or not _instances.has(src):
		return
	var origin: int = int(src._current_sector_idx)
	if dest == origin or not bool(src.has_live_commander(pid)):
		return
	var dest_view: Node = instance_for_sector(dest)
	if dest_view == null and not bool(src.has_other_human(pid)):
		# Nobody else needs this sector and nobody is live at the destination:
		# reload this instance as the destination (single-player travel).
		_run_feedback_safe(src, Callable(src, "_travel_in_place").bind(pid, dest))
		return
	_run_feedback_safe(src, Callable(src, "depart_commander").bind(pid, dest))
	if dest_view != null:
		_run_feedback_safe(dest_view, Callable(dest_view, "admit_traveler").bind(pid, origin))
	else:
		dest_view = spawn_instance(dest, StrategicConductor.build_sector_spec(dest))
		if dest_view != null:
			_run_feedback_safe(dest_view, Callable(dest_view, "place_traveler").bind(pid, origin))
	if dest_view != null and pid == int(GameManager.local_peer_id):
		set_visible_instance(dest_view)
	if not bool(src.has_human_commander()):
		_release_instance(src)


# Settle a sector no human holds any more and take it out of the sim: one
# BattleResult for the commanders still on its map (bots hand the fight on to
# the strategic layer, whose next round resolves them via AbstractCombat), then
# it leaves the step order. Freed, unless it is the root (see the header).
func _release_instance(view: Node) -> void:
	_run_feedback_safe(view, Callable(view, "settle_and_release"))
	_instances.erase(view)
	if view == _host:
		# The local commander holds no carrier here (else it would not be
		# released). It leaves the step order like on every other client, but
		# stays visible and keeps pumping the driver until the local view moves.
		return
	view.set_hidden_instance(true)
	view.set_process(false)
	view.set_process_input(false)
	if view != _root:
		view._driver = null
		view.queue_free()


func _route(cmd) -> Node:
	var sector: int = int(cmd.sector_idx)
	if sector >= 0:
		# Explicit sector (stamped by submit_command): only that instance, and a
		# command for a sector that is no longer live is dropped.
		return instance_for_sector(sector)
	if _instances.size() == 1:
		return _instances[0]
	var pid: int = int(cmd.peer_id)
	for view: Node in instances_in_order():
		if (view._carrier_ids as Dictionary).has(pid):
			return view
	return null


# Strategic clock gate. In a networked match it is a pure function of the match
# kind — on for a CAMPAIGN, off for a SKIRMISH (no strategic layer) — and never
# reads client-local state (§11.9 hazard 6): overlays do not pause a match, and
# whether this client has one open differs per peer. Single-player keeps the
# overlay check: an open overlay stops the realtime pump there anyway, and the
# clock must not run under the strategic map.
func _strategic_live() -> bool:
	if NetManager.is_active():
		return NetManager.is_campaign()
	return _host == null or not _host._overlay_active()


# Run a command / step-phase call on `view`, holding SoundManager muted when it is
# hidden so nothing it does is heard on this client.
func _run_feedback_safe(view: Node, fn: Callable) -> void:
	if not bool(view._hidden):
		fn.call()
		return
	var was_muted: bool = SoundManager.muted
	SoundManager.muted = true
	fn.call()
	SoundManager.muted = was_muted


# Append `view` to the step order and stamp its creation identity. EVERY
# creation path goes through here (the root in _init, spawn_instance,
# add_instance) so no instance can reach the comparator unlabelled.
func _register(view: Node, birth_sector: int) -> void:
	if view == null:
		return
	if not view.has_meta(_META_SEQ):
		view.set_meta(_META_SEQ, _next_seq)
		_next_seq += 1
	if not view.has_meta(_META_BIRTH_SECTOR):
		view.set_meta(_META_BIRTH_SECTOR, birth_sector)
	if not _instances.has(view):
		_instances.append(view)


func _birth_sector(view: Node) -> int:
	return int(view.get_meta(_META_BIRTH_SECTOR, view._current_sector_idx))


func _instance_seq(view: Node) -> int:
	return int(view.get_meta(_META_SEQ, 0))


# The global step order: ascending LIVE sector_idx, ties broken on the
# instance's creation identity.
#
# The tie-break must never read a position in _instances. The ROOT instance is
# whichever sector the LOCAL commander sits in — TacticalView._boot_campaign_instances
# spawns the rest in ascending sector order AFTER it — so both insertion order
# and a bare creation counter label a DIFFERENT sector on every client, which is
# exactly the per-client step order this order exists to prevent. The birth
# sector does not: the instance simulating sector 7 was born at 7 on every
# client. Ties there (an instance retargeted in place by _travel_in_place and a
# later instance born into its old sector) fall through to the monotonic
# counter.
#
# In steady state the tie never fires — one live instance per sector — but
# process_transitions() and _load_sector can leave a transient duplicate, and
# Array.sort_custom is an unstable introsort.
func _sector_order_lt(a: Node, b: Node) -> bool:
	var sa: int = int(a._current_sector_idx)
	var sb: int = int(b._current_sector_idx)
	if sa != sb:
		return sa < sb
	var ba: int = _birth_sector(a)
	var bb: int = _birth_sector(b)
	if ba != bb:
		return ba < bb
	return _instance_seq(a) < _instance_seq(b)
