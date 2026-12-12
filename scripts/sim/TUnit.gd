class_name TUnit
extends RefCounted

# =============================================================================
#  TUnit — one unit record in the tactical sim.
#
#  Extracted verbatim from TacticalView.gd's inner `class TUnit` (refactor
#  Phase 4, step 1). It is plain data plus the two trail helpers and references
#  no TacticalView member. TacticalView reaches it through
#  `const TUnit = preload("res://scripts/sim/TUnit.gd")`, which works as both
#  constructor (`TUnit.new()`) and type annotation (`for u: TUnit in …`), so no
#  call site changed — including external users that go through
#  `TV.TUnit.new()`.
# =============================================================================

var id: int = 0
var team: int = 0          # team slot. SP: 0 friendly / 1 enemy. MP: 0..3 player
						   # teams; AI-controlled enemy team uses the highest slot.
# Owning network peer for command authority — "may this peer order this unit?".
# 0 == local/single-player (no authority check). Set at spawn to the controlling
# player's peer_id; AI/NPC/enemy units stay 0 and are driven by deterministic AI,
# not player commands. See scripts/net/CommandData.gd.
var owner_peer_id: int = 0
# Who drives this unit's movement each tick: the player order state machine
# (_move_friendly) or the deterministic AI (_move_enemy). In single-player the
# split is exactly team 0 vs team 1; in multiplayer a HUMAN carrier can sit on
# team 1 (PvP), so the dispatch must key off control, not side. NPC allies and
# mission props are AI-controlled on either side. (Agent #5.)
var ai_controlled: bool = true
# Index into the OWNING player's wings roster. `wing_idx` is the grouping id
# and must be unique per side across players (it keys _wing_index), so in a
# multiplayer match each peer's wings are offset by PEER_WING_STRIDE —
# `roster_idx` is the un-offset index used to look the WingData back up.
# Single-player: wing_idx == roster_idx (stride 0). Enemy wings: -1.
var roster_idx: int = -1
# Carrier In-System Jump (Agent #6). SIM state — ticked in whole SIM_DT steps,
# folded into the lockstep state hash, identical on every client. Only the
# carrier TUnit uses these.
#   insys_jump_remaining > 0 → channel running (uninterruptible; only death
#   cancels it). insys_jump_cooldown > 0 → ability recharging.
var insys_jump_remaining: float = -1.0
var insys_jump_cooldown: float = 0.0
var insys_jump_dest: Vector2 = Vector2.ZERO

var unit_type: String = "" # "carrier","cruiser","destroyer","frigate" or wing key
var is_wing: bool = false
var is_carrier: bool = false
var is_primary_target: bool = false

var position: Vector2 = Vector2.ZERO
var facing: float = 0.0    # radians

# Physics
var velocity: Vector2 = Vector2.ZERO
var accel: float = 600.0   # units/s²
var turn_rate: float = 3.0 # rad/s

var hull: float = 1.0
# Per-unit incoming damage multiplier. Set <1.0 to act as effective extra
# hull (Critical-DEFEND station fortification: 1.0 / 1.3 ≈ 0.77 → +30%
# effective hull). Default 1.0 leaves existing units untouched.
var hull_damage_mul: float = 1.0
# Faction (specs/factions.md §4). `faction` is synchronized state stamped at
# spawn. `traits` is the faction's hook handler — null for the Federation, so
# a hook call site costs one null check. `fstate` is per-unit trait state
# (String key → int / float / bool) and is folded into compute_state_hash.
# `cloak_reveal_range` > 0 lets this hull see cloaked enemies inside it.
var faction: int = 0
var traits: RefCounted = null
var fstate: Dictionary = {}
var cloak_reveal_range: float = 0.0
var speed: float = 60.0
var attack_power: float = 0.5
var defense: float = 0.30
var attack_range: float = 120.0
var detect_range: float = 400.0

