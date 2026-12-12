extends "res://tests/TestBase.gd"

# Multi-commander match-setup boot (M1). Asserts start_multi_commander_campaign
# maps the shared seat array onto the PlayerState registry correctly, places each
# commander on a side-appropriate sector, and is deterministic for a fixed seed.
# Also the single-player setup screen's seat array (MatchSetup.build_seats) and
# the factions it carries into the registry and the war state (specs/factions.md §3).

const MatchSetup = preload("res://scripts/ui/MatchSetup.gd")
const Factions = preload("res://scripts/data/Factions.gd")

const SEED := 12345
const SECTORS := 18


func _init() -> void:
	super("MatchSetup")


func run() -> void:
	_test_seat_to_playerstate_mapping()
	_test_distinct_rosters()
	_test_deterministic_placement()
	_test_local_human_mirrors_flat_fields()
	_test_setup_seats_carry_factions()
	_test_setup_random_enemy_faction()
	_test_seats_without_faction_are_federation()
	_test_seat_builders_agree_where_they_overlap()
	WarStateManager.side_factions = [Factions.DEFAULT, Factions.DEFAULT]


func _make_gm() -> Node:
	return load("res://scripts/autoloads/GameManager.gd").new()


func _seats() -> Array:
	# 2 friendly (1 human + 1 bot) vs 2 enemy bots.
	return [
		{"peer_id": 0,       "side": 0, "team": 0, "is_bot": false, "name": "COMMANDER"},
		{"peer_id": 1000000, "side": 0, "team": 0, "is_bot": true,  "name": "BOT 1"},
		{"peer_id": 1000001, "side": 1, "team": 1, "is_bot": true,  "name": "BOT 2"},
		{"peer_id": 1000002, "side": 1, "team": 1, "is_bot": true,  "name": "BOT 3"},
	]


func _test_seat_to_playerstate_mapping() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, _seats())

	eq("4 commanders registered", gm.commanders().size(), 4)
	eq("2 friendly commanders", gm.friendly_commanders().size(), 2)
	eq("2 enemy commanders", gm.enemy_commanders().size(), 2)

	var human: PlayerState = gm.player(0)
	eq("human side 0", human.side, 0)
	eq("human team 0", human.team, 0)
	ok("human not a bot", not human.is_bot)
	eq("human commander_id mirrors peer_id", human.commander_id, 0)
	eq("human name", human.display_name, "COMMANDER")

	var bot: PlayerState = gm.player(1000002)
	eq("enemy bot side 1", bot.side, 1)
	ok("enemy bot is_bot", bot.is_bot)
	eq("enemy bot commander_id", bot.commander_id, 1000002)
	gm.free()


func _test_distinct_rosters() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, _seats())

	var human: PlayerState = gm.player(0)
	var bot: PlayerState = gm.player(1000000)
	ok("human has a roster", human.wings.size() > 0)
	ok("bot has a roster", bot.wings.size() > 0)
	# Same airframe loadout, but distinct pilots (seed salted by peer_id).
	var human_cs: String = human.wings[0].pilot.callsign
	var bot_cs: String = bot.wings[0].pilot.callsign
	ok("rosters seeded distinctly (lead callsign differs or names differ)",
		human_cs != bot_cs or human.wings[0].pilot.pilot_name != bot.wings[0].pilot.pilot_name)
	ok("commander has a default deploy set", human.deployed_wing_indices.size() > 0)
	gm.free()


func _test_deterministic_placement() -> void:
	var gm_a: Node = _make_gm()
	gm_a.local_peer_id = 0
	gm_a.start_multi_commander_campaign(SECTORS, SEED, _seats())
	var pos_a := _positions(gm_a)
	gm_a.free()

	var gm_b: Node = _make_gm()
	gm_b.local_peer_id = 0
	gm_b.start_multi_commander_campaign(SECTORS, SEED, _seats())
	var pos_b := _positions(gm_b)
	gm_b.free()

	eq("placement is deterministic across boots (same seed)", pos_a, pos_b)

	# First commander on each side anchors at HQ / enemy origin.
	eq("friendly human anchors at HQ", int(pos_a[0]), WarStateManager.hq_index())
	# The enemy-origin index is recomputed off the freshly-(re)started campaign.
	ok("enemy bot 2 placed on a valid sector",
		int(pos_a[1000001]) >= 0 and int(pos_a[1000001]) < SECTORS)


func _positions(gm: Node) -> Dictionary:
	var out: Dictionary = {}
	for ps in gm.commanders():
		out[ps.peer_id] = ps.current_sector_idx
	return out


