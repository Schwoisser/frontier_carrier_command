extends "res://tests/TestBase.gd"

# Sector transitions — TRAVEL_JUMP and the enter / leave rules of
# specs/multiplayer-plan.md §11.4 (work package 2), driven through the sector
# driver in a fake two-human campaign:
#
#   1. TRAVEL_JUMP (and sector_idx on any command) survives the wire format.
#   2. A lone human keeps the single-player in-place swap: K stays 1, the same
#      instance becomes the destination, the carrier persists, fuel is charged.
#   3. Split: one of two humans in a sector leaves for an empty neighbour —
#      K 1 → 2, its fleet lives only in the new instance, at the reciprocal
#      jump point, with its PlayerState moved and charged.
#   4. Rejoin: it comes back — K → 1, one carrier, no duplicated craft, and its
#      wings keep their roster-slot offset.
#   5. A leave that empties a sector settles it: exactly one BattleResult, with
#      the bot's live hull written back and the traveller left out, roster
#      reset, and the instance released.
#   6. The local commander's travel moves the visible instance with it.
#   7. The combined driver hash is identical across two identical runs that
#      include transitions.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")

const HUMAN := 0
const HUMAN2 := 2
const BOT_ALLY := 1_000_001
const BOT_FOE := 1_000_002
const SEED: int = 4242
const FUEL_COST: float = 0.10

# Views spawned by the driver during a test, so teardown can free them now
# rather than at the end of the frame.
var _seen_views: Array = []


func _init() -> void:
	super("SectorTransitions")


func run() -> void:
	_test_travel_jump_round_trips()
	_test_lone_human_swaps_in_place()
	_test_split_k1_to_k2()
	_test_rejoin_merges_without_duplicates()
	_test_emptying_leave_settles_once()
	_test_local_view_follows_its_carrier()
	_test_hash_deterministic_with_transitions()


# ── Helpers ─────────────────────────────────────────────────────────────────

func _seats() -> Array:
	return [
		{"peer_id": HUMAN,    "side": 0, "is_bot": false, "name": "HUMAN"},
		{"peer_id": HUMAN2,   "side": 0, "is_bot": false, "name": "WINGMATE"},
		{"peer_id": BOT_ALLY, "side": 0, "is_bot": true,  "name": "ALLY"},
		{"peer_id": BOT_FOE,  "side": 1, "is_bot": true,  "name": "FOE"},
	]


# Fresh campaign with both bots parked out of the way. `with_wingmate` puts
# HUMAN2 in the local human's sector; otherwise it is parked away too.
func _start(with_wingmate: bool) -> void:
	GameManager.local_peer_id = HUMAN
	GameManager.start_multi_commander_campaign(18, SEED, _seats())
	var here: int = int(GameManager.current_sector_idx)
	var far: int = _far_sector(here)
	GameManager.player(BOT_ALLY).current_sector_idx = far
	GameManager.player(BOT_FOE).current_sector_idx = far
	GameManager.player(HUMAN2).current_sector_idx = here if with_wingmate else far


# A sector neither `idx` nor adjacent to it.
func _far_sector(idx: int) -> int:
	var adj: Array = WarStateManager.sectors[idx].adjacent_indices
	for i in WarStateManager.sectors.size():
		if i != idx and not adj.has(i):
			return i
	return -1


# The first neighbour of `idx` holding no commander, skipping `except`.
func _empty_neighbour(idx: int, except: int = -1) -> int:
	for nb: int in WarStateManager.sectors[idx].adjacent_indices:
		if nb != except and GameManager.commanders_in_sector(nb).is_empty():
			return nb
	return -1


func _mount() -> Node:
	_seen_views.clear()
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


# Free the mounted root and every instance the driver spawned, immediately.
func _unmount(root: Node) -> void:
	var d = root._driver
	if d != null:
		for view: Node in d._instances:
			if not _seen_views.has(view):
				_seen_views.append(view)
	for view in _seen_views:
		if view == root or not is_instance_valid(view):
			continue
		if d != null:
			d._instances.erase(view)
		(view as Node)._driver = null
		if (view as Node).get_parent() != null:
			(view as Node).get_parent().remove_child(view)
		(view as Node).free()
	_seen_views.clear()
	(Engine.get_main_loop() as SceneTree).root.remove_child(root)
	root.free()


