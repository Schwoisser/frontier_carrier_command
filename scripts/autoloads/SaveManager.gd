extends Node

# =============================================================================
#  SaveManager — serialises / deserialises all persistent game state to JSON.
#
#  Save file: user://save.json
#  Auto-save: triggered by GameManager.return_to_base()
#  Auto-load: attempted by BaseScreen._ready() on first boot
# =============================================================================

const SAVE_PATH    := "user://save.json"
# v2: drops enemy_strength / friendly_strength from sectors. Strength is now
# derived from enemy_fleet / friendly_fleet via SectorData.recompute_strength
# on load. v1 saves are still readable — the floats on disk are ignored.
const SAVE_VERSION := 2


func has_save() -> bool:
	return FileAccess.file_exists(SAVE_PATH)


func delete_save() -> void:
	if FileAccess.file_exists(SAVE_PATH):
		DirAccess.remove_absolute(SAVE_PATH)
		print("[Save] Save file deleted.")


# ---------------------------------------------------------------------------
# Save
# ---------------------------------------------------------------------------

func save_game() -> void:
	var wings_data: Array = []
	for w in GameManager.wings:
		wings_data.append(_ser_wing(w))

	var sectors_data: Array = []
	for s in WarStateManager.sectors:
		sectors_data.append(_ser_sector(s))

	var data := {
		"version": SAVE_VERSION,
		"game": {
			"carrier_class":       int(GameManager.carrier_class),
			"carrier_hull_pct":    GameManager.carrier_hull_pct,
			"missions_succeeded":  GameManager.missions_succeeded,
			"fuel":                GameManager.fuel,
			"rockets":             GameManager.rockets,
			"torpedoes":           GameManager.torpedoes,
			"munitions":           GameManager.munitions,
			"score":               GameManager.score,
			"wings":               wings_data,
		},
		"war": {
			"supply_tier":    WarStateManager.supply_tier,
			"war_tick_count": WarStateManager.war_tick_count,
			"campaign_seed":  WarStateManager.campaign_seed,
			"campaign_size":  WarStateManager.campaign_size,
			"sectors":        sectors_data,
		},
	}

	var file := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if file == null:
		push_error("[Save] Cannot open save file for writing: " + SAVE_PATH)
		return
	file.store_string(JSON.stringify(data, "\t"))
	file.close()
	print("[Save] Saved — tick %d  score %d  missions %d" % [
		WarStateManager.war_tick_count,
		GameManager.score,
		GameManager.missions_succeeded,
	])


# ---------------------------------------------------------------------------
# Load
# ---------------------------------------------------------------------------

func load_game() -> bool:
	if not FileAccess.file_exists(SAVE_PATH):
		return false

	var file := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if file == null:
		push_error("[Save] Cannot open save file for reading.")
		return false
	var text := file.get_as_text()
	file.close()

	var parsed = JSON.parse_string(text)
	if parsed == null or not parsed is Dictionary:
		push_error("[Save] Save file is corrupt or unreadable.")
		return false

	var data: Dictionary = parsed
	var ver: int = int(data.get("version", 0))
	if ver != SAVE_VERSION and ver != 1:
		push_error("[Save] Save version mismatch (got %d, expected %d)." % [
			ver, SAVE_VERSION])
		return false

	var g: Dictionary = data.get("game", {})
	var w: Dictionary = data.get("war",  {})

	# ── Restore GameManager ───────────────────────────────────────────────
	GameManager.carrier_class      = g.get("carrier_class",      0) as GameManager.CarrierClass
	GameManager.carrier_hull_pct   = g.get("carrier_hull_pct",   1.0)
	GameManager.missions_succeeded = g.get("missions_succeeded",  0)
	GameManager.fuel               = g.get("fuel",      1.0)
	GameManager.rockets            = g.get("rockets",   1.0)
	GameManager.torpedoes          = g.get("torpedoes", 1.0)
	GameManager.munitions          = g.get("munitions", 1.0)
	GameManager.score              = g.get("score",     0)

	GameManager.wings.clear()
	for wd in g.get("wings", []):
		GameManager.wings.append(_des_wing(wd))

	# ── Restore WarStateManager ───────────────────────────────────────────
	WarStateManager.supply_tier    = w.get("supply_tier",    4)
	WarStateManager.war_tick_count = w.get("war_tick_count", 0)
	WarStateManager.campaign_seed  = w.get("campaign_seed",  0)
	WarStateManager.campaign_size  = w.get("campaign_size",  30)

	WarStateManager.sectors.clear()
	for sd in w.get("sectors", []):
		var s := _des_sector(sd)
		s.recompute_strength()
		WarStateManager.sectors.append(s)

	print("[Save] Loaded — tick %d  score %d  %d sectors  %d wings" % [
		WarStateManager.war_tick_count,
		GameManager.score,
		WarStateManager.sectors.size(),
		GameManager.wings.size(),
	])
	return true


