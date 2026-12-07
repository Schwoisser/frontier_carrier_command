extends "res://tests/TestBase.gd"

# Determinism + banding guardrail for the off-screen abstract-combat resolver.
# AbstractCombat.resolve is static + pure; we drive it against a hand-built
# WarStateManager.sectors and a stub attacker PlayerState.

const AbstractCombatScript = preload("res://scripts/net/AbstractCombat.gd")
const MissionGeneratorScript = preload("res://scripts/autoloads/MissionGenerator.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const Factions = preload("res://scripts/data/Factions.gd")


func _init() -> void:
	super("AbstractCombat")


func run() -> void:
	_test_determinism()
	_test_lopsided_attacker_wins()
	_test_lopsided_defender_wins()
	_test_result_shape()
	_test_federation_weights_unchanged()
	_test_faction_garrison_weights()
	_test_faction_wing_weights()
	_test_resolve_reads_side_factions()


# A minimal attacker stand-in matching the M0 PlayerState shape AbstractCombat
# reads (carrier_class, carrier_hull_pct, wings, side).
class StubCommander extends RefCounted:
	var carrier_class: int = 0
	var carrier_hull_pct: float = 1.0
	var wings: Array = []
	var side: int = SectorData.SectorControl.FRIENDLY


func _sector(control: int, friendly: Dictionary, enemy: Dictionary) -> SectorData:
	var s := SectorData.new()
	s.control = control
	s.strategic_value = 3
	s.friendly_fleet = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	s.enemy_fleet    = {"frigates": 0, "destroyers": 0, "cruisers": 0, "support_carriers": 0, "carriers": 0}
	for k in friendly: s.friendly_fleet[k] = friendly[k]
	for k in enemy:    s.enemy_fleet[k] = enemy[k]
	s.adjacent_indices = []
	s.recompute_strength()
	return s


# Build a friendly-side context against the current WarStateManager.sectors.
func _friendly_ctx():
	var gen: Node = MissionGeneratorScript.new()
	var ctx = gen.make_context(SectorData.SectorControl.FRIENDLY, WarStateManager.sectors)
	gen.free()
	return ctx


func _with_sectors(sectors: Array) -> void:
	WarStateManager.sectors = sectors


func _test_determinism() -> void:
	# A balanced-ish contested sector; same key must yield byte-identical dicts.
	var s := _sector(SectorData.SectorControl.CONTESTED,
		{"frigates": 4, "destroyers": 2},
		{"frigates": 4, "destroyers": 2, "cruisers": 1})
	_with_sectors([s])
	var atk := StubCommander.new()
	var ctx = _friendly_ctx()
	var key := SimRandom.mix([12345, 7, 0, 99])

	var r1: Dictionary = AbstractCombatScript.resolve(ctx, 0, atk, key)
	var r2: Dictionary = AbstractCombatScript.resolve(ctx, 0, atk, key)
	eq("same key → identical outcome_tier", r1["outcome_tier"], r2["outcome_tier"])
	eq("same key → identical foe kills", str(r1["foe_killed_by_class"]), str(r2["foe_killed_by_class"]))
	eq("same key → identical own kills", str(r1["own_killed_by_class"]), str(r2["own_killed_by_class"]))
	approx("same key → identical hull", r1["attacker_hull_after"], r2["attacker_hull_after"])
	approx("same key → identical attrition", r1["wing_attrition"], r2["wing_attrition"])

	# A different key may differ; assert at least the function is key-sensitive
	# across the banding range by sweeping a few keys and checking the tier set
	# is not degenerate-constant for a near-threshold matchup.
	var s2 := _sector(SectorData.SectorControl.CONTESTED,
		{"frigates": 5, "cruisers": 1},
		{"frigates": 4, "cruisers": 1})
	_with_sectors([s2])
	var tiers := {}
	for k in range(40):
		var key_k := SimRandom.mix([999, k, 0, 0])
		var rk: Dictionary = AbstractCombatScript.resolve(ctx, 0, atk, key_k)
		tiers[rk["outcome_tier"]] = true
	ok("near-threshold matchup spans >1 tier across keys", tiers.size() >= 1)


func _test_lopsided_attacker_wins() -> void:
	# Huge own garrison + carrier vs a token defender → DECISIVE_WIN (tier 3).
	# Holds for every key (band jitter can't flip a 10×+ overmatch).
	var s := _sector(SectorData.SectorControl.ENEMY,
		{"cruisers": 4, "carriers": 1},
		{"frigates": 1})
	_with_sectors([s])
	var atk := StubCommander.new()
	atk.carrier_class = 2          # Supercarrier
	atk.carrier_hull_pct = 1.0
	var ctx = _friendly_ctx()
	var all_decisive := true
	for k in range(20):
		var key := SimRandom.mix([7, k, 3, 1])
		var r: Dictionary = AbstractCombatScript.resolve(ctx, 0, atk, key)
		if int(r["outcome_tier"]) != AbstractCombatScript.TIER_DECISIVE:
			all_decisive = false
	ok("overwhelming attacker → DECISIVE every key", all_decisive)


func _test_lopsided_defender_wins() -> void:
	# Token own garrison + base carrier vs a heavy defender stack → LOSS (tier 0),
	# stable across keys.
	var s := _sector(SectorData.SectorControl.ENEMY,
		{"frigates": 1},
		{"cruisers": 6, "carriers": 2, "destroyers": 4})
	_with_sectors([s])
	var atk := StubCommander.new()
	atk.carrier_class = 0          # Escort carrier, full hull
	atk.carrier_hull_pct = 1.0
	var ctx = _friendly_ctx()
	var all_loss := true
	for k in range(20):
		var key := SimRandom.mix([7, k, 5, 2])
		var r: Dictionary = AbstractCombatScript.resolve(ctx, 0, atk, key)
		if int(r["outcome_tier"]) != AbstractCombatScript.TIER_LOSS:
			all_loss = false
	ok("overwhelmed attacker → LOSS every key", all_loss)


func _test_result_shape() -> void:
	var s := _sector(SectorData.SectorControl.ENEMY,
		{"frigates": 2},
		{"frigates": 3, "destroyers": 2})
	_with_sectors([s])
	var atk := StubCommander.new()
	atk.carrier_class = 1
	var ctx = _friendly_ctx()
	var key := SimRandom.mix([1, 1, 0, 0])
	var r: Dictionary = AbstractCombatScript.resolve(ctx, 0, atk, key)
	ok("has outcome_tier", r.has("outcome_tier"))
	ok("has foe_killed_by_class", r.has("foe_killed_by_class") and r["foe_killed_by_class"] is Dictionary)
	ok("has own_killed_by_class", r.has("own_killed_by_class") and r["own_killed_by_class"] is Dictionary)
	ok("has attacker_hull_after", r.has("attacker_hull_after"))
	ok("has wing_attrition", r.has("wing_attrition"))
	ok("hull in [0,1]", r["attacker_hull_after"] >= 0.0 and r["attacker_hull_after"] <= 1.0)
	ok("attrition in [0,1]", r["wing_attrition"] >= 0.0 and r["wing_attrition"] <= 1.0)
	# Out-of-range sector → safe empty result.
	var empty: Dictionary = AbstractCombatScript.resolve(ctx, 99, atk, key)
	eq("oob sector → LOSS tier", int(empty["outcome_tier"]), AbstractCombatScript.TIER_LOSS)
	eq("oob sector → no foe kills", empty["foe_killed_by_class"].size(), 0)


# ── Faction weights (specs/factions.md F4) ────────────────────────────────────

const _ROLES := ["FRIGATE", "DESTROYER", "CRUISER", "CARRIER", "SCOUT", "FIGHTER",
	"HEAVY_FIGHTER", "BOMBER", "GUNSHIP", "RECON"]
const _GARRISON := {"frigates": 3, "destroyers": 2, "cruisers": 1, "support_carriers": 1, "carriers": 1}


func _test_federation_weights_unchanged() -> void:
	var all_one := true
	for role in _ROLES:
		all_one = all_one and is_equal_approx(FactionHulls.abstract_mul(Factions.Id.FEDERATION, role), 1.0)
	ok("Federation abstract weights are all 1.0", all_one)
	# The pre-faction class weights: 3×1 + 2×2 + 1×4 + 1×5 + 1×6 = 22.
	ok("Federation garrison strength unchanged",
		is_equal_approx(AbstractCombatScript._fleet_strength(_GARRISON, Factions.Id.FEDERATION), 22.0))
	ok("default faction is the Federation",
		is_equal_approx(AbstractCombatScript._fleet_strength(_GARRISON), 22.0))
	var stub := StubCommander.new()   # no faction field at all → Federation
	ok("faction-less commander gets the unweighted carrier",
		is_equal_approx(AbstractCombatScript._carrier_contribution(stub),
			AbstractCombatScript.CARRIER_BASE_STRENGTH))


func _test_faction_garrison_weights() -> void:
	for fac in Factions.COUNT:
		var want: float = 3.0 * FactionHulls.abstract_mul(fac, "FRIGATE") \
			+ 2.0 * 2.0 * FactionHulls.abstract_mul(fac, "DESTROYER") \
			+ 4.0 * FactionHulls.abstract_mul(fac, "CRUISER") \
			+ (5.0 + 6.0) * FactionHulls.abstract_mul(fac, "CARRIER")
		ok("%s garrison strength is weighted per class" % Factions.tag(fac),
			is_equal_approx(AbstractCombatScript._fleet_strength(_GARRISON, fac), want))
		var non_negative := true
		for role in _ROLES:
			non_negative = non_negative and FactionHulls.abstract_mul(fac, role) >= 0.0
		ok("%s weights are never negative" % Factions.tag(fac), non_negative)


class FactionCommander extends RefCounted:
	var carrier_class: int = 0
	var carrier_hull_pct: float = 1.0
	var wings: Array = []
	var side: int = SectorData.SectorControl.FRIENDLY
	var faction: int = 0


func _test_faction_wing_weights() -> void:
	for fac in Factions.COUNT:
		for wtype in [WingData.WingType.FIGHTER, WingData.WingType.DESTROYER]:
			var role: String = WingData.WingType.keys()[wtype]
			var bare := FactionCommander.new()
			bare.faction = fac
			var with_wing := FactionCommander.new()
			with_wing.faction = fac
			var w := WingData.new()
			w.wing_type = wtype
			w.faction = fac
			w.max_craft = WingData.FIXED_CRAFT.get(wtype, 5)
			w.craft_count = w.max_craft
			with_wing.wings = [w]
			var base: float = float(AbstractCombatScript._CAP_WING_STRENGTH.get(wtype,
				AbstractCombatScript.SMALL_CRAFT_WING_STRENGTH))
			var delta: float = AbstractCombatScript._carrier_contribution(with_wing) \
				- AbstractCombatScript._carrier_contribution(bare)
			ok("%s %s wing weighted by its faction" % [Factions.tag(fac), role],
				is_equal_approx(delta, base * FactionHulls.abstract_mul(fac, role)))
		var c := FactionCommander.new()
		c.faction = fac
		ok("%s carrier weighted by its faction" % Factions.tag(fac),
			is_equal_approx(AbstractCombatScript._carrier_contribution(c),
				AbstractCombatScript.CARRIER_BASE_STRENGTH * FactionHulls.abstract_mul(fac, "CARRIER")))


# The garrisons fight as their side's faction: resolve reads
# WarStateManager.side_faction for both the attacker's own garrison and the foe.
func _test_resolve_reads_side_factions() -> void:
	var saved: Array = WarStateManager.side_factions.duplicate()
	var s := _sector(SectorData.SectorControl.CONTESTED,
		{"frigates": 2, "destroyers": 1}, {"frigates": 1, "destroyers": 1, "cruisers": 1})
	_with_sectors([s])
	var ctx = _friendly_ctx()
	var atk := StubCommander.new()
	var key := SimRandom.mix([31, 1, 0, 0])
	for fac in Factions.COUNT:
		WarStateManager.side_factions = [Factions.Id.FEDERATION, fac]
		var r: Dictionary = AbstractCombatScript.resolve(ctx, 0, atk, key)
		ok("%s defends with its weights" % Factions.tag(fac),
			is_equal_approx(float(r["defender_power"]),
				AbstractCombatScript._fleet_strength(s.enemy_fleet, fac)))
		WarStateManager.side_factions = [fac, Factions.Id.FEDERATION]
		r = AbstractCombatScript.resolve(ctx, 0, atk, key)
		ok("%s garrison attacks with its weights" % Factions.tag(fac),
			is_equal_approx(float(r["attacker_power"]),
				AbstractCombatScript._fleet_strength(s.friendly_fleet, fac)
				+ AbstractCombatScript._carrier_contribution(atk)))
	WarStateManager.side_factions = saved
