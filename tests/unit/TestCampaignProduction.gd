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
	_test_production_debit_skips_one_tick()
	_test_production_debit_preserves_credit()
	_test_apply_production_debit_invalid_idx()
	_test_migration_pulls_frigate_to_front()
	_test_migration_capitals_flow_to_contested()
	_test_migration_capitals_cheapest_class_first()
	_test_migration_carriers_never_move()
	_test_migration_capitals_need_contested_or_push()
	_test_migration_ceiling_blocks_overflow()
	_test_migration_contested_allows_2x_overflow()
	_test_apply_mission_kills_decrements()
	_test_apply_mission_kills_floors_at_zero()
	_test_apply_mission_kills_recomputes_strength()
	_test_apply_mission_kills_out_of_range_is_noop()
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
	# SV1 budget = 1 pt/tick (with carryover). Tick 1 buys 1 frigate (cost 1).
	var w: Node = _new_war()
	var s := _new_sector(1)
	w._produce_for_sector(s, true)
	eq("SV1 first tick adds 1 frigate", int(s.friendly_fleet["frigates"]), 1)
	eq("SV1 first tick destroyers stay 0", int(s.friendly_fleet["destroyers"]), 0)
	w.free()


func _test_produce_sv1_saturates_at_cap() -> void:
	# SV1 caps: F=2, D=1, C=0, K=0. Budget 1/tick with carryover.
	# Ticks 1–2 fill F (2x cost 1). Ticks 3–4 accumulate 2 pts → buy D. Steady.
	var w: Node = _new_war()
	var s := _new_sector(1)
	for _i in 50:
		w._produce_for_sector(s, true)
	eq("SV1 plateau frigates",   int(s.friendly_fleet["frigates"]),   2)
	eq("SV1 plateau destroyers", int(s.friendly_fleet["destroyers"]), 1)
	eq("SV1 plateau cruisers",   int(s.friendly_fleet["cruisers"]),   0)
	w.free()


func _test_produce_sv5_eventually_makes_carrier() -> void:
	# SV5 budget = 5/tick with carryover. Caps: 6F / 3D / 2C / 1SK / 1K.
	# Cheapest-first + lowest-fill fills frigates → destroyers → cruisers →
	# support_carrier → carrier. Carrier (cost 8) takes ~2 ticks of carryover.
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
	# SV4 budget = 4/tick with carryover. Caps: 5F / 2D / 1C / 1SK / 1K.
	# Cheapest-first reaches support_carrier and carrier via point accumulation.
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
# LOGISTIC_STRIKE production debit
# ---------------------------------------------------------------------------
func _test_production_debit_skips_one_tick() -> void:
	# debit=1 → first tick skipped (decrements to 0 with no production); second
	# tick produces normally. Other sectors are unaffected.
	var w: Node = _new_war()
	var penalised := _new_sector(3, SectorData.SectorControl.ENEMY)
	var control   := _new_sector(3, SectorData.SectorControl.ENEMY)
	w.sectors = [penalised, control]
	w.apply_production_debit(0, 1)
	eq("debit applied", penalised.production_debit, 1)

	w._produce_fleets()
	eq("penalised: no production on debit tick",
		int(penalised.enemy_fleet["frigates"]), 0)
	eq("debit decremented to 0", penalised.production_debit, 0)
	ok("control sector produced normally",
		int(control.enemy_fleet["frigates"]) > 0)

	# Next tick: penalised sector is back to normal.
	w._produce_fleets()
	ok("penalised: production resumes after debit",
		int(penalised.enemy_fleet["frigates"]) > 0)
	w.free()


func _test_production_debit_preserves_credit() -> void:
	# Carryover credit must NOT be reset by a debit tick. The penalty costs one
	# tick's worth of accrual, not a saved-up cruiser purchase.
	var w: Node = _new_war()
	var s := _new_sector(3, SectorData.SectorControl.ENEMY)
	s.production_credit = 10  # saved up for a carrier purchase
	w.sectors = [s]
	w.apply_production_debit(0, 1)
	w._produce_fleets()
	eq("credit preserved through debit", s.production_credit, 10)
	eq("no fleet change on debit tick",
		int(s.enemy_fleet["frigates"]), 0)
	w.free()


