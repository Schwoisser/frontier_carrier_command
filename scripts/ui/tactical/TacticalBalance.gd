extends RefCounted

# Tactical tuning shared by all sectors. UnitFactory owns the ship stat tables.

# ATTACK prefers NPC escorts and capital wings owned by other commanders.
# Apply the same preference to visible targets and remembered contacts.
const ATTACK_PREFER_TYPES: Array = [
	"destroyer", "frigate", "DESTROYER", "FRIGATE", "CRUISER"]

const DOCK_RANGE := 45.0

# Carrier-launched enemy small-craft tuning — applied to FIGHTER /
# HEAVY_FIGHTER / BOMBER spawned via _new_enemy_wing. Enemy fighters
# share player airframes (same WING_STATS / WEAPONS_TABLE / WING_ORDNANCE),
# but their attack_power and defense are knocked down at spawn so a player
# wing of equal craft count + a perked pilot consistently wins parity.
const ENEMY_WING_ATK_MUL := 0.85
const ENEMY_WING_DEF_MUL := 0.95

const ENGAGE_PROFILE: Dictionary = {
	# Cruiser standoff posture — kite at 0.95 × longest cannon range (CAP_CANNON_HEAVY
	# = 880 px → 836 px) instead of charging into brawling distance. Outside this
	# ring the cruiser closes; inside break_dist (just over half the kite range)
	# it backs off perpendicular. Held the cruiser inside siege envelope reach
	# (1.4× = 1232 px) so the auto-siege trigger can find capital density.
	"CRUISER": {"kind": "kite", "kite_range": 836.0, "break_dist": 460.0},
	# Destroyer torpedo lane — kite at 1100 px (just inside its 1280 px torpedo
	# range), break out perpendicular under 600 px so the destroyer doesn't
	# slip into cannon brawl distance where its long-lance salvo is wasted.
	"DESTROYER": {"kind": "kite", "kite_range": 1100.0, "break_dist": 600.0},
	# Scout standoff — orbit at 0.85 × detect_range (1000 → 850 px), well
	# outside cannon (260) and missile (660) range. Cannon is last-resort
	# defensive. Break perpendicular under 500 px so a chaser closing inside
	# the safety bubble pushes the Scout out before it gets caught.
	"SCOUT": {"kind": "kite", "kite_range": 850.0, "break_dist": 500.0},
}

# Formation slots for small-craft wings flying as a flight of N. Slot 0 is the
# leader; followers steer to leader.position + perp*sx - fwd*sy each frame
# while the wing isn't directly engaging a target. Tunable; tighter is more
# readable on the radar but more visually crowded at default zoom.
const _FORMATION_V: Array = [
	Vector2(  0.0,   0.0),    # leader
	Vector2(-22.0,  20.0),    # near-left
	Vector2( 22.0,  20.0),    # near-right
	Vector2(-44.0,  40.0),    # outer-left trailer
	Vector2( 44.0,  40.0),    # outer-right trailer
]

const SCOUT_SAFE_DIST := 700.0

# ESCORT order: any visible enemy within this radius of the carrier is engaged
const ESCORT_THREAT_RANGE := 600.0

# Bomber bombing-run state machine (replaces [T] hotkey). Engaging a capital
# target with torpedoes loaded, the bomber flies straight in (APPROACH); on
# entry inside BOMBER_COMMIT_RANGE_FRAC × torpedo range it auto-fires its
# torpedo salvo and enters EGRESS for BOMBER_EGRESS_DURATION s, banking 120°
# off the engagement vector to extend before re-entering APPROACH.
const BOMBER_COMMIT_RANGE_FRAC := 0.85
const BOMBER_EGRESS_DURATION   := 4.0
const BOMBER_EGRESS_TURN       := PI * (2.0 / 3.0)   # 120°
const DAMAGE_SCALE       := 0.10

# Defense → evasion model. `defender.defense` is a 0–1 evasion stat: larger
# ships have lower values, smaller / more agile craft have higher values. It
# only affects hit chance — never damage. EVASION_SCALE caps how much defense
# can subtract from the base hit chance (a defense of 1.0 would knock the hit
# chance down by EVASION_SCALE points).
const EVASION_SCALE      := 0.6
const CANNON_HIT_MIN     := 0.10  # never below 10% — even hopeless shots have a chance
const CANNON_HIT_MAX     := 0.99