# Wing-specific
var wing_idx: int = -1
# Craft index within a wing formation. craft_idx == 0 → leader (runs the
# wing-order state machine); craft_idx > 0 → follower (flies formation
# around leader, engages opportunistically). Single-hull wings (capitals)
# default to 0 and behave like leaders. Set at spawn / hangar launch.
var craft_idx: int = 0
var order: int = 0         # WingOrder value
var strike_target_id: int = -1
var docked: bool = false      # RTB complete
var dock_timer: float = 0.0   # seconds remaining before relaunch allowed
# Initial value of dock_timer at the moment the craft docked. Used by the
# rearm progress bar so a damaged wing's bar fills proportionally to its
# full repair-scaled dock time, not the base REARM_TIME.
var dock_total: float = 0.0
var repair_rate: float = 0.0  # hull per second restored while docked
var kills: int = 0
var initial_hull: float = 1.0

# Enemy carrier-launched wings: id of the parent carrier unit; -1 once feral
# (parent died). For enemy carriers themselves: countdown to next launch.
var parent_id: int = -1
var launch_cooldown: float = 0.0
# Fleet Carrier alpha-strike one-shot. Latches true after the first launch
# trigger fires every ready wing simultaneously; subsequent launches fall
# back to the standard ENEMY_LAUNCH_INTERVAL trickle.
var first_wave_fired: bool = false

# Player Carrier — Auto-Broadside posture. While `broadside_until` is in
# the future, port/starboard cannons fire under buffed range/cd/damage so
# long as the threat stays in beam arc. Renewed each tick that the carrier
# is anchored (no waypoint) and a heavy enemy capital sits in the broadside
# envelope. Mission-only.
var broadside_until:     float = -1.0
var broadside_target_id: int   = -1
# Memoization for _carrier_broadside_threat / _player_cluster_centroid —
# carriers move slowly (≤14 px/s), so a 0.2 s cache drifts at most ~3 px,
# negligible vs 720/1900 px trigger envelopes. Mission-only.
var bs_threat_cache_until: float = -1.0
var bs_threat_cache_id:    int   = -1
var pcc_cache_until:       float = -1.0
var pcc_cache_value:       Vector2 = Vector2.INF

# Player Carrier — Auto-PD-Curtain. One-shot defensive bubble that auto-
# deploys when missile/torpedo saturation crosses a threshold. While
# `pd_bubble_until` is in the future every enemy projectile inside
# PD_BUBBLE_RADIUS rolls a per-tick intercept. Mission-only.
var pd_bubble_charges: int   = 0
var pd_bubble_until:   float = -1.0

# Ordnance — depleted per attack; 0 on irrelevant types
var missiles:   int = 0   # scout, fighter, heavy_fighter
var ammo:       int = 0   # scout, fighter, heavy_fighter, gunship, bomber
var torpedoes:  int = 0   # bomber
var max_missiles:  int = 0
var max_ammo:      int = 0
var max_torpedoes: int = 0

# Carrier-specific
var waypoints: Array = []  # Array[Vector2]

# Enemy AI
var ai_state: String = "patrol"
var patrol_center: Vector2 = Vector2.ZERO
var patrol_radius: float = 100.0
var patrol_angle: float = 0.0
var target_id: int = -1
# Hunter state (RECON missions): committed waypoint plus repath countdown
var search_waypoint:    Vector2 = Vector2.ZERO
var search_repath_timer: float  = 0.0
# BATTLE missions: when true, units fall back to "advance" instead of
# "patrol" after losing a target — keeps both fleets pushing forward.
var is_aggressive: bool = false

