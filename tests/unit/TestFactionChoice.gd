extends "res://tests/TestBase.gd"

# Choosing a faction (specs/factions.md §3, work package F0b). Everything here
# is the path a chosen faction id takes from a picker to the contract fields
# (PlayerState.faction, GameManager.faction, WarStateManager.side_factions):
#
#   1. Factions.seeded_pick / resolve_choice: pure in the seed, never the
#      excluded faction, reaches every other one.
#   2. A lobby roster entry: a missing or unknown faction reads as Federation.
#   3. The lobby pick: recorded before a session exists, written host-side into
#      the picker's own entry, frozen once the match seed is drawn.
#   4. Seat building: a human seat carries its own pick, a bot its side's first
#      human's, and a side with no human a seeded pick from the match seed.
#   5. Two simulated clients (different local peer, same lobby inputs) boot the
#      same seats, registry factions and side factions, in a campaign and in a
#      skirmish.
#   6. Single-player new_campaign with an explicit and a RANDOM enemy faction.
#   7. The host's AI side faction (NetManager.ai_side_faction): RANDOM is the
#      seeded pick unchanged, an explicit faction lands on every side with no
#      human and on no side with one, only the host can set it, and only until
#      the match seed is drawn.

const Factions = preload("res://scripts/data/Factions.gd")

const SEED: int = 424242
const SECTORS: int = 12
const HOST_PID := 1
const CLIENT_PID := 2
const THIRD_PID := 3

const FED: int = Factions.Id.FEDERATION
const CAT: int = Factions.Id.CAVE_CATS
const LYC: int = Factions.Id.LYCEUM
const LIT: int = Factions.Id.LITANY


func _init() -> void:
	super("FactionChoice")


func run() -> void:
	_test_seeded_pick()
	_test_roster_entry_defaults()
	_test_lobby_pick()
	_test_build_seats_bot_rule()
	_test_two_clients_agree(NetManager.KIND_CAMPAIGN, "2v2", _versus_roster(), 1)
	_test_two_clients_agree(NetManager.KIND_SKIRMISH, "1v1", _versus_roster(), 0)
	_test_two_clients_agree(NetManager.KIND_CAMPAIGN, "coop", _coop_roster(), 1)
	_test_two_clients_agree(NetManager.KIND_CAMPAIGN, "coop", _coop_roster(), 0)
	_test_two_clients_agree(NetManager.KIND_SKIRMISH, "coop", _coop_roster(), 0)
	_test_single_player_new_campaign()
	_test_ai_side_default_is_seeded_pick()
	_test_ai_side_explicit()
	_test_ai_side_setting_rules()
	_cleanup()


# ── Harness ─────────────────────────────────────────────────────────────────

# Finalized lobby roster, one human per side with different picks.
func _versus_roster() -> Array:
	return [
		{"peer_id": HOST_PID,   "team": 0, "name": "HOST",   "faction": CAT},
		{"peer_id": CLIENT_PID, "team": 1, "name": "JOINER", "faction": LIT},
	]


# Co-op: both humans on side 0 with different picks; side 1 has no human. Also
# the roster of a two-player 2v2 campaign: team 0 fills first, so both humans
# share side 0 and side 1 is all bots.
func _coop_roster() -> Array:
	return [
		{"peer_id": HOST_PID,   "team": 0, "name": "HOST",   "faction": LYC},
		{"peer_id": CLIENT_PID, "team": 0, "name": "JOINER", "faction": CAT},
	]


# NetManager as `local_pid` sees it after the start handshake, without a socket;
# then the match's starting state, built as NetManager._begin_local builds it.
# `ai_choice` is the host's AI side faction as the start handshake delivered it.
func _fake_client(kind: String, local_pid: int, mode: String, roster: Array,
		bots: int, ai_choice: int = Factions.RANDOM) -> void:
	NetManager._active = true
	NetManager._is_host = local_pid == HOST_PID
	NetManager.match_kind = kind
	NetManager.match_mode = mode
	NetManager.match_seed = SEED
	NetManager.bots_per_team = bots
	NetManager.ai_side_faction = ai_choice
	NetManager.players = roster
	NetManager.local_peer_id = local_pid
	NetManager.seats = NetManager.build_seats(roster, mode, bots, SEED, ai_choice) \
		if kind == NetManager.KIND_CAMPAIGN else []
	GameManager.players.clear()
	NetManager.boot_match_state(SEED, roster)


