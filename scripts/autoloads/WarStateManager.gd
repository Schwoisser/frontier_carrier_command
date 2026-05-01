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
const FLIP_RATIO      := 1.8    # attacker needs this multiple of strength to flip
const ENEMY_REINFORCE := 0.4    # enemy adds this fraction of strength per tick near origin
const FRIENDLY_REINFORCE_BASE := 0.3  # friendly reinforcement at tier 4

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
		_enemy_reinforces()
		_friendly_reinforces()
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


func apply_mission_result(sector_idx: int, friendly_delta: float, enemy_delta: float) -> void:
	var s: SectorData = sectors[sector_idx]
	_modify_strength(s, true,  friendly_delta)
	_modify_strength(s, false, enemy_delta)
	s.recompute_strength()
	_evaluate_flip(sector_idx)
	_recompute_supply_tier()


func sector_summary(idx: int) -> String:
	var s: SectorData = sectors[idx]
	return "[%s] %s | %s | E:%.1f F:%.1f | Threat:%s | Links:%s" % [
		s.control_label(), s.sector_name,
		"HQ" if s.is_hq else ("ORIGIN" if s.is_enemy_origin else ""),
		s.enemy_strength, s.friendly_strength,
		s.threat_level(),
		str(s.adjacent_indices)
	]


func print_war_map() -> void:
	print("=== WAR MAP (tick %d) ===" % war_tick_count)
	for i in sectors.size():
		print(sector_summary(i))


# ---------------------------------------------------------------------------
# Private
# ---------------------------------------------------------------------------

func _enemy_reinforces() -> void:
	# Enemy pushes strength outward from enemy_origin each tick
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.ENEMY:
			continue
		var reinforce := s.enemy_strength * ENEMY_REINFORCE
		# Bleed a fraction into adjacent contested/friendly sectors
		for nb_idx in s.adjacent_indices:
			var nb: SectorData = sectors[nb_idx]
			if nb.control != SectorData.SectorControl.ENEMY:
				nb.enemy_strength += reinforce * 0.3
				nb.recompute_strength()


func _friendly_reinforces() -> void:
	var rate := FRIENDLY_REINFORCE_BASE * (supply_tier / 4.0)
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.control != SectorData.SectorControl.FRIENDLY:
			continue
		s.friendly_strength += s.friendly_strength * rate
		s.recompute_strength()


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


func _modify_strength(s: SectorData, friendly: bool, delta: float) -> void:
	if friendly:
		s.friendly_strength = maxf(0.0, s.friendly_strength + delta)
	else:
		s.enemy_strength = maxf(0.0, s.enemy_strength + delta)
