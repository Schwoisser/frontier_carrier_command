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
const BlipVisuals = preload("res://scripts/render/BlipVisuals.gd")
const WorldFxVisuals = preload("res://scripts/render/WorldFxVisuals.gd")
const StarfieldVisuals = preload("res://scripts/render/StarfieldVisuals.gd")
const MinimapVisuals = preload("res://scripts/render/MinimapVisuals.gd")
const MainNav = preload("res://scripts/ui/MainNav.gd")
const SectorGraph = preload("res://scripts/data/SectorGraph.gd")
const Pal = preload("res://scripts/render/TacticalPalette.gd")
const BattleResultScript = preload("res://scripts/net/BattleResult.gd")
const TacticalBotControllerScript = preload("res://scripts/sim/TacticalBotController.gd")
const SectorSimDriverScript = preload("res://scripts/sim/SectorSimDriver.gd")
const UnitFactory = preload("res://scripts/sim/UnitFactory.gd")
const WingCombat = preload("res://scripts/sim/WingCombat.gd")
const CarrierAuto = preload("res://scripts/sim/CarrierAuto.gd")
const InsysJump = preload("res://scripts/sim/InsysJump.gd")
const TUnit = preload("res://scripts/sim/TUnit.gd")
const Projectiles = preload("res://scripts/sim/Projectiles.gd")
const CombatResolution = preload("res://scripts/sim/CombatResolution.gd")
const TacticalHud = preload("res://scripts/ui/TacticalHud.gd")
const EnemyAI = preload("res://scripts/sim/EnemyAI.gd")
const Fog = preload("res://scripts/sim/Fog.gd")
const StrategicOverlayScene = preload("res://scripts/ui/StrategicOverlay.gd")
const DrydockOverlayScene = preload("res://scripts/ui/DrydockOverlay.gd")
const LoadoutScreenScene = preload("res://scenes/LoadoutScreen.tscn")
const DebriefScreenScene = preload("res://scenes/DebriefScreen.tscn")

signal battle_result_written(result)

const _SVG_S = BlipVisuals.SVG_S
const WORLD_W := 19800.0
const WORLD_H := 14140.0
const ENEMY_STATS = UnitFactory.ENEMY_STATS
const WING_STATS = UnitFactory.WING_STATS
const SIM_DT: float = 1.0 / 30.0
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
const _SALT_AMBIENT_FLEET: int  = 0x414D_4246     # "AMBF" — ambient sector garrison
const _SALT_ENEMY_FLEET: int    = 0x454E_464C     # "ENFL" — mission enemy fleet (STRIKE &co)
const _SALT_STARFIELD: int      = 0x5354_4152     # "STAR" — backdrop starfield (render only)
const _SALT_SWEEP_AMBUSH: int   = 0x5357_5041     # "SWPA" — SWEEP nebula ambush
const _SALT_DEFEND_BUILD: int   = 0x4446_4E44     # "DFND" — DEFEND layout
const _SALT_BATTLE_BUILD: int   = 0x4254_4C45     # "BTLE" — BATTLE layout
const _SALT_RELIEVE_BUILD: int  = 0x524C_5645     # "RLVE" — RELIEVE layout
const _SALT_RELIEVE_TRIAGE: int = 0x5452_4147     # "TRAG" — RELIEVE triage roll
const _SALT_ESCORT_RESUP: int   = 0x4553_5250     # "ESRP" — ESCORT_RESUPPLY layout
const _SALT_LOGI_STRIKE: int    = 0x4C4F_4749     # "LOGI" — LOGISTIC_STRIKE layout
const _GRID_BUCKET := 1024
const PEER_WING_STRIDE: int = 64
const DRAW_TEAM: int = 99

