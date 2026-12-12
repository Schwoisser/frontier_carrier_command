extends Node

# Fleet migration rules — pure/static, see scripts/sim/FleetMigration.gd.
# Preloaded under a distinct const name so the global class_name is not
# shadowed (conventions.md § Naming).
const FleetMigrationRules = preload("res://scripts/sim/FleetMigration.gd")

# Signals
signal sector_control_changed(sector_idx: int, new_control: int)
signal hq_lost()
# Emitted after a batch of ticks advanced via advance_war(); carries the count
# and a reason tag ("jump" / "drydock" / "periodic") so the HUD can surface it.
signal war_advanced(count: int, reason: String)

# War state
var sectors: Array = []          # Array[SectorData]
var supply_tier: int = 4         # 1–4, derived from sectors held
var war_tick_count: int = 0
var campaign_seed: int = 0
# Factions.Id per side [friendly, enemy] — which faction each side's NPC fleets
# fly. Synced (set at campaign boot from the seats). specs/factions.md §3.
var side_factions: Array = [0, 0]
var campaign_size: int = 30      # number of sectors

# Carrier's current sector — mirror of GameManager.current_sector_idx, set on
# jump-in. Used only to exempt the occupied sector from global production / flip
# evaluation while the player is fighting in it. -1 = unset (no exemption).
var current_sector_idx: int = -1

# Every sector occupied by a commander (human OR bot, either side) this round.
# Multi-commander generalization of the single current_sector_idx exemption: a
# sector with an active commander is "live" — its fate is decided by that
# commander's mission/abstract resolution, not the global pressure pass, so it is
# skipped by _produce_fleets / _resolve_pressure. Rebuilt each strategic round by
# StrategicConductor from GameManager.commanders(). Runtime-only; not persisted
# (rebuilt on load from commander positions). Keyed sector_idx -> true.
var occupied_sectors: Dictionary = {}

# In-flight jump record — stamped by TacticalView._begin_jump just before the
# sector load so the destination can place the carrier at the reciprocal jump

# Periodic war-tick timer (optional; OFF by default). When enabled, TacticalView
# accrues elapsed seconds in _process and fires advance_war(1, "periodic") each
# interval. periodic_tick_elapsed is the running accumulator (persisted).
var periodic_tick_enabled: bool = false
var periodic_tick_interval: float = 360.0
var periodic_tick_elapsed: float = 0.0

# Logistics nudge — accumulated by ESCORT_RESUPPLY success via
# apply_resupply_credit(N). Decays by SUPPLY_CREDIT_DECAY each war tick (clamped
# to >= 0) and lifts the supply tier by one bracket while > 0. Persisted in saves.
var supply_credit: float = 0.0
const SUPPLY_CREDIT_PER_DELIVERY := 0.5
const SUPPLY_CREDIT_DECAY := 1.0

# Per-sector intel reveal counter — sector_idx → remaining war ticks of fresh
# intel. Set by SWEEP full-clear and any future intel-reward mission via
# apply_intel_reveal(); decremented at the end of each war tick. Persisted.
var intel_reveal: Dictionary = {}

# ── Migration formations (M5 — legibility layer over fleet migration) ────────
# Pure bookkeeping over the transfers FleetMigration already performs — does
# NOT change migration logic, only observes it. Two structures:
#
#   migration_events — the CURRENT tick's per-edge formations. Cleared at the
#     top of every tick, repopulated as transfers happen. Each entry is a dict
#     {from, to, side, frigates, capitals, size_class}. side: 0 friendly /
#     1 enemy (matches the team convention used elsewhere). size_class:
#       1 SMALL  — a single frigate this tick, no sustained flow
#       2 MEDIUM — a frigate + a capital this tick, OR sustained light flow
#       3 LARGE  — sustained / heavy flow along the edge (see _migration_flow)
#
#   _migration_flow — a decaying per-edge volume accumulator (keyed by
#     Vector2i(from, to)) that lets a single edge read as a LARGE task force
#     once it has carried sustained traffic over several ticks, rather than
#     flickering small/medium frame to frame. Runtime-only, not saved.
#
# Both are RUNTIME-ONLY — never persisted (SaveManager does not touch them) and
# deterministic by construction (a pure function of the migration that already
# happens). migration_events is read by WarMapDisplay / StrategicOverlay.
#
# This autoload OWNS these two containers and their lifecycle (cleared here on
# start_campaign / at the top of each tick); scripts/sim/FleetMigration.gd owns
# the RULES that fill them and is handed both as parameters. The migration
# tuning constants live there, not here.
var migration_events: Array = []
var _migration_flow: Dictionary = {}    # Vector2i(from,to) -> {vol: float, side: int}

