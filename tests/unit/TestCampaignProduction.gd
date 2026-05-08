extends "res://tests/TestBase.gd"


func _init() -> void:
	super("CampaignProduction")


func run() -> void:
	_test_garrison_cap_sv1()
	_test_garrison_cap_sv3()
	_test_garrison_cap_sv5()
	_test_garrison_cap_hq_bonus()
	_test_is_at_cap()
	_test_produce_sv1_starts_with_frigate()
	_test_produce_sv1_saturates_at_cap()
	_test_produce_sv4_eventually_makes_support_carrier()
	_test_produce_sv5_eventually_makes_carrier()
	_test_produce_contested_does_nothing()
	_test_migration_pulls_frigate_to_front()
	_test_migration_only_frigates()
	_test_apply_mission_kills_decrements()
	_test_apply_mission_kills_floors_at_zero()
	_test_apply_mission_kills_recomputes_strength()
	_test_hq_loss_signal_emits_on_flip()


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
func _new_war() -> Node:
	return load("res://scripts/autoloads/WarStateManager.gd").new()


func _new_sector(sv: int, control: int = SectorData.SectorControl.FRIENDLY,
		is_hq: bool = false, is_origin: bool = false) -> SectorData:
	var s := SectorData.new()
	s.strategic_value = sv
	s.control = control
	s.is_hq = is_hq
	s.is_enemy_origin = is_origin
	s.enemy_fleet    = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.recompute_strength()
	return s


# ---------------------------------------------------------------------------
# SectorData.garrison_cap
# ---------------------------------------------------------------------------
func _test_garrison_cap_sv1() -> void:
	# f = SV+1 = 2 → F=2, D=2/2=1, C=2/3=0, SK=2/4=0, K=0 (SV<4).
	var s := _new_sector(1)
	var c := s.garrison_cap()
	eq("SV1 frigates cap",         int(c["frigates"]),         2)
	eq("SV1 destroyers cap",       int(c["destroyers"]),       1)
	eq("SV1 cruisers cap",         int(c["cruisers"]),         0)
	eq("SV1 support_carriers cap", int(c["support_carriers"]), 0)
	eq("SV1 carriers cap",         int(c["carriers"]),         0)


func _test_garrison_cap_sv3() -> void:
	# f = 4 → F=4, D=2, C=1, SK=1, K=0 (SV<4).
	var s := _new_sector(3)
	var c := s.garrison_cap()
	eq("SV3 frigates cap",         int(c["frigates"]),         4)
	eq("SV3 destroyers cap",       int(c["destroyers"]),       2)
	eq("SV3 cruisers cap",         int(c["cruisers"]),         1)
	eq("SV3 support_carriers cap", int(c["support_carriers"]), 1)
	eq("SV3 carriers cap",         int(c["carriers"]),         0)


func _test_garrison_cap_sv5() -> void:
	# f = 6 → F=6, D=3, C=2, SK=1, K=1 (SV>=4).
	var s := _new_sector(5)
	var c := s.garrison_cap()
	eq("SV5 frigates cap",         int(c["frigates"]),         6)
	eq("SV5 destroyers cap",       int(c["destroyers"]),       3)
	eq("SV5 cruisers cap",         int(c["cruisers"]),         2)
	eq("SV5 support_carriers cap", int(c["support_carriers"]), 1)
	eq("SV5 carriers cap",         int(c["carriers"]),         1)


func _test_garrison_cap_hq_bonus() -> void:
	# Anchor sectors get +1 cruiser and at least one support carrier + carrier.
	var hq := _new_sector(1, SectorData.SectorControl.FRIENDLY, true, false)
	var c := hq.garrison_cap()
	eq("HQ SV1 cruisers cap (bonus)",         int(c["cruisers"]),         1)
	eq("HQ SV1 support_carriers cap (bonus)", int(c["support_carriers"]), 1)
	eq("HQ SV1 carriers cap (bonus)",         int(c["carriers"]),         1)


