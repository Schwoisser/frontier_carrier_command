extends "res://tests/TestBase.gd"

# M5 — migration_events bookkeeping over WarStateManager._migrate_to_front.
# Verifies the per-tick formation log is populated deterministically for a fixed
# topology, cleared (not accumulated) each tick, and that size_class escalates
# with sustained flow. Pure observation over migration that already happens.


func _init() -> void:
	super("MigrationEvents")


func run() -> void:
	_test_populated_deterministically()
	_test_cleared_each_tick()
	_test_size_class_escalates_with_sustained_flow()
	_test_top_formations_sorted_and_capped()


# A FRIENDLY donor (sector 0) with frigates + a destroyer, adjacent to a
# CONTESTED target (sector 1). _migrate_to_front sends one frigate (contested
# priority) and one capital (contested priority) along edge 0 → 1 each tick.
func _make_wsm() -> Node:
	var wsm: Node = load("res://scripts/autoloads/WarStateManager.gd").new()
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

	wsm.sectors = [donor, target]
	return wsm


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
		ok("entries carry a size_label", top[0].has("size_label"))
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
