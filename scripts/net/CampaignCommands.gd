extends RefCounted

# ── Campaign-surface commands (spec §11.5 / §11.7 work package 3) ───────────
#
# The STRATEGIC / SHOP / LOADOUT / UPGRADE / DRYDOCK overlays used to write
# GameManager directly. In campaign multiplayer every client runs the same sim,
# so each of those writes is now a CommandData applied on every client on the
# same tick. This module holds the state-only half of those commands (pure
# functions of the commander's state + the command payload); TacticalView.
# _apply_command dispatches here and handles the two kinds that also touch the
# live tactical map itself (LOADOUT_COMMIT, DRYDOCK_REPAIR).
#
# A COMMANDER TARGET is the object holding one commander's campaign state. The
# local commander's canonical store is GameManager's flat fields; every other
# commander (remote human, bot) lives only in its PlayerState. Both expose the
# same field names (score, wings, deployed_wing_indices, owned_mods, ...), so
# every mutator below takes the target untyped and works on either. After a
# mutation of the flat fields, sync_local() mirrors them into the registry.
#
# Every cost / budget / eligibility check is recomputed HERE from the target's
# own state — never trusted from the wire — so a command issued against a stale
# overlay (non-pausing in a match) is rejected on every client identically.
#
# Preloaded (no class_name) per docs/conventions.md — LoadoutScreen, ShopPanel
# and TacticalView all reach it through `const CampaignCmds = preload(...)`.

const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")

# ── Shop prices (moved from LoadoutScreen so the apply path and the UI share
# one table; ShopPanel reads them straight from here) ──────────────
const WING_COSTS: Dictionary = {
	WingData.WingType.SCOUT:         150,
	WingData.WingType.FIGHTER:       250,
	WingData.WingType.HEAVY_FIGHTER: 400,
	WingData.WingType.BOMBER:        500,
	WingData.WingType.GUNSHIP:       450,
	WingData.WingType.RECON:         300,
	WingData.WingType.FRIGATE:       700,
	WingData.WingType.DESTROYER:    1100,
	WingData.WingType.CRUISER:      2000,
}

# Minimum carrier class required to buy (0=any, 1=Fleet+, 2=Super only).
# Enforced by buy_wing; ShopPanel reads it for the shop row's gating reason.
const WING_MIN_CLASS: Dictionary = {
	WingData.WingType.CRUISER: 1,   # Fleet Carrier or better
}

# Refit costs (point spend per wing)
const COST_REFILL_PER_CRAFT := 60     # per missing craft when refilling a wing
const COST_MODEL_OBS_TO_OUT := 120    # obsolete → outdated
const COST_MODEL_OUT_TO_CUR := 200    # outdated → current
const COST_PILOT_REPLACE    :=  80    # new pilot for empty slot
const COST_CAPTAIN_REPLACE  := 200    # senior officer for empty capital slot

# Refit kinds (CommandData.s0 of SHOP_REFIT)
const REFIT_REFILL := "refill"
const REFIT_MODEL  := "model"
const REFIT_PILOT  := "pilot"
# The kinds available_refits offers, in the order the shop lists them. A new
# refit kind is added here and priced in refit_cost; nothing else enumerates
# them.
const REFIT_KINDS: Array = [REFIT_REFILL, REFIT_MODEL, REFIT_PILOT]

# Loadout slot states (CommandData.i1 of LOADOUT_SET_WING)
const SLOT_STANDBY := 0
const SLOT_DEPLOY  := 1
const SLOT_RESERVE := 2

# SimRandom salts for the pilot rolls a purchase makes. Keyed on synchronized
# state only (campaign seed, commander, roster slot, sim tick, score), so every
# client mints the same pilot.
const _SALT_PILOT_BUY   := 0x5B1E01
const _SALT_PILOT_REFIT := 0x5B1E02


# ---------------------------------------------------------------------------
# Commander resolution
# ---------------------------------------------------------------------------

