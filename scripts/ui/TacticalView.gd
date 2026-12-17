extends Node2D

## One tactical sector. Coordinates the fixed simulation step, input and rendering.

const StateHash = preload("res://scripts/ui/tactical/TacticalStateHash.gd")
const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const MissionBadge = preload("res://scripts/ui/MissionBadge.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const FxVisuals = preload("res://scripts/render/FxVisuals.gd")
const SpaceBackdrop = preload("res://scripts/render/SpaceBackdrop.gd")
const TacticalBotControllerScript = preload("res://scripts/sim/TacticalBotController.gd")
const SectorSimDriverScript = preload("res://scripts/sim/SectorSimDriver.gd")

# Emitted once per BattleResult this sector hands to the strategic layer
# (_write_battle_result) — battle end, or settlement when the last human leaves.
signal battle_result_written(result)

# Constants also read by the faction hooks and standalone simulation harnesses.
const ENEMY_STATS = Balance.ENEMY_STATS
const WING_STATS = Balance.WING_STATS
const ENGAGE_PROFILE = Balance.ENGAGE_PROFILE
const EVASION_SCALE = Balance.EVASION_SCALE
const CANNON_HIT_BASE = Balance.CANNON_HIT_BASE
const REARM_TIME = Balance.REARM_TIME
const REPAIR_TIME_SCALE = Balance.REPAIR_TIME_SCALE
const ENEMY_HANGAR_COMPOSITION = Balance.ENEMY_HANGAR_COMPOSITION
const PD_BUBBLE_INTERCEPT_PCT = Balance.PD_BUBBLE_INTERCEPT_PCT
const ARRIVAL_CLEARANCE = Balance.ARRIVAL_CLEARANCE
const CARRIER_INSYS_JUMP_CHANNEL = Balance.CARRIER_INSYS_JUMP_CHANNEL
const CARRIER_INSYS_JUMP_COOLDOWN = Balance.CARRIER_INSYS_JUMP_COOLDOWN
const CARRIER_INSYS_JUMP_RANGE = Balance.CARRIER_INSYS_JUMP_RANGE
const CARRIER_INSYS_JUMP_GATHER = Balance.CARRIER_INSYS_JUMP_GATHER
const GHOST_LINGER = Balance.GHOST_LINGER
const CARRIER_JUMP_FIRE_GRACE = Balance.CARRIER_JUMP_FIRE_GRACE
const NEBULA_SENSOR_MULT = Balance.NEBULA_SENSOR_MULT
const C_FRIENDLY = Style.C_FRIENDLY
const C_ENEMY = Style.C_ENEMY
const C_DANGER = Style.C_DANGER
const C_DIM = Style.C_DIM

const WORLD_W := 19800.0
const WORLD_H := 14140.0


var cam_pos  := Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
var cam_zoom := 0.16


# Wing orders
enum WingOrder { ESCORT, ATTACK, STRIKE, PATROL, RECALL, RECON, WAYPOINT }
const ORDER_LABELS := ["ESCORT", "ATTACK", "STRIKE", "PATROL", "RECALL", "RECON"]

# Tactical unit state lives separately; retain this alias for existing callers.
const TUnit = preload("res://scripts/ui/tactical/TacticalUnit.gd")

# State
var _units: Dictionary = {}     # id → TUnit
# Group craft by (team, wing_idx) in spawn order. Readers filter destroyed craft.
var _wing_index: Dictionary = {}
var _next_id := 0
# Enemy wings live in a separate wing_idx namespace from player wings. Player
# wings use indices >= 0 (matching GameManager.wings); enemy wings use unique
# negative indices starting at -2 so leader/follower grouping (_wing_craft)
# can find them while _finish's `wing_idx >= 0` filter still excludes them.
var _enemy_next_wing_idx := -2
var _carrier_id      := -1
# Team controls hostility. Each commander on that side owns a separate carrier.
# _carrier_id tracks the local camera and HUD, while the sim looks up the owner.
var _carrier_ids: Dictionary = {}   # peer_id (int) -> carrier unit id (int)
# Factions (other than the Federation) that have spawned a unit in this view,
# ascending id — the on_tick / on_visibility hook order. Never shrinks: a hook
# must be a no-op when none of its units is left.
var _active_factions: Array = []
# Units spawned with a cloak_reveal_range. 0 (always, for the Federation) skips
# the reveal pass in _update_visibility.
var _cloak_revealers: int = 0
# The side the LOCAL player is on. Drives rendering, fog and HUD only — never
# sim logic (which must evaluate identically on every client). 0 in single-player
# and for any team-0 peer; 1 for a PvP opponent's client.
var _local_team: int = 0
# Team-elimination result. -1 while the match is live.
var _match_winner_team: int = -1
# Latched once the co-op AI fleet has actually been placed, so the "all AI
# capitals dead" defeat test can't fire on the frame before the spawn.
var _coop_ai_deployed: bool = false
# One-shot latch for the "your carrier is gone but your team fights on" notice
# in a team match. Local UI feedback only — never read by the sim.
var _local_carrier_lost: bool = false

# Campaign battles use a BattleSpec for the commanders sharing this sector.
# Skirmishes take their roster from NetManager instead.
var _battle_roster = null   # BattleSpec — untyped for cold-boot class-cache safety
var _battle_active := false
# Roster owners that travelled OUT of this sector mid-battle (§11.4). Their
# carrier and wings are gone and their PlayerState already holds the writeback,
# so the battle's BattleResult must not report them a second time. Their roster
# slot stays (wing offsets must not move); a rejoin clears the mark.
var _departed_owners: Dictionary = {}

# Previous-step hull per human commander (pid -> float), used to detect new
# carrier damage for auto-scramble. Keyed by owner so every commander's carrier
# scrambles its OWN wings (§11.9 hazard 3), never "whoever is watching".
var _carrier_prev_hulls: Dictionary = {}
var _scramble_cooldown := 0.0   # suppresses duplicate scramble notifications (local view only)
var _primary_id      := -1

var _pulse        := 0.0
var _paused       := false
var _mission_time := 0.0    # sim seconds since sector arrival; always advances in _sim_step (paused with _paused)
# Waves, reinforcements and deadlines start at first contact. -1 during approach.
var _mission_engaged_time := -1.0

# Both the realtime driver and lockstep advance whole ticks. SimRandom keys use this clock.
const SIM_DT: float = 1.0 / 30.0
var _sim_tick: int = 0

# Sector sim driver (campaign multiplayer §11.2/§11.3, scripts/sim/
# SectorSimDriver.gd). Owns the global tick order over every live sector's
# TacticalView instance: commands → each instance in sector order → strategic
# round. Created lazily by the first instance (which becomes the HOST — visible,
# takes input, pumps the driver from _process); further live sectors are
# hidden sibling instances it spawns. Null until first needed.
var _driver = null   # SectorSimDriver — untyped for cold-boot class-cache safety
# HIDDEN instance: a live sector this client simulates but does not show. It
# draws nothing, takes no input, and emits no notifs / sounds / overlays /
# war-tick chips. FEEDBACK-ONLY, like _local_team — the sim must never branch on
# it, because which sector is hidden differs per client.
var _hidden: bool = false
# Sector a driver-spawned instance boots into (overrides GameManager's current
# sector, which is the LOCAL player's). -1 = the host's normal boot.
var _host_sector_idx: int = -1

# An active lockstep engine schedules commands and gates simulation ticks.
@onready var _lockstep: Node = get_node_or_null("/root/LockstepEngine")

# Keep each salt stable and unique so rolls with the same tick and IDs
# (e.g. hit and damage) use independent deterministic streams.
const _SALT_CANNON_HIT: int    = 0x4849_5400      # "HIT"  — cannon hit gate
const _SALT_CANNON_DMG: int    = 0x444D_4700      # "DMG"  — damage roll (cannon)
const _SALT_CANNON_MISS: int   = 0x4D49_5353      # "MISS" — cannon miss lateral jitter
const _SALT_ACE_CRIT: int      = 0x4143_4500      # "ACE"  — ACE crit roll
const _SALT_PROJ_DMG: int      = 0x5044_4D47      # "PDMG" — damage roll (projectile impact)
const _SALT_PROJ_EVADE: int    = 0x4556_4144      # "EVAD" — missile/torpedo evasion
const _SALT_PD_INTERCEPT: int  = 0x5044_4943      # "PDIC" — PD-bubble intercept
const _SALT_STEALTH_ENC: int   = 0x5354_4C48      # "STLH" — stealth-encounter frame roll
const _SALT_PATROL_ANGLE: int  = 0x5054_524C      # "PTRL" — PATROL/RECON patrol_angle
const _SALT_SPAWN_SCATTER: int = 0x5350_574E      # "SPWN" — wing spawn scatter
const _SALT_RESUPPLY: int      = 0x5253_5550      # "RSUP" — resupply transport + interceptor
const _SALT_JUMP_POINTS: int   = 0x4A504E54      # "JPNT" — ambient jump-point count
const _SALT_DEFEND_WAVE: int   = 0x4457_4156      # "DWAV" — DEFEND wave origin / jitter
const _SALT_MISSION_BUILD: int = 0x4D42_4C44      # "MBLD" — mission-builder RNG seeds
const _SALT_ENEMY_LAUNCH: int  = 0x454C_4348      # "ELCH" — enemy hangar launch scatter
const _SALT_STEALTH_PICK: int  = 0x5350_4943      # "SPIC" — stealth-encounter JP pick
const _SALT_BASE_DOCK: int     = 0x4244_4F4B      # "BDOK" — base-dock replacement pilots

# Projectile IDs follow spawn order and are part of the lockstep state hash.
var _proj_next_id: int = 0


# Fog of war — last known position of each enemy (id → {pos, facing, type})
# Per-SIDE last-known memory. _last_known_by_team[t] maps an OPPOSING unit id ->
# {pos, facing, type, last_seen}. Side-indexed, not client-indexed, so it is
# identical on every peer — wing AI navigates to last-known positions, which
# makes this sim state, not a render cache. Side 0's memory is fed by
# _visible_enemy_ids, side 1's by _visible_friendly_ids.
var _last_known_by_team: Dictionary = {0: {}, 1: {}}

# Per-SIDE array of the opposing units that side can currently see. Rebuilt once
# per tick in _update_visibility, in _units order. The id SETS above stay the
# membership test; this is the iteration surface for the per-craft target
# pickers, which would otherwise each re-resolve every id to a unit.
var _vis_units_by_team: Dictionary = {0: [], 1: []}


# Active sensor pings (Scout ability). Each entry:
#   {pos: Vector2, ttl: float, life: float}
# While ttl > 0: the visual ring expands and any enemy within PING_RADIUS of
# pos is force-added to _visible_enemy_ids, regardless of fog/nebula.
var _pings: Array = []

# Scout passive Ping — mission-only state. _scout_seen_capitals is the
# first-contact ledger (enemy_id → true) so the Scout pings at most once per
# capital ever. Cleared on _setup_battle / _setup_mission start.
var _scout_seen_capitals: Dictionary = {}


# Map hazards — nebulas (sensor obscurer, both teams) and asteroid fields
# (impassable to capitals, traversable by small craft). Mission-only state.
# Schema:
#   Nebula:        {kind: "nebula",   center: Vector2, radius: float, blobs: Array}
#                  blobs := [{off: Vector2, r: float}]  (overlapping circle union)
#   AsteroidField: {kind: "asteroid", center: Vector2, radius: float, rocks: Array}
#                  rocks := [{off: Vector2, r: float}]  (individual asteroid blips)
var _hazards: Array = []
var _asteroid_hazards: Array = []   # cached subset of _hazards (kind == "asteroid"); rebuilt at _spawn_hazards

# Parallax layers and galaxies are seeded per sector.
var _starfield: Array = []
var _galaxies: Array  = []
var _backdrop: SpaceBackdrop = null   # painted region backdrop, made on first draw

# Spatial hash for nearest-unit queries. Rebuilt every frame in _update_visibility
# from end-of-frame positions, then queried in the next frame's AI step (the same
# 1-frame staleness already accepted by _visible_enemy_ids). Bucket size chosen so
# typical detect_range (500–1000 px) fits inside a 3×3 ring scan.
const _GRID_BUCKET := 1024
var _grid_t0: Dictionary = {}   # team 0  — Vector2i bucket → Array[TUnit]
var _grid_t1: Dictionary = {}   # team 1  — Vector2i bucket → Array[TUnit]

# Bucket cache of inbound enemy missiles + torpedoes (team == 1) for the four
# saturation-scan call sites: _try_passive_flak_cloud, _try_passive_pd_surge,
# _try_carrier_pd_curtain, _try_passive_split_s. Rebuilt at the tail of
# _advance_projectiles each frame.
var _enemy_proj_bucket: Dictionary = {}   # Vector2i → Array[Dictionary]
# Mirror bucket for team-0 (player) missiles + torpedoes. Lets enemy reactive
# passives (Split-S on enemy fighters) scan inbound friendly fire symmetrically
# without walking the full _projectiles list. Rebuilt in the same loop as
# _enemy_proj_bucket.
var _friendly_proj_bucket: Dictionary = {} # Vector2i → Array[Dictionary]

# Lazy capital-ID cache for _apply_hazard_pushback. Capitals (player carrier
# excluded) are the only units that take asteroid pushback. Rebuilding once per
# second is robust against mid-mission spawn waves (DEFEND reinforcements,
# CARRIER_STRIKE jump-ins) without instrumenting every _units[u.id] = u site.
# Dead/erased IDs are filtered at iteration time by the `id in _units` guard.
var _capital_ids: Array[int] = []
var _capital_ids_built_until: float = -1.0


# Enemy capital ships destroyed during this mission (per class). Streamed back
# to WarStateManager (via _flush_pending_kills) so the sector's enemy_fleet
# decrements in real time during the engagement.
var _enemy_killed_by_class: Dictionary = {
	"frigates":         0,
	"destroyers":       0,
	"cruisers":         0,
	"support_carriers": 0,
	"carriers":         0,
}
# True once the carrier has reached the relief engagement (or the grace elapsed).
# Until then the all-allies-dead fail is suppressed and allies take reduced
# damage, so the 25%-hull critical ally survives the (now short) approach.
var _relieve_relief_reached := false

# Friendly NPC capital losses during BATTLE missions — reported back via
# GameManager so the sector's friendly_fleet decrements like enemy kills do.
var _friendly_killed_by_class: Dictionary = {
	"frigates":         0,
	"destroyers":       0,
	"cruisers":         0,
	"support_carriers": 0,
	"carriers":         0,
}

# Streaming war-feedback ledgers (Part 4, decision #2). Every capital death
# recorded into _enemy_killed_by_class / _friendly_killed_by_class also appends a
# one-class delta here. A WAR_FLUSH_INTERVAL timer in _process flushes these to
# the CURRENT sector via WarStateManager.apply_mission_kills/apply_friendly_losses
# so the occupied sector thins (and can flip) mid-fight, then clears them.
# IMPORTANT: only ACTUAL deaths from _apply_damage append here — escaped/erased
# primaries (CARRIER_STRIKE jump-out, STRIKE escape) are NOT streamed (they
# decrement _enemy_killed_by_class but never appended here, so they never reach
# the war state as a kill).
var _pending_war_kills: Dictionary = {}
var _pending_war_losses: Dictionary = {}
var _war_flush_timer: float = 0.0


# Simulated projectiles (missiles / torpedoes). Each:
# {kind: "missile"|"torpedo", pos, vel, target_id, team, ttl, life,
#  attacker_id, damage_mul, bias_capital, bias_fighter, attack_power, defense_seed}
var _projectiles: Array = []


# Mission outcome
# "active"   — mission objective live; per-type tickers run, _check_mission evals.
# "success"  — objective met; the end-of-mission banner shows, _end_timer counts
#              down to the debrief overlay (combat keeps running underneath).
# "failure"  — objective failed; same banner→debrief path.
# "resolved" — debrief dismissed (Part 8). The mission is OVER but the player
#              stays in the live sector — combat (AI / weapons / projectiles)
#              keeps running while ALL mission-specific tickers hard-stop.
var _mission_state := "active"  # "active" | "success" | "failure" | "resolved"
var _end_timer     := 0.0
var _end_label     := ""
# Banner colour only: did the LOCAL player's side win? _mission_state is the
# mission OWNER's outcome (sim state, identical on every client); in PvP the
# two can differ, so the end banner reads this instead. Never read by the sim.
var _end_local_won := false

var _mission: MissionData = null
# Commander (peer / owner id) whose designated mission `_mission` is (§11.9
# hazard 1). -1 = no designation adopted — _mission_owner_id() then falls back
# to the lowest-id human commander on this map. See _adopt_designated_mission.
var _mission_owner: int = -1

# Persistent-hub flow: the sector whose tactical map is currently loaded. Mirror
# of GameManager.current_sector_idx; authoritative runtime value while playing.
var _current_sector_idx: int = -1

# Ambient sector-spawn policy (Part 4). Decides which side(s) of a sector's
# garrison are painted onto the tactical map from its SectorData fleet dicts.
# AMBIENT_NONE means the active mission mints its own complete composition, so
# the ambient pass is skipped to avoid double-spawning.
enum {
	AMBIENT_FULL,           # both sides present (contested sector)
	AMBIENT_ENEMY_ONLY,     # enemy garrison only (enemy-held sector)
	AMBIENT_FRIENDLY_ONLY,  # allied garrison only (friendly-held sector)
	AMBIENT_NONE,           # mission owns the spawn — skip ambient
}


# Mission-specific state
var _station_id  := -1
var _escort_id   := -1
var _escort_dest := Vector2.ZERO

# DEFEND waves
var _wave_data:         Array  = []
var _wave_num:          int    = 0
var _wave_timer:        float  = 0.0
var _all_waves_spawned: bool   = false

# DEFEND depots — 2-3 supply depots scattered near the station. Lose if
# more than half are destroyed (station death is also a fail). Boss wave
# tags one cruiser as the command target — killing it ends the mission
# in a victory immediately.
var _depot_ids: Array[int] = []
var _depot_initial_count: int = 0
var _command_target_id: int = -1

# LOGISTIC_STRIKE — enemy supply convoy crossing the sector. Mission succeeds
# when every transport is destroyed; fails if every transport jumps out. The
# transports (team 1) move in a line toward the right-side jump-out point and
# despawn (counted as escaped) when they reach it.
var _logistic_transport_ids: Array[int] = []
var _logistic_initial_count: int = 0
var _logistic_escaped: int = 0
var _logistic_jump_out: Vector2 = Vector2.ZERO

# ESCORT_RESUPPLY — friendly convoy of 3 transports running for the destination
# jump point under hostile screen. Mission resolves into a tiered outcome based
# on how many transports survive. Each transport is tracked individually; on
# reaching the destination it counts as "delivered" (despawn + flash); when
# destroyed in flight it counts as "lost". When delivered + lost == 3 the
# mission ends and outcome_tier on MissionData is set to delivered count.
var _resupply_transport_ids: Array[int] = []
var _resupply_delivered: int = 0
var _resupply_lost: int = 0

# INTERCEPT — enemy frigate probe heading for the friendly border. Each frigate
# spawns with ai_state == "probe" and steers toward a left-edge waypoint while
# ignoring the player; if a friendly enters detect_range it flips aggressive.
# A frigate that crosses the waypoint within INTERCEPT_ESCAPE_DIST counts as
# escaped (despawned, intel leaked). Outcome tier in _check_mission():
#   3 — every probe destroyed, zero escapes (clean sweep, +1 frigate to border)
#   1 — every probe destroyed but some escaped (partial)
#   0 — half or more escaped (failure)
var _intercept_initial: int = 0
var _intercept_escaped: int = 0
var _intercept_border_sector: int = -1
var _intercept_outcome_tier: int = -1
# Probes killed forward (x > WORLD_W*0.5) — gates the tier-3 reinforcement bonus
# so forward-deploying (committing wings to intercept mid-map) is rewarded over
# passively camping the goal line. Reset per sector load.
var _intercept_forward_kills: int = 0

# RECON scan nodes — array of dicts {center, radius, progress, done}
var _scan_nodes: Array = []
var _scan_done:  bool  = false

# Encounter / jump points
var _jump_points: Array = []   # Array[Vector2]
var _encounter_timer: float = 0.0

# Travel jump points (Part 2) — one per adjacent sector of the current sector,
# placed on the tactical-map edge by strategic bearing. Distinct from
# _jump_points (enemy-wave spawn origins) and the travel jump points (_travel_jps).
# Each entry: {pos: Vector2, neighbor_idx: int}. Mission-only; rebuilt on every
# sector load in _spawn_sector_contents.
var _travel_jps: Array = []
var _jumping: bool = false

# TacticalOverlays hosts a single screen and handles single-player pause.
enum OverlayKind { NONE, STRATEGIC, SHOP, DRYDOCK, DEBRIEF }

# Friendly bases replenish wings on docking. Hull repairs require the drydock.
var _base_pos: Vector2 = Vector2.ZERO
# Per-commander dock edge flags: pid -> true while that commander's carrier is
# parked at the base this dock (one free wing replenish per dock, per commander).
var _docked_at_base: Dictionary = {}


# CARRIER_STRIKE reinforcement progress — index into
# CARRIER_STRIKE_REINFORCEMENT_TIMES; advances each time a wave fires.
# Mission-only; not persisted.
var _carrier_strike_reinforce_idx: int = 0


# Resupply state
# Per-commander supply runs (§11.9 hazard 3): pid -> {"transport": int unit id,
# "done": bool}. One call per commander per sector visit; the transport is
# stamped with the caller's owner id and docks with THAT commander's carrier.
var _resupply_runs: Dictionary = {}

# Leaving an active designated mission awards partial kill credit via RETREAT_SCORE_MULT.
var _retreated: bool = false


# Fog of war — enemy IDs currently detected by a friendly unit
var _visible_enemy_ids: Dictionary = {}
# Symmetric fog: friendly IDs currently detected by an enemy unit. Built in the
# same pass as _visible_enemy_ids — see _update_visibility. Cloaked friendlies
# (Stealth Fighter) are excluded mirroring the enemy-cloak gate.
var _visible_friendly_ids: Dictionary = {}

# Enemy charge grants are frozen from the supply tier at mission start.
var _ai_tuning: Dictionary = {}


# Each sector has its own helpers. The view owns the shared simulation state
# and schedules each phase in _sim_step().

# Sector setup and missions
const SectorLifecycleScript = preload("res://scripts/ui/tactical/SectorLifecycle.gd")
const TacticalSpawnerScript = preload("res://scripts/ui/tactical/TacticalSpawner.gd")
const TacticalFactionsScript = preload("res://scripts/ui/tactical/TacticalFactions.gd")
const WingFlightsScript = preload("res://scripts/ui/tactical/WingFlights.gd")
const TacticalMissionSpawnsScript = preload("res://scripts/ui/tactical/TacticalMissionSpawns.gd")
const TacticalMissionsScript = preload("res://scripts/ui/tactical/TacticalMissions.gd")
const MissionResolverScript = preload("res://scripts/ui/tactical/MissionResolver.gd")

var _sector_lifecycle: SectorLifecycleScript = SectorLifecycleScript.new(self)
var _spawner: TacticalSpawnerScript = TacticalSpawnerScript.new(self)
var _factions: TacticalFactionsScript = TacticalFactionsScript.new(self)
var _wing_flights: WingFlightsScript = WingFlightsScript.new(self)
var _mission_spawns: TacticalMissionSpawnsScript = TacticalMissionSpawnsScript.new(self)
var _missions: TacticalMissionsScript = TacticalMissionsScript.new(self)
var _mission_resolver: MissionResolverScript = MissionResolverScript.new(self)

# Fixed-step simulation
const TacticalCommandsScript = preload("res://scripts/ui/tactical/TacticalCommands.gd")
const TacticalMovementScript = preload("res://scripts/ui/tactical/TacticalMovement.gd")
const TacticalAbilitiesScript = preload("res://scripts/ui/tactical/TacticalAbilities.gd")
const TacticalTargetingScript = preload("res://scripts/ui/tactical/TacticalTargeting.gd")
const TacticalWeaponsScript = preload("res://scripts/ui/tactical/TacticalWeapons.gd")
const TacticalDamageScript = preload("res://scripts/ui/tactical/TacticalDamage.gd")
const TacticalProjectilesScript = preload("res://scripts/ui/tactical/TacticalProjectiles.gd")
const TacticalCombatScript = preload("res://scripts/ui/tactical/TacticalCombat.gd")
const TacticalHazardsScript = preload("res://scripts/ui/tactical/TacticalHazards.gd")
const TacticalLogisticsScript = preload("res://scripts/ui/tactical/TacticalLogistics.gd")
const TacticalSensorsScript = preload("res://scripts/ui/tactical/TacticalSensors.gd")

var _commands: TacticalCommandsScript = TacticalCommandsScript.new(self)
var _tc_move: TacticalMovementScript = TacticalMovementScript.new(self)
var _abilities: TacticalAbilitiesScript = TacticalAbilitiesScript.new(self)
var _targeting: TacticalTargetingScript = TacticalTargetingScript.new(self)
var _weapons: TacticalWeaponsScript = TacticalWeaponsScript.new(self)
var _damage: TacticalDamageScript = TacticalDamageScript.new(self)
var _ordnance: TacticalProjectilesScript = TacticalProjectilesScript.new(self)
var _tc_combat: TacticalCombatScript = TacticalCombatScript.new(self)
var _tc_haz: TacticalHazardsScript = TacticalHazardsScript.new(self)
var _logistics: TacticalLogisticsScript = TacticalLogisticsScript.new(self)
var _sensors: TacticalSensorsScript = TacticalSensorsScript.new(self)

# Input and presentation
const TacticalEffectsScript = preload("res://scripts/ui/tactical/TacticalEffects.gd")
const TacticalFeedbackScript = preload("res://scripts/ui/tactical/TacticalFeedback.gd")
const TacticalProfilerScript = preload("res://scripts/ui/tactical/TacticalProfiler.gd")
const TacticalUiStateScript = preload("res://scripts/ui/tactical/TacticalUiState.gd")
const TacticalInputScript = preload("res://scripts/ui/tactical/TacticalInput.gd")
const TacticalRendererScript = preload("res://scripts/ui/tactical/TacticalRenderer.gd")
const TacticalHudScript = preload("res://scripts/ui/tactical/TacticalHud.gd")
const TacticalOverlaysScript = preload("res://scripts/ui/tactical/TacticalOverlays.gd")

var _effects: TacticalEffectsScript = TacticalEffectsScript.new(self)
var _feedback: TacticalFeedbackScript = TacticalFeedbackScript.new(self)
var _profiler: TacticalProfilerScript = TacticalProfilerScript.new(self)
var ui: TacticalUiStateScript = TacticalUiStateScript.new()
var _input_handler: TacticalInputScript = TacticalInputScript.new(self)
var _renderer: TacticalRendererScript = TacticalRendererScript.new(self)
var _hud: TacticalHudScript = TacticalHudScript.new(self)
var _overlays: TacticalOverlaysScript = TacticalOverlaysScript.new(self)


# Faction hooks append visual cues through these existing view properties.
var _tracers: Array:
	get: return _effects.tracers
var _flashes: Array:
	get: return _effects.flashes
var _wartick_chips: Array:
	get: return _feedback.wartick_chips
var _notif_msg: String:
	get: return _feedback.notif_msg
	set(value): _feedback.notif_msg = value

# The headless benchmarks reset the sample window between measurement runs.
var _perf_samples: Dictionary:
	get: return _profiler.samples
	set(value): _profiler.samples = value


func _perf_dump() -> void:
	_profiler.dump()


func _ready() -> void:
	# Persistent-hub flow: the carrier boots into its current sector. Adopt the
	# designated mission ONLY when standing in its target sector; otherwise this
	# is an ambient sector and Part 4 (_spawn_sector_fleets) spawns its garrison
	# from the sector's own fleet dicts — _mission stays null.
	_current_sector_idx = GameManager.current_sector_idx
	if _host_sector_idx >= 0:
		_current_sector_idx = _host_sector_idx
	if _current_sector_idx < 0:
		_current_sector_idx = WarStateManager.hq_index()
	_mission = null
	_mission_owner = -1
	# Per-commander pick (§11.9 hazard 1) — see _adopt_designated_mission.
	if not _adopt_designated_mission(_current_sector_idx) \
			and GameManager.current_mission != null:
		# Legacy single-mission entry path (and standalone runs that pre-set it).
		_mission = GameManager.current_mission
		_mission_owner = GameManager.local_peer_id
	# Standalone fallback (no campaign loaded) — keep TacticalView runnable solo.
	if _mission == null and WarStateManager.sectors.is_empty():
		_mission = MissionGenerator.generate_mission()
		_mission_owner = GameManager.local_peer_id
		_current_sector_idx = _mission.target_sector_idx
	_ai_tuning = _factions._enemy_ai_tuning(_factions._enemy_tuning_tier())
	# War-tick feedback (Part 10) — buffer control flips during a tick and flush
	# them into the chip stack when the tick completes.
	if not WarStateManager.sector_control_changed.is_connected(_feedback._on_sector_control_changed):
		WarStateManager.sector_control_changed.connect(_feedback._on_sector_control_changed)
	if not WarStateManager.war_advanced.is_connected(_feedback._on_war_advanced):
		WarStateManager.war_advanced.connect(_feedback._on_war_advanced)
	# Net lifecycle — surface a dropped peer / lost host as a banner
	# instead of letting the match silently freeze at the barrier.
	if not NetManager.peer_dropped.is_connected(_feedback._on_net_peer_dropped):
		NetManager.peer_dropped.connect(_feedback._on_net_peer_dropped)
	if not NetManager.match_ended.is_connected(_feedback._on_net_match_ended):
		NetManager.match_ended.connect(_feedback._on_net_match_ended)
	_spawner._spawn_all()
	_spawner._boot_campaign_instances()
	# Center camera on carrier
	if _carrier_id in _units:
		cam_pos = _units[_carrier_id].position
	# Auto-select first wing
	for u in _units.values():
		if u.is_wing and not u.docked:
			ui.selected_id = u.id
			break
	set_process_input(true)


func _process(delta: float) -> void:
	_profiler.begin("process_total")
	_pulse = fmod(_pulse + delta * 2.0, TAU)

	# Camera pan from held keys (allowed while paused, but suppressed while an
	# overlay owns the screen — overlays freeze the sim AND the camera).
	if not _overlay_active():
		var pd := _input_handler.pan_dir()
		if pd != Vector2.ZERO:
			cam_pos += pd * Style.PAN_SPEED * delta / cam_zoom

	# In multiplayer even paused clients must keep advancing the lockstep barrier.
	var mp_live: bool = _lockstep != null and _lockstep.active
	if not mp_live and (_paused or _overlay_active()):
		queue_redraw()
		_profiler.finish("process_total")
		return

	if mp_live:
		# One confirmed tick advances every live sector. Only missing input counts
		# as a stall, since a high frame rate can also yield frames with no ticks.
		_lockstep.drive(_get_driver(), delta)
		if _lockstep.is_stalled():
			_feedback.lockstep_stall_frames += 1
		else:
			_feedback.lockstep_stall_frames = 0
	else:
		# Single-player accumulates wall time in the same fixed steps.
		_get_driver().advance_realtime(delta)

	queue_redraw()
	_profiler.finish("process_total")


# One fixed step for this sector. The order here is part of lockstep.
# SectorSimDriver advances the strategic clock once after all sectors step.
func _sim_step() -> void:
	_sim_tick += 1
	var delta := SIM_DT

	# Combat continues after mission resolution. Only travel resets this clock.
	_mission_time += delta

	# Each peer applies the same bot commands locally before movement.
	if TacticalBotControllerScript.should_decide(_sim_tick):
		_run_bot_controllers()

	_abilities.expire_boosts()

	# Faction hooks run in ascending faction order.
	for f: int in _active_factions:
		FactionHulls.handler(f).on_tick(self, delta)

	# Complete jumps before steering so formations use their new positions.
	_tick_insys_jumps(delta)

	# Always move team 0 first. Human commanders can also be on team 1.
	_tc_move.tick_movement(delta)

	_profiler.begin("hazard")
	_tc_haz._apply_hazard_pushback(delta)
	_profiler.finish("hazard")

	_profiler.begin("weapons")
	_weapons._update_weapons(delta)
	_profiler.finish("weapons")
	_profiler.begin("projectiles")
	_advance_projectiles(delta)
	_profiler.finish("projectiles")

	# Settle accumulated capital losses even during an ongoing battle.
	_war_flush_timer += delta
	if _war_flush_timer >= Balance.WAR_FLUSH_INTERVAL:
		_war_flush_timer = 0.0
		if not _pending_war_kills.is_empty() or not _pending_war_losses.is_empty():
			_sector_lifecycle._flush_pending_kills()

	_effects.tick(delta)
	_decay_ttl_list(_pings, delta)
	_decay_ttl_list(_feedback.wartick_chips, delta)
	_missions.tick_objectives(delta)

	if _feedback.notif_ttl > 0.0:
		_feedback.notif_ttl -= delta

	_logistics.tick_base_docking()
	_logistics.tick_resupply(delta)

	_profiler.begin("dock_repair")
	_logistics.tick_repairs(delta)
	_profiler.finish("dock_repair")

	_logistics.tick_auto_scramble(delta)

	_profiler.begin("mission")
	if _mission_state == "active":
		_missions._tick_carrier_strike_reinforcements()
		_check_mission()
	elif _mission_state in ["success", "failure"]:
		_end_timer -= delta
		if _end_timer <= 0.0:
			_mission_resolver._resolve_mission()
	_profiler.finish("mission")

	_profiler.begin("fog")
	_update_visibility()
	_profiler.finish("fog")


# Fog of war

func _update_visibility() -> void:
	_sensors._update_visibility()


func _draw() -> void:
	_profiler.begin("draw_total")
	_profiler.begin("draw_world")
	_renderer._draw_world()
	_profiler.finish("draw_world")
	_profiler.begin("draw_hud")
	_hud._draw_hud()
	_profiler.finish("draw_hud")
	_profiler.finish("draw_total")
	# F3 overlay drawn AFTER all timed sections so it doesn't pollute its own
	# numbers. Cost when toggled off: a single bool check.
	if _profiler.hud_visible:
		_profiler.draw_hud(ThemeDB.fallback_font)


# Input

func _input(event: InputEvent) -> void:
	_input_handler.handle_input(event)


# Persistent-hub sector load / unload lifecycle (Part 1)

func _begin_jump(neighbor_idx: int) -> void:
	_sector_lifecycle._begin_jump(neighbor_idx)


func _travel_in_place(pid: int, neighbor_idx: int) -> void:
	_sector_lifecycle._travel_in_place(pid, neighbor_idx)


func has_live_commander(pid: int) -> bool:
	return _sector_lifecycle.has_live_commander(pid)


func has_other_human(exclude_pid: int) -> bool:
	return _sector_lifecycle.has_other_human(exclude_pid)


func has_human_commander() -> bool:
	return _sector_lifecycle.has_human_commander()


func depart_commander(pid: int, dest_idx: int) -> void:
	_sector_lifecycle.depart_commander(pid, dest_idx)


func admit_traveler(pid: int, origin_idx: int) -> void:
	_sector_lifecycle.admit_traveler(pid, origin_idx)


func place_traveler(pid: int, origin_idx: int) -> void:
	_sector_lifecycle.place_traveler(pid, origin_idx)


func settle_and_release() -> void:
	_sector_lifecycle.settle_and_release()


func focus_local_carrier() -> void:
	_sector_lifecycle.focus_local_carrier()


# Ownership / view helpers
# Three distinct questions the code used to answer with `team == 0`:
#   "is this MINE to command and list in my panels?"  -> _is_local_unit
#   "is this on MY SIDE (green, not a target)?"       -> _is_friendly_view
#   "can MY SIDE see it right now?"                   -> _fog_hidden
# In single-player all three collapse back onto team 0, so behaviour is
# unchanged; in a PvP match the local player may be on team 1 and they diverge.

# Wing-index stride between players. wing_idx keys _wing_index (per side), so two
# teammates both holding roster wings 0..3 must not collide. Local player in
# single-player is slot 0, giving stride 0 and wing_idx == roster_idx.
const PEER_WING_STRIDE: int = 64

# Commanded by this client's player — the set the wings panel, hotkeys, the
# order rosette and the loadout reconcile act on.
func _is_local_unit(u: TUnit) -> bool:
	return u != null and not u.ai_controlled \
		and u.owner_peer_id == GameManager.local_peer_id


# On the local player's side (teammates included). Drives blip colour, the
# "friendly" hit-test, and target eligibility in the UI.
func _is_friendly_view(u: TUnit) -> bool:
	return u != null and u.team == _local_team


# The visibility set belonging to a SIDE. Both are computed every tick in
# _update_visibility and are identical on every client (sim state, not per-view):
# _visible_enemy_ids is "what team 0 sees of team 1", _visible_friendly_ids the
# mirror. A team-1 client reads the mirror, which is why rendering must go
# through here rather than touching _visible_enemy_ids directly.
func _vis_set_for(team: int) -> Dictionary:
	return _visible_enemy_ids if team == 0 else _visible_friendly_ids


# The opposing units a SIDE can currently see, as an array. Iterate this; use
# _vis_set_for only when you need a membership test on a known id.
func _vis_units_for(team: int) -> Array:
	return _vis_units_by_team[1 if team == 1 else 0]


# The last-known memory belonging to a SIDE (what side `team` remembers of its
# opponents). Mirror of _vis_set_for.
func _last_known_for(team: int) -> Dictionary:
	return _last_known_by_team[1 if team == 1 else 0]


# Is `u` hidden from the local player's side by fog of war?
func _fog_hidden(u: TUnit) -> bool:
	if u == null or u.team == _local_team:
		return false
	return not _vis_set_for(_local_team).has(u.id)


# Blip colour for `u` from the local player's point of view. Three reads, not
# two: your own hulls stay the familiar friendly green, a TEAMMATE's
# shift to C_ALLY so you can tell at a glance which bombers you can actually
# order, and everything on the other side is C_ENEMY. Single-player only ever
# produces the first two colours, and never the ally tint (you own everything).
func _side_color(u: TUnit) -> Color:
	if u.team != _local_team:
		return Style.C_ENEMY
	if u.owner_peer_id != GameManager.local_peer_id and not u.ai_controlled:
		return Style.C_ALLY
	return Style.C_FRIENDLY


# Colour of a shot fired by side `team`, from the local player's point of view.
# Shots and tracers store the shooter's team and pick the colour at draw time
# (the shooter may be dead by then), so a team-1 player sees their own fire in
# the friendly colour.
func _team_color(team: int) -> Color:
	return Style.C_FRIENDLY if team == _local_team else Style.C_ENEMY


# Draw colour of a _tracers entry. An entry with "team" is a shot: side colour,
# then the optional variant tint ("variant_id") and "lighten". An entry without
# it is a fixed-colour effect and carries its own "col".
func _tracer_color(tr: Dictionary) -> Color:
	if not tr.has("team"):
		return tr.get("col", Style.C_TEXT)
	var c: Color = _variant_tint(_team_color(int(tr["team"])),
		_variant_fx(String(tr.get("variant_id", ""))))
	var lighten: float = float(tr.get("lighten", 0.0))
	return c.lightened(lighten) if lighten > 0.0 else c


# The carrier that owns `u` — its escort anchor, RTB destination and dock point.
# Single-player always resolves to the one carrier; multiplayer resolves per
# owning peer so a teammate's bomber does not try to land on your deck. A unit
# whose owner has no carrier here (an owner-0 mission prop in a match) falls
# back to the mission owner's carrier — sim state, identical on every client —
# never to _carrier_id, which is the local player's and differs per client.
func _carrier_for(u: TUnit) -> TUnit:
	if u != null:
		var own: TUnit = _carrier_of(u.owner_peer_id)
		if own != null:
			return own
	return _mission_owner_carrier()


# Mission ownership (§11.9 hazards 1-3)
#
# The sim never asks "the local player's carrier" (_carrier_id differs per
# client and per hidden instance). It asks for a COMMANDER's carrier: a unit's
# owner (_carrier_for), or the mission owner — the commander whose designated
# mission this instance is running (_mission_owner), else the lowest-id human
# commander on the map. Single-player: both resolve to the one local carrier.

# Bots are registered with is_bot; anyone else (the local commander, a remote
# human, an unregistered match peer) is human.
func _is_human_commander(pid: int) -> bool:
	if GameManager.players.has(pid):
		return not GameManager.player(pid).is_bot
	return true


# Human commanders with a carrier on THIS map, ascending owner id.
func _instance_human_ids() -> Array[int]:
	var out: Array[int] = []
	for pid: int in _carrier_ids:
		if _is_human_commander(pid):
			out.append(pid)
	out.sort()
	return out


# Commander `pid`'s carrier on this map, or null. A map that never populated
# _carrier_ids (legacy / test mounts) resolves the local commander through
# _carrier_id.
func _carrier_of(pid: int) -> TUnit:
	if _carrier_ids.has(pid):
		return _units.get(int(_carrier_ids[pid])) as TUnit
	if _carrier_ids.is_empty() and pid == GameManager.local_peer_id:
		return _units.get(_carrier_id) as TUnit
	return null


# The commander that owns this instance's objective: the adopted designation's
# owner, else the lowest-id human with a carrier here, else -1 (a bot-only
# instance — nobody is credited). Pure function of synchronized state.
func _mission_owner_id() -> int:
	if _mission_owner >= 0:
		return _mission_owner
	var ids: Array[int] = _instance_human_ids()
	if not ids.is_empty():
		return ids[0]
	return GameManager.local_peer_id if _carrier_ids.is_empty() else -1


func _mission_owner_carrier() -> TUnit:
	return _carrier_of(_mission_owner_id())


# The mission owner's side (0 / 1). Carriers are never erased on death, so a
# dead owner still reports its side; no owner carrier falls back to side 0.
func _mission_owner_team() -> int:
	var c: TUnit = _mission_owner_carrier()
	return c.team if c != null else 0


# Mission-selection rule (§11.9 hazard 1). Among HUMAN commanders, in ascending
# owner id, the first whose designated mission targets `sector_idx` AND who is
# currently in `sector_idx` owns this instance's objective. Every commander is
# read through CampaignCmds.commander (flat fields for the local one, its
# PlayerState otherwise) and every designation carries the full MissionData
# (CampaignCommands.designate stores it for remote commanders too), so the pick
# is identical on every client whichever human is local. Bots never designate
# a tactical objective. Single-player: only the local commander exists, so this
# is exactly the old "adopt GameManager.designated_mission" check. Sets
# _mission + _mission_owner and returns true on adoption.
func _adopt_designated_mission(sector_idx: int) -> bool:
	for pid: int in _designating_human_ids():
		var co: Object = CampaignCmds.commander(pid)
		if co == null:
			continue
		var m: MissionData = co.designated_mission
		if m == null or int(co.designated_target_idx) != sector_idx:
			continue
		if _commander_sector(co) != sector_idx:
			continue
		_mission = m
		_mission_owner = pid
		return true
	return false


# Every human commander (registry humans plus the local one), ascending id.
func _designating_human_ids() -> Array[int]:
	var out: Array[int] = []
	var local_pid: int = GameManager.local_peer_id
	if _is_human_commander(local_pid):
		out.append(local_pid)
	for pid: int in GameManager.players:
		if pid != local_pid and _is_human_commander(pid):
			out.append(pid)
	out.sort()
	return out


# A commander's strategic sector; an unplaced (-1) commander sits at HQ, the
# same default _ready applies to the local hub.
func _commander_sector(co: Object) -> int:
	var s: int = int(co.current_sector_idx)
	if s < 0 and not WarStateManager.sectors.is_empty():
		s = WarStateManager.hq_index()
	return s


# The WingData backing a player wing craft, resolved against its OWNER's roster
# (not the flat GameManager one, which only mirrors the local player).
func _wing_data_for(u: TUnit) -> WingData:
	if u == null or not u.is_wing or u.roster_idx < 0:
		return null
	var roster: Array = GameManager.wings
	if (_mp_active() or _battle_roster != null) \
			and u.owner_peer_id != GameManager.local_peer_id:
		roster = GameManager.player(u.owner_peer_id).wings
	if u.roster_idx >= roster.size():
		return null
	return roster[u.roster_idx] as WingData


# wing_idx offset for a peer, so two players' roster indices never collide in
# _wing_index. Slot order comes from the (identical-on-every-client) roster.
func _peer_wing_offset(peer_id: int) -> int:
	if _battle_roster != null and not _mp_skirmish():
		return maxi(0, _spawner._battle_owner_ids().find(peer_id)) * PEER_WING_STRIDE
	if not _mp_skirmish():
		return 0
	var slot: int = NetManager.peer_ids().find(peer_id)
	return maxi(0, slot) * PEER_WING_STRIDE


# Multiplayer fleets

func _mp_active() -> bool:
	return _spawner._mp_active()


func _mp_skirmish() -> bool:
	return _spawner._mp_skirmish()


func begin_battle(spec) -> void:
	_spawner.begin_battle(spec)


func _sync_co_located_battle() -> void:
	_spawner._sync_co_located_battle()


func _launch_wing(wing: TUnit) -> void:
	_spawner._launch_wing(wing)


func _new_enemy(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TUnit:
	return _spawner._new_enemy(type, pos, rng)


# Combat

func _variant_fx(variant_id: String) -> Dictionary:
	return Style._variant_fx(variant_id)


func _variant_tint(base: Color, fx: Dictionary) -> Color:
	return Style._variant_tint(base, fx)


func _in_arc(facing: float, from_pos: Vector2, target_pos: Vector2,
		arc_center: float, arc_half: float) -> bool:
	return _targeting._in_arc(facing, from_pos, target_pos, arc_center, arc_half)


func _weapon_can_fire(unit: TUnit, w: Dictionary) -> bool:
	return _weapons._weapon_can_fire(unit, w)


func _find_target_for_weapon(attacker: TUnit, w: Dictionary) -> TUnit:
	return _targeting._find_target_for_weapon(attacker, w)


func _fire_weapon(attacker: TUnit, w: Dictionary, target: TUnit) -> void:
	_weapons._fire_weapon(attacker, w, target)


func _is_capital_target(target: TUnit) -> bool:
	return _targeting._is_capital_target(target)


func _spawn_projectile(attacker: TUnit, w: Dictionary, target: TUnit,
		kind: String, speed: float, ttl: float) -> Dictionary:
	return _ordnance._spawn_projectile(attacker, w, target, kind, speed, ttl)


func _spawn_bolt(attacker: TUnit, w: Dictionary, target: TUnit, speed: float) -> Dictionary:
	return _ordnance._spawn_bolt(attacker, w, target, speed)


func _advance_projectiles(delta: float) -> void:
	_ordnance._advance_projectiles(delta)


func _hardpoint_world(unit: TUnit, w: Dictionary) -> Vector2:
	return _weapons._hardpoint_world(unit, w)


# Factions (specs/factions.md §4 "As built")

func _dock_time(u: TUnit, damage: float) -> float:
	return _factions._dock_time(u, damage)


func _hull_label(u: TUnit) -> String:
	return _factions._hull_label(u)


func _wing_is_dry(wing: TUnit) -> bool:
	# A wing is dry when no weapon can fire — every ordnance counter the
	# wing's hardpoints depend on is at 0. Shuttles / capital wings have
	# only "none"-ordnance weapons (or no weapons), and are never dry.
	if wing.weapons.is_empty():
		return false
	for w: Dictionary in wing.weapons:
		if _weapon_can_fire(wing, w):
			return false
	return true


# Team elimination
# A side is eliminated when every carrier it owns is dead. The surviving side
# wins; if both sides die on the same tick (mutual kill) the match is a draw and
# _match_winner_team is set to DRAW_TEAM. Evaluated from sim state only, so every
# client reaches the same verdict on the same tick with nothing on the wire.
const DRAW_TEAM: int = 99


# ── Bot commanders (M4) ───────────────────────────────────────────────────
# Bot owners come from the active battle roster — synchronized, identical on
# every client, and empty outside a campaign battle (so a networked skirmish or
# plain single-player never runs the pass).
func _bot_owner_ids() -> Array:
	var out: Array = []
	if _battle_roster == null:
		return out
	for cs in _battle_roster.commanders:
		if bool(cs.is_bot):
			out.append(int(cs.owner_id))
	return out


# Fog-FREE nearest-enemy lookup — sim-canonical, identical on every client.
# The bot uses it only to ask "is any enemy alive at all"; where to go comes
# from _bot_known_enemies (fog-respecting).
func _bot_nearest_enemy(from: Vector2, target_team: int, max_dist: float) -> TUnit:
	return _sensors.nearest_in_range(from, target_team, max_dist)


# The opposing units side `team` can see — the side's sim visibility
# (_vis_units_for), identical on every client, never the local render fog.
func _bot_visible_enemies(team: int) -> Array:
	return _vis_units_for(team)


# Per-airframe target score for a bot wing — the enemy AI's own picker
# (_target_score), so bot and AI wings share one notion of role preference.
func _bot_target_score(wing: TUnit, candidate: TUnit, d2: float) -> float:
	return _targeting._target_score(wing, candidate, d2)


# What side `team` KNOWS of its opponents, for bot movement (front, rally,
# retreat, jump): every unit it sees now at its true position, plus its
# last-known memory (_last_known_for) for the live ones in fog, at the point
# they were last seen. Both tables are sim state, identical on every client —
# never _local_team or the render fog. Contact shape:
#   {id, pos, type, is_carrier, is_wing, visible: bool, age: sim seconds since seen}
# is_carrier / is_wing / type are the unit's fixed identity (what the side saw);
# its position is never read for a unit the side can't see. Dead units are
# left out (their ghosts linger only for the render).
func _bot_known_enemies(team: int) -> Array:
	var out: Array = []
	var vis: Dictionary = _vis_set_for(team)
	for u: TUnit in _vis_units_for(team):
		out.append({"id": u.id, "pos": u.position, "type": u.unit_type,
			"is_carrier": u.is_carrier, "is_wing": u.is_wing,
			"visible": true, "age": 0.0})
	var mem: Dictionary = _last_known_for(team)
	for id: int in mem:
		if vis.has(id):
			continue
		var u: TUnit = _units.get(id) as TUnit
		if u == null or u.hull <= 0.0:
			continue
		var lk: Dictionary = mem[id]
		out.append({"id": id, "pos": lk["pos"] as Vector2, "type": u.unit_type,
			"is_carrier": u.is_carrier, "is_wing": u.is_wing, "visible": false,
			"age": _mission_time - float(lk.get("last_seen", _mission_time))})
	return out


# Drives every bot-owned carrier + wings by emitting the SAME CommandData a human
# issues, applied directly via _apply_command (see the pass in _sim_step).
func _run_bot_controllers() -> void:
	var owners: Array = _bot_owner_ids()
	if owners.is_empty():
		return
	var cmds: Array = TacticalBotControllerScript.decide(
		_units, owners, _sim_tick, NetManager.match_seed, Callable(self, "_bot_nearest_enemy"),
		Callable(self, "_bot_visible_enemies"), Callable(self, "_bot_target_score"),
		Callable(self, "_bot_known_enemies"))
	for cmd in cmds:
		_apply_command(cmd)


func _end_mission(label: String, success: bool, local_won: bool = success) -> void:
	_missions._end_mission(label, success, local_won)


func _check_mission() -> void:
	_missions._check_mission()


# Drawing — world helpers


# The procedural Federation blip for a hull — the last step of
# ShipVisuals.draw_ship (scripts/render/ShipVisuals.gd), which is the one entry
# point every ship is drawn through. Never call a _blip_* ship function from a
# draw site; add or swap a look in ShipVisuals instead.
func _draw_federation_ship(unit_type: String, carrier_class: int, pos: Vector2,
		facing: float, col: Color, hull: float, variant: String) -> void:
	_renderer._draw_federation_ship(unit_type, carrier_class, pos, facing, col, hull, variant)


# Wing blip shapes
#
# All silhouettes mirror the SVG sprite sheet (Frontier Carrier Command
# Sprites.html). SVG convention: nose points up (-y), +x is right of nose.
# SVG units are 2× the in-game pixel size, so we render at scale 0.5.

const _SVG_S := 0.5


# Map an SVG point into world space at center sp, given facing and forward/perp
# basis vectors. SVG -y → +fwd; SVG +x → +perp.
func _svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2,
		sx: float, sy: float) -> Vector2:
	return sp + perp * (sx * _SVG_S) - fwd * (sy * _SVG_S)


# Command layer
#
# Every state-MUTATING player action is expressed as a CommandData and routed
# through submit_command() → _apply_command(). Local-only actions (selection,
# camera, zoom, inspect, rosette, hover) stay direct in _input. See
# scripts/net/CommandData.gd and specs/multiplayer-plan.md §2.

# Single entry point for all state-mutating player actions. In single-player
# (no net session) it applies immediately. Under a live lockstep match the engine
# stamps peer+exec_tick, broadcasts the command, and applies it on the scheduled
# tick on every client (via apply_command_external) — never inline here.
func submit_command(cmd) -> void:
	# Route by the issuing view's sector (§11.3): the driver hands the command
	# to the instance for cmd.sector_idx, or drops it if that sector is gone.
	if int(cmd.sector_idx) < 0:
		cmd.sector_idx = _current_sector_idx
	if _lockstep != null and _lockstep.active:
		_lockstep.submit(cmd)
	else:
		_apply_command(cmd)


# LockstepEngine apply entry — runs a remote/scheduled command's mutation on the
# tick the engine has confirmed for it. Routes through the single _apply_command
# mutation path so all clients reach identical state.
func apply_command_external(cmd) -> void:
	_apply_command(cmd)


# Advance exactly ONE GLOBAL tick: every live sector instance (this one
# included) in sector order, then the strategic round when due. Delegates to the
# sector driver, so calling it on any instance steps them all — the entry point
# tests and tools use to drive a mounted view by hand. (The lockstep engine is
# handed the driver itself; see _process.)
func sim_step_once() -> void:
	_get_driver().sim_step_once()


# The sector driver this instance is stepped by. The first instance to need one
# creates it and becomes its host (see SectorSimDriver).
func _get_driver():
	if _driver == null:
		_driver = SectorSimDriverScript.new(self)
	return _driver


# Mark this instance as a hidden live sector (or the visible one). Feedback-only:
# hides the canvas and silences notifs / overlays / war-tick chips; sound is
# muted by the driver while it steps. Input and process are the driver's call.
func set_hidden_instance(hidden: bool) -> void:
	_hidden = hidden
	visible = not hidden


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _driver != null:
		_driver.on_instance_deleted(self)


func compute_state_hash() -> int:
	return StateHash.compute(_sim_tick, _units, _proj_next_id, _projectiles)


func _apply_command(cmd) -> void:
	_commands._apply_command(cmd)


func _clamp_insys_jump_dest(src: Vector2, dest: Vector2) -> Vector2:
	return _commands._clamp_insys_jump_dest(src, dest)


func _tick_insys_jumps(delta: float) -> void:
	_commands._tick_insys_jumps(delta)


# Utilities

func w2s(world_pos: Vector2) -> Vector2:
	return (world_pos - cam_pos) * cam_zoom + Vector2(Style.HALF_W, Style.HALF_H)


func s2w(screen_pos: Vector2) -> Vector2:
	return (screen_pos - Vector2(Style.HALF_W, Style.HALF_H)) / cam_zoom + cam_pos


func _on_screen(sp: Vector2, margin: float) -> bool:
	return sp.x > -margin and sp.x < 1280.0 + margin \
		and sp.y > -margin and sp.y < 720.0 + margin


# Mission spawn helpers

# Deterministic RandomNumberGenerator for anything built per sector-load
# (mission layouts, hazards, garrisons, jump points). Seeded from the sector
# index + the match seed + a per-purpose salt, so every lockstep peer builds the
# identical battlefield and a replay of the same sector is stable. Replaces the
# rng.randomize() calls these builders used to make — see
# specs/multiplayer-plan.md §3.
func _sector_rng(salt: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = SimRand.mix([_sector_seed(), salt])
	return rng


# The per-sector seed every builder derives from: the sector being loaded, mixed
# with the match seed so two matches on the same map still differ.
func _sector_seed() -> int:
	var tgt: int = _mission.target_sector_idx if _mission != null else _current_sector_idx
	# WarStateManager.campaign_seed is what gives single-player its per-campaign
	# variety: without it every campaign would lay the identical hazard field,
	# SWEEP pack and DEFEND wave pattern in sector N, because match_seed is 0
	# outside a networked match. Both seeds are already shared by every peer
	# (NetManager.start_match seeds the campaign from match_seed), so folding
	# both in costs no determinism.
	return SimRand.mix([_SALT_MISSION_BUILD, NetManager.match_seed,
		WarStateManager.campaign_seed, tgt, _current_sector_idx])


# Starfield background


# Painted backdrop hook (scripts/render/SpaceBackdrop.gd). Render only: the
# region is cosmetic and the sim never reads it. Returns true when the
# backdrop covers the screen this frame.
func _backdrop_view() -> bool:
	if _backdrop == null:
		_backdrop = SpaceBackdrop.new()
		add_child(_backdrop)
	return _backdrop.update_view(cam_pos, cam_zoom, _current_sector_idx)


# Hazards (nebulas + asteroid fields)

func _in_nebula(pos: Vector2) -> bool:
	return _tc_haz._in_nebula(pos)


# Single-pass decay+prune for ttl-keyed dicts (tracers/flashes/explosions/jumps).
# Walks the list backwards so remove_at doesn't disturb the surviving indices.
func _decay_ttl_list(list: Array, delta: float) -> void:
	for i in range(list.size() - 1, -1, -1):
		var item: Dictionary = list[i]
		var t := float(item["ttl"]) - delta
		if t <= 0.0:
			list.remove_at(i)
		else:
			item["ttl"] = t


func spawn_jump_fx(world_pos: Vector2, kind: String) -> void:
	_effects.spawn_jump_fx(world_pos, kind)


func _notif(msg: String, ttl: float) -> void:
	_feedback._notif(msg, ttl)


# Overlay entry points for the scene, mission resolver and input handler.
func _overlay_active() -> bool:
	return _overlays._overlay_active()


func open_overlay(kind: int, scene_or_node) -> void:
	_overlays.open_overlay(kind, scene_or_node)


func close_overlay() -> void:
	_overlays.close_overlay()


func open_loadout_overlay() -> void:
	_overlays.open_loadout_overlay()


# Wing-as-flight helpers — small-craft wings spawn as N craft per WingData
# _formation_offset, _wing_craft, _wing_leader, _resolve_to_leader,
# _is_capital and _compute_is_capital stay here: combat and movement call them
# per craft per tick, and a forwarder would double the call cost.

func _formation_offset(craft_idx: int) -> Vector2:
	if craft_idx < 0 or craft_idx >= Balance._FORMATION_V.size():
		return Vector2.ZERO
	return Balance._FORMATION_V[craft_idx]


# Live craft of a wing on the given team. For player wings pass team=0 +
# wing_idx; for enemy carrier-launched wings the (parent_id, wing_idx) pair
# is unique per spawn — wing_idx is set to the parent_id so this lookup
# stays a single key. Returns leader-then-followers in unspecified order;
# callers should pull the leader explicitly via _wing_leader().
func _wing_craft(wing_idx: int, team: int) -> Array:
	var out: Array = []
	# Enemy wings use wing_idx < 0 (unique per spawn); player wings use >= 0.
	# Both register into _wing_index — no longer reject negative idx here.
	var arr: Array = _wing_index.get(Vector2i(team, wing_idx), [])
	for u: TUnit in arr:
		if u.hull > 0.0:
			out.append(u)
	return out


# The wing's leader — craft_idx == 0 is canonical, but if it died we promote
# the lowest-craft_idx survivor in-place (so subsequent calls return the same
# unit). Returns null if every craft is dead.
func _wing_leader(wing_idx: int, team: int) -> TUnit:
	var craft: Array = _wing_craft(wing_idx, team)
	if craft.is_empty():
		return null
	var leader: TUnit = null
	for c: TUnit in craft:
		var cu: TUnit = c
		if cu.craft_idx == 0:
			return cu
		if leader == null or cu.craft_idx < leader.craft_idx:
			leader = cu
	# No craft_idx == 0 alive — promote the lowest survivor.
	if leader != null:
		leader.craft_idx = 0
	return leader


# If `u` is a follower in a multi-craft wing, return the wing's leader. Else
# return `u` itself. Used to normalise selection / order routing so the wing
# state machine always runs on the leader.
func _resolve_to_leader(u: TUnit) -> TUnit:
	if u == null or not u.is_wing or u.craft_idx == 0:
		return u
	var lead: TUnit = _wing_leader(u.wing_idx, u.team)
	return lead if lead != null else u


func _wing_max_dock_timer(wing_idx: int, team: int) -> float:
	return _wing_flights._wing_max_dock_timer(wing_idx, team)


func _wing_all_ready_to_launch(wing_idx: int, team: int) -> bool:
	return _wing_flights._wing_all_ready_to_launch(wing_idx, team)


func _wing_all_dry(wing_idx: int, team: int) -> bool:
	return _wing_flights._wing_all_dry(wing_idx, team)


func _is_capital(u: TUnit) -> bool:
	if u.capital_cached >= 0:
		return u.capital_cached == 1
	u.capital_cached = 1 if _compute_is_capital(u) else 0
	return u.capital_cached == 1


func _compute_is_capital(u: TUnit) -> bool:
	if u.is_carrier:
		return true
	if u.team == 1 and (u.unit_type == "carrier" or u.unit_type == "support_carrier"
			or u.unit_type == "cruiser" or u.unit_type == "destroyer"
			or u.unit_type == "frigate"):
		return true
	if u.is_npc_capital:
		return true
	if u.is_wing and (u.unit_type == "FRIGATE" or u.unit_type == "DESTROYER"
			or u.unit_type == "CRUISER"):
		return true
	return false


# Sector navigation and logistics

func _clamp_world(p: Vector2) -> Vector2:
	return p.clamp(Vector2(285, 285), Vector2(WORLD_W - 285, WORLD_H - 285))


# Base services and supply runs

func _can_call_resupply(pid: int = GameManager.local_peer_id) -> bool:
	return _logistics._can_call_resupply(pid)


func _commander_at_friendly_base(pid: int) -> bool:
	return _logistics._commander_at_friendly_base(pid)


# Travel/navigation gate (Part 8). Jumping between sectors is allowed while a
# mission is live ("active") OR after it has resolved ("resolved", post-debrief —
# pure navigation, no failure, no debrief). The brief success/failure banner
# window ("success" / "failure", before the debrief overlay opens) blocks travel.
func _can_navigate() -> bool:
	# Inter-sector travel is campaign-only (a TRAVEL_JUMP command, §11.4). A
	# skirmish has no strategic layer to travel on; _travel_jps is already empty
	# there (see _spawn_sector_contents) and this is the explicit second gate.
	if _mp_skirmish():
		return false
	return _mission_state == "active" or _mission_state == "resolved"


func _carrier_on_travel_jp() -> int:
	if not (_carrier_id in _units):
		return -1
	var c: TUnit = _units[_carrier_id]
	if c.hull <= 0.0:
		return -1
	for jp in _travel_jps:
		var jp_pos: Vector2 = jp["pos"]
		if c.position.distance_to(jp_pos) <= Balance.TRAVEL_JP_RADIUS:
			return int(jp["neighbor_idx"])
	return -1


# Control-state tint for a sector index — friendly green / contested amber /
# enemy red. Used to colour travel jump-point blips by destination.
func _sector_control_color(idx: int) -> Color:
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return Style.C_DIM
	match WarStateManager.sectors[idx].control:
		SectorData.SectorControl.FRIENDLY:
			return Style.C_FRIENDLY
		SectorData.SectorControl.CONTESTED:
			return Style.C_WARN
		_:
			return Style.C_ENEMY


# Display name for a sector index (fallback when out of range).
func _sector_name_for(idx: int) -> String:
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return "???"
	return WarStateManager.sectors[idx].sector_name
