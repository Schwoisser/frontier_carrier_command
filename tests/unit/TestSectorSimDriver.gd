extends "res://tests/TestBase.gd"

# Sector sim driver — the multi-instance host of campaign multiplayer
# (specs/multiplayer-plan.md §11.2 / §11.3, work package 1).
#
#   1. K = 1: the driver wraps the lone view; one global tick == one view tick.
#   2. K live instances step in ASCENDING sector_idx, whatever order they were
#      added in (spy instances record the call order).
#   3. The strategic round fires exactly once per STRATEGIC_TICK_INTERVAL, for
#      K = 1 and K = 3 alike, and the co-location sync runs once per instance.
#   4. Commands route to the instance holding the issuing commander's carrier.
#   5. Two REAL instances (host + a hidden bot-vs-bot sector): the combined
#      hash is identical across two identical runs, and moves when either
#      instance's state moves.
#   6. The tie-break two instances claiming the SAME sector fall back on is
#      client-independent: it reads their birth sector, never their position in
#      _instances (the root instance is the LOCAL commander's sector, so that
#      position labels a different sector on every client).
#   7. A hidden instance is silent: a command that makes its anchor carrier
#      jump queues no sound, sets no notif, and leaves the host's camera alone
#      (positive control: the same command on a VISIBLE instance does all
#      three). Across a full strategic interval it gets no war-tick chips while
#      the host does — and the war advanced exactly once with K = 2.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const BattleSpecScript = preload("res://scripts/net/BattleSpec.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const DriverScript = preload("res://scripts/sim/SectorSimDriver.gd")

const HUMAN := 0
const BOT_ALLY := 1_000_001
const BOT_FOE := 1_000_002
const SEED: int = 4242
const HASH_TICKS: int = 90
const HASH_CHECKPOINTS: Array[int] = [1, 30, 90]


# Duck-typed stand-in for a TacticalView: just the surface the driver touches.
# Records every step / sync / command into a log shared across spies, so call
# ORDER across instances is observable.
class SpySector extends Node:
	var _current_sector_idx: int = 0
	var _hidden: bool = false
	var _sim_tick: int = 0
	var _carrier_ids: Dictionary = {}
	var hash_value: int = 0
	var calls: Array = []

	func _init(sector_idx: int, shared_log: Array) -> void:
		_current_sector_idx = sector_idx
		calls = shared_log

	func _sim_step() -> void:
		_sim_tick += 1
		calls.append(["step", _current_sector_idx])

	func _sync_co_located_battle() -> void:
		calls.append(["sync", _current_sector_idx])

	func _overlay_active() -> bool:
		return false

	func apply_command_external(cmd) -> void:
		calls.append(["cmd", _current_sector_idx, int(cmd.peer_id)])

	func compute_state_hash() -> int:
		return hash_value


func _init() -> void:
	super("SectorSimDriver")


func run() -> void:
	_test_k1_wraps_host()
	_test_steps_in_sector_order()
	_test_strategic_round_once_per_interval()
	_test_command_routing()
	_test_step_order_independent_of_insertion()
	_test_combined_hash_deterministic()
	_test_combined_hash_tracks_each_instance()
	_test_hidden_instance_is_silent()
	_test_hidden_instance_over_strategic_round()


# ── Helpers ─────────────────────────────────────────────────────────────────

func _seats() -> Array:
	return [
		{"peer_id": HUMAN,    "side": 0, "is_bot": false, "name": "HUMAN"},
		{"peer_id": BOT_ALLY, "side": 0, "is_bot": true,  "name": "ALLY"},
		{"peer_id": BOT_FOE,  "side": 1, "is_bot": true,  "name": "FOE"},
	]


# A sector other than the human's with no commander in it.
func _free_sector() -> int:
	var here: int = int(GameManager.current_sector_idx)
	for i in WarStateManager.sectors.size():
		if i != here and GameManager.commanders_in_sector(i).is_empty():
			return i
	return -1


func _start_campaign() -> void:
	GameManager.local_peer_id = HUMAN
	GameManager.start_multi_commander_campaign(18, SEED, _seats())