# The state store for commander `pid`: GameManager for the local commander, the
# registry PlayerState for anyone else, null for an unknown peer (the command is
# then dropped — never silently credited to the local player).
static func commander(pid: int) -> Object:
	if pid == GameManager.local_peer_id:
		return GameManager
	if GameManager.players.has(pid):
		return GameManager.player(pid)
	return null


# After mutating the local commander's flat fields, mirror them into the
# registry PlayerState when one exists (multi-commander campaign). A plain
# single-player run has no registry entry and is left untouched.
static func sync_local(target: Object) -> void:
	if target == GameManager and GameManager.players.has(GameManager.local_peer_id):
		GameManager.push_local_to_state(GameManager.local_peer_id)


# Strategic side (0 friendly / 1 enemy) of commander `pid`. Single-player has
# no registry entry and is always the friendly side.
static func side_of(pid: int) -> int:
	if GameManager.players.has(pid):
		return int(GameManager.player(pid).side)
	return 0


# Does this module apply `kind` (state-only campaign command)?
static func handles(kind: int) -> bool:
	var K := CommandDataScript.Kind
	return kind == K.DESIGNATE_MISSION or kind == K.LOADOUT_SET_WING \
		or kind == K.SHOP_BUY_WING or kind == K.SHOP_BUY_MOD \
		or kind == K.SHOP_REFIT or kind == K.ARMORY_APPLY \
		or kind == K.CARRIER_UPGRADE


# Apply a state-only campaign command for commander `pid`. `tick` is the sim
# tick the command executes on (folded into the pilot-roll key). Returns true
# when the command changed state. Mirrors into the registry on success.
static func apply(cmd, pid: int, tick: int) -> bool:
	var target: Object = commander(pid)
	if target == null:
		return false
	var K := CommandDataScript.Kind
	var changed := false
	match int(cmd.kind):
		K.DESIGNATE_MISSION:
			changed = designate(target, side_of(pid), cmd.i0, cmd.i1)
		K.LOADOUT_SET_WING:
			changed = set_wing_slot(target, cmd.i0, cmd.i1)
		K.SHOP_BUY_WING:
			changed = buy_wing(target, cmd.i0, SimRand.mix([
				_SALT_PILOT_BUY, WarStateManager.campaign_seed, pid, tick,
				int(target.score), (target.wings as Array).size()]))
		K.SHOP_BUY_MOD:
			changed = buy_mod(target, cmd.s0)
		K.SHOP_REFIT:
			changed = refit(target, cmd.i0, cmd.s0, SimRand.mix([
				_SALT_PILOT_REFIT, WarStateManager.campaign_seed, pid, tick,
				int(target.score), cmd.i0]))
		K.ARMORY_APPLY:
			changed = armory_apply(target, cmd.i0, cmd.d0)
		K.CARRIER_UPGRADE:
			changed = upgrade_carrier(target)
	if changed:
		sync_local(target)
	return changed


# ---------------------------------------------------------------------------
# Budget queries (shared by the overlay's display and the apply path)
# ---------------------------------------------------------------------------

static func bay_count(target: Object) -> int:
	return int(GameManager.CARRIER_STATS[int(target.carrier_class)]["bays"])


static func escort_count(target: Object) -> int:
	return int(GameManager.CARRIER_STATS[int(target.carrier_class)]["escorts"])


# Bays taken by DEPLOY + RESERVE wings.
static func bays_used(target: Object) -> int:
	var wings: Array = target.wings
	var total := 0
	for i: int in target.deployed_wing_indices:
		total += (wings[i] as WingData).bay_slots_used()
	for i: int in target.reserve_wing_indices:
		total += (wings[i] as WingData).bay_slots_used()
	return total


static func escorts_used(target: Object) -> int:
	var wings: Array = target.wings
	var total := 0
	for i: int in target.deployed_wing_indices:
		total += (wings[i] as WingData).escort_slots_used()
	for i: int in target.reserve_wing_indices:
		total += (wings[i] as WingData).escort_slots_used()
	return total


# Would wing `w` fit in the free bay / escort budget right now?
static func fits(target: Object, w: WingData) -> bool:
	if w.is_capital():
		return escorts_used(target) + w.escort_slots_used() <= escort_count(target)
	return bays_used(target) + w.bay_slots_used() <= bay_count(target)


