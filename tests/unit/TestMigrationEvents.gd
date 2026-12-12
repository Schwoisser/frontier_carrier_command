extends "res://tests/TestBase.gd"

# M5 — migration_events bookkeeping over the fleet-migration pass.
# Verifies the per-tick formation log is populated deterministically for a fixed
# topology, cleared (not accumulated) each tick, and that size_class escalates
# with sustained flow. Pure observation over migration that already happens.
#
# The migration RULES live in scripts/sim/FleetMigration.gd (pure + static);
# WarStateManager only owns the containers and keeps thin wrappers
# (_migrate_to_front / _decay_migration_flow / top_migration_formations). The
# first four tests drive the wrappers (the war state's view); the last five
# drive the module DIRECTLY, with no autoload instance anywhere, which is what
# pins the decoupling.

# Preloaded under a distinct const name so the global class_name is not shadowed.
const Migration = preload("res://scripts/sim/FleetMigration.gd")


func _init() -> void:
	super("MigrationEvents")


func run() -> void:
	_test_populated_deterministically()
	_test_cleared_each_tick()
	_test_size_class_escalates_with_sustained_flow()
	_test_top_formations_sorted_and_capped()
	_test_module_runs_without_the_autoload()
	_test_wrapper_matches_direct_module_call()
	_test_size_class_thresholds()
	_test_decay_flow_drops_faded_edges()
	_test_top_formations_tiebreaks_on_flow()


# A FRIENDLY donor (sector 0) with frigates + a destroyer, adjacent to a
# CONTESTED target (sector 1). _migrate_to_front sends one frigate (contested
# priority) and one capital (contested priority) along edge 0 → 1 each tick.
func _make_wsm() -> Node:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
	wsm.sectors = _make_sectors()
	return wsm


# The same two-sector topology as a bare Array[SectorData] — no autoload, no
# Node. FleetMigration takes this directly, which is the point of the module.
func _make_sectors() -> Array:
	var donor := SectorData.new()
	donor.control = SectorData.SectorControl.FRIENDLY
	donor.strategic_value = 5
	donor.friendly_fleet = {
		"frigates": 20, "destroyers": 8, "cruisers": 4,
		"support_carriers": 0, "carriers": 0,
	}
	donor.adjacent_indices = [1] as Array[int]
	donor.recompute_strength()

	var target := SectorData.new()
	target.control = SectorData.SectorControl.CONTESTED
	target.strategic_value = 5
	target.friendly_fleet = {
		"frigates": 1, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0,
	}
	target.enemy_fleet = {
		"frigates": 1, "destroyers": 0, "cruisers": 0,
		"support_carriers": 0, "carriers": 0,
	}
	target.adjacent_indices = [0] as Array[int]
	target.recompute_strength()

	return [donor, target]


func _test_populated_deterministically() -> void:
	# Two independent instances, same topology → identical migration_events.
	var a := _make_wsm()
	var b := _make_wsm()
	a._migrate_to_front()
	b._migrate_to_front()

	ok("migration_events populated after a migration pass", a.migration_events.size() > 0)
	eq("same topology yields same event count",
		a.migration_events.size(), b.migration_events.size())

	# Find the 0 → 1 edge event on both.
	var ea := _find_edge(a.migration_events, 0, 1)
	var eb := _find_edge(b.migration_events, 0, 1)
	ok("edge 0→1 recorded on instance A", not ea.is_empty())
	ok("edge 0→1 recorded on instance B", not eb.is_empty())
	if not ea.is_empty() and not eb.is_empty():
		eq("deterministic side", int(ea["side"]), int(eb["side"]))
		eq("friendly side tagged 0", int(ea["side"]), 0)
		eq("deterministic frigate count", int(ea["frigates"]), int(eb["frigates"]))
		eq("deterministic capital count", int(ea["capitals"]), int(eb["capitals"]))
		# A FRIENDLY→CONTESTED donor sends a frigate AND a capital this tick → MEDIUM.
		eq("frigate transferred", int(ea["frigates"]), 1)
		eq("capital transferred", int(ea["capitals"]), 1)
		eq("frigate+capital reads MEDIUM", int(ea["size_class"]), 2)
	a.free()
	b.free()


func _test_cleared_each_tick() -> void:
	# tick() clears migration_events at the top, so a stale entry from a prior
	# tick is wiped — the log only ever reflects the latest tick's transfers.
	var wsm := _make_wsm()
	wsm.current_sector_idx = -1   # no exemption
	# Plant a bogus stale event that must NOT survive the next tick.
	wsm.migration_events.append({"from": 99, "to": 98, "side": 0,
		"frigates": 1, "capitals": 0, "size_class": 1})
	wsm.tick(1)
	var stale := _find_edge(wsm.migration_events, 99, 98)
	ok("stale pre-tick event cleared at top of tick", stale.is_empty())
	# The log now reflects this tick only; whatever migrated is recorded fresh.
	for e: Dictionary in wsm.migration_events:
		ok("every logged edge is a real sector pair",
			int(e["from"]) >= 0 and int(e["from"]) < wsm.sectors.size())
	wsm.free()


