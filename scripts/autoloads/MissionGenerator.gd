extends Node

# ---------------------------------------------------------------------------
# MissionGenerator — reads WarStateManager and produces a MissionData.
#
# Priority order for mission selection:
#   1. Enemy carrier in adjacent enemy sector       → CARRIER_STRIKE
#   2. HQ-adjacent sector under heavy enemy push    → DEFEND (critical)
#   3. Allied capital pack outnumbered ≥1.5×        → RELIEVE
#   4. Adjacent contested, ≥2 capitals each side    → BATTLE
#   5. Enemy cruiser/support carrier reachable      → STRIKE
#   6. Destroyer screen blocking advance            → SWEEP
#   7. Escorted enemy supply convoy in adj. enemy   → LOGISTIC_STRIKE
#   8. Supply tier < 3 and corridor contested       → ESCORT_RESUPPLY (gated)
#   9. Enemy frigates probing friendly border       → INTERCEPT
#  10. Friendly sector losing ground                → DEFEND
#  11. Unknown or low-intel enemy sector            → RECON (gated)
#  12. Fallback                                     → RECON nearest non-friendly
#
# ESCORT_RESUPPLY and RECON are gated by ESCORT_PICK_CHANCE / RECON_PICK_CHANCE
# at dispatch time so the player sees them less often when higher-priority
# combat missions don't fire — the per-type _try_* helpers stay deterministic
# for unit tests.
#
# ── Side parameterization (M4, multi-commander campaign) ────────────────────
# The whole module is written from one side's point of view: "own" sectors are
# the controller's, "foe" sectors are the opponent's. The legacy human path is
# always the FRIENDLY side anchored at HQ — `generate_mission()` /
# `generate_mission_set()` delegate to the `_for(ctx, ...)` variants with that
# context, so their behaviour is byte-identical to before the refactor.
#
# A `MissionContext` carries the perspective:
#   side       — SectorData.SectorControl.FRIENDLY or .ENEMY ("own" control)
#   origin_idx — the side's home anchor (HQ for friendly, enemy origin for enemy)
#
# `own_control(ctx)` / `foe_control(ctx)` map the side onto the two non-contested
# control values; CONTESTED is neutral to both sides. The BFS / anchor helpers
# (`_bfs_from_side`, `_anchor_for_side`) replace the hardwired friendly-from-HQ
# versions. Enemy bots run the SAME builders with a flipped context.
# ---------------------------------------------------------------------------

const SimRand = preload("res://scripts/net/SimRandom.gd")

const ESCORT_PICK_CHANCE := 0.35
const RECON_PICK_CHANCE  := 0.30

# Per-gate salts so the ESCORT and RECON dispatch rolls stay on independent
# streams (same key parts otherwise — see `_dispatch_roll`).
const _SALT_ESCORT_PICK := 0xE5C027
const _SALT_RECON_PICK  := 0x1EC0A5
# Salt for the per-target STRIKE posture roll.
const _SALT_STRIKE_POSTURE := 0x5790CE


# Perspective for a mission-generation pass. A small value object so we don't
# thread two ints through every builder. Construct via `make_context`.
class MissionContext extends RefCounted:
	var side: int = SectorData.SectorControl.FRIENDLY  # own control value
	var origin_idx: int = -1                           # own home anchor sector

	func _init(p_side: int = SectorData.SectorControl.FRIENDLY, p_origin: int = -1) -> void:
		side = p_side
		origin_idx = p_origin


# Build a context for a given side against the current war state. The origin is
# the side's home anchor — HQ for friendly, enemy-origin for enemy. Falls back
# to scanning is_hq / is_enemy_origin when no explicit origin is supplied.
func make_context(side: int, sectors: Array, origin_idx: int = -1) -> MissionContext:
	var anchor := origin_idx
	if anchor < 0:
		anchor = _anchor_for_side(sectors, side)
	return MissionContext.new(side, anchor)


# Build a context from a commander's team-aligned side (PlayerState.side:
# 0 == FRIENDLY, 1 == ENEMY — the convention M0/M1 use, distinct from the
# SectorControl enum where ENEMY == 2). This is the bridge the strategic AI
# (BotCommander / StrategicConductor) uses so an enemy commander (side 1) maps to
# the ENEMY control value rather than being misread as CONTESTED (== 1).
func context_for_side01(side01: int, sectors: Array, origin_idx: int = -1) -> MissionContext:
	var control: int = (SectorData.SectorControl.ENEMY if side01 == 1
		else SectorData.SectorControl.FRIENDLY)
	return make_context(control, sectors, origin_idx)


