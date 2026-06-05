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
# ---------------------------------------------------------------------------

const ESCORT_PICK_CHANCE := 0.35
const RECON_PICK_CHANCE  := 0.30


func generate_mission() -> MissionData:
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		push_error("MissionGenerator: no sectors loaded")
		return null

	# --- find HQ index -------------------------------------------------------
	var hq_idx := _find_hq(sectors)

	# --- score candidates for each mission type ------------------------------
	var mission := _try_priority_strike(sectors, hq_idx)
	if mission: return mission

	mission = _try_critical_defend(sectors, hq_idx)
	if mission: return mission

	mission = _try_relieve(sectors, hq_idx)
	if mission: return mission

	mission = _try_battle(sectors, hq_idx)
	if mission: return mission

	mission = _try_strike(sectors, hq_idx)
	if mission: return mission

	mission = _try_sweep(sectors, hq_idx)
	if mission: return mission

	mission = _try_logistic_strike(sectors, hq_idx)
	if mission: return mission

	# Deterministic dispatch gates (multiplayer Phase 1, Agent #3). Seed from the
	# campaign seed (part of the synchronized lobby handshake) so every client picks
	# the same mission. Distinct seed salts keep the ESCORT and RECON gates on
	# independent streams. Mirrors the seeded STRIKE-posture RNG below.
	var escort_rng := RandomNumberGenerator.new()
	escort_rng.seed = hash([WarStateManager.campaign_seed, "ESCORT_PICK"])
	if escort_rng.randf() < ESCORT_PICK_CHANCE:
		mission = _try_escort_resupply(sectors, hq_idx)
		if mission: return mission

	mission = _try_intercept(sectors, hq_idx)
	if mission: return mission

	mission = _try_defend(sectors, hq_idx)
	if mission: return mission

	var recon_rng := RandomNumberGenerator.new()
	recon_rng.seed = hash([WarStateManager.campaign_seed, "RECON_PICK"])
	if recon_rng.randf() < RECON_PICK_CHANCE:
		mission = _try_recon(sectors, hq_idx)
		if mission: return mission

	return _fallback_recon(sectors, hq_idx)


# Returns up to `count` distinct mission options (different target sectors)
# so the player can choose between them on BaseScreen. Walks each builder in
# priority order and skips candidates whose sector is already represented;
# pads with fallback recons on unused sectors when builders run out.
func generate_mission_set(count: int = 3) -> Array[MissionData]:
	var out: Array[MissionData] = []
	var sectors: Array = WarStateManager.sectors
	if sectors.is_empty():
		push_error("MissionGenerator: no sectors loaded")
		return out
	var hq_idx := _find_hq(sectors)
	var used_sectors: Dictionary = {}
	var used_types: Dictionary = {}

	var builders: Array[Callable] = [
		_try_priority_strike, _try_critical_defend, _try_relieve, _try_battle,
		_try_strike, _try_sweep, _try_logistic_strike, _try_escort_resupply,
		_try_intercept, _try_defend, _try_recon,
	]

	# Build candidates once. Multiple builders can yield the same MissionType
	# (e.g. _try_critical_defend + _try_defend both produce DEFEND), so we
	# collect first and then de-duplicate by type below.
	var candidates: Array[MissionData] = []
	for b in builders:
		var m: MissionData = b.call(sectors, hq_idx)
		if m:
			candidates.append(m)

	# All three offered missions must have distinct mission_type AND distinct
	# target_sector — players should never face two of the same task per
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

	# Pad with fallback recons on un-used non-friendly sectors so the player
	# typically sees `count` choices. RECON is only added when not already in
	# the set — duplicate types are not allowed even via the fallback.
	if out.size() < count \
			and not used_types.has(MissionData.MissionType.RECON):
		var dists := _bfs_from_friendly(sectors)
		var ordered: Array[int] = []
		for i in sectors.size():
			if not used_sectors.has(i) and sectors[i].control != SectorData.SectorControl.FRIENDLY:
				ordered.append(i)
		ordered.sort_custom(func(a, b): return dists[a] < dists[b])
		for idx in ordered:
			if out.size() >= count:
				break
			var m := _build_recon_for(sectors[idx], idx)
			used_sectors[idx] = true
			used_types[MissionData.MissionType.RECON] = true
			out.append(m)
			break   # only one RECON allowed in the set

	return out