func _test_size_class_escalates_with_sustained_flow() -> void:
	# Repeated migration along the same edge accumulates flow until it reads as a
	# LARGE (size_class 3) sustained task force.
	var wsm := _make_wsm()
	var saw_large := false
	for _i in 8:
		wsm.migration_events.clear()   # mimic tick() reset without production
		wsm._decay_migration_flow()
		# Manually drive the donor→target transfer + record (donor keeps stock).
		var donor: SectorData = wsm.sectors[0]
		donor.friendly_fleet["frigates"] = 20
		donor.friendly_fleet["destroyers"] = 8
		wsm._migrate_to_front()
		var e := _find_edge(wsm.migration_events, 0, 1)
		if not e.is_empty() and int(e["size_class"]) == 3:
			saw_large = true
			break
	ok("sustained edge flow escalates to LARGE", saw_large)
	wsm.free()


func _test_top_formations_sorted_and_capped() -> void:
	var wsm := _make_wsm()
	wsm._migrate_to_front()
	var top: Array = wsm.top_migration_formations(6)
	ok("top_migration_formations returns entries", top.size() > 0)
	if top.size() > 0:
		# size_class is the sim value; the SMALL/MEDIUM/LARGE wording is the
		# overlay's business now (StrategicOverlay._move_size_label).
		ok("entries carry a size_class", top[0].has("size_class"))
		# Sorted largest-first — size_class is non-increasing.
		var ok_sorted := true
		for i in top.size() - 1:
			if int(top[i]["size_class"]) < int(top[i + 1]["size_class"]):
				ok_sorted = false
				break
		ok("formations sorted largest-first", ok_sorted)
	# Cap respected.
	var capped: Array = wsm.top_migration_formations(1)
	ok("limit caps the returned count", capped.size() <= 1)
	wsm.free()


func _find_edge(events: Array, from_idx: int, to_idx: int) -> Dictionary:
	for e: Dictionary in events:
		if int(e["from"]) == from_idx and int(e["to"]) == to_idx:
			return e
	return {}


# ---------------------------------------------------------------------------
# FleetMigration — the extracted module's own surface
# ---------------------------------------------------------------------------

# The whole pass runs on a plain Array[SectorData] plus two caller-owned
# containers. No WarStateManager, no autoload, no Node anywhere in this test —
# if the module ever reaches back for global war state, this stops compiling or
# stops passing.
func _test_module_runs_without_the_autoload() -> void:
	var sectors := _make_sectors()
	var events: Array = []
	var flow: Dictionary = {}
	Migration.migrate(sectors, events, flow)

	var donor: SectorData = sectors[0]
	var target: SectorData = sectors[1]
	eq("module sent one frigate", int(donor.friendly_fleet["frigates"]), 19)
	eq("target took the frigate", int(target.friendly_fleet["frigates"]), 2)
	eq("module sent one destroyer", int(donor.friendly_fleet["destroyers"]), 7)
	eq("target took the destroyer", int(target.friendly_fleet["destroyers"]), 1)
	eq("one aggregated edge event", events.size(), 1)
	var e := _find_edge(events, 0, 1)
	eq("edge frigate count", int(e["frigates"]), 1)
	eq("edge capital count", int(e["capitals"]), 1)
	eq("mixed column reads MEDIUM", int(e["size_class"]), 2)
	# The caller's own containers were filled in place — the module keeps no state.
	eq("flow accumulator keyed by edge", flow.size(), 1)
	ok("edge 0→1 accumulated", flow.has(Vector2i(0, 1)))
	eq("frigate + capital volume",
		float((flow[Vector2i(0, 1)] as Dictionary)["vol"]), 3.0)

	# A second module instance over a fresh topology reproduces it exactly —
	# the pass is a pure function of the sector map (lockstep determinism).
	var sectors_b := _make_sectors()
	var events_b: Array = []
	var flow_b: Dictionary = {}
	Migration.migrate(sectors_b, events_b, flow_b)
	eq("pure pass reproduces the event log", str(events_b), str(events))
	eq("pure pass reproduces the flow", str(flow_b), str(flow))


