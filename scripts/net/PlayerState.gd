class_name PlayerState
extends RefCounted

# ── Per-player state container (multiplayer Phase 0 seam) ────────────────────
#
# Today GameManager is a singleton holding THE player: one carrier, one fuel pool,
# one wing roster, one score. Multiplayer needs N of these — one per human (and
# per AI-controlled team in co-op). This is the SKELETON: it mirrors the GameManager
# fields that are inherently per-player. Phase-1 Agent #4 fleshes it out and makes
# GameManager a registry of PlayerState keyed by peer_id, with single-player call
# sites resolving to the local player's instance.
#
# Fields here intentionally MATCH GameManager's names so the migration is a move,
# not a redesign. See specs/multiplayer-plan.md §5.

var peer_id: int = 0          # owning network peer (0 == local/single-player)
var team: int = 0             # team slot (0..3); teammates share team in co-op
var display_name: String = ""

# ── Commander fields (multi-commander campaign — M0) ────────────────────────
# Every commander, human or bot, on either side, is a PlayerState. These fields
# turn the per-peer container into a strategic-map agent. The local human's flat
# GameManager fields stay the canonical mirror of THEIR commander (see
# push_local_to_state / pull_state_to_local). For bots and remote humans this is
# the only store.
#
# A bot commander's carrier+wings are flown in a live battle by the deterministic
# TacticalBotController (scripts/sim/TacticalBotController.gd) inside the lockstep
# barrier — every client computes the same commands; abstract off-screen missions
# resolve via AbstractCombat. Humans leave is_bot false.
var side: int = 0             # 0 == FRIENDLY side, 1 == ENEMY side (SectorControl semantics)
var faction: int = 0          # Factions.Id — synced; set from the seat (specs/factions.md)
var is_bot: bool = false      # bot commander (driven by BotCommander / TacticalBotController) vs human
var commander_id: int = 0     # stable id for SimRandom keying; mirrors peer_id (virtual for bots)

# Position + objective on the shared strategic war map. Mirror of the human's
# flat GameManager scalars, now per-commander.
var current_sector_idx: int = -1
var designated_target_idx: int = -1
var designated_mission_type: int = 0
# The full designated MissionData (§11.9 hazard 1). Set at designate time by
# CampaignCommands.designate from the deterministic `mission_candidates` roll,
# so every client holds the identical object for every commander. Runtime only
# — not persisted (SaveManager keeps only the two scalars above).
var designated_mission: MissionData = null

# Bot strategic-AI working state (route plan, current leg, cooldowns). Written
# ONLY from the deterministic decision pass so it stays lockstep-safe. Runtime
# only — regenerated on load, never persisted.
var ai_scratch: Dictionary = {}

# Carrier — scalars
var carrier_class: int = 0    # 0 Escort / 1 Fleet / 2 Super
var carrier_hull_pct: float = 1.0
var missions_succeeded: int = 0

# Resources (0..1)
var fuel: float = 1.0
var rockets: float = 1.0
var torpedoes: float = 1.0
var munitions: float = 1.0

var score: int = 0

# Roster & loadout
var wings: Array = []                  # Array[WingData]
var deployed_wing_indices: Array = []  # Array[int]
var reserve_wing_indices: Array = []   # Array[int]
var owned_mods: Array = []             # Array[String]
var owned_variants: Dictionary = {}    # slot_class -> Array[variant_id]

# Carrier in-system jump (replaces time acceleration). Sim state — included in the
# lockstep state hash, never local UI state. -1.0 channel == not jumping.
var jump_channel_remaining: float = -1.0  # seconds left in the 10s windup
var jump_dest: Vector2 = Vector2.ZERO
var jump_cooldown: float = 0.0            # seconds until the ability is ready again


# Convenience: reset to a fresh-campaign baseline. Agent #4 wires this to
# GameManager.new_campaign / lobby loadout assignment.
func reset_defaults() -> void:
	faction = 0
	carrier_class = 0
	carrier_hull_pct = 1.0
	missions_succeeded = 0
	fuel = 1.0
	rockets = 1.0
	torpedoes = 1.0
	munitions = 1.0
	score = 0
	jump_channel_remaining = -1.0
	jump_cooldown = 0.0
	jump_dest = Vector2.ZERO
	current_sector_idx = -1
	designated_target_idx = -1
	designated_mission_type = 0
	designated_mission = null
	ai_scratch = {}