# Mount the human's view (process off — the test steps it). It becomes the
# driver's host the first time a driver is asked for.
func _mount_host() -> Node:
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


# Bot-vs-bot BattleSpec for `sector` — the second live sector's commanders.
func _bot_spec(sector: int) -> Object:
	var spec = BattleSpecScript.new()
	spec.sector_idx = sector
	spec.match_seed = SEED
	for pid: int in [BOT_ALLY, BOT_FOE]:
		var cs = BattleSpecScript.CommanderSpec.new()
		cs.owner_id = pid
		cs.team = 0 if pid == BOT_ALLY else 1
		cs.is_bot = true
		cs.is_local_human = false
		spec.commanders.append(cs)
	return spec


# Fresh campaign, both bots parked together in a sector away from the human (so
# the human's own sector stays solo), host mounted, and that bot sector spawned
# as a second, hidden live instance. Returns [host, hidden] (hidden null on
# failure).
func _mount_pair() -> Array:
	_start_campaign()
	var sector: int = _free_sector()
	if sector >= 0:
		GameManager.player(BOT_ALLY).current_sector_idx = sector
		GameManager.player(BOT_FOE).current_sector_idx = sector
	var host := _mount_host()
	var hidden: Node = null
	if sector >= 0:
		hidden = host._get_driver().spawn_instance(sector, _bot_spec(sector))
	return [host, hidden]


func _unmount(v: Node) -> void:
	if v._driver != null:
		for other: Node in v._driver._instances.duplicate():
			if other != v:
				_free_hidden(v, other)
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _free_hidden(host: Node, hidden: Node) -> void:
	if hidden == null:
		return
	host._get_driver().remove_instance(hidden)
	hidden._driver = null
	hidden.get_parent().remove_child(hidden)
	hidden.free()


func _spy_driver(log: Array, sectors: Array) -> Array:
	var spies: Array = []
	for s: int in sectors:
		spies.append(SpySector.new(s, log))
	var d = DriverScript.new(spies[0])
	for i in range(1, spies.size()):
		d.add_instance(spies[i])    # stamps the creation identity, as spawn_instance does
	return [d, spies]


func _free_spies(spies: Array) -> void:
	for s: Node in spies:
		s.free()


func _first_unit(v: Node) -> Object:
	var ids: Array = v._units.keys()
	ids.sort()
	return v._units[ids[0]] if not ids.is_empty() else null


# ── 1. K = 1 ────────────────────────────────────────────────────────────────

func _test_k1_wraps_host() -> void:
	_start_campaign()
	var v := _mount_host()
	var d = v._get_driver()
	eq("K=1: one instance", d.instance_count(), 1)
	ok("K=1: the view is the host", d.host() == v)
	ok("K=1: host is visible", v.visible and not v._hidden)
	v.sim_step_once()
	v.sim_step_once()
	eq("K=1: view tick follows the global tick", v._sim_tick, 2)
	eq("K=1: driver tick", d.tick, 2)
	_unmount(v)


# ── 2. Sector order ─────────────────────────────────────────────────────────

func _test_steps_in_sector_order() -> void:
	var log: Array = []
	var built := _spy_driver(log, [9, 14, 3])   # host first, then out of order
	var d = built[0]
	d.sim_step_once()
	eq("instances step in ascending sector_idx",
		log, [["step", 3], ["step", 9], ["step", 14]])
	log.clear()
	# Single-player travel retargets an instance in place; order follows it.
	(built[1][1] as SpySector)._current_sector_idx = 1
	d.sim_step_once()
	eq("order re-reads the live sector", log, [["step", 1], ["step", 3], ["step", 9]])
	_free_spies(built[1])

	# Real instances: both advance one tick per global tick, in sector order.
	var pair := _mount_pair()
	var host: Node = pair[0]
	var hidden: Node = pair[1]
	ok("second instance spawned", hidden != null)
	if hidden != null:
		var d2 = host._get_driver()
		eq("K=2: two instances", d2.instance_count(), 2)
		ok("spawned instance is hidden", hidden._hidden and not hidden.visible)
		ok("hidden instance takes no input", not hidden.is_processing_input())
		ok("hidden instance has no process", not hidden.is_processing())
		ok("hidden instance boots its own sector",
			hidden._current_sector_idx != host._current_sector_idx)
		var ordered: Array = d2.instances_in_order()
		ok("instances_in_order ascends",
			int(ordered[0]._current_sector_idx) < int(ordered[1]._current_sector_idx))
		var start: int = int(hidden._sim_tick)
		for i in 5:
			host.sim_step_once()
		eq("hidden instance stepped once per global tick", hidden._sim_tick - start, 5)
		eq("host stepped once per global tick", host._sim_tick, 5)
	_unmount(host)