func _cleanup() -> void:
	NetManager._active = false
	NetManager._is_host = false
	NetManager.players = []
	NetManager.match_mode = ""
	NetManager.match_kind = ""
	NetManager.match_seed = 0
	NetManager.seats = []
	NetManager.bots_per_team = 0
	NetManager.ai_side_faction = Factions.RANDOM
	NetManager.local_peer_id = 0
	NetManager._local_faction = Factions.DEFAULT
	GameManager.local_peer_id = 0
	GameManager.players.clear()
	GameManager.faction = Factions.DEFAULT
	WarStateManager.side_factions = [Factions.DEFAULT, Factions.DEFAULT]


# What a booted client holds: every commander's faction (registry order), the
# two side factions and the seat list. None of it may depend on the local peer.
func _boot_snapshot() -> Dictionary:
	var registry: Array = []
	for ps in GameManager.commanders():
		registry.append([ps.peer_id, ps.faction])
	return {
		"registry": registry,
		"sides": WarStateManager.side_factions.duplicate(),
		"seats": NetManager.seats.duplicate(true),
	}


func _seat_factions(seats: Array) -> Dictionary:
	var out: Dictionary = {}
	for seat: Dictionary in seats:
		out[int(seat["peer_id"])] = int(seat["faction"])
	return out


# ── 1. Seeded pick ──────────────────────────────────────────────────────────

func _test_seeded_pick() -> void:
	var stable := true
	var never_excluded := true
	var always_valid := true
	for exclude: int in [-1, FED, CAT, LYC, LIT]:
		var seen: Dictionary = {}
		for seed_val: int in range(1, 201):
			for side: int in [0, 1]:
				var pick: int = Factions.seeded_pick(seed_val, side, exclude)
				seen[pick] = true
				stable = stable and pick == Factions.seeded_pick(seed_val, side, exclude)
				never_excluded = never_excluded and pick != exclude
				always_valid = always_valid and Factions.is_valid(pick)
		var want: int = Factions.COUNT if exclude < 0 else Factions.COUNT - 1
		eq("seeded pick reaches every allowed faction (exclude %d)" % exclude,
			seen.size(), want)
	ok("seeded pick is a pure function of seed and side", stable)
	ok("seeded pick never returns the excluded faction", never_excluded)
	ok("seeded pick is always a real faction", always_valid)

	eq("an explicit choice passes through resolve_choice",
		Factions.resolve_choice(LIT, SEED, 1, LIT), LIT)
	eq("RANDOM resolves to the seeded pick",
		Factions.resolve_choice(Factions.RANDOM, SEED, 1, CAT),
		Factions.seeded_pick(SEED, 1, CAT))
	ok("RANDOM is not a faction id", not Factions.is_valid(Factions.RANDOM))


# ── 2. Roster entry ─────────────────────────────────────────────────────────

func _test_roster_entry_defaults() -> void:
	var bare := {"peer_id": 7, "team": 0, "name": "OLD"}
	eq("roster entry without a faction reads as Federation",
		NetManager.entry_faction(bare), FED)
	eq("its tag is the Federation's", NetManager.entry_faction_tag(bare), "FED")
	eq("an unknown faction id reads as Federation",
		NetManager.entry_faction({"peer_id": 7, "team": 0, "name": "X", "faction": 99}), FED)
	eq("a real faction id reads back",
		NetManager.entry_faction({"peer_id": 7, "team": 0, "name": "X", "faction": LYC}), LYC)

	NetManager.players = [bare, {"peer_id": 8, "team": 1, "name": "NEW", "faction": LIT}]
	eq("faction_of: entry without a faction", NetManager.faction_of(7), FED)
	eq("faction_of: entry with a faction", NetManager.faction_of(8), LIT)
	eq("faction_of: peer not in the roster", NetManager.faction_of(999), FED)
	NetManager.players = []


# ── 3. Lobby pick ───────────────────────────────────────────────────────────