# Constants read by simulation modules, faction hooks, and standalone harnesses.
const LOW_ZOOM_GATE = Style.LOW_ZOOM_GATE
const HALF_W = Style.HALF_W
const C_BG = Style.C_BG
const C_GRID = Style.C_GRID
const C_FRIENDLY = Style.C_FRIENDLY
const C_ENEMY = Style.C_ENEMY
const C_ALLY = Style.C_ALLY
const C_TEXT = Style.C_TEXT
const C_DIM = Style.C_DIM
const C_ACCENT = Style.C_ACCENT
const C_WARN = Style.C_WARN
const C_DANGER = Style.C_DANGER
const C_SELECT = Style.C_SELECT
const C_HUD_BG = Style.C_HUD_BG
const C_HUD_BDR = Style.C_HUD_BDR
const C_PRIMARY = Style.C_PRIMARY
const C_TRANSPORT = Style.C_TRANSPORT
const C_PANEL = Style.C_PANEL
const C_PANEL_HI = Style.C_PANEL_HI
const C_INTEL = Style.C_INTEL
const C_GALAXY_WARM = Style.C_GALAXY_WARM
const C_GALAXY_COOL = Style.C_GALAXY_COOL
const _CANNON_BASE_WIDTH = Style._CANNON_BASE_WIDTH
const ENGAGE_PROFILE = Balance.ENGAGE_PROFILE
const SCOUT_SAFE_DIST = Balance.SCOUT_SAFE_DIST
const BOMBER_COMMIT_RANGE_FRAC = Balance.BOMBER_COMMIT_RANGE_FRAC
const BOMBER_EGRESS_DURATION = Balance.BOMBER_EGRESS_DURATION
const BOMBER_EGRESS_TURN = Balance.BOMBER_EGRESS_TURN
const DAMAGE_SCALE = Balance.DAMAGE_SCALE
const EVASION_SCALE = Balance.EVASION_SCALE
const CANNON_HIT_MIN = Balance.CANNON_HIT_MIN
const CANNON_HIT_MAX = Balance.CANNON_HIT_MAX
const CANNON_HIT_BASE = Balance.CANNON_HIT_BASE
const CANNON_MISS_OVERSHOOT = Balance.CANNON_MISS_OVERSHOOT
const CANNON_MISS_LATERAL = Balance.CANNON_MISS_LATERAL
const REARM_TIME = Balance.REARM_TIME
const REPAIR_TIME_SCALE = Balance.REPAIR_TIME_SCALE
const ENEMY_HANGAR_COMPOSITION = Balance.ENEMY_HANGAR_COMPOSITION
const ENEMY_LAUNCH_INTERVAL = Balance.ENEMY_LAUNCH_INTERVAL
const ENEMY_WING_RTB_HULL = Balance.ENEMY_WING_RTB_HULL
const LOST_CONTACT_TIMEOUT = Balance.LOST_CONTACT_TIMEOUT
const FOCUS_BROKER_INTERVAL = Balance.FOCUS_BROKER_INTERVAL
const FOCUS_BROKER_LOCK = Balance.FOCUS_BROKER_LOCK
const FOCUS_BROKER_MIN_ATTACKERS = Balance.FOCUS_BROKER_MIN_ATTACKERS
const FOCUS_BROKER_HULL_MAX = Balance.FOCUS_BROKER_HULL_MAX
const FOCUS_BROKER_WEIGHT = Balance.FOCUS_BROKER_WEIGHT
const FOCUS_PULSE_DURATION = Balance.FOCUS_PULSE_DURATION
const PANIC_SCAN_RADIUS = Balance.PANIC_SCAN_RADIUS
const PANIC_DURATION = Balance.PANIC_DURATION
const CARRIER_DRIFT_TRIGGER_RANGE = Balance.CARRIER_DRIFT_TRIGGER_RANGE
const CARRIER_DRIFT_MIN_DIST = Balance.CARRIER_DRIFT_MIN_DIST
const BROADSIDE_TRIGGER_RANGE = Balance.BROADSIDE_TRIGGER_RANGE
const BROADSIDE_RANGE_MUL = Balance.BROADSIDE_RANGE_MUL
const BROADSIDE_CD_MUL = Balance.BROADSIDE_CD_MUL
const BROADSIDE_DAMAGE_MUL = Balance.BROADSIDE_DAMAGE_MUL
const BROADSIDE_RENEW_TTL = Balance.BROADSIDE_RENEW_TTL
const PD_BUBBLE_RADIUS = Balance.PD_BUBBLE_RADIUS
const PD_BUBBLE_DURATION = Balance.PD_BUBBLE_DURATION
const PD_BUBBLE_TRIGGER_RANGE = Balance.PD_BUBBLE_TRIGGER_RANGE
const PD_BUBBLE_TRIGGER_MISSILES = Balance.PD_BUBBLE_TRIGGER_MISSILES
const PD_BUBBLE_TRIGGER_TORPS = Balance.PD_BUBBLE_TRIGGER_TORPS
const PD_BUBBLE_INTERCEPT_PCT = Balance.PD_BUBBLE_INTERCEPT_PCT
const ARRIVAL_CLEARANCE = Balance.ARRIVAL_CLEARANCE
const CARRIER_INSYS_JUMP_CHANNEL = Balance.CARRIER_INSYS_JUMP_CHANNEL
const CARRIER_INSYS_JUMP_COOLDOWN = Balance.CARRIER_INSYS_JUMP_COOLDOWN
const CARRIER_INSYS_JUMP_RANGE = Balance.CARRIER_INSYS_JUMP_RANGE
const CARRIER_INSYS_JUMP_GATHER = Balance.CARRIER_INSYS_JUMP_GATHER
const GHOST_LINGER = Balance.GHOST_LINGER
const PING_RADIUS = Balance.PING_RADIUS
const PING_DURATION = Balance.PING_DURATION
const SCOUT_RECON_ARRIVE_DIST = Balance.SCOUT_RECON_ARRIVE_DIST
const DIVE_MULT = Balance.DIVE_MULT
const DIVE_DURATION = Balance.DIVE_DURATION
const HF_DIVE_TRIGGER_RANGE = Balance.HF_DIVE_TRIGGER_RANGE
const HF_EXTEND_DURATION = Balance.HF_EXTEND_DURATION
const CLOAK_DURATION = Balance.CLOAK_DURATION
const CLOAK_DECLOAK_DURATION = Balance.CLOAK_DECLOAK_DURATION
const PHANTOM_VEIL_THRESHOLD = Balance.PHANTOM_VEIL_THRESHOLD
const CARRIER_JUMP_FIRE_GRACE = Balance.CARRIER_JUMP_FIRE_GRACE
const CARRIER_STRIKE_REINFORCEMENT_TIMES = Balance.CARRIER_STRIKE_REINFORCEMENT_TIMES
const STRIKE_WITHDRAW_SPEED_MUL = Balance.STRIKE_WITHDRAW_SPEED_MUL
const STRIKE_ESCAPE_HULL = Balance.STRIKE_ESCAPE_HULL
const STRIKE_JUMP_OUT_X = Balance.STRIKE_JUMP_OUT_X
const STRIKE_CONTACT_RADIUS = Balance.STRIKE_CONTACT_RADIUS
const CAP_SURGE_DURATION = Balance.CAP_SURGE_DURATION
const CAP_SURGE_CD_MUL = Balance.CAP_SURGE_CD_MUL
const CAP_SIEGE_DURATION = Balance.CAP_SIEGE_DURATION
const CAP_SIEGE_RANGE_MUL = Balance.CAP_SIEGE_RANGE_MUL
const CAP_SIEGE_DAMAGE_MUL = Balance.CAP_SIEGE_DAMAGE_MUL
const CAP_SIEGE_CD_MUL = Balance.CAP_SIEGE_CD_MUL
const CRUISER_SIEGE_TARGET_THRESHOLD = Balance.CRUISER_SIEGE_TARGET_THRESHOLD
const FRIGATE_SURGE_MISSILE_THRESHOLD = Balance.FRIGATE_SURGE_MISSILE_THRESHOLD
const FRIGATE_SURGE_MISSILE_RADIUS = Balance.FRIGATE_SURGE_MISSILE_RADIUS
const FRIGATE_SURGE_FIGHTER_THRESHOLD = Balance.FRIGATE_SURGE_FIGHTER_THRESHOLD
const FRIGATE_SURGE_FIGHTER_RADIUS = Balance.FRIGATE_SURGE_FIGHTER_RADIUS
const FRIGATE_PICKET_DISTANCE = Balance.FRIGATE_PICKET_DISTANCE
const STEALTH_CLOAK_TRIGGER_MIN = Balance.STEALTH_CLOAK_TRIGGER_MIN
const STEALTH_CLOAK_TRIGGER_MAX = Balance.STEALTH_CLOAK_TRIGGER_MAX
const GUNSHIP_FLAK_ENEMY_THRESHOLD = Balance.GUNSHIP_FLAK_ENEMY_THRESHOLD
const GUNSHIP_FLAK_ENEMY_RADIUS = Balance.GUNSHIP_FLAK_ENEMY_RADIUS
const GUNSHIP_FLAK_MISSILE_RADIUS = Balance.GUNSHIP_FLAK_MISSILE_RADIUS
const GUNSHIP_SCREEN_RADIUS = Balance.GUNSHIP_SCREEN_RADIUS
const FIGHTER_SPLITS_DURATION = Balance.FIGHTER_SPLITS_DURATION
const FIGHTER_SPLITS_TURN_MUL = Balance.FIGHTER_SPLITS_TURN_MUL
const FIGHTER_SPLITS_SPEED_MUL = Balance.FIGHTER_SPLITS_SPEED_MUL
const FIGHTER_SPLITS_MISSILE_RADIUS = Balance.FIGHTER_SPLITS_MISSILE_RADIUS
const FIGHTER_SPLITS_TAIL_RANGE = Balance.FIGHTER_SPLITS_TAIL_RANGE
const FIGHTER_SPLITS_TAIL_S = Balance.FIGHTER_SPLITS_TAIL_S
const FIGHTER_SPLITS_COOLDOWN = Balance.FIGHTER_SPLITS_COOLDOWN
const FIGHTER_REAR_ARC_HALF = Balance.FIGHTER_REAR_ARC_HALF
const NEBULA_SENSOR_MULT = Balance.NEBULA_SENSOR_MULT
const ASTEROID_PUSH_MARGIN = Balance.ASTEROID_PUSH_MARGIN
const RELIEVE_ALLY_STANDOFF = Balance.RELIEVE_ALLY_STANDOFF
const RELIEVE_RELIEF_RANGE = Balance.RELIEVE_RELIEF_RANGE
const RELIEVE_GRACE_SECONDS = Balance.RELIEVE_GRACE_SECONDS
const RELIEVE_PRE_ARRIVAL_DR = Balance.RELIEVE_PRE_ARRIVAL_DR
const WAVE_INTERVAL = Balance.WAVE_INTERVAL
const DEFEND_BASTION_AX = Balance.DEFEND_BASTION_AX
const DEFEND_WAVE_CEILING = Balance.DEFEND_WAVE_CEILING
const DEFEND_WAVE_STANDOFF = Balance.DEFEND_WAVE_STANDOFF
const RESUPPLY_CONVOY_SIZE = Balance.RESUPPLY_CONVOY_SIZE
const RESUPPLY_LANE_END_FRAC = Balance.RESUPPLY_LANE_END_FRAC
const INTERCEPT_ESCAPE_DIST = Balance.INTERCEPT_ESCAPE_DIST
const SCAN_NODE_DURATION = Balance.SCAN_NODE_DURATION
const SCAN_NODE_RADIUS = Balance.SCAN_NODE_RADIUS
const SEARCH_REPATH_INTERVAL = Balance.SEARCH_REPATH_INTERVAL
const ENEMY_LAUNCH_TRIGGER_RANGE = Balance.ENEMY_LAUNCH_TRIGGER_RANGE
const BOLT_OVERFLY = Balance.BOLT_OVERFLY
const COOP_DIFFICULTY_TIER = Balance.COOP_DIFFICULTY_TIER
const MISSION_ENGAGE_CONTACT_R = Balance.MISSION_ENGAGE_CONTACT_R
const SCAN_REVEAL_DETECT_THRESHOLD = Balance.SCAN_REVEAL_DETECT_THRESHOLD
const SCAN_REVEAL_DETECT_RADIUS = Balance.SCAN_REVEAL_DETECT_RADIUS
const SWEEP_AMBUSH_ACQUIRE = Balance.SWEEP_AMBUSH_ACQUIRE
const BATTLE_MIXED_SCRAP = Balance.BATTLE_MIXED_SCRAP
const BATTLE_CARRIER_DUEL = Balance.BATTLE_CARRIER_DUEL
const BATTLE_CRUISER_LINE = Balance.BATTLE_CRUISER_LINE
const SECTOR_FLEET_CAP = Balance.SECTOR_FLEET_CAP