func _test_is_at_cap() -> void:
	var s := _new_sector(1)
	ok("empty SV1 not at cap", not s.is_at_cap(s.friendly_fleet))
	s.friendly_fleet = {"frigates": 2, "destroyers": 1, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	ok("filled SV1 at cap", s.is_at_cap(s.friendly_fleet))


# ---------------------------------------------------------------------------
# Production
# ---------------------------------------------------------------------------
func _test_produce_sv1_starts_with_frigate() -> void:
	# SV1 budget = 2 pts. Tick 1 buys 2 frigates (cost 1 each), reaching cap.
	var w: Node = _new_war()
	var s := _new_sector(1)
	w._produce_for_sector(s, true)
	eq("SV1 first tick adds 2 frigates", int(s.friendly_fleet["frigates"]), 2)
	eq("SV1 first tick destroyers stay 0", int(s.friendly_fleet["destroyers"]), 0)
	w.free()


func _test_produce_sv1_saturates_at_cap() -> void:
	# SV1 caps: F=2, D=1, C=0, K=0. Budget 2/tick.
	# Tick 1: 2F (cap reached). Tick 2: 1D (cost 2, cap reached). Steady.
	var w: Node = _new_war()
	var s := _new_sector(1)
	for _i in 50:
		w._produce_for_sector(s, true)
	eq("SV1 plateau frigates",   int(s.friendly_fleet["frigates"]),   2)
	eq("SV1 plateau destroyers", int(s.friendly_fleet["destroyers"]), 1)
	eq("SV1 plateau cruisers",   int(s.friendly_fleet["cruisers"]),   0)
	w.free()


func _test_produce_sv5_eventually_makes_carrier() -> void:
	# SV5 budget = 10/tick. Caps: 6F / 3D / 2C / 1SK / 1K. Cheapest-first
	# fills frigates → destroyers → cruisers → support_carrier → carrier.
	var w: Node = _new_war()
	var s := _new_sector(5)
	for _i in 200:
		w._produce_for_sector(s, true)
	eq("SV5 frigates at cap",         int(s.friendly_fleet["frigates"]),         6)
	eq("SV5 destroyers at cap",       int(s.friendly_fleet["destroyers"]),       3)
	eq("SV5 cruisers at cap",         int(s.friendly_fleet["cruisers"]),         2)
	eq("SV5 support_carrier at cap",  int(s.friendly_fleet["support_carriers"]), 1)
	eq("SV5 carrier produced",        int(s.friendly_fleet["carriers"]),         1)
	w.free()


func _test_produce_sv4_eventually_makes_support_carrier() -> void:
	# SV4 budget = 8/tick. Caps: 5F / 2D / 1C / 1SK / 1K (>=4 → carrier slot).
	# Cheapest-first should reach a support_carrier purchase well before 200 ticks.
	var w: Node = _new_war()
	var s := _new_sector(4)
	for _i in 200:
		w._produce_for_sector(s, true)
	eq("SV4 frigates at cap",        int(s.friendly_fleet["frigates"]),         5)
	eq("SV4 destroyers at cap",      int(s.friendly_fleet["destroyers"]),       2)
	eq("SV4 cruisers at cap",        int(s.friendly_fleet["cruisers"]),         1)
	eq("SV4 support_carrier at cap", int(s.friendly_fleet["support_carriers"]), 1)
	eq("SV4 carrier produced",       int(s.friendly_fleet["carriers"]),         1)
	w.free()


func _test_produce_contested_does_nothing() -> void:
	var w: Node = _new_war()
	var s := _new_sector(3, SectorData.SectorControl.CONTESTED)
	w.sectors = [s]
	w._produce_fleets()
	eq("contested no friendly production",  int(s.friendly_fleet["frigates"]), 0)
	eq("contested no enemy production",     int(s.enemy_fleet["frigates"]),    0)
	w.free()


# ---------------------------------------------------------------------------
# Migration
# ---------------------------------------------------------------------------
func _test_migration_pulls_frigate_to_front() -> void:
	var w: Node = _new_war()
	# Sector 0: friendly with 3 frigates. Sector 1: contested neighbor.
	var donor := _new_sector(2, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet = {"frigates": 3, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	var target := _new_sector(2, SectorData.SectorControl.CONTESTED)
	target.adjacent_indices = [0]
	w.sectors = [donor, target]
	w._migrate_to_front()
	eq("donor sent 1 frigate", int(donor.friendly_fleet["frigates"]), 2)
	eq("target received 1 frigate", int(target.friendly_fleet["frigates"]), 1)
	w.free()


func _test_migration_only_frigates() -> void:
	# Donor has destroyers/cruisers but no frigates — nothing should transfer.
	var w: Node = _new_war()
	var donor := _new_sector(3, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet = {"frigates": 0, "destroyers": 2, "cruisers": 1, "support_carriers": 0, "carriers": 0}
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	var target := _new_sector(3, SectorData.SectorControl.CONTESTED)
	target.adjacent_indices = [0]
	w.sectors = [donor, target]
	w._migrate_to_front()
	eq("donor destroyers untouched", int(donor.friendly_fleet["destroyers"]), 2)
	eq("donor cruisers untouched",   int(donor.friendly_fleet["cruisers"]),   1)
	eq("target nothing migrated",    int(target.friendly_fleet["frigates"]),  0)
	eq("target destroyers stay 0",   int(target.friendly_fleet["destroyers"]), 0)
	w.free()


# ---------------------------------------------------------------------------
# apply_mission_kills
# ---------------------------------------------------------------------------
func _test_apply_mission_kills_decrements() -> void:
	var w: Node = _new_war()
	var s := _new_sector(3, SectorData.SectorControl.ENEMY)
	s.enemy_fleet = {"frigates": 4, "destroyers": 2, "cruisers": 1, "support_carriers": 0, "carriers": 0}
	s.recompute_strength()
	w.sectors = [s]
	w.apply_mission_kills(0, {"frigates": 2, "destroyers": 1})
	eq("frigates -2",   int(s.enemy_fleet["frigates"]),   2)
	eq("destroyers -1", int(s.enemy_fleet["destroyers"]), 1)
	eq("cruisers untouched", int(s.enemy_fleet["cruisers"]), 1)
	w.free()


func _test_apply_mission_kills_floors_at_zero() -> void:
	var w: Node = _new_war()
	var s := _new_sector(2, SectorData.SectorControl.ENEMY)
	s.enemy_fleet = {"frigates": 1, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.recompute_strength()
	w.sectors = [s]
	w.apply_mission_kills(0, {"frigates": 5, "destroyers": 3})
	eq("frigates floored at 0",   int(s.enemy_fleet["frigates"]),   0)
	eq("destroyers floored at 0", int(s.enemy_fleet["destroyers"]), 0)
	w.free()


func _test_apply_mission_kills_recomputes_strength() -> void:
	var w: Node = _new_war()
	var s := _new_sector(3, SectorData.SectorControl.ENEMY)
	s.enemy_fleet = {"frigates": 4, "destroyers": 2, "cruisers": 1, "support_carriers": 0, "carriers": 0}
	s.recompute_strength()
	w.sectors = [s]
	# Before: 4*1 + 2*2 + 1*4 = 12.0
	approx("strength before", s.enemy_strength, 12.0)
	w.apply_mission_kills(0, {"frigates": 2, "destroyers": 1})
	# After: 2*1 + 1*2 + 1*4 = 8.0
	approx("strength after recomputed", s.enemy_strength, 8.0)
	w.free()


# ---------------------------------------------------------------------------
# HQ-loss signal regression
# ---------------------------------------------------------------------------
func _test_hq_loss_signal_emits_on_flip() -> void:
	var w: Node = _new_war()
	var hq := _new_sector(3, SectorData.SectorControl.ENEMY, true, false)
	# Force HQ to enemy control and verify _check_hq emits.
	w.sectors = [hq]
	var caught := [false]
	w.hq_lost.connect(func(): caught[0] = true)
	w._check_hq()
	ok("hq_lost signal fires when HQ goes ENEMY", caught[0])
	w.free()