# Thresholds for sector control flip
const FLIP_RATIO := 1.8          # attacker needs this multiple of strength to flip

# Production cost per ship class (production points spent at the sector tick).
const PRODUCTION_COSTS := {
	"frigates":         1,
	"destroyers":       2,
	"cruisers":         4,
	"support_carriers": 5,
	"carriers":         8,
}
# Cheapest-first order — used by _produce_for_sector.
const PRODUCTION_ORDER: Array = [
	"frigates", "destroyers", "cruisers", "support_carriers", "carriers"
]



# Faction of a side's NPC fleets (garrisons, mission fleets, allied capitals,
# enemy carriers and their hangar wings). Federation for anything out of range,
# so an old save or a half-initialised test never crashes a spawn.
func side_faction(side: int) -> int:
	if side < 0 or side >= side_factions.size():
		return 0
	return int(side_factions[side])

func start_campaign(size: int, seed_val: int) -> void:
	campaign_size = size
	campaign_seed = seed_val
	sectors = SectorMapGenerator.generate(size, seed_val)
	side_factions = [0, 0]
	war_tick_count = 0   # a fresh campaign always starts at tick 0 (determinism: bot/SimRandom keys fold on it)
	supply_credit = 0.0
	intel_reveal.clear()
	migration_events.clear()
	_migration_flow.clear()
	occupied_sectors.clear()
	_recompute_supply_tier()
	print("[WarState] Campaign started — %d sectors, seed %d, supply tier %d"
		  % [sectors.size(), seed_val, supply_tier])


func tick(times: int = 1) -> void:
	for _t in times:
		war_tick_count += 1
		# Reset the per-tick formation log before production/migration so it only
		# ever reflects this tick's transfers (M5 legibility layer).
		migration_events.clear()
		_produce_fleets()
		_migrate_to_front()
		_resolve_pressure()
		# Decay supply_credit once per tick before re-deriving the tier so the
		# nudge ages out cleanly (clamped to >= 0).
		supply_credit = maxf(0.0, supply_credit - SUPPLY_CREDIT_DECAY)
		_recompute_supply_tier()
		_check_hq()
		_decay_intel_reveal()
		print("[WarState] Tick %d — supply tier %d — friendly: %d / contested: %d / enemy: %d"
			  % [war_tick_count, supply_tier,
				 _count_control(SectorData.SectorControl.FRIENDLY),
				 _count_control(SectorData.SectorControl.CONTESTED),
				 _count_control(SectorData.SectorControl.ENEMY)])


# Single sanctioned entry point for advancing the war. Every trigger — jump,
# drydock repair, periodic timer — routes through here so reasons can be logged
# and surfaced to the HUD via the war_advanced signal.
func advance_war(n: int, reason: String = "") -> void:
	if n < 1:
		return
	tick(n)
	war_advanced.emit(n, reason)


# Drydock repair → war ticks. Repairing the carrier advances the war in
# proportion to hull restored, capped at the same worst-case (7) the old
# hull-damage cliff charged. Repairing nothing costs nothing.
const REPAIR_HULL_PER_TICK := 0.15
func ticks_for_repair(hull_before: float, hull_after: float) -> int:
	var delta := hull_after - hull_before
	if delta <= 0.0:
		return 0
	# Subtract a tiny epsilon before ceil so repairing an exact multiple of
	# REPAIR_HULL_PER_TICK (e.g. 0.15) isn't over-charged a tick by float error.
	return clampi(ceili(delta / REPAIR_HULL_PER_TICK - 0.0001), 1, 7)


