extends "res://tests/TestBase.gd"


func _init() -> void:
	super("PilotData")


func run() -> void:
	_test_is_available()
	_test_gain_xp_levelup()
	_test_wound_tick()
	_test_bonuses()
	_test_labels()
	_test_monogram()


func _test_is_available() -> void:
	var p := PilotData.new()
	ok("active is available", p.is_available())

	p.mark_wounded()
	ok("wounded not available", not p.is_available())

	p.mark_kia()
	ok("kia not available", not p.is_available())


func _test_gain_xp_levelup() -> void:
	var p := PilotData.new()
	p.skill_level = 1
	p.xp = 0
	# Threshold for level 1 → 2 is 100 XP
	p.gain_xp(99)
	eq("no level up at 99 xp", p.skill_level, 1)
	p.gain_xp(1)
	eq("level up at 100 xp", p.skill_level, 2)


func _test_wound_tick() -> void:
	var p := PilotData.new()
	p.mark_wounded()
	eq("wounded after mark", p.status, PilotData.Status.WOUNDED)
	eq("wound_missions_remaining = 1", p.wound_missions_remaining, 1)
	p.tick_wound()
	eq("active after 1 tick", p.status, PilotData.Status.ACTIVE)
	eq("wound_missions_remaining = 0", p.wound_missions_remaining, 0)


func _test_bonuses() -> void:
	var p := PilotData.new()
	p.skill_level = 1
	approx("skill 1 accuracy = 0.0", p.accuracy_bonus(), 0.0)
	approx("skill 1 ammo_eff = 1.0", p.ammo_efficiency(), 1.0)

	p.skill_level = 5
	approx("skill 5 accuracy = 0.20", p.accuracy_bonus(), 0.20)
	approx("skill 5 evasion = 0.16", p.evasion_bonus(), 0.16)
	approx("skill 5 formation = 0.12", p.formation_bonus(), 0.12)
	approx("skill 5 ammo_eff = 0.80", p.ammo_efficiency(), 0.80)


func _test_labels() -> void:
	var p := PilotData.new()
	p.skill_level = 1; eq("rank Rookie", p.rank_label(), "Rookie")
	p.skill_level = 3; eq("rank Senior Pilot", p.rank_label(), "Senior Pilot")
	p.skill_level = 5; eq("rank Ace", p.rank_label(), "Ace")

	p.status = PilotData.Status.ACTIVE;  eq("status ACTIVE",  p.status_label(), "ACTIVE")
	p.status = PilotData.Status.WOUNDED; eq("status WOUNDED", p.status_label(), "WOUNDED")
	p.status = PilotData.Status.KIA;     eq("status KIA",     p.status_label(), "KIA")


func _test_monogram() -> void:
	var p := PilotData.new()
	p.callsign = "VIKING"
	eq("single-word monogram VIKING → VK", p.monogram(), "VK")
	p.callsign = "kilo x"
	eq("two-word monogram kilo x → KX", p.monogram(), "KX")
	p.callsign = "A"
	eq("single-letter monogram A → AA", p.monogram(), "AA")
	p.callsign = ""
	p.pilot_name = "Solomon"
	eq("falls back to pilot_name", p.monogram(), "SO")
	p.callsign = ""
	p.pilot_name = ""
	eq("empty fields → ??", p.monogram(), "??")