# ── 3. Strategic cadence ────────────────────────────────────────────────────

func _count_realtime_rounds(sectors: Array, ticks: int) -> Array:
	var rounds: Array = [0]
	var on_war := func(_n: int, reason: String) -> void:
		if reason == "realtime":
			rounds[0] += 1
	WarStateManager.war_advanced.connect(on_war)
	var log: Array = []
	var built := _spy_driver(log, sectors)
	for i in ticks:
		built[0].sim_step_once()
	WarStateManager.war_advanced.disconnect(on_war)
	var syncs: int = 0
	for entry: Array in log:
		if entry[0] == "sync":
			syncs += 1
	_free_spies(built[1])
	return [rounds[0], syncs]


func _test_strategic_round_once_per_interval() -> void:
	_start_campaign()
	var interval: int = StrategicConductor.STRATEGIC_TICK_INTERVAL
	var k1 := _count_realtime_rounds([5], interval * 2)
	var k3 := _count_realtime_rounds([5, 2, 11], interval * 2)
	eq("K=1: one strategic round per interval", k1[0], 2)
	eq("K=3: still one strategic round per interval", k3[0], 2)
	eq("K=1: co-location sync once per round", k1[1], 2)
	eq("K=3: co-location sync once per instance per round", k3[1], 6)
	var short := _count_realtime_rounds([5, 2], interval - 1)
	eq("no strategic round before the interval", short[0], 0)


# ── 4. Command routing ──────────────────────────────────────────────────────

func _test_command_routing() -> void:
	var log: Array = []
	var built := _spy_driver(log, [4, 8])
	var spies: Array = built[1]
	(spies[0] as SpySector)._carrier_ids = {HUMAN: 0}
	(spies[1] as SpySector)._carrier_ids = {BOT_FOE: 0}
	var d = built[0]
	var cmd = CommandDataScript.set_order(0, 1)
	cmd.peer_id = BOT_FOE
	d.apply_command_external(cmd)
	var cmd2 = CommandDataScript.set_order(0, 1)
	cmd2.peer_id = HUMAN
	d.apply_command_external(cmd2)
	var stray = CommandDataScript.set_order(0, 1)
	stray.peer_id = 77
	d.apply_command_external(stray)
	eq("commands reach the commander's sector, strays dropped",
		log, [["cmd", 8, BOT_FOE], ["cmd", 4, HUMAN]])
	_free_spies(spies)

	log = []
	built = _spy_driver(log, [4])
	var lone = CommandDataScript.set_order(0, 1)
	lone.peer_id = 77
	built[0].apply_command_external(lone)
	eq("K=1 routes every command to the lone instance", log, [["cmd", 4, 77]])
	_free_spies(built[1])


# ── 6. Step order never depends on insertion order ──────────────────────────

# Build a driver whose ROOT was born in `first_born` and whose second instance
# was born in `second_born`, then retarget BOTH onto `shared` so the sector keys
# TIE and only the tie-break decides. Returns the resulting step order as the
# instances' birth sectors.
func _tie_order(first_born: int, second_born: int, shared: int) -> Array:
	var log: Array = []
	var root := SpySector.new(first_born, log)
	var other := SpySector.new(second_born, log)
	var d = DriverScript.new(root)
	d.add_instance(other)
	root._current_sector_idx = shared
	other._current_sector_idx = shared
	var births: Array = []
	for v: Node in d.instances_in_order():
		births.append(int(v.get_meta(DriverScript._META_BIRTH_SECTOR, -1)))
	root.free()
	other.free()
	return births