# Issue a TRAVEL_JUMP for `pid` from `view`, through the driver like a
# confirmed lockstep command, and remember any instance it spawns.
func _travel(view: Node, pid: int, dest: int) -> void:
	var cmd = CommandDataScript.travel_jump(int(view._carrier_ids.get(pid, -1)), dest)
	cmd.peer_id = pid
	cmd.sector_idx = int(view._current_sector_idx)
	var d = view._get_driver()
	d.apply_command_external(cmd)
	for inst: Node in d._instances:
		if not _seen_views.has(inst):
			_seen_views.append(inst)


func _units_of(view: Node, pid: int) -> Array:
	var out: Array = []
	for u in view._units.values():
		if u.owner_peer_id == pid and not u.ai_controlled and (u.is_carrier or u.is_wing):
			out.append(u)
	return out


func _carrier_count(view: Node, pid: int) -> int:
	var n := 0
	for u in _units_of(view, pid):
		if u.is_carrier:
			n += 1
	return n


func _wing_count(view: Node, pid: int) -> int:
	var n := 0
	for u in _units_of(view, pid):
		if u.is_wing:
			n += 1
	return n


func _step(view: Node, n: int) -> void:
	for i in n:
		view.sim_step_once()


# ── 1. Wire format ──────────────────────────────────────────────────────────

func _test_travel_jump_round_trips() -> void:
	var c = CommandDataScript.travel_jump(17, 5)
	c.peer_id = HUMAN2
	c.exec_tick = 42
	c.sector_idx = 3
	var back = CommandDataScript.from_dict(c.to_dict())
	eq("round-trip: kind", back.kind, CommandDataScript.Kind.TRAVEL_JUMP)
	eq("round-trip: carrier", back.unit_id, 17)
	eq("round-trip: destination", back.i0, 5)
	eq("round-trip: sector", back.sector_idx, 3)
	eq("round-trip: peer", back.peer_id, HUMAN2)
	eq("round-trip: tick", back.exec_tick, 42)
	var legacy: Dictionary = c.to_dict()
	legacy.erase("q")
	eq("missing sector key reads as -1", CommandDataScript.from_dict(legacy).sector_idx, -1)


# ── 2. Single-player in-place swap ──────────────────────────────────────────

func _test_lone_human_swaps_in_place() -> void:
	_start(false)
	var v := _mount()
	var here: int = int(v._current_sector_idx)
	var dest: int = _empty_neighbour(here)
	ok("precondition: an empty neighbour", dest >= 0)
	var cid: int = int(v._carrier_id)
	var fuel0: float = GameManager.fuel
	v._begin_jump(dest)
	var d = v._get_driver()
	eq("in place: still one instance", d.instance_count(), 1)
	ok("in place: the same instance is the host", d.host() == v)
	eq("in place: instance is now the destination", int(v._current_sector_idx), dest)
	eq("in place: carrier persists", int(v._carrier_id), cid)
	ok("in place: carrier alive", v.has_live_commander(HUMAN))
	approx("in place: fuel charged once", GameManager.fuel, fuel0 - FUEL_COST)
	eq("in place: campaign position moved", int(GameManager.current_sector_idx), dest)
	eq("in place: registry position moved", int(GameManager.player(HUMAN).current_sector_idx), dest)
	_unmount(v)


# ── 3. Split ────────────────────────────────────────────────────────────────