func _test_lobby_pick() -> void:
	# Before a session exists the pick is only recorded; host_game / join_game
	# carry it into the roster.
	NetManager.set_faction(LYC)
	eq("pick made before hosting is remembered", NetManager._local_faction, LYC)
	NetManager.set_faction(99)
	eq("an unknown id does not replace the pick", NetManager._local_faction, LYC)
	NetManager.set_faction(Factions.RANDOM)
	eq("RANDOM is not a lobby pick", NetManager._local_faction, LYC)

	# Host-side write into the picker's own entry.
	NetManager.players = [
		{"peer_id": HOST_PID,   "team": 0, "name": "HOST",   "faction": FED},
		{"peer_id": CLIENT_PID, "team": 0, "name": "JOINER", "faction": FED},
	]
	NetManager._ready_set = {CLIENT_PID: true}
	ok("a new pick changes the roster", NetManager._apply_faction(CLIENT_PID, CAT))
	eq("the picker's entry carries it", NetManager.faction_of(CLIENT_PID), CAT)
	eq("nobody else's entry moves", NetManager.faction_of(HOST_PID), FED)
	ok("the same pick again is not a change", not NetManager._apply_faction(CLIENT_PID, CAT))
	ok("an unknown id is refused", not NetManager._apply_faction(CLIENT_PID, 99))
	ok("a peer outside the roster is refused", not NetManager._apply_faction(THIRD_PID, LIT))
	eq("the roster kept its size", NetManager.players.size(), 2)
	eq("a pick leaves the ready ledger alone", NetManager._ready_set, {CLIENT_PID: true})

	# The roster is sim input once the match seed is drawn.
	NetManager.match_seed = SEED
	ok("a pick after match start is refused", not NetManager._apply_faction(CLIENT_PID, LIT))
	eq("the roster is unchanged by it", NetManager.faction_of(CLIENT_PID), CAT)
	NetManager.match_seed = 0
	NetManager.players = []
	NetManager._ready_set = {}
	NetManager._local_faction = Factions.DEFAULT


# ── 4. Seats ────────────────────────────────────────────────────────────────

func _test_build_seats_bot_rule() -> void:
	# One human per side: each side's bot flies that human's faction.
	var seats: Array = NetManager.build_seats(_versus_roster(), "2v2", 1, SEED)
	var by_pid: Dictionary = _seat_factions(seats)
	eq("2v2 + 1 bot per side: four seats", seats.size(), 4)
	eq("host seat carries the host's pick", int(by_pid[HOST_PID]), CAT)
	eq("joiner seat carries the joiner's pick", int(by_pid[CLIENT_PID]), LIT)
	eq("side 0 bot flies side 0's human faction",
		int(by_pid[NetManager.BOT_PEER_BASE]), CAT)
	eq("side 1 bot flies side 1's human faction",
		int(by_pid[NetManager.BOT_PEER_BASE + 1]), LIT)

	# Two humans on a side with different picks: allies differ, and the bots
	# follow the FIRST human in roster order.
	var mixed: Array = [
		{"peer_id": HOST_PID,   "team": 0, "name": "A", "faction": LIT},
		{"peer_id": CLIENT_PID, "team": 1, "name": "B", "faction": LYC},
		{"peer_id": THIRD_PID,  "team": 0, "name": "C", "faction": FED},
	]
	by_pid = _seat_factions(NetManager.build_seats(mixed, "4v4", 2, SEED))
	eq("second human on a side keeps its own pick", int(by_pid[THIRD_PID]), FED)
	var side0_bots_follow_first := true
	var side1_bots_follow_first := true
	for seat: Dictionary in NetManager.build_seats(mixed, "4v4", 2, SEED):
		if not bool(seat["is_bot"]):
			continue
		if int(seat["side"]) == 0:
			side0_bots_follow_first = side0_bots_follow_first and int(seat["faction"]) == LIT
		else:
			side1_bots_follow_first = side1_bots_follow_first and int(seat["faction"]) == LYC
	ok("side 0 bots follow the side's first human", side0_bots_follow_first)
	ok("side 1 bots follow the side's first human", side1_bots_follow_first)

	# Co-op: side 1 has no human, so its bots take the seeded pick, which is
	# never side 0's faction and is the same for every bot on the side.
	var coop: Array = NetManager.build_seats(_coop_roster(), "coop", 2, SEED)
	var want: int = Factions.seeded_pick(SEED, 1, LYC)
	var bot_count := 0
	var all_seeded := true
	for seat: Dictionary in coop:
		if bool(seat["is_bot"]):
			bot_count += 1
			all_seeded = all_seeded and int(seat["faction"]) == want
	eq("co-op + 2 bots: two enemy bot seats", bot_count, 2)
	ok("a human-less side's bots take the seeded pick", all_seeded)
	ok("the seeded side never flies the opposing side's faction", want != LYC)
	var coop_sides: Array[int] = NetManager.side_factions_of(_coop_roster(), SEED)
	eq("side factions: first human, then the seeded pick",
		[coop_sides[0], coop_sides[1]], [LYC, want])

	# The pick moves with the match seed and with nothing else.
	var seen: Dictionary = {}
	for seed_val: int in range(1, 101):
		seen[NetManager.side_factions_of(_coop_roster(), seed_val)[1]] = true
	eq("over many seeds the human-less side flies each other faction",
		seen.size(), Factions.COUNT - 1)
	eq("same roster and seed: same seats", NetManager.build_seats(_coop_roster(), "coop", 2, SEED), coop)

	# A roster from before factions existed.
	var old: Array = [
		{"peer_id": HOST_PID,   "team": 0, "name": "HOST"},
		{"peer_id": CLIENT_PID, "team": 1, "name": "JOINER"},
	]
	var all_fed := true
	for seat: Dictionary in NetManager.build_seats(old, "2v2", 1, SEED):
		all_fed = all_fed and int(seat["faction"]) == FED
	ok("a roster without factions seats everyone as Federation", all_fed)