# process_transitions() / _load_sector can leave two instances on the same
# _current_sector_idx for a tick, and Array.sort_custom is an UNSTABLE introsort
# — so the tie-break runs for real, and whatever it reads decides the order
# sim_step_once() steps the sim in. It must therefore read synchronized state.
# Insertion order is not: every client's root instance is its own commander's
# sector, so the same two instances are added in opposite orders on two clients.
func _test_step_order_independent_of_insertion() -> void:
	var client_a := _tie_order(5, 7, 5)   # root born at 5, the other at 7
	var client_b := _tie_order(7, 5, 5)   # the mirrored client: root born at 7
	eq("tie-break ignores which instance was inserted first", client_a, client_b)
	eq("tied instances step in birth-sector order", client_a, [5, 7])

	# Every creation path stamps the identity — the root (driver _init) and a
	# spawn_instance'd hidden sector alike.
	var pair := _mount_pair()
	var host: Node = pair[0]
	var hidden: Node = pair[1]
	if hidden == null:
		ok("pair mounted", false)
		_unmount(host)
		return
	eq("root instance is stamped with its birth sector",
		int(host.get_meta(DriverScript._META_BIRTH_SECTOR, -1)),
		int(host._current_sector_idx))
	eq("spawned instance is stamped with its birth sector",
		int(hidden.get_meta(DriverScript._META_BIRTH_SECTOR, -1)),
		int(hidden._current_sector_idx))
	ok("creation ids are distinct",
		int(host.get_meta(DriverScript._META_SEQ, -1))
			!= int(hidden.get_meta(DriverScript._META_SEQ, -1)))
	_unmount(host)


# ── 7. Combined hash ────────────────────────────────────────────────────────

func _hash_run() -> Array:
	var pair := _mount_pair()
	var host: Node = pair[0]
	var hidden: Node = pair[1]
	var hashes: Array = []
	if hidden == null:
		_unmount(host)
		return hashes
	var d = host._get_driver()
	var ally_carrier: int = int(hidden._carrier_ids.get(BOT_ALLY, -1))
	for t in range(1, HASH_TICKS + 1):
		if t == 10:
			# A command routed into the HIDDEN sector, so the run exercises routing.
			var jump = CommandDataScript.carrier_jump(ally_carrier, Vector2(9000, 6000))
			jump.peer_id = BOT_ALLY
			d.apply_command_external(jump)
		d.sim_step_once()
		if HASH_CHECKPOINTS.has(t):
			hashes.append(d.compute_state_hash())
	hashes.append(hidden.compute_state_hash())
	_unmount(host)
	return hashes


func _test_combined_hash_deterministic() -> void:
	var a := _hash_run()
	var b := _hash_run()
	eq("combined hash: checkpoint count", a.size(), HASH_CHECKPOINTS.size() + 1)
	eq("combined hash identical across identical runs", a, b)
	if a.size() >= 2:
		ok("combined hash advances with the sim", a[0] != a[HASH_CHECKPOINTS.size() - 1])


func _test_combined_hash_tracks_each_instance() -> void:
	var pair := _mount_pair()
	var host: Node = pair[0]
	var hidden: Node = pair[1]
	if hidden == null:
		ok("pair mounted", false)
		_unmount(host)
		return
	var d = host._get_driver()
	d.sim_step_once()
	var base: int = d.compute_state_hash()
	eq("combined hash is stable without a step", d.compute_state_hash(), base)
	for v: Node in [hidden, host]:
		var u = _first_unit(v)
		var was: Vector2 = u.position
		u.position = was + Vector2(50, 0)
		ok("combined hash moves when the %s instance moves" \
			% ("hidden" if v == hidden else "host"), d.compute_state_hash() != base)
		u.position = was
	eq("combined hash restored", d.compute_state_hash(), base)
	# Removing a live sector changes the hash too — it is part of the state.
	d.remove_instance(hidden)
	ok("combined hash covers the instance set", d.compute_state_hash() != base)
	_free_hidden(host, hidden)
	_unmount(host)


