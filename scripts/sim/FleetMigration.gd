class_name FleetMigration
extends RefCounted

# ── Strategic fleet migration — the frontline pull ───────────────────────────
#
# The per-war-tick flow of NPC fleets between sectors, lifted out of
# WarStateManager verbatim. One donor-centric pass over the sector array: each
# non-contested sector transfers at most one frigate AND (independently) at most
# one capital to its highest-priority adjacent same-side target. See
# docs/war-simulation.md § Migration for the design rationale.
#
# PURE AND STATIC, like scripts/sim/TacticalBotController.gd and
# scripts/data/SectorGraph.gd: no autoload access, no WarStateManager reference,
# no module state. Everything it touches is passed in — the sector array, the
# per-tick event log and the decaying flow accumulator — so the module is
# trivially testable and safe to call from the lockstep sim.
#
# THE MUTABLE WAR STATE STAYS ON THE AUTOLOAD. `events` and `flow` are the
# caller's own containers (WarStateManager.migration_events / _migration_flow),
# mutated in place because Array/Dictionary are reference types. That seam is
# deliberate: migration_events is a persisted-adjacent public read surface
# (WarMapDisplay, StrategicOverlay) with a lifecycle owned by tick() /
# start_campaign(), while the *rules* for filling it have no reason to live on
# a Node. This module owns the rules; the autoload owns the state.
#
# DETERMINISM. Migration is positional: the order donors are visited decides
# which target wins a contested pull and which donor is stripped first. The
# donor loop is an index walk over `sectors`, neighbours are visited in
# adjacency-list order, and strictly-greater (`>`) comparisons keep the FIRST
# neighbour on a priority tie. `flow` is iterated in Dictionary insertion order
# during decay, which is itself a function of the (synchronized) transfer
# history. There is no RNG on this path at all — the pass is a pure function of
# the sector map, so it is identical on every lockstep peer by construction.
#
# NO PRESENTATION. Formations carry numbers only (`size_class` 1-3); the
# SMALL/MEDIUM/LARGE wording belongs to the panel that draws them.

# Capital relief threshold — donor sends a capital when an adjacent same-side
# target is outmatched by at least this ratio.
const CAPITAL_RELIEF_RATIO := 2.0

# Capitals that may migrate, cheapest-first. Carriers and support carriers are
# anchored at production sectors and never migrate.
const CAPITAL_MIGRATION_ORDER: Array = ["destroyers", "cruisers"]

# Migration ceiling. Production enforces garrison_cap, but migration would
# otherwise pile units onto a contested/border target unboundedly (donors all
# pushing one frigate per tick, every tick). Hard ceiling = garrison_cap on
# friendly/enemy targets; CONTESTED targets allow MIGRATION_OVERFLOW_FACTOR ×
# garrison_cap so a battlefront can still bulk up beyond peacetime garrison
# size, but stops short of the 200-frigate runaway seen in playtesting.
const MIGRATION_OVERFLOW_FACTOR := 2

# Per-edge accumulated volume above this reads as a LARGE (sustained) formation.
const MIGRATION_LARGE_VOL := 4.0
# Each transferred frigate adds this to the edge's flow accumulator; a capital
# adds 2× (a destroyer/cruiser moving reads as a heavier column).
const MIGRATION_FRIGATE_VOL := 1.0
const MIGRATION_CAPITAL_VOL := 2.0
# Per-tick decay applied to every edge's flow accumulator before the migration
# pass, so an edge that stops carrying traffic fades back to nothing.
const MIGRATION_FLOW_DECAY := 1.0


# One migration pass over `sectors`. `events` is this tick's formation log
# (the caller clears it at the top of the tick) and `flow` is the decaying
# per-edge volume accumulator; both are mutated in place.
static func migrate(sectors: Array, events: Array, flow: Dictionary) -> void:
	# Donor-centric pass: each donor sector transfers at most one frigate per
	# tick to its highest-priority adjacent same-side target, and (independently)
	# at most one capital ship to its highest-priority capital target.
	#
	# Frigate priority: contested target > friendly border under heavy push >
	# friendly border. Capital priority: contested target (always) >
	# same-side neighbour under heavy push (relief). Carriers and support
	# carriers stay anchored at production sectors.
	# Decay every edge's flow accumulator once before this tick's transfers, so
	# edges that stopped carrying traffic fade back toward SMALL/none.
	decay_flow(flow)
	for i in sectors.size():
		var donor: SectorData = sectors[i]
		var friendly_side: bool
		match donor.control:
			SectorData.SectorControl.FRIENDLY:
				friendly_side = true
			SectorData.SectorControl.ENEMY:
				friendly_side = false
			_:
				continue  # contested sectors don't donate
		var target_idx: int = _pick_frigate_target(sectors, donor, friendly_side)
		var sent_frigate := false
		if target_idx >= 0:
			sent_frigate = _transfer_frigate(donor, sectors[target_idx], friendly_side)
			if sent_frigate:
				_record_migration(events, flow, i, target_idx, friendly_side, MIGRATION_FRIGATE_VOL)
		var capital_idx: int = _pick_capital_target(sectors, donor, friendly_side)
		if capital_idx >= 0:
			if _transfer_capital(donor, sectors[capital_idx], friendly_side):
				_record_migration(events, flow, i, capital_idx, friendly_side, MIGRATION_CAPITAL_VOL)