enum WingOrder { ESCORT, ATTACK, STRIKE, PATROL, RECALL, RECON, WAYPOINT }
enum {
	AMBIENT_FULL,           # both sides present (contested sector)
	AMBIENT_ENEMY_ONLY,     # enemy garrison only (enemy-held sector)
	AMBIENT_FRIENDLY_ONLY,  # allied garrison only (friendly-held sector)
	AMBIENT_NONE,           # mission owns the spawn — skip ambient
}
enum OverlayKind { NONE, STRATEGIC, SHOP, DRYDOCK, DEBRIEF }

var cam_pos  := Vector2(WORLD_W * 0.5, WORLD_H * 0.5)
var cam_zoom := 0.16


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
var _logistic_escaped: int = 0

# ESCORT_RESUPPLY — friendly convoy of 3 transports running for the destination
# jump point under hostile screen. Mission resolves into a tiered outcome based
# on how many transports survive. Each transport is tracked individually; on
# reaching the destination it counts as "delivered" (despawn + flash); when
# destroyed in flight it counts as "lost". When delivered + lost == 3 the
# mission ends and outcome_tier on MissionData is set to delivered count.
var _resupply_transport_ids: Array[int] = []
var _resupply_delivered: int = 0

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
# _jump_points (enemy-wave spawn origins).
# Each entry: {pos: Vector2, neighbor_idx: int}. Mission-only; rebuilt on every
# sector load in _spawn_sector_contents.
var _travel_jps: Array = []
var _jumping: bool = false


# Friendly bases replenish wings on docking. Hull repairs require the drydock.
var _base_pos: Vector2 = Vector2.ZERO
var _base_side: int = -1   # team with service access, or -1 for no base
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


# Per-sector CombatResolution scratch space. Only the first _wcand_n slots
# are valid for the current attacker. Never share buffers across live sectors.
var _wcand: Array[TUnit] = []
var _wcand_d2: PackedFloat32Array = PackedFloat32Array()
var _wcand_n: int = 0
var _wrng: PackedFloat64Array = PackedFloat64Array()
var _NO_UNITS: Array = []

# TacticalSensors caches one roster per side.
var _team_roster_cache: Array = [[], []]
var _team_roster_key: Array = [Vector3i(-1, -1, -1), Vector3i(-1, -1, -1)]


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
const TacticalDamageScript = preload("res://scripts/ui/tactical/TacticalDamage.gd")
const TacticalProjectilesScript = preload("res://scripts/ui/tactical/TacticalProjectiles.gd")
const TacticalCombatScript = preload("res://scripts/ui/tactical/TacticalCombat.gd")
const TacticalHazardsScript = preload("res://scripts/ui/tactical/TacticalHazards.gd")
const TacticalLogisticsScript = preload("res://scripts/ui/tactical/TacticalLogistics.gd")
const TacticalSensorsScript = preload("res://scripts/ui/tactical/TacticalSensors.gd")

var _commands: TacticalCommandsScript = TacticalCommandsScript.new(self)
var _tc_move: TacticalMovementScript = TacticalMovementScript.new(self)
var _abilities: TacticalAbilitiesScript = TacticalAbilitiesScript.new(self)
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


# The HUD tests, live faction hooks and benchmarks access these through the view.
var _drag_active: bool:
	get: return ui.drag_active
	set(value): ui.drag_active = value
var _minimap_dragging: bool:
	get: return ui.minimap_dragging
	set(value): ui.minimap_dragging = value
var _selected_id: int:
	get: return ui.selected_id
	set(value): ui.selected_id = value
var _order_btn_rects: Array:
	get: return ui.order_btn_rects
	set(value): ui.order_btn_rects = value
var _order_btn_hover: int:
	get: return ui.order_btn_hover
	set(value): ui.order_btn_hover = value
var _btn_jump: Rect2:
	get: return ui.btn_jump
	set(value): ui.btn_jump = value
var _jump_hover: bool:
	get: return ui.jump_hover
	set(value): ui.jump_hover = value
var _btn_insysjump: Rect2:
	get: return ui.btn_insysjump
	set(value): ui.btn_insysjump = value
var _insysjump_hover: bool:
	get: return ui.insysjump_hover
	set(value): ui.insysjump_hover = value
var _insysjump_armed: bool:
	get: return ui.insysjump_armed
	set(value): ui.insysjump_armed = value
var _btn_strategic: Rect2:
	get: return ui.btn_strategic
	set(value): ui.btn_strategic = value
var _strategic_hover: bool:
	get: return ui.strategic_hover
	set(value): ui.strategic_hover = value
var _btn_shop: Rect2:
	get: return ui.btn_shop
	set(value): ui.btn_shop = value
var _shop_hover: bool:
	get: return ui.shop_hover
	set(value): ui.shop_hover = value
var _btn_drydock: Rect2:
	get: return ui.btn_drydock
	set(value): ui.btn_drydock = value
var _drydock_hover: bool:
	get: return ui.drydock_hover
	set(value): ui.drydock_hover = value
var _btn_resupply: Rect2:
	get: return ui.btn_resupply
	set(value): ui.btn_resupply = value
var _resupply_hover: bool:
	get: return ui.resupply_hover
	set(value): ui.resupply_hover = value
var _inspect_id: int:
	get: return ui.inspect_id
	set(value): ui.inspect_id = value
var _rosette_open: bool:
	get: return ui.rosette_open
	set(value): ui.rosette_open = value
var _hangar_row_rects: Dictionary:
	get: return ui.hangar_row_rects
	set(value): ui.hangar_row_rects = value
var _hangar_hover_id: int:
	get: return ui.hangar_hover_id
	set(value): ui.hangar_hover_id = value
var _btn_launch_wing: Rect2:
	get: return ui.btn_launch_wing
	set(value): ui.btn_launch_wing = value
var _launch_wing_hover: bool:
	get: return ui.launch_wing_hover
	set(value): ui.launch_wing_hover = value
var _flashes: Array:
	get: return _effects.flashes
	set(value): _effects.flashes = value
var _jump_flashes: Array:
	get: return _effects.jump_flashes
	set(value): _effects.jump_flashes = value
var _tracers: Array:
	get: return _effects.tracers
	set(value): _effects.tracers = value
var _carrier_hit_flash: float:
	get: return _effects.carrier_hit_flash
	set(value): _effects.carrier_hit_flash = value
var _wartick_chips: Array:
	get: return _feedback.wartick_chips
	set(value): _feedback.wartick_chips = value
var _notif_msg: String:
	get: return _feedback.notif_msg
	set(value): _feedback.notif_msg = value
var _notif_ttl: float:
	get: return _feedback.notif_ttl
	set(value): _feedback.notif_ttl = value
var _resupply_msg_ttl: float:
	get: return _feedback.resupply_msg_ttl
	set(value): _feedback.resupply_msg_ttl = value
var _overlay_kind: int:
	get: return _overlays._overlay_kind
	set(value): _overlays._overlay_kind = value
var _perf_samples: Dictionary:
	get: return _profiler.samples
	set(value): _profiler.samples = value
var _perf_hud_visible: bool:
	get: return _profiler.hud_visible
	set(value): _profiler.hud_visible = value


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
	# Net lifecycle (Agent #8) — surface a dropped peer / lost host as a banner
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
	if not _overlays._overlay_active():
		var pd := _input_handler._pan_dir()
		if pd != Vector2.ZERO:
			cam_pos += pd * Style.PAN_SPEED * delta / cam_zoom

	# In multiplayer even paused clients must keep advancing the lockstep barrier.
	var mp_live: bool = _lockstep != null and _lockstep.active
	if not mp_live and (_paused or _overlays._overlay_active()):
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


