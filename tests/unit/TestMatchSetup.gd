extends "res://tests/TestBase.gd"

# Multi-commander match-setup boot (M1). Asserts start_multi_commander_campaign
# maps the shared seat array onto the PlayerState registry correctly, places each
# commander on a side-appropriate sector, and is deterministic for a fixed seed.
# Also the single-player setup screen's seat array (MatchSetup.build_seats) and
# the factions it carries into the registry and the war state (specs/factions.md §3).

const MatchSetup = preload("res://scripts/ui/MatchSetup.gd")
const MatchBoot = preload("res://scripts/net/MatchBoot.gd")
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
	_test_one_seat_builder()
	_test_reserved_bot_id_window()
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


# ── The two seat ENTRY POINTS (RefactorPlan 5.5) ────────────────────────────
#
# There are two named build_seats — MatchSetup's (single-player setup screen)
# and MatchBoot's, re-exported as NetManager.build_seats (the MP lobby) — but
# since 5.5 only ONE implementation behind them: MatchBoot.seats_for, which
# mints every seat and numbers every bot. `_test_one_seat_builder` below pins
# that. This function stays as the characterization it always was: the four
# things the two entry points genuinely disagree about, each now expressed as
# an ARGUMENT to the shared builder rather than as a divergent code path.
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


# ── One seat builder (RefactorPlan 5.5) ─────────────────────────────────────
#
# After the unification there is a single implementation — MatchBoot.seats_for
# — and the two entry points differ only in what they feed it. So agreement is
# no longer confined to "the one case both can express": it holds across the
# whole bot-count / faction space, CO-OP INCLUDED. Co-op was the dangerous one,
# because the lobby's co-op path used to skip side 0's fill with a `continue`
# and so put BOT_PEER_BASE + 0 on side 1. That skip is now simply fill[0] == 0,
# which is also what the setup screen produces with friendly_bots == 0 — so the
# two are asserted to be the SAME ARRAY, not merely similar.
func _test_one_seat_builder() -> void:
	var cat: int = Factions.Id.CAVE_CATS
	var lyc: int = Factions.Id.LYCEUM

	# (a) Equal fill per side, every player faction, explicit enemy and RANDOM.
	# 4v4 with one human on side 0 caps at [3, 4], so bot counts up to 3 are a
	# fill the lobby and the setup screen both express.
	for player: int in Factions.COUNT:
		for enemy: int in [Factions.RANDOM, cat, lyc]:
			var roster: Array = [{"peer_id": 0, "team": 0, "name": "COMMANDER",
				"faction": player}]
			for bots: int in 4:
				var label := "%s vs %s / %d bots a side" % [
					Factions.tag(player), str(enemy), bots]
				eq("4v4 %s: both entry points, one array" % label,
					MatchSetup.build_seats(bots, bots, player, enemy, SEED),
					NetManager.build_seats(roster, "4v4", bots, SEED, enemy))

	# (b) CO-OP. The lobby's co-op seats humans on side 0 and the whole bot fill
	# on side 1; the setup screen reaches the identical array with 0 friendly
	# bots. Same seats, same bot ids, same sides — bot index 0 on side 1 in both.
	var solo: Array = [{"peer_id": 0, "team": 0, "name": "COMMANDER", "faction": cat}]
	for bots: int in [1, 2, 4]:
		var coop: Array = NetManager.build_seats(solo, "coop", bots, SEED, lyc)
		eq("coop %d bots: the setup screen's zero-friendly-fill is the same array" % bots,
			MatchSetup.build_seats(0, bots, cat, lyc, SEED), coop)
		eq("coop %d bots: BOT_PEER_BASE + 0 is still on side 1" % bots,
			[int(coop[1]["peer_id"]), int(coop[1]["side"])],
			[NetManager.BOT_PEER_BASE, 1])

	# (c) build_seats IS seats_for composed with the mode's fill rule — the one
	# property that makes the lobby a caller of the shared builder rather than a
	# second implementation of it. Three roster shapes: one human, two humans
	# split, two humans stacked on side 0 (the side-with-no-human case).
	var rosters: Array = [
		solo,
		[{"peer_id": 11, "team": 0, "name": "HOST", "faction": cat},
			{"peer_id": 22, "team": 1, "name": "JOINER", "faction": lyc}],
		[{"peer_id": 11, "team": 0, "name": "HOST", "faction": cat},
			{"peer_id": 22, "team": 0, "name": "WINGMAN", "faction": lyc}],
	]
	for ri: int in rosters.size():
		var roster: Array = rosters[ri]
		for mode: String in ["1v1", "2v2", "4v4", "coop"]:
			for bots: int in [0, 1, 3, 9]:
				for ai: int in [Factions.RANDOM, Factions.Id.LITANY]:
					var fill: Array[int] = MatchBoot.bot_fill_for_mode(roster, mode, bots)
					eq("roster %d / %s / %d bots / ai %d: seats_for + the fill rule"
						% [ri, mode, bots, ai],
						MatchBoot.build_seats(roster, mode, bots, SEED, ai),
						MatchBoot.seats_for(roster, fill, SEED, ai))

	# (d) The fill rule itself: the mode cap minus the humans already seated,
	# never below zero, and co-op's side 0 left empty on purpose.
	eq("1v1, one human on side 0: the single bot fills the other side",
		MatchBoot.bot_fill_for_mode(solo, "1v1", 3), [0, 1])
	eq("4v4, one human on side 0: 3 left there, 4 opposite",
		MatchBoot.bot_fill_for_mode(solo, "4v4", 9), [3, 4])
	eq("2v2, humans a side: one slot each",
		MatchBoot.bot_fill_for_mode(rosters[1], "2v2", 5), [1, 1])
	eq("2v2, both humans on side 0: side 0 is full, side 1 is empty",
		MatchBoot.bot_fill_for_mode(rosters[2], "2v2", 5), [0, 2])
	eq("coop never fills side 0", MatchBoot.bot_fill_for_mode(solo, "coop", 4), [0, 4])
	eq("a negative ask seats nothing", MatchBoot.bot_fill_for_mode(solo, "4v4", -2), [0, 0])

	# (e) The setup screen's literal, ASYMMETRIC fill — a shape no mode can
	# express — still numbers side 0's bots first off the one running counter.
	var lop: Array = MatchSetup.build_seats(1, 3, cat, lyc, SEED)
	eq("1 friendly + 3 enemy bots: five seats", lop.size(), 5)
	eq("...numbered side 0 first off one counter",
		[int(lop[1]["peer_id"]), int(lop[1]["side"]), int(lop[2]["peer_id"]),
			int(lop[2]["side"]), int(lop[4]["peer_id"]), int(lop[4]["side"])],
		[NetManager.BOT_PEER_BASE, 0, NetManager.BOT_PEER_BASE + 1, 1,
			NetManager.BOT_PEER_BASE + 3, 1])
	eq("...and the names follow that same index",
		[String(lop[1]["name"]), String(lop[4]["name"])], ["BOT 1", "BOT 4"])


