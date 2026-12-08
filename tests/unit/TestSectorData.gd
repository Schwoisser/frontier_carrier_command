extends "res://tests/TestBase.gd"


func _init() -> void:
	super("SectorData")


func run() -> void:
	_test_fleet_strength()
	_test_threat_level()
	_test_control_label()
	_test_recompute_strength()
	_test_has_friendly_adjacent()
	_test_enemy_intel_visible()


func _test_fleet_strength() -> void:
	var s := SectorData.new()
	# Empty fleet
	s.recompute_strength()
	approx("empty fleet enemy_strength", s.enemy_strength, 0.0)

	# 1 frigate = 1.0, 1 destroyer = 2.0, 1 cruiser = 4.0, 1 carrier = 6.0
	s.enemy_fleet = {"frigates": 1, "destroyers": 1, "cruisers": 1, "carriers": 1}
	s.recompute_strength()
	approx("mixed fleet strength", s.enemy_strength, 13.0)

	s.friendly_fleet = {"frigates": 2, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s.recompute_strength()
	approx("friendly 2 frigates", s.friendly_strength, 2.0)


func _test_threat_level() -> void:
	var s := SectorData.new()
	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "carriers": 0}
	eq("CLEAR", s.threat_level(), "CLEAR")

	s.enemy_fleet["frigates"] = 1
	eq("LOW 1 frigate", s.threat_level(), "LOW")

	s.enemy_fleet["frigates"] = 2
	eq("MEDIUM 2 frigates", s.threat_level(), "MEDIUM")

	s.enemy_fleet = {"frigates": 0, "destroyers": 1, "cruisers": 0, "carriers": 0}
	eq("MEDIUM 1 destroyer", s.threat_level(), "MEDIUM")

	s.enemy_fleet["destroyers"] = 2
	eq("HIGH 2 destroyers", s.threat_level(), "HIGH")

	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 1, "carriers": 0}
	eq("CRITICAL cruiser", s.threat_level(), "CRITICAL")

	s.enemy_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "carriers": 1}
	eq("CRITICAL carrier", s.threat_level(), "CRITICAL")


func _test_control_label() -> void:
	var s := SectorData.new()
	s.control = SectorData.SectorControl.FRIENDLY
	eq("FRIENDLY label", s.control_label(), "FRIENDLY")
	s.control = SectorData.SectorControl.CONTESTED
	eq("CONTESTED label", s.control_label(), "CONTESTED")
	s.control = SectorData.SectorControl.ENEMY
	eq("ENEMY label", s.control_label(), "ENEMY")
	# The ordinals are load-bearing: saves store them, and DebriefScreen's
	# _ctrl_col / _ctrl_lbl match on the bare ints.
	eq("FRIENDLY ordinal", int(SectorData.SectorControl.FRIENDLY), 0)
	eq("CONTESTED ordinal", int(SectorData.SectorControl.CONTESTED), 1)
	eq("ENEMY ordinal", int(SectorData.SectorControl.ENEMY), 2)


func _test_recompute_strength() -> void:
	var s := SectorData.new()
	s.enemy_fleet   = {"frigates": 0, "destroyers": 2, "cruisers": 0, "carriers": 0}
	s.friendly_fleet = {"frigates": 3, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s.recompute_strength()
	approx("enemy 2 destroyers = 4.0", s.enemy_strength, 4.0)
	approx("friendly 3 frigates = 3.0", s.friendly_strength, 3.0)


func _test_has_friendly_adjacent() -> void:
	var friendly := SectorData.new()
	friendly.control = SectorData.SectorControl.FRIENDLY

	var enemy := SectorData.new()
	enemy.control = SectorData.SectorControl.ENEMY
	enemy.adjacent_indices.append(0)

	var sectors: Array = [friendly, enemy]
	ok("enemy adj to friendly", enemy.has_friendly_adjacent(sectors))

	var isolated := SectorData.new()
	isolated.control = SectorData.SectorControl.ENEMY
	ok("isolated has no friendly adj", not isolated.has_friendly_adjacent(sectors))


func _test_enemy_intel_visible() -> void:
	var s := SectorData.new()
	s.control = SectorData.SectorControl.FRIENDLY
	s.scanned = false
	ok("friendly always reveals enemy intel", s.enemy_intel_visible())

	s.control = SectorData.SectorControl.CONTESTED
	ok("contested always reveals enemy intel", s.enemy_intel_visible())

	s.control = SectorData.SectorControl.ENEMY
	s.scanned = false
	ok("unscanned enemy hides intel", not s.enemy_intel_visible())

	s.scanned = true
	ok("scanned enemy reveals intel", s.enemy_intel_visible())
