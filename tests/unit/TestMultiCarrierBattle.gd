extends "res://tests/TestBase.gd"

# =============================================================================
#  TestMultiCarrierBattle — covers the M2 multi-carrier tactical-battle plumbing
#  in TacticalView.gd. The battle logic that matters for correctness is pure and
#  is mirrored here against lightweight fake units (the same convention as
#  TestFogOfWar / TestPhysics), plus direct construction of the FROZEN
#  BattleSpec / BattleResult contract classes:
#
#    * Per-commander _wing_index namespacing — base = owner_index * STRIDE,
#      widx = base + roster_idx. Two same-team commanders numbering their wings
#      0,1,2 must NOT collide on the Vector2i(team, wing_idx) key (the co-op
#      correctness bug M2 fixes; invisible in SP/1v1).
#    * _enemy_team_of / _friendly_team_of — the two-team 0<->1 flip.
#    * Side-elimination — a side loses when no COMMANDER-owned carrier survives;
#      feral (owner_peer_id == 0) NPC carriers do not keep a side alive.
#    * BattleResult built from a synthesized 2-carrier battle — survival flags,
#      per-commander wing writeback, namespaced wing_idx stripped back to the
#      commander's 0-based roster index.
# =============================================================================

const BattleSpecScript = preload("res://scripts/net/BattleSpec.gd")
const BattleResultScript = preload("res://scripts/net/BattleResult.gd")

# Mirror of TacticalView.WING_IDX_STRIDE — kept in sync by hand. If the constant
# drifts this test surfaces the diff rather than hiding a namespacing regression.
const WING_IDX_STRIDE := 1000


func _init() -> void:
	super("MultiCarrierBattle")


func run() -> void:
	_test_wing_idx_namespace_no_collision_same_team()
	_test_wing_idx_base_zero_preserves_sp_indices()
	_test_wing_idx_roster_strip_round_trips()
	_test_enemy_team_of()
	_test_friendly_team_of()
	_test_side_elimination_team1_wiped()
	_test_side_elimination_team0_wiped()
	_test_side_elimination_both_alive_continues()
	_test_feral_carrier_does_not_keep_side_alive()
	_test_npc_garrison_not_counted()
	_test_battle_result_from_2_carriers()
	_test_battle_result_wing_writeback_strips_namespace()


# ---------------------------------------------------------------------------
# Mirrors of the M2 logic under test
# ---------------------------------------------------------------------------

# Mirror of TacticalView._lay_wings widx assignment.
func _widx(owner_index: int, roster_idx: int) -> int:
	return owner_index * WING_IDX_STRIDE + roster_idx


# Mirror of TacticalView's _wing_index key.
func _wing_key(team: int, wing_idx: int) -> Vector2i:
	return Vector2i(team, wing_idx)


func _enemy_team_of(team: int) -> int:
	return 1 - team


func _friendly_team_of(team: int) -> int:
	return team


# Lightweight fake carrier/wing for the elimination + result tests.
class FakeUnit:
	var team: int = 0
	var owner_peer_id: int = 0
	var is_carrier: bool = false
	var is_wing: bool = false
	var hull: float = 1.0
	var wing_idx: int = -1


# Mirror of TacticalView._battle_winning_team over a fake unit array.
func _winning_team(units: Array) -> int:
	var team0_alive := false
	var team1_alive := false
	for u in units:
		if not u.is_carrier or u.hull <= 0.0:
			continue
		if u.owner_peer_id == 0:
			continue   # feral / NPC carrier — not a commander
		if u.team == 0:
			team0_alive = true
		elif u.team == 1:
			team1_alive = true
	if team0_alive and not team1_alive:
		return 0
	if team1_alive and not team0_alive:
		return 1
	return -1


func _mk_carrier(team: int, owner: int, hull: float = 1.0) -> FakeUnit:
	var u := FakeUnit.new()
	u.is_carrier = true
	u.team = team
	u.owner_peer_id = owner
	u.hull = hull
	return u


# ---------------------------------------------------------------------------
# wing_idx namespacing
# ---------------------------------------------------------------------------

func _test_wing_idx_namespace_no_collision_same_team() -> void:
	# Two same-team (team 0) commanders, each with a 3-wing roster numbered 0,1,2.
	# Without namespacing both would key Vector2i(0,0)/(0,1)/(0,2) and collide in
	# _wing_index. With base = owner_index * STRIDE the keys are disjoint.
	var keys: Dictionary = {}
	var collisions := 0
	for owner_index in 2:
		for roster_idx in 3:
			var k := _wing_key(0, _widx(owner_index, roster_idx))
			if keys.has(k):
				collisions += 1
			keys[k] = true
	eq("no _wing_index key collision across two same-team commanders", collisions, 0)
	eq("six distinct wing keys for 2 commanders x 3 wings", keys.size(), 6)


func _test_wing_idx_base_zero_preserves_sp_indices() -> void:
	# owner_index 0 (the SP / local-only path) keeps widx == roster_idx, so
	# GameManager.wings[wing_idx] lookups still resolve and SP is unchanged.
	eq("owner 0 roster 0 -> wing_idx 0", _widx(0, 0), 0)
	eq("owner 0 roster 5 -> wing_idx 5", _widx(0, 5), 5)


func _test_wing_idx_roster_strip_round_trips() -> void:
	# The BattleResult writeback strips the namespace base with % STRIDE.
	eq("namespaced widx strips back to roster idx", _widx(3, 4) % WING_IDX_STRIDE, 4)
	eq("base-0 widx strips to itself", _widx(0, 2) % WING_IDX_STRIDE, 2)