func _sim_step() -> void:
	_sim_tick += 1
	var delta := SIM_DT

	# The sector's sim clock. It runs whatever the mission state: the sector
	# persists after its mission resolves and combat goes on, so every
	# `*_until > _mission_time` gate and timed cache must keep expiring (it used
	# to freeze outside "active"). It still restarts at 0 on sector arrival
	# (travel), which is also where a designated mission is adopted, so
	# absolute mission timers (DEFEND_WAVE_CEILING, RELIEVE_GRACE_SECONDS, the
	# T+ readout) still read time since the mission's sector was entered.
	_mission_time += delta

	# The real-time strategic clock (StrategicConductor round every
	# STRATEGIC_TICK_INTERVAL ticks + the co-location sync) runs ONCE per global
	# tick in SectorSimDriver.sim_step_once, after every live sector has stepped
	# — not here, or K live sectors would advance the war K times.

	# Bot-commander decision pass (M4). Runs BEFORE the movement loops so the
	# orders/launches a bot issues this tick take effect this tick. Commands are
	# applied DIRECTLY via _apply_command — NOT submit() — because every lockstep
	# peer runs this identically; broadcasting would double-apply. Cadence is
	# gated purely on _sim_tick (deterministic).
	if TacticalBotControllerScript.should_decide(_sim_tick):
		_run_bot_controllers()

	_abilities._tick_ability_decay()

	# HOOK on_tick — every faction with a unit in this view, ascending id.
	for f: int in _active_factions:
		FactionHulls.handler(f).on_tick(self, delta)

	# Carrier In-System Jump channel / cooldown (Agent #6). Ticked before movement
	# so a jump that completes this tick teleports BEFORE the fleet steers from
	# its old position — otherwise the arrival formation inherits a stale heading
	# correction computed against the origin.
	_tick_insys_jumps(delta)

	# Side-ordered movement (team 0 then team 1) is preserved exactly — the sim's
	# per-tick ordering is observable, so it must not drift. What changed for
	# multiplayer (Agent #5) is the team-1 branch: a HUMAN carrier can sit on
	# team 1 in PvP and must run the player order state machine, not the enemy
	# AI. Control, not side, picks the state machine. Single-player has no
	# ai_controlled == false unit on team 1, so this is a no-op there.
	_profiler.begin("ai_friendly")
	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked or unit.team != 0:
			continue
		_tc_move._move_friendly(unit, delta)
		unit.push_trail()
	_profiler.finish("ai_friendly")

	_profiler.begin("ai_enemy")
	for unit: TUnit in _units.values():
		if unit.hull <= 0.0 or unit.docked or unit.team != 1:
			continue
		if unit.ai_controlled:
			_move_enemy(unit, delta)
		else:
			_tc_move._move_friendly(unit, delta)
		unit.push_trail()
	_profiler.finish("ai_enemy")

	_profiler.begin("hazard")
	_tc_haz._apply_hazard_pushback(delta)
	_profiler.finish("hazard")

	_profiler.begin("weapons")
	_update_weapons(delta)
	_profiler.finish("weapons")
	_profiler.begin("projectiles")
	_advance_projectiles(delta)
	_profiler.finish("projectiles")

	# Streaming war feedback (Part 4): periodically settle capital deaths into the
	# current sector so it thins / flips mid-fight. Runs only while unpaused (we
	# returned early above on _paused).
	_war_flush_timer += delta
	if _war_flush_timer >= Balance.WAR_FLUSH_INTERVAL:
		_war_flush_timer = 0.0
		if not _pending_war_kills.is_empty() or not _pending_war_losses.is_empty():
			_sector_lifecycle._flush_pending_kills()

	_effects.tick(delta)
	_decay_ttl_list(_pings, delta)
	_decay_ttl_list(_feedback.wartick_chips, delta)

	_missions._tick_defend_waves(delta)

	_missions._tick_scan_nodes(delta)

	_missions._tick_stealth_encounter(delta)

	# Notification timer
	if _feedback.notif_ttl > 0.0:
		_feedback.notif_ttl -= delta

	_logistics._tick_base_dock()

	_logistics._tick_resupply_docks()

	if _feedback.resupply_msg_ttl > 0.0:
		_feedback.resupply_msg_ttl -= delta

	_profiler.begin("dock_repair")
	_logistics._tick_docked_repair(delta)
	_profiler.finish("dock_repair")

	_logistics._tick_auto_scramble(delta)

	_profiler.begin("mission")
	if _mission_state == "active":
		_missions._tick_carrier_strike_reinforcements()
		_missions._check_mission()
	elif _mission_state in ["success", "failure"]:
		_end_timer -= delta
		if _end_timer <= 0.0:
			_mission_resolver._resolve_mission()
	# "resolved": mission is over; no mission tickers, but combat keeps running
	# (the live-sector loops above already executed regardless of _mission_state).
	_profiler.finish("mission")

	_profiler.begin("fog")
	_update_visibility()
	_profiler.finish("fog")


func _tick_defend_waves(delta: float) -> void:
	_missions._tick_defend_waves(delta)


func _tick_scan_nodes(delta: float) -> void:
	_missions._tick_scan_nodes(delta)


func _tick_stealth_encounter(delta: float) -> void:
	_missions._tick_stealth_encounter(delta)


func _update_visibility() -> void:
	Fog.update_visibility(self)


func _reveal_cloaked() -> void:
	_sensors._reveal_cloaked()


func _rebuild_unit_grid() -> void:
	_sensors._rebuild_unit_grid()


func _bucket_unit_candidates(from: Vector2, team: int, max_dist: float) -> Array:
	return _sensors._bucket_unit_candidates(from, team, max_dist)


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


func _draw_hud() -> void:
	_hud._draw_hud()


func _input(event: InputEvent) -> void:
	_input_handler.handle_input(event)


func _stance_on(unit: TUnit, key: String) -> bool:
	return _abilities._stance_on(unit, key)


func _try_passive_scout_ping(scout: TUnit) -> void:
	WingCombat.try_passive_scout_ping(self, scout)


func _try_fire_dive_boost_for(u: TUnit) -> void:
	WingCombat.try_fire_dive_boost_for(self, u)


func _try_fire_torpedo_salvo_for(leader: TUnit) -> void:
	WingCombat.try_fire_torpedo_salvo_for(self, leader)


func _try_passive_siege(cruiser: TUnit) -> void:
	WingCombat.try_passive_siege(self, cruiser)


func _try_passive_long_lance(destroyer: TUnit, target: TUnit) -> void:
	WingCombat.try_passive_long_lance(self, destroyer, target)


func _try_passive_pd_surge(frigate: TUnit) -> void:
	WingCombat.try_passive_pd_surge(self, frigate)


func _frigate_picket_dest(carrier: TUnit) -> Vector2:
	return WingCombat.frigate_picket_dest(self, carrier)


func _try_stealth_dagger_cloak(wing: TUnit, target: TUnit) -> void:
	WingCombat.try_stealth_dagger_cloak(self, wing, target)


func _try_passive_flak_cloud(gunship: TUnit) -> void:
	WingCombat.try_passive_flak_cloud(self, gunship)


func _try_passive_split_s(wing: TUnit, delta: float) -> void:
	WingCombat.try_passive_split_s(self, wing, delta)


func _missile_lock_broken(u: TUnit) -> bool:
	return WingCombat.missile_lock_broken(self, u)


func _gunship_protectee(gunship: TUnit) -> TUnit:
	return WingCombat.gunship_protectee(self, gunship)


func _handle_left_click(screen_pos: Vector2) -> void:
	_input_handler._handle_left_click(screen_pos)


func _spawn_all() -> void:
	_spawner._spawn_all()


func _spawn_sector_contents() -> void:
	_spawner._spawn_sector_contents()


func _sector_spawn_policy(sector_idx: int) -> int:
	return _spawner._sector_spawn_policy(sector_idx)