static func can_upgrade(target: Object) -> bool:
	var cls: int = int(target.carrier_class)
	if cls == GameManager.CarrierClass.SUPER:
		return false
	return int(target.missions_succeeded) \
		>= GameManager.CARRIER_UPGRADE_MISSIONS * (cls + 1)


# ---------------------------------------------------------------------------
# STRATEGIC — mission designation
# ---------------------------------------------------------------------------

# The candidate set the strategic overlay offers a commander on `side`. The
# generator is a pure function of the (synchronized) war state, so the overlay
# and the apply path regenerate the SAME set; the command carries only the pick
# (target sector + mission type), never a MissionData.
static func mission_candidates(side: int) -> Array[MissionData]:
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		var empty: Array[MissionData] = []
		return empty
	return MissionGenerator.generate_mission_set_for(
		MissionGenerator.context_for_side01(side, sectors), 3)


# Designate the candidate targeting `sector_idx` with `mission_type`. Rejected
# when the war has moved and that candidate is no longer on offer.
static func designate(target: Object, side: int, sector_idx: int,
		mission_type: int) -> bool:
	var pick: MissionData = null
	for m: MissionData in mission_candidates(side):
		if m.target_sector_idx == sector_idx and int(m.mission_type) == mission_type:
			pick = m
			break
	if pick == null:
		return false
	if target == GameManager:
		GameManager.designate_mission(pick)
	else:
		# Remote commanders keep the full MissionData too (§11.9 hazard 1): the
		# pick is a pure function of the synced war state, so every client
		# stores an identical object and any instance can adopt it.
		target.designated_mission = pick
		target.designated_target_idx = pick.target_sector_idx
		target.designated_mission_type = int(pick.mission_type)
	return true


# ---------------------------------------------------------------------------
# LOADOUT — deploy / reserve / standby
# ---------------------------------------------------------------------------

# Move roster wing `wing_idx` to `slot` (SLOT_STANDBY / DEPLOY / RESERVE).
# DEPLOY / RESERVE are budget-gated; a wing that does not fit stays in STANDBY.
static func set_wing_slot(target: Object, wing_idx: int, slot: int) -> bool:
	var wings: Array = target.wings
	if wing_idx < 0 or wing_idx >= wings.size():
		return false
	var w: WingData = wings[wing_idx]
	if not w.is_operational():
		return false
	var deployed: Array = target.deployed_wing_indices
	var reserve: Array = target.reserve_wing_indices
	var was_deployed: bool = deployed.has(wing_idx)
	var was_reserve: bool = reserve.has(wing_idx)
	deployed.erase(wing_idx)
	reserve.erase(wing_idx)
	if slot == SLOT_DEPLOY and fits(target, w):
		deployed.append(wing_idx)
	elif slot == SLOT_RESERVE and fits(target, w):
		reserve.append(wing_idx)
	return was_deployed != deployed.has(wing_idx) \
		or was_reserve != reserve.has(wing_idx)


# ---------------------------------------------------------------------------
# SHOP — wings, frame mods, refits
# ---------------------------------------------------------------------------

# Wing types a faction's shop offers, in WING_COSTS order: the purchasable
# types whose role the faction rosters (specs/factions.md §2 — a missing role
# is a gap). The Federation gets every WING_COSTS key.
static func shop_wing_types(faction: int) -> Array:
	var out: Array = []
	for wtype: int in WING_COSTS:
		if FactionHulls.has_role(faction, wing_type_key(wtype)):
			out.append(wtype)
	return out


# Shop price of a `wtype` wing for a faction: the Federation price in
# WING_COSTS scaled by the hull's cost multiplier. -1 when the faction cannot
# buy it (not a shop item, or a role it does not roster).
static func wing_cost(faction: int, wtype: int) -> int:
	if not WING_COSTS.has(wtype):
		return -1
	var role: String = wing_type_key(wtype)
	if not FactionHulls.has_role(faction, role):
		return -1
	return FactionHulls.cost(faction, role, int(WING_COSTS[wtype]))


