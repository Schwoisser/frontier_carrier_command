extends "res://tests/TestBase.gd"


func _init() -> void:
	super("WingData")


func run() -> void:
	_test_bay_slots()
	_test_stats_modifier()
	_test_apply_losses()
	_test_replenish()
	_test_is_operational()
	_test_labels()
	_test_summary()


func _test_bay_slots() -> void:
	var w := WingData.new()
	w.wing_type = WingData.WingType.SCOUT;         eq("Scout = 1 bay",         w.bay_slots_used(), 1)
	w.wing_type = WingData.WingType.FIGHTER;       eq("Fighter = 1 bay",       w.bay_slots_used(), 1)
	w.wing_type = WingData.WingType.HEAVY_FIGHTER; eq("Heavy Fighter = 2 bays", w.bay_slots_used(), 2)
	w.wing_type = WingData.WingType.BOMBER;        eq("Bomber = 2 bays",       w.bay_slots_used(), 2)
	w.wing_type = WingData.WingType.GUNSHIP;       eq("Gunship = 2 bays",      w.bay_slots_used(), 2)
	w.wing_type = WingData.WingType.SHUTTLE;       eq("Shuttle = 1 bay",       w.bay_slots_used(), 1)


func _test_stats_modifier() -> void:
	var w := WingData.new()
	w.model_variant = 0; approx("current modifier = 1.0",  w.stats_modifier(), 1.0)
	w.model_variant = 1; approx("outdated modifier = 0.8", w.stats_modifier(), 0.8)
	w.model_variant = 2; approx("obsolete modifier = 0.6", w.stats_modifier(), 0.6)


func _test_apply_losses() -> void:
	var w := WingData.new()
	w.craft_count = 4
	w.max_craft   = 4
	# Lose 1 — no permanent cap reduction
	w.apply_losses(1)
	eq("craft_count after 1 loss", w.craft_count, 3)
	eq("max_craft unchanged at <2 losses", w.max_craft, 4)
	# Lose 2 — permanent cap reduction
	w.apply_losses(2)
	eq("craft_count after 2 more losses", w.craft_count, 1)
	eq("max_craft reduced after 2 losses", w.max_craft, 3)
	# Floor at 0
	w.apply_losses(10)
	eq("craft_count floor at 0", w.craft_count, 0)


func _test_replenish() -> void:
	var w := WingData.new()
	w.craft_count = 1
	w.max_craft   = 4
	w.replenish(1.0)
	eq("full replenish restores to max", w.craft_count, 4)

	w.craft_count = 0
	w.replenish(0.5)
	eq("50% replenish of 4 = 2 craft", w.craft_count, 2)

	w.craft_count = 3
	w.replenish(1.0)
	eq("replenish caps at max_craft", w.craft_count, 4)


func _test_is_operational() -> void:
	var w := WingData.new()
	w.craft_count = 3
	w.pilot = PilotData.new()
	ok("operational with craft and active pilot", w.is_operational())

	w.craft_count = 0
	ok("not operational with 0 craft", not w.is_operational())

	w.craft_count = 3
	w.pilot = null
	ok("not operational without pilot", not w.is_operational())

	w.pilot = PilotData.new()
	w.pilot.mark_kia()
	ok("not operational with KIA pilot", not w.is_operational())


func _test_labels() -> void:
	var w := WingData.new()
	w.wing_type = WingData.WingType.FIGHTER;       eq("Fighter label",       w.type_label(), "Fighter")
	w.wing_type = WingData.WingType.HEAVY_FIGHTER; eq("Heavy Fighter label", w.type_label(), "Heavy Fighter")
	w.wing_type = WingData.WingType.BOMBER;        eq("Bomber label",        w.type_label(), "Bomber")

	w.model_variant = 0; eq("Current label",  w.model_label(), "Current")
	w.model_variant = 1; eq("Outdated label", w.model_label(), "Outdated")
	w.model_variant = 2; eq("Obsolete label", w.model_label(), "Obsolete")


func _test_summary() -> void:
	var w := WingData.new()
	w.wing_type   = WingData.WingType.FIGHTER
	w.bay_index   = 2
	w.craft_count = 3
	w.max_craft   = 4
	w.model_variant = 0
	ok("summary with no pilot contains NO PILOT", w.summary().contains("NO PILOT"))

	var p := PilotData.new()
	p.callsign = "Viper"
	w.pilot = p
	ok("summary with pilot contains callsign", w.summary().contains("Viper"))