# Declare which sector the carrier currently occupies (mirror of
# GameManager.current_sector_idx). Used by _is_exempt during a war tick.
func set_current_sector(idx: int) -> void:
	current_sector_idx = idx


# Index of the HQ sector (single source of truth for the friendly anchor).
# Falls back to 0 if no sector is flagged is_hq.
func hq_index() -> int:
	for i in sectors.size():
		if sectors[i].is_hq:
			return i
	return 0


# Index of the enemy-origin sector (single source of truth for the enemy anchor;
# mirror of hq_index). Used to place enemy-side commanders at campaign start.
# Falls back to the last sector if none is flagged is_enemy_origin.
func enemy_origin_index() -> int:
	for i in sectors.size():
		if sectors[i].is_enemy_origin:
			return i
	return maxi(0, sectors.size() - 1)


# The sector the carrier occupies is exempt from global production and flip
# evaluation during a war tick — the ground the player is fighting on stays
# stable underfoot. Mission-casualty hooks (apply_mission_kills / losses) still
# call _evaluate_flip on it directly, so it can still flip mid-fight from combat.
#
# In a networked match only the synchronized occupied set counts:
# current_sector_idx mirrors the LOCAL commander, so it differs per client, and
# a war advance between strategic rounds (a DRYDOCK_REPAIR command) would exempt
# a different sector on each one.
func _is_exempt(idx: int) -> bool:
	if NetManager.is_active():
		return occupied_sectors.has(idx)
	return idx == current_sector_idx or occupied_sectors.has(idx)


# Declare the full set of commander-occupied sectors for this war tick (multi-
# commander exemption). Called by StrategicConductor at the top of a strategic
# round from GameManager.commanders(). Pass an Array of sector indices.
func set_occupied_sectors(idxs: Array) -> void:
	occupied_sectors.clear()
	for i in idxs:
		if int(i) >= 0:
			occupied_sectors[int(i)] = true


# Apply mission kill totals to the sector's enemy_fleet, floored at zero.
# Streamed during play via TacticalView._flush_pending_kills (and at the jump
# boundary via GameManager.tick_war_for_jump).
# eval_flip=false records casualties to the roster but defers the flip eval —
# used by flip-suppressed missions (DEFEND/RELIEVE/BATTLE/STRIKE/CARRIER_STRIKE)
# so the actively-fought sector can't flip mid-fight; the caller runs one
# _evaluate_flip at mission resolution / abandon instead.
# Side-aware kill primitive (multi-commander — M3). `side` is team-aligned
# (0 == FRIENDLY fleet, 1 == ENEMY fleet — the PlayerState.side convention), so
# either side's losses route through one funnel. The legacy apply_mission_kills
# (enemy losses) and apply_friendly_losses (friendly losses) are thin wrappers,
# preserving every existing call site. Abstract bot resolution and co-located
# BattleResult both feed this so abstract and tactical outcomes are uniform.
func apply_kills(sector_idx: int, side: int, killed: Dictionary, eval_flip: bool = true) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size():
		return
	var s: SectorData = sectors[sector_idx]
	var fleet: Dictionary = s.enemy_fleet if side == 1 else s.friendly_fleet
	for k: String in killed:
		var have: int = int(fleet.get(k, 0))
		var lost: int = int(killed[k])
		fleet[k] = maxi(0, have - lost)
	s.recompute_strength()
	if eval_flip:
		_evaluate_flip(sector_idx)


# Apply mission kill totals to the sector's enemy_fleet (== apply_kills side 1).
# Streamed during play via TacticalView._flush_pending_kills (and at the jump
# boundary via GameManager.tick_war_for_jump).
# eval_flip=false records casualties to the roster but defers the flip eval —
# used by flip-suppressed missions (DEFEND/RELIEVE/BATTLE/STRIKE/CARRIER_STRIKE)
# so the actively-fought sector can't flip mid-fight; the caller runs one
# _evaluate_flip at mission resolution / abandon instead.
func apply_mission_kills(sector_idx: int, killed: Dictionary, eval_flip: bool = true) -> void:
	apply_kills(sector_idx, 1, killed, eval_flip)


