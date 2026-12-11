class_name AbstractCombat
extends RefCounted

const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
# The commander container every entry point here takes. Preloaded (not named
# globally) per docs/conventions.md so a cold headless boot resolves it without
# the editor's global-class cache, and so the parameter types below are checked
# at COMPILE time: a drifting duck type must fail loudly, never resolve to a
# class-0 carrier at 0% hull on the strategic sim path.
const PlayerStateScript = preload("res://scripts/net/PlayerState.gd")

# ── Off-screen, deterministic Lanchester-style sector resolution (M4) ─────────
#
# When a bot commander resolves a mission in a sector with no co-located human,
# there's no tactical battle to run — the engagement is resolved abstractly here.
# This module is PURE and STATIC: every output is a function of synchronized
# state via SimRandom, so all lockstep clients compute the identical result.
#
# Determinism contract (non-negotiable):
#   - The single roll uses SimRandom.randf_key(key); `key` is built only from
#     synchronized state (match_seed, war_tick_count, sector_idx, commander_id)
#     by the caller via SimRandom.mix(...). NEVER randf()/randi().
#   - No wall-clock, no per-client render fog, no _selected_id.
#
# Model. Each side's strength is its SectorData fleet strength (the same
# recompute_strength() weights: F×1 D×2 C×4 S×5 K×6). The attacking commander
# adds a carrier-contribution bonus from GameManager.CARRIER_STATS (attack stat)
# + its WingData roster mapped onto the same fleet weights. The power ratio
# (attacker / defender) is banded against WarStateManager.FLIP_RATIO to pick an
# outcome tier; the SimRandom roll nudges the band edges so a near-threshold
# matchup isn't a hard step. Per-class kills + carrier/wing attrition are scaled
# by the tier.
#
# Factions (specs/factions.md §4). Every hull's weight is scaled by its
# faction's FactionHulls.abstract_mul(faction, role): the own garrison flies the
# attacker side's faction, the foe garrison the other side's
# (WarStateManager.side_faction), the commander's carrier its PlayerState.faction
# and each wing its WingData.faction. The Federation is 1.0 everywhere, so an
# all-Federation war resolves exactly as before.
#
# This module DOES NOT write to WarStateManager. resolve() returns a dict; the
# M3 integrator wires it to apply_kills / evaluate_flip_now.

# ── Tuning ────────────────────────────────────────────────────────────────────
# Carrier-presence weights — a commander's carrier + air wing is worth this much
# fleet-strength on top of the sector garrison. The carrier hull projects power
# scaled by its class attack stat; wings add the per-class weight below.
const CARRIER_BASE_STRENGTH := 6.0    # a healthy carrier ≈ one enemy carrier of garrison weight
const SMALL_CRAFT_WING_STRENGTH := 1.5  # one full small-craft wing ≈ 1.5 frigates of pressure

# Capital wing → fleet-strength weight (mirrors SectorData._fleet_strength).
const _CAP_WING_STRENGTH := {
	WingData.WingType.FRIGATE:   1.0,
	WingData.WingType.DESTROYER: 2.0,
	WingData.WingType.CRUISER:   4.0,
}

# Outcome tiers (mirrors MissionData.outcome_tier semantics where useful):
#   3 DECISIVE_WIN — attacker overwhelms; near-total foe loss, minimal own loss
#   2 WIN          — attacker prevails; heavy foe loss, light own loss
#   1 STALEMATE    — trading blows; partial losses both sides, no decisive edge
#   0 LOSS         — attacker repelled; light foe loss, heavy own loss
const TIER_DECISIVE := 3
const TIER_WIN      := 2
const TIER_STALEMATE := 1
const TIER_LOSS     := 0

# Fraction of the FOE fleet killed per tier (applied per-class, rounded).
const _FOE_KILL_FRAC := {
	TIER_DECISIVE: 0.90,
	TIER_WIN:      0.65,
	TIER_STALEMATE: 0.35,
	TIER_LOSS:     0.15,
}
# Fraction of the OWN garrison lost per tier.
const _OWN_KILL_FRAC := {
	TIER_DECISIVE: 0.05,
	TIER_WIN:      0.20,
	TIER_STALEMATE: 0.40,
	TIER_LOSS:     0.65,
}
# Attacker carrier hull lost per tier (fraction of current hull).
const _CARRIER_HULL_LOSS := {
	TIER_DECISIVE: 0.05,
	TIER_WIN:      0.15,
	TIER_STALEMATE: 0.35,
	TIER_LOSS:     0.55,
}
# Attacker wing attrition (fraction of craft lost across the air group) per tier.
const _WING_ATTRITION := {
	TIER_DECISIVE: 0.05,
	TIER_WIN:      0.20,
	TIER_STALEMATE: 0.40,
	TIER_LOSS:     0.60,
}

const _FLEET_CLASSES := ["frigates", "destroyers", "cruisers", "support_carriers", "carriers"]


