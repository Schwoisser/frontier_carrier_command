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
enum State { MENU, TACTICAL, LOBBY }
var state: State = State.MENU

# ---------------------------------------------------------------------------
# Carrier class progression
# ---------------------------------------------------------------------------
enum CarrierClass { ESCORT, FLEET, SUPER }
var carrier_class: CarrierClass = CarrierClass.ESCORT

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
		players[pid] = ps
	return players[pid]


# Copy the per-player scalars/refs FROM GameManager's flat local fields INTO the
# PlayerState for pid. The seam the lockstep engine / lobby use to snapshot the
# local player into the registry. References (wings / index arrays / owned-*) are
# shared by reference — the PlayerState mirrors the same objects the flat fields
# point at, so single-player behaviour is unchanged.
func push_local_to_state(pid: int = local_peer_id) -> void:
	var ps: PlayerState = player(pid)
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


# Inverse of push_local_to_state — copy the PlayerState scalars/refs back INTO
# GameManager's flat local fields. The lockstep engine / lobby use this to make
# the flat fields reflect a chosen peer's state before the existing call sites
# read them.
func pull_state_to_local(pid: int = local_peer_id) -> void:
	var ps: PlayerState = player(pid)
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


# ---------------------------------------------------------------------------
# Campaign init
# ---------------------------------------------------------------------------

func new_campaign(sector_count: int, seed_val: int) -> void:
	WarStateManager.start_campaign(sector_count, seed_val)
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
	# Persistent-hub flow: carrier starts in the HQ sector.
	current_sector_idx      = WarStateManager.hq_index()
	designated_mission      = null
	designated_target_idx   = -1
	designated_mission_type = 0
	drydock_in_progress     = false
	WarStateManager.set_current_sector(current_sector_idx)
	WarStateManager.periodic_tick_elapsed = 0.0
	# Persistent-hub flow: the campaign begins in the tactical view (the HQ
	# sector), not the retired BaseScreen.
	state           = State.TACTICAL
	_generate_starting_wings(seed_val)
	print("[GameMgr] Campaign started. %d wings, %d bay slots used / %d total." % [
		wings.size(), _bays_used(), carrier_bay_count()
	])


# ---------------------------------------------------------------------------
# Flow control
# ---------------------------------------------------------------------------

# Full carrier repair + wing replenishment + wound/model maintenance. Fired on
# base docking / drydock in the persistent-hub flow (no scene swap, no war tick
# — the war tick is the drydock's separate cost). The single source of truth for
# the "heal at base" behaviour the old return_to_base bundled.
func replenish_at_base() -> void:
	carrier_hull_pct = 1.0
	replenish_wings_only()


# Wings-only replenishment — refill craft, replace KIA pilots, tick wound timers,
# maintain model variants. Does NOT touch the carrier hull (drydock-only repair in
# the persistent-hub flow, decision #7). Fired free when the carrier docks at a
# friendly base; the carrier hull is repaired separately (and at the cost of war
# ticks) via the DRYDOCK action.
func replenish_wings_only() -> void:
	# Docking at a friendly base ALWAYS fully refills lost craft (rate 1.0),
	# regardless of supply tier — a friendly base is a full resupply. Pilot
	# replacement stays supply-gated inside _replenish_wings (so KIA pilots can
	# still cost the paid shop slot when supply is thin).
	_replenish_wings(1.0)
	_tick_wound_timers()
	_maybe_degrade_models()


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
	WarStateManager.advance_war(1, "jump")
	current_sector_idx = target_idx
	WarStateManager.set_current_sector(target_idx)
	SaveManager.save_game()


# Persistent-hub: record a resolved mission's outcome without leaving the
# tactical scene. Sets hull as-is (NO repair — drydock only), stores the debrief
# payload for the debrief overlay, and saves. Does not tick the war or change
# state (Part 8).
func apply_mission_outcome(final_hull: float, debrief: Dictionary) -> void:
	carrier_hull_pct = final_hull
	debrief_data = debrief
	SaveManager.save_game()