# Map a team-aligned side (0 friendly / 1 enemy) to its SectorControl value.
# Tolerant of being handed a SectorControl already (FRIENDLY/ENEMY pass through).
static func control_for_side01(side01: int) -> int:
	if side01 == 1 or side01 == SectorData.SectorControl.ENEMY:
		return SectorData.SectorControl.ENEMY
	return SectorData.SectorControl.FRIENDLY


# The control value that is "ours" / "theirs" for a context. CONTESTED is the
# shared middle ground and is never returned by either.
func own_control(ctx: MissionContext) -> int:
	return ctx.side


func foe_control(ctx: MissionContext) -> int:
	if ctx.side == SectorData.SectorControl.FRIENDLY:
		return SectorData.SectorControl.ENEMY
	return SectorData.SectorControl.FRIENDLY


# ---------------------------------------------------------------------------
# Public entry points
# ---------------------------------------------------------------------------

# Legacy human path — FRIENDLY side anchored at HQ. Behaviour is byte-identical
# to the pre-refactor single-side generator; it simply delegates to the
# `_for` variant with that context.
func generate_mission() -> MissionData:
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		push_error("MissionGenerator: no sectors loaded")
		return null
	var ctx := make_context(SectorData.SectorControl.FRIENDLY, sectors)
	return generate_mission_for(ctx)


func generate_mission_set(count: int = 3) -> Array[MissionData]:
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		push_error("MissionGenerator: no sectors loaded")
		var empty: Array[MissionData] = []
		return empty
	var ctx := make_context(SectorData.SectorControl.FRIENDLY, sectors)
	return generate_mission_set_for(ctx, count)


# Side-parameterized single mission. The human path is `generate_mission()`.
func generate_mission_for(ctx: MissionContext) -> MissionData:
	_dists_cache_begin()
	var m := _generate_mission_for_impl(ctx)
	_dists_cache_end()
	return m


func _generate_mission_for_impl(ctx: MissionContext) -> MissionData:
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		push_error("MissionGenerator: no sectors loaded")
		return null

	var hq_idx := ctx.origin_idx

	# --- score candidates for each mission type ------------------------------
	var mission := _try_priority_strike(sectors, hq_idx, ctx)
	if mission: return mission

	mission = _try_critical_defend(sectors, hq_idx, ctx)
	if mission: return mission

	mission = _try_relieve(sectors, hq_idx, ctx)
	if mission: return mission

	mission = _try_battle(sectors, hq_idx, ctx)
	if mission: return mission

	mission = _try_strike(sectors, hq_idx, ctx)
	if mission: return mission

	mission = _try_sweep(sectors, hq_idx, ctx)
	if mission: return mission

	mission = _try_logistic_strike(sectors, hq_idx, ctx)
	if mission: return mission

	# Deterministic dispatch gates (multiplayer Phase 1, Agent #3) — see
	# `_dispatch_roll` for the key. Distinct seed salts keep the ESCORT and RECON
	# gates on independent streams.
	if _dispatch_roll(_SALT_ESCORT_PICK, ctx) < ESCORT_PICK_CHANCE:
		mission = _try_escort_resupply(sectors, hq_idx, ctx)
		if mission: return mission

	mission = _try_intercept(sectors, hq_idx, ctx)
	if mission: return mission

	mission = _try_defend(sectors, hq_idx, ctx)
	if mission: return mission

	if _dispatch_roll(_SALT_RECON_PICK, ctx) < RECON_PICK_CHANCE:
		mission = _try_recon(sectors, hq_idx, ctx)
		if mission: return mission

	return _fallback_recon(sectors, hq_idx, ctx)


# Deterministic roll in [0, 1) for one of the optional-mission dispatch gates.
#
# The key is built ONLY from already-synchronized state, so every lockstep peer
# generating for the same side on the same war tick gets the same answer:
#   salt            — keeps ESCORT and RECON on independent streams
#   campaign_seed   — part of the lobby handshake; varies per campaign
#   war_tick_count  — advanced in lockstep by WarStateManager.advance_war
#   ctx.side        — the generating commander's perspective
#
# The tick and side are what make the roll VARY between calls. Keying on
# (campaign_seed, salt) alone — the pre-fix behaviour — made the gate a single
# campaign-wide coin flip: the same float came back for every generation, so a
# campaign either always offered ESCORT_RESUPPLY or never did.
func _dispatch_roll(salt: int, ctx: MissionContext) -> float:
	return SimRand.randf_mix([salt, WarStateManager.campaign_seed,
		int(WarStateManager.war_tick_count), int(ctx.side)])