# Special roles
var is_station:      bool    = false
var is_escort_target: bool   = false
var destination:     Vector2 = Vector2.ZERO
var is_stealth:      bool    = false
# Friendly (team 0) NPC capital ship from the sector's friendly_fleet —
# used by BATTLE missions. Patrol/pursue/attack the same way enemies do
# but seeks team-1 targets.
var is_npc_capital:  bool    = false
# LOGISTIC_STRIKE transport variant tag. "PLAIN" (archetype 0), or one of
# "HEAVY" / "FAST" / "ARMED" / "DECOY" for archetypes 1+. Decoys identical
# to PLAIN visually but worth nothing — destroying one does NOT count
# toward the convoy tally and yields no debit/score contribution.
var variant:         String  = ""
var is_decoy:        bool    = false
# RELIEVE missions designate one ally as the "critical" ship — spawns at
# 25% hull as the urgent triage focus.
var is_critical_ally: bool   = false

# Lazy-baked per-unit constants. Both depend purely on flags / unit_type
# (set at spawn, never mutated), so we compute once on first read and reuse.
# Sentinels: int < 0 means "not computed", float < 0 means same.
var capital_cached:    int   = -1   # 0=false, 1=true

# Hardpoints — populated from Weapons.WEAPONS_TABLE on spawn / relaunch, then
# overlaid with WingData.weapon_choices variants in _populate_weapons.
var weapons: Array = []   # Array[Dictionary] — see Weapons.WEAPONS_TABLE for shape

# ── Pilot perks (baked at spawn from WingData.pilot.perks) ───────────
# Per-mission flags so combat hooks don't re-read GameManager.wings each
# frame. perk_*_used track one-shot perks that have already triggered.
var perk_ace_pilot:    bool = false
var perk_dead_eye:     bool = false
var perk_turn_fighter: bool = false
var perk_hunter:       bool = false
var perk_iron_gut:     bool = false
var perk_veteran:      bool = false
# Iron Gut "used" flag lives on WingData.mission_iron_gut_used so it
# survives RTB+relaunch (the TUnit persists too, but the WingData anchor
# makes the per-mission lifecycle explicit). Reset at mission spawn.
# Flat additive cannon hit-chance bonus, on top of CANNON_HIT_BASE. Set by
# perks (VETERAN: +0.15). Runtime-only — not persisted; reset on spawn.
var cannon_hit_bonus:  float = 0.0

# Capital captain perks (baked at spawn from wing.pilot.perks when is_captain).
var perk_damage_control: bool = false
var perk_veteran_crew:   bool = false

# Scout active sensor ping — one charge per sortie. Spent via KEY_P; spawns
# a _pings entry that briefly reveals every enemy inside PING_RADIUS.
var ping_charges: int = 0

# Heavy Fighter Dive Boost — one charge per sortie. Spent via KEY_B; sets
# speed_mul = DIVE_MULT until _mission_time exceeds dive_until. speed_mul
# is consumed inside _steer_toward to scale desired velocity.
var dive_charges: int = 0
var dive_until:   float = -1.0
var speed_mul:    float = 1.0

# Heavy Fighter Dive Strike — climb-out extend after the dive expires.
# hf_dive_armed latches when a dive starts (per-craft) and is consumed when
# the dive ends to spawn an HF_EXTEND_DURATION extend, banking perpendicular
# to the engagement vector before re-acquiring. extend_dir is the world-space
# unit vector to fly during the climb-out window.
var hf_dive_armed: bool    = false
var extend_until:  float   = -1.0
var extend_dir:    Vector2 = Vector2.ZERO

# Bomber Torpedo Salvo — one charge per sortie. Spent via KEY_T; force-fires
# every torpedo hardpoint at the bomber's current target, bypassing per-hp
# cooldowns. Each fired torpedo still consumes one from u.torpedoes.
var salvo_charges: int = 0

# Bomber bombing-run phase machine (replaces [T] hotkey). 0 = APPROACH (fly
# straight at capital target); 1 = EGRESS (bank 120° off vector for
# BOMBER_EGRESS_DURATION s after salvo). Per-craft so each bomber transitions
# independently when *it* commits. Reset on launch and on order change.
var bomber_run_phase:    int   = 0
var bomber_egress_until: float = -1.0
var bomber_egress_dir:   Vector2 = Vector2.ZERO