func _test_local_human_mirrors_flat_fields() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, _seats())
	var human: PlayerState = gm.player(0)
	eq("flat current_sector_idx mirrors local commander",
		gm.current_sector_idx, human.current_sector_idx)
	eq("flat wings mirror local commander roster",
		gm.wings.size(), human.wings.size())
	eq("WarStateManager occupied sector mirrors local human",
		WarStateManager.current_sector_idx, gm.current_sector_idx)
	gm.free()


# ── Factions ────────────────────────────────────────────────────────────────

# The setup screen's seats: the human's pick on the human and on friendly bots,
# the enemy pick on every enemy bot — and the same ids on the registry, the
# flat local field and the war state once the campaign boots.
func _test_setup_seats_carry_factions() -> void:
	var cat: int = Factions.Id.CAVE_CATS
	var lyc: int = Factions.Id.LYCEUM
	var seats: Array = MatchSetup.build_seats(1, 2, cat, lyc, SEED)
	eq("1 human + 1 friendly bot + 2 enemy bots", seats.size(), 4)
	eq("human seat is the local commander", int(seats[0]["peer_id"]), 0)
	ok("human seat is not a bot", not bool(seats[0]["is_bot"]))
	var sides_ok := true
	var factions_ok := true
	for seat: Dictionary in seats:
		var want: int = cat if int(seat["side"]) == 0 else lyc
		factions_ok = factions_ok and int(seat["faction"]) == want
		sides_ok = sides_ok and int(seat["team"]) == int(seat["side"])
	ok("friendly seats carry the player's faction, enemy seats the enemy's", factions_ok)
	ok("every seat's team is its side", sides_ok)
	eq("seat order: friendly seats first", [int(seats[1]["side"]), int(seats[2]["side"])], [0, 1])

	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, seats)
	var registry_ok := true
	for seat: Dictionary in seats:
		var ps: PlayerState = gm.player(int(seat["peer_id"]))
		registry_ok = registry_ok and ps.faction == int(seat["faction"])
	ok("every PlayerState carries its seat's faction", registry_ok)
	eq("local commander's flat faction", gm.faction, cat)
	eq("side factions are [player, enemy]", WarStateManager.side_factions, [cat, lyc])
	gm.free()

	# A mirror match is a legal explicit pick.
	var mirror: Array = MatchSetup.build_seats(0, 1, lyc, lyc, SEED)
	eq("explicit mirror match keeps the enemy on the picked faction",
		int(mirror[1]["faction"]), lyc)
	# A faction id nothing defines cannot reach a seat.
	eq("an unknown player faction seats as Federation",
		int(MatchSetup.build_seats(0, 1, 99, lyc, SEED)[0]["faction"]), Factions.DEFAULT)


# Enemy on RANDOM: one faction for the whole enemy side, taken from the seed,
# never the player's, and never the RANDOM sentinel itself.
func _test_setup_random_enemy_faction() -> void:
	for player: int in Factions.COUNT:
		var seats: Array = MatchSetup.build_seats(0, 3, player, Factions.RANDOM, SEED)
		var again: Array = MatchSetup.build_seats(0, 3, player, Factions.RANDOM, SEED)
		var tag: String = Factions.tag(player)
		eq("RANDOM enemy vs %s: same seed, same seats" % tag, again, seats)
		var enemy: int = int(seats[1]["faction"])
		ok("RANDOM enemy vs %s is a real faction" % tag, Factions.is_valid(enemy))
		ok("RANDOM enemy vs %s is not the player's faction" % tag, enemy != player)
		ok("RANDOM enemy vs %s: every enemy bot flies it" % tag,
			int(seats[2]["faction"]) == enemy and int(seats[3]["faction"]) == enemy)
		var seen: Dictionary = {}
		for seed_val: int in range(1, 201):
			seen[int(MatchSetup.build_seats(0, 1, player, Factions.RANDOM, seed_val)[1]["faction"])] = true
		ok("RANDOM enemy vs %s is never the player's over 200 seeds" % tag,
			not seen.has(player))
		eq("RANDOM enemy vs %s covers the other three" % tag, seen.size(), Factions.COUNT - 1)

	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	var seats: Array = MatchSetup.build_seats(1, 1, Factions.Id.LITANY, Factions.RANDOM, SEED)
	gm.start_multi_commander_campaign(SECTORS, SEED, seats)
	eq("RANDOM enemy reaches side_factions as a real id",
		WarStateManager.side_factions,
		[Factions.Id.LITANY, Factions.seeded_pick(SEED, 1, Factions.Id.LITANY)])
	gm.free()