# Returns up to `count` distinct mission options (different target sectors)
# so a commander can choose between them. Walks each builder in priority order
# and skips candidates whose sector is already represented; pads with fallback
# recons on unused sectors when builders run out. The human path is
# `generate_mission_set()`.
func generate_mission_set_for(ctx: MissionContext, count: int = 3) -> Array[MissionData]:
	_dists_cache_begin()
	var out := _generate_mission_set_for_impl(ctx, count)
	_dists_cache_end()
	return out


func _generate_mission_set_for_impl(ctx: MissionContext, count: int) -> Array[MissionData]:
	var out: Array[MissionData] = []
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		push_error("MissionGenerator: no sectors loaded")
		return out
	var hq_idx := ctx.origin_idx
	var used_sectors: Dictionary = {}
	var used_types: Dictionary = {}

	# Build candidates once. Multiple builders can yield the same MissionType
	# (e.g. _try_critical_defend + _try_defend both produce DEFEND), so we
	# collect first and then de-duplicate by type below.
	var candidates: Array[MissionData] = []
	for b: Callable in _builders():
		var m: MissionData = b.call(sectors, hq_idx, ctx)
		if m:
			candidates.append(m)

	# All three offered missions must have distinct mission_type AND distinct
	# target_sector — a commander should never face two of the same task per
	# briefing. Pass 1: walk candidates in builder priority order, taking
	# only those that introduce a new type and a new sector.
	for m in candidates:
		if out.size() >= count:
			break
		if used_sectors.has(m.target_sector_idx):
			continue
		if used_types.has(m.mission_type):
			continue
		used_sectors[m.target_sector_idx] = true
		used_types[m.mission_type] = true
		out.append(m)

	# Pad with fallback recons on un-used foe-or-contested sectors so the
	# commander typically sees `count` choices. RECON is only added when not
	# already in the set — duplicate types are not allowed even via the fallback.
	if out.size() < count \
			and not used_types.has(MissionData.MissionType.RECON):
		var dists := _side_dists(sectors, ctx.side)
		var ordered: Array[int] = []
		for i in sectors.size():
			if not used_sectors.has(i) and sectors[i].control != own_control(ctx):
				ordered.append(i)
		ordered.sort_custom(func(a, b): return dists[a] < dists[b])
		for idx in ordered:
			if out.size() >= count:
				break
			var m := _build_recon_for(sectors[idx], idx, ctx)
			used_sectors[idx] = true
			used_types[MissionData.MissionType.RECON] = true
			out.append(m)
			break   # only one RECON allowed in the set

	return out


# The builder pass order — shared by the single + set generators so the two
# never drift. Each Callable takes (sectors, origin_idx, ctx).
func _builders() -> Array[Callable]:
	return [
		_try_priority_strike, _try_critical_defend, _try_relieve, _try_battle,
		_try_strike, _try_sweep, _try_logistic_strike, _try_escort_resupply,
		_try_intercept, _try_defend, _try_recon,
	]


# ---------------------------------------------------------------------------
# Mission builders
# ---------------------------------------------------------------------------