# ── 5. Two clients ──────────────────────────────────────────────────────────

func _test_two_clients_agree(kind: String, mode: String, roster: Array, bots: int,
		ai_choice: int = Factions.RANDOM) -> void:
	var label := "%s %s bots=%d" % [kind, mode, bots]
	if Factions.is_valid(ai_choice):
		label += " ai=%s" % Factions.tag(ai_choice)
	var want_sides: Array[int] = NetManager.side_factions_of(roster, SEED, ai_choice)

	_fake_client(kind, HOST_PID, mode, roster.duplicate(true), bots, ai_choice)
	var on_host: Dictionary = _boot_snapshot()
	eq("%s: host's own faction is its pick" % label,
		GameManager.faction, NetManager.entry_faction(roster[0]))

	_fake_client(kind, CLIENT_PID, mode, roster.duplicate(true), bots, ai_choice)
	var on_client: Dictionary = _boot_snapshot()
	eq("%s: client's own faction is its pick" % label,
		GameManager.faction, NetManager.entry_faction(roster[1]))

	eq("%s: both clients build the same seats" % label,
		on_client["seats"], on_host["seats"])
	eq("%s: both clients hold the same commander factions" % label,
		on_client["registry"], on_host["registry"])
	eq("%s: both clients hold the same side factions" % label,
		on_client["sides"], on_host["sides"])
	eq("%s: side factions follow the roster and the seed" % label,
		on_host["sides"], [want_sides[0], want_sides[1]])

	# Every human commander flies its roster pick; every bot its seat's faction.
	var humans_ok := true
	for p: Dictionary in roster:
		var ps: PlayerState = GameManager.player(int(p["peer_id"]))
		humans_ok = humans_ok and ps.faction == NetManager.entry_faction(p)
	ok("%s: every human PlayerState carries its roster pick" % label, humans_ok)
	var bots_ok := true
	for seat: Dictionary in NetManager.seats:
		var ps: PlayerState = GameManager.player(int(seat["peer_id"]))
		bots_ok = bots_ok and ps.faction == int(seat["faction"])
		if bool(seat["is_bot"]):
			bots_ok = bots_ok and ps.faction == want_sides[int(seat["side"])]
	ok("%s: every seated PlayerState carries its seat's faction" % label, bots_ok)
	_cleanup()


# ── 6. Single-player ────────────────────────────────────────────────────────

