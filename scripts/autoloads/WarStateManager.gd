extends Node

# Signals
signal sector_control_changed(sector_idx: int, new_control: int)
signal supply_tier_changed(new_tier: int)
signal hq_lost()
signal war_tick_completed(tick_number: int)

# War state
var sectors: Array = []          # Array[SectorData]
var supply_tier: int = 4         # 1–4, derived from sectors held
var war_tick_count: int = 0
var campaign_seed: int = 0
var campaign_size: int = 30      # number of sectors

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


func start_campaign(size: int, seed_val: int) -> void:
	campaign_size = size
	campaign_seed = seed_val
	sectors = SectorMapGenerator.generate(size, seed_val)
	_recompute_supply_tier()
	print("[WarState] Campaign started — %d sectors, seed %d, supply tier %d"
		  % [sectors.size(), seed_val, supply_tier])


func tick(times: int = 1) -> void:
	for _t in times:
		war_tick_count += 1
		_produce_fleets()
		_migrate_to_front()
		_resolve_pressure()
		_recompute_supply_tier()
		_check_hq()
		emit_signal("war_tick_completed", war_tick_count)
		print("[WarState] Tick %d — supply tier %d — friendly: %d / contested: %d / enemy: %d"
			  % [war_tick_count, supply_tier,
				 _count_control(SectorData.SectorControl.FRIENDLY),
				 _count_control(SectorData.SectorControl.CONTESTED),
				 _count_control(SectorData.SectorControl.ENEMY)])


func ticks_for_damage(hull_pct: float) -> int:
	# How many war ticks pass based on carrier hull damage at base
	if hull_pct >= 0.9:   return 1
	elif hull_pct >= 0.6: return 2
	elif hull_pct >= 0.3: return 4
	else:                 return 7


# Apply mission kill totals to the sector's enemy_fleet, floored at zero.
# Called by GameManager.return_to_base before tick().
func apply_mission_kills(sector_idx: int, killed: Dictionary) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size():
		return
	var s: SectorData = sectors[sector_idx]
	for k: String in killed:
		var have: int = int(s.enemy_fleet.get(k, 0))
		var lost: int = int(killed[k])
		s.enemy_fleet[k] = maxi(0, have - lost)
	s.recompute_strength()
	_evaluate_flip(sector_idx)


# Apply friendly NPC capital losses (from BATTLE missions) to the sector's
# friendly_fleet. Mirror of apply_mission_kills.
func apply_friendly_losses(sector_idx: int, killed: Dictionary) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size():
		return
	var s: SectorData = sectors[sector_idx]
	for k: String in killed:
		var have: int = int(s.friendly_fleet.get(k, 0))
		var lost: int = int(killed[k])
		s.friendly_fleet[k] = maxi(0, have - lost)
	s.recompute_strength()
	_evaluate_flip(sector_idx)


# Mark a sector as scanned — called by TacticalView on RECON success so the
# player can read its enemy_fleet roster on the war map. Sticky once set.
func mark_scanned(sector_idx: int) -> void:
	if sector_idx < 0 or sector_idx >= sectors.size():
		return
	sectors[sector_idx].scanned = true


func sector_summary(idx: int) -> String:
	var s: SectorData = sectors[idx]
	return "[%s] %s | %s | F:%d D:%d C:%d S:%d K:%d vs F:%d D:%d C:%d S:%d K:%d | Threat:%s | Links:%s" % [
		s.control_label(), s.sector_name,
		"HQ" if s.is_hq else ("ORIGIN" if s.is_enemy_origin else ""),
		int(s.friendly_fleet.get("frigates",         0)),
		int(s.friendly_fleet.get("destroyers",       0)),
		int(s.friendly_fleet.get("cruisers",         0)),
		int(s.friendly_fleet.get("support_carriers", 0)),
		int(s.friendly_fleet.get("carriers",         0)),
		int(s.enemy_fleet.get("frigates",         0)),
		int(s.enemy_fleet.get("destroyers",       0)),
		int(s.enemy_fleet.get("cruisers",         0)),
		int(s.enemy_fleet.get("support_carriers", 0)),
		int(s.enemy_fleet.get("carriers",         0)),
		s.threat_level(),
		str(s.adjacent_indices)
	]


func print_war_map() -> void:
	print("=== WAR MAP (tick %d) ===" % war_tick_count)
	for i in sectors.size():
		print(sector_summary(i))


# ---------------------------------------------------------------------------
# Production
# ---------------------------------------------------------------------------

func _produce_fleets() -> void:
	for s: SectorData in sectors:
		match s.control:
			SectorData.SectorControl.FRIENDLY:
				_produce_for_sector(s, true)
			SectorData.SectorControl.ENEMY:
				_produce_for_sector(s, false)
			# Contested: no production


func _produce_for_sector(s: SectorData, friendly_side: bool) -> void:
	var fleet: Dictionary = s.friendly_fleet if friendly_side else s.enemy_fleet
	var caps: Dictionary = s.garrison_cap()
	# Budget = strategic_value * 2. Points are spread to keep classes filling
	# in proportion to their caps: each buy goes to the affordable, under-cap
	# class with the lowest fill ratio (count/cap). Ties resolve cheapest-first
	# via the PRODUCTION_ORDER scan order, so a fresh sector lays frigates
	# before destroyers before cruisers, but never saturates frigates first.
	var points: int = s.strategic_value * 2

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

	s.recompute_strength()


# ---------------------------------------------------------------------------
# Migration — frontline pull
# ---------------------------------------------------------------------------

func _migrate_to_front() -> void:
	# For each contested sector, each adjacent same-side sector that has at
	# least one frigate transfers 1 frigate forward (one transfer per donor).
	for i in sectors.size():
		var target: SectorData = sectors[i]
		if target.control != SectorData.SectorControl.CONTESTED:
			continue
		for nb_idx in target.adjacent_indices:
			var donor: SectorData = sectors[nb_idx]
			match donor.control:
				SectorData.SectorControl.FRIENDLY:
					_transfer_frigate(donor, target, true)
				SectorData.SectorControl.ENEMY:
					_transfer_frigate(donor, target, false)


func _transfer_frigate(donor: SectorData, target: SectorData, friendly_side: bool) -> void:
	var donor_fleet: Dictionary = donor.friendly_fleet if friendly_side else donor.enemy_fleet
	var target_fleet: Dictionary = target.friendly_fleet if friendly_side else target.enemy_fleet
	if int(donor_fleet.get("frigates", 0)) <= 0:
		return
	donor_fleet["frigates"] = int(donor_fleet["frigates"]) - 1
	target_fleet["frigates"] = int(target_fleet.get("frigates", 0)) + 1
	donor.recompute_strength()
	target.recompute_strength()


# ---------------------------------------------------------------------------
# Pressure / flip resolution
# ---------------------------------------------------------------------------

func _resolve_pressure() -> void:
	for i in sectors.size():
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
		emit_signal("sector_control_changed", idx, s.control)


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

	if new_tier != supply_tier:
		supply_tier = new_tier
		emit_signal("supply_tier_changed", supply_tier)


func _check_hq() -> void:
	for s in sectors:
		if s.is_hq and s.control == SectorData.SectorControl.ENEMY:
			emit_signal("hq_lost")
			print("[WarState] *** HQ LOST — CAMPAIGN OVER ***")
			return


func _count_control(c: int) -> int:
	var n := 0
	for s in sectors:
		if s.control == c:
			n += 1
	return n