func _spawn_sector_fleets(sector_idx: int, policy: int) -> void:
	_spawner._spawn_sector_fleets(sector_idx, policy)


func _load_sector(dest_idx: int, pid: int = -1) -> void:
	_sector_lifecycle._load_sector(dest_idx, pid)


func _reciprocal_arrival(origin_idx: int) -> Array:
	return _sector_lifecycle._reciprocal_arrival(origin_idx)


func _begin_jump(neighbor_idx: int) -> void:
	_sector_lifecycle._begin_jump(neighbor_idx)


func _travel_in_place(pid: int, neighbor_idx: int) -> void:
	_sector_lifecycle._travel_in_place(pid, neighbor_idx)


func _unload_sector() -> void:
	_sector_lifecycle._unload_sector()


func _flush_pending_kills() -> void:
	_sector_lifecycle._flush_pending_kills()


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


func _rebuild_wing_index() -> void:
	_sector_lifecycle._rebuild_wing_index()


func _is_local_unit(u: TUnit) -> bool:
	return u != null and not u.ai_controlled \
		and u.owner_peer_id == GameManager.local_peer_id


func _is_friendly_view(u: TUnit) -> bool:
	return u != null and u.team == _local_team


func _vis_set_for(team: int) -> Dictionary:
	return Fog.vis_set_for(self, team)


func _vis_units_for(team: int) -> Array:
	return Fog.vis_units_for(self, team)


func _last_known_for(team: int) -> Dictionary:
	return Fog.last_known_for(self, team)


func _fog_hidden(u: TUnit) -> bool:
	return Fog.fog_hidden(self, u)


# Blip colour for `u` from the local player's point of view. Three reads, not
# two (Agent #5): your own hulls stay the familiar friendly green, a TEAMMATE's
# shift to C_ALLY so you can tell at a glance which bombers you can actually
# order, and everything on the other side is C_ENEMY. Single-player only ever
# produces the first two colours, and never the ally tint (you own everything).
func _side_color(u: TUnit) -> Color:
	if u.team != _local_team:
		return Style.C_ENEMY
	if u.owner_peer_id != GameManager.local_peer_id and not u.ai_controlled:
		return Style.C_ALLY
	return Style.C_FRIENDLY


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
		# player_or_null, not player(): four _draw_* panels reach this function,
		# and the lazy mint would insert a registry entry from a draw pass — on
		# the drawing client only, since a hidden instance never draws. The
		# registry's insertion order feeds carrier spawn order and so unit ids.
		var ps: PlayerState = GameManager.player_or_null(u.owner_peer_id)
		if ps == null:
			return null
		roster = ps.wings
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


func _spawn_carrier() -> void:
	_spawner._spawn_carrier()


func _resolve_local_team() -> int:
	return _spawner._resolve_local_team()


func _mp_active() -> bool:
	return NetManager.is_active()


func _boot_campaign_instances() -> void:
	_spawner._boot_campaign_instances()


func _mp_skirmish() -> bool:
	return NetManager.is_active() and not NetManager.is_campaign()


func _carrier_spawn_anchor(team: int, peer_id: int) -> Vector2:
	return _spawner._carrier_spawn_anchor(team, peer_id)


func _spawn_match_carrier(pid: int, team: int, ps: PlayerState) -> TUnit:
	return _spawner._spawn_match_carrier(pid, team, ps)


func _spawn_match_wings(pid: int, team: int, ps: PlayerState, carrier: TUnit) -> void:
	_spawner._spawn_match_wings(pid, team, ps, carrier)


func _spawn_battle_fleets() -> void:
	_spawner._spawn_battle_fleets()


func begin_battle(spec) -> void:
	_spawner.begin_battle(spec)


func _sync_co_located_battle() -> void:
	_spawner._sync_co_located_battle()


func _spawn_wings() -> void:
	_spawner._spawn_wings()


func _launch_wing(wing: TUnit) -> void:
	_spawner._launch_wing(wing)


func _spawn_enemy_fleet(fleet: Dictionary) -> void:
	_spawner._spawn_enemy_fleet(fleet)


func _apply_strike_posture(primary: TUnit) -> void:
	_spawner._apply_strike_posture(primary)


func _make_aggressive(u: TUnit) -> void:
	_spawner._make_aggressive(u)


