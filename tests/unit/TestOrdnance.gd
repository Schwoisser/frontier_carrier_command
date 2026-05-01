extends "res://tests/TestBase.gd"


func _init() -> void:
	super("Ordnance")


func run() -> void:
	_test_wing_ordnance_table()
	_test_shuttle_never_dry()
	_test_fighter_dry_when_both_zero()
	_test_fighter_not_dry_missiles_only_zero()
	_test_fighter_not_dry_ammo_only_zero()
	_test_bomber_dry_when_both_zero()
	_test_bomber_not_dry_torps_only_zero()
	_test_gunship_dry_when_ammo_zero()
	_test_gunship_not_dry_when_ammo_nonzero()
	_test_consume_fighter_uses_missiles_first()
	_test_consume_fighter_falls_to_ammo()
	_test_consume_bomber_uses_torps_first()
	_test_consume_bomber_falls_to_ammo()
	_test_consume_gunship_uses_ammo()
	_test_consume_scout_uses_missiles_first()
	_test_consume_heavy_fighter_uses_missiles_first()
	_test_winchester_when_fighter_drains_to_zero()
	_test_bomber_dry_requires_both_torps_and_ammo_zero()


# ---------------------------------------------------------------------------
# Mirror of WING_ORDNANCE constant in TacticalView.gd
# Format: [missiles, ammo, torpedoes]
# ---------------------------------------------------------------------------
const WING_ORDNANCE := {
	"SCOUT":         [4,  12, 0],
	"FIGHTER":       [8,  20, 0],
	"HEAVY_FIGHTER": [10, 24, 0],
	"BOMBER":        [0,  16, 6],
	"GUNSHIP":       [0,  36, 0],
	"SHUTTLE":       [0,   0, 0],
}


# ---------------------------------------------------------------------------
# Mirror of _wing_is_dry() logic from TacticalView.gd
# unit fields: role (string), missiles, ammo, torpedoes
# ---------------------------------------------------------------------------
func _is_dry(role: String, missiles: int, ammo: int, torpedoes: int) -> bool:
	if role == "SHUTTLE":
		return false
	if role == "BOMBER":
		return torpedoes <= 0 and ammo <= 0
	if role == "GUNSHIP":
		return ammo <= 0
	# SCOUT, FIGHTER, HEAVY_FIGHTER
	return missiles <= 0 and ammo <= 0


# ---------------------------------------------------------------------------
# Mirror of _consume_ordnance() logic from TacticalView.gd
# Returns updated [missiles, ammo, torpedoes]
# ---------------------------------------------------------------------------
func _consume(role: String, missiles: int, ammo: int, torpedoes: int) -> Array:
	if role == "SHUTTLE":
		return [missiles, ammo, torpedoes]
	if role == "BOMBER":
		if torpedoes > 0:
			return [missiles, ammo, torpedoes - 1]
		elif ammo > 0:
			return [missiles, ammo - 1, torpedoes]
		return [missiles, ammo, torpedoes]
	if role == "GUNSHIP":
		if ammo > 0:
			return [missiles, ammo - 1, torpedoes]
		return [missiles, ammo, torpedoes]
	# SCOUT, FIGHTER, HEAVY_FIGHTER — missiles first, then ammo
	if missiles > 0:
		return [missiles - 1, ammo, torpedoes]
	elif ammo > 0:
		return [missiles, ammo - 1, torpedoes]
	return [missiles, ammo, torpedoes]


# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

func _test_wing_ordnance_table() -> void:
	# Verify canonical WING_ORDNANCE values match design spec
	var scout: Array    = WING_ORDNANCE["SCOUT"]
	eq("scout missiles = 4",  scout[0] as int, 4)
	eq("scout ammo = 12",     scout[1] as int, 12)
	eq("scout torps = 0",     scout[2] as int, 0)

	var ftr: Array = WING_ORDNANCE["FIGHTER"]
	eq("fighter missiles = 8",  ftr[0] as int, 8)
	eq("fighter ammo = 20",     ftr[1] as int, 20)
	eq("fighter torps = 0",     ftr[2] as int, 0)

	var hf: Array = WING_ORDNANCE["HEAVY_FIGHTER"]
	eq("heavy_fighter missiles = 10", hf[0] as int, 10)
	eq("heavy_fighter ammo = 24",     hf[1] as int, 24)
	eq("heavy_fighter torps = 0",     hf[2] as int, 0)

	var bmb: Array = WING_ORDNANCE["BOMBER"]
	eq("bomber missiles = 0", bmb[0] as int, 0)
	eq("bomber ammo = 16",    bmb[1] as int, 16)
	eq("bomber torps = 6",    bmb[2] as int, 6)

	var gun: Array = WING_ORDNANCE["GUNSHIP"]
	eq("gunship missiles = 0", gun[0] as int, 0)
	eq("gunship ammo = 36",    gun[1] as int, 36)
	eq("gunship torps = 0",    gun[2] as int, 0)

	var sht: Array = WING_ORDNANCE["SHUTTLE"]
	eq("shuttle missiles = 0", sht[0] as int, 0)
	eq("shuttle ammo = 0",     sht[1] as int, 0)
	eq("shuttle torps = 0",    sht[2] as int, 0)