# Cannon accuracy — every cannon shot rolls to hit, with the defender's defense
# subtracted as evasion. Misses still draw a tracer that flies past the target.
# Missiles / torpedoes proximity-impact and roll evasion at the moment of impact;
# see _advance_projectiles. VETERAN pilot perk adds a flat bonus on top.
const CANNON_HIT_BASE    := 0.75
const CANNON_MISS_OVERSHOOT := 1.4   # extend muzzle→target by this factor on a miss
const CANNON_MISS_LATERAL   := 15.0  # ± px perpendicular jitter at the miss point
const REARM_TIME         := 12.0  # base dock time (ordnance reload at full health)
const REPAIR_TIME_SCALE  := 48.0  # extra seconds added per 100 % damage taken

# Enemy carrier-class hangar rosters (Phase 2 — wing-launching).
# Bay-respecting (Fighter = 1 bay, Heavy Fighter = 2, Bomber = 2). Anchored on
# the 2:1:1 (Fighter : Heavy Fighter : Bomber) ratio:
# carrier         → 6 bays  (2 F + 1 HF + 1 B = 2 + 2 + 2)
# support_carrier → 4 bays  (2 F + 1 HF       = 2 + 2; no bomber room)
const ENEMY_HANGAR_COMPOSITION: Dictionary = {
	"carrier": [
		["FIGHTER", 2], ["HEAVY_FIGHTER", 1], ["BOMBER", 1],
	],
	"support_carrier": [
		["FIGHTER", 2], ["HEAVY_FIGHTER", 1],
	],
}

# Seconds between launches from the same hangar; staggers the wave.
const ENEMY_LAUNCH_INTERVAL := 3.0

# Hull threshold below which an enemy wing breaks off and RTBs to its parent.
const ENEMY_WING_RTB_HULL := 0.30

# Mean wing hull at or below this triggers an auto-RECALL for player wings —
# mirrors WINCHESTER as the only other auto-RECALL path. Threshold matches
# the wings-panel HP bar so the player can predict the trigger from on-screen
# state. Small-craft only; capitals are gated out at the trigger site.
const PLAYER_WING_RTB_HULL := 0.25

# Lost-contact timeout (seconds). When an enemy wing's target falls out of
# _visible_friendly_ids, stamp lost_contact_until = _mission_time + this. On
# expiry the wing clears its strike anchor and returns to patrol-around-parent.
const LOST_CONTACT_TIMEOUT := 5.0

# Focus broker — the enemy carrier picks one wounded friendly wing every
# FOCUS_BROKER_INTERVAL seconds and soft-biases its airborne wings toward it
# via _target_score. FOCUS_BROKER_LOCK is the minimum gap before another flip
# (hysteresis — without it the broker would thrash on frame-to-frame attacker
# counts).
const FOCUS_BROKER_INTERVAL  := 1.5
const FOCUS_BROKER_LOCK      := 4.0

# Eligibility gates for focus picks. Need both — too few attackers and the
# focus is noise; too healthy and there's nothing to finish.
const FOCUS_BROKER_MIN_ATTACKERS := 2
const FOCUS_BROKER_HULL_MAX      := 0.7

# Soft weight applied to candidates whose id matches the parent carrier's
# focus_target_id. < 1.0 makes the focus target more attractive; > 1.0 less.
const FOCUS_BROKER_WEIGHT    := 0.7

# How long the new focus target's blip pulses on a flip — one short frame's
# worth of "the broker just picked you". Read by the unit-draw path.
const FOCUS_PULSE_DURATION   := 0.6

# Panic Break — reflex separate from RTB. When missile saturation puts a
# fighter below half hull and no Split-S charge is available, the wing
# breaks perpendicular-ish away from the projectile centroid for a short
# window. Explicit exit by timer; the wing then reacquires normally.
const PANIC_SCAN_RADIUS       := 220.0
const PANIC_MISSILE_THRESHOLD := 3
const PANIC_DURATION          := 2.0