func _new_enemy(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TUnit:
	return _spawner._new_enemy(type, pos, rng)


func _max_weapon_range(u: TUnit) -> float:
	return UnitFactory.max_weapon_range(u)


func _new_enemy_wing(type_key: String, parent: TUnit, slot: int,
		rng: RandomNumberGenerator) -> TUnit:
	return _spawner._new_enemy_wing(type_key, parent, slot, rng)


func _capital_ai_step(unit: TUnit, delta: float, enemy_team: int) -> void:
	EnemyAI.capital_ai_step(self, unit, delta, enemy_team)


func _nearest_in_range(from: Vector2, team: int, max_dist: float) -> TUnit:
	return EnemyAI.nearest_in_range(self, from, team, max_dist)


func _move_npc_capital(unit: TUnit, delta: float) -> void:
	EnemyAI.move_npc_capital(self, unit, delta)


func _player_cluster_centroid(from: Vector2, radius: float) -> Vector2:
	return CarrierAuto.player_cluster_centroid(self, from, radius)


func _carrier_standoff_drift(unit: TUnit, delta: float) -> bool:
	return CarrierAuto.carrier_standoff_drift(self, unit, delta)


func _broadside_buff_active(attacker: TUnit, w: Dictionary) -> bool:
	return CarrierAuto.broadside_buff_active(self, attacker, w)


func _move_carrier(carrier: TUnit, delta: float) -> void:
	CarrierAuto.move_carrier(self, carrier, delta)


func _move_wing(wing: TUnit, delta: float) -> void:
	_tc_move._move_wing(wing, delta)


func _move_enemy(unit: TUnit, delta: float) -> void:
	EnemyAI.move_enemy(self, unit, delta)


func _logistic_transport_escape(transport: TUnit) -> void:
	_tc_move._logistic_transport_escape(transport)


func _resolve_logistic_strike(destroyed_real: int) -> void:
	_tc_move._resolve_logistic_strike(destroyed_real)


func _resupply_transport_delivered(transport: TUnit) -> void:
	_tc_move._resupply_transport_delivered(transport)


func _tick_enemy_hangar(parent: TUnit, delta: float) -> void:
	EnemyAI.tick_enemy_hangar(self, parent, delta)


func _tick_enemy_focus(parent: TUnit, delta: float) -> void:
	EnemyAI.tick_enemy_focus(self, parent, delta)


func _launch_enemy_wing(wing: TUnit) -> void:
	EnemyAI.launch_enemy_wing(self, wing)


func _launch_enemy_alpha_strike(parent: TUnit) -> void:
	EnemyAI.launch_enemy_alpha_strike(self, parent)


func _move_enemy_wing(wing: TUnit, delta: float) -> void:
	EnemyAI.move_enemy_wing(self, wing, delta)


func _pick_enemy_wing_target(wing: TUnit) -> TUnit:
	return EnemyAI.pick_enemy_wing_target(self, wing)


func _visible_to(wing: TUnit) -> Dictionary:
	return EnemyAI.visible_to(self, wing)


func _target_score(wing: TUnit, candidate: TUnit, base_d2: float) -> float:
	return EnemyAI.target_score(self, wing, candidate, base_d2)


func _bomber_target_weight(target: TUnit) -> float:
	return EnemyAI.bomber_target_weight(self, target)


func _bomber_pick_capital(from: Vector2, team: int = 0) -> TUnit:
	return EnemyAI.bomber_pick_capital(self, from, team)


func _enemy_wing_rtb(wing: TUnit, delta: float) -> void:
	EnemyAI.enemy_wing_rtb(self, wing, delta)


func _enemy_wing_loiter(wing: TUnit, delta: float) -> void:
	EnemyAI.enemy_wing_loiter(self, wing, delta)


func _move_follower(follower: TUnit, delta: float) -> void:
	EnemyAI.move_follower(self, follower, delta)


func _follower_pick_target(follower: TUnit, leader: TUnit) -> TUnit:
	return EnemyAI.follower_pick_target(self, follower, leader)


func _steer_toward(unit: TUnit, dest: Vector2, delta: float) -> void:
	WingCombat.steer_toward(self, unit, dest, delta)


func _rotate_toward(current: float, target: float, max_step: float) -> float:
	return WingCombat.rotate_toward(self, current, target, max_step)


func _engage_target(wing: TUnit, target: TUnit, delta: float) -> void:
	WingCombat.engage_target(self, wing, target, delta)


func _bomber_torpedo_range(wing: TUnit) -> float:
	return WingCombat.bomber_torpedo_range(self, wing)


func _pursuit_aim_point(attacker: TUnit, target: TUnit, side: float) -> Vector2:
	return WingCombat.pursuit_aim_point(self, attacker, target, side)


func _apply_hazard_pushback(delta: float) -> void:
	_tc_haz._apply_hazard_pushback(delta)


func _update_weapons(delta: float) -> void:
	CombatResolution.update_weapons(self, delta)


func _effective_weapon_range(attacker: TUnit, w: Dictionary) -> float:
	return CombatResolution.effective_weapon_range(self, attacker, w)


func _gather_weapon_candidates(attacker: TUnit, max_rng: float) -> void:
	CombatResolution.gather_weapon_candidates(self, attacker, max_rng)


func _push_weapon_candidate(cand: TUnit, d2: float) -> void:
	CombatResolution.push_weapon_candidate(self, cand, d2)


func _pick_target_from_candidates(attacker: TUnit, w: Dictionary, rng: float) -> TUnit:
	return CombatResolution.pick_target_from_candidates(self, attacker, w, rng)


func _in_arc(facing: float, from_pos: Vector2, target_pos: Vector2, arc_center: float, arc_half: float) -> bool:
	return CombatResolution.in_arc(facing, from_pos, target_pos, arc_center, arc_half)


func _weapon_can_fire(unit: TUnit, w: Dictionary) -> bool:
	return CombatResolution.weapon_can_fire(self, unit, w)


func _find_target_for_weapon(attacker: TUnit, w: Dictionary) -> TUnit:
	return CombatResolution.find_target_for_weapon(self, attacker, w)


func _fire_weapon(attacker: TUnit, w: Dictionary, target: TUnit) -> void:
	CombatResolution.fire_weapon(self, attacker, w, target)


func _is_capital_target(target: TUnit) -> bool:
	return CombatResolution.is_capital_target(target)


func _bias_for_target(w: Dictionary, target: TUnit) -> float:
	return CombatResolution.bias_for_target(w, target)


func _skill_mult(attacker: TUnit) -> float:
	return CombatResolution.skill_mult(self, attacker)


func _roll_damage(attacker: TUnit, w: Dictionary, defender: TUnit, roll_key: int) -> float:
	return CombatResolution.roll_damage(self, attacker, w, defender, roll_key)


func _apply_cannon_damage(attacker: TUnit, w: Dictionary, defender: TUnit) -> void:
	CombatResolution.apply_cannon_damage(self, attacker, w, defender)


func _apply_damage(attacker: TUnit, defender: TUnit, dmg: float, kind: String = "cannon") -> void:
	CombatResolution.apply_damage(self, attacker, defender, dmg, kind)


func _on_unit_killed(attacker: TUnit, defender: TUnit) -> void:
	_damage._on_unit_killed(attacker, defender)


func _trigger_phantom_veil(u: TUnit) -> void:
	_damage._trigger_phantom_veil(u)


func _trigger_strike_escape(u: TUnit) -> void:
	_damage._trigger_strike_escape(u)


func _spawn_projectile(attacker: TUnit, w: Dictionary, target: TUnit, kind: String, speed: float, ttl: float) -> Dictionary:
	return Projectiles.spawn_projectile(self, attacker, w, target, kind, speed, ttl)


func _hp_index(attacker: TUnit, w: Dictionary) -> int:
	return Projectiles.hp_index(attacker, w)


func _spawn_bolt(attacker: TUnit, w: Dictionary, target: TUnit, speed: float) -> Dictionary:
	return Projectiles.spawn_bolt(self, attacker, w, target, speed)


func _bolt_step(p: Dictionary, from: Vector2, to: Vector2) -> bool:
	return Projectiles.bolt_step(self, p, from, to)


func _lead_intercept(start: Vector2, proj_speed: float, t_pos: Vector2, t_vel: Vector2) -> Vector2:
	return Projectiles.lead_intercept(start, proj_speed, t_pos, t_vel)


func _advance_projectiles(delta: float) -> void:
	Projectiles.advance_projectiles(self, delta)


func _enemy_projectiles_near(from: Vector2, radius: float) -> Array:
	return Projectiles.enemy_projectiles_near(self, from, radius)


func _inbound_projectiles_near(observer_team: int, from: Vector2, radius: float) -> Array:
	return Projectiles.inbound_projectiles_near(self, observer_team, from, radius)


func _projectiles_near_bucket(bucket: Dictionary, from: Vector2, radius: float) -> Array:
	return Projectiles.projectiles_near_bucket(self, bucket, from, radius)


func _wing_is_last_survivor(wing: TUnit) -> bool:
	return _tc_combat._wing_is_last_survivor(wing)


func _count_visible_attackers(wing: TUnit) -> int:
	return _tc_combat._count_visible_attackers(wing)


func _enemy_missile_centroid(from: Vector2, radius: float) -> Vector2:
	return _ordnance._enemy_missile_centroid(from, radius)


func _torpedo_hit_radius(tgt: TUnit) -> float:
	return _ordnance._torpedo_hit_radius(tgt)


func _apply_projectile_impact(p: Dictionary, defender: TUnit) -> void:
	Projectiles.apply_projectile_impact(self, p, defender)


func _roll_damage_synthetic(p: Dictionary, defender: TUnit, roll_key: int) -> float:
	return Projectiles.roll_damage_synthetic(self, p, defender, roll_key)


func _hardpoint_world(unit: TUnit, w: Dictionary) -> Vector2:
	return Projectiles.hardpoint_world(self, unit, w)


# Returns the role overlay for a variant_id, or {} for stock / unmapped.
func _variant_fx(variant_id: String) -> Dictionary:
	if variant_id == "":
		return {}
	var role: String = String(Style._VARIANT_ROLE.get(variant_id, ""))
	match role:
		"heavy": return Style._FX_HEAVY
		"long":  return Style._FX_LONG
		"rapid": return Style._FX_RAPID
	return {}


# Apply the role tint to a base team colour. HEAVY blends toward C_FLASH, RAPID
# blends toward white, LONG lifts brightness in-hue. Returns base for stock.
func _variant_tint(base: Color, fx: Dictionary) -> Color:
	if fx.is_empty():
		return base
	var blend: float = float(fx.get("tint_blend", 0.0))
	if fx == Style._FX_HEAVY:
		var t := blend
		return Color(
			base.r + (Style.C_FLASH.r - base.r) * t,
			base.g + (Style.C_FLASH.g - base.g) * t,
			base.b + (Style.C_FLASH.b - base.b) * t,
			base.a)
	if fx == Style._FX_RAPID:
		var t := blend
		return Color(
			base.r + (1.0 - base.r) * t,
			base.g + (1.0 - base.g) * t,
			base.b + (1.0 - base.b) * t,
			base.a)
	# LONG — saturated team hue. Lift channels by +0.10, clamp.
	return Color(
		minf(base.r + 0.10, 1.0),
		minf(base.g + 0.10, 1.0),
		minf(base.b + 0.10, 1.0),
		base.a)


func _spawn_impact_explosion(pos: Vector2, kind: String) -> void:
	_effects._spawn_impact_explosion(pos, kind)


func _stamp_faction(u: TUnit, faction: int) -> void:
	UnitFactory.stamp_faction(u, faction)


func _side_faction(team: int) -> int:
	return UnitFactory.side_faction(team)


func _wing_stats(type_key: String, faction: int) -> Array:
	return UnitFactory.wing_stats(type_key, faction)


func _npc_stats(unit_type: String, faction: int, fallback: String = "frigate") -> Array:
	return UnitFactory.npc_stats(unit_type, faction, fallback)


func _apply_carrier_faction_stats(u: TUnit) -> void:
	UnitFactory.apply_carrier_faction_stats(u)


func _faction_spawned(u: TUnit) -> void:
	_factions._faction_spawned(u)


func _dock_time(u: TUnit, damage: float) -> float:
	return _factions._dock_time(u, damage)


func _hull_label(u: TUnit) -> String:
	return UnitFactory.hull_label(u)


func _make_weapons_for(table_key: String, faction: int = 0) -> Array:
	return UnitFactory.make_weapons_for(table_key, faction)


func _populate_weapons(u: TUnit) -> void:
	_factions._populate_weapons(u)


func _apply_weapon_variants(u: TUnit, wd: WingData) -> void:
	UnitFactory.apply_weapon_variants(u, wd)


func _find_variant(variants: Array, vid: String) -> Dictionary:
	return UnitFactory.find_variant(variants, vid)


# Apply frame mods (defense/speed/turn_rate/sensor/ammo/cooldowns). Called
# right after _populate_weapons in _spawn_wings so weapon cd_mul and ammo
# maxes layer cleanly on top of variant + base values.
func _apply_wing_mods(u: TUnit) -> void:
	var wd: WingData = _wing_data_for(u)
	if wd == null:
		return
	UnitFactory.apply_wing_mods(u, wd)


# Bake pilot perks onto the TUnit so combat resolves can branch without
# touching GameManager every frame. Called after _apply_wing_mods.
func _apply_wing_perks(u: TUnit) -> void:
	var wd: WingData = _wing_data_for(u)
	if wd == null:
		return
	UnitFactory.apply_wing_perks(u, wd)


func _apply_enemy_wing_perks(u: TUnit, rng: RandomNumberGenerator) -> void:
	UnitFactory.apply_enemy_wing_perks(u, rng, _ai_tuning)


func _enemy_ai_tuning(tier: int) -> Dictionary:
	return _factions._enemy_ai_tuning(tier)


func _apply_capital_perks(u: TUnit, wd: WingData) -> void:
	UnitFactory.apply_capital_perks(u, wd)


func _reset_weapon_cooldowns(u: TUnit) -> void:
	UnitFactory.reset_weapon_cooldowns(u)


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


func _end_battle(winning_team: int) -> void:
	_mission_resolver._end_battle(winning_team)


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


func _bot_nearest_enemy(from: Vector2, target_team: int, max_dist: float) -> TUnit:
	return _nearest_in_range(from, target_team, max_dist)


func _bot_visible_enemies(team: int) -> Array:
	return _vis_units_for(team)


func _bot_target_score(wing: TUnit, candidate: TUnit, d2: float) -> float:
	return _target_score(wing, candidate, d2)


# Use only the side’s visible units and remembered positions. A live unit's
# identity is stable in fog, but its actual position is private.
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
		_commands._apply_command(cmd)


func _end_mission(label: String, success: bool, local_won: bool = success) -> void:
	_missions._end_mission(label, success, local_won)


func _tick_carrier_strike_reinforcements() -> void:
	_missions._tick_carrier_strike_reinforcements()


func _any_player_near_enemy(radius: float) -> bool:
	return _missions._any_player_near_enemy(radius)


func _carrier_near_npc_ally(radius: float) -> bool:
	return _missions._carrier_near_npc_ally(radius)


func _mission_contact(radius: float) -> bool:
	return _missions._mission_contact(radius)


func _check_mission() -> void:
	_missions._check_mission()


func _evaluate_wing_reports() -> Dictionary:
	return _mission_resolver._evaluate_wing_reports()


func _resolve_mission_consequences() -> int:
	return _mission_resolver._resolve_mission_consequences()


func _clear_designated_mission() -> void:
	_mission_resolver._clear_designated_mission()


func _draw_dashed_line(a: Vector2, b: Vector2, col: Color, width: float,
		dash_on: float, dash_off: float) -> void:
	_renderer._draw_dashed_line(a, b, col, width, dash_on, dash_off)


func _hp_local(unit: TUnit, muzzle: Vector2) -> Vector2:
	return _effects._hp_local(unit, muzzle)


func _svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2,
		sx: float, sy: float) -> Vector2:
	return BlipVisuals.svg_pt(sp, fwd, perp, sx, sy)


