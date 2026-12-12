extends RefCounted

# ── Match boot (extracted from NetManager, RefactorPlan 5.4) ────────────────
#
# Everything that turns a finished LOBBY into a MATCH: the match shape (team
# modes, map size, the reserved bot-id range), team assignment, the commander
# seat list, the per-side faction rule, the match seed, and the construction of
# the sim's starting world. `NetManager` is the ENet TRANSPORT + lobby roster;
# it owns the socket, the roster RPCs and the start handshake, and it calls in
# here for the world. It no longer navigates — the caller that started the match
# (`LobbyScreen`) owns the scene swap via `MainNav`.
#
# PURITY — read this before adding anything here:
#   * Everything except `boot()` and `assign_teams()` is a PURE static function
#     of its arguments (the TacticalBotController shape). Same inputs → same
#     output, on every client, with no autoload or socket read. That is what
#     makes seats/factions safe to compute locally instead of syncing them.
#   * `assign_teams()` writes `team` into the roster dictionaries it is handed.
#     That is its entire job and the host is the only caller.
#   * `boot()` is the one function that mutates global state: it builds the
#     world in `GameManager` + `WarStateManager`. It is deliberately NOT given
#     the NetManager singleton — every input it needs (seed, roster, kind,
#     seats, local peer, the host's AI faction choice) is passed in explicitly,
#     so what it reads is visible at the call site and a test can boot a "client"
#     by handing it a dictionary.
#
# DETERMINISM: `generate_seed()` is the ONE sanctioned entropy source in the
# whole match path (spec §3) and runs on the host only, at lobby time. Nothing
# else here may call `randf()` / `randi()` / `randomize()`.

const Factions = preload("res://scripts/data/Factions.gd")

# ── Match shape ──────────────────────────────────────────────────────────────
# Max human peers in one match. Also the co-op side's seat capacity below, and
# the transport's `create_server` client cap (re-exported by NetManager).
const MAX_CLIENTS := 8

# Team count + per-team capacity per mode. coop = all humans on team 0; the AI
# enemy occupies the top team slot (TEAM_AI). 1v1/2v2/4v4 are two opposed teams.
const MODE_TEAMS := {
	"1v1":  {"teams": 2, "per_team": 1},
	"2v2":  {"teams": 2, "per_team": 2},
	"4v4":  {"teams": 2, "per_team": 4},
	"coop": {"teams": 1, "per_team": MAX_CLIENTS},  # humans share team 0
}
const TEAM_AI := 1  # in coop, the AI enemy sits on this team slot

# Sector count for a skirmish match. All peers build the SAME map from the match
# seed; v1 multiplayer is a single tactical battle, so a small map is plenty.
const MATCH_MAP_SIZE := 18

# Match kinds. CAMPAIGN (the default) boots the shared multi-commander campaign
# (specs/multiplayer-plan.md §11): every human is a commander on the strategic
# map, the war runs on the lockstep strategic clock, and bot commanders fill the
# seats. SKIRMISH is the original one-map tactical battle (§8), unchanged.
const KIND_CAMPAIGN := "campaign"
const KIND_SKIRMISH := "skirmish"
const MATCH_KINDS := [KIND_CAMPAIGN, KIND_SKIRMISH]

# Bot commanders carry virtual peer ids BOT_PEER_BASE + index — far above any
# ENet id range — so every client mints the same ids from the same seat list.
# MatchSetup (single-player multi-commander setup) shares the range.
const BOT_PEER_BASE := 1_000_000


# ── Roster reads ─────────────────────────────────────────────────────────────

# Faction (Factions.Id) of a roster entry. An entry without the key — or with an
# id no faction has — reads as the Federation.
static func entry_faction(entry: Dictionary) -> int:
	var f: int = int(entry.get("faction", Factions.DEFAULT))
	return f if Factions.is_valid(f) else Factions.DEFAULT


# Three-letter faction tag of a roster entry, for rosters and HUD rows.
static func entry_faction_tag(entry: Dictionary) -> String:
	return Factions.tag(entry_faction(entry))


# A received ai_side_faction: a faction id as is, anything else RANDOM.
static func clean_ai_choice(choice: int) -> int:
	return choice if Factions.is_valid(choice) else Factions.RANDOM


# ── Team assignment ──────────────────────────────────────────────────────────