# Apply friendly NPC capital losses (from BATTLE missions) to the sector's
# friendly_fleet (== apply_kills side 0). Mirror of apply_mission_kills.
func apply_friendly_losses(sector_idx: int, killed: Dictionary, eval_flip: bool = true) -> void:
	apply_kills(sector_idx, 0, killed, eval_flip)


# Run a flip evaluation on a sector on demand — used by flip-suppressed missions
# to settle the occupied sector's control once, at resolution/abandon, after the
# casualty ledger has been applied with eval_flip=false during the fight.
func evaluate_flip_now(sector_idx: int) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size():
		return
	_evaluate_flip(sector_idx)


# Mark a sector as scanned — called by TacticalView on RECON success so the
# player can read its enemy_fleet roster on the war map. Sticky once set.
func mark_scanned(sector_idx: int) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size():
		return
	sectors[sector_idx].scanned = true


# Stall the sector's production for the next `ticks` war ticks. Each affected
# tick skips _produce_for_sector entirely (no points accrued, none spent).
# Called by TacticalView on a successful LOGISTIC_STRIKE, before the war tick.
func apply_production_debit(sector_idx: int, ticks: int) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size() or ticks <= 0:
		return
	sectors[sector_idx].production_debit += ticks


# Side-aware reinforcement primitive (multi-commander — M3 mirror of apply_kills).
# Adds capitals to the correct side's fleet, recomputes strength, evaluates flip.
# `side` is team-aligned (0 == FRIENDLY fleet, 1 == ENEMY fleet — the
# PlayerState.side convention), so a friendly RELIEVE survivor return and an
# enemy bot's mission success both route through one funnel. The legacy
# apply_friendly_reinforcement (side 0) is a thin wrapper, preserving every
# existing call site, exactly as apply_mission_kills / apply_friendly_losses wrap
# apply_kills.
func apply_reinforcement(sector_idx: int, side: int, by_class: Dictionary) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size():
		return
	var s: SectorData = sectors[sector_idx]
	var fleet: Dictionary = s.enemy_fleet if side == 1 else s.friendly_fleet
	for k: String in by_class:
		var have: int = int(fleet.get(k, 0))
		var add: int = int(by_class[k])
		if add <= 0:
			continue
		fleet[k] = have + add
	s.recompute_strength()
	_evaluate_flip(sector_idx)


# Apply friendly NPC reinforcement to a sector (== apply_reinforcement side 0) —
# used by missions that bring allied capitals onto the war state (e.g. RELIEVE
# survivor return, INTERCEPT tier-3 scramble bonus). Mirror of apply_mission_kills.
func apply_friendly_reinforcement(sector_idx: int, by_class: Dictionary) -> void:
	apply_reinforcement(sector_idx, 0, by_class)


# Apply enemy reinforcement to a sector (== apply_reinforcement side 1) — the
# symmetric hook an enemy bot's mission success calls where a friendly bot would
# call apply_friendly_reinforcement (e.g. an enemy RELIEVE-equivalent survivor
# return entrenching its own sector). Reuses the same flip-eval funnel so an
# abstract enemy outcome lands identically to a tactical one.
func apply_enemy_reinforcement(sector_idx: int, by_class: Dictionary) -> void:
	apply_reinforcement(sector_idx, 1, by_class)


# Boost the supply nudge after a successful ESCORT_RESUPPLY. Each delivered
# transport adds SUPPLY_CREDIT_PER_DELIVERY to supply_credit; the credit decays
# by SUPPLY_CREDIT_DECAY per war tick. While > 0, _recompute_supply_tier lifts
# the tier by one bracket.
#
# No enemy mirror. supply_credit feeds the PLAYER's supply_tier — the single
# global scalar that gates the player's replacement-model quality and inverts
# the enemy-wing perk scaling. The enemy fleet has no analogous logistics tier
# (production is per-sector strategic_value, with no supply layer), so there is
# no state for an "enemy resupply credit" to write to. An enemy bot's convoy
# success would instead be modelled as production_debit avoided / kills denied,
# which already route through the existing per-sector hooks — adding a side param
# here would create a write surface with no consumer.
func apply_resupply_credit(delivered_count: int) -> void:
	if delivered_count <= 0:
		return
	supply_credit += float(delivered_count) * SUPPLY_CREDIT_PER_DELIVERY


