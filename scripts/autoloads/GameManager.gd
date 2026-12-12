extends Node

# ---------------------------------------------------------------------------
# State machine
# ---------------------------------------------------------------------------
# Persistent-tactical-hub flow has only two real scene states; loadout / shop /
# drydock / debrief are in-tactical overlays, not states. (BASE / BRIEFING /
# JUMP / LOADOUT / DEBRIEF were removed with the old scene-chain screens.)
# LOBBY (multiplayer Phase 1 — Agent #1) is the networked pre-match screen; the
# match itself loads the SAME TACTICAL scene (not a fork). MENU/TACTICAL flow is
# unchanged for single-player.
enum State { MENU, TACTICAL, LOBBY, MATCH_SETUP }
var state: State = State.MENU

# ---------------------------------------------------------------------------
# Carrier class progression
# ---------------------------------------------------------------------------
enum CarrierClass { ESCORT, FLEET, SUPER }
var carrier_class: CarrierClass = CarrierClass.ESCORT
# The local commander's faction (Factions.Id). Mirrors PlayerState.faction for
# the local peer; chosen at campaign start and fixed for the campaign.
var faction: int = 0

# ---------------------------------------------------------------------------
# Per-player state registry (multiplayer Phase 1 — Agent #4)
# ---------------------------------------------------------------------------
# Multiplayer needs N players, each with their own carrier / fuel pool / wing
# roster / score. GameManager stays the CANONICAL store for the LOCAL player —
# every flat field below (carrier_class, carrier_hull_pct, fuel, score, wings, …)
# remains the single source of truth and all existing single-player call sites
# keep using it unchanged. The registry here is purely ADDITIVE: downstream
# networked code resolves per-peer state via `GameManager.player(pid)`, while the
# flat fields mirror the local player. `push_local_to_state` /
# `pull_state_to_local` are the copy seam the lockstep engine and lobby use to
# sync a peer's PlayerState with the flat fields. In single-player local_peer_id
# is 0 and nothing changes.
const PlayerStateScript = preload("res://scripts/net/PlayerState.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
# Shared BFS over SectorData.adjacent_indices (docs/conventions.md § Naming:
# preload rather than the bare global name).
const SGraph = preload("res://scripts/data/SectorGraph.gd")

var local_peer_id: int = 0
var players: Dictionary = {}   # peer_id (int) -> PlayerState

const CARRIER_STATS := {
	# `defense` is the evasion stat (0–1). Larger carriers are easier to hit —
	# Supercarrier is the biggest target on the map. The class upgrade rewards
	# bays / escorts / attack; vulnerability is the trade.
	CarrierClass.ESCORT: {"bays": 6,  "escorts": 2, "attack": 0.45, "defense": 0.10},
	CarrierClass.FLEET:  {"bays": 8,  "escorts": 4, "attack": 0.60, "defense": 0.07},
	CarrierClass.SUPER:  {"bays": 12, "escorts": 6, "attack": 0.80, "defense": 0.04},
}
# Successful missions required to unlock each upgrade (cumulative per tier)
const CARRIER_UPGRADE_MISSIONS := 10

# ---------------------------------------------------------------------------
# Carrier resources  (0.0–1.0 = fraction of full supply)
# ---------------------------------------------------------------------------
var missions_succeeded: int = 0

var carrier_hull_pct: float = 1.0
var fuel: float       = 1.0
var rockets: float    = 1.0     # missiles / unguided rockets
var torpedoes: float  = 1.0     # combined light+heavy stock
var munitions: float  = 1.0     # cannon / gun ammo
var score: int        = 0

# ---------------------------------------------------------------------------
# Wings + pilot roster
# ---------------------------------------------------------------------------
var wings: Array = []                   # Array[WingData]
var deployed_wing_indices: Array = []   # Array[int] — start flying immediately
var reserve_wing_indices:  Array = []   # Array[int] — start docked, launch on demand
var current_mission: MissionData = null # legacy mission ref; live flow uses designated_mission. Still read by the LoadoutScreen overlay / TacticalView fallback.
var debrief_data: Dictionary   = {}    # populated by TacticalView, read by DebriefScreen

# ---------------------------------------------------------------------------
# Persistent-hub flow state (refactor: TacticalView is the persistent scene)
# ---------------------------------------------------------------------------
# The sector the carrier physically occupies. Canonical owner of carrier
# location; WarStateManager.current_sector_idx mirrors it for tick exemption.
# Seeded to the HQ sector on new_campaign; persisted (save v10).
var current_sector_idx: int = -1

# Designated mission target — chosen on the strategic overlay, then reached by
# flying sector-by-sector. designated_mission is the regenerated MissionData
# (runtime); designated_target_idx + type are the persisted scalars.
var designated_mission: MissionData = null
var designated_target_idx: int = -1
var designated_mission_type: int = 0

# True while a drydock repair cycle is mid-resolution (persisted defensively;
# a save landing mid-drydock loads as cancelled).
var drydock_in_progress: bool = false

# Mods bought once at the shop and then freely slotted/unslotted on wings via
# the armory. Stored as a flat list of MOD_DEFS ids (scripts/data/Weapons.gd) — one
# entry per purchase. A wing's mods array references these by id.
var owned_mods: Array = []

# Weapon variants unlocked once per slot_class. Once owned, a variant can be
# freely equipped on any matching hardpoint on any wing via the armory.
# Stock variants (index 0 of each WEAPON_VARIANTS entry) are always available
# and never appear here. Shape: { slot_class: String -> Array[String] }.
var owned_variants: Dictionary = {}

# ---------------------------------------------------------------------------
# Pilot name / callsign pools (used during roster generation)
# ---------------------------------------------------------------------------
const _FIRST_NAMES := [
	"Kai","Yara","Drake","Seren","Nox","Vella","Oren","Thessa","Juno","Cael",
	"Mira","Harlan","Sable","Tyris","Fen","Dara","Rook","Elsin","Cade","Imara",
	"Brix","Lysse","Thorn","Anwen","Gael","Solene","Vance","Nyra","Penn","Zuri",
]
const _CALLSIGNS := [
	"Ghost","Viper","Razor","Pilgrim","Crossbow","Flint","Specter","Anvil",
	"Rift","Canopy","Ember","Lynx","Shard","Warden","Moth","Cobalt","Pyre",
	"Strider","Hollow","Tangle","Bolt","Frost","Cipher","Gale","Ruin","Scion",
	"Kestrel","Ridge","Slant","Dusk","Fable","Apex","Haze","Spire","Quill",
]
# Naval ship-name pool for capital captains — different vibe from aviator
# callsigns. Used by _new_pilot() when is_captain == true.
const _CAPTAIN_CALLSIGNS := [
	"Iron","Steady","Hawthorn","Reaver","Marlow","Galen","Ashen","Brooks",
	"Pendrake","Voss","Halberd","Tiernan","Cromwell","Renwick","Sloane","Ulster",
	"Bramwell","Drostan","Marsh","Quintain","Tessen","Vail","Wynn","Yeoman",
]


func _ready() -> void:
	pass


# ---------------------------------------------------------------------------
# Per-player state registry (Agent #4)
# ---------------------------------------------------------------------------

# Return the PlayerState for pid, lazily creating one if absent. Defaults to the
# local player. The flat GameManager fields stay the canonical store for the
# local player; this registry is the per-peer companion used by networked code.
func player(pid: int = local_peer_id) -> PlayerState:
	if not players.has(pid):
		var ps: PlayerState = PlayerStateScript.new()
		ps.peer_id = pid
		# commander_id must be set here too, not only on the campaign-boot and
		# save-load paths: commanders_in_sector sorts on it, and two entries
		# both left at the default 0 would tie — which an unstable sort_custom
		# then resolves by Dictionary insertion order, i.e. per client.
		ps.commander_id = pid
		players[pid] = ps
	return players[pid]


# Non-minting read of the registry: null when pid has no entry.
#
# `player()` lazily inserts, and this registry's INSERTION ORDER is a sim input
# (`commanders_in_sector` -> `StrategicConductor._spec_for` -> carrier spawn
# order -> unit ids). Render and HUD code runs per-client, at an unspecified
# frame, in a per-client order — and a hidden instance never draws at all — so
# minting from there gives two clients two different registries. Every
# render/HUD/debug read must come through here. See TestCampaignCommands'
# "no registry entry minted".
func player_or_null(pid: int) -> PlayerState:
	return players.get(pid) as PlayerState


# Copy the per-player scalars/refs FROM GameManager's flat local fields INTO the
# PlayerState for pid. The seam the lockstep engine / lobby use to snapshot the
# local player into the registry. References (wings / index arrays / owned-*) are
# shared by reference — the PlayerState mirrors the same objects the flat fields
# point at, so single-player behaviour is unchanged.
func push_local_to_state(pid: int = local_peer_id) -> void:
	var ps: PlayerState = player(pid)
	ps.faction               = faction
	ps.carrier_class         = int(carrier_class)
	ps.carrier_hull_pct      = carrier_hull_pct
	ps.missions_succeeded    = missions_succeeded
	ps.fuel                  = fuel
	ps.rockets               = rockets
	ps.torpedoes             = torpedoes
	ps.munitions             = munitions
	ps.score                 = score
	ps.wings                 = wings
	ps.deployed_wing_indices = deployed_wing_indices
	ps.reserve_wing_indices  = reserve_wing_indices
	ps.owned_mods            = owned_mods
	ps.owned_variants        = owned_variants
	# Strategic-map position + designation (multi-commander — M0). The flat
	# fields are canonical for the local commander; mirror them into the registry.
	ps.current_sector_idx       = current_sector_idx
	ps.designated_target_idx    = designated_target_idx
	ps.designated_mission_type  = designated_mission_type
	ps.designated_mission       = designated_mission


# Inverse of push_local_to_state — copy the PlayerState scalars/refs back INTO
# GameManager's flat local fields. The lockstep engine / lobby use this to make
# the flat fields reflect a chosen peer's state before the existing call sites
# read them.
func pull_state_to_local(pid: int = local_peer_id) -> void:
	var ps: PlayerState = player(pid)
	faction               = ps.faction
	carrier_class         = ps.carrier_class as CarrierClass
	carrier_hull_pct      = ps.carrier_hull_pct
	missions_succeeded    = ps.missions_succeeded
	fuel                  = ps.fuel
	rockets               = ps.rockets
	torpedoes             = ps.torpedoes
	munitions             = ps.munitions
	score                 = ps.score
	wings                 = ps.wings
	deployed_wing_indices = ps.deployed_wing_indices
	reserve_wing_indices  = ps.reserve_wing_indices
	owned_mods            = ps.owned_mods
	owned_variants        = ps.owned_variants
	current_sector_idx       = ps.current_sector_idx
	designated_target_idx    = ps.designated_target_idx
	designated_mission_type  = ps.designated_mission_type
	designated_mission       = ps.designated_mission


# ---------------------------------------------------------------------------
# Commander registry queries (multi-commander campaign — M0)
# ---------------------------------------------------------------------------
# All registered commanders (humans + bots, both sides). In single-player with
# no match setup the registry may hold only the implicit local commander (or be
# empty, in which case callers fall back to the flat fields).
func commanders() -> Array:
	return players.values()


# Display-ready snapshot of the commander registry — the canonical reader for
# every map / panel / HUD that draws "who is where". Replaces the two verbatim
# `_read_commanders` + `_cmd_field` copies in StrategicOverlay and
# WarMapDisplay. Each entry:
#
#   {sector, side, is_bot, is_local, name, designation, faction}
#
# One superset shape, not a per-caller projection: a consumer that needs only
# four of the keys ignores the rest, and there is no flags argument to get wrong.
#
# READ-ONLY, NON-MINTING. It walks `players.values()` and never calls `player()`.
# `player()` lazily inserts, and this registry's insertion order is a sim input
# (commanders_in_sector -> StrategicConductor._spec_for -> carrier spawn order ->
# unit ids), so a render pass that mints would give two clients two different
# registries — and a hidden overlay, which never draws, a third. See
# player_or_null's note and TestCampaignCommands' "no registry entry minted".
#
# SORTED by (commander_id, peer_id) — the same total order commanders_in_sector
# uses. Nothing in the sim reads this, so the order is not a correctness
# requirement; it is here so the panel row order and WarMapDisplay's
# co-located-commander fan-out are the same on every client and stable across
# frames, instead of following Dictionary insertion order.
#
# Returns [] when the registry is empty (a legacy new_campaign single-player
# boot never fills it); callers already treat an empty list as "draw nothing".
func commander_views() -> Array:
	var roster: Array = []
	for ps in players.values():
		if ps != null:
			roster.append(ps)
	# Sort the PlayerStates, then project — peer_id breaks a commander_id tie so
	# the order never falls through to sort_custom's unstable introsort (which
	# would order by Dictionary insertion, i.e. per client).
	roster.sort_custom(func(a, b):
		if int(a.commander_id) != int(b.commander_id):
			return int(a.commander_id) < int(b.commander_id)
		return int(a.peer_id) < int(b.peer_id))
	var out: Array = []
	for ps: PlayerState in roster:
		out.append({
			"sector": ps.current_sector_idx,
			"side": ps.side,
			"is_bot": ps.is_bot,
			"is_local": ps.peer_id == local_peer_id,
			"name": ps.display_name,
			"designation": ps.designated_mission_type,
			"faction": ps.faction,
		})
	return out


# Commanders currently occupying a given strategic sector.
# Sorted by commander_id, NOT by registry insertion order. This list feeds
# StrategicConductor._spec_for -> TacticalView._spawn_battle_fleets, which mints
# one carrier per entry in order, so the order decides unit-id assignment — and
# commands address units by id (TacticalView._spawn_all documents the hazard).
# `players` is a Dictionary whose insertion order is not part of the synchronized
# state, so sorting here is what makes the spawn order the same on every client.
func commanders_in_sector(idx: int) -> Array:
	var out: Array = []
	for ps in players.values():
		if ps.current_sector_idx == idx:
			out.append(ps)
	# Total order: peer_id breaks a commander_id tie, so the result never falls
	# back on sort_custom's unstable introsort (which would order by Dictionary
	# insertion — per client — and undo the point of sorting at all).
	out.sort_custom(func(a, b):
		if int(a.commander_id) != int(b.commander_id):
			return int(a.commander_id) < int(b.commander_id)
		return int(a.peer_id) < int(b.peer_id))
	return out


func friendly_commanders() -> Array:
	var out: Array = []
	for ps in players.values():
		if ps.side == 0:
			out.append(ps)
	return out


func enemy_commanders() -> Array:
	var out: Array = []
	for ps in players.values():
		if ps.side == 1:
			out.append(ps)
	return out


# ---------------------------------------------------------------------------
# Campaign init
# ---------------------------------------------------------------------------

# `player_faction` / `enemy_faction` are Factions.Id values (specs/factions.md).
# The defaults keep the pre-faction behaviour: both sides fly Federation hulls.
func new_campaign(sector_count: int, seed_val: int, player_faction: int = 0, enemy_faction: int = 0) -> void:
	WarStateManager.start_campaign(sector_count, seed_val)
	WarStateManager.side_factions = [player_faction, enemy_faction]
	faction = player_faction
	_reset_local_to_fresh_campaign(seed_val)
	# Persistent-hub flow: carrier starts in the HQ sector.
	current_sector_idx = WarStateManager.hq_index()
	WarStateManager.set_current_sector(current_sector_idx)
	WarStateManager.periodic_tick_elapsed = 0.0
	# Persistent-hub flow: the campaign begins in the tactical view (the HQ
	# sector), not the retired BaseScreen.
	state = State.TACTICAL
	print("[GameMgr] Campaign started. %d wings, %d bay slots used / %d total." % [
		wings.size(), _bays_used(), carrier_bay_count()
	])


# Reset GameManager's flat (local-player) fields to a fresh-campaign baseline and
# generate a starting wing roster. Factored out of new_campaign so the
# multi-commander boot can reuse it for the local human while populating the rest
# of the commander registry separately. Does NOT touch WarStateManager or
# current_sector_idx — the caller owns campaign/sector setup.
func _reset_local_to_fresh_campaign(seed_val: int) -> void:
	carrier_class      = CarrierClass.ESCORT
	carrier_hull_pct   = 1.0
	missions_succeeded = 0
	score              = 0
	fuel            = 1.0
	rockets         = 1.0
	torpedoes       = 1.0
	munitions       = 1.0
	owned_mods.clear()
	owned_variants.clear()
	designated_mission      = null
	designated_target_idx   = -1
	designated_mission_type = 0
	drydock_in_progress     = false
	_generate_starting_wings(seed_val)


# ---------------------------------------------------------------------------
# Multi-commander campaign boot (M1)
# ---------------------------------------------------------------------------
# Unified SP/MP entry. `seats` is the shared seat array produced by both the SP
# match-setup screen and the MP lobby/NetManager — an Array of Dictionaries:
#
#   { peer_id: int, side: int, team: int, is_bot: bool, name: String, faction: int }
#
# `faction` is a Factions.Id (optional, default 0 = Federation). Each side's NPC
# fleets fly the faction of the FIRST seat on that side (seat order is synced).
#
# Two sides only: side 0 == friendly (team 0), side 1 == enemy (team 1). One
# seat is the local human (peer_id == GameManager.local_peer_id, is_bot false).
#
# Boots the war map, resets the local human exactly as new_campaign does, then
# populates a PlayerState per seat: side/team/is_bot/commander_id/display_name,
# reset_defaults, a per-commander starting roster (seeded seed ^ peer_id so each
# is distinct-but-deterministic), and a DETERMINISTIC starting sector pick
# (SimRandom keyed on seed + peer_id; never bare randi()). Friendly commanders
# anchor near hq_index(), enemy near enemy_origin_index(); a 2nd commander on a
# side goes to the highest-strategic_value same-side sector within 2 hops.
func start_multi_commander_campaign(sector_count: int, seed_val: int, seats: Array) -> void:
	WarStateManager.start_campaign(sector_count, seed_val)
	# Factions first: the local roster below is built for the local faction.
	var side_seen := {}
	faction = 0
	for seat: Dictionary in seats:
		var s_side: int = int(seat.get("side", 0))
		var s_faction: int = int(seat.get("faction", 0))
		if not side_seen.has(s_side):
			side_seen[s_side] = true
			WarStateManager.side_factions[s_side] = s_faction
		if int(seat.get("peer_id", 0)) == local_peer_id and not bool(seat.get("is_bot", false)):
			faction = s_faction
	_reset_local_to_fresh_campaign(seed_val)
	WarStateManager.periodic_tick_elapsed = 0.0
	state = State.TACTICAL

	# Per-side anchor + the placement candidates each side draws from.
	var hq_idx: int = WarStateManager.hq_index()
	var origin_idx: int = WarStateManager.enemy_origin_index()
	# Track how many commanders each side has already placed, so the 2nd+ on a
	# side spreads to a nearby high-value sector instead of stacking on the anchor.
	var placed_on_side := {0: 0, 1: 0}

	for seat: Dictionary in seats:
		var pid: int = int(seat.get("peer_id", 0))
		var side: int = int(seat.get("side", 0))
		var team: int = int(seat.get("team", side))
		var is_bot: bool = bool(seat.get("is_bot", false))
		var nm: String = String(seat.get("name", "CMDR %d" % pid))

		var ps: PlayerState = player(pid)
		ps.reset_defaults()
		ps.peer_id       = pid
		ps.side          = side
		ps.team          = team
		ps.is_bot        = is_bot
		ps.commander_id  = pid
		ps.display_name  = nm
		ps.faction       = int(seat.get("faction", 0))

		# Each commander flies a distinct-but-deterministic starting roster. Salt
		# the per-campaign seed with the (virtual) peer_id so every roster differs
		# yet replays identically across clients.
		ps.wings = _build_starting_wings(seed_val ^ pid, ps.faction)
		_assign_default_loadout(ps)

		# Deterministic starting-sector pick: anchor for the first commander on a
		# side, then a nearby high-value same-side sector for the next.
		var anchor: int = hq_idx if side == 0 else origin_idx
		var rank: int = int(placed_on_side[side])
		var start_idx: int = _pick_commander_start_sector(side, anchor, rank, seed_val, pid)
		ps.current_sector_idx = start_idx
		placed_on_side[side] = rank + 1

		# Mirror the local human's commander into the canonical flat fields.
		if pid == local_peer_id and not is_bot:
			wings                 = ps.wings
			deployed_wing_indices = ps.deployed_wing_indices
			reserve_wing_indices  = ps.reserve_wing_indices
			current_sector_idx    = start_idx

	# The local human's sector drives the persistent hub's occupied-sector mirror.
	WarStateManager.set_current_sector(current_sector_idx)
	print("[GameMgr] Multi-commander campaign started — %d sectors, %d commanders (seed %d)." % [
		sector_count, seats.size(), seed_val
	])


# Deterministic same-side starting-sector pick. The first commander on a side
# (rank 0) takes its anchor (HQ / enemy origin). Each subsequent commander takes
# the highest-strategic_value same-side sector within 2 hops of the anchor,
# excluding already-claimed picks; ties (and an empty candidate set) break
# deterministically via SimRandom keyed on (seed, peer_id). Falls back to the
# anchor when no distinct candidate exists.
func _pick_commander_start_sector(side: int, anchor: int, rank: int,
		seed_val: int, pid: int) -> int:
	if rank == 0:
		return anchor
	var sectors: Array = WarStateManager.sectors
	if anchor < 0 or anchor >= sectors.size():
		return maxi(0, anchor)
	var want_control: int = (SectorData.SectorControl.FRIENDLY if side == 0
			else SectorData.SectorControl.ENEMY)
	# Gather same-side sectors within 2 hops of the anchor (BFS depth 2).
	# SGraph.distances is the same FIFO level-by-level walk the hand-rolled
	# frontier expansion was, so its Dictionary insertion order — and therefore
	# `candidates` order, which the SimRandom tiebreak below walks — is
	# unchanged. The anchor itself is distance 0 and excluded.
	var candidates: Array = []
	for nb: int in SGraph.distances(sectors, [anchor], 2):
		if nb != anchor and int(sectors[nb].control) == want_control:
			candidates.append(nb)
	if candidates.is_empty():
		return anchor
	# Highest strategic_value wins; SimRandom tiebreak keyed on (seed, pid).
	var best: int = candidates[0]
	var best_sv: int = int(sectors[best].strategic_value)
	for idx: int in candidates:
		var sv: int = int(sectors[idx].strategic_value)
		if sv > best_sv:
			best = idx
			best_sv = sv
		elif sv == best_sv and idx != best:
			# Deterministic tiebreak — prefer the candidate the keyed roll points at.
			if SimRand.chance(SimRand.mix([seed_val, pid, idx]), 0.5):
				best = idx
				best_sv = sv
	return best


# ---------------------------------------------------------------------------
# Flow control
# ---------------------------------------------------------------------------

# Base-dock replenishment for ANY commander's roster (the local flat `wings` or a
# PlayerState's). `seed_key` != 0 seeds replacement pilots from SimRandom instead
# of entropy — the tactical dock check runs on the sim tick on every lockstep
# client, so a replacement pilot's name / callsign / skill must be identical
# everywhere (pilot skill is gameplay state). 0 keeps the old entropy draw.
func replenish_roster_at_base(roster: Array, seed_key: int = 0) -> void:
	_replenish_wings(1.0, roster, seed_key)
	_tick_wound_timers(roster)
	_maybe_degrade_models(roster)


# Persistent-hub: advance the carrier's location by one jump. Settles any
# leftover mission casualties for the sector being left, advances the war by one
# tick, updates the current-sector mirror, and saves. Repair is NOT performed
# here (drydock only). Called from the tactical jump act (Part 2).
func tick_war_for_jump(target_idx: int, from_sector_idx: int = -1,
		enemy_killed: Dictionary = {},
		friendly_killed: Dictionary = {}) -> void:
	if from_sector_idx >= 0 and not enemy_killed.is_empty():
		WarStateManager.apply_mission_kills(from_sector_idx, enemy_killed)
	if from_sector_idx >= 0 and not friendly_killed.is_empty():
		WarStateManager.apply_friendly_losses(from_sector_idx, friendly_killed)
	# Real-time model (multi-commander): the war advances on the deterministic
	# strategic clock in SectorSimDriver.sim_step_once, NOT on the jump — a jump just
	# relocates the carrier (and costs fuel, handled in the tactical jump act).
	# So this no longer ticks the war; it settles the leaving sector's casualties,
	# updates the carrier's position, and autosaves.
	current_sector_idx = target_idx
	WarStateManager.set_current_sector(target_idx)
	# Mirror the new position into the local commander's PlayerState.
	if players.has(local_peer_id):
		player(local_peer_id).current_sector_idx = target_idx
	SaveManager.save_game()


# Persistent-hub: record a resolved mission's outcome without leaving the
# tactical scene. Sets hull as-is (NO repair — drydock only), stores the debrief
# payload for the debrief overlay, and saves. Does not tick the war or change
# state (Part 8).
#
# `pid` is the commander that owned the mission (§11.9 hazard 2). Resolution
# runs on the sim tick on every client, so only the LOCAL commander's outcome
# touches the debrief payload and the save file; a remote owner's carrier hull
# is recorded on its PlayerState (sim state, identical on every client).
func apply_mission_outcome(final_hull: float, debrief: Dictionary,
		pid: int = local_peer_id) -> void:
	if pid != local_peer_id:
		if players.has(pid):
			player(pid).carrier_hull_pct = final_hull
		return
	carrier_hull_pct = final_hull
	debrief_data = debrief
	if players.has(local_peer_id):
		push_local_to_state(local_peer_id)
	SaveManager.save_game()


# Consume a co-located battle's result (multi-commander — M3). Mirror of the
# abstract-resolution writeback in StrategicConductor: the same WarStateManager
# kill/flip hooks, so a sector resolved by a watched tactical battle and one
# resolved off-screen edit the war state identically. Then persists each
# commander's carrier hull / wings / resources / score into its PlayerState.
# Called by TacticalView._end_battle (D's contract, guarded by has_method).
func apply_battle_result(result) -> void:
	if result == null:
		return
	var sidx: int = int(result.sector_idx)
	var enemy_killed: Dictionary = result.enemy_killed_by_class
	var friendly_killed: Dictionary = result.friendly_killed_by_class
	if not enemy_killed.is_empty():
		WarStateManager.apply_kills(sidx, 1, enemy_killed, false)   # ENEMY fleet
	if not friendly_killed.is_empty():
		WarStateManager.apply_kills(sidx, 0, friendly_killed, false)  # FRIENDLY fleet
	WarStateManager.evaluate_flip_now(sidx)

	for co in result.commanders:
		var ps: PlayerState = player(int(co.owner_id))
		ps.carrier_hull_pct = float(co.carrier_hull_pct)
		ps.score += int(co.score_delta)
		if int(co.objective_outcome_tier) >= 2:
			ps.missions_succeeded += 1
		var r = co.resources
		if r is Dictionary and not r.is_empty():
			ps.fuel      = float(r.get("fuel", ps.fuel))
			ps.rockets   = float(r.get("rockets", ps.rockets))
			ps.torpedoes = float(r.get("torpedoes", ps.torpedoes))
			ps.munitions = float(r.get("munitions", ps.munitions))
		_apply_wing_survivors(ps, co.wings_surviving)

	# Mirror the local commander's persisted state back into the flat fields the
	# HUD / overlays read.
	if players.has(local_peer_id):
		pull_state_to_local(local_peer_id)
	SaveManager.save_game()


# Write per-wing survivors (craft count + hull) from a BattleResult onto a
# commander's roster. `survivors` is an Array of {wing_idx, craft_alive, hull}
# where wing_idx is the roster-local index (the tactical layer strips its
# per-commander base before reporting). Lenient: skips entries out of range.
func _apply_wing_survivors(ps: PlayerState, survivors) -> void:
	if not (survivors is Array):
		return
	for entry in survivors:
		if not (entry is Dictionary):
			continue
		var widx: int = int(entry.get("wing_idx", -1))
		if widx < 0 or widx >= ps.wings.size():
			continue
		var w = ps.wings[widx]
		if w == null:
			continue
		w.craft_count = maxi(0, int(entry.get("craft_alive", w.craft_count)))


# ---------------------------------------------------------------------------
# Mission designation (strategic overlay → fly there → resolve in place)
# ---------------------------------------------------------------------------

func designate_mission(m: MissionData) -> void:
	designated_mission     = m
	designated_target_idx  = m.target_sector_idx if m != null else -1
	designated_mission_type = int(m.mission_type) if m != null else 0
	_mirror_local_designation()


func clear_designation() -> void:
	designated_mission      = null
	designated_target_idx   = -1
	designated_mission_type = 0
	_mirror_local_designation()


# Clear commander `pid`'s designation — the flat fields for the local commander,
# its PlayerState otherwise. Used when a tactical instance adopts or resolves a
# mission owned by a (possibly remote) commander.
func clear_designation_for(pid: int) -> void:
	if pid == local_peer_id:
		clear_designation()
		return
	if not players.has(pid):
		return
	var ps: PlayerState = player(pid)
	ps.designated_mission      = null
	ps.designated_target_idx   = -1
	ps.designated_mission_type = 0


# The flat fields are canonical for the local commander; keep its registry
# entry's designation in step so instances reading the registry (mission
# selection, §11.9 hazard 1) see the same pick. No-op without a registry.
func _mirror_local_designation() -> void:
	if not players.has(local_peer_id):
		return
	var ps: PlayerState = player(local_peer_id)
	ps.designated_mission      = designated_mission
	ps.designated_target_idx   = designated_target_idx
	ps.designated_mission_type = designated_mission_type


func carrier_bay_count() -> int:
	return CARRIER_STATS[carrier_class]["bays"]


func carrier_escort_count() -> int:
	return CARRIER_STATS[carrier_class]["escorts"]


# Pre-fill deployed_wing_indices with all operational wings that fit in the bay.
# Used as the default loadout when no saved deploy/reserve set survives load.
# Mutates the index arrays IN PLACE: push_local_to_state shares them by
# reference with the local PlayerState, so reassigning would break that alias.
func set_default_loadout() -> void:
	deployed_wing_indices.clear()
	reserve_wing_indices.clear()
	deployed_wing_indices.append_array(
		_default_deploy_indices(wings, carrier_bay_count(), carrier_escort_count()))


# The one default-deploy rule: walk the roster in order and take every
# operational wing that still fits the budget — capitals against the escort
# slots, every small-craft wing against the bays. Shared by set_default_loadout
# (flat fields, current carrier class) and _assign_default_loadout (a
# PlayerState at campaign boot).
func _default_deploy_indices(roster: Array, bays: int, escorts: int) -> Array:
	var out: Array = []
	var bays_used := 0
	var escorts_used := 0
	for i in roster.size():
		var w: WingData = roster[i]
		if not w.is_operational():
			continue
		if w.is_capital():
			if escorts_used + w.escort_slots_used() <= escorts:
				out.append(i)
				escorts_used += w.escort_slots_used()
		else:
			if bays_used + w.bay_slots_used() <= bays:
				out.append(i)
				bays_used += w.bay_slots_used()
	return out


func can_upgrade_carrier() -> bool:
	if carrier_class == CarrierClass.SUPER:
		return false
	return missions_succeeded >= CARRIER_UPGRADE_MISSIONS * (int(carrier_class) + 1)


func upgrade_carrier() -> void:
	if not can_upgrade_carrier():
		return
	match carrier_class:
		CarrierClass.ESCORT: carrier_class = CarrierClass.FLEET
		CarrierClass.FLEET:  carrier_class = CarrierClass.SUPER
	print("[GameMgr] Carrier upgraded to %s — %d bays" % [
		_carrier_label(), carrier_bay_count()
	])


# ---------------------------------------------------------------------------
# Mission results
# ---------------------------------------------------------------------------

func apply_wing_result(wing_idx: int, craft_lost: int, pilot_killed: bool,
		pilot_wounded: bool, pilot_kills: int, xp_gained: int) -> void:
	if wing_idx < 0 or wing_idx >= wings.size():
		return
	apply_wing_result_to(wings[wing_idx], craft_lost, pilot_killed,
		pilot_wounded, pilot_kills, xp_gained)


# Write a mission's result onto one WingData — whichever commander's roster it
# belongs to (§11.9 hazard 2: TacticalView resolves each wing's OWNER roster
# via _wing_data_for, so a remote commander's wing is never written onto the
# local flat roster by index).
func apply_wing_result_to(w: WingData, craft_lost: int, pilot_killed: bool,
		pilot_wounded: bool, pilot_kills: int, xp_gained: int) -> void:
	if w == null:
		return
	w.apply_losses(craft_lost)

	if w.pilot:
		if pilot_killed:
			w.pilot.mark_kia()
			print("[GameMgr] Pilot KIA: %s '%s'" % [w.pilot.pilot_name, w.pilot.callsign])
			w.pilot = null
		elif pilot_wounded:
			w.pilot.mark_wounded()
		else:
			w.pilot.kills += pilot_kills
			w.pilot.gain_xp(xp_gained)

	if w.craft_count == 0:
		print("[GameMgr] Wing (%s) has no craft remaining." % w.type_label())


func consume_resources(fuel_used: float, rockets_used: float,
		torpedoes_used: float, munitions_used: float) -> void:
	fuel      = maxf(0.0, fuel      - fuel_used)
	rockets   = maxf(0.0, rockets   - rockets_used)
	torpedoes = maxf(0.0, torpedoes - torpedoes_used)
	munitions = maxf(0.0, munitions - munitions_used)


# Per-peer variant of consume_resources (multiplayer — Agent #8). In a networked
# match every player burns their OWN stores on RTB docking; the flat fields only
# mirror the local player, so a remote peer's wing docking must debit its
# PlayerState instead. Routes back to the flat path for the local peer so
# single-player behaviour and the HUD read are unchanged.
func consume_resources_for(pid: int, fuel_used: float, rockets_used: float,
		torpedoes_used: float, munitions_used: float) -> void:
	if pid == local_peer_id or not players.has(pid):
		consume_resources(fuel_used, rockets_used, torpedoes_used, munitions_used)
		push_local_to_state(local_peer_id)
		return
	var ps: PlayerState = player(pid)
	ps.fuel      = maxf(0.0, ps.fuel      - fuel_used)
	ps.rockets   = maxf(0.0, ps.rockets   - rockets_used)
	ps.torpedoes = maxf(0.0, ps.torpedoes - torpedoes_used)
	ps.munitions = maxf(0.0, ps.munitions - munitions_used)


func resupply(fuel_amt: float, rockets_amt: float,
		torpedoes_amt: float, munitions_amt: float) -> void:
	fuel      = minf(1.0, fuel      + fuel_amt)
	rockets   = minf(1.0, rockets   + rockets_amt)
	torpedoes = minf(1.0, torpedoes + torpedoes_amt)
	munitions = minf(1.0, munitions + munitions_amt)


func add_score(amount: int) -> void:
	score += amount


# Credit a resolved mission to commander `pid` (§11.9 hazard 2): score, and a
# missions_succeeded tick when `succeeded`. The local commander writes the flat
# fields (mirrored into the registry when one exists); a remote commander's
# PlayerState is written directly. An unregistered remote pid is a no-op.
func credit_mission_for(pid: int, amount: int, succeeded: bool) -> void:
	if pid == local_peer_id:
		score += amount
		if succeeded:
			missions_succeeded += 1
		if players.has(local_peer_id):
			push_local_to_state(local_peer_id)
		return
	if not players.has(pid):
		return
	var ps: PlayerState = player(pid)
	ps.score += amount
	if succeeded:
		ps.missions_succeeded += 1


# Per-commander variant of resupply (§11.9 hazard 3) — the convoy refills the
# stores of the commander that called it, not whoever is watching.
func resupply_for(pid: int, fuel_amt: float, rockets_amt: float,
		torpedoes_amt: float, munitions_amt: float) -> void:
	if pid == local_peer_id or not players.has(pid):
		resupply(fuel_amt, rockets_amt, torpedoes_amt, munitions_amt)
		if players.has(local_peer_id):
			push_local_to_state(local_peer_id)
		return
	var ps: PlayerState = player(pid)
	ps.fuel      = minf(1.0, ps.fuel      + fuel_amt)
	ps.rockets   = minf(1.0, ps.rockets   + rockets_amt)
	ps.torpedoes = minf(1.0, ps.torpedoes + torpedoes_amt)
	ps.munitions = minf(1.0, ps.munitions + munitions_amt)


# ---------------------------------------------------------------------------
# Weapon variant unlocks (campaign-persistent)
# ---------------------------------------------------------------------------

func is_variant_owned(slot_class: String, variant_id: String) -> bool:
	var arr: Array = owned_variants.get(slot_class, [])
	return arr.has(variant_id)


# ---------------------------------------------------------------------------
# Private — roster generation
# ---------------------------------------------------------------------------

func _generate_starting_wings(seed_val: int) -> void:
	wings = _build_starting_wings(seed_val, faction)


# Build a fresh starting wing roster seeded from seed_val and return it, without
# touching the flat `wings` field. Factored out of _generate_starting_wings so
# the multi-commander boot can mint a distinct roster per commander (salting the
# seed with the commander's peer_id) into a PlayerState.
# The fixed starting roster, as the faction can field it (specs/factions.md §2:
# a missing role is a gap). Federation composition for an Escort Carrier's six
# bays — 2× Fighter (1 bay each), 1× Heavy Fighter (2), 1× Bomber (2) — with
# every role the faction lacks replaced by FactionHulls.substitute_role (a
# faction with no bomber starts with a second heavy fighter), or dropped when
# it has no substitute either. Shared by the campaign and the skirmish roster.
const STARTING_LOADOUT: Array = [
	WingData.WingType.FIGHTER,
	WingData.WingType.FIGHTER,
	WingData.WingType.HEAVY_FIGHTER,
	WingData.WingType.BOMBER,
]

func starting_loadout(wing_faction: int) -> Array:
	var out: Array = []
	for wtype: int in STARTING_LOADOUT:
		var role: String = FactionHulls.substitute_role(
			wing_faction, String(WingData.WingType.keys()[wtype]))
		if role != "":
			out.append(int(WingData.WingType[role]))
	return out


func _build_starting_wings(seed_val: int, wing_faction: int = 0) -> Array:
	return _build_roster(seed_val, 0, wing_faction)


# The one roster builder, shared by the campaign and the skirmish generator.
#
# `slot` salts the seed so two players' rosters read apart; slot 0 leaves the
# seed at the campaign's historical `seed_val ^ 0xDEADBEEF` (x ^ 0 == x), so the
# campaign roster is byte-identical to the pre-collapse one — a lockstep input,
# do not reorder the rng draws below.
#
# `pin_skill` > 0 overrides every pilot's rolled skill (skirmish pins it; the
# campaign keeps the roll). The pin is applied AFTER _new_pilot so the rng
# stream is the same either way.
func _build_roster(seed_val: int, slot: int, wing_faction: int,
		pin_skill: int = 0) -> Array:
	var out: Array = []
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val ^ 0xDEADBEEF ^ (slot * 0x9E3779B9)

	var used_callsigns: Dictionary = {}
	var used_names: Dictionary = {}

	var loadout: Array = starting_loadout(wing_faction)

	var bay_cursor := 0
	for wtype in loadout:
		var w := WingData.new()
		w.wing_type = wtype
		w.faction   = wing_faction
		w.bay_index = bay_cursor
		bay_cursor += WingData.BAY_SLOTS[wtype]

		var fixed: int = WingData.FIXED_CRAFT[wtype]
		w.craft_count = fixed
		w.max_craft   = fixed

		w.pilot = _new_pilot(rng, used_names, used_callsigns)
		if pin_skill > 0:
			w.pilot.skill_level = pin_skill
		out.append(w)
	return out


# Pre-fill a commander's deploy set with all operational wings that fit its
# carrier's bay/escort budget — the per-PlayerState mirror of
# set_default_loadout (which edits the flat fields for the local human). Called
# at campaign boot right after reset_defaults, so carrier_class is always ESCORT
# there; reading it rather than hardcoding ESCORT keeps the two sides of the
# shared rule honest if a commander is ever seeded on a bigger hull.
func _assign_default_loadout(ps: PlayerState) -> void:
	var stats: Dictionary = CARRIER_STATS[ps.carrier_class]
	ps.deployed_wing_indices = _default_deploy_indices(
		ps.wings, int(stats["bays"]), int(stats["escorts"]))
	ps.reserve_wing_indices = []


# ---------------------------------------------------------------------------
# Skirmish roster (multiplayer Phase 1 — Agent #5)
# ---------------------------------------------------------------------------
# A networked match needs ONE roster per participating player, and every client
# must build all of them identically (lockstep). This is the deterministic
# generator: composition is the fixed starting loadout (so PvP is symmetric),
# names / callsigns vary by `slot` so two players' rosters read apart, and every
# pilot's skill is pinned to SKIRMISH_PILOT_SKILL.
#
# Why pin the skill: _skill_mult maps pilot skill 1–5 onto a 0.33×–1.67× damage
# multiplier. Letting it roll would decide PvP matches on a seed draw before the
# first shot. Campaign play keeps the roll (_generate_starting_wings is
# untouched) — only skirmish normalises.
const SKIRMISH_PILOT_SKILL: int = 3

# `slot` is distinct per player so names differ; the seed is derived from the
# shared match seed so every client generates the identical roster for every
# slot. Same builder as the campaign — only the slot salt and the skill pin
# differ.
func generate_skirmish_roster(seed_val: int, slot: int, wing_faction: int = 0) -> Array:
	return _build_roster(seed_val, slot, wing_faction, SKIRMISH_PILOT_SKILL)


# Populate every peer's PlayerState with a deterministic skirmish roster +
# default loadout. Called once by NetManager at match start, on every client, so
# all of them hold the identical fleets for all players. Slot order is the
# roster's join order (already identical across clients — the host broadcasts it).
func init_skirmish_players(seed_val: int, roster: Array) -> void:
	for slot in roster.size():
		var entry: Dictionary = roster[slot]
		var pid := int(entry["peer_id"])
		var ps: PlayerState = player(pid)
		ps.peer_id       = pid
		ps.commander_id  = pid   # explicit: an entry minted before this call may predate it
		ps.team          = int(entry["team"])
		ps.display_name  = String(entry["name"])
		ps.reset_defaults()
		ps.faction       = int(entry.get("faction", 0))
		ps.wings         = generate_skirmish_roster(seed_val, slot, ps.faction)
		ps.owned_mods    = []
		ps.owned_variants = {}
		# Everything the player owns deploys — a skirmish has no pre-match
		# reserve/standby step (loadout is resolved in the lobby, spec §8).
		var deploy: Array = []
		for i in ps.wings.size():
			deploy.append(i)
		ps.deployed_wing_indices = deploy
		ps.reserve_wing_indices  = []
	# Mirror the LOCAL player's PlayerState into the flat fields so every
	# existing single-player call site (HUD, shop, replenish, debrief) keeps
	# reading the right carrier without a per-site rewrite.
	if players.has(local_peer_id):
		pull_state_to_local(local_peer_id)


func _new_pilot(rng: RandomNumberGenerator, used_names: Dictionary,
		used_callsigns: Dictionary, is_captain: bool = false) -> PilotData:
	var p := PilotData.new()
	p.is_captain = is_captain

	# Pick unique name
	var name_str := ""
	for _i in 50:
		name_str = _FIRST_NAMES[rng.randi() % _FIRST_NAMES.size()]
		if not used_names.has(name_str):
			break
	used_names[name_str] = true
	p.pilot_name = name_str

	# Pick unique callsign — captains draw from naval pool, pilots from aviator pool
	var pool: PackedStringArray = _CAPTAIN_CALLSIGNS if is_captain else _CALLSIGNS
	var cs := ""
	for _i in 50:
		cs = pool[rng.randi() % pool.size()]
		if not used_callsigns.has(cs):
			break
	used_callsigns[cs] = true
	p.callsign = cs

	p.skill_level = rng.randi_range(1, 2)   # rookies and average officers at campaign start
	return p


# ---------------------------------------------------------------------------
# Private — base maintenance
# ---------------------------------------------------------------------------

func _replenish_wings(craft_rate: float = -1.0, roster: Array = wings,
		seed_key: int = 0) -> void:
	# craft_rate < 0 → use the supply-tier replacement rate. Base docking passes
	# 1.0 for a full free craft refill. Pilot
	# replacement always uses the supply-tier rate so KIA pilots stay a real loss
	# at low supply even when craft refill is free.
	var pilot_rate := _replacement_rate()
	var rate := craft_rate if craft_rate >= 0.0 else pilot_rate
	for i in roster.size():
		var w: WingData = roster[i]
		w.replenish(rate)
		# Assign a fresh pilot if slot is empty and we have supply
		if w.pilot == null and pilot_rate > 0.3:
			var used_names: Dictionary = {}
			var used_callsigns: Dictionary = {}
			for ow: WingData in roster:
				if ow.pilot:
					used_names[ow.pilot.pilot_name] = true
					used_callsigns[ow.pilot.callsign] = true
			var rng := RandomNumberGenerator.new()
			if seed_key != 0:
				rng.seed = SimRand.mix([seed_key, i])
			else:
				rng.randomize()
			w.pilot = _new_pilot(rng, used_names, used_callsigns)
			print("[GameMgr] Replacement pilot assigned to %s wing: %s '%s'" % [
				w.type_label(), w.pilot.pilot_name, w.pilot.callsign
			])


func _tick_wound_timers(roster: Array = wings) -> void:
	for w: WingData in roster:
		if w.pilot:
			w.pilot.tick_wound()


func _maybe_degrade_models(roster: Array = wings) -> void:
	# If supply tier drops to 1 or 2, older wings degrade their model variant
	var tier := WarStateManager.supply_tier
	if tier <= 1:
		for w: WingData in roster:
			if w.model_variant < 2:
				w.model_variant += 1
	elif tier <= 2:
		for w: WingData in roster:
			if w.model_variant < 1:
				w.model_variant = 1


func _replacement_rate() -> float:
	# Fraction of lost craft restored at base, scaled by supply tier
	match WarStateManager.supply_tier:
		4: return 1.0
		3: return 0.7
		2: return 0.4
		1: return 0.15
	return 0.0


func _bays_used() -> int:
	var total := 0
	for w in wings:
		total += w.bay_slots_used()
	return total


func _carrier_label() -> String:
	match carrier_class:
		CarrierClass.ESCORT: return "Escort Carrier"
		CarrierClass.FLEET:  return "Fleet Carrier"
		CarrierClass.SUPER:  return "Supercarrier"
	return "Unknown"