# Gunship Flak Cloud — one charge per sortie. Spent via KEY_F; force-fires
# every cannon and missile hardpoint at any in-range enemy in any quadrant
# (Gunship hardpoints are all omni). Bypasses cooldowns; ordnance still
# drains normally.
var flak_charges: int = 0

# Scout RECON-arrival ping latch. Records the patrol_center the Scout has
# already pinged on RECON arrival. When the order is reissued to a new
# point, the latch flips and the next arrival rearms the trigger (still
# gated by ping_charges, so at most one ping per sortie regardless).
var scout_recon_pinged_for: Vector2 = Vector2.INF

# Fighter passive Split-S — one charge per sortie. AI auto-fires when a
# missile-lock or sustained tail-chase trips the trigger. While active
# (splits_until > _mission_time) turn_rate × FIGHTER_SPLITS_TURN_MUL,
# speed_mul × FIGHTER_SPLITS_SPEED_MUL, and any missile homing on the craft
# drops its lock (handled in _advance_projectiles via cloak path).
var splits_charges: int = 0
var splits_until:   float = -1.0
# Hysteresis: minimum gap between consecutive Split-S fires on the same
# wing. Without this, a fighter under sustained missile fire would strobe
# Split-S every frame the missile gate trips after the previous boost
# decays.
var splits_cooldown_until: float = -1.0
# Tail-chase debounce — accumulates seconds an enemy small craft has been
# in the rear arc inside FIGHTER_SPLITS_TAIL_RANGE. Ticked in the FIGHTER
# AI hook; reset to 0 when the chaser breaks off.
var fighter_tail_timer: float = 0.0

# Stealth Fighter Cloak — one charge per sortie. Spent via KEY_C; sets
# cloak_until = _mission_time + CLOAK_DURATION. While cloaked the wing is
# skipped by enemy target acquisition and in-flight missiles stop homing
# on it (they fly straight). Weapons still fire through cloak — but firing
# any weapon decloaks for CLOAK_DECLOAK_DURATION seconds (cloak_decloak_until
# stamp) before re-cloaking, so committed alpha-strikes briefly expose the
# hull. The composite "currently cloaked" check is:
#   cloak_until > _mission_time AND cloak_decloak_until <= _mission_time
var cloak_charges:        int   = 0
var cloak_until:          float = -1.0
var cloak_decloak_until:  float = 0.0

# Enemy Frigate Phantom Veil — set true the first (and only) time the
# frigate's hull crosses below PHANTOM_VEIL_THRESHOLD. Mission-only state.
var phantom_veil_used:    bool  = false

# Enemy wing lost-contact reflex. Stamped the first frame an enemy wing's
# target_id (or strike_target_id) falls out of _visible_friendly_ids. On
# expiry the wing clears its strike anchor and returns to patrol-around-
# parent. Reset on reacquire. Mission-only.
var lost_contact_until:     float = -1.0
# Formation compression timer. While in the future, follower slot offsets
# scale down (tighter wedge) — visual tell that the wing has lost contact
# and is consolidating. Mission-only.
var formation_compress_until: float = -1.0
# Once-per-parent latch so the "Enemy strike lost contact" chip fires at
# most once per wave (per parent carrier). Set on the parent TUnit.
var lost_contact_chip_seen: bool  = false
# Focus broker (set on the parent enemy carrier). The most-shot-at wounded
# friendly wing — airborne enemy wings of this carrier soft-prefer this
# target in _target_score. Refreshed at FOCUS_BROKER_INTERVAL cadence with
# FOCUS_BROKER_LOCK seconds of hysteresis so the broker doesn't thrash.
var focus_target_id:    int   = -1
var focus_locked_until: float = -1.0
var focus_broker_cd:    float = 0.0
# Frame-level pulse stamp for the focus target — when the broker flips its
# pick this is set on the NEW target so the renderer can pulse-ring it for
# one frame as a visual tell of the coordination decision.
var focus_pulse_until:  float = -1.0
# Panic Break — short reflex when missile saturation pushes a fighter under
# half hull with no Split-S to spend. While panic_until > _mission_time the
# wing steers along panic_away_dir instead of pursuing.
var panic_until:           float   = -1.0
var panic_away_dir:        Vector2 = Vector2.ZERO
# Once-per-wing latch for the "Enemy wing broken" chip (sole-survivor RTB).
var wing_broken_chip_seen: bool    = false