# Mark a sector as intel-revealed for the next `ticks` war ticks. Set by
# SWEEP full-clear (and any future intel-reward mission). Stacks additively
# when called repeatedly on the same sector. Decremented once per war tick.
#
# No enemy mirror. intel_reveal substitutes a sector's live enemy_fleet for its
# captured snapshot on the PLAYER's strategic overlay — it is a fog-of-war reveal
# of the enemy roster to the human, a pure presentation concept with no sim
# effect. The enemy bot reads sector fleets directly (no fog), so an "enemy intel
# reveal" would have nothing to gate. Mechanically it is friendly-UX only; a side
# param would be dead.
func apply_intel_reveal(sector_idx: int, ticks: int = 2) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size() or ticks <= 0:
		return
	var have: int = int(intel_reveal.get(sector_idx, 0))
	intel_reveal[sector_idx] = have + ticks


# True if a SWEEP / future intel-reward mission has revealed this sector's
# fleet roster and the reveal hasn't yet decayed.
func is_sector_intel_revealed(sector_idx: int) -> bool:
	return int(intel_reveal.get(sector_idx, 0)) > 0


# Decrement every intel_reveal entry by 1 tick; remove entries that hit 0.
# Called at the end of each war tick.
func _decay_intel_reveal() -> void:
	if intel_reveal.is_empty():
		return
	var to_erase: Array[int] = []
	for k: int in intel_reveal:
		var n: int = int(intel_reveal[k]) - 1
		if n <= 0:
			to_erase.append(k)
		else:
			intel_reveal[k] = n
	for k: int in to_erase:
		intel_reveal.erase(k)


# ---------------------------------------------------------------------------
# Production
# ---------------------------------------------------------------------------

func _produce_fleets() -> void:
	for i in sectors.size():
		if _is_exempt(i):
			continue  # occupied sector stays stable underfoot
		var s: SectorData = sectors[i]
		match s.control:
			SectorData.SectorControl.FRIENDLY:
				_produce_for_sector(s, true)
			SectorData.SectorControl.ENEMY:
				_produce_for_sector(s, false)
			# Contested: no production


func _produce_for_sector(s: SectorData, friendly_side: bool) -> void:
	# Production debit — LOGISTIC_STRIKE penalty. The sector skips this tick's
	# production entirely (no points accrued, none spent). Carryover credit is
	# preserved so the penalty costs exactly one tick's accumulation rather
	# than wiping a saved-up cruiser/carrier purchase.
	if s.production_debit > 0:
		s.production_debit -= 1
		return

	var fleet: Dictionary = s.friendly_fleet if friendly_side else s.enemy_fleet
	var caps: Dictionary = s.garrison_cap()
	# Budget = strategic_value, accumulated onto the sector's running credit so
	# unspent points carry across ticks. This lets classes whose cost exceeds
	# the per-tick budget (e.g. cruiser=4 at SV3, carrier=8 at SV5) still be
	# built — they just take more ticks. Each buy goes to the affordable,
	# under-cap class with the lowest fill ratio (count/cap). Ties resolve
	# cheapest-first via the PRODUCTION_ORDER scan order, so a fresh sector
	# lays frigates before destroyers before cruisers, but never saturates
	# frigates first.
	s.production_credit += s.strategic_value
	var points: int = s.production_credit

	while points > 0:
		var picked := ""
		var best_ratio := INF
		for k: String in PRODUCTION_ORDER:
			var cost: int = int(PRODUCTION_COSTS[k])
			if cost > points:
				continue
			var cap: int = int(caps.get(k, 0))
			if cap <= 0:
				continue
			var cur: int = int(fleet.get(k, 0))
			if cur >= cap:
				continue
			var ratio: float = float(cur) / float(cap)
			if ratio < best_ratio:
				best_ratio = ratio
				picked = k
		if picked == "":
			break
		fleet[picked] = int(fleet.get(picked, 0)) + 1
		points -= int(PRODUCTION_COSTS[picked])

	s.production_credit = points
	s.recompute_strength()