# ---------------------------------------------------------------------------
# Mission builders
# ---------------------------------------------------------------------------

func _try_priority_strike(sectors: Array, hq_idx: int) -> MissionData:
	# Enemy carrier within 3 hops of friendly space
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_dist := 9999
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control == SectorData.SectorControl.ENEMY and s.enemy_fleet.get("carriers", 0) > 0:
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _try_critical_defend(sectors: Array, hq_idx: int) -> MissionData:
	# Sector adjacent to HQ with enemy strength > friendly * 1.2
	if hq_idx == -1:
		return null
	var hq: SectorData = sectors[hq_idx]
	var best_idx := -1
	var worst_ratio := 0.0
	for nb_idx in hq.adjacent_indices:
		var nb: SectorData = sectors[nb_idx]
		if nb.control == SectorData.SectorControl.ENEMY or nb.control == SectorData.SectorControl.CONTESTED:
			var ratio := nb.enemy_strength / maxf(nb.friendly_strength, 0.1)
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	m.is_critical        = true
	return m


func _try_relieve(sectors: Array, _hq_idx: int) -> MissionData:
	# Allied fleet under attack and outnumbered. Pick the most lopsided
	# friendly-disadvantage in a reachable sector where there's still a
	# fleet worth saving (≥ 2 friendly capitals) and the enemy has a
	# ≥ 1.5× numerical advantage.
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		# Reachable: friendly or contested sector adjacent to friendly space.
		if s.control == SectorData.SectorControl.ENEMY:
			continue
		if dists[i] > 1:
			continue
		var f_total := _fleet_count(s.friendly_fleet)
		var e_total := _fleet_count(s.enemy_fleet)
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
	var f_total := _fleet_count(s.friendly_fleet)
	var e_total := _fleet_count(s.enemy_fleet)
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.RELIEVE
	m.target_sector_idx  = best_idx
	m.difficulty         = clampi(2 + e_total - f_total, 2, 5)
	m.primary_objective  = "Relieve allied fleet in %s — destroy all enemy capitals" % s.sector_name
	m.secondary_objective = "Keep our fleet alive — losing all of it is mission failure"
	m.generated_reason   = "Allied fleet in %s is under heavy attack and outnumbered. Reinforce immediately." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Bombers", "Heavy Fighters", "Fighters", "Gunships"]
	m.enemy_fleet_snapshot    = s.enemy_fleet.duplicate()
	m.friendly_fleet_snapshot = s.friendly_fleet.duplicate()
	return m