# Buy a fresh wing of `wtype`: deduct the price, mint it on the next free bay /
# escort index with a new pilot (or captain), auto-deploy if it fits. The wing
# flies the buyer's faction, and a role that faction lacks cannot be bought —
# this is the gate for every purchase path (the shop UI and any bot).
static func buy_wing(target: Object, wtype: int, pilot_key: int) -> bool:
	var buyer_faction: int = int(target.faction)
	var cost: int = wing_cost(buyer_faction, wtype)
	if cost < 0:
		return false
	var is_cap: bool = WingData.ESCORT_SLOTS.has(wtype)
	var slots: int = WingData.ESCORT_SLOTS.get(wtype, 0) if is_cap \
		else WingData.BAY_SLOTS.get(wtype, 1)
	if int(target.score) < cost:
		return false
	if int(target.carrier_class) < int(WING_MIN_CLASS.get(wtype, 0)):
		return false
	if is_cap:
		if escort_count(target) - escorts_used(target) < slots:
			return false
	elif bay_count(target) - bays_used(target) < slots:
		return false

	target.score = int(target.score) - cost
	var wings: Array = target.wings

	# Next free bay / escort index (independent sequences)
	var used_idx: Dictionary = {}
	for ow: WingData in wings:
		if ow.is_capital() == is_cap:
			var span: int = ow.escort_slots_used() if is_cap else ow.bay_slots_used()
			for b in maxi(span, 1):
				used_idx[ow.bay_index + b] = true
	var idx_cursor := 0
	while used_idx.has(idx_cursor):
		idx_cursor += 1

	var w := WingData.new()
	w.wing_type   = wtype as WingData.WingType
	w.faction     = buyer_faction
	w.bay_index   = idx_cursor
	var fixed: int = WingData.FIXED_CRAFT.get(wtype, 5)
	w.craft_count = fixed
	w.max_craft   = fixed
	w.model_variant = FactionHulls.new_wing_model(buyer_faction, 0)
	w.pilot = _new_pilot(wings, w.is_capital(), pilot_key)
	wings.append(w)

	# Auto-deploy if budget allows
	if fits(target, w):
		(target.deployed_wing_indices as Array).append(wings.size() - 1)
	print("[Loadout] Bought %s wing for %d pts." % [w.type_label(), cost])
	return true


# Buy frame mod `mod_id` into the commander's owned pool.
static func buy_mod(target: Object, mod_id: String) -> bool:
	if not Weapons.MOD_DEFS.has(mod_id):
		return false
	var owned: Array = target.owned_mods
	if owned.has(mod_id):
		return false
	var cost: int = armory_price(target,
		int((Weapons.MOD_DEFS[mod_id] as Dictionary).get("cost", 0)))
	if int(target.score) < cost:
		return false
	target.score = int(target.score) - cost
	owned.append(mod_id)
	print("[Shop] Bought mod %s for %d pts." % [mod_id, cost])
	return true


# Price of refit `kind` on wing `w`, or -1 when the refit does not apply (craft
# already full, model already current, pilot seat filled).
static func refit_cost(w: WingData, kind: String) -> int:
	match kind:
		REFIT_REFILL:
			if w.craft_count < w.max_craft:
				return FactionHulls.cost(w.faction, w.role_key(), COST_REFILL_PER_CRAFT) \
					* (w.max_craft - w.craft_count)
		REFIT_MODEL:
			if w.model_variant > 0:
				return COST_MODEL_OUT_TO_CUR if w.model_variant == 1 \
					else COST_MODEL_OBS_TO_OUT
		REFIT_PILOT:
			if w.pilot == null:
				return COST_CAPTAIN_REPLACE if w.is_capital() else COST_PILOT_REPLACE
	return -1