# ---------------------------------------------------------------------------
# Migration — frontline pull
# ---------------------------------------------------------------------------
#
# The rules live in scripts/sim/FleetMigration.gd (pure + static, no autoload
# access). This autoload only owns the state they read and write: `sectors`,
# `migration_events` and `_migration_flow`, all passed in explicitly. The three
# wrappers below exist so the call sites — tick(), the UI, the war tests — keep
# naming the war state they mean instead of threading three containers through
# every caller.

func _migrate_to_front() -> void:
	FleetMigrationRules.migrate(sectors, migration_events, _migration_flow)


# Decay every edge's flow accumulator by one tick's worth. Folded into
# FleetMigration.migrate(); exposed separately for tests that drive the
# accumulator without running a full migration pass.
func _decay_migration_flow() -> void:
	FleetMigrationRules.decay_flow(_migration_flow)


# Public read surface for the UI: the current tick's formations sorted largest
# first (size_class desc, then accumulated flow desc), capped at `limit`. Returns
# copies so callers can't mutate the live log. Each entry carries the edge
# endpoints, side, unit counts and the 1-3 `size_class`.
#
# NO PRESENTATION. This autoload is sim state; it hands out the numeric size
# class and the UI maps it to a word. (It used to stamp a "size_label" string
# of its own — a sim autoload minting UI copy and writing it into sim data.)
func top_migration_formations(limit: int = 6) -> Array:
	return FleetMigrationRules.top_formations(migration_events, _migration_flow, limit)


# ---------------------------------------------------------------------------
# Pressure / flip resolution
# ---------------------------------------------------------------------------

func _resolve_pressure() -> void:
	for i in sectors.size():
		if _is_exempt(i):
			continue  # occupied sector only flips from combat (apply_mission_kills), not global pressure
		_evaluate_flip(i)


func _evaluate_flip(idx: int) -> void:
	var s: SectorData = sectors[idx]
	var old_control := s.control

	if s.enemy_strength > s.friendly_strength * FLIP_RATIO:
		if s.control != SectorData.SectorControl.ENEMY:
			if s.control == SectorData.SectorControl.FRIENDLY:
				s.control = SectorData.SectorControl.CONTESTED
			else:
				s.control = SectorData.SectorControl.ENEMY
	elif s.friendly_strength > s.enemy_strength * FLIP_RATIO:
		if s.control != SectorData.SectorControl.FRIENDLY:
			if s.control == SectorData.SectorControl.ENEMY:
				s.control = SectorData.SectorControl.CONTESTED
			else:
				s.control = SectorData.SectorControl.FRIENDLY
	elif s.enemy_strength > 0.0 and s.friendly_strength > 0.0:
		s.control = SectorData.SectorControl.CONTESTED

	if s.control != old_control:
		# Any flip away from ENEMY means our forces just walked the ground —
		# refresh intel. Flips toward ENEMY leave the prior scan flag intact
		# so the last-known roster persists until a new RECON or re-take.
		if s.control != SectorData.SectorControl.ENEMY:
			s.scanned = true
		sector_control_changed.emit(idx, s.control)


func _recompute_supply_tier() -> void:
	var total := float(sectors.size())
	if total == 0:
		return
	var friendly_count := float(_count_control(SectorData.SectorControl.FRIENDLY))
	var ratio := friendly_count / total
	var new_tier: int
	if ratio > 0.6:   new_tier = 4
	elif ratio > 0.4: new_tier = 3
	elif ratio > 0.2: new_tier = 2
	else:             new_tier = 1

	# ESCORT_RESUPPLY logistics nudge — while supply_credit > 0, lift the tier
	# by one bracket (capped at 4). Decay happens once per tick before this call.
	if supply_credit > 0.0:
		new_tier = mini(4, new_tier + 1)

	if new_tier != supply_tier:
		supply_tier = new_tier


func _check_hq() -> void:
	for s in sectors:
		if s.is_hq and s.control == SectorData.SectorControl.ENEMY:
			hq_lost.emit()
			print("[WarState] *** HQ LOST — CAMPAIGN OVER ***")
			return


func _count_control(c: int) -> int:
	var n := 0
	for s in sectors:
		if s.control == c:
			n += 1
	return n