func _try_battle(sectors: Array, _hq_idx: int) -> MissionData:
	# Fleet-on-fleet engagement in a sector where both sides have heavy capital
	# presence. Friendly NPC capitals from the sector fight alongside the
	# carrier; we win by destroying every enemy capital.
	#
	# Heavy capitals (cruiser / support carrier / carrier) must be present on
	# both sides — frigate+destroyer-only contested sectors fall through so
	# SWEEP / INTERCEPT / STRIKE handle the lower-tier composition instead of
	# a 12-frigate slugfest. Score weights heavy capitals × 100 over total ship
	# count, so capital-rich battles dominate selection.
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_score := 0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.CONTESTED:
			continue
		# Reachable by carrier — adjacent to friendly space.
		if dists[i] != 0 and dists[i] != 1:
			continue
		var f_heavy := _heavy_capital_count(s.friendly_fleet)
		var e_heavy := _heavy_capital_count(s.enemy_fleet)
		if f_heavy < 1 or e_heavy < 1:
			continue
		var f_total := _fleet_count(s.friendly_fleet)
		var e_total := _fleet_count(s.enemy_fleet)
		var score: int = mini(f_heavy, e_heavy) * 100 + mini(f_total, e_total)
		if score > best_score:
			best_score = score
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var f_total := _fleet_count(s.friendly_fleet)
	var e_total := _fleet_count(s.enemy_fleet)
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.BATTLE
	m.target_sector_idx  = best_idx
	m.difficulty         = clampi(1 + e_total - f_total / 2, 1, 5)
	m.primary_objective  = "Reinforce friendly fleet in %s and destroy all enemy capitals" % s.sector_name
	m.secondary_objective = "Preserve as much of our line as possible"
	m.generated_reason   = "Engagement underway in %s. Our fleet needs the carrier's air wing to break the deadlock." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Bombers", "Heavy Fighters", "Fighters", "Gunships"]
	m.enemy_fleet_snapshot    = s.enemy_fleet.duplicate()
	m.friendly_fleet_snapshot = s.friendly_fleet.duplicate()
	# BATTLE archetype classification — feeds _spawn_battle layout:
	#   1 = CARRIER_DUEL — both sides have a full carrier
	#   2 = CRUISER_LINE — no carriers, both sides have ≥ 2 cruisers
	#   0 = MIXED_SCRAP  — fallback (current default layout)
	var f_carriers: int = int(s.friendly_fleet.get("carriers", 0))
	var e_carriers: int = int(s.enemy_fleet.get("carriers", 0))
	var f_cruisers: int = int(s.friendly_fleet.get("cruisers", 0))
	var e_cruisers: int = int(s.enemy_fleet.get("cruisers", 0))
	if f_carriers >= 1 and e_carriers >= 1:
		m.archetype = 1
	elif f_carriers == 0 and e_carriers == 0 and f_cruisers >= 2 and e_cruisers >= 2:
		m.archetype = 2
	else:
		m.archetype = 0
	return m


func _try_strike(sectors: Array, hq_idx: int) -> MissionData:
	# Enemy sector with cruiser(s) or support carrier(s) within 4 hops.
	# Support carriers count as a 1.2× cruiser (strength weight 5 vs 4) when
	# scoring candidates so they're preferred over equal numbers of cruisers.
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.ENEMY:
			continue
		var cruisers: int       = s.enemy_fleet.get("cruisers",         0)
		var sk:        int       = s.enemy_fleet.get("support_carriers", 0)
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
	m.difficulty         = mini(4, 1 + s.enemy_fleet.get("cruisers", 0)
		+ s.enemy_fleet.get("support_carriers", 0)
		+ s.enemy_fleet.get("destroyers", 0))
	# Posture roll — deterministic per target sector so a re-rolled mission set
	# offers the same intel for the same sector. 50% ADVANCE, 25% REPAIRING,
	# 25% WITHDRAWING. TacticalView keys behaviour off m.archetype during spawn.
	var posture_rng := RandomNumberGenerator.new()
	posture_rng.seed = hash(best_idx)
	var roll: float = posture_rng.randf()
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _try_sweep(sectors: Array, hq_idx: int) -> MissionData:
	# Enemy sector dominated by destroyers (good target before a strike follows)
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.ENEMY or dists[i] != 1:
			continue
		var dd: int = s.enemy_fleet.get("destroyers", 0)
		var cruisers: int = s.enemy_fleet.get("cruisers", 0)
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _try_logistic_strike(sectors: Array, _hq_idx: int) -> MissionData:
	# Adjacent enemy sector worth interdicting — logistics only matter where
	# the enemy is actually building. Highest strategic_value adjacent enemy
	# sector wins; sector must be SV ≥ 2 (SV1 sectors barely produce, so the
	# penalty is meaningless). Skipped while debit is already applied to avoid
	# stacking strikes against the same logistics convoy.
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_score := 0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.ENEMY:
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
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