func _test_single_player_new_campaign() -> void:
	var gm: Node = load("res://scripts/autoloads/GameManager.gd").new()
	gm.local_peer_id = 0

	# Explicit enemy, including a mirror match: both ids arrive as picked.
	for pair: Array in [[CAT, LYC], [LYC, FED], [LIT, LIT]]:
		var enemy: int = Factions.resolve_choice(int(pair[1]), SEED, 1, int(pair[0]))
		gm.new_campaign(SECTORS, SEED, int(pair[0]), enemy)
		eq("explicit %s vs %s: side factions" % [Factions.tag(pair[0]), Factions.tag(pair[1])],
			WarStateManager.side_factions, [int(pair[0]), int(pair[1])])
		eq("explicit %s vs %s: the player's own faction" % [Factions.tag(pair[0]), Factions.tag(pair[1])],
			gm.faction, int(pair[0]))

	# RANDOM enemy: the same seed gives the same enemy, never the player's own.
	for player: int in Factions.COUNT:
		var enemy_a: int = Factions.resolve_choice(Factions.RANDOM, SEED, 1, player)
		gm.new_campaign(SECTORS, SEED, player, enemy_a)
		var sides_a: Array = WarStateManager.side_factions.duplicate()
		var enemy_b: int = Factions.resolve_choice(Factions.RANDOM, SEED, 1, player)
		gm.new_campaign(SECTORS, SEED, player, enemy_b)
		eq("RANDOM enemy for %s is the same on a second boot of the seed" % Factions.tag(player),
			WarStateManager.side_factions, sides_a)
		eq("RANDOM enemy for %s: the player keeps the picked faction" % Factions.tag(player),
			int(sides_a[0]), player)
		ok("RANDOM enemy for %s is a real faction, not the player's" % Factions.tag(player),
			Factions.is_valid(int(sides_a[1])) and int(sides_a[1]) != player)

	# Across seeds the RANDOM enemy is each of the other three and never ours.
	for player: int in Factions.COUNT:
		var seen: Dictionary = {}
		for seed_val: int in range(1, 201):
			seen[Factions.resolve_choice(Factions.RANDOM, seed_val, 1, player)] = true
		ok("RANDOM enemy for %s is never %s over 200 seeds" % [Factions.tag(player), Factions.tag(player)],
			not seen.has(player))
		eq("RANDOM enemy for %s covers the other three" % Factions.tag(player),
			seen.size(), Factions.COUNT - 1)
	gm.free()


# ── 7. The host's AI side faction ───────────────────────────────────────────

# The first human of `side` in roster order, or -1 when the side has none.
func _first_human_faction(roster: Array, side: int) -> int:
	for p: Dictionary in roster:
		if int(p["team"]) == side:
			return NetManager.entry_faction(p)
	return -1


# RANDOM (the default) is the rule from before the setting existed: a side with
# no human flies the seeded pick, never the opposing side's faction.
func _test_ai_side_default_is_seeded_pick() -> void:
	eq("the setting starts on RANDOM", NetManager.ai_side_faction, Factions.RANDOM)
	var same_as_before := true
	var default_is_random := true
	var seats_same := true
	for seed_val: int in range(1, 101):
		for roster: Array in [_coop_roster(), _versus_roster()]:
			var sides: Array[int] = NetManager.side_factions_of(roster, seed_val)
			var explicit_random: Array[int] = NetManager.side_factions_of(
				roster, seed_val, Factions.RANDOM)
			default_is_random = default_is_random and sides == explicit_random
			for side: int in [0, 1]:
				var human: int = _first_human_faction(roster, side)
				var before: int = human if human >= 0 \
					else Factions.seeded_pick(seed_val, side, sides[1 - side])
				same_as_before = same_as_before and sides[side] == before
			seats_same = seats_same \
				and NetManager.build_seats(roster, "2v2", 1, seed_val) \
				== NetManager.build_seats(roster, "2v2", 1, seed_val, Factions.RANDOM)
	ok("RANDOM gives the side factions the seeded pick gave before", same_as_before)
	ok("leaving the argument out is RANDOM", default_is_random)
	ok("RANDOM builds the same seats as leaving the argument out", seats_same)