# Fleet Carrier standoff drift — the carrier slides away from the densest
# (hull-weighted) cluster of player units inside CARRIER_DRIFT_TRIGGER_RANGE,
# orienting fore toward the cluster centroid. Keeps the diagonal blind spots
# off the threat axis and pulls the brawl back into the carrier's gun arcs.
const CARRIER_DRIFT_TRIGGER_RANGE := 1900.0  # ~ attack_range × 1.05 + buffer
const CARRIER_DRIFT_MIN_DIST      := 1500.0  # below this distance, push harder

# Player Carrier — Auto-Broadside posture. While anchored (no waypoint) the
# carrier rotates to put a heavy enemy capital on its beam, then buffs the
# port/starboard cannons. Only port and starboard slots get the buff (arc
# centred at ±π/2); fore/aft slots are unaffected.
const BROADSIDE_TRIGGER_RANGE := 720.0   # max broadside cannon range
const BROADSIDE_RANGE_MUL     := 1.2
const BROADSIDE_CD_MUL        := 0.7
const BROADSIDE_DAMAGE_MUL    := 1.3

# `broadside_until` is renewed every tick the threat persists; the posture
# auto-cancels this many seconds after the last renewal (target died, slipped
# arc, or new waypoint issued).
const BROADSIDE_RENEW_TTL     := 0.5

# Player Carrier — Auto-PD-Curtain. Once-per-mission defensive bubble. Trips
# when ≥ PD_BUBBLE_TRIGGER_MISSILES enemy missiles or ≥ PD_BUBBLE_TRIGGER_TORPS
# enemy torpedoes are tracking the carrier within PD_BUBBLE_TRIGGER_RANGE.
# While the bubble is up every enemy projectile inside PD_BUBBLE_RADIUS rolls
# PD_BUBBLE_INTERCEPT_PCT per `_advance_projectiles` tick to be neutralised.
const PD_BUBBLE_RADIUS           := 600.0
const PD_BUBBLE_DURATION         := 5.0
const PD_BUBBLE_TRIGGER_RANGE    := 800.0
const PD_BUBBLE_TRIGGER_MISSILES := 4
const PD_BUBBLE_TRIGGER_TORPS    := 1
const PD_BUBBLE_INTERCEPT_PCT    := 0.6

# Mid-session arrival placement (_arrival_spawn_pos): minimum gap from any live
# carrier, and how many edge-corridor slots to probe before falling back.
const ARRIVAL_CLEARANCE: float = 900.0
const ARRIVAL_PROBE_STEPS: int = 9

const CARRIER_INSYS_JUMP_CHANNEL: float  = 10.0   # uninterruptible windup (s)
const CARRIER_INSYS_JUMP_COOLDOWN: float = 60.0   # per-carrier recharge (s)

# Max jump reach from the carrier's position. A click past this is clamped onto
# the ring rather than rejected, so the ability never silently eats an order.
const CARRIER_INSYS_JUMP_RANGE: float    = 7000.0

# Formation offsets beyond this are collapsed onto the ring, so a wing that was
# halfway across the map doesn't rematerialise an equal distance from the
# destination (which would defeat the point of redeploying as a fleet).
const CARRIER_INSYS_JUMP_GATHER: float   = 900.0

# Ghost-blip retention: keep last_known entries for this long after the unit
# dies so the player sees the kill register (gray '?' blip) for a beat before
# it fades. See docs/combat.md § Last-Known Tracking.
const GHOST_LINGER := 1.0

const PING_RADIUS   := 1500.0
const PING_DURATION := 4.0

# Distance to RECON patrol_center under which "arrival" fires (the sweep zone
# entered for the first time on a fresh RECON order).
const SCOUT_RECON_ARRIVE_DIST := 500.0

# Heavy Fighter Dive Boost — speed multiplier and burn duration.
const DIVE_MULT     := 1.6
const DIVE_DURATION := 4.0

