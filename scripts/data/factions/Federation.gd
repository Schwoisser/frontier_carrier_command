extends "res://scripts/data/factions/FactionBase.gd"

# Federation — the baseline faction (specs/factions.md §1.1).
#
# Every hull definition is a set of overrides on the Federation hull of the
# same role (shape: FactionBase.gd), so the Federation's own definitions are
# empty: each role resolves straight to today's tables —
#   stats     TacticalView.WING_STATS / ENEMY_STATS, GameManager.CARRIER_STATS
#   weapons   Weapons.WEAPONS_TABLE
#   ordnance  Weapons.WING_ORDNANCE
#   slots     Weapons.WING_SLOT_CLASS
#   cost      CampaignCommands.WING_COSTS
# Tune the Federation in those tables, not here. This file has no hooks: a
# Federation unit carries `traits == null`, so no hook call site ever runs.

const Factions = preload("res://scripts/data/Factions.gd")

const HULLS: Dictionary = {
	"CARRIER": {},
	"SCOUT": {},
	"FIGHTER": {},
	"HEAVY_FIGHTER": {},
	"BOMBER": {},
	"GUNSHIP": {},
	"RECON": {},
	"FRIGATE": {},
	"DESTROYER": {},
	"CRUISER": {},
}


func faction_id() -> int:
	return Factions.Id.FEDERATION


func hulls() -> Dictionary:
	return HULLS