# Resolve the abstract engagement.
#
#   ctx        — a MissionGenerator.MissionContext (side perspective of the
#                ATTACKER); decides whose fleet is "foe" in the sector.
#   sector_idx — the sector being resolved.
#   attacker_ps — the bot's PlayerState (carrier_class, carrier_hull_pct,
#                faction, wings). TYPED: this result is written straight into
#                WarStateManager.apply_kills, so a container that no longer
#                carries those fields must be a compile error here, not a
#                silently zeroed carrier. null is still accepted (a garrison
#                with no commander) and resolves to the baseline carrier.
#   key        — a SimRandom mix key: SimRandom.mix([match_seed, war_tick_count,
#                sector_idx, commander_id]). Same key ⇒ same result.
#
# Returns:
#   {
#     outcome_tier: int,                  # 0..3 (LOSS/STALEMATE/WIN/DECISIVE)
#     foe_killed_by_class: Dictionary,    # class → count removed from foe fleet
#     own_killed_by_class: Dictionary,    # class → count removed from own garrison
#     attacker_hull_after: float,         # carrier hull 0..1 after the exchange
#     wing_attrition: float,              # 0..1 fraction of attacker craft lost
#     attacker_power: float,              # debug/telemetry
#     defender_power: float,
#     power_ratio: float,
#   }
static func resolve(ctx, sector_idx: int, attacker_ps: PlayerStateScript, key: int) -> Dictionary:
	var sectors: Array = WarStateManager.sectors
	if sector_idx < 0 or sector_idx >= sectors.size():
		return _empty_result()
	var s: SectorData = sectors[sector_idx]

	# Own / foe garrison fleets from the attacker's perspective.
	var own_fleet: Dictionary = _own_fleet(s, ctx)
	var foe_fleet: Dictionary = _foe_fleet(s, ctx)

	var own_faction: int = _side_faction(ctx, false)
	var foe_faction: int = _side_faction(ctx, true)
	var attacker_power := _own_garrison_strength(own_fleet, own_faction) \
		+ _carrier_contribution(attacker_ps)
	var defender_power := _fleet_strength(foe_fleet, foe_faction)

	# Power ratio with a tiny floor so an empty defender doesn't divide by zero.
	var ratio := attacker_power / maxf(defender_power, 0.1)

	var tier := _band_tier(ratio, key)

	var result := {
		"outcome_tier": tier,
		"foe_killed_by_class": _scale_fleet(foe_fleet, float(_FOE_KILL_FRAC[tier])),
		"own_killed_by_class": _scale_fleet(own_fleet, float(_OWN_KILL_FRAC[tier])),
		"attacker_hull_after": _hull_after(attacker_ps, tier),
		"wing_attrition": float(_WING_ATTRITION[tier]),
		"attacker_power": attacker_power,
		"defender_power": defender_power,
		"power_ratio": ratio,
	}
	return result


# ── Banding ───────────────────────────────────────────────────────────────────
# Map the power ratio onto a tier. FLIP_RATIO (1.8) is the war-state's "decisive
# overmatch" constant — we reuse it as the DECISIVE threshold so abstract
# combat agrees with the flip math. A single SimRandom roll nudges each band
# edge by ±JITTER so a matchup sitting exactly on a boundary isn't a hard step
# and replays still resolve identically (the jitter is keyed, not random).
const _BAND_JITTER := 0.15
static func _band_tier(ratio: float, key: int) -> int:
	var flip: float = WarStateManager.FLIP_RATIO    # 1.8
	# Roll in [-1, 1] → scaled jitter applied symmetrically to the thresholds.
	var j := (SimRandom.randf_key(key) * 2.0 - 1.0) * _BAND_JITTER
	var decisive_at := flip + j               # ≈ 1.8
	var win_at      := 1.0 + 0.15 + j         # ≈ 1.15 — a clear edge, not parity
	var stalemate_at := (1.0 / 1.3) + j       # ≈ 0.77 — below this the attacker is repelled
	if ratio >= decisive_at:
		return TIER_DECISIVE
	elif ratio >= win_at:
		return TIER_WIN
	elif ratio >= stalemate_at:
		return TIER_STALEMATE
	return TIER_LOSS


# ── Strength accounting ────────────────────────────────────────────────────────
# A garrison fleet's strength. `faction` scales each class by its hull's
# abstract_mul (1.0 for the Federation).
static func _fleet_strength(fleet: Dictionary, faction: int = 0) -> float:
	return (int(fleet.get("frigates", 0))         * 1.0 * _mul(faction, "FRIGATE")
		  + int(fleet.get("destroyers", 0))       * 2.0 * _mul(faction, "DESTROYER")
		  + int(fleet.get("cruisers", 0))         * 4.0 * _mul(faction, "CRUISER")
		  + int(fleet.get("support_carriers", 0)) * 5.0 * _mul(faction, "CARRIER")
		  + int(fleet.get("carriers", 0))         * 6.0 * _mul(faction, "CARRIER"))


static func _mul(faction: int, role: String) -> float:
	return FactionHulls.abstract_mul(faction, role)