# Heavy Fighter passive Dive Strike (replaces [B] hotkey). When the HF is
# engaged with a visible capital outside HF_DIVE_TRIGGER_RANGE and a dive
# charge is loaded, the AI auto-fires DIVE_BOOST and commits a straight run.
# When the dive expires while still engaged, hf_dive_armed flips into a
# HF_EXTEND_DURATION-second perpendicular extend (climb-out) before
# reacquiring — separating the alpha-strike from the messy follow-on.
const HF_DIVE_TRIGGER_RANGE := 700.0
const HF_EXTEND_DURATION    := 2.0

# Stealth Fighter Cloak — duration in seconds. While active the wing is
# untargetable by enemy fire and missiles already in flight lose their lock.
# Firing any weapon while cloaked stamps cloak_decloak_until forward by
# CLOAK_DECLOAK_DURATION seconds, exposing the wing during that window before
# it re-cloaks (assuming cloak_until hasn't expired).
const CLOAK_DURATION         := 4.0
const CLOAK_DECLOAK_DURATION := 1.0

const PHANTOM_VEIL_THRESHOLD := 0.40
const PHANTOM_VEIL_DURATION  := 5.0
const PHANTOM_VEIL_SPEED_MUL := 1.4

# CARRIER_STRIKE primary-carrier jump-out timer. When the primary enemy
# carrier first drops below CARRIER_JUMP_THRESHOLD hull, it begins charging
# its hyperspace drive — if not destroyed within CARRIER_JUMP_DURATION
# seconds the mission resolves as partial success (carrier escapes).
const CARRIER_JUMP_THRESHOLD := 0.40
const CARRIER_JUMP_DURATION  := 50.0

# Jump-out countdown freezes while the carrier took damage within this many
# seconds (sustained fire holds the window open — see _tick_carrier_strike_jump_out).
const CARRIER_JUMP_FIRE_GRACE := 1.5

# CARRIER_STRIKE reinforcement-wave schedule — SECONDS AFTER FIRST CONTACT
# (Mechanism A), not seconds after sector-load: on the 8x map the approach
# cruise would otherwise spend both waves before the player engages. At each
# entry, spawn a small enemy reinforcement (1 destroyer + 2 frigates) on a
# flank offset from the player cluster so it threatens the brawl.
const CARRIER_STRIKE_REINFORCEMENT_TIMES: Array[float] = [45.0, 120.0]

# STRIKE mission posture / escape mechanic. See docs/mission-types.md
# § Mission Types #5.
const STRIKE_WITHDRAW_SPEED_MUL  := 1.35  # runner is a real threat once it starts
const STRIKE_ESCAPE_HULL         := 0.25  # kill window isn't razor-thin on the open map
const STRIKE_JUMP_OUT_X          := 285.0   # distance from far edge → escape

# WITHDRAWING / REPAIRING activate on first contact (Mechanism A), not at spawn:
# the runner holds station until a player unit closes within this radius, then
# bolts; the repairer's self-repair likewise starts on contact (so the long
# approach can't heal it to full). The 220 px detect_range is too small to gate on.
const STRIKE_CONTACT_RADIUS      := 2500.0

# Frigate Point-Defense Surge — duration and CD multiplier. While active every
# hardpoint cycles at CAP_SURGE_CD_MUL of base cd_max (lower = faster) and the
# omni missile rack force-fires at any in-range target.
const CAP_SURGE_DURATION := 5.0
const CAP_SURGE_CD_MUL   := 0.4

# Cruiser Siege Mode — anchor in place for CAP_SIEGE_DURATION, with weapon
# range scaled by CAP_SIEGE_RANGE_MUL, damage by CAP_SIEGE_DAMAGE_MUL, and
# cooldowns by CAP_SIEGE_CD_MUL. The cruiser cannot move while sieging.
const CAP_SIEGE_DURATION   := 8.0
const CAP_SIEGE_RANGE_MUL  := 1.4
const CAP_SIEGE_DAMAGE_MUL := 1.5
const CAP_SIEGE_CD_MUL     := 0.6

# Passive Siege Mode auto-trigger — minimum count of capital targets (or the
# primary mission target) inside the siege envelope before the AI commits its
# 8s anchored bombardment window.
const CRUISER_SIEGE_TARGET_THRESHOLD := 2