func _draw_federation_ship(unit_type: String, carrier_class: int, pos: Vector2,
		facing: float, col: Color, hull: float, variant: String) -> void:
	BlipVisuals.draw_federation_ship(self, unit_type, carrier_class, pos,
		facing, col, hull, variant, _pulse)


func _draw_button_state(font: Font, rect: Rect2, label: String,
		hover: bool, active: bool, size: int = 9,
		tint: Color = C_ACCENT) -> void:
	_hud._draw_button_state(font, rect, label, hover, active, size, tint)


func _can_call_resupply(pid: int = GameManager.local_peer_id) -> bool:
	return _logistics._can_call_resupply(pid)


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
		_commands._apply_command(cmd)


func apply_command_external(cmd) -> void:
	_commands._apply_command(cmd)


func sim_step_once() -> void:
	_get_driver().sim_step_once()


func _get_driver():
	if _driver == null:
		_driver = SectorSimDriverScript.new(self)
	return _driver


func set_hidden_instance(hidden: bool) -> void:
	_hidden = hidden
	visible = not hidden


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _driver != null:
		_driver.on_instance_deleted(self)


func compute_state_hash() -> int:
	return StateHash.compute(_sim_tick, _mission_time, _next_id, _units, _proj_next_id, _projectiles)


func _apply_command(cmd) -> void:
	_commands._apply_command(cmd)


func _clamp_insys_jump_dest(src: Vector2, dest: Vector2) -> Vector2:
	return InsysJump.clamp_insys_jump_dest(self, src, dest)


func _begin_insys_jump(unit, dest: Vector2) -> void:
	InsysJump.begin_insys_jump(self, unit, dest)


func _tick_insys_jumps(delta: float) -> void:
	InsysJump.tick_insys_jumps(self, delta)


func _resolve_insys_jump(carrier: TUnit) -> void:
	_commands._resolve_insys_jump(carrier)


func _assign_order(unit: TUnit, order: int) -> void:
	_commands._assign_order(unit, order)


func _consume_carrier_ammo_on_dock(wing: TUnit) -> void:
	_logistics._consume_carrier_ammo_on_dock(wing)


func _nearest_visible_enemy(from: Vector2, prefer_types: Array,
		team: int = 0) -> TUnit:
	return _sensors._nearest_visible_enemy(from, prefer_types, team)


func _nearest_enemy_to_pos(from: Vector2, max_dist: float) -> TUnit:
	return _sensors._nearest_enemy_to_pos(from, max_dist)


func _nearest_team_unit(from: Vector2, team: int) -> TUnit:
	return _sensors._nearest_team_unit(from, team)


func _scan_nodes_centroid() -> Vector2:
	return _missions._scan_nodes_centroid()


func _nodes_done() -> int:
	return _missions._nodes_done()


func _update_scan_node_reveals() -> void:
	_missions._update_scan_node_reveals()


func _nearest_friendly_in_range(from: Vector2, max_dist: float) -> TUnit:
	return _sensors._nearest_friendly_in_range(from, max_dist)


func w2s(world_pos: Vector2) -> Vector2:
	return (world_pos - cam_pos) * cam_zoom + Vector2(Style.HALF_W, Style.HALF_H)


func s2w(screen_pos: Vector2) -> Vector2:
	return (screen_pos - Vector2(Style.HALF_W, Style.HALF_H)) / cam_zoom + cam_pos


func _on_screen(sp: Vector2, margin: float) -> bool:
	return sp.x > -margin and sp.x < 1280.0 + margin \
		and sp.y > -margin and sp.y < 720.0 + margin


