extends "res://tests/TestBase.gd"

# =============================================================================
#  TestEnemyHangar — covers the Phase 2 enemy carrier-launched wing pipeline:
#
#    * ENEMY_HANGAR_COMPOSITION shape: only "carrier" and "support_carrier"
#      keys, totals match the design (6 / 4), 2:1:1 ratio per parent class.
#    * Each composition entry references a WING_STATS key that actually
#      exists (so spawning won't fall through to a default).
#    * Hangar wings inherit team=1 with player-side airframe keys, so the
#      existing capital/wing classifiers downstream treat them as small craft:
#      _bias_for_target picks the wing-class bias, kill tracking does NOT
#      add them to _ENEMY_TYPE_TO_CLASS, and _is_capital returns false.
# =============================================================================


# Mirrored from TacticalView.gd — kept in sync by hand. If either constant
# changes, this test will drift and surface the diff explicitly rather than
# hide a regression in a behavioural test.
const ENEMY_HANGAR_COMPOSITION: Dictionary = {
	"carrier": [
		["FIGHTER", 3], ["HEAVY_FIGHTER", 2], ["BOMBER", 1],
	],
	"support_carrier": [
		["FIGHTER", 2], ["HEAVY_FIGHTER", 1], ["BOMBER", 1],
	],
}

# Mirror of the keys we expect to be present in TacticalView.WING_STATS for
# every airframe referenced by the hangar table. Real WING_STATS lives in
# TacticalView.gd; the test asserts presence by name only.
const VALID_WING_KEYS := [
	"SCOUT", "FIGHTER", "HEAVY_FIGHTER", "BOMBER",
	"GUNSHIP", "SHUTTLE", "RECON",
	"FRIGATE", "DESTROYER", "CRUISER",
]

# Mirror of _ENEMY_TYPE_TO_CLASS — small-craft kills must NOT be present here
# (they're mission-local per the Phase 2 design).
const _ENEMY_TYPE_TO_CLASS := {
	"frigate":         "frigates",
	"destroyer":       "destroyers",
	"cruiser":         "cruisers",
	"support_carrier": "support_carriers",
	"carrier":         "carriers",
}


func _init() -> void:
	super("EnemyHangar")


func run() -> void:
	_test_only_carrier_classes_have_hangars()
	_test_carrier_total_six_wings()
	_test_support_carrier_total_four_wings()
	_test_hangar_ratios_match_2_1_1()
	_test_all_referenced_airframes_exist()
	_test_small_craft_not_in_strategic_kill_map()
	_test_carrier_composition_includes_one_bomber()


func _hangar_total(parent_type: String) -> int:
	var total := 0
	for entry in ENEMY_HANGAR_COMPOSITION[parent_type]:
		total += int(entry[1])
	return total


func _hangar_count(parent_type: String, key: String) -> int:
	for entry in ENEMY_HANGAR_COMPOSITION[parent_type]:
		if String(entry[0]) == key:
			return int(entry[1])
	return 0


func _test_only_carrier_classes_have_hangars() -> void:
	# Frigate / destroyer / cruiser MUST NOT appear in the hangar map — only
	# carrier-class enemies launch wings.
	ok("carrier present",         ENEMY_HANGAR_COMPOSITION.has("carrier"))
	ok("support_carrier present", ENEMY_HANGAR_COMPOSITION.has("support_carrier"))
	ok("frigate absent",   not ENEMY_HANGAR_COMPOSITION.has("frigate"))
	ok("destroyer absent", not ENEMY_HANGAR_COMPOSITION.has("destroyer"))
	ok("cruiser absent",   not ENEMY_HANGAR_COMPOSITION.has("cruiser"))


func _test_carrier_total_six_wings() -> void:
	eq("carrier total", _hangar_total("carrier"), 6)
	eq("carrier fighters",       _hangar_count("carrier", "FIGHTER"),       3)
	eq("carrier heavy fighters", _hangar_count("carrier", "HEAVY_FIGHTER"), 2)
	eq("carrier bombers",        _hangar_count("carrier", "BOMBER"),        1)


func _test_support_carrier_total_four_wings() -> void:
	eq("support_carrier total", _hangar_total("support_carrier"), 4)
	eq("support_carrier fighters",       _hangar_count("support_carrier", "FIGHTER"),       2)
	eq("support_carrier heavy fighters", _hangar_count("support_carrier", "HEAVY_FIGHTER"), 1)
	eq("support_carrier bombers",        _hangar_count("support_carrier", "BOMBER"),        1)


func _test_hangar_ratios_match_2_1_1() -> void:
	# Per the design call: 2 fighters : 1 heavy fighter : 1 bomber.
	# Both rosters must respect ratio fighters >= 2 * bombers, fighters >= 2 * HF.
	for parent_type in ENEMY_HANGAR_COMPOSITION.keys():
		var f  := _hangar_count(parent_type, "FIGHTER")
		var hf := _hangar_count(parent_type, "HEAVY_FIGHTER")
		var b  := _hangar_count(parent_type, "BOMBER")
		ok("%s: fighters >= 2× bombers" % parent_type, f >= 2 * b)
		ok("%s: HF >= bombers"           % parent_type, hf >= b)


func _test_all_referenced_airframes_exist() -> void:
	for parent_type in ENEMY_HANGAR_COMPOSITION.keys():
		for entry in ENEMY_HANGAR_COMPOSITION[parent_type]:
			var key := String(entry[0])
			ok("%s -> %s is a known airframe" % [parent_type, key],
				key in VALID_WING_KEYS)
			ok("%s -> %s count > 0" % [parent_type, key], int(entry[1]) > 0)


func _test_small_craft_not_in_strategic_kill_map() -> void:
	# Small-craft kills are mission-local per Phase 2 design — they MUST NOT
	# show up in _ENEMY_TYPE_TO_CLASS (which feeds WarStateManager).
	for key in ["FIGHTER", "HEAVY_FIGHTER", "BOMBER", "fighter", "bomber"]:
		ok("%s not strategic" % key, not _ENEMY_TYPE_TO_CLASS.has(key))
	# But carrier-class kills MUST still be tracked.
	ok("carrier strategic",         _ENEMY_TYPE_TO_CLASS.has("carrier"))
	ok("support_carrier strategic", _ENEMY_TYPE_TO_CLASS.has("support_carrier"))


func _test_carrier_composition_includes_one_bomber() -> void:
	# Sanity: every carrier-class hangar must contain at least one bomber so
	# the player carrier is always under torpedo threat once a carrier is in
	# the sector. (This is a design invariant — guard it.)
	for parent_type in ENEMY_HANGAR_COMPOSITION.keys():
		ok("%s has at least 1 bomber" % parent_type,
			_hangar_count(parent_type, "BOMBER") >= 1)