# Frigate passive Point-Defense Surge auto-trigger thresholds.
#   Trigger A — enemy missile saturation: FRIGATE_SURGE_MISSILE_THRESHOLD
#     enemy missiles tracking any friendly capital sit within
#     FRIGATE_SURGE_MISSILE_RADIUS px of the frigate.
#   Trigger B — fighter swarm: FRIGATE_SURGE_FIGHTER_THRESHOLD enemy
#     fighters/HFs sit within FRIGATE_SURGE_FIGHTER_RADIUS px.
const FRIGATE_SURGE_MISSILE_THRESHOLD := 3
const FRIGATE_SURGE_MISSILE_RADIUS    := 700.0
const FRIGATE_SURGE_FIGHTER_THRESHOLD := 2
const FRIGATE_SURGE_FIGHTER_RADIUS    := 500.0

# Frigate picket — distance ahead of the carrier on the threat-vector slot.
const FRIGATE_PICKET_DISTANCE         := 280.0

# Stealth Fighter passive Dagger Run cloak window — pop cloak when an engaged
# capital target sits between MIN and MAX px (the approach window where cloak
# delivers the most value). Closer than MIN we're already committed; farther
# than MAX wastes most of the 4s duration before the strike lands.
const STEALTH_CLOAK_TRIGGER_MIN := 700.0
const STEALTH_CLOAK_TRIGGER_MAX := 1200.0

const GUNSHIP_FLAK_ENEMY_THRESHOLD := 3
const GUNSHIP_FLAK_ENEMY_RADIUS    := 500.0
const GUNSHIP_FLAK_MISSILE_RADIUS  := 250.0

# Anchored Screen — when a protectee (player carrier, NPC capital, Bomber,
# Heavy Fighter) sits inside SCREEN_RADIUS, the gunship orbits at ORBIT_RADIUS
# instead of pursuing distant threats. Omni cannons project regardless.
const GUNSHIP_SCREEN_RADIUS        := 400.0
const GUNSHIP_SCREEN_ORBIT_RADIUS  := 180.0

const FIGHTER_SPLITS_DURATION       := 2.5
const FIGHTER_SPLITS_TURN_MUL       := 2.5
const FIGHTER_SPLITS_SPEED_MUL      := 1.25
const FIGHTER_SPLITS_MISSILE_RADIUS := 250.0
const FIGHTER_SPLITS_TAIL_RANGE     := 300.0
const FIGHTER_SPLITS_TAIL_S         := 1.5

# Hysteresis: minimum seconds between Split-S fires on the same wing. Without
# this an enemy fighter under sustained missile fire would strobe Split-S after
# each boost decays.
const FIGHTER_SPLITS_COOLDOWN       := 5.0
const FIGHTER_REAR_ARC_HALF         := PI / 2.0   # 90° rear cone

const NEBULA_SENSOR_MULT  := 0.5     # detect range multiplier inside any nebula
const ASTEROID_PUSH_MARGIN := 24.0   # extra repulsion buffer outside the field rim

const _ENEMY_TYPE_TO_CLASS := {
	"frigate":         "frigates",
	"destroyer":       "destroyers",
	"cruiser":         "cruisers",
	"support_carrier": "support_carriers",
	"carrier":         "carriers",
}

# RELIEVE wounded-start critical-ally pick order — heaviest hull first.
# Highest-rank ally in the spawn list is tagged is_critical_ally and starts at
# 25% hull; ties break first-spawned-wins via stable scan order.
const _RELIEVE_CRITICAL_RANK := {
	"carrier":         5,
	"support_carrier": 4,
	"cruiser":         3,
	"destroyer":       2,
	"frigate":         1,
}

# RELIEVE geometry / pacing (Hybrid pull-left + arrival-gated fail clock).
const RELIEVE_ALLY_STANDOFF  := 2200.0  # ally line offset ahead of carrier arrival
const RELIEVE_RELIEF_RANGE   := 2500.0  # carrier-to-ally distance that marks "relief reached"
const RELIEVE_GRACE_SECONDS  := 35.0    # fail clock can't trip before this (sim-time) even if unreached
const RELIEVE_PRE_ARRIVAL_DR := 0.4     # incoming-damage mult on NPC allies until relief reached

const WAR_FLUSH_INTERVAL := 2.0

