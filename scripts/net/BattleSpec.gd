class_name BattleSpec
extends RefCounted

# ── Strategic → Tactical handoff (multi-commander campaign — frozen contract) ─
#
# When ≥2 commanders are co-located in a sector (with ≥1 human), the
# StrategicConductor builds a BattleSpec and hands it to TacticalView.begin_battle().
# The tactical layer spawns one carrier per CommanderSpec on its side's approach,
# team-assigned and owner-tagged, then runs the real-time battle. On end it returns
# a BattleResult (see BattleResult.gd) — the mirror of this contract.
#
# This file is the FROZEN interface both the strategic and tactical tracks build
# to (see ~/.claude/plans/stateless-whistling-clock.md). Add fields additively;
# do not reshape without updating both tracks.

var sector_idx: int = -1
var match_seed: int = 0
var commanders: Array = []   # Array[CommanderSpec]
var npc_fleets: Array = []   # Array[FleetSpec] — feral garrison/mission fleets present


# A single commander (human or bot) participating in the battle.
class CommanderSpec extends RefCounted:
	var owner_id: int = 0           # real peer_id (human) or virtual bot id; stable across clients
	var team: int = 0               # 0 friendly side / 1 enemy side
	var is_bot: bool = false
	var is_local_human: bool = false
	var display_name: String = ""
	var faction: int = 0            # Factions.Id — this commander's carrier and wings fly it
	var carrier_class: int = 0
	var carrier_hull_pct: float = 1.0
	var wings: Array = []                  # Array[WingData] — this commander's roster
	var deployed_wing_indices: Array = []
	var reserve_wing_indices: Array = []
	var owned_mods: Array = []
	var owned_variants: Dictionary = {}
	var fuel: float = 1.0
	var rockets: float = 1.0
	var torpedoes: float = 1.0
	var munitions: float = 1.0
	var objective: Dictionary = {}         # the sector's dynamic mission for this commander


# A feral (non-commander) fleet present in the sector — garrison or mission NPCs.
# Mirrors the SectorData fleet dict shape so tactical spawn can reuse fleet builders.
class FleetSpec extends RefCounted:
	var team: int = 1
	var faction: int = 0                   # Factions.Id — WarStateManager.side_factions[team]
	var composition: Dictionary = {}       # {frigates, destroyers, cruisers, support_carriers, carriers}
	var anchor: int = -1                   # sector idx the fleet is anchored to (for spawn geometry)
