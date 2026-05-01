extends Node

# ---------------------------------------------------------------------------
# MissionGenerator — reads WarStateManager and produces a MissionData.
#
# Priority order for mission selection:
#   1. Enemy carrier detected near friendly space  → CARRIER_STRIKE
#   2. HQ-adjacent sector under heavy enemy push   → DEFEND (critical)
#   3. Enemy cruiser entrenched in reachable sector → STRIKE
#   4. Destroyer screen blocking advance            → SWEEP
#   5. Supply tier < 3 and corridor contested       → ESCORT_RESUPPLY (gated)
#   6. Enemy frigates probing friendly border       → INTERCEPT
#   7. Friendly sector losing ground                → DEFEND
#   8. Unknown or low-intel enemy sector            → RECON (gated)
#   9. Fallback                                     → RECON nearest contested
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

	mission = _try_strike(sectors, hq_idx)
	if mission: return mission

	mission = _try_sweep(sectors, hq_idx)
	if mission: return mission

	if randf() < ESCORT_PICK_CHANCE:
		mission = _try_escort_resupply(sectors, hq_idx)
		if mission: return mission

	mission = _try_intercept(sectors, hq_idx)
	if mission: return mission

	mission = _try_defend(sectors, hq_idx)
	if mission: return mission

	if randf() < RECON_PICK_CHANCE:
		mission = _try_recon(sectors, hq_idx)
		if mission: return mission

	return _fallback_recon(sectors, hq_idx)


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
	m.primary_objective  = "Hold %s against enemy advance" % s.sector_name
	m.secondary_objective = "Protect HQ approach corridor"
	m.generated_reason   = "Enemy forces closing on HQ. This sector must hold."
	m.threat_level       = s.threat_level()
	m.recommended_wings  = ["Fighters", "Gunships", "Heavy Fighters"]
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	return m


func _try_strike(sectors: Array, hq_idx: int) -> MissionData:
	# Enemy sector with cruiser(s) within 4 hops
	var dists := _bfs_from_friendly(sectors)
	var best_idx := -1
	var best_score := 0.0
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.ENEMY:
			continue
		var cruisers: int = s.enemy_fleet.get("cruisers", 0)
		if cruisers == 0 or dists[i] != 1:
			continue
		var score := float(cruisers) * s.strategic_value
		if score > best_score:
			best_score = score
			best_idx = i
	if best_idx == -1:
		return null

	var s: SectorData = sectors[best_idx]
	var m := MissionData.new()
	m.mission_type       = MissionData.MissionType.STRIKE
	m.target_sector_idx  = best_idx
	m.difficulty         = mini(4, 1 + s.enemy_fleet.get("cruisers", 0) + s.enemy_fleet.get("destroyers", 0))
	m.primary_objective  = "Destroy enemy capital ships in %s" % s.sector_name
	m.secondary_objective = "Suppress point defence"
	m.generated_reason   = "Enemy cruisers in %s are shelling forward positions." % s.sector_name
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
	# Contested sector adjacent to friendly with enemy frigates probing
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
	m.primary_objective  = "Scan %s and return with full sensor sweep" % s.sector_name
	m.secondary_objective = "Avoid engagement if possible"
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


func _ratio_to_difficulty(ratio: float) -> int:
	if ratio >= 3.0:   return 5
	elif ratio >= 2.0: return 4
	elif ratio >= 1.5: return 3
	elif ratio >= 1.0: return 2
	return 1