# Pick the highest-priority frigate-flow target adjacent to donor.
# Returns -1 if no qualifying neighbour. Priority tiers:
#   3 — same-side contested neighbour
#   2 — friendly/enemy border sector under heavy push (relief threshold)
#   1 — friendly/enemy border sector (any opposite/contested neighbour)
static func _pick_frigate_target(sectors: Array, donor: SectorData, friendly_side: bool) -> int:
	var same_side: int = (SectorData.SectorControl.FRIENDLY if friendly_side
						  else SectorData.SectorControl.ENEMY)
	var best_idx: int = -1
	var best_pri: int = 0
	for nb_idx in donor.adjacent_indices:
		var t: SectorData = sectors[nb_idx]
		var pri: int = 0
		if t.control == SectorData.SectorControl.CONTESTED:
			pri = 3
		elif t.control == same_side and _is_border_sector(sectors, t, friendly_side):
			if _is_under_heavy_push(t, friendly_side):
				pri = 2
			else:
				pri = 1
		if pri > best_pri:
			best_pri = pri
			best_idx = nb_idx
	return best_idx


# Pick the highest-priority capital target adjacent to donor.
# Priority tiers:
#   2 — contested neighbour (capitals flow to the front unconditionally so
#       BATTLE-eligible sectors actually accumulate cruisers/destroyers
#       instead of stalling at frigate swarms)
#   1 — same-side neighbour under heavy push (relief threshold)
# Returns -1 if no qualifying neighbour.
static func _pick_capital_target(sectors: Array, donor: SectorData, friendly_side: bool) -> int:
	var same_side: int = (SectorData.SectorControl.FRIENDLY if friendly_side
						  else SectorData.SectorControl.ENEMY)
	var best_idx: int = -1
	var best_pri: int = 0
	for nb_idx in donor.adjacent_indices:
		var t: SectorData = sectors[nb_idx]
		var pri: int = 0
		if t.control == SectorData.SectorControl.CONTESTED:
			pri = 2
		elif t.control == same_side and _is_under_heavy_push(t, friendly_side):
			pri = 1
		if pri > best_pri:
			best_pri = pri
			best_idx = nb_idx
	return best_idx


# Border sector = same-side sector with at least one enemy or contested
# neighbour. Used to broaden the frigate flow trigger so border sectors
# reinforce before they're contested.
static func _is_border_sector(sectors: Array, s: SectorData, friendly_side: bool) -> bool:
	var hostile: int = (SectorData.SectorControl.ENEMY if friendly_side
						else SectorData.SectorControl.FRIENDLY)
	for nb_idx in s.adjacent_indices:
		var n: SectorData = sectors[nb_idx]
		if n.control == hostile or n.control == SectorData.SectorControl.CONTESTED:
			return true
	return false


# True if opposing-side strength on `t` exceeds friendly-side strength by the
# capital relief ratio. Strength is recomputed after every fleet edit, so
# the values are current within the same tick.
static func _is_under_heavy_push(t: SectorData, friendly_side: bool) -> bool:
	var ours: float = t.friendly_strength if friendly_side else t.enemy_strength
	var theirs: float = t.enemy_strength if friendly_side else t.friendly_strength
	return theirs >= ours * CAPITAL_RELIEF_RATIO and theirs > 0.0


static func _transfer_frigate(donor: SectorData, target: SectorData, friendly_side: bool) -> bool:
	var donor_fleet: Dictionary = donor.friendly_fleet if friendly_side else donor.enemy_fleet
	var target_fleet: Dictionary = target.friendly_fleet if friendly_side else target.enemy_fleet
	if int(donor_fleet.get("frigates", 0)) <= 0:
		return false
	if int(target_fleet.get("frigates", 0)) >= _migration_ceiling(target, "frigates"):
		return false
	donor_fleet["frigates"] = int(donor_fleet["frigates"]) - 1
	target_fleet["frigates"] = int(target_fleet.get("frigates", 0)) + 1
	donor.recompute_strength()
	target.recompute_strength()
	return true


# Transfer one capital from donor to target — cheapest available class first
# (destroyer before cruiser). Carriers and support carriers never migrate.
static func _transfer_capital(donor: SectorData, target: SectorData, friendly_side: bool) -> bool:
	var donor_fleet: Dictionary = donor.friendly_fleet if friendly_side else donor.enemy_fleet
	var target_fleet: Dictionary = target.friendly_fleet if friendly_side else target.enemy_fleet
	for k: String in CAPITAL_MIGRATION_ORDER:
		if int(donor_fleet.get(k, 0)) <= 0:
			continue
		if int(target_fleet.get(k, 0)) >= _migration_ceiling(target, k):
			continue
		donor_fleet[k] = int(donor_fleet[k]) - 1
		target_fleet[k] = int(target_fleet.get(k, 0)) + 1
		donor.recompute_strength()
		target.recompute_strength()
		return true
	return false