# ---------------------------------------------------------------------------
# Serialisers
# ---------------------------------------------------------------------------

func _ser_pilot(p: PilotData) -> Dictionary:
	if p == null:
		return {}
	return {
		"pilot_name":              p.pilot_name,
		"callsign":                p.callsign,
		"kills":                   p.kills,
		"missions_flown":          p.missions_flown,
		"xp":                      p.xp,
		"skill_level":             p.skill_level,
		"status":                  int(p.status),
		"wound_missions_remaining": p.wound_missions_remaining,
	}


func _ser_wing(w: WingData) -> Dictionary:
	return {
		"wing_type":     int(w.wing_type),
		"bay_index":     w.bay_index,
		"craft_count":   w.craft_count,
		"max_craft":     w.max_craft,
		"model_variant": w.model_variant,
		"pilot":         _ser_pilot(w.pilot),
	}


func _ser_sector(s: SectorData) -> Dictionary:
	# enemy_strength / friendly_strength are derived from the fleet dicts and
	# recomputed on load; not persisted (v2 schema).
	return {
		"sector_name":      s.sector_name,
		"pos_x":            s.position.x,
		"pos_y":            s.position.y,
		"control":          int(s.control),
		"strategic_value":  s.strategic_value,
		"is_hq":            s.is_hq,
		"is_enemy_origin":  s.is_enemy_origin,
		"enemy_fleet":      s.enemy_fleet.duplicate(),
		"friendly_fleet":   s.friendly_fleet.duplicate(),
		"adjacent_indices": Array(s.adjacent_indices),
	}


# ---------------------------------------------------------------------------
# Deserialisers
# ---------------------------------------------------------------------------

func _des_pilot(d: Dictionary) -> PilotData:
	if d.is_empty():
		return null
	var p := PilotData.new()
	p.pilot_name              = d.get("pilot_name", "")
	p.callsign                = d.get("callsign",   "")
	p.kills                   = int(d.get("kills",           0))
	p.missions_flown          = int(d.get("missions_flown",  0))
	p.xp                      = int(d.get("xp",              0))
	p.skill_level             = int(d.get("skill_level",     1))
	p.status                  = int(d.get("status",          0)) as PilotData.Status
	p.wound_missions_remaining = int(d.get("wound_missions_remaining", 0))
	return p


func _des_wing(d: Dictionary) -> WingData:
	var w := WingData.new()
	w.wing_type     = int(d.get("wing_type",     1)) as WingData.WingType
	w.bay_index     = int(d.get("bay_index",     0))
	w.craft_count   = int(d.get("craft_count",   0))
	w.max_craft     = int(d.get("max_craft",     1))
	w.model_variant = int(d.get("model_variant", 0))
	w.pilot         = _des_pilot(d.get("pilot", {}))
	return w


func _des_sector(d: Dictionary) -> SectorData:
	var s := SectorData.new()
	s.sector_name       = d.get("sector_name",  "")
	s.position          = Vector2(d.get("pos_x", 0.0), d.get("pos_y", 0.0))
	s.control           = int(d.get("control",         1)) as SectorData.SectorControl
	s.strategic_value   = int(d.get("strategic_value", 1))
	s.is_hq             = d.get("is_hq",            false)
	s.is_enemy_origin   = d.get("is_enemy_origin",  false)
	# Strength floats are derived from fleets — recompute_strength runs after
	# the fleet dicts are restored below.

	# Fleet dicts — ensure integer values after JSON round-trip
	var ef: Dictionary = d.get("enemy_fleet", {})
	for k in ef:
		s.enemy_fleet[k] = int(ef[k])
	var ff: Dictionary = d.get("friendly_fleet", {})
	for k in ff:
		s.friendly_fleet[k] = int(ff[k])

	# Typed Array[int] adjacency
	s.adjacent_indices.clear()
	for idx in d.get("adjacent_indices", []):
		s.adjacent_indices.append(int(idx))

	# Strength floats are derived from the fleet dicts (v2 schema).
	s.recompute_strength()
	return s