# CARRIER_STRIKE — primary enemy carrier "jumping out" timer.
var jump_out_threshold_triggered: bool  = false
var jump_out_until:               float = -1.0
# _mission_time of the last damage taken — drives the CARRIER_STRIKE jump-out
# freeze (the countdown holds while the carrier is under sustained fire).
var last_damaged_mission_time:    float = -100.0
# STRIKE posture state — only meaningful on the primary target of a STRIKE
# mission. strike_posture mirrors MissionData.archetype (0 ADVANCE,
# 1 REPAIRING, 2 WITHDRAWING). strike_jump_out is the world-space exit
# point. strike_runner latches once hull crosses STRIKE_ESCAPE_HULL.
# strike_crippled latches the first time the primary drops below
# STRIKE_ESCAPE_HULL — partial success vs outright fail (WITHDRAWING).
var strike_posture:       int   = 0
var strike_jump_out:      Vector2 = Vector2.ZERO
var strike_runner:        bool  = false
var strike_crippled:      bool  = false
# WITHDRAWING posture: armed but not yet running — holds station until a
# player unit closes within STRIKE_CONTACT_RADIUS, then latches strike_runner.
var strike_armed_runner:  bool  = false
# REPAIRING posture: self-repair deferred until first contact.
var strike_repair_armed:  bool  = false

# Frigate Point-Defense Surge — capital ability. Spent via KEY_G; sets
# surge_until = _mission_time + CAP_SURGE_DURATION. While active every
# hardpoint cooldown is multiplied by CAP_SURGE_CD_MUL (faster RPM) and
# the omni missile rack force-fires. Charges refresh on mission spawn
# only — capitals don't RTB/relaunch.
var surge_charges: int = 0
var surge_until:   float = -1.0

# Cruiser Siege Mode — capital ability. Spent via KEY_Y; sets
# siege_until = _mission_time + CAP_SIEGE_DURATION. While active the
# cruiser is anchored (no movement), every cannon range is multiplied by
# CAP_SIEGE_RANGE_MUL, damage by CAP_SIEGE_DAMAGE_MUL, and cooldowns by
# CAP_SIEGE_CD_MUL. One charge per mission.
var siege_charges: int = 0
var siege_until:   float = -1.0
# Captain perk runtime flags (capital wings)
var perk_veteran_crew_used:   bool = false   # one-time damage absorb consumed

# Per-wing stance toggles (AUTO-SALVO / AUTO-SIEGE / HOLD-GROUND etc).
# Maps a UPPERCASE stance label → bool. Default ON when key missing — code
# should read via _stance_on(unit, "AUTO_SALVO"). Agents register their
# stances at spawn (e.g. unit.stance["AUTO-SALVO"] = true). Tooltip iterates
# the dict; toggle UI is per-airframe (cycle-key, click-line, etc).
# Mission-only — not persisted.
var stance: Dictionary = {}
# Round-robin index for the [V] cycle hotkey across registered stance keys.
var stance_cursor: int = 0

# Trail (scouts + fighters)
var trail: Array = []
const TRAIL_MAX := 14

func push_trail() -> void:
	trail.append(position)
	if trail.size() > TRAIL_MAX:
		trail.pop_front()

# Drop the motion history. Used after a teleport (carrier in-system jump) so
# the trail doesn't draw a map-long streak between origin and destination.
func clear_trail() -> void:
	trail.clear()