# Per-target migration ceiling for a ship class. Friendly/enemy sectors cap at
# garrison_cap (production's natural ceiling); contested sectors allow up to
# MIGRATION_OVERFLOW_FACTOR × cap so the front can stack beyond peacetime
# garrison size during an active push.
static func _migration_ceiling(target: SectorData, class_key: String) -> int:
	var cap: int = int(target.garrison_cap().get(class_key, 0))
	if target.control == SectorData.SectorControl.CONTESTED:
		return cap * MIGRATION_OVERFLOW_FACTOR
	return cap


# ---------------------------------------------------------------------------
# Migration formations (M5) — pure bookkeeping over the transfers above
# ---------------------------------------------------------------------------

# Decay every edge's flow accumulator by MIGRATION_FLOW_DECAY (clamped to >= 0),
# dropping edges that have faded to nothing so the dictionary doesn't grow
# unbounded over a long campaign.
static func decay_flow(flow: Dictionary) -> void:
	if flow.is_empty():
		return
	var to_erase: Array = []
	for k: Vector2i in flow:
		var rec: Dictionary = flow[k]
		var v: float = float(rec.get("vol", 0.0)) - MIGRATION_FLOW_DECAY
		if v <= 0.0:
			to_erase.append(k)
		else:
			rec["vol"] = v
	for k: Vector2i in to_erase:
		flow.erase(k)


# Record one transfer along edge (from → to) for this tick. `vol` is the per-unit
# flow weight (frigate vs capital). Updates both the decaying flow accumulator
# (for sustained-flow LARGE detection) and the current-tick migration_events
# log (aggregated per edge so a frigate + capital on the same edge read as one
# formation, not two arrows).
static func _record_migration(events: Array, flow_acc: Dictionary, from_idx: int, to_idx: int,
		friendly_side: bool, vol: float) -> void:
	var side: int = 0 if friendly_side else 1
	var key := Vector2i(from_idx, to_idx)

	# Accumulate the decaying per-edge flow volume.
	var flow: Dictionary = flow_acc.get(key, {"vol": 0.0, "side": side})
	flow["vol"] = float(flow.get("vol", 0.0)) + vol
	flow["side"] = side
	flow_acc[key] = flow

	# Find or create this tick's aggregated event for the edge.
	var ev: Dictionary = {}
	for e: Dictionary in events:
		if int(e["from"]) == from_idx and int(e["to"]) == to_idx:
			ev = e
			break
	if ev.is_empty():
		ev = {"from": from_idx, "to": to_idx, "side": side,
			  "frigates": 0, "capitals": 0, "size_class": 1}
		events.append(ev)

	# A capital weight (>= MIGRATION_CAPITAL_VOL) counts as a capital, else frigate.
	if vol >= MIGRATION_CAPITAL_VOL:
		ev["capitals"] = int(ev.get("capitals", 0)) + 1
	else:
		ev["frigates"] = int(ev.get("frigates", 0)) + 1
	ev["size_class"] = size_class(ev, float(flow["vol"]))


# Derive a 1–3 size class for an edge formation. SMALL = a lone frigate;
# MEDIUM = a frigate + a capital this tick (a mixed column); LARGE = the edge
# has carried sustained traffic (accumulated flow >= MIGRATION_LARGE_VOL).
static func size_class(ev: Dictionary, accumulated_vol: float) -> int:
	if accumulated_vol >= MIGRATION_LARGE_VOL:
		return 3
	var caps: int = int(ev.get("capitals", 0))
	var frigs: int = int(ev.get("frigates", 0))
	if caps > 0 and frigs > 0:
		return 2
	if caps > 0:
		return 2
	return 1


# Public read surface for the UI: the current tick's formations sorted largest
# first (size_class desc, then accumulated flow desc), capped at `limit`. Returns
# copies so callers can't mutate the live log. Each entry carries the edge
# endpoints, side, unit counts and the 1-3 `size_class`.
#
# NO PRESENTATION. These are sim numbers; the UI maps the size class to a word.
# (WarStateManager used to stamp a "size_label" string of its own — a sim
# autoload minting UI copy and writing it into sim data.)
static func top_formations(events: Array, flow: Dictionary, limit: int = 6) -> Array:
	var out: Array = events.duplicate(true)
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["size_class"]) != int(b["size_class"]):
			return int(a["size_class"]) > int(b["size_class"])
		var fa: float = float(flow.get(Vector2i(int(a["from"]), int(a["to"])), {}).get("vol", 0.0))
		var fb: float = float(flow.get(Vector2i(int(b["from"]), int(b["to"])), {}).get("vol", 0.0))
		return fa > fb)
	if out.size() > limit:
		out = out.slice(0, limit)
	return out