func _pct_col(pct: float) -> Color:
	return _hud._pct_col(pct)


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


# Painted backdrop hook (scripts/render/SpaceBackdrop.gd). Render only: the
# region is cosmetic and the sim never reads it. Returns true when the
# backdrop covers the screen this frame.
func _backdrop_view() -> bool:
	if _backdrop == null:
		_backdrop = SpaceBackdrop.new()
		add_child(_backdrop)
	return _backdrop.update_view(cam_pos, cam_zoom, _current_sector_idx)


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


func _overlay_active() -> bool:
	return _overlays._overlay_active()


func open_overlay(kind: int, scene_or_node) -> void:
	_overlays.open_overlay(kind, scene_or_node)


func close_overlay() -> void:
	_overlays.close_overlay()


func open_loadout_overlay() -> void:
	_overlays.open_loadout_overlay()


func spawn_jump_fx(world_pos: Vector2, kind: String) -> void:
	_effects.spawn_jump_fx(world_pos, kind)


func _control_color(control: int) -> Color:
	return _feedback._control_color(control)


func _formation_offset(craft_idx: int) -> Vector2:
	if craft_idx < 0 or craft_idx >= Balance._FORMATION_V.size():
		return Vector2.ZERO
	return Balance._FORMATION_V[craft_idx]


func _register_wing_craft(u: TUnit) -> void:
	_wing_flights._register_wing_craft(u)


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


# Same lookup WITHOUT the promotion write. For render / HUD callers only.
#
# `craft_idx` selects which branch of the wing state machine a craft runs, so
# promoting from a draw pass puts sim state on a per-client schedule: a hidden
# instance has `visible = false` and never draws, so it would promote on a
# different tick than the instance that does — or never. The sim promotes via
# `_wing_leader` on its own cadence; drawing must only observe.
func _wing_leader_peek(wing_idx: int, team: int) -> TUnit:
	var craft: Array = _wing_craft(wing_idx, team)
	var leader: TUnit = null
	for c: TUnit in craft:
		var cu: TUnit = c
		if cu.craft_idx == 0:
			return cu
		if leader == null or cu.craft_idx < leader.craft_idx:
			leader = cu
	return leader


# If `u` is a follower in a multi-craft wing, return the wing's leader. Else
# return `u` itself. Used to normalise selection / order routing so the wing
# state machine always runs on the leader.
func _resolve_to_leader(u: TUnit) -> TUnit:
	if u == null or not u.is_wing or u.craft_idx == 0:
		return u
	var lead: TUnit = _wing_leader(u.wing_idx, u.team)
	return lead if lead != null else u


# Same resolution WITHOUT promoting. For local-only callers — selection,
# right-click, hotkeys — which run in _input off `_selected_id` and the mouse.
#
# `_resolve_to_leader` writes `craft_idx = 0`, and `craft_idx` is sim state:
# `_move_friendly` / `_move_enemy` branch leader-vs-follower on it, and the
# passive abilities gate on it. Promoting from an input handler therefore
# advances the sim on whichever client happened to click, one tick before the
# others — the same bug class as the draw-pass promotion, on the other
# per-client path. The sim still promotes, via `_assign_order`.
func _resolve_to_leader_peek(u: TUnit) -> TUnit:
	if u == null or not u.is_wing or u.craft_idx == 0:
		return u
	var lead: TUnit = _wing_leader_peek(u.wing_idx, u.team)
	return lead if lead != null else u


func _init_ability_charges(u: TUnit, type_key: String) -> void:
	UnitFactory.init_ability_charges(u, type_key)


func _wing_max_dock_timer(wing_idx: int, team: int) -> float:
	return _wing_flights._wing_max_dock_timer(wing_idx, team)


func _wing_max_dock_total(wing_idx: int, team: int) -> float:
	return _wing_flights._wing_max_dock_total(wing_idx, team)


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


func _spawn_intercept(fleet: Dictionary) -> void:
	_mission_spawns._spawn_intercept(fleet)


func _resolve_intercept_border_sector() -> int:
	return _mission_spawns._resolve_intercept_border_sector()


func _intercept_frigate_escape(unit: TUnit) -> void:
	_mission_spawns._intercept_frigate_escape(unit)


func _wake_co_nebula_ambushers(trigger: TUnit, target_id: int) -> void:
	_mission_spawns._wake_co_nebula_ambushers(trigger, target_id)


func _spawn_sweep(fleet: Dictionary) -> void:
	_mission_spawns._spawn_sweep(fleet)


func _pick_approach_nebula() -> Dictionary:
	return _mission_spawns._pick_approach_nebula()


func _sample_inside_nebula(neb: Dictionary, rng: RandomNumberGenerator) -> Vector2:
	return _mission_spawns._sample_inside_nebula(neb, rng)


func _spawn_defend() -> void:
	_mission_spawns._spawn_defend()


func _build_defend_waves(_rng: RandomNumberGenerator, is_critical: bool = false) -> Array:
	return _mission_spawns._build_defend_waves(_rng, is_critical)


func _spawn_recon(fleet: Dictionary) -> void:
	_mission_spawns._spawn_recon(fleet)


func _spawn_battle() -> void:
	_mission_spawns._spawn_battle()


func _force_launch_enemy_hangar(parent: TUnit) -> void:
	_mission_spawns._force_launch_enemy_hangar(parent)


func _cap_sector_fleet(fleet: Dictionary) -> Dictionary:
	return _mission_spawns._cap_sector_fleet(fleet)


func _lay_fleet_line(fleet: Dictionary, side: String, layout: Array,
		rng: RandomNumberGenerator) -> Array:
	return _mission_spawns._lay_fleet_line(fleet, side, layout, rng)


func _spawn_relieve() -> void:
	_mission_spawns._spawn_relieve()


func _new_npc_friendly(type: String, pos: Vector2, rng: RandomNumberGenerator) -> TUnit:
	return _mission_spawns._new_npc_friendly(type, pos, rng)


func _spawn_escort(is_resupply: bool) -> void:
	_mission_spawns._spawn_escort(is_resupply)


func _spawn_escort_resupply() -> void:
	_mission_spawns._spawn_escort_resupply()


func _closest_point_on_segment(a: Vector2, b: Vector2, p: Vector2) -> Vector2:
	return _mission_spawns._closest_point_on_segment(a, b, p)


func _spawn_logistic_strike(_fleet: Dictionary) -> void:
	_mission_spawns._spawn_logistic_strike(_fleet)


func _defend_bastion_pos() -> Vector2:
	return _missions._defend_bastion_pos()


func _clamp_world(p: Vector2) -> Vector2:
	return p.clamp(Vector2(285, 285), Vector2(WORLD_W - 285, WORLD_H - 285))


func _spawn_next_wave() -> void:
	_missions._spawn_next_wave()


func _spawn_defend_wave_at(wave: Dictionary, origin: Vector2,
		rng: RandomNumberGenerator, is_boss_wave: bool) -> void:
	_missions._spawn_defend_wave_at(wave, origin, rng, is_boss_wave)


func _split_wave(wave: Dictionary, half_idx: int) -> Dictionary:
	return _missions._split_wave(wave, half_idx)


func _all_enemies_dead() -> bool:
	return _missions._all_enemies_dead()


func _all_type_dead(type: String) -> bool:
	return _missions._all_type_dead(type)


func _spawn_sector_base() -> void:
	_logistics._spawn_sector_base()


func _carrier_at_friendly_base() -> bool:
	return _logistics._carrier_at_friendly_base()


func _commander_at_friendly_base(pid: int) -> bool:
	return _logistics._commander_at_friendly_base(pid)


func _base_service_allowed(pid: int) -> bool:
	return _logistics._base_service_allowed(pid)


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


func _sector_name_for(idx: int) -> String:
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return "???"
	return WarStateManager.sectors[idx].sector_name


func _depots_lost() -> int:
	return _missions._depots_lost()


func _all_npc_friendlies_dead() -> bool:
	return _missions._all_npc_friendlies_dead()


func _notif(msg: String, ttl: float) -> void:
	_feedback._notif(msg, ttl)
