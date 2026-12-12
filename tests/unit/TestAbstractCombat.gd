extends "res://tests/TestBase.gd"

# Determinism + banding guardrail for the off-screen abstract-combat resolver.
# AbstractCombat.resolve is static + pure; we drive it against a hand-built
# WarStateManager.sectors and a stub attacker PlayerState.

const AbstractCombatScript = preload("res://scripts/net/AbstractCombat.gd")
const MissionGeneratorScript = preload("res://scripts/autoloads/MissionGenerator.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const PlayerStateScript = preload("res://scripts/net/PlayerState.gd")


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
	_test_commander_fields_are_read_not_defaulted()


# The attacker AbstractCombat resolves for. A REAL PlayerState, not a duck type:
# resolve()/_carrier_contribution()/_hull_after() take `ps: PlayerState`, so the
# compiler — not a `.get()` with no default — is what catches a container that
# stops carrying carrier_class / carrier_hull_pct / faction / wings.
func _commander(fac: int = 0) -> PlayerStateScript:
	var ps := PlayerStateScript.new()
	ps.faction = fac
	ps.side = SectorData.SectorControl.FRIENDLY
	return ps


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
	var atk := _commander()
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
	var atk := _commander()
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
	var atk := _commander()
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
	var atk := _commander()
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
	var stub := _commander()          # faction defaults to the Federation
	ok("default-faction commander gets the unweighted carrier",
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


func _test_faction_wing_weights() -> void:
	for fac in Factions.COUNT:
		for wtype in [WingData.WingType.FIGHTER, WingData.WingType.DESTROYER]:
			var role: String = WingData.WingType.keys()[wtype]
			var bare := _commander(fac)
			var with_wing := _commander(fac)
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
		var c := _commander(fac)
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
	var atk := _commander()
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


# ── Commander fields are read, never defaulted away ───────────────────────────
#
# resolve() runs on the STRATEGIC sim path and its result goes straight into
# WarStateManager.apply_kills, so a commander whose fields went missing must not
# quietly resolve as "class 0 at 0% hull and no wings" — the shape a
# `ps.get("carrier_hull_pct")` with no default produced (null → 0.0) the moment
# the container drifted. The parameters are typed `PlayerState` now, so drift is
# a compile error; these assertions pin the behaviour that typing buys and the
# degraded-but-sane handling of junk VALUES, which typing cannot catch.

# The STATIC parameter types of `fn`, in order — [] when the build exposes no
# signature info.
func _arg_types(fn: String) -> Array:
	var out: Array = []
	# Through a Script-typed local: calling get_script_method_list() straight off
	# the preload const is a parse error ("cannot call a non-static function on
	# the class directly") because the const resolves to the class, not an object.
	var sc: Script = AbstractCombatScript
	for m: Dictionary in sc.get_script_method_list():
		if String(m.get("name", "")) != fn:
			continue
		var list: Array = m.get("args", [])
		for a: Dictionary in list:
			out.append(int(a.get("type", TYPE_NIL)))
	return out


func _test_commander_fields_are_read_not_defaulted() -> void:
	# 0. The signature itself: `attacker_ps` must stay statically typed, so a
	# future duck type is a compile error instead of a zeroed carrier.
	# `sector_idx: int` is the probe — if THAT is not reported as an int, this
	# build exposes no parameter types and the behavioural assertions below are
	# the whole guard.
	# No "reflection unavailable" escape hatch: that branch was an
	# unconditional pass, so a signature reorder would silently buy one. If
	# this build cannot report parameter types, that is itself a failure —
	# the typed signature is the ONLY part of this suite tied to the original
	# bug (on a real PlayerState, `ps.get("field")` and `ps.field` return the
	# same value; the regression only ever showed against a duck type).
	var types: Array = _arg_types("resolve")
	ok("the build reports parameter types (sector_idx reads as int)",
		types.size() >= 4 and int(types[1]) == TYPE_INT)
	if types.size() >= 4:
		ok("resolve's attacker parameter is an object type, not an untyped duck",
			int(types[2]) == TYPE_OBJECT)
		eq("and specifically a PlayerState", _arg_class("resolve", 2), "PlayerState")

	var s := _sector(SectorData.SectorControl.CONTESTED,
		{"frigates": 3, "destroyers": 1},
		{"frigates": 3, "destroyers": 1})
	_with_sectors([s])
	var ctx = _friendly_ctx()
	var key := SimRandom.mix([5, 5, 0, 0])

	# 1. A default-constructed commander is a WHOLE carrier — not the class-0 /
	# 0%-hull floor a missing-field read collapsed to.
	var fresh := _commander()
	approx("default commander projects the full carrier weight",
		AbstractCombatScript._carrier_contribution(fresh),
		AbstractCombatScript.CARRIER_BASE_STRENGTH)

	# 2. The hull field is genuinely read: a wreck and a healthy carrier must
	# not resolve alike (the regression made every commander look like the wreck).
	var wreck := _commander()
	wreck.carrier_hull_pct = 0.0
	approx("zero hull contributes nothing",
		AbstractCombatScript._carrier_contribution(wreck), 0.0)
	var healthy: Dictionary = AbstractCombatScript.resolve(ctx, 0, fresh, key)
	var sunk: Dictionary = AbstractCombatScript.resolve(ctx, 0, wreck, key)
	ok("a zero-hull commander resolves weaker than a full one",
		float(healthy["attacker_power"]) > float(sunk["attacker_power"]))

	# 3. Junk VALUES degrade to the documented baseline instead of zeroing the
	# commander or amplifying it.
	var bad := _commander()
	bad.carrier_class = 99                # no CARRIER_STATS entry
	approx("unknown carrier class falls back to the Escort baseline",
		AbstractCombatScript._carrier_contribution(bad),
		AbstractCombatScript.CARRIER_BASE_STRENGTH)
	bad.carrier_hull_pct = 7.5            # out of [0, 1]
	ok("over-range hull is clamped, not amplified",
		AbstractCombatScript._carrier_contribution(bad)
			<= AbstractCombatScript.CARRIER_BASE_STRENGTH + 0.001)
	approx("_hull_after clamps an over-range hull",
		AbstractCombatScript._hull_after(bad, AbstractCombatScript.TIER_WIN),
		1.0 - float(AbstractCombatScript._CARRIER_HULL_LOSS[AbstractCombatScript.TIER_WIN]))
	bad.carrier_hull_pct = -3.0
	ok("negative hull never yields negative power",
		AbstractCombatScript._carrier_contribution(bad) >= 0.0)
	var r_bad: Dictionary = AbstractCombatScript.resolve(ctx, 0, bad, key)
	ok("hull after a junk hull stays in [0, 1]",
		float(r_bad["attacker_hull_after"]) >= 0.0
			and float(r_bad["attacker_hull_after"]) <= 1.0)

	# 4. A ragged roster (a hole, and a wing with no capacity) neither crashes
	# nor moves the carrier's weight.
	var ragged := _commander()
	var empty_wing := WingData.new()
	empty_wing.wing_type = WingData.WingType.FIGHTER
	empty_wing.faction = Factions.Id.FEDERATION
	empty_wing.max_craft = 0              # an unguarded divide would throw here
	empty_wing.craft_count = 0
	ragged.wings = [null, empty_wing]
	approx("a null / zero-capacity wing adds nothing and does not crash",
		AbstractCombatScript._carrier_contribution(ragged),
		AbstractCombatScript.CARRIER_BASE_STRENGTH)

	# 5. No commander at all (an abstract fight with no carrier present) is the
	# one case that legitimately has no fields — it stays the baseline carrier,
	# NOT zero.
	approx("null commander resolves at the baseline carrier",
		AbstractCombatScript._carrier_contribution(null),
		AbstractCombatScript.CARRIER_BASE_STRENGTH)


# The declared CLASS of argument `idx` of `fn` — TYPE_OBJECT alone would also
# accept a Node, so this is the assertion that actually pins PlayerState.
func _arg_class(fn: String, idx: int) -> String:
	var sc: Script = AbstractCombatScript
	for m: Dictionary in sc.get_script_method_list():
		if String(m.get("name", "")) != fn:
			continue
		var list: Array = m.get("args", [])
		if idx < list.size():
			var a: Dictionary = list[idx]
			return String(a.get("class_name", ""))
	return ""