func _try_escort_resupply(sectors: Array, hq_idx: int) -> MissionData:
	if WarStateManager.supply_tier >= 3:
		return null
	# Find a contested sector on a supply corridor (adjacent to both friendly and enemy)
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.CONTESTED:
			continue
		var has_friendly_nb := false
		var has_enemy_nb    := false
		for nb_idx in s.adjacent_indices:
			var nb: SectorData = sectors[nb_idx]
			if nb.control == SectorData.SectorControl.FRIENDLY:   has_friendly_nb = true
			if nb.control == SectorData.SectorControl.ENEMY:      has_enemy_nb    = true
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
			m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
			return m
	return null


func _try_intercept(sectors: Array, hq_idx: int) -> MissionData:
	# Contested sector adjacent to friendly with enemy frigates probing.
	# Pure-frigate composition only — sectors that include destroyers fall
	# through to SWEEP, sharpening the SWEEP/INTERCEPT identity split.
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.CONTESTED:
			continue
		if not s.has_friendly_adjacent(sectors):
			continue
		var frigates: int = s.enemy_fleet.get("frigates", 0)
		if frigates == 0:
			continue
		var destroyers: int = s.enemy_fleet.get("destroyers", 0)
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
	m.difficulty         = 1 + s.enemy_fleet.get("frigates", 0)
	m.primary_objective  = "Intercept and destroy enemy scout force in %s" % s.sector_name
	m.secondary_objective = "Prevent enemy intel on our dispositions"
	m.generated_reason   = "Enemy frigates probing %s — must be eliminated before they report back." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Fighters", "Gunships"]
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _try_defend(sectors: Array, hq_idx: int) -> MissionData:
	# Any friendly sector where enemy_strength is climbing
	var best_idx := -1
	var worst_ratio := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.FRIENDLY:
			continue
		if s.enemy_strength <= 0.0:
			continue
		var ratio := s.enemy_strength / maxf(s.friendly_strength, 0.1)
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _try_recon(sectors: Array, hq_idx: int) -> MissionData:
	# Enemy sector adjacent to contested/friendly with no intel (low known strength)
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control == SectorData.SectorControl.FRIENDLY or dists[i] != 1:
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _fallback_recon(sectors: Array, _hq_idx: int) -> MissionData:
	# Last resort — nearest non-friendly sector
	var best_idx := 0
	var dists := _bfs_from_friendly(sectors)
	var best_dist := 9999
	for i in sectors.size():
		if sectors[i].control != SectorData.SectorControl.FRIENDLY and dists[i] < best_dist:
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
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

func _bfs_from_friendly(sectors: Array) -> Array[int]:
	# Returns per-sector hop distance from the nearest FRIENDLY sector.
	var n := sectors.size()
	var dist: Array[int] = []
	dist.resize(n)
	dist.fill(-1)
	var queue: Array[int] = []
	for i in n:
		if sectors[i].control == SectorData.SectorControl.FRIENDLY:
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


func _find_hq(sectors: Array) -> int:
	for i in sectors.size():
		if sectors[i].is_hq:
			return i
	return -1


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
func _build_recon_for(s: SectorData, idx: int) -> MissionData:
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.RECON
	m.target_sector_idx  = idx
	m.difficulty         = 1
	m.primary_objective  = "Scan all 3 sensor nodes in %s" % s.sector_name
	m.secondary_objective = "Avoid sustained engagement — sector is hunting us"
	m.generated_reason   = "Command needs updated intel on %s." % s.sector_name
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Scouts", "Fighters"]
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _ratio_to_difficulty(ratio: float) -> int:
	if ratio >= 3.0:   return 5
	elif ratio >= 2.0: return 4
	elif ratio >= 1.5: return 3
	elif ratio >= 1.0: return 2
	return 1