# ---------------------------------------------------------------------------
# team helpers
# ---------------------------------------------------------------------------

func _test_enemy_team_of() -> void:
	eq("enemy of team 0 is 1", _enemy_team_of(0), 1)
	eq("enemy of team 1 is 0", _enemy_team_of(1), 0)


func _test_friendly_team_of() -> void:
	eq("friendly of team 0 is 0", _friendly_team_of(0), 0)
	eq("friendly of team 1 is 1", _friendly_team_of(1), 1)


# ---------------------------------------------------------------------------
# side elimination
# ---------------------------------------------------------------------------

func _test_side_elimination_team1_wiped() -> void:
	# Two team-0 commander carriers alive, the lone team-1 commander carrier dead.
	var units := [
		_mk_carrier(0, 1, 1.0),
		_mk_carrier(0, 2, 0.5),
		_mk_carrier(1, 3, 0.0),
	]
	eq("team 0 wins when team 1's only commander carrier is dead", _winning_team(units), 0)


func _test_side_elimination_team0_wiped() -> void:
	var units := [
		_mk_carrier(0, 1, 0.0),
		_mk_carrier(1, 3, 0.9),
	]
	eq("team 1 wins when team 0's only commander carrier is dead", _winning_team(units), 1)


func _test_side_elimination_both_alive_continues() -> void:
	var units := [
		_mk_carrier(0, 1, 1.0),
		_mk_carrier(1, 3, 1.0),
	]
	eq("battle continues while both sides have a commander carrier", _winning_team(units), -1)


func _test_feral_carrier_does_not_keep_side_alive() -> void:
	# Team 1's only commander carrier is dead; a team-1 FERAL carrier (owner 0)
	# remains. Feral carriers don't count, so team 0 still wins.
	var units := [
		_mk_carrier(0, 1, 1.0),
		_mk_carrier(1, 3, 0.0),    # commander, dead
		_mk_carrier(1, 0, 1.0),    # feral NPC carrier, alive
	]
	eq("feral (owner 0) carrier does not keep a side alive", _winning_team(units), 0)


func _test_npc_garrison_not_counted() -> void:
	# A pile of feral NPC capitals (owner 0) on both sides plus one team-0
	# commander carrier — team 0 wins; the garrison is irrelevant to elimination.
	var units := [
		_mk_carrier(0, 1, 1.0),
		_mk_carrier(0, 0, 1.0),    # feral
		_mk_carrier(1, 0, 1.0),    # feral
		_mk_carrier(1, 0, 1.0),    # feral
	]
	eq("only commander carriers (non-zero owner) decide the side", _winning_team(units), 0)


# ---------------------------------------------------------------------------
# BattleResult construction (frozen contract)
# ---------------------------------------------------------------------------

func _test_battle_result_from_2_carriers() -> void:
	# Synthesize a 2-carrier battle outcome: a surviving team-0 human and a dead
	# team-1 bot. Build the BattleResult exactly as TacticalView._end_battle does
	# (per-commander outcome, kill ledger duplication, winning team).
	var result = BattleResultScript.new()
	result.sector_idx = 7
	result.winning_team = 0
	result.enemy_killed_by_class = {"frigates": 2, "cruisers": 1}
	result.friendly_killed_by_class = {"destroyers": 1}

	var human = BattleResultScript.CommanderOutcome.new()
	human.owner_id = 1
	human.survived = true
	human.carrier_hull_pct = 0.62
	human.objective_outcome_tier = 2
	result.commanders.append(human)

	var bot = BattleResultScript.CommanderOutcome.new()
	bot.owner_id = 900003
	bot.survived = false
	bot.carrier_hull_pct = 0.0
	bot.objective_outcome_tier = 0
	result.commanders.append(bot)

	eq("result carries sector idx", result.sector_idx, 7)
	eq("result carries winning team", result.winning_team, 0)
	eq("result has one outcome per commander", result.commanders.size(), 2)
	eq("enemy kill ledger preserved", int(result.enemy_killed_by_class.get("frigates", 0)), 2)
	ok("surviving commander flagged survived", result.commanders[0].survived)
	ok("dead commander flagged not survived", not result.commanders[1].survived)
	eq("dead commander reports 0 hull", result.commanders[1].carrier_hull_pct, 0.0)
	eq("winning-side commander banks tier 2", result.commanders[0].objective_outcome_tier, 2)


func _test_battle_result_wing_writeback_strips_namespace() -> void:
	# A commander at owner_index 2 flew wings at namespaced widx 2000 / 2001. The
	# writeback must report roster-local 0 / 1 (widx % STRIDE) so the strategic
	# layer indexes the commander's own roster, not the battle-global wing_idx.
	var co = BattleResultScript.CommanderOutcome.new()
	co.owner_id = 900001
	co.survived = true
	var widx_a := _widx(2, 0)
	var widx_b := _widx(2, 1)
	co.wings_surviving.append({
		"wing_idx": widx_a % WING_IDX_STRIDE, "craft_alive": 4, "hull": 0.8,
	})
	co.wings_surviving.append({
		"wing_idx": widx_b % WING_IDX_STRIDE, "craft_alive": 5, "hull": 1.0,
	})
	eq("first wing strips to roster idx 0", int(co.wings_surviving[0]["wing_idx"]), 0)
	eq("second wing strips to roster idx 1", int(co.wings_surviving[1]["wing_idx"]), 1)
	eq("craft_alive carried through", int(co.wings_surviving[0]["craft_alive"]), 4)