# The attacker's own garrison strength in the sector (the NPC fleet fighting
# alongside the bot's carrier).
static func _own_garrison_strength(own_fleet: Dictionary, faction: int = 0) -> float:
	return _fleet_strength(own_fleet, faction)


# The faction of the attacker's side (foe = false) or the other side (foe =
# true), from the attacker's perspective in ctx.
static func _side_faction(ctx, foe: bool) -> int:
	var atk_side: int = 1 if ctx != null \
		and int(ctx.side) == SectorData.SectorControl.ENEMY else 0
	return WarStateManager.side_faction(1 - atk_side if foe else atk_side)


# Carrier + air wing contribution. The carrier hull projects CARRIER_BASE_STRENGTH
# scaled by hull% and class attack stat; each capital wing adds its fleet weight,
# each small-craft wing adds SMALL_CRAFT_WING_STRENGTH — all scaled by the wing's
# surviving-craft fraction so a depleted roster pulls less weight.
static func _carrier_contribution(ps: PlayerStateScript) -> float:
	if ps == null:
		return CARRIER_BASE_STRENGTH
	var cls: int = ps.carrier_class
	var hull: float = ps.carrier_hull_pct
	var atk := 0.45
	if GameManager.CARRIER_STATS.has(cls):
		atk = float(GameManager.CARRIER_STATS[cls]["attack"])
	# Carrier hull power: a full Escort (atk 0.45) ≈ 0.45 of CARRIER_BASE; an
	# 80%-hull Supercarrier (atk 0.80) ≈ 0.64 of it. Normalise atk against the
	# Escort baseline so a base carrier ≈ CARRIER_BASE_STRENGTH.
	var total := CARRIER_BASE_STRENGTH * (atk / 0.45) * clampf(hull, 0.0, 1.0) \
		* _mul(ps.faction, "CARRIER")

	for w in ps.wings:
		if w == null:
			continue
		if not (w is WingData):
			# Loud, not fatal: a junk roster entry contributes nothing rather
			# than throwing mid-tick, and every client skips the same entry.
			push_error("AbstractCombat: non-WingData entry in commander wings: %s"
				% str(w))
			continue
		var wtype: int = int(w.wing_type)
		var max_c: int = maxi(1, int(w.max_craft))
		var live_frac := clampf(float(w.craft_count) / float(max_c), 0.0, 1.0)
		var wmul: float = _mul(int(w.faction),
			String(WingData.WingType.keys()[wtype]))
		if _CAP_WING_STRENGTH.has(wtype):
			total += float(_CAP_WING_STRENGTH[wtype]) * live_frac * wmul
		else:
			total += SMALL_CRAFT_WING_STRENGTH * live_frac * wmul
	return total


# ── Casualty scaling ───────────────────────────────────────────────────────────
# Apply a kill fraction to a fleet dict, rounding to whole hulls. Rounds so that
# any positive fraction on a non-empty class removes at least one hull (so a WIN
# always thins the foe). Never removes more than present.
static func _scale_fleet(fleet: Dictionary, frac: float) -> Dictionary:
	var out: Dictionary = {}
	if frac <= 0.0:
		return out
	for k in _FLEET_CLASSES:
		var have: int = int(fleet.get(k, 0))
		if have <= 0:
			continue
		var killed: int = int(round(float(have) * frac))
		if killed <= 0 and frac >= 0.5:
			killed = 1   # a majority-kill tier always removes at least one hull
		killed = clampi(killed, 0, have)
		if killed > 0:
			out[k] = killed
	return out


static func _hull_after(ps: PlayerStateScript, tier: int) -> float:
	if ps == null:
		return 1.0 - float(_CARRIER_HULL_LOSS[tier])
	var hull: float = clampf(ps.carrier_hull_pct, 0.0, 1.0)
	var loss: float = float(_CARRIER_HULL_LOSS[tier]) * hull
	return clampf(hull - loss, 0.0, 1.0)


# ── Side perspective ────────────────────────────────────────────────────────────
# Mirror MissionGenerator's own/foe split. ctx.side is the ATTACKER's control
# value (FRIENDLY or ENEMY). From the friendly side own=friendly_fleet,
# foe=enemy_fleet; the enemy side swaps.
static func _own_fleet(s: SectorData, ctx) -> Dictionary:
	if ctx != null and int(ctx.side) == SectorData.SectorControl.ENEMY:
		return s.enemy_fleet
	return s.friendly_fleet


static func _foe_fleet(s: SectorData, ctx) -> Dictionary:
	if ctx != null and int(ctx.side) == SectorData.SectorControl.ENEMY:
		return s.friendly_fleet
	return s.enemy_fleet


static func _empty_result() -> Dictionary:
	return {
		"outcome_tier": TIER_LOSS,
		"foe_killed_by_class": {},
		"own_killed_by_class": {},
		"attacker_hull_after": 1.0,
		"wing_attrition": 0.0,
		"attacker_power": 0.0,
		"defender_power": 0.0,
		"power_ratio": 0.0,
	}