const WAVE_INTERVAL := 45.0   # stretched for the 8x map so the player can rotate the defence

# DEFEND geometry / pacing (Hybrid pull-left + Mechanism A first-wave gate).
const DEFEND_BASTION_AX  := 0.32   # station anchor as a fraction of WORLD_W
const DEFEND_WAVE_CEILING := 45.0  # waves arm by this _mission_time even if the carrier never closes
const DEFEND_WAVE_STANDOFF := 3600.0  # wave jump-in distance from the bastion

const RESUPPLY_CONVOY_SIZE := 3
const RESUPPLY_LANE_END_FRAC := 0.42   # convoy destination as a fraction of WORLD_W (shortened lane)

const INTERCEPT_ESCAPE_DIST := 100.0

const SCAN_NODE_DURATION := 4.0  # per-node hold time; total ≈ 12s serial
const SCAN_NODE_RADIUS   := 200.0
const SEARCH_REPATH_INTERVAL := 8.0  # hunter ai_state repath cadence

const TRAVEL_JP_RADIUS := 90.0
const JUMP_FUEL_COST := 0.10

# Distance in from the owning side's map edge. Mirrored for side 1, so both
# bases sit the same distance outboard of their own carrier arrival lane
# (_carrier_spawn_anchor, 1415) and inside the hazard-free spawn corridor.
const BASE_EDGE_INSET := 900.0
const DOCK_RADIUS := 90.0

const RETREAT_SCORE_MULT := 0.5

# Per-class score awarded for capital kills (used on retreat for partial
# credit). Mission-success score is unchanged: 100 * difficulty.
const KILL_SCORE := {
	"frigates":          10,
	"destroyers":        25,
	"cruisers":          60,
	"support_carriers":  80,
	"carriers":         150,
}

# Friendly trigger range — once any team-0 unit gets this close, the parent
# starts launching wings from its hangar at ENEMY_LAUNCH_INTERVAL.
const ENEMY_LAUNCH_TRIGGER_RANGE := 1500.0

# A bolt lives this many times its flight time to the aim point, so a shot the
# target stepped out of visibly flies past before it fades.
const BOLT_OVERFLY: float = 1.25

# Difficulty 0 Recruit / 1 Veteran / 2 Elite. The existing supply-tier ladder
# already expresses "how good are the enemy crews" (tier 4 conscripts … tier 1
# veterans), so difficulty maps onto it rather than inventing a second axis.
const COOP_DIFFICULTY_TIER: Array[int] = [4, 2, 1]

# Fleet-size multiplier per difficulty, applied on top of the per-human scaling.
const COOP_DIFFICULTY_SIZE: Array[float] = [0.7, 1.0, 1.4]

# Hulls the AI fields per human player, before the difficulty multiplier.
const COOP_FLEET_PER_HUMAN := {
	"frigate":   2.0,
	"destroyer": 1.0,
	"cruiser":   0.5,
}

# The AI always fields at least one carrier so co-op has a hangar to fight and
# a flagship to kill; a second arrives once the humans outnumber this.
const COOP_SECOND_CARRIER_AT: int = 3

# Mechanism A — contact radius for the "mission went hot" latch. One radius
# serves both the offensive (near-enemy) and DEFEND (near-station) tests; the
# variation between them is small relative to the 8x map.
const MISSION_ENGAGE_CONTACT_R := 2500.0

const SCAN_REVEAL_DETECT_THRESHOLD := 700.0

# Sensor leads (Scout / Stealth Fighter) surface nodes from this range — wider
# than their raw detect_range so the now-further-apart (ring 2400) nodes stay
# findable by sweeping a lead near them.
const SCAN_REVEAL_DETECT_RADIUS := 1400.0

# SWEEP ambush acquisition floor — the in-cloud destroyer springs when a
# friendly closes within this range (or its own detect_range, whichever is
# larger). Wider than knife distance so the trap reads on the 8x map.
const SWEEP_AMBUSH_ACQUIRE := 600.0

const BATTLE_MIXED_SCRAP := 0
const BATTLE_CARRIER_DUEL := 1
const BATTLE_CRUISER_LINE := 2

const SECTOR_FLEET_CAP := 40