# Finalize team slots: walk the roster in join order and assign teams per mode.
# 1v1/2v2/4v4 alternate fill across the two teams; coop puts all humans on team 0.
#
# MUTATES the `team` key of every entry in `roster` (the host's authoritative
# player list) — the one deliberate write in this module. Host-only: the result
# ships to the clients in the start handshake, nobody re-derives it.
static func assign_teams(roster: Array, mode: String) -> void:
	var cfg: Dictionary = MODE_TEAMS.get(mode, MODE_TEAMS["1v1"])
	var team_count := int(cfg["teams"])
	var per_team := int(cfg["per_team"])

	if mode == "coop":
		for p in roster:
			p["team"] = 0  # all humans share team 0; AI enemy is TEAM_AI
		return

	# Two-team modes: fill team 0 to capacity, then team 1, by join order. This
	# keeps a deterministic, readable assignment (host first on team 0).
	var counts := {}
	for t in team_count:
		counts[t] = 0
	for p in roster:
		var assigned := -1
		for t in team_count:
			if int(counts[t]) < per_team:
				assigned = t
				counts[t] = int(counts[t]) + 1
				break
		if assigned == -1:
			# Over capacity for the mode — fall back to the least-full team.
			assigned = 0
			var best := int(counts[0])
			for t in team_count:
				if int(counts[t]) < best:
					best = int(counts[t])
					assigned = t
			counts[assigned] = int(counts[assigned]) + 1
		p["team"] = assigned


# ── Seats ────────────────────────────────────────────────────────────────────

# Build the campaign seat list from the finalized roster. Humans come first in
# roster (join) order on their finalized team; bot seats follow with virtual ids
# BOT_PEER_BASE + running index, filling side 0 then side 1. Coop keeps side 0
# humans-only (the bots are the enemy); two-team modes cap the fill at the mode's
# per_team capacity. The host builds this once and ships it verbatim, so clients
# never re-derive it. Pure on its inputs so tests can call it directly.
#
# Factions: a human seat carries its roster entry's faction; a bot seat carries
# its side's faction from side_factions_of (the side's first human's, else
# `ai_choice`, the host's ai_side_faction, resolved against `seed_val`, the
# match seed).
static func build_seats(roster: Array, mode: String, bots: int,
		seed_val: int = 0, ai_choice: int = Factions.RANDOM) -> Array:
	var out: Array = []
	var cfg: Dictionary = MODE_TEAMS.get(mode, MODE_TEAMS["1v1"])
	var per_team: int = int(cfg["per_team"])
	var human_on_team := {0: 0, 1: 0}
	var side_f: Array[int] = side_factions_of(roster, seed_val, ai_choice)
	for p: Dictionary in roster:
		var team: int = clampi(int(p["team"]), 0, 1)
		out.append({
			"peer_id": int(p["peer_id"]),
			"side": team,
			"team": team,
			"is_bot": false,
			"name": String(p["name"]),
			"faction": entry_faction(p),
		})
		human_on_team[team] = int(human_on_team[team]) + 1
	var bot_idx := 0
	for team: int in [0, 1]:
		if mode == "coop" and team == 0:
			continue
		var want: int = bots
		if mode != "coop":
			want = mini(bots, per_team - int(human_on_team[team]))
		for _i in maxi(0, want):
			out.append({
				"peer_id": BOT_PEER_BASE + bot_idx,
				"side": team,
				"team": team,
				"is_bot": true,
				"name": "BOT %d" % (bot_idx + 1),
				"faction": side_f[team],
			})
			bot_idx += 1
	return out


# The faction of each side, [side 0, side 1], for everything on that side no
# human picked for: bot commanders, NPC fleets, the co-op AI team. A side takes
# its FIRST human's faction (roster order). A side with no human takes
# `ai_choice`, the host's ai_side_faction: a faction id is used as given (the
# opposing side's own faction included: a mirror match is a legal choice), and
# Factions.RANDOM becomes a seeded pick that is never the opposing side's
# faction. Inputs are the synced roster (finalized teams), the match seed and
# the synced host setting only, so every client gets the same pair.
static func side_factions_of(roster: Array, seed_val: int,
		ai_choice: int = Factions.RANDOM) -> Array[int]:
	var out: Array[int] = [-1, -1]
	for p: Dictionary in roster:
		var team: int = clampi(int(p["team"]), 0, 1)
		if out[team] < 0:
			out[team] = entry_faction(p)
	for side: int in [0, 1]:
		if out[side] < 0:
			out[side] = Factions.resolve_choice(ai_choice, seed_val, side, out[1 - side])
	return out


