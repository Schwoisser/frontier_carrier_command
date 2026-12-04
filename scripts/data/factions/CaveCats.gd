extends "res://scripts/data/factions/FactionBase.gd"

# Cave Cats — faction package stub (specs/factions.md §1.2, work package F1).
#
# Nothing is defined yet: every role falls back to the Federation hull (stats,
# weapons, ordnance, cost, blip) and no trait hook does anything. The faction
# package fills in:
#   HULLS      { role: hull_def }      — overrides per rostered role
#   DEFAULTS   hull_def                — merged under every role
#   TRAITS     { name: value }         — trait tuning numbers
#   hooks      on_spawn / on_tick / outgoing_damage / …   (only those it needs)
# The hull_def shape and every hook signature are documented in FactionBase.gd.

const Factions = preload("res://scripts/data/Factions.gd")

const HULLS: Dictionary = {}
const DEFAULTS: Dictionary = {}
const TRAITS: Dictionary = {}


func faction_id() -> int:
	return Factions.Id.CAVE_CATS


func hulls() -> Dictionary:
	return HULLS


func defaults() -> Dictionary:
	return DEFAULTS


func trait_constants() -> Dictionary:
	return TRAITS