# Every refit on offer to `target` right now, in a fixed order: by roster
# index, then REFIT_KINDS order within a wing. One entry per (wing, kind) the
# wing can actually take — i.e. exactly the (wing, kind) pairs refit_cost
# prices, which is the same gate `refit` itself applies.
#
# This IS the availability rule (RefactorPlan 5.2). The shop used to re-derive
# it — `craft_count < max_craft`, `model_variant > 0`, `pilot == null` — in
# parallel with refit_cost's own match, so a change to one (a faction that
# refills differently, a new refit kind) silently left the other listing rows
# the apply path refuses, or hiding rows it would accept. Deriving the list
# FROM the price keeps the two in step by construction: a kind is offered iff
# it is priced.
#
# Affordability is deliberately NOT filtered here: the shop lists refits the
# commander cannot yet pay for, greyed out with the price, and `refit` is the
# one that rejects the spend. Entries carry {wing_idx, kind, cost}; the label
# is the caller's, since it is presentation (ShopPanel._refit_label).
static func available_refits(target: Object) -> Array:
	var out: Array = []
	var wings: Array = target.wings
	for i in wings.size():
		var w: WingData = wings[i]
		for kind: String in REFIT_KINDS:
			var cost: int = refit_cost(w, kind)
			if cost < 0:
				continue
			out.append({"wing_idx": i, "kind": kind, "cost": cost})
	return out


static func refit(target: Object, wing_idx: int, kind: String, pilot_key: int) -> bool:
	var wings: Array = target.wings
	if wing_idx < 0 or wing_idx >= wings.size():
		return false
	var w: WingData = wings[wing_idx]
	var cost: int = refit_cost(w, kind)
	if cost < 0 or int(target.score) < cost:
		return false
	target.score = int(target.score) - cost
	match kind:
		REFIT_REFILL:
			w.craft_count = w.max_craft
		REFIT_MODEL:
			w.model_variant = maxi(0, w.model_variant - 1)
		REFIT_PILOT:
			w.pilot = _new_pilot(wings, w.is_capital(), pilot_key)
	return true


# A fresh pilot / captain whose name and callsign are unique within `wings`.
# Seeded from a SimRandom key, never randomize(): pilot skill is gameplay state.
static func _new_pilot(wings: Array, is_captain: bool, key: int) -> PilotData:
	var used_names: Dictionary = {}
	var used_cs: Dictionary = {}
	for ow: WingData in wings:
		if ow.pilot:
			used_names[ow.pilot.pilot_name] = true
			used_cs[ow.pilot.callsign]      = true
	var rng := RandomNumberGenerator.new()
	rng.seed = key
	return GameManager._new_pilot(rng, used_names, used_cs, is_captain)


# ---------------------------------------------------------------------------
# ARMORY — hardpoint variants, frame mods, pilot perks on one wing
# ---------------------------------------------------------------------------

static func wing_type_key(wt: int) -> String:
	match wt:
		WingData.WingType.SCOUT:         return "SCOUT"
		WingData.WingType.FIGHTER:       return "FIGHTER"
		WingData.WingType.HEAVY_FIGHTER: return "HEAVY_FIGHTER"
		WingData.WingType.BOMBER:        return "BOMBER"
		WingData.WingType.GUNSHIP:       return "GUNSHIP"
		WingData.WingType.SHUTTLE:       return "SHUTTLE"
		WingData.WingType.RECON:         return "RECON"
		WingData.WingType.FRIGATE:       return "FRIGATE"
		WingData.WingType.DESTROYER:     return "DESTROYER"
		WingData.WingType.CRUISER:       return "CRUISER"
	return ""


static func slot_classes(w: WingData) -> Array:
	return FactionHulls.slot_classes(w.faction, wing_type_key(w.wing_type))


static func stock_variant_id(slot_class: String) -> String:
	var variants: Array = Weapons.WEAPON_VARIANTS.get(slot_class, [])
	if variants.is_empty():
		return ""
	return String((variants[0] as Dictionary)["id"])


static func find_variant(slot_class: String, vid: String) -> Dictionary:
	var variants: Array = Weapons.WEAPON_VARIANTS.get(slot_class, [])
	for v in variants:
		if String((v as Dictionary)["id"]) == vid:
			return v
	return {}


static func is_variant_owned(target: Object, slot_class: String, vid: String) -> bool:
	var arr: Array = (target.owned_variants as Dictionary).get(slot_class, [])
	return arr.has(vid)