func _test_shuttle_never_dry() -> void:
	ok("shuttle never dry (full)", not _is_dry("SHUTTLE", 0, 0, 0))
	ok("shuttle never dry (any vals)", not _is_dry("SHUTTLE", 99, 99, 99))


func _test_fighter_dry_when_both_zero() -> void:
	ok("fighter dry when missiles=0 and ammo=0", _is_dry("FIGHTER", 0, 0, 0))


func _test_fighter_not_dry_missiles_only_zero() -> void:
	ok("fighter not dry when only missiles=0 but ammo>0", not _is_dry("FIGHTER", 0, 5, 0))


func _test_fighter_not_dry_ammo_only_zero() -> void:
	ok("fighter not dry when only ammo=0 but missiles>0", not _is_dry("FIGHTER", 3, 0, 0))


func _test_bomber_dry_when_both_zero() -> void:
	ok("bomber dry when torps=0 and ammo=0", _is_dry("BOMBER", 0, 0, 0))


func _test_bomber_not_dry_torps_only_zero() -> void:
	ok("bomber not dry when torps=0 but ammo>0", not _is_dry("BOMBER", 0, 4, 0))


func _test_gunship_dry_when_ammo_zero() -> void:
	ok("gunship dry when ammo=0", _is_dry("GUNSHIP", 0, 0, 0))


func _test_gunship_not_dry_when_ammo_nonzero() -> void:
	ok("gunship not dry when ammo>0", not _is_dry("GUNSHIP", 0, 1, 0))


func _test_consume_fighter_uses_missiles_first() -> void:
	var result := _consume("FIGHTER", 5, 10, 0)
	eq("fighter consume: missiles decremented", result[0] as int, 4)
	eq("fighter consume: ammo unchanged", result[1] as int, 10)


func _test_consume_fighter_falls_to_ammo() -> void:
	var result := _consume("FIGHTER", 0, 10, 0)
	eq("fighter consume (no missiles): missiles stays 0", result[0] as int, 0)
	eq("fighter consume (no missiles): ammo decremented", result[1] as int, 9)


func _test_consume_bomber_uses_torps_first() -> void:
	var result := _consume("BOMBER", 0, 16, 6)
	eq("bomber consume: torps decremented", result[2] as int, 5)
	eq("bomber consume: ammo unchanged", result[1] as int, 16)


func _test_consume_bomber_falls_to_ammo() -> void:
	var result := _consume("BOMBER", 0, 16, 0)
	eq("bomber consume (no torps): torps stays 0", result[2] as int, 0)
	eq("bomber consume (no torps): ammo decremented", result[1] as int, 15)


func _test_consume_gunship_uses_ammo() -> void:
	var result := _consume("GUNSHIP", 0, 36, 0)
	eq("gunship consume: ammo decremented", result[1] as int, 35)
	eq("gunship consume: missiles unchanged", result[0] as int, 0)


func _test_consume_scout_uses_missiles_first() -> void:
	var result := _consume("SCOUT", 4, 12, 0)
	eq("scout consume: missiles decremented", result[0] as int, 3)
	eq("scout consume: ammo unchanged", result[1] as int, 12)


func _test_consume_heavy_fighter_uses_missiles_first() -> void:
	var result := _consume("HEAVY_FIGHTER", 10, 24, 0)
	eq("heavy_fighter consume: missiles decremented", result[0] as int, 9)
	eq("heavy_fighter consume: ammo unchanged", result[1] as int, 24)


func _test_winchester_when_fighter_drains_to_zero() -> void:
	# Simulate consuming all ordnance and check dry at each step
	var m := 8
	var a := 20
	# Drain all missiles
	for i in range(8):
		var r := _consume("FIGHTER", m, a, 0)
		m = r[0] as int
		a = r[1] as int
	eq("after 8 hits: missiles = 0", m, 0)
	eq("after 8 hits: ammo still full", a, 20)
	ok("not dry yet (ammo remains)", not _is_dry("FIGHTER", m, a, 0))
	# Drain all ammo
	for i in range(20):
		var r := _consume("FIGHTER", m, a, 0)
		m = r[0] as int
		a = r[1] as int
	eq("after 28 hits: ammo = 0", a, 0)
	ok("WINCHESTER: fighter is now dry", _is_dry("FIGHTER", m, a, 0))


func _test_bomber_dry_requires_both_torps_and_ammo_zero() -> void:
	# Drain all torps, still not dry
	var t := 6
	var a := 16
	for i in range(6):
		var r := _consume("BOMBER", 0, a, t)
		a = r[1] as int
		t = r[2] as int
	eq("after 6 hits: torps = 0", t, 0)
	ok("bomber not dry (ammo remains)", not _is_dry("BOMBER", 0, a, t))
	# Drain all ammo
	for i in range(16):
		var r := _consume("BOMBER", 0, a, t)
		a = r[1] as int
		t = r[2] as int
	eq("after 22 hits: ammo = 0", a, 0)
	ok("WINCHESTER: bomber is now dry", _is_dry("BOMBER", 0, a, t))
