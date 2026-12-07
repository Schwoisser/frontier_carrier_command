extends Node

# ── Strategic round conductor (multi-commander campaign — M3) ─────────────────
#
# Owns the "strategic round": the single deterministic pass that advances the
# campaign one step. A round is triggered by the human's jump (the metronome —
# GameManager.tick_war_for_jump) and does, in order:
#
#   1. Each NON-co-located bot commander takes ONE strategic action (decide a
#      mission + plan a route, advance one sector along its route, or — on
#      arrival — resolve its mission abstractly via AbstractCombat, writing the
#      result through WarStateManager's kill/flip hooks).
#   2. Rebuild WarStateManager.occupied_sectors from every commander's position
#      (so the global production/flip pass skips live sectors).
#   3. Advance the war exactly once (n ticks) via WarStateManager.advance_war.
#
# A bot co-located with a human is NOT resolved abstractly — it joins that
# human's tactical battle instead (M3.7 co-location handoff). A bot co-located
# only with other bots still resolves abstractly (no human ever sees it).
#
# DETERMINISM (MP lockstep): every decision is a pure function of synchronized
# state. Bots are iterated in commander_id order; all randomness flows through
# SimRandom keyed on (match_seed, war_tick_count, sector_idx, commander_id).
# No wall-clock, no per-client render state. Saving / position mirroring is the
# CALLER's responsibility (tick_war_for_jump) so existing save-ordering holds.