# ---------------------------------------------------------------------------
# Mission designation (strategic overlay → fly there → resolve in place)
# ---------------------------------------------------------------------------

func designate_mission(m: MissionData) -> void:
	designated_mission     = m
	designated_target_idx  = m.target_sector_idx if m != null else -1
	designated_mission_type = int(m.mission_type) if m != null else 0


func clear_designation() -> void:
	designated_mission      = null
	designated_target_idx   = -1
	designated_mission_type = 0


func carrier_bay_count() -> int:
	return CARRIER_STATS[carrier_class]["bays"]


func carrier_escort_count() -> int:
	return CARRIER_STATS[carrier_class]["escorts"]


# Pre-fill deployed_wing_indices with all operational wings that fit in the bay.
# Used as the default loadout when no saved deploy/reserve set survives load.
func set_default_loadout() -> void:
	deployed_wing_indices.clear()
	reserve_wing_indices.clear()
	var bays_used := 0
	var escorts_used := 0
	for i in wings.size():
		var w: WingData = wings[i]
		if not w.is_operational():
			continue
		if w.is_capital():
			if escorts_used + w.escort_slots_used() <= carrier_escort_count():
				deployed_wing_indices.append(i)
				escorts_used += w.escort_slots_used()
		else:
			if bays_used + w.bay_slots_used() <= carrier_bay_count():
				deployed_wing_indices.append(i)
				bays_used += w.bay_slots_used()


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
	var w: WingData = wings[wing_idx]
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
		print("[GameMgr] Wing %d (%s) has no craft remaining." % [wing_idx, w.type_label()])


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


# ---------------------------------------------------------------------------
# Weapon variant unlocks (campaign-persistent)
# ---------------------------------------------------------------------------

func is_variant_owned(slot_class: String, variant_id: String) -> bool:
	var arr: Array = owned_variants.get(slot_class, [])
	return arr.has(variant_id)


func unlock_variant(slot_class: String, variant_id: String) -> void:
	var arr: Array = owned_variants.get(slot_class, [])
	if not arr.has(variant_id):
		arr.append(variant_id)
		owned_variants[slot_class] = arr


# ---------------------------------------------------------------------------
# Roster queries
# ---------------------------------------------------------------------------

func available_wings() -> Array:
	var result: Array = []
	for w in wings:
		if w.is_operational():
			result.append(w)
	return result


func print_roster() -> void:
	print("=== CARRIER ROSTER [%s] ===" % _carrier_label())
	print("Hull: %.0f%%  Fuel: %.0f%%  Rockets: %.0f%%  Torps: %.0f%%  Ammo: %.0f%%" % [
		carrier_hull_pct * 100, fuel * 100, rockets * 100, torpedoes * 100, munitions * 100
	])
	print("Supply tier: %d  Score: %d  Bays: %d / %d used" % [
		WarStateManager.supply_tier, score, _bays_used(), carrier_bay_count()
	])
	for w in wings:
		print("  " + w.summary())
		if w.pilot:
			print("    └─ " + w.pilot.summary())
	print("================================")


# ---------------------------------------------------------------------------
# Private — roster generation
# ---------------------------------------------------------------------------

func _generate_starting_wings(seed_val: int) -> void:
	wings.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val ^ 0xDEADBEEF

	var used_callsigns: Dictionary = {}
	var used_names: Dictionary = {}

	# Default starting loadout for an Escort Carrier (6 bays):
	#   2× Fighter (1 bay each) = 2 bays
	#   1× Heavy Fighter (2 bays) = 2 bays
	#   1× Bomber (2 bays) = 2 bays
	var loadout := [
		WingData.WingType.FIGHTER,
		WingData.WingType.FIGHTER,
		WingData.WingType.HEAVY_FIGHTER,
		WingData.WingType.BOMBER,
	]

	var bay_cursor := 0
	for wtype in loadout:
		var w := WingData.new()
		w.wing_type = wtype
		w.bay_index = bay_cursor
		bay_cursor += WingData.BAY_SLOTS[wtype]

		var fixed: int = WingData.FIXED_CRAFT[wtype]
		w.craft_count = fixed
		w.max_craft   = fixed

		w.pilot = _new_pilot(rng, used_names, used_callsigns)
		wings.append(w)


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

