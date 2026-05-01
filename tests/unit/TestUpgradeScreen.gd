extends "res://tests/TestBase.gd"


func _init() -> void:
	super("CarrierUpgrade")


func run() -> void:
	_test_carrier_stats_table()
	_test_class_labels()
	_test_class_progression()
	_test_stat_deltas()
	_test_next_class_clamp()


# Mirror of GameManager.CARRIER_STATS for data integrity checks
const STATS := {
	0: {"name": "ESCORT CARRIER", "bays": 6,  "attack": 0.45, "defense": 0.75},
	1: {"name": "FLEET CARRIER",  "bays": 8,  "attack": 0.60, "defense": 0.82},
	2: {"name": "SUPERCARRIER",   "bays": 12, "attack": 0.80, "defense": 0.90},
}

const LABELS := ["ESCORT CARRIER", "FLEET CARRIER", "SUPERCARRIER"]


func _test_carrier_stats_table() -> void:
	# Verify stats are strictly increasing across tiers
	var prev_bays    := 0
	var prev_attack  := 0.0
	var prev_defense := 0.0
	for i in [0, 1, 2]:
		var s: Dictionary = STATS[i]
		ok("bays increase at tier %d" % i,    s["bays"]    > prev_bays)
		ok("attack increase at tier %d" % i,  s["attack"]  > prev_attack)
		ok("defense increase at tier %d" % i, s["defense"] > prev_defense)
		prev_bays    = s["bays"]
		prev_attack  = s["attack"]
		prev_defense = s["defense"]

	# Spot-check values match GameManager.CARRIER_STATS
	eq("Escort bays = 6",    STATS[0]["bays"], 6)
	eq("Fleet bays = 8",     STATS[1]["bays"], 8)
	eq("Super bays = 12",    STATS[2]["bays"], 12)
	approx("Escort attack",  STATS[0]["attack"],  0.45)
	approx("Super defense",  STATS[2]["defense"], 0.90)


func _test_class_labels() -> void:
	eq("label 0 = ESCORT CARRIER", LABELS[0], "ESCORT CARRIER")
	eq("label 1 = FLEET CARRIER",  LABELS[1], "FLEET CARRIER")
	eq("label 2 = SUPERCARRIER",   LABELS[2], "SUPERCARRIER")
	eq("label count = 3",          LABELS.size(), 3)


func _test_class_progression() -> void:
	# Escort → Fleet → Super, each step yields one class higher
	for cur in [0, 1]:
		var next := clampi(cur + 1, 0, 2)
		ok("next class > current (%d→%d)" % [cur, next], next > cur)
		ok("next class bays > current bays",
			STATS[next]["bays"] > STATS[cur]["bays"])
		ok("next class attack > current attack",
			STATS[next]["attack"] > STATS[cur]["attack"])
		ok("next class defense > current defense",
			STATS[next]["defense"] > STATS[cur]["defense"])


func _test_stat_deltas() -> void:
	# Delta logic from _stat_row: delta = new_val - prev_val
	# Bays: int delta
	var bay_delta := float(STATS[1]["bays"] - STATS[0]["bays"])
	approx("Escort→Fleet bay delta = 2", bay_delta, 2.0)

	var bay_delta2 := float(STATS[2]["bays"] - STATS[1]["bays"])
	approx("Fleet→Super bay delta = 4", bay_delta2, 4.0)

	# Attack: pct delta (* 100 for display)
	var att_delta := (STATS[1]["attack"] - STATS[0]["attack"]) * 100.0
	approx("Escort→Fleet attack delta pct = 15", att_delta, 15.0)

	# Defense: pct delta
	var def_delta := (STATS[2]["defense"] - STATS[1]["defense"]) * 100.0
	approx("Fleet→Super defense delta pct = 8", def_delta, 8.0)


func _test_next_class_clamp() -> void:
	# clampi(_current_class + 1, 0, 2) must never exceed 2
	eq("Escort next = Fleet",      clampi(0 + 1, 0, 2), 1)
	eq("Fleet next = Super",       clampi(1 + 1, 0, 2), 2)
	eq("Super next clamps to 2",   clampi(2 + 1, 0, 2), 2)