func _test_split_k1_to_k2() -> void:
	_start(true)
	var v := _mount()
	var here: int = int(v._current_sector_idx)
	var dest: int = _empty_neighbour(here)
	ok("precondition: both humans on the boot map",
		v.has_live_commander(HUMAN) and v.has_live_commander(HUMAN2))
	ok("two allies alone are no battle", not v._battle_active)
	var wings_before: int = _wing_count(v, HUMAN2)
	var fuel0: float = float(GameManager.player(HUMAN2).fuel)
	_step(v, 5)
	_travel(v, HUMAN2, dest)
	var d = v._get_driver()
	eq("split: K = 2", d.instance_count(), 2)
	var inst: Node = d.instance_for_sector(dest)
	ok("split: destination is live", inst != null)
	eq("split: traveller gone from the origin", _units_of(v, HUMAN2).size(), 0)
	ok("split: origin keeps its other human", v.has_live_commander(HUMAN))
	ok("split: origin stays the visible host", d.host() == v and not v._hidden)
	if inst != null:
		eq("split: one traveller carrier at the destination", _carrier_count(inst, HUMAN2), 1)
		eq("split: its wings came along", _wing_count(inst, HUMAN2), wings_before)
		ok("split: destination is hidden (remote traveller)", inst._hidden)
		var at: Vector2 = inst._sector_lifecycle._reciprocal_arrival(here)[0]
		var c: Object = inst._units[inst._carrier_ids[HUMAN2]]
		ok("split: arrives at the reciprocal jump point", c.position.distance_to(at) < 1.0)
		ok("split: lone traveller arms no battle", not inst._battle_active)
		eq("split: instance on the global tick", int(inst._sim_tick), int(d.tick))
	eq("split: registry position moved", int(GameManager.player(HUMAN2).current_sector_idx), dest)
	approx("split: traveller's own fuel charged", float(GameManager.player(HUMAN2).fuel),
		fuel0 - FUEL_COST)
	_step(v, 5)
	eq("split: both instances step", int(inst._sim_tick) if inst != null else -1, int(d.tick))
	_unmount(v)


# ── 4. Rejoin ───────────────────────────────────────────────────────────────

func _test_rejoin_merges_without_duplicates() -> void:
	_start(true)
	var v := _mount()
	var here: int = int(v._current_sector_idx)
	var dest: int = _empty_neighbour(here)
	var offsets: Dictionary = {}   # roster_idx -> wing_idx before the split
	for u in _units_of(v, HUMAN2):
		if u.is_wing:
			offsets[u.roster_idx] = u.wing_idx
	_travel(v, HUMAN2, dest)
	var d = v._get_driver()
	var inst: Node = d.instance_for_sector(dest)
	_step(v, 10)
	var wings_away: int = _wing_count(inst, HUMAN2) if inst != null else -1
	_travel(inst, HUMAN2, here)
	eq("rejoin: K back to 1", d.instance_count(), 1)
	ok("rejoin: emptied instance released", inst == null or inst.is_queued_for_deletion())
	eq("rejoin: exactly one traveller carrier", _carrier_count(v, HUMAN2), 1)
	eq("rejoin: no duplicated craft", _wing_count(v, HUMAN2), wings_away)
	var keys: Dictionary = {}
	var dup := false
	var slot_kept := true
	for u in _units_of(v, HUMAN2):
		if not u.is_wing:
			continue
		var k := "%d/%d" % [u.roster_idx, u.craft_idx]
		dup = dup or keys.has(k)
		keys[k] = true
		if offsets.has(u.roster_idx) and int(offsets[u.roster_idx]) != int(u.wing_idx):
			slot_kept = false
	ok("rejoin: every craft once", not dup)
	ok("rejoin: wings keep their roster-slot offset", slot_kept)
	ok("rejoin: no longer marked departed", not v._departed_owners.has(HUMAN2))
	eq("rejoin: registry position back", int(GameManager.player(HUMAN2).current_sector_idx), here)
	ok("rejoin: two allies still no battle", not v._battle_active)
	_step(v, 5)
	eq("rejoin: one carrier after stepping", _carrier_count(v, HUMAN2), 1)
	_unmount(v)


# ── 5. Emptying leave ───────────────────────────────────────────────────────