func _test_ai_side_explicit() -> void:
	# Two simulated clients per case; the roster's side 1 has no human.
	for choice: int in Factions.COUNT:
		for boot: Array in [
			[NetManager.KIND_CAMPAIGN, "2v2", 1],    # 2 humans on side 0, bots on side 1
			[NetManager.KIND_CAMPAIGN, "coop", 1],   # co-op campaign, enemy bots
			[NetManager.KIND_CAMPAIGN, "coop", 0],   # co-op campaign, NPC fleets only
			[NetManager.KIND_SKIRMISH, "coop", 0],   # co-op skirmish, the AI team
		]:
			var kind: String = boot[0]
			var mode: String = boot[1]
			var bots: int = boot[2]
			var label := "%s %s bots=%d ai=%s" % [kind, mode, bots, Factions.tag(choice)]
			var sides: Array = []
			for local_pid: int in [HOST_PID, CLIENT_PID]:
				_fake_client(kind, local_pid, mode, _coop_roster(), bots, choice)
				sides.append(WarStateManager.side_factions.duplicate())
				var bots_follow := true
				for seat: Dictionary in NetManager.seats:
					if bool(seat["is_bot"]) and int(seat["side"]) == 1:
						bots_follow = bots_follow \
							and int(seat["faction"]) == choice \
							and GameManager.player(int(seat["peer_id"])).faction == choice
				ok("%s: peer %d's enemy bots fly the host's choice" % [label, local_pid],
					bots_follow)
			# LYC is the human side's own faction: the mirror match is honoured.
			eq("%s: host holds [first human, the choice]" % label, sides[0], [LYC, choice])
			eq("%s: client holds the same pair" % label, sides[1], sides[0])
			_cleanup()
		# The full two-client comparison (seats, registry, side factions).
		_test_two_clients_agree(NetManager.KIND_CAMPAIGN, "2v2", _coop_roster(), 1, choice)

	# A side WITH a human ignores the setting: its first human decides.
	for choice: int in Factions.COUNT:
		var sides: Array[int] = NetManager.side_factions_of(_versus_roster(), SEED, choice)
		eq("ai=%s: both sides have a human, both keep their human's faction" %
			Factions.tag(choice), [sides[0], sides[1]], [CAT, LIT])
		var seat_f: Dictionary = _seat_factions(
			NetManager.build_seats(_versus_roster(), "2v2", 1, SEED, choice))
		eq("ai=%s: a bot beside a human still flies that human's faction" %
			Factions.tag(choice),
			[int(seat_f[NetManager.BOT_PEER_BASE]), int(seat_f[NetManager.BOT_PEER_BASE + 1])],
			[CAT, LIT])
	_test_two_clients_agree(NetManager.KIND_CAMPAIGN, "2v2", _versus_roster(), 1, FED)
	_test_two_clients_agree(NetManager.KIND_SKIRMISH, "1v1", _versus_roster(), 0, FED)


func _test_ai_side_setting_rules() -> void:
	# The host, in the lobby (no match seed yet).
	NetManager._is_host = true
	NetManager.match_seed = 0
	ok("the host sets a faction", NetManager._apply_ai_side_faction(LYC))
	eq("the setting holds it", NetManager.ai_side_faction, LYC)
	ok("the same value again is not a change", not NetManager._apply_ai_side_faction(LYC))
	ok("an unknown id is refused", not NetManager._apply_ai_side_faction(99))
	eq("an unknown id leaves the setting alone", NetManager.ai_side_faction, LYC)
	ok("the host sets it back to RANDOM",
		NetManager._apply_ai_side_faction(Factions.RANDOM))
	eq("RANDOM is a legal value here", NetManager.ai_side_faction, Factions.RANDOM)

	# Once the match seed is drawn the setting is sim input.
	NetManager._apply_ai_side_faction(CAT)
	NetManager.match_seed = SEED
	ok("a set after match start is refused", not NetManager._apply_ai_side_faction(LIT))
	NetManager.set_ai_side_faction(LIT)
	eq("the setting is unchanged by it", NetManager.ai_side_faction, CAT)
	NetManager.match_seed = 0

	# A joiner holds the host's value and cannot replace it.
	NetManager._is_host = false
	ok("a non-host cannot set it", not NetManager._apply_ai_side_faction(LIT))
	NetManager.set_ai_side_faction(LIT)
	eq("a non-host's call changes nothing", NetManager.ai_side_faction, CAT)

	# What a joiner receives with the roster: the host's value, cleaned.
	NetManager._sync_roster(_coop_roster(), {}, "coop", NetManager.KIND_CAMPAIGN, 1, LIT)
	eq("the roster sync carries the host's value", NetManager.ai_side_faction, LIT)
	NetManager._sync_roster(_coop_roster(), {}, "coop", NetManager.KIND_CAMPAIGN, 1, Factions.RANDOM)
	eq("the roster sync carries RANDOM", NetManager.ai_side_faction, Factions.RANDOM)
	NetManager._sync_roster(_coop_roster(), {}, "coop", NetManager.KIND_CAMPAIGN, 1, 99)
	eq("a value that is no faction arrives as RANDOM",
		NetManager.ai_side_faction, Factions.RANDOM)

	# Leaving a session puts it back with the other host settings.
	NetManager.ai_side_faction = LIT
	NetManager.bots_per_team = 2
	NetManager.leave()
	eq("leave resets the AI side faction", NetManager.ai_side_faction, Factions.RANDOM)
	eq("leave resets the bot fill beside it", NetManager.bots_per_team, 0)
	_cleanup()