func generate_skirmish_roster(seed_val: int, slot: int) -> Array:
	var rng := RandomNumberGenerator.new()
	# Distinct per slot so names differ; derived from the shared match seed so
	# every client generates the identical roster for every slot.
	rng.seed = seed_val ^ 0xDEADBEEF ^ (slot * 0x9E3779B9)
	var used_callsigns: Dictionary = {}
	var used_names: Dictionary = {}
	var loadout := [
		WingData.WingType.FIGHTER,
		WingData.WingType.FIGHTER,
		WingData.WingType.HEAVY_FIGHTER,
		WingData.WingType.BOMBER,
	]
	var out: Array = []
	var bay_cursor := 0
	for wtype in loadout:
		var w := WingData.new()
		w.wing_type = wtype
		w.bay_index = bay_cursor
		bay_cursor += WingData.BAY_SLOTS[wtype]
		var fixed: int = WingData.FIXED_CRAFT[wtype]
		w.craft_count = fixed
		w.max_craft   = fixed
		w.pilot = _new_pilot(rng, used_names, used_callsigns)
		w.pilot.skill_level = SKIRMISH_PILOT_SKILL
		out.append(w)
	return out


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
		ps.team          = int(entry["team"])
		ps.display_name  = String(entry["name"])
		ps.reset_defaults()
		ps.wings         = generate_skirmish_roster(seed_val, slot)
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


# Convenience wrapper for capital wings — same body, captain flag set true.
func _new_captain(rng: RandomNumberGenerator, used_names: Dictionary,
		used_callsigns: Dictionary) -> PilotData:
	return _new_pilot(rng, used_names, used_callsigns, true)


# ---------------------------------------------------------------------------
# Private — base maintenance
# ---------------------------------------------------------------------------

func _replenish_wings(craft_rate: float = -1.0) -> void:
	# craft_rate < 0 → use the supply-tier replacement rate. Base docking passes
	# 1.0 for a full free craft refill. Pilot
	# replacement always uses the supply-tier rate so KIA pilots stay a real loss
	# at low supply even when craft refill is free.
	var pilot_rate := _replacement_rate()
	var rate := craft_rate if craft_rate >= 0.0 else pilot_rate
	for w in wings:
		w.replenish(rate)
		# Assign a fresh pilot if slot is empty and we have supply
		if w.pilot == null and pilot_rate > 0.3:
			var used_names: Dictionary = {}
			var used_callsigns: Dictionary = {}
			for ow in wings:
				if ow.pilot:
					used_names[ow.pilot.pilot_name] = true
					used_callsigns[ow.pilot.callsign] = true
			var rng := RandomNumberGenerator.new()
			rng.randomize()
			w.pilot = _new_pilot(rng, used_names, used_callsigns)
			print("[GameMgr] Replacement pilot assigned to %s wing: %s '%s'" % [
				w.type_label(), w.pilot.pilot_name, w.pilot.callsign
			])


func _tick_wound_timers() -> void:
	for w in wings:
		if w.pilot:
			w.pilot.tick_wound()


func _maybe_degrade_models() -> void:
	# If supply tier drops to 1 or 2, older wings degrade their model variant
	var tier := WarStateManager.supply_tier
	if tier <= 1:
		for w in wings:
			if w.model_variant < 2:
				w.model_variant += 1
	elif tier <= 2:
		for w in wings:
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
