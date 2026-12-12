extends RefCounted

const TUnitScript = preload("res://scripts/sim/TUnit.gd")

# Base class of a faction package (specs/factions.md §4). One subclass per
# faction lives next to this file; `scripts/data/FactionHulls.gd` is the only
# place that instantiates them and the only API the rest of the game calls.
#
# A faction package overrides two kinds of thing here:
#
#   1. DATA   — `hulls()` / `defaults()` / `trait_constants()`: numbers only.
#   2. TRAITS — the hook methods below: behaviour the numbers cannot express.
#
# Every hook is a no-op in this base class, so a faction implements only the
# ones it needs. The Federation never reaches a hook at all: its units carry
# `traits == null` and every call site is guarded by `if u.traits != null`.
#
# ── Hull definition shape ───────────────────────────────────────────────────
# `hulls()` returns `{ role: hull_def }` for the roles in the faction's roster
# (`Factions.DEFS[id]["hulls"]`). A hull_def is a dictionary of OVERRIDES ON THE
# FEDERATION HULL OF THE SAME ROLE — every key is optional, and an empty
# dictionary (or a missing role) is exactly the Federation hull:
#
#   "stat_mul":   { field: multiplier }   fields: speed, attack_power, defense,
#                 attack_range, detect_range, patrol_radius, accel, turn_rate.
#                 Applied to the role's Federation stat line, whichever table it
#                 comes from: WING_STATS (commander wings and escorts),
#                 ENEMY_STATS (NPC capitals, lower-case unit types) and the
#                 commander carrier's scalars. One multiplier covers them all.
#   "weapons":    replaces the Federation hardpoint list. One of
#                   Array      — weapon dicts in Weapons.WEAPONS_TABLE row shape,
#                                used for every table key of the role;
#                   String     — a key of Weapons.WEAPONS_TABLE to borrow;
#                   Dictionary — { table_key: Array | String }, for a role that
#                                has several tables ("FRIGATE" the escort wing
#                                vs "frigate" the NPC hull; "PLAYER_CARRIER" /
#                                "carrier" / "support_carrier"). A table key it
#                                does not list keeps the Federation list.
#   "weapon_mul": { weapon kind: { field: multiplier } }, applied to every
#                 hardpoint of that kind ("cannon" / "missile" / "torpedo") after
#                 the list is chosen. Fields are weapon-row fields (range,
#                 cd_max, damage_mul, bias_capital, bias_fighter).
#   "ordnance":   [missiles, ammo, torpedoes] per craft (Weapons.WING_ORDNANCE).
#   "slot_classes": armory slot class per hardpoint (Weapons.WING_SLOT_CLASS).
#                 Give it whenever "weapons" changes the hardpoint count/order.
#   "cost_mul":   multiplier on the shop price AND the per-craft refill price.
#   "hull_mul":   hull-point multiplier. Hull is normalized 0..1 per unit, so it
#                 is applied as incoming-damage scaling (`hull_damage_mul /= it`).
#   "cloak_reveal_range": px inside which this hull sees cloaked enemies.
#   "abstract_mul": strength of the hull in an off-screen battle
#                 (AbstractCombat), relative to the Federation hull of the same
#                 role. Set from the faction-duel tool (tests/tools/FactionDuel.gd).
#
# `defaults()` is a hull_def merged UNDER every role of the faction ("stat_mul"
# and "weapon_mul" multiply together, any other key is replaced by the role's).
# Two keys are faction-wide and read from `defaults()` only:
#   "armory_cost_mul": multiplier on weapon-variant and frame-mod prices.
#   "new_wing_model":  model variant a bought wing arrives on (0 = Current).
#
# Numbers that belong to a trait rather than a hull (pounce duration, shield
# recharge delay, …) are plain `const`s of the faction file, surfaced through
# `trait_constants()` for tools and tests.
#
# ── Trait state ─────────────────────────────────────────────────────────────
# A handler is a stateless singleton shared by every view. Per-unit trait state
# goes in `u.fstate` (String key → int / float / bool); it is folded into
# `compute_state_hash`, so anything a trait remembers is desync-checked. Never
# keep sim state on the handler itself, and never use a bare randf()/randi() —
# draw from SimRandom with a key built from the sim tick and unit ids.
#
# `view` is the TacticalView running the sim and `u` / `attacker` / `defender`
# are its TUnits, typed through the `TUnitScript` preload at the top of this
# file (TUnit is a standalone script and preloads nothing, so no cycle). `view`
# stays untyped: naming TacticalView here WOULD be a cyclic preload — it
# preloads FactionHulls, which preloads every faction package. The render hooks
# take a plain CanvasItem for the same reason.


# The Factions.Id this handler implements.
func faction_id() -> int:
	return 0


# { role: hull_def } — see the shape above.
func hulls() -> Dictionary:
	return {}


# A hull_def merged under every role of this faction.
func defaults() -> Dictionary:
	return {}


# Trait tuning numbers, for tools and tests ({ name: value }).
func trait_constants() -> Dictionary:
	return {}


# Roster override. Empty = use Factions.DEFS (every real faction). Only a
# faction that is not in the registry (a test double) returns its roles here.
func roster() -> Array:
	return []


# ── Sim hooks (call sites: specs/factions.md §4 "As built") ─────────────────

# A unit of this faction was spawned and fully set up (stats, hull multiplier,
# weapons, perks). Seed `u.fstate` here. A commander wing craft is added to the
# view's unit table right after this returns; every other unit is already in it.
# Not called for props (transports, depots, the station).
func on_spawn(_view, _u: TUnitScript) -> void:
	pass