# ── Seed ─────────────────────────────────────────────────────────────────────

# The match seed, drawn ON THE HOST AT LOBBY TIME. Non-deterministic by design:
# this is the single place entropy is allowed (spec §3). Every peer then shares
# the value through the start handshake and generates identically from it.
static func generate_seed() -> int:
	# Mix the unix time, ticks, and a fresh randomize() draw so back-to-back
	# matches differ.
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var t := Time.get_unix_time_from_system()
	var mixed := int(t) ^ int(Time.get_ticks_usec()) ^ int(rng.randi())
	# Keep it positive and well-mixed.
	return abs(hash(mixed))


# ── World construction ───────────────────────────────────────────────────────

# Build the sim's starting state for this match from SYNCED INPUTS ONLY, and
# nothing else — no socket read, no NetManager field read. Every argument is a
# value the start handshake put on every peer:
#
#   seed_val    the match seed (host-drawn, broadcast)
#   roster      the finalized player list, teams included
#   kind        KIND_CAMPAIGN | KIND_SKIRMISH
#   seats       the host's verbatim seat list (campaign only; [] for skirmish)
#   local_peer  THE ONE INPUT THAT DIFFERS PER CLIENT. It only picks which
#               commander the flat GameManager fields mirror — never what the
#               world contains. Nothing below may branch the world on it.
#   ai_choice   the host's ai_side_faction setting
#
# Mutates GameManager + WarStateManager. Split from the caller's begin path so
# tests can boot a "client" without emitting match_started (which arms the
# LockstepEngine).
static func boot(seed_val: int, roster: Array, kind: String, seats: Array,
		local_peer: int, ai_choice: int) -> void:
	GameManager.local_peer_id = local_peer

	if kind == KIND_CAMPAIGN:
		# Shared multi-commander campaign (§11). Every client boots from the SAME
		# inputs — the match seed and the host's seat list (humans in roster
		# order, teams, bot fill) — so the war map, every commander's roster and
		# start sector are identical everywhere. Only local_peer differs, and it
		# only picks which commander the flat GameManager fields mirror. The
		# registry is cleared first: its insertion order is the seat order, and
		# BattleSpecs list commanders in that order.
		GameManager.players.clear()
		GameManager.start_multi_commander_campaign(MATCH_MAP_SIZE, seed_val, seats)
		# start_multi_commander_campaign takes each side's NPC faction from its
		# first seat, which is side_factions_of for every seated side. A side
		# with no seat at all (co-op with no bots) has none to read, so the pair
		# is pinned here and the campaign and the skirmish follow one rule.
		var camp_f: Array[int] = side_factions_of(roster, seed_val, ai_choice)
		WarStateManager.side_factions = [camp_f[0], camp_f[1]]
		return

	# Skirmish. All peers build the IDENTICAL sector map from the shared match
	# seed (SectorMapGenerator is deterministic) — the world MUST be
	# byte-identical across clients for lockstep. Without this the tactical view
	# boots into an empty WarStateManager and MissionGenerator fails in _ready.
	# new_campaign also parks the carrier in the HQ sector with no designated
	# mission (ambient), which is the correct skirmish start. Runs before the
	# registry bridge below because new_campaign resets GameManager's flat
	# (local-player) fields but leaves local_peer_id and the players registry
	# untouched.
	# The two sides' NPC factions come from the roster, the seed and the host's
	# ai_side_faction (all three synced by the start handshake), in absolute
	# side order (never "mine / theirs"), so every client agrees.
	var side_f: Array[int] = side_factions_of(roster, seed_val, ai_choice)
	GameManager.new_campaign(MATCH_MAP_SIZE, seed_val, side_f[0], side_f[1])

	# Bridge into GameManager's per-peer registry (Agent #4) and mint one
	# deterministic skirmish fleet per player (Agent #5). Every client builds
	# ALL players' rosters from the shared seed, so TacticalView can spawn N
	# carriers identically without any roster sync on the wire.
	GameManager.init_skirmish_players(seed_val, roster)