func _test_emptying_leave_settles_once() -> void:
	_start(true)
	var here: int = int(GameManager.current_sector_idx)
	var dest: int = _empty_neighbour(here)
	GameManager.player(BOT_FOE).current_sector_idx = dest
	var v := _mount()
	_travel(v, HUMAN2, dest)
	var d = v._get_driver()
	var inst: Node = d.instance_for_sector(dest)
	ok("settle: destination live", inst != null)
	if inst == null:
		_unmount(v)
		return
	ok("settle: traveller vs foe arms the battle", inst._battle_active)
	ok("settle: foe spawned there", inst.has_live_commander(BOT_FOE))
	var results: Array = []
	inst.battle_result_written.connect(func(r): results.append(r))
	(inst._units[inst._carrier_ids[BOT_FOE]] as Object).hull = 0.5
	_travel(inst, HUMAN2, here)
	eq("settle: exactly one BattleResult", results.size(), 1)
	if results.size() == 1:
		var owners: Array = []
		for co in results[0].commanders:
			owners.append(int(co.owner_id))
		ok("settle: the bot is reported", owners.has(BOT_FOE))
		ok("settle: the traveller is not re-reported", not owners.has(HUMAN2))
		eq("settle: no kill ledger re-reported", (results[0].enemy_killed_by_class as Dictionary).size(), 0)
	approx("settle: bot's live hull written back",
		float(GameManager.player(BOT_FOE).carrier_hull_pct), 0.5)
	ok("settle: roster reset", inst._battle_roster == null and not inst._battle_active)
	eq("settle: K back to 1", d.instance_count(), 1)
	ok("settle: instance freed", inst.is_queued_for_deletion())
	eq("settle: traveller rejoined the origin", _carrier_count(v, HUMAN2), 1)
	_step(v, 5)
	eq("settle: nothing further reported", results.size(), 1)
	_unmount(v)


# ── 6. Visible instance follows the local carrier ───────────────────────────

func _test_local_view_follows_its_carrier() -> void:
	_start(true)
	var v := _mount()
	var here: int = int(v._current_sector_idx)
	var dest: int = _empty_neighbour(here)
	_travel(v, HUMAN, dest)
	var d = v._get_driver()
	var inst: Node = d.instance_for_sector(dest)
	eq("local split: K = 2 (wingmate stays)", d.instance_count(), 2)
	ok("local split: destination is the host", inst != null and d.host() == inst)
	ok("local split: destination visible", inst != null and not inst._hidden and inst.visible)
	ok("local split: origin hidden", v._hidden and not v.visible)
	if inst != null:
		eq("local split: local carrier anchored there",
			int(inst._carrier_id), int(inst._carrier_ids.get(HUMAN, -2)))
	eq("local split: flat campaign position moved", int(GameManager.current_sector_idx), dest)
	# Back again: the root is live (wingmate), so the view returns to it.
	_travel(inst, HUMAN, here)
	ok("local rejoin: root is the host again", d.host() == v and not v._hidden)
	eq("local rejoin: K = 1", d.instance_count(), 1)
	eq("local rejoin: one local carrier", _carrier_count(v, HUMAN), 1)
	eq("local rejoin: local carrier anchored",
		int(v._carrier_id), int(v._carrier_ids.get(HUMAN, -2)))
	_unmount(v)


# ── 7. Determinism across transitions ───────────────────────────────────────

func _hash_run() -> Array:
	_start(true)
	var v := _mount()
	var here: int = int(v._current_sector_idx)
	var dest: int = _empty_neighbour(here)
	var d = v._get_driver()
	var out: Array = []
	_step(v, 15)
	out.append(d.compute_state_hash())
	_travel(v, HUMAN2, dest)
	_step(v, 15)
	out.append(d.compute_state_hash())
	_travel(d.instance_for_sector(dest), HUMAN2, here)
	_step(v, 15)
	out.append(d.compute_state_hash())
	out.append(d.instance_count())
	_unmount(v)
	return out


func _test_hash_deterministic_with_transitions() -> void:
	var a: Array = _hash_run()
	var b: Array = _hash_run()
	eq("hash: identical across two runs with transitions", str(a), str(b))
	ok("hash: transitions change the hash", a[0] != a[1])