func _test_apply_production_debit_invalid_idx() -> void:
	# Out-of-range and non-positive ticks must be no-ops, not crashes.
	var w: Node = _new_war()
	var s := _new_sector(2, SectorData.SectorControl.ENEMY)
	w.sectors = [s]
	w.apply_production_debit(-1, 1)
	w.apply_production_debit(99, 1)
	w.apply_production_debit(0, 0)
	w.apply_production_debit(0, -3)
	eq("debit unchanged", s.production_debit, 0)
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


# Capital migration (docs/war-simulation.md § Migration, "Capital flow"). The
# frigate pass and the capital pass are INDEPENDENT: a donor sends at most one
# frigate AND at most one capital per tick. These four tests pin the capital
# half — that it happens at all, which class goes first, what never moves, and
# what gates it.
#
# (This replaces an older `_test_migration_only_frigates`, which asserted that
# capitals never migrate. That was true before capital flow was added and the
# test outlived the behaviour: without the unconditional pull to contested
# sectors, contested sectors only ever accumulate frigates and BATTLE missions
# degenerate into frigate-only slugfests.)

func _test_migration_capitals_flow_to_contested() -> void:
	# Donor has capitals but no frigates; the contested neighbour still pulls a
	# capital, independently of the (no-op) frigate pass.
	var w: Node = _new_war()
	var donor := _new_sector(3, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet = {"frigates": 0, "destroyers": 2, "cruisers": 1, "support_carriers": 0, "carriers": 0}
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	var target := _new_sector(3, SectorData.SectorControl.CONTESTED)
	target.adjacent_indices = [0]
	w.sectors = [donor, target]
	w._migrate_to_front()
	eq("donor sent 1 destroyer",      int(donor.friendly_fleet["destroyers"]),  1)
	eq("target received 1 destroyer", int(target.friendly_fleet["destroyers"]), 1)
	eq("no frigate moved (donor had none)", int(target.friendly_fleet["frigates"]), 0)
	eq("only ONE capital per tick",   int(donor.friendly_fleet["cruisers"]),    1)
	eq("cruiser stayed put",          int(target.friendly_fleet["cruisers"]),   0)
	w.free()


func _test_migration_capitals_cheapest_class_first() -> void:
	# CAPITAL_MIGRATION_ORDER is destroyers before cruisers — the cheap hull goes
	# to the front first, so a donor isn't stripped of its heaviest ship on tick 1.
	var w: Node = _new_war()
	var donor := _new_sector(4, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet = {"frigates": 0, "destroyers": 1, "cruisers": 2, "support_carriers": 0, "carriers": 0}
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	var target := _new_sector(4, SectorData.SectorControl.CONTESTED)
	target.adjacent_indices = [0]
	w.sectors = [donor, target]
	w._migrate_to_front()
	eq("destroyer went first",  int(target.friendly_fleet["destroyers"]), 1)
	eq("cruisers untouched",    int(donor.friendly_fleet["cruisers"]),    2)
	# Next tick the destroyers are gone, so the cruiser is the cheapest available.
	w._migrate_to_front()
	eq("cruiser follows once destroyers are spent", int(target.friendly_fleet["cruisers"]), 1)
	eq("donor cruisers drop to 1", int(donor.friendly_fleet["cruisers"]), 1)
	w.free()


func _test_migration_carriers_never_move() -> void:
	# Carriers and support carriers stay anchored at production sectors — that is
	# what keeps "where do I build carriers" a load-bearing strategic decision.
	var w: Node = _new_war()
	var donor := _new_sector(5, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 2, "carriers": 1}
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	var target := _new_sector(5, SectorData.SectorControl.CONTESTED)
	target.adjacent_indices = [0]
	w.sectors = [donor, target]
	w._migrate_to_front()
	eq("donor support carriers untouched", int(donor.friendly_fleet["support_carriers"]),  2)
	eq("donor carriers untouched",         int(donor.friendly_fleet["carriers"]),          1)
	eq("target support carriers stay 0",   int(target.friendly_fleet["support_carriers"]), 0)
	eq("target carriers stay 0",           int(target.friendly_fleet["carriers"]),         0)
	w.free()


func _test_migration_capitals_need_contested_or_push() -> void:
	# A quiet same-side neighbour pulls NOTHING: capital flow fires only on a
	# contested neighbour, or on a same-side neighbour under heavy push
	# (enemy_strength >= CAPITAL_RELIEF_RATIO x friendly_strength).
	var w: Node = _new_war()
	var donor := _new_sector(3, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet = {"frigates": 0, "destroyers": 2, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	var quiet := _new_sector(3, SectorData.SectorControl.FRIENDLY)
	quiet.friendly_fleet = {"frigates": 2, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	quiet.recompute_strength()
	quiet.adjacent_indices = [0]
	w.sectors = [donor, quiet]
	w._migrate_to_front()
	eq("no capital to a quiet neighbour", int(quiet.friendly_fleet["destroyers"]), 0)
	eq("donor keeps both destroyers",     int(donor.friendly_fleet["destroyers"]), 2)

	# Now put the neighbour under heavy push — relief fires.
	quiet.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 3, "support_carriers": 0, "carriers": 0}
	quiet.recompute_strength()
	w._migrate_to_front()
	eq("capital relieves a pushed neighbour", int(quiet.friendly_fleet["destroyers"]), 1)
	w.free()


func _test_migration_ceiling_blocks_overflow() -> void:
	# Friendly target already at garrison_cap for frigates — donor should not
	# pile additional frigates on. Hard cap = garrison_cap on FRIENDLY targets.
	var w: Node = _new_war()
	var donor := _new_sector(3, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet["frigates"] = 5
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	# Target is a friendly border sector (adjacent to enemy[2]) at SV1; cap = 2.
	var target := _new_sector(1, SectorData.SectorControl.FRIENDLY)
	target.friendly_fleet["frigates"] = 2  # already at SV1 cap (f = SV+1 = 2)
	target.recompute_strength()
	target.adjacent_indices = [0, 2]
	var enemy := _new_sector(1, SectorData.SectorControl.ENEMY)
	enemy.adjacent_indices = [1]
	w.sectors = [donor, target, enemy]
	w._migrate_to_front()
	eq("target stays at cap", int(target.friendly_fleet["frigates"]), 2)
	eq("donor frigate kept",  int(donor.friendly_fleet["frigates"]),  5)
	w.free()


func _test_migration_contested_allows_2x_overflow() -> void:
	# CONTESTED target permits MIGRATION_OVERFLOW_FACTOR (2) × cap, so a
	# battlefront can stack beyond peacetime garrison size during a push.
	var w: Node = _new_war()
	var donor := _new_sector(3, SectorData.SectorControl.FRIENDLY)
	donor.friendly_fleet["frigates"] = 5
	donor.recompute_strength()
	donor.adjacent_indices = [1]
	# Target SV1 contested → cap = 2, ceiling = 4. Currently 3 → one more allowed.
	var target := _new_sector(1, SectorData.SectorControl.CONTESTED)
	target.friendly_fleet["frigates"] = 3
	target.recompute_strength()
	target.adjacent_indices = [0]
	w.sectors = [donor, target]
	w._migrate_to_front()
	eq("contested target took one (under ceiling)",
		int(target.friendly_fleet["frigates"]), 4)
	# Pin the ceiling — a second tick must NOT push past 2× cap.
	w._migrate_to_front()
	eq("contested target capped at 2× cap",
		int(target.friendly_fleet["frigates"]), 4)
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


func _test_apply_mission_kills_out_of_range_is_noop() -> void:
	var w: Node = _new_war()
	var s := _new_sector(3, SectorData.SectorControl.ENEMY)
	s.enemy_fleet = {"frigates": 4, "destroyers": 2, "cruisers": 1, "support_carriers": 0, "carriers": 0}
	s.recompute_strength()
	w.sectors = [s]
	w.apply_mission_kills(99, {"frigates": 1, "destroyers": 1})
	w.apply_mission_kills(-1, {"frigates": 1})
	eq("out-of-range kills leave frigates",   int(s.enemy_fleet["frigates"]),   4)
	eq("out-of-range kills leave destroyers", int(s.enemy_fleet["destroyers"]), 2)
	approx("out-of-range kills leave strength", s.enemy_strength, 12.0)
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
