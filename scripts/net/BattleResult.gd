class_name BattleResult
extends RefCounted

# ── Tactical → Strategic handoff (multi-commander campaign — frozen contract) ─
#
# Returned by the tactical layer when a co-located battle ends (via
# GameManager.apply_battle_result). The strategic side consumes it to: write
# kills/flips through the existing WarStateManager hooks (the SAME hooks
# AbstractCombat uses, so co-located and abstract outcomes are interchangeable),
# persist each commander's carrier/wing/resource state back into its PlayerState,
# and resolve the sector flip.
#
# This shape mirrors what TacticalView._resolve_mission_consequences already
# computes (_enemy_killed_by_class, _friendly_killed_by_class, outcome_tier),
# generalized from one carrier to N. Frozen contract — see
# ~/.claude/plans/stateless-whistling-clock.md. Add fields additively.

var sector_idx: int = -1
var winning_team: int = -1   # -1 == draw / timeout
var commanders: Array = []   # Array[CommanderOutcome]
var enemy_killed_by_class: Dictionary = {}      # → WarStateManager kill hooks (enemy-side losses)
var friendly_killed_by_class: Dictionary = {}   # → WarStateManager friendly-loss hooks


# Per-commander outcome — drives PlayerState writeback + scoring.
class CommanderOutcome extends RefCounted:
	var owner_id: int = 0
	var survived: bool = true
	var carrier_hull_pct: float = 1.0
	var wings_surviving: Array = []        # [{wing_idx, craft_alive, hull}] — roster writeback
	var resources: Dictionary = {}         # {fuel, rockets, torpedoes, munitions}
	var objective_outcome_tier: int = 0    # 0..3, the existing MissionData.outcome_tier ladder
	var score_delta: int = 0