const BotCommanderScript = preload("res://scripts/net/BotCommander.gd")
const AbstractCombatScript = preload("res://scripts/net/AbstractCombat.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const BattleSpecScript = preload("res://scripts/net/BattleSpec.gd")

# Real-time strategic clock: the whole campaign advances inside the SAME
# deterministic lockstep sim as tactical combat. Every STRATEGIC_TICK_INTERVAL
# sim ticks (SIM_DT = 1/30 → ~20 s), SectorSimDriver.sim_step_once calls
# advance_strategic_round(1, "realtime") once, after every live sector has
# stepped: bots take one action and the war
# produces / migrates / flips. Tick-COUNTED (the driver's global tick), so it is
# identical on every lockstep client — no wall-clock, no per-client drift.
# TUNABLE — pacing wants live verification (bots move one sector per interval;
# the war produces one tick per interval).
const STRATEGIC_TICK_INTERVAL: int = 600

var _bot: BotCommander


func _ready() -> void:
	_bot = BotCommanderScript.new()


# Advance the campaign one strategic round: bots act once, then the war ticks
# `n` times for `reason`. Does NOT save or move the human (the caller owns that).
func advance_strategic_round(n: int = 1, reason: String = "") -> void:
	_run_bot_actions()
	WarStateManager.set_occupied_sectors(_all_commander_sectors())
	WarStateManager.advance_war(n, reason)


# ── Bot action pass ─────────────────────────────────────────────────────────
func _run_bot_actions() -> void:
	if _bot == null:
		_bot = BotCommanderScript.new()
	var bots := _sorted_bots()
	if bots.is_empty():
		return
	var human_sectors := _human_occupied_sectors()
	for ps in bots:
		# A bot sharing a sector with a human fights in that human's tactical
		# battle (handled by the co-location handoff), not abstractly here.
		if human_sectors.has(int(ps.current_sector_idx)):
			continue
		_bot_shop(ps)
		if _bot.at_target(ps):
			_resolve_bot_abstract(ps)
		elif _has_route(ps):
			_bot.advance_travel(ps)
		else:
			_bot.decide(ps)


# A bot in a sector its own side holds visits the shop (a human's SHOP opens
# only at a friendly base): it spends its score on its faction's wings through
# CampaignCommands.buy_wing. Keyed on synchronized state only.
func _bot_shop(ps) -> void:
	var idx: int = int(ps.current_sector_idx)
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return
	var own: int = SectorData.SectorControl.ENEMY if int(ps.side) == 1 \
		else SectorData.SectorControl.FRIENDLY
	if int((WarStateManager.sectors[idx] as SectorData).control) != own:
		return
	_bot.shop(ps, SimRand.mix([_match_seed(), int(WarStateManager.war_tick_count),
		idx, int(ps.commander_id)]))


# Resolve a bot's mission at its target sector with no human present — abstract
# Lanchester exchange, written through the shared war-state hooks so the result
# is interchangeable with a tactical battle's.
func _resolve_bot_abstract(ps) -> void:
	var sector_idx: int = int(ps.current_sector_idx)
	if sector_idx < 0 or sector_idx >= WarStateManager.sectors.size():
		_bot.clear_plan(ps)
		return
	var atk_side: int = int(ps.side)            # 0 friendly / 1 enemy (team-aligned)
	var ctx = MissionGenerator.context_for_side01(atk_side, WarStateManager.sectors)
	var key: int = SimRand.mix([
		_match_seed(), int(WarStateManager.war_tick_count),
		sector_idx, int(ps.commander_id),
	])
	var res: Dictionary = AbstractCombatScript.resolve(ctx, sector_idx, ps, key)

	# Write casualties through the side-aware hook (eval_flip deferred to one
	# evaluate_flip_now, since the sector is exempt during the global pass).
	var foe_side: int = 1 - atk_side
	WarStateManager.apply_kills(sector_idx, foe_side, res.get("foe_killed_by_class", {}), false)
	WarStateManager.apply_kills(sector_idx, atk_side, res.get("own_killed_by_class", {}), false)
	WarStateManager.evaluate_flip_now(sector_idx)

	# Attrition on the bot's own carrier + air group.
	ps.carrier_hull_pct = float(res.get("attacker_hull_after", ps.carrier_hull_pct))
	_apply_wing_attrition(ps, float(res.get("wing_attrition", 0.0)))

	_bot.clear_plan(ps)


# Thin the bot's wings by the attrition fraction (round to whole craft, floored
# at zero). Mirrors how a tactical battle would consume craft.
func _apply_wing_attrition(ps, frac: float) -> void:
	if frac <= 0.0:
		return
	var wings = ps.get("wings")
	if wings == null:
		return
	for w in wings:
		if w == null:
			continue
		var have: int = int(w.craft_count)
		if have <= 0:
			continue
		var lost: int = int(round(float(have) * frac))
		w.craft_count = maxi(0, have - lost)


# ── Co-location (M3 detection; handoff wired in M3.7) ─────────────────────────
# Commanders sharing `idx` when it holds ≥2 commanders AND ≥1 human — the set
# that should converge into one shared tactical battle. Empty otherwise.
func co_located_battle_for(idx: int) -> Array:
	var here: Array = GameManager.commanders_in_sector(idx)
	if here.size() < 2:
		return []
	var has_human := false
	for ps in here:
		if not bool(ps.is_bot):
			has_human = true
			break
	return here if has_human else []


# Build the BattleSpec for a co-located shared battle at `idx`, or null when the
# sector does not hold a human-plus-commander cluster. The tactical layer
# (TacticalView.begin_battle) consumes this to spawn one carrier per commander on
# two teams; on end it returns a BattleResult to GameManager.apply_battle_result.
# Pure read of synchronized state — safe to call on every client.
func build_battle_spec(idx: int):
	return _spec_for(idx, co_located_battle_for(idx))


# Build the BattleSpec for EVERY commander in `idx`, with no co-location rule —
# a lone human, or two allies, included. Sector transitions (§11.4) use it to
# seed a freshly spawned live-sector instance and to admit a traveller, which
# must spawn even where no battle starts. Null only for an empty or invalid
# sector. Pure read of synchronized state.
func build_sector_spec(idx: int):
	return _spec_for(idx, GameManager.commanders_in_sector(idx))


func _spec_for(idx: int, here: Array):
	if here.is_empty():
		return null
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return null
	var spec = BattleSpecScript.new()
	spec.sector_idx = idx
	spec.match_seed = _match_seed()
	for ps in here:
		var cs = BattleSpecScript.CommanderSpec.new()
		cs.owner_id = int(ps.peer_id)            # TUnit.owner_peer_id / command authority
		cs.team = int(ps.side)                   # 0 friendly side / 1 enemy side
		cs.is_bot = bool(ps.is_bot)
		cs.is_local_human = (not bool(ps.is_bot)) and int(ps.peer_id) == int(GameManager.local_peer_id)
		cs.display_name = String(ps.display_name)
		cs.faction = int(ps.faction)
		cs.carrier_class = int(ps.carrier_class)
		cs.carrier_hull_pct = float(ps.carrier_hull_pct)
		cs.wings = ps.wings
		cs.deployed_wing_indices = ps.deployed_wing_indices
		cs.reserve_wing_indices = ps.reserve_wing_indices
		cs.owned_mods = ps.owned_mods
		cs.owned_variants = ps.owned_variants
		cs.fuel = float(ps.fuel)
		cs.rockets = float(ps.rockets)
		cs.torpedoes = float(ps.torpedoes)
		cs.munitions = float(ps.munitions)
		cs.objective = {
			"target": int(ps.designated_target_idx),
			"type": int(ps.designated_mission_type),
		}
		spec.commanders.append(cs)
	# NPC garrison fleets present in the sector (feral, non-commander).
	var s: SectorData = WarStateManager.sectors[idx]
	var ff = BattleSpecScript.FleetSpec.new()
	ff.team = 0; ff.composition = s.friendly_fleet.duplicate(); ff.anchor = idx
	var ef = BattleSpecScript.FleetSpec.new()
	ef.team = 1; ef.composition = s.enemy_fleet.duplicate(); ef.anchor = idx
	ff.faction = WarStateManager.side_faction(0)
	ef.faction = WarStateManager.side_faction(1)
	spec.npc_fleets = [ff, ef]
	return spec


# ── Strategic state hash (MP desync detection — M6) ──────────────────────────
# A deterministic fold over the canonical strategic state — sector control +
# fleet dicts, then every commander's side/position/designation in commander_id
# order. Exchanged at round boundaries alongside the tactical compute_state_hash
# so strategic desync (which the tactical unit hash never sees) is caught early.
# Pure function of synchronized state — identical on all lockstep clients.
func compute_strategic_hash() -> int:
	var h: int = 1469598103934665603   # FNV-ish seed; mixing is order-sensitive
	for i in WarStateManager.sectors.size():
		var s: SectorData = WarStateManager.sectors[i]
		h = _mix_int(h, i)
		h = _mix_int(h, int(s.control))
		for cls in ["frigates", "destroyers", "cruisers", "support_carriers", "carriers"]:
			h = _mix_int(h, int(s.enemy_fleet.get(cls, 0)))
			h = _mix_int(h, int(s.friendly_fleet.get(cls, 0)))
	# Commanders in stable id order so the fold is client-independent.
	var ids: Array = []
	for ps in GameManager.commanders():
		ids.append(int(ps.commander_id))
	ids.sort()
	for cid in ids:
		for ps in GameManager.commanders():
			if int(ps.commander_id) != cid:
				continue
			h = _mix_int(h, cid)
			h = _mix_int(h, int(ps.side))
			h = _mix_int(h, int(ps.current_sector_idx))
			h = _mix_int(h, int(ps.designated_target_idx))
			break
	return h


func _mix_int(h: int, v: int) -> int:
	# 64-bit FNV-1a style step; GDScript ints are 64-bit and wrap deterministically.
	return (h ^ v) * 1099511628211


# ── Helpers ───────────────────────────────────────────────────────────────────
func _sorted_bots() -> Array:
	var bots: Array = []
	for ps in GameManager.commanders():
		if bool(ps.is_bot):
			bots.append(ps)
	bots.sort_custom(func(a, b): return int(a.commander_id) < int(b.commander_id))
	return bots


func _human_occupied_sectors() -> Dictionary:
	var out: Dictionary = {}
	for ps in GameManager.commanders():
		if not bool(ps.is_bot):
			out[int(ps.current_sector_idx)] = true
	return out


func _all_commander_sectors() -> Array:
	var out: Array = []
	for ps in GameManager.commanders():
		if int(ps.current_sector_idx) >= 0:
			out.append(int(ps.current_sector_idx))
	return out


func _has_route(ps) -> bool:
	var sc = ps.get("ai_scratch")
	if sc is Dictionary:
		var r = sc.get("route", [])
		return r is Array and r.size() > 0
	return false


func _match_seed() -> int:
	var ms: int = int(NetManager.match_seed)
	if ms != 0:
		return ms
	return int(WarStateManager.campaign_seed)