# ── 8. Hidden instance is silent ────────────────────────────────────────────

# Make the hidden instance's anchor carrier (the ALLY bot — bot-only rosters
# anchor _carrier_id on the first friendly carrier) start an in-system jump via
# the routed command path. On a visible instance this notifies + plays a tone.
func _jump_feedback(host: Node, inst: Node) -> Dictionary:
	SoundManager._queue.clear()
	inst._notif_msg = ""
	var host_cam: Vector2 = host.cam_pos
	var cmd = CommandDataScript.carrier_jump(inst._carrier_id,
		inst._units[inst._carrier_id].position + Vector2(3000, 0))
	cmd.peer_id = BOT_ALLY
	host._get_driver().apply_command_external(cmd)
	return {
		"sounds": SoundManager._queue.size(),
		"notif": String(inst._notif_msg),
		"host_cam_moved": host.cam_pos != host_cam,
		"charging": float(inst._units[inst._carrier_id].insys_jump_remaining) > 0.0,
	}


func _test_hidden_instance_is_silent() -> void:
	var pair := _mount_pair()
	var host: Node = pair[0]
	var hidden: Node = pair[1]
	if hidden == null:
		ok("pair mounted", false)
		_unmount(host)
		return
	eq("anchor carrier is the ally bot's", hidden._carrier_id,
		int(hidden._carrier_ids.get(BOT_ALLY, -2)))
	var quiet := _jump_feedback(host, hidden)
	ok("hidden: the command still ran (jump charging)", bool(quiet["charging"]))
	eq("hidden: no sound queued", quiet["sounds"], 0)
	eq("hidden: no notif", quiet["notif"], "")
	ok("hidden: host camera untouched", not bool(quiet["host_cam_moved"]))
	ok("hidden: mute released afterwards", not SoundManager.muted)
	# Overlays: a hidden instance never mounts one (its CanvasLayer would draw
	# over the visible sector).
	hidden.open_overlay(hidden.OverlayKind.DEBRIEF, Node.new())
	ok("hidden: no overlay opened", not hidden._overlay_active())

	# Positive control: the same feedback on a VISIBLE instance is observable,
	# so the zeros above are not a blind proxy.
	_free_hidden(host, hidden)
	_unmount(host)
	pair = _mount_pair()
	host = pair[0]
	hidden = pair[1]
	hidden.set_hidden_instance(false)
	var loud := _jump_feedback(host, hidden)
	ok("visible control: sound queued", int(loud["sounds"]) > 0)
	ok("visible control: notif set", String(loud["notif"]) != "")
	SoundManager._queue.clear()
	_unmount(host)


func _test_hidden_instance_over_strategic_round() -> void:
	var pair := _mount_pair()
	var host: Node = pair[0]
	var hidden: Node = pair[1]
	if hidden == null:
		ok("pair mounted", false)
		_unmount(host)
		return
	var rounds: Array = [0]
	var on_war := func(_n: int, reason: String) -> void:
		if reason == "realtime":
			rounds[0] += 1
	WarStateManager.war_advanced.connect(on_war)
	host._wartick_chips.clear()
	hidden._notif_msg = ""
	var interval: int = StrategicConductor.STRATEGIC_TICK_INTERVAL
	var d = host._get_driver()
	while d.tick < interval:
		d.sim_step_once()
	WarStateManager.war_advanced.disconnect(on_war)
	eq("K=2 real: exactly one strategic round per interval", rounds[0], 1)
	ok("host shows the war-tick chips", not host._wartick_chips.is_empty())
	ok("hidden shows no war-tick chips", hidden._wartick_chips.is_empty())
	eq("hidden raised no notif over a whole interval", hidden._notif_msg, "")
	ok("hidden mounted no overlay", not hidden._overlay_active())
	SoundManager._queue.clear()
	_unmount(host)