# `u.weapons` was (re)built from the tables. Last chance to adjust the per-unit
# hardpoint copies; runs on spawn and on every later rebuild.
func on_weapons(_view, _u: TUnitScript) -> void:
	pass


# Once per sim step, before movement, for every faction that has spawned a unit
# in this view. Must be a no-op when the view holds no unit of the faction.
func on_tick(_view, _dt: float) -> void:
	pass


# Damage a unit of this faction is about to deal with weapon `w`: the rolled
# value after attack power, pilot skill, weapon multipliers and target bias, and
# before the ace-crit and HUNTER multipliers. For a missile or torpedo `w` holds
# only "kind", "damage_mul", "bias_capital" and "bias_fighter", and the hook is
# skipped when the shooter died before impact. Return the damage to deal.
func outgoing_damage(_view, _attacker: TUnitScript, _w: Dictionary,
		_defender: TUnitScript, dmg: float) -> float:
	return dmg


# Damage a unit of this faction is about to take, after its hull multiplier and
# before it is subtracted from hull. `kind` is "cannon" / "missile" / "torpedo"
# (a bolt lands as "cannon").
# Return the damage that reaches the hull (0 = fully absorbed).
func incoming_damage(_view, _attacker: TUnitScript, _defender: TUnitScript,
		dmg: float, _kind: String) -> float:
	return dmg


# Evasion (0..1 miss chance) of `defender` against a hitscan shot fired by a
# unit of this faction. Return the evasion to roll against.
func target_evasion(_view, _attacker: TUnitScript, _w: Dictionary,
		_defender: TUnitScript, evasion: float) -> float:
	return evasion


# Both visibility sets were rebuilt for this tick. Add or remove unit ids with
# `view._vis_set_for(team)` (the opponents that side sees). Called for every
# faction with a unit in the view; cloak reveal by range needs no code — give
# the hull a "cloak_reveal_range".
func on_visibility(_view) -> void:
	pass


# A unit of this faction destroyed `victim`.
func on_kill(_view, _attacker: TUnitScript, _victim: TUnitScript) -> void:
	pass


# A unit of this faction was destroyed. `attacker` may be a stand-in when the
# real shooter died before its projectile landed. Also called for wings that
# burn inside their carrier's hangar (`attacker` is then the carrier's killer).
func on_death(_view, _victim: TUnitScript, _attacker: TUnitScript) -> void:
	pass


# A craft of this faction just docked; `seconds` is the Federation rearm +
# repair time. Return the time to stay docked. Also the place to clear trait
# state that lasts "until it docks".
func dock_time(_view, _u: TUnitScript, seconds: float) -> float:
	return seconds


# Which ordnance pool weapon `w` draws from: "ammo" / "missile" / "torpedo" /
# "none". Return "none" to make a weapon fire without consuming anything.
func shot_ordnance(_view, _u: TUnitScript, _w: Dictionary, ordnance: String) -> String:
	return ordnance


# How weapon `w` resolves this shot. Return "cannon" (hitscan), "missile" or
# "torpedo" (travelling projectile) to reroute it, or "" when the faction has
# resolved the shot itself (cooldown and ordnance are already spent). A faction
# that resolves a gun as a travelling, dodgeable shot calls
# `view._spawn_bolt(attacker, w, target, speed)` and returns "": the bolt is
# projectile kind "bolt", unguided, invisible to point defence, and lands as a
# "cannon" hit.
func shot_kind(_view, _attacker: TUnitScript, _w: Dictionary,
		_target: TUnitScript, kind: String) -> String:
	return kind


# A craft or commander capital of this faction is engaging `target` this tick
# (every tick the engagement lasts, before the role's own attack behaviour).
# Not called for NPC capitals, which run their own pursue / attack machine.
func on_engage(_view, _u: TUnitScript, _target: TUnitScript) -> void:
	pass


# How `u` positions itself against `target`: `profile` is the Federation
# posture of its unit type (TacticalView.ENGAGE_PROFILE; empty = fly-through
# pursuit). Return the profile to use — {} for pursuit, or
# {"kind": "kite", "kite_range": px, "break_dist": px} to hold a ring.
func engage_profile(_view, _u: TUnitScript, _target: TUnitScript,
		profile: Dictionary) -> Dictionary:
	return profile


# Chance (0..1, rolled every tick) that the point-defence bubble of `defender`,
# a unit of this faction, destroys the hostile missile or torpedo `projectile`
# inside it. Return the chance to roll.
func pd_intercept_chance(_view, _defender: TUnitScript, _projectile: Dictionary,
		chance: float) -> float:
	return chance


# ── Render hook ─────────────────────────────────────────────────────────────

# Placeholder silhouette for a hull that has no sprite yet. Draw on `canvas`
# (a CanvasItem inside its _draw) and return true, or return false to get the
# Federation blip. `role` is the lower-case visual role ("fighter",
# "carrier_super", …). Render-only: never read or write sim state here.
func draw_placeholder(_canvas, _role: String, _pos: Vector2, _facing: float,
		_col: Color, _carrier_class: int) -> bool:
	return false


# Status cues of a unit of this faction (a shield ring, a morale mark, …),
# drawn by the tactical view right after the unit's hull bar and under its
# hull. `screen_pos` is the unit on screen; draw with `view.draw_*`, in the
# side colour (`view._side_color(u)`). Render-only: read `u.fstate`, never
# write it.
func draw_status(_view, _u: TUnitScript, _screen_pos: Vector2) -> void:
	pass


# Extra lines for the inspect panel of a unit of this faction, shown right
# under its HULL line. Each is a String; "KEY  VALUE" (two or more spaces)
# splits into the panel's two columns. Render-only.
func inspect_lines(_view, _u: TUnitScript) -> Array:
	return []