# What commander `target` pays for an armory item (weapon variant or frame mod)
# listed at `base_cost`: its faction may scale armory prices.
static func armory_price(target: Object, base_cost: int) -> int:
	return FactionHulls.armory_cost(int(target.faction), base_cost)


# Unlock cost of a hardpoint choice list: the sum of unique unowned, non-stock
# variants it references (variants unlock once per (slot_class, id)).
static func armory_cost(target: Object, classes: Array, choices: Array) -> int:
	var total := 0
	var seen: Dictionary = {}   # "<class>|<vid>" -> true (dedup across slots)
	for i in classes.size():
		var slot_class: String = classes[i]
		var pending: String = String(choices[i]) if i < choices.size() else ""
		if pending == "" or pending == stock_variant_id(slot_class):
			continue
		if is_variant_owned(target, slot_class, pending):
			continue
		var key := slot_class + "|" + pending
		if seen.has(key):
			continue
		seen[key] = true
		total += armory_price(target,
			int(find_variant(slot_class, pending).get("cost", 0)))
	return total


# ── Armory validation ───────────────────────────────────────────────────────
#
# The screen gates its own rows: a variant is only offered on a hardpoint that
# mounts its class, a perk only on a pilot of the right catalog, rank and slot
# count. ARMORY_APPLY crosses the wire, so a payload that never went through
# that screen — a remote peer, a bot, a replay, a stale overlay — would walk
# straight past those gates. They are therefore re-checked here, like every
# other cost and eligibility rule in this module.
#
# Each check is a pure function of (payload, target state): no RNG, no
# local-only read, no iteration-order dependence — every client reaches the
# same verdict from the same command on the same tick.

# The perk catalog a wing draws from: capitals pick captain perks, everyone
# else pilot perks (the same split LoadoutScreen's perk panel lists).
static func perk_catalog(w: WingData) -> Dictionary:
	return Weapons.CAPITAL_PERK_DEFS if w.is_capital() else Weapons.PERK_DEFS


# Is `perks` a legal perk list for wing `w`? Every id must be in the wing's own
# catalog, listed once, and within the pilot's rank; the list must fit the
# pilot's perk_slots(). An id the catalog does not know is REJECTED, not
# dropped: filtering it would commit a perk list that differs from the one the
# sender saw (and persist that difference into the save), where a rejection
# costs the sender nothing it was entitled to and is reached identically on
# every peer.
# Frame mods a payload may equip: at most MAX_MOD_SLOTS, every id real, every id
# already purchased, no duplicates.
#
# Same class of hole as perks_valid: the ownership gate lived ONLY in
# LoadoutScreen (`elif owned and ...`), while ARMORY_APPLY crosses the wire in a
# campaign match — so a payload that never went through the screen could equip
# two unpurchased mods for free. docs/wings-overview.md states the rule.
static func mods_valid(target: Object, mods: Array) -> bool:
	if mods.size() > WingData.MAX_MOD_SLOTS:
		return false
	var owned: Array = target.owned_mods
	var seen: Dictionary = {}
	for m in mods:
		var mid: String = String(m)
		if not Weapons.MOD_DEFS.has(mid):
			return false
		if not owned.has(mid):
			return false
		if seen.has(mid):
			return false
		seen[mid] = true
	return true


static func perks_valid(w: WingData, perks: Array) -> bool:
	var pilot: PilotData = w.pilot
	if pilot == null:
		return perks.is_empty()        # no seat to equip them in
	if perks.size() > pilot.perk_slots():
		return false
	var catalog: Dictionary = perk_catalog(w)
	var seen: Dictionary = {}
	for p in perks:
		var pid: String = String(p)
		if seen.has(pid) or not catalog.has(pid):
			return false
		seen[pid] = true
		if pilot.skill_level < int((catalog[pid] as Dictionary).get("rank_req", 1)):
			return false
	return true