# A seat array from before factions existed boots an all-Federation campaign.
func _test_seats_without_faction_are_federation() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 0
	gm.start_multi_commander_campaign(SECTORS, SEED, _seats())
	var all_fed := true
	for ps in gm.commanders():
		all_fed = all_fed and ps.faction == Factions.DEFAULT
	ok("seats without a faction key: every commander is Federation", all_fed)
	eq("seats without a faction key: local faction", gm.faction, Factions.DEFAULT)
	eq("seats without a faction key: both sides Federation",
		WarStateManager.side_factions, [Factions.DEFAULT, Factions.DEFAULT])
	gm.free()


# ── The two seat builders (pins RefactorPlan 5.5) ───────────────────────────
#
# There are two build_seats: MatchSetup's (single-player setup screen) and
# MatchBoot's, re-exported as NetManager.build_seats (the MP lobby). Unifying
# them is a later step; this characterizes TODAY'S behaviour so the unification
# has something to be checked against. Both mint bot ids the SAME way —
# BOT_PEER_BASE + a running index that starts at 0 and numbers side 0 before
# side 1 — and for the case both can express they produce byte-identical seats.
# Everything that differs is listed below; nothing else does.
func _test_seat_builders_agree_where_they_overlap() -> void:
	var cat: int = Factions.Id.CAVE_CATS
	var lyc: int = Factions.Id.LYCEUM
	var base: int = NetManager.BOT_PEER_BASE
	# The overlapping case: exactly one human, on side 0, equal bot fill per side.
	var roster: Array = [{"peer_id": 0, "team": 0, "name": "COMMANDER", "faction": cat}]
	var lobby: Array = NetManager.build_seats(roster, "4v4", 2, SEED, lyc)
	var setup: Array = MatchSetup.build_seats(2, 2, cat, lyc, SEED)
	eq("1 human + 2 bots a side: both builders agree exactly", setup, lobby)
	eq("bot ids are BOT_PEER_BASE + running index, side 0 numbered first",
		[int(lobby[1]["peer_id"]), int(lobby[2]["peer_id"]),
			int(lobby[3]["peer_id"]), int(lobby[4]["peer_id"])],
		[base, base + 1, base + 2, base + 3])
	eq("...and the sides follow that index", [int(lobby[1]["side"]),
		int(lobby[2]["side"]), int(lobby[3]["side"]), int(lobby[4]["side"])],
		[0, 0, 1, 1])

	# Divergence 1 — the human seats. The lobby seats EVERY roster entry under
	# its real ENet peer id and lobby name; the setup screen always seats exactly
	# one local human, as peer 0 / "COMMANDER".
	var two_humans: Array = NetManager.build_seats([
		{"peer_id": 1, "team": 0, "name": "HOST", "faction": cat},
		{"peer_id": 2, "team": 1, "name": "JOINER", "faction": lyc}], "2v2", 1, SEED)
	eq("lobby: a human seat keeps its peer id", int(two_humans[0]["peer_id"]), 1)
	eq("lobby: ...and its lobby name", String(two_humans[1]["name"]), "JOINER")
	eq("setup screen: the local human is always peer 0", int(setup[0]["peer_id"]), 0)
	eq("setup screen: ...named COMMANDER", String(setup[0]["name"]), "COMMANDER")

	# Divergence 2 — the fill cap. The lobby trims each side's bot fill to the
	# mode's per-side capacity minus its humans; the setup screen seats the
	# counts it is given.
	var tight: Array = NetManager.build_seats(roster, "1v1", 3, SEED, lyc)
	eq("lobby 1v1: 3 bots asked, the mode seats 1", tight.size(), 2)
	eq("lobby 1v1: the one bot fills the human-less side", int(tight[1]["side"]), 1)
	eq("setup screen: 3 bots a side are seated as asked",
		MatchSetup.build_seats(3, 3, cat, lyc, SEED).size(), 7)

	# Divergence 3 — coop. The lobby's coop skips side 0's fill entirely (the
	# bots ARE the enemy), so bot index 0 lands on side 1; the setup screen has
	# no coop mode and always numbers friendly bots first.
	var coop: Array = NetManager.build_seats(roster, "coop", 2, SEED, lyc)
	eq("lobby coop: humans + enemy bots only", coop.size(), 3)
	eq("lobby coop: bot index 0 sits on side 1", int(coop[1]["peer_id"]), base)
	eq("lobby coop: ...on side 1", int(coop[1]["side"]), 1)

	# Divergence 4 — the faction inputs. Same RULE (a side takes its first
	# human's faction, a human-less side takes the choice / a seeded pick), but
	# the lobby reads it off the roster while the setup screen is handed the two
	# picks directly. Same answer for the same match.
	eq("both resolve the human-less side the same way on RANDOM",
		[int(MatchSetup.build_seats(0, 1, cat, Factions.RANDOM, SEED)[1]["faction"])],
		[int(NetManager.build_seats(roster, "4v4", 1, SEED,
			Factions.RANDOM)[2]["faction"])])