# The bot-id window is reserved, and the host defends it: an ENet client picks
# its OWN id (a 31-bit draw that avoids only 0 and 1), so one can in principle
# land on a bot seat. Vanishingly unlikely, cheap to refuse — but the refusal
# itself is in NetManager._on_peer_connected, which only a real ENet connection
# reaches, so what is testable here is the predicate's boundaries.
func _test_reserved_bot_id_window() -> void:
	var base: int = NetManager.BOT_PEER_BASE
	var span: int = NetManager.BOT_PEER_SPAN
	ok("the span covers both sides at full capacity",
		span >= 2 * NetManager.MAX_CLIENTS)
	ok("the base is reserved", NetManager.is_reserved_peer_id(base))
	ok("the last bot id is reserved", NetManager.is_reserved_peer_id(base + span - 1))
	ok("one below the base is not", not NetManager.is_reserved_peer_id(base - 1))
	ok("one past the span is not", not NetManager.is_reserved_peer_id(base + span))
	ok("the host peer is not", not NetManager.is_reserved_peer_id(1))
	ok("the single-player local commander is not", not NetManager.is_reserved_peer_id(0))
	# Every bot id a lobby asking for the maximum fill can mint sits inside the
	# window, and no human seat does — which is what makes the window's one
	# comparison a sufficient test for "this peer would collide with a bot".
	var lobby_roster: Array = [
		{"peer_id": 1, "team": 0, "name": "HOST"},
		{"peer_id": 1234567890, "team": 1, "name": "JOINER"}]
	var reserved_ok := true
	var bots_seen := 0
	for mode: String in ["4v4", "coop"]:
		for seat: Dictionary in NetManager.build_seats(lobby_roster, mode,
				NetManager.MAX_CLIENTS, SEED):
			var reserved: bool = NetManager.is_reserved_peer_id(int(seat["peer_id"]))
			if bool(seat["is_bot"]):
				bots_seen += 1
				reserved_ok = reserved_ok and reserved
			else:
				reserved_ok = reserved_ok and not reserved
	ok("every bot seat lands in the window, no human seat does", reserved_ok)
	ok("...over a fill that actually mints bots", bots_seen >= NetManager.MAX_CLIENTS)