# Perk picks `perks` costs `pilot`: one per perk the pilot does not already
# hold. Removing a perk never refunds a pick, so swapping one perk for another
# costs one — the same verdict the screen's click gate reaches, which refuses
# to add any perk, a swap included, once picks_left has run out.
static func perk_picks_used(pilot: PilotData, perks: Array) -> int:
	if pilot == null:
		return 0
	var held: Dictionary = {}
	for p in pilot.perks:
		held[String(p)] = true
	var used := 0
	for p in perks:
		if not held.has(String(p)):
			used += 1
	return used


# Is every hardpoint choice a variant of the class that hardpoint mounts? ""
# and the slot's stock id mean "nothing to unlock" and are always legal; a
# shorter list than the hull has mounts leaves the rest stock. A foreign id —
# one belonging to another slot class, or to none — would price at 0 because
# find_variant misses, equip an id the sim cannot resolve on that mount, and
# leave a junk row in owned_variants, so it is rejected here.
static func choices_valid(w: WingData, choices: Array) -> bool:
	var classes: Array = slot_classes(w)
	if choices.size() > classes.size():
		return false                   # more choices than the hull has mounts
	for i in choices.size():
		var slot_class: String = classes[i]
		var vid: String = String(choices[i])
		if vid == "" or vid == stock_variant_id(slot_class):
			continue
		if find_variant(slot_class, vid).is_empty():
			return false
	return true


# Commit an armory edit to roster wing `wing_idx`. `payload` carries the full
# new state: {"choices": Array[String], "mods": Array[String], "perks":
# Array[String]}. Unlocks newly-bought variants, then equips. Perk picks spent
# are the perks the pilot did not already hold (removing one never refunds).
#
# Atomic: every gate is checked BEFORE the first write, so a rejected command
# leaves the score, the ownership pool and the wing exactly as it found them.
static func armory_apply(target: Object, wing_idx: int, payload: Dictionary) -> bool:
	var wings: Array = target.wings
	if wing_idx < 0 or wing_idx >= wings.size():
		return false
	var w: WingData = wings[wing_idx]
	var choices: Array = _string_array(payload.get("choices", []))
	var mods: Array = _string_array(payload.get("mods", []))
	var perks: Array = _string_array(payload.get("perks", []))

	# ── Validate — nothing below mutates until every gate has passed ────
	if not mods_valid(target, mods):
		return false
	if not choices_valid(w, choices):
		return false
	if not perks_valid(w, perks):
		return false
	var picks_used: int = perk_picks_used(w.pilot, perks)
	if w.pilot != null and picks_used > int(w.pilot.perk_picks_available):
		return false
	var classes: Array = slot_classes(w)
	var cost: int = armory_cost(target, classes, choices)
	if int(target.score) < cost:
		return false

	# ── Commit ─────────────────────────────────────────────────────────
	target.score = int(target.score) - cost
	var owned_variants: Dictionary = target.owned_variants
	for i in classes.size():
		var slot_class: String = classes[i]
		var vid: String = String(choices[i]) if i < choices.size() else ""
		if vid == "" or vid == stock_variant_id(slot_class):
			continue
		var arr: Array = owned_variants.get(slot_class, [])
		if not arr.has(vid):
			arr.append(vid)
			owned_variants[slot_class] = arr
	w.weapon_choices = choices
	w.mods           = mods
	if w.pilot:
		w.pilot.perks = perks
		w.pilot.perk_picks_available = maxi(0,
			w.pilot.perk_picks_available - picks_used)
	print("[Armory] Applied loadout to wing %d (cost %d)" % [wing_idx, cost])
	return true


# Fresh untyped Array of Strings from a wire value (an Array, possibly typed or
# a PackedStringArray after transport). Never aliases the caller's array.
static func _string_array(v: Variant) -> Array:
	var out: Array = []
	if v is Array or v is PackedStringArray:
		for s in v:
			out.append(String(s))
	return out


# ---------------------------------------------------------------------------
# UPGRADE — carrier class
# ---------------------------------------------------------------------------

static func upgrade_carrier(target: Object) -> bool:
	if not can_upgrade(target):
		return false
	if target == GameManager:
		GameManager.upgrade_carrier()
	else:
		target.carrier_class = int(target.carrier_class) + 1
	return true