func _try_priority_strike(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	# Foe carrier within 1 hop of own space.
	var dists := _side_dists(sectors, ctx.side)
	var foe := foe_control(ctx)
	var best_idx := -1
	var best_dist := 9999
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control == foe and _foe_fleet(s, ctx).get("carriers", 0) > 0:
			if dists[i] < best_dist:
				best_dist = dists[i]
				best_idx = i
	if best_idx == -1 or best_dist > 1:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.CARRIER_STRIKE
	m.target_sector_idx  = best_idx
	m.difficulty         = 5
	m.primary_objective  = "Destroy enemy carrier in %s" % s.sector_name
	m.secondary_objective = "Neutralise escort screen"
	m.generated_reason   = "Enemy carrier threatens our forward positions. Strike before it repositions."
	m.threat_level       = "CRITICAL"
	m.recommended_wings  = ["Bombers", "Heavy Fighters", "Fighters", "Scout"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


func _try_critical_defend(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	# Sector adjacent to own origin with foe strength > own * 1.2.
	if hq_idx == -1:
		return null
	var foe := foe_control(ctx)
	var hq: SectorData = sectors[hq_idx]
	var best_idx := -1
	var worst_ratio := 0.0
	for nb_idx in hq.adjacent_indices:
		var nb: SectorData = sectors[nb_idx]
		if nb.control == foe or nb.control == SectorData.SectorControl.CONTESTED:
			var ratio := _foe_strength(nb, ctx) / maxf(_own_strength(nb, ctx), 0.1)
			if ratio > worst_ratio:
				worst_ratio = ratio
				best_idx = nb_idx
	if best_idx == -1 or worst_ratio < 1.2:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.DEFEND
	m.target_sector_idx  = best_idx
	m.difficulty         = _ratio_to_difficulty(worst_ratio)
	m.is_critical        = true
	m.primary_objective  = "Hold %s against enemy advance" % s.sector_name
	m.secondary_objective = "Protect HQ approach corridor"
	m.generated_reason   = "Enemy forces closing on HQ. This sector must hold."
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Fighters", "Gunships", "Heavy Fighters"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	m.is_critical        = true
	return m


func _try_relieve(sectors: Array, _hq_idx: int, ctx: MissionContext) -> MissionData:
	# Allied fleet under attack and outnumbered. Pick the most lopsided
	# own-side disadvantage in a reachable sector where there's still a
	# fleet worth saving (≥ 2 own capitals) and the foe has a
	# ≥ 1.5× numerical advantage.
	var dists := _side_dists(sectors, ctx.side)
	var foe := foe_control(ctx)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		# Reachable: own or contested sector adjacent to own space.
		if s.control == foe:
			continue
		if dists[i] > 1:
			continue
		var f_total := _fleet_count(_own_fleet(s, ctx))
		var e_total := _fleet_count(_foe_fleet(s, ctx))
		if f_total < 2 or e_total < 2:
			continue
		if e_total < int(ceil(float(f_total) * 1.5)):
			continue
		var score := float(e_total) - float(f_total)
		if score > best_score:
			best_score = score
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var f_total := _fleet_count(_own_fleet(s, ctx))
	var e_total := _fleet_count(_foe_fleet(s, ctx))
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.RELIEVE
	m.target_sector_idx  = best_idx
	m.difficulty         = clampi(2 + e_total - f_total, 2, 5)
	m.primary_objective  = "Relieve allied fleet in %s — destroy all enemy capitals" % s.sector_name
	m.secondary_objective = "Keep our fleet alive — losing all of it is mission failure"
	m.generated_reason   = "Allied fleet in %s is under heavy attack and outnumbered. Reinforce immediately." % s.sector_name
	m.threat_level       = s.threat_level()
	m.enemy_fleet_snapshot    = _foe_fleet(s, ctx).duplicate()
	m.friendly_fleet_snapshot = _own_fleet(s, ctx).duplicate()
	return m


func _try_battle(sectors: Array, _hq_idx: int, ctx: MissionContext) -> MissionData:
	# Fleet-on-fleet engagement in a sector where both sides have heavy capital
	# presence. Own NPC capitals from the sector fight alongside the
	# carrier; we win by destroying every foe capital.
	#
	# Heavy capitals (cruiser / support carrier / carrier) must be present on
	# both sides — frigate+destroyer-only contested sectors fall through so
	# SWEEP / INTERCEPT / STRIKE handle the lower-tier composition instead of
	# a 12-frigate slugfest. Score weights heavy capitals × 100 over total ship
	# count, so capital-rich battles dominate selection.
	var dists := _side_dists(sectors, ctx.side)
	var best_idx := -1
	var best_score := 0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.CONTESTED:
			continue
		# Reachable by carrier — adjacent to own space.
		if dists[i] != 0 and dists[i] != 1:
			continue
		var f_heavy := _heavy_capital_count(_own_fleet(s, ctx))
		var e_heavy := _heavy_capital_count(_foe_fleet(s, ctx))
		if f_heavy < 1 or e_heavy < 1:
			continue
		var f_total := _fleet_count(_own_fleet(s, ctx))
		var e_total := _fleet_count(_foe_fleet(s, ctx))
		var score: int = mini(f_heavy, e_heavy) * 100 + mini(f_total, e_total)
		if score > best_score:
			best_score = score
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var f_total := _fleet_count(_own_fleet(s, ctx))
	var e_total := _fleet_count(_foe_fleet(s, ctx))
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.BATTLE
	m.target_sector_idx  = best_idx
	m.difficulty         = clampi(1 + e_total - f_total / 2, 1, 5)
	m.primary_objective  = "Reinforce friendly fleet in %s and destroy all enemy capitals" % s.sector_name
	m.secondary_objective = "Preserve as much of our line as possible"
	m.generated_reason   = "Engagement underway in %s. Our fleet needs the carrier's air wing to break the deadlock." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Bombers", "Heavy Fighters", "Fighters", "Gunships"]
	m.enemy_fleet_snapshot    = _foe_fleet(s, ctx).duplicate()
	m.friendly_fleet_snapshot = _own_fleet(s, ctx).duplicate()
	# BATTLE archetype classification — feeds _spawn_battle layout:
	#   1 = CARRIER_DUEL — both sides have a full carrier
	#   2 = CRUISER_LINE — no carriers, both sides have ≥ 2 cruisers
	#   0 = MIXED_SCRAP  — fallback (current default layout)
	var f_carriers: int = int(_own_fleet(s, ctx).get("carriers", 0))
	var e_carriers: int = int(_foe_fleet(s, ctx).get("carriers", 0))
	var f_cruisers: int = int(_own_fleet(s, ctx).get("cruisers", 0))
	var e_cruisers: int = int(_foe_fleet(s, ctx).get("cruisers", 0))
	if f_carriers >= 1 and e_carriers >= 1:
		m.archetype = 1
	elif f_carriers == 0 and e_carriers == 0 and f_cruisers >= 2 and e_cruisers >= 2:
		m.archetype = 2
	else:
		m.archetype = 0
	return m


func _try_strike(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	# Foe sector with cruiser(s) or support carrier(s) one hop out.
	# Support carriers count as a 1.2× cruiser (strength weight 5 vs 4) when
	# scoring candidates so they're preferred over equal numbers of cruisers.
	var dists := _side_dists(sectors, ctx.side)
	var foe := foe_control(ctx)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != foe:
			continue
		var cruisers: int       = _foe_fleet(s, ctx).get("cruisers",         0)
		var sk:        int       = _foe_fleet(s, ctx).get("support_carriers", 0)
		if cruisers == 0 and sk == 0:
			continue
		if dists[i] != 1:
			continue
		var score := (float(cruisers) + float(sk) * 1.2) * s.strategic_value
		if score > best_score:
			best_score = score
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.STRIKE
	m.target_sector_idx  = best_idx
	m.difficulty         = mini(4, 1 + _foe_fleet(s, ctx).get("cruisers", 0)
		+ _foe_fleet(s, ctx).get("support_carriers", 0)
		+ _foe_fleet(s, ctx).get("destroyers", 0))
	# Posture roll — deterministic per (campaign, target sector) so a re-rolled
	# mission set offers the same intel for the same sector, while two campaigns
	# on the same map still differ. Keying on the sector index alone (the pre-fix
	# behaviour) made sector N's posture identical in every campaign ever played;
	# campaign_seed is already shared by every peer, so folding it in costs no
	# determinism — same reasoning as TacticalView._sector_seed(). 50% ADVANCE,
	# 25% REPAIRING, 25% WITHDRAWING. TacticalView keys behaviour off m.archetype
	# during spawn.
	var roll: float = SimRand.randf_mix([_SALT_STRIKE_POSTURE,
		WarStateManager.campaign_seed, best_idx])
	if roll < 0.50:
		m.archetype = 0   # ADVANCE — default, target closes on the carrier
	elif roll < 0.75:
		m.archetype = 1   # REPAIRING — target anchored, escorts orbit close
	else:
		m.archetype = 2   # WITHDRAWING — target sprints for the far edge
	m.primary_objective  = "Destroy enemy capital ships in %s" % s.sector_name
	match m.archetype:
		1:
			m.secondary_objective = "Strike before repairs complete — target is anchored"
			m.generated_reason   = "Enemy heavy in %s is laid up for repairs. Hit it before the bubble seals." % s.sector_name
		2:
			m.secondary_objective = "Cripple the runner — they're already breaking contact"
			m.generated_reason   = "Enemy heavy in %s is bolting for the jump-out. Catch it before it escapes." % s.sector_name
		_:
			m.secondary_objective = "Suppress point defence"
			m.generated_reason   = "Enemy heavies in %s are shelling forward positions." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Bombers", "Heavy Fighters", "Gunships"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


func _try_sweep(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	# Foe sector dominated by destroyers (good target before a strike follows)
	var dists := _side_dists(sectors, ctx.side)
	var foe := foe_control(ctx)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != foe or dists[i] != 1:
			continue
		var dd: int = _foe_fleet(s, ctx).get("destroyers", 0)
		var cruisers: int = _foe_fleet(s, ctx).get("cruisers", 0)
		# Sweep is appropriate when destroyers dominate but no cruisers yet
		if dd >= 2 and cruisers == 0:
			var score := float(dd)
			if score > best_score:
				best_score = score
				best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.SWEEP
	m.target_sector_idx  = best_idx
	m.difficulty         = 2
	m.primary_objective  = "Destroy destroyer screen in %s" % s.sector_name
	m.secondary_objective = "Clear lane for follow-up strike"
	m.generated_reason   = "Destroyer picket in %s is blocking our advance." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Fighters", "Gunships", "Heavy Fighters"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


func _try_logistic_strike(sectors: Array, _hq_idx: int, ctx: MissionContext) -> MissionData:
	# Adjacent foe sector worth interdicting — logistics only matter where
	# the enemy is actually building. Highest strategic_value adjacent foe
	# sector wins; sector must be SV ≥ 2 (SV1 sectors barely produce, so the
	# penalty is meaningless). Skipped while debit is already applied to avoid
	# stacking strikes against the same logistics convoy.
	var dists := _side_dists(sectors, ctx.side)
	var foe := foe_control(ctx)
	var best_idx := -1
	var best_score := 0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != foe:
			continue
		if dists[i] != 1:
			continue
		if s.strategic_value < 2:
			continue
		if s.production_debit > 0:
			continue
		if s.strategic_value > best_score:
			best_score = s.strategic_value
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.LOGISTIC_STRIKE
	m.target_sector_idx  = best_idx
	m.difficulty         = clampi(1 + s.strategic_value, 2, 4)
	m.primary_objective  = "Destroy supply convoy in %s" % s.sector_name
	m.secondary_objective = "Stall enemy production for the next war tick"
	m.generated_reason   = "Logistics traffic detected through %s. Hit the convoy and the sector skips its next production cycle." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Bombers", "Heavy Fighters", "Fighters"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	# Convoy archetype scales with sector value:
	#   SV2     → 0  (3× plain transports)
	#   SV3-4   → 1  (HEAVY + PLAIN + FAST mix)
	#   SV5+    → 2  (HEAVY + ARMED + DECOY mix)
	if s.strategic_value >= 5:
		m.archetype = 2
	elif s.strategic_value >= 3:
		m.archetype = 1
	else:
		m.archetype = 0
	return m


func _try_escort_resupply(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	if WarStateManager.supply_tier >= 3:
		return null
	var own := own_control(ctx)
	var foe := foe_control(ctx)
	# Find a contested sector on a supply corridor (adjacent to both own + foe)
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.CONTESTED:
			continue
		var has_friendly_nb := false
		var has_enemy_nb    := false
		for nb_idx in s.adjacent_indices:
			var nb: SectorData = sectors[nb_idx]
			if nb.control == own:   has_friendly_nb = true
			if nb.control == foe:   has_enemy_nb    = true
		if has_friendly_nb and has_enemy_nb:
			var m := MissionData.new()
			m.mission_type       = MissionData.MissionType.ESCORT_RESUPPLY
			m.target_sector_idx  = i
			m.difficulty         = 3
			m.primary_objective  = "Escort resupply transport through %s" % s.sector_name
			m.secondary_objective = "Keep transport hull above 50%"
			m.generated_reason   = "Supply lines critical. A transport must get through %s." % s.sector_name
			m.threat_level       = s.threat_level()
			m.recommended_wings  = ["Fighters", "Gunships"]
			m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
			return m
	return null


func _try_intercept(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	# Contested sector adjacent to own space with foe frigates probing.
	# Pure-frigate composition only — sectors that include destroyers fall
	# through to SWEEP, sharpening the SWEEP/INTERCEPT identity split.
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.CONTESTED:
			continue
		if not _has_own_adjacent(sectors, s, ctx):
			continue
		var frigates: int = _foe_fleet(s, ctx).get("frigates", 0)
		if frigates == 0:
			continue
		var destroyers: int = _foe_fleet(s, ctx).get("destroyers", 0)
		if destroyers > 0:
			continue
		var score := float(frigates) * float(s.strategic_value)
		if score > best_score:
			best_score = score
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.INTERCEPT
	m.target_sector_idx  = best_idx
	m.difficulty         = 1 + _foe_fleet(s, ctx).get("frigates", 0)
	m.primary_objective  = "Intercept and destroy enemy scout force in %s" % s.sector_name
	m.secondary_objective = "Prevent enemy intel on our dispositions"
	m.generated_reason   = "Enemy frigates probing %s — must be eliminated before they report back." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Fighters", "Gunships"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


func _try_defend(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	# Any own sector where foe_strength is climbing
	var own := own_control(ctx)
	var best_idx := -1
	var worst_ratio := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != own:
			continue
		if _foe_strength(s, ctx) <= 0.0:
			continue
		var ratio := _foe_strength(s, ctx) / maxf(_own_strength(s, ctx), 0.1)
		if ratio > worst_ratio:
			worst_ratio = ratio
			best_idx = i
	if best_idx == -1 or worst_ratio < 0.6:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.DEFEND
	m.target_sector_idx  = best_idx
	m.difficulty         = _ratio_to_difficulty(worst_ratio)
	m.primary_objective  = "Repel enemy incursion into %s" % s.sector_name
	m.secondary_objective = "Destroy all enemy contacts"
	m.generated_reason   = "Enemy forces have entered %s. Control is at risk." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Fighters", "Gunships", "Heavy Fighters"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


func _try_recon(sectors: Array, hq_idx: int, ctx: MissionContext) -> MissionData:
	# Foe sector adjacent to contested/own with no intel (low known strength)
	var dists := _side_dists(sectors, ctx.side)
	var own := own_control(ctx)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control == own or dists[i] != 1:
			continue
		# Prefer high strategic value sectors we know little about
		var score := float(s.strategic_value)
		if score > best_score:
			best_score = score
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.RECON
	m.target_sector_idx  = best_idx
	m.difficulty         = 1
	m.primary_objective  = "Scan all 3 sensor nodes in %s" % s.sector_name
	m.secondary_objective = "Avoid sustained engagement — sector is hunting us"
	m.generated_reason   = "Command needs updated intel on %s." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Scouts", "Fighters"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


func _fallback_recon(sectors: Array, _hq_idx: int, ctx: MissionContext) -> MissionData:
	# Last resort — nearest non-own sector
	var own := own_control(ctx)
	var best_idx := 0
	var dists := _side_dists(sectors, ctx.side)
	var best_dist := 9999
	for i in sectors.size():
		if sectors[i].control != own and dists[i] < best_dist:
			best_dist = dists[i]
			best_idx = i

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.RECON
	m.target_sector_idx  = best_idx
	m.difficulty         = 1
	m.primary_objective  = "Patrol %s" % s.sector_name
	m.generated_reason   = "Routine patrol."
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Scouts", "Fighters"]
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# One generate call runs up to ~10 builders that each need the same per-side
# hop distances, and nothing in a generate call changes sector control or
# adjacency. So the BFS result is computed once per (sectors, side) inside a
# generate call and shared. Builders treat `dists` as read-only. Outside a
# generate call (tests calling a builder directly) every call computes fresh.
var _dists_cache_on: bool = false
var _dists_cache: Dictionary = {}   # side -> Array[int]
var _dists_cache_sectors: Array = []


func _dists_cache_begin() -> void:
	_dists_cache_on = true
	_dists_cache = {}
	_dists_cache_sectors = []


func _dists_cache_end() -> void:
	_dists_cache_on = false
	_dists_cache = {}
	_dists_cache_sectors = []


func _side_dists(sectors: Array, side: int) -> Array[int]:
	if not _dists_cache_on:
		return _bfs_from_side(sectors, side)
	if not is_same(_dists_cache_sectors, sectors):
		_dists_cache = {}
		_dists_cache_sectors = sectors
	if not _dists_cache.has(side):
		_dists_cache[side] = _bfs_from_side(sectors, side)
	var d: Array[int] = _dists_cache[side]
	return d


# Per-sector hop distance from the nearest sector under `side` control. Replaces
# the friendly-only _bfs_from_friendly; the friendly path passes side=FRIENDLY.
func _bfs_from_side(sectors: Array, side: int) -> Array[int]:
	var n := sectors.size()
	var dist: Array[int] = []
	dist.resize(n)
	dist.fill(-1)
	var queue: Array[int] = []
	for i in n:
		if sectors[i].control == side:
			dist[i] = 0
			queue.append(i)
	while queue.size() > 0:
		var cur: int = queue.pop_front()
		for nb in sectors[cur].adjacent_indices:
			if dist[nb] == -1:
				dist[nb] = dist[cur] + 1
				queue.append(nb)
	for i in n:
		if dist[i] == -1:
			dist[i] = 9999
	return dist


# Home anchor for a side — HQ for friendly, enemy origin for enemy. Returns -1
# when no anchor sector is flagged. Replaces the friendly-only _find_hq.
func _anchor_for_side(sectors: Array, side: int) -> int:
	if side == SectorData.SectorControl.FRIENDLY:
		for i in sectors.size():
			if sectors[i].is_hq:
				return i
		return -1
	# Enemy side anchors on the enemy origin sector.
	for i in sectors.size():
		if sectors[i].is_enemy_origin:
			return i
	return -1


# Own / foe fleet + strength accessors. From the friendly perspective these are
# (friendly_fleet, enemy_fleet); from the enemy perspective they swap. Strength
# floats are derived (recompute_strength), so the swap is symmetric.
func _own_fleet(s: SectorData, ctx: MissionContext) -> Dictionary:
	if ctx.side == SectorData.SectorControl.FRIENDLY:
		return s.friendly_fleet
	return s.enemy_fleet


func _foe_fleet(s: SectorData, ctx: MissionContext) -> Dictionary:
	if ctx.side == SectorData.SectorControl.FRIENDLY:
		return s.enemy_fleet
	return s.friendly_fleet


func _own_strength(s: SectorData, ctx: MissionContext) -> float:
	if ctx.side == SectorData.SectorControl.FRIENDLY:
		return s.friendly_strength
	return s.enemy_strength


func _foe_strength(s: SectorData, ctx: MissionContext) -> float:
	if ctx.side == SectorData.SectorControl.FRIENDLY:
		return s.enemy_strength
	return s.friendly_strength


# True when the sector has at least one adjacent sector under own control.
func _has_own_adjacent(sectors: Array, s: SectorData, ctx: MissionContext) -> bool:
	var own := own_control(ctx)
	for idx in s.adjacent_indices:
		if sectors[idx].control == own:
			return true
	return false


func _fleet_count(fleet: Dictionary) -> int:
	var n := 0
	for k in ["frigates", "destroyers", "cruisers", "support_carriers", "carriers"]:
		n += int(fleet.get(k, 0))
	return n


# Heavy capitals = cruiser / support carrier / carrier. Used by BATTLE to
# require a meaningful capital clash; frigates and destroyers don't qualify
# (those compositions route to SWEEP / INTERCEPT instead).
func _heavy_capital_count(fleet: Dictionary) -> int:
	var n := 0
	for k in ["cruisers", "support_carriers", "carriers"]:
		n += int(fleet.get(k, 0))
	return n


# Builder for fallback recons in generate_mission_set — keeps the per-sector
# objective string consistent with _try_recon without re-running its scoring.
func _build_recon_for(s: SectorData, idx: int, ctx: MissionContext) -> MissionData:
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.RECON
	m.target_sector_idx  = idx
	m.difficulty         = 1
	m.primary_objective  = "Scan all 3 sensor nodes in %s" % s.sector_name
	m.secondary_objective = "Avoid sustained engagement — sector is hunting us"
	m.generated_reason   = "Command needs updated intel on %s." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Scouts", "Fighters"]
	# The FOE's fleet from `ctx`'s perspective — an enemy-side commander must
	# snapshot the friendly fleet, not its own (`s.enemy_fleet`, the pre-fix bug).
	m.enemy_fleet_snapshot = _foe_fleet(s, ctx).duplicate()
	return m


func _ratio_to_difficulty(ratio: float) -> int:
	if ratio >= 3.0:   return 5
	elif ratio >= 2.0: return 4
	elif ratio >= 1.5: return 3
	elif ratio >= 1.0: return 2
	return 1


# ---------------------------------------------------------------------------
# Legacy shims — the unit-test suite and any pre-refactor caller still reach
# for the friendly-only helpers by name. Keep them as thin wrappers so the
# guardrail tests stay green and external callers don't break.
# ---------------------------------------------------------------------------

func _bfs_from_friendly(sectors: Array) -> Array[int]:
	return _bfs_from_side(sectors, SectorData.SectorControl.FRIENDLY)


func _find_hq(sectors: Array) -> int:
	for i in sectors.size():
		if sectors[i].is_hq:
			return i
	return -1