# WarStateManager._migrate_to_front is now a one-line delegate. Running the
# wrapper and the module side by side over identical topologies must land on
# byte-identical fleets AND an identical event log — that equality is what says
# the extraction moved no behaviour.
func _test_wrapper_matches_direct_module_call() -> void:
	var wsm := _make_wsm()
	var sectors := _make_sectors()
	var events: Array = []
	var flow: Dictionary = {}

	for _i in 5:
		wsm.migration_events.clear()
		events.clear()
		wsm._migrate_to_front()
		Migration.migrate(sectors, events, flow)

	for i in 2:
		var via_wsm: SectorData = wsm.sectors[i]
		var direct: SectorData = sectors[i]
		eq("sector %d friendly fleet matches" % i,
			str(via_wsm.friendly_fleet), str(direct.friendly_fleet))
		eq("sector %d enemy fleet matches" % i,
			str(via_wsm.enemy_fleet), str(direct.enemy_fleet))
		eq("sector %d control matches" % i, int(via_wsm.control), int(direct.control))
	eq("event log matches", str(wsm.migration_events), str(events))
	eq("top_migration_formations matches the module",
		str(wsm.top_migration_formations(6)),
		str(Migration.top_formations(events, flow, 6)))
	wsm.free()


# size_class was private bookkeeping reached only through a migration pass;
# pin its three brackets directly now that it is a public static.
func _test_size_class_thresholds() -> void:
	eq("lone frigate is SMALL",
		Migration.size_class({"frigates": 1, "capitals": 0}, 0.0), 1)
	eq("lone capital is MEDIUM",
		Migration.size_class({"frigates": 0, "capitals": 1}, 0.0), 2)
	eq("mixed column is MEDIUM",
		Migration.size_class({"frigates": 1, "capitals": 1}, 0.0), 2)
	eq("sustained flow is LARGE",
		Migration.size_class({"frigates": 1, "capitals": 0},
			Migration.MIGRATION_LARGE_VOL), 3)
	eq("just under the LARGE threshold stays SMALL",
		Migration.size_class({"frigates": 1, "capitals": 0},
			Migration.MIGRATION_LARGE_VOL - 0.5), 1)
	# Missing keys default to zero rather than erroring.
	eq("empty formation is SMALL", Migration.size_class({}, 0.0), 1)


# decay_flow is the accumulator's ageing step: every edge loses
# MIGRATION_FLOW_DECAY, and edges that fade to <= 0 are ERASED (not left at
# zero) so the dictionary can't grow unbounded over a long campaign.
func _test_decay_flow_drops_faded_edges() -> void:
	var flow: Dictionary = {
		Vector2i(0, 1): {"vol": 3.0, "side": 0},
		Vector2i(1, 2): {"vol": 1.0, "side": 1},
		Vector2i(2, 3): {"vol": 0.25, "side": 0},
	}
	Migration.decay_flow(flow)
	eq("faded edges erased", flow.size(), 1)
	ok("the live edge survives", flow.has(Vector2i(0, 1)))
	eq("live edge decayed by one",
		float((flow[Vector2i(0, 1)] as Dictionary)["vol"]), 2.0)
	ok("exactly-zero edge erased", not flow.has(Vector2i(1, 2)))
	ok("sub-decay edge erased", not flow.has(Vector2i(2, 3)))
	# Empty input is a safe no-op.
	var empty: Dictionary = {}
	Migration.decay_flow(empty)
	eq("empty accumulator stays empty", empty.size(), 0)


# Equal size_class falls back to accumulated edge volume, descending. The
# wrapper test above only ever saw one edge, so this tiebreak was untested.
func _test_top_formations_tiebreaks_on_flow() -> void:
	var events: Array = [
		{"from": 0, "to": 1, "side": 0, "frigates": 1, "capitals": 0, "size_class": 1},
		{"from": 2, "to": 3, "side": 0, "frigates": 1, "capitals": 0, "size_class": 1},
		{"from": 4, "to": 5, "side": 1, "frigates": 0, "capitals": 1, "size_class": 2},
	]
	var flow: Dictionary = {
		Vector2i(0, 1): {"vol": 1.0, "side": 0},
		Vector2i(2, 3): {"vol": 3.5, "side": 0},
		Vector2i(4, 5): {"vol": 2.0, "side": 1},
	}
	var top: Array = Migration.top_formations(events, flow, 6)
	eq("all three returned", top.size(), 3)
	eq("size_class wins first", int((top[0] as Dictionary)["size_class"]), 2)
	eq("heavier edge breaks the size tie", int((top[1] as Dictionary)["from"]), 2)
	eq("lighter edge sorts last", int((top[2] as Dictionary)["from"]), 0)

	# Deep copies — mutating the result must not reach the caller's log.
	(top[0] as Dictionary)["size_class"] = 99
	eq("source log untouched", int((events[2] as Dictionary)["size_class"]), 2)
	# An unknown edge (no flow entry) scores 0.0 rather than erroring.
	events.append({"from": 8, "to": 9, "side": 0,
		"frigates": 1, "capitals": 0, "size_class": 1})
	var top2: Array = Migration.top_formations(events, flow, 6)
	eq("edge with no flow record still returned", top2.size(), 4)
	eq("limit caps the module surface too",
		(Migration.top_formations(events, flow, 2) as Array).size(), 2)
