extends Node

# =============================================================================
#  SaveManager — serialises / deserialises all persistent game state to JSON.
#
#  Save file: user://save.json (SAVE_PATH; overridable via save_path for tests)
#  Auto-save: persistent-hub milestones — jump (tick_war_for_jump), drydock
#             repair, shop purchase, and mission resolution (apply_mission_outcome).
#  Auto-load: explicit only — MainMenu's LOAD GAME button calls load_game().
# =============================================================================

const Factions = preload("res://scripts/data/Factions.gd")

const SAVE_PATH    := "user://save.json"
# Where a test or tool run saves when it did not pick its own file.
const TOOL_SAVE_PATH := "user://tool_save.json"
# Active save file. Production keeps SAVE_PATH. Any run started from a test
# scene or a --script tool starts on TOOL_SAVE_PATH instead (is_tool_run), so a
# tool that forgets to redirect still never touches the player's campaign; a
# tool or runner may then point it at its own throwaway file.
var save_path: String = TOOL_SAVE_PATH if is_tool_run(OS.get_cmdline_args()) else SAVE_PATH
# v3: adds support_carriers to enemy_fleet / friendly_fleet. v1/v2 saves are
# read by defaulting the missing key to 0 — the deserialiser only copies
# keys that exist in the saved dict, so SectorData's default 0 stands.
# v4: adds per-sector `scanned` intel flag; missing in older saves defaults to
# `control != ENEMY` so legacy campaigns surface the same starting intel.
# v5: adds wing armory state — weapon_choices and mods on each wing, perks
# and perk_picks_available on each pilot, and GameManager.owned_mods.
# Older saves load with empty arrays (stock loadout, no mods, no perks).
# v6: adds GameManager.owned_variants (slot_class -> [variant_id ...]) for
# globally-unlocked weapon variants. Missing in v1–v5 → empty dict.
# v8: adds SectorData.production_debit (LOGISTIC_STRIKE production penalty).
# Missing in v1–v7 → 0 (no debt). v7 reserved.
# v9: adds WarStateManager.supply_credit (ESCORT_RESUPPLY logistics nudge,
# decay 1/tick) and intel_reveal (sector_idx -> remaining ticks). Missing in
# v1–v8 → 0.0 / {} respectively.
# v10: persistent-hub refactor. Adds GameManager.current_sector_idx (carrier
# location → HQ on legacy load), designated_target_idx / designated_mission_type
# (mission designation → -1 / 0), drydock_in_progress (→ false), and the
# now-persistent deployed_wing_indices / reserve_wing_indices (→ default loadout
# if both empty), plus WarStateManager.periodic_tick_elapsed (→ 0.0). All missing
# in v1–v9 fall back to these defaults; current/target indices are clamped
# against the loaded sector count.
# v11: multi-commander campaign — the "commanders" registry and local_peer_id.
# Missing in v1–v10 → empty registry (legacy single-player off the flat fields).
# v12: factions (specs/factions.md §3). Adds GameManager.faction ("game"),
# WarStateManager.side_factions ("war"), and `faction` on every commander and
# every wing. Missing in v1–v11 → 0 everywhere: an older save loads as the
# Federation on both sides. An id the registry does not know also loads as 0.
const SAVE_VERSION := 12


# True when the process was started as a test or tool rather than the game:
# a `--script` / `-s` SceneTree tool, or a scene / script under res://tests/
# run directly (`godot res://tests/TestRunner.tscn`, the editor's "run this
# scene" on a test scene). The game itself starts with neither.
static func is_tool_run(args: PackedStringArray) -> bool:
	for a: String in args:
		if a == "--script" or a == "-s" or a.begins_with("res://tests/"):
			return true
	return false


func has_save() -> bool:
	return FileAccess.file_exists(save_path)


func delete_save() -> void:
	if FileAccess.file_exists(save_path):
		DirAccess.remove_absolute(save_path)
		print("[Save] Save file deleted.")


# ---------------------------------------------------------------------------
# Save
# ---------------------------------------------------------------------------

func save_game() -> void:
	# Sync the local human's flat fields into its PlayerState so the persisted
	# commander registry agrees with the flat "game" block (multi-commander — v11).
	if GameManager.players.has(GameManager.local_peer_id):
		GameManager.push_local_to_state(GameManager.local_peer_id)

	# Networked match: nobody writes the campaign save (§11.9 hazard 7). Every
	# autosave point (jump, drydock, mission outcome, battle result) runs on the
	# sim tick on every client, and the single save slot belongs to the
	# single-player campaign — a match must not clobber it. Host save / resume of
	# a campaign match is a later work package (WP4b). The mirror above still
	# runs: callers rely on it to keep the local PlayerState current.
	if NetManager.is_active():
		return

	var wings_data: Array = []
	for w in GameManager.wings:
		wings_data.append(_ser_wing(w))

	var sectors_data: Array = []
	for s in WarStateManager.sectors:
		sectors_data.append(_ser_sector(s))

	# v11 — commander registry (humans + bots, both sides). Empty in a legacy
	# single-player campaign started via new_campaign (no match setup).
	var commanders_data: Array = []
	for pid in GameManager.players:
		commanders_data.append(_ser_player(GameManager.players[pid]))

	var data := {
		"version": SAVE_VERSION,
		"game": {
			"faction":             GameManager.faction,   # v12
			"carrier_class":       int(GameManager.carrier_class),
			"carrier_hull_pct":    GameManager.carrier_hull_pct,
			"missions_succeeded":  GameManager.missions_succeeded,
			"fuel":                GameManager.fuel,
			"rockets":             GameManager.rockets,
			"torpedoes":           GameManager.torpedoes,
			"munitions":           GameManager.munitions,
			"score":               GameManager.score,
			"owned_mods":          GameManager.owned_mods.duplicate(),
			"owned_variants":      _ser_owned_variants(GameManager.owned_variants),
			"wings":               wings_data,
			# v10 — persistent-hub flow
			"current_sector_idx":      GameManager.current_sector_idx,
			"designated_target_idx":   GameManager.designated_target_idx,
			"designated_mission_type": GameManager.designated_mission_type,
			"drydock_in_progress":     GameManager.drydock_in_progress,
			"deployed_wing_indices":   Array(GameManager.deployed_wing_indices),
			"reserve_wing_indices":    Array(GameManager.reserve_wing_indices),
		},
		"war": {
			"supply_tier":    WarStateManager.supply_tier,
			"war_tick_count": WarStateManager.war_tick_count,
			"campaign_seed":  WarStateManager.campaign_seed,
			"campaign_size":  WarStateManager.campaign_size,
			"side_factions":  [WarStateManager.side_faction(0), WarStateManager.side_faction(1)],   # v12
			"supply_credit":  WarStateManager.supply_credit,
			"intel_reveal":   _ser_intel_reveal(WarStateManager.intel_reveal),
			"periodic_tick_elapsed": WarStateManager.periodic_tick_elapsed,
			"sectors":        sectors_data,
		},
		# v11 — multi-commander campaign registry.
		"commanders":   commanders_data,
		"local_peer_id": GameManager.local_peer_id,
	}

	var file := FileAccess.open(save_path, FileAccess.WRITE)
	if file == null:
		push_error("[Save] Cannot open save file for writing: " + save_path)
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
	if not FileAccess.file_exists(save_path):
		return false

	var file := FileAccess.open(save_path, FileAccess.READ)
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
	if ver != SAVE_VERSION and ver != 1 and ver != 2 and ver != 3 and ver != 4 \
			and ver != 5 and ver != 6 and ver != 8 and ver != 9 and ver != 10 \
			and ver != 11:
		push_error("[Save] Save version mismatch (got %d, expected %d)." % [
			ver, SAVE_VERSION])
		return false

	var g: Dictionary = data.get("game", {})
	var w: Dictionary = data.get("war",  {})

	# ── Restore GameManager ───────────────────────────────────────────────
	GameManager.faction            = _des_faction(g.get("faction", 0))   # v12; older → Federation
	GameManager.carrier_class      = g.get("carrier_class",      0) as GameManager.CarrierClass
	GameManager.carrier_hull_pct   = g.get("carrier_hull_pct",   1.0)
	GameManager.missions_succeeded = g.get("missions_succeeded",  0)
	GameManager.fuel               = g.get("fuel",      1.0)
	GameManager.rockets            = g.get("rockets",   1.0)
	GameManager.torpedoes          = g.get("torpedoes", 1.0)
	GameManager.munitions          = g.get("munitions", 1.0)
	GameManager.score              = g.get("score",     0)
	GameManager.owned_mods         = (g.get("owned_mods", []) as Array).duplicate()
	GameManager.owned_variants     = _des_owned_variants(g.get("owned_variants", {}))

	# v10 persistent-hub fields — lenient defaults for v1–v9. current_sector_idx
	# and designated_target_idx are clamped against the loaded sector count below
	# (after WarStateManager.sectors is populated).
	GameManager.current_sector_idx      = int(g.get("current_sector_idx", -1))
	GameManager.designated_target_idx   = int(g.get("designated_target_idx", -1))
	GameManager.designated_mission_type = int(g.get("designated_mission_type", 0))
	# A save landing mid-drydock loads as cancelled.
	GameManager.drydock_in_progress     = false
	GameManager.designated_mission      = null
	GameManager.deployed_wing_indices   = _des_int_array(g.get("deployed_wing_indices", []))
	GameManager.reserve_wing_indices    = _des_int_array(g.get("reserve_wing_indices",  []))

	GameManager.wings.clear()
	for wd in g.get("wings", []):
		GameManager.wings.append(_des_wing(wd))

	# ── Restore WarStateManager ───────────────────────────────────────────
	WarStateManager.supply_tier    = w.get("supply_tier",    4)
	WarStateManager.war_tick_count = w.get("war_tick_count", 0)
	WarStateManager.campaign_seed  = w.get("campaign_seed",  0)
	WarStateManager.campaign_size  = w.get("campaign_size",  30)
	# v12 — lenient default for v1–v11: both sides fly the Federation.
	var side_f: Array = w.get("side_factions", []) as Array
	WarStateManager.side_factions  = [
		_des_faction(side_f[0] if side_f.size() > 0 else 0),
		_des_faction(side_f[1] if side_f.size() > 1 else 0),
	]
	# v9 fields — lenient defaults for v1–v8.
	WarStateManager.supply_credit  = float(w.get("supply_credit", 0.0))
	WarStateManager.intel_reveal   = _des_intel_reveal(w.get("intel_reveal", {}))
	# v10 — periodic war-tick accumulator.
	WarStateManager.periodic_tick_elapsed = float(w.get("periodic_tick_elapsed", 0.0))

	WarStateManager.sectors.clear()
	for sd in w.get("sectors", []):
		var s := _des_sector(sd)
		s.recompute_strength()
		WarStateManager.sectors.append(s)

	# ── Persistent-hub post-restore reconciliation (needs sectors populated) ──
	var n := WarStateManager.sectors.size()
	# Carrier location: default to / clamp onto HQ for legacy or out-of-range.
	if GameManager.current_sector_idx < 0 or GameManager.current_sector_idx >= n:
		GameManager.current_sector_idx = WarStateManager.hq_index()
	WarStateManager.set_current_sector(GameManager.current_sector_idx)
	# Designated target: drop if stale/out-of-range.
	if GameManager.designated_target_idx >= n:
		GameManager.designated_target_idx = -1
	# Loadout indices: drop stale entries; fall back to default if none survive.
	GameManager.deployed_wing_indices = _valid_wing_indices(GameManager.deployed_wing_indices)
	GameManager.reserve_wing_indices  = _valid_wing_indices(GameManager.reserve_wing_indices)
	if GameManager.deployed_wing_indices.is_empty() and GameManager.reserve_wing_indices.is_empty():
		GameManager.set_default_loadout()

	# ── Commander registry (v11) ─────────────────────────────────────────────
	# Rebuild GameManager.players from the persisted commanders. Pre-v11 saves
	# have no "commanders" key → the registry stays empty (legacy single-player
	# operates off the flat fields, exactly as before). ai_scratch (bot routes)
	# is NOT persisted — bots re-plan on the next round. occupied_sectors is
	# runtime-only and rebuilt by the conductor each round.
	GameManager.players.clear()
	GameManager.local_peer_id = int(data.get("local_peer_id", 0))
	for cd in data.get("commanders", []):
		var ps := _des_player(cd)
		# Clamp the commander's position against the loaded sector count.
		if ps.current_sector_idx < 0 or ps.current_sector_idx >= n:
			ps.current_sector_idx = (WarStateManager.hq_index() if ps.side == 0
				else WarStateManager.enemy_origin_index())
		if ps.designated_target_idx >= n:
			ps.designated_target_idx = -1
		GameManager.players[ps.peer_id] = ps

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

func _ser_owned_variants(d: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in d:
		out[String(k)] = (d[k] as Array).duplicate()
	return out


func _ser_intel_reveal(d: Dictionary) -> Dictionary:
	# JSON object keys must be strings — stringify sector indices.
	var out: Dictionary = {}
	for k in d:
		out[str(k)] = int(d[k])
	return out


func _des_intel_reveal(d: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in d:
		out[int(k)] = int(d[k])
	return out


func _des_int_array(a) -> Array:
	var out: Array = []
	if a is Array:
		for v in a:
			out.append(int(v))
	return out


# Keep only indices that point at an operational wing in the current roster.
func _valid_wing_indices(a: Array) -> Array:
	var out: Array = []
	for idx in a:
		var i := int(idx)
		if i >= 0 and i < GameManager.wings.size():
			out.append(i)
	return out


func _des_owned_variants(d: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for k in d:
		var arr: Array = []
		for vid in (d[k] as Array):
			arr.append(String(vid))
		out[String(k)] = arr
	return out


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
		"perks":                   p.perks.duplicate(),
		"perk_picks_available":    p.perk_picks_available,
		"is_captain":              p.is_captain,
	}


func _ser_wing(w: WingData) -> Dictionary:
	return {
		"wing_type":      int(w.wing_type),
		"faction":        w.faction,   # v12
		"bay_index":      w.bay_index,
		"craft_count":    w.craft_count,
		"max_craft":      w.max_craft,
		"model_variant":  w.model_variant,
		"weapon_choices": w.weapon_choices.duplicate(),
		"mods":           w.mods.duplicate(),
		"pilot":          _ser_pilot(w.pilot),
	}


# Serialize a commander's PlayerState (v11). ai_scratch is intentionally omitted
# (bot routes regenerate on load); side/is_bot/commander_id are identity set at
# seat assignment. Wings reuse the shared _ser_wing path.
func _ser_player(ps: PlayerState) -> Dictionary:
	var wings_data: Array = []
	for w in ps.wings:
		wings_data.append(_ser_wing(w))
	return {
		"peer_id":                 ps.peer_id,
		"team":                    ps.team,
		"side":                    ps.side,
		"is_bot":                  ps.is_bot,
		"commander_id":            ps.commander_id,
		"display_name":            ps.display_name,
		"faction":                 ps.faction,   # v12
		"carrier_class":           ps.carrier_class,
		"carrier_hull_pct":        ps.carrier_hull_pct,
		"missions_succeeded":      ps.missions_succeeded,
		"fuel":                    ps.fuel,
		"rockets":                 ps.rockets,
		"torpedoes":               ps.torpedoes,
		"munitions":               ps.munitions,
		"score":                   ps.score,
		"current_sector_idx":      ps.current_sector_idx,
		"designated_target_idx":   ps.designated_target_idx,
		"designated_mission_type": ps.designated_mission_type,
		"owned_mods":              ps.owned_mods.duplicate(),
		"owned_variants":          _ser_owned_variants(ps.owned_variants),
		"deployed_wing_indices":   Array(ps.deployed_wing_indices),
		"reserve_wing_indices":    Array(ps.reserve_wing_indices),
		"wings":                   wings_data,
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
		"scanned":          s.scanned,
		"adjacent_indices": Array(s.adjacent_indices),
		"production_credit": s.production_credit,
		"production_debit":  s.production_debit,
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
	p.perks                   = (d.get("perks", []) as Array).duplicate()
	p.perk_picks_available    = int(d.get("perk_picks_available", 0))
	p.is_captain              = bool(d.get("is_captain", false))
	return p


# A saved faction id → a Factions.Id the registry knows (v12). Anything else —
# a missing key on an older save, a hand-edited or newer-build id — is the
# Federation, so a load can never produce a unit of an unknown faction.
func _des_faction(v) -> int:
	var id: int = int(v)
	return id if Factions.is_valid(id) else Factions.DEFAULT


func _des_wing(d: Dictionary) -> WingData:
	var w := WingData.new()
	w.wing_type      = int(d.get("wing_type",     1)) as WingData.WingType
	w.faction        = _des_faction(d.get("faction", 0))   # v12; older → Federation
	w.bay_index      = int(d.get("bay_index",     0))
	w.craft_count    = int(d.get("craft_count",   0))
	w.max_craft      = int(d.get("max_craft",     1))
	# Wing size is fixed per airframe (no upgrades). Normalize legacy saves
	# where craft_count / max_craft were variable: lock max to the fixed value
	# and bump undersized wings up to it for free.
	var fixed: int = WingData.FIXED_CRAFT.get(w.wing_type, w.max_craft)
	w.max_craft   = fixed
	w.craft_count = clampi(w.craft_count, 0, fixed)
	if w.craft_count > 0 and w.craft_count < fixed:
		w.craft_count = fixed
	w.model_variant  = int(d.get("model_variant", 0))
	w.weapon_choices = (d.get("weapon_choices", []) as Array).duplicate()
	w.mods           = (d.get("mods",           []) as Array).duplicate()
	w.pilot          = _des_pilot(d.get("pilot", {}))
	# Backward compat for pre-captain saves: capital wings always have is_captain.
	if w.pilot != null and w.is_capital():
		w.pilot.is_captain = true
	return w


# Deserialize a commander's PlayerState (v11). ai_scratch defaults empty (bots
# re-plan next round). Wings reuse _des_wing.
func _des_player(d: Dictionary) -> PlayerState:
	var ps := PlayerState.new()
	ps.peer_id                 = int(d.get("peer_id", 0))
	ps.team                    = int(d.get("team", 0))
	ps.side                    = int(d.get("side", 0))
	ps.is_bot                  = bool(d.get("is_bot", false))
	ps.commander_id            = int(d.get("commander_id", ps.peer_id))
	ps.display_name            = String(d.get("display_name", ""))
	ps.faction                 = _des_faction(d.get("faction", 0))   # v12; older → Federation
	ps.carrier_class           = int(d.get("carrier_class", 0))
	ps.carrier_hull_pct        = float(d.get("carrier_hull_pct", 1.0))
	ps.missions_succeeded      = int(d.get("missions_succeeded", 0))
	ps.fuel                    = float(d.get("fuel", 1.0))
	ps.rockets                 = float(d.get("rockets", 1.0))
	ps.torpedoes               = float(d.get("torpedoes", 1.0))
	ps.munitions               = float(d.get("munitions", 1.0))
	ps.score                   = int(d.get("score", 0))
	ps.current_sector_idx      = int(d.get("current_sector_idx", -1))
	ps.designated_target_idx   = int(d.get("designated_target_idx", -1))
	ps.designated_mission_type = int(d.get("designated_mission_type", 0))
	ps.owned_mods              = (d.get("owned_mods", []) as Array).duplicate()
	ps.owned_variants          = _des_owned_variants(d.get("owned_variants", {}))
	ps.deployed_wing_indices   = _des_int_array(d.get("deployed_wing_indices", []))
	ps.reserve_wing_indices    = _des_int_array(d.get("reserve_wing_indices", []))
	ps.ai_scratch              = {}
	ps.wings = []
	for wd in d.get("wings", []):
		ps.wings.append(_des_wing(wd))
	return ps


func _des_sector(d: Dictionary) -> SectorData:
	var s := SectorData.new()
	s.sector_name       = d.get("sector_name",  "")
	s.position          = Vector2(d.get("pos_x", 0.0), d.get("pos_y", 0.0))
	s.control           = int(d.get("control",         1)) as SectorData.SectorControl
	s.strategic_value   = int(d.get("strategic_value", 1))
	s.is_hq             = d.get("is_hq",            false)
	s.is_enemy_origin   = d.get("is_enemy_origin",  false)
	# Legacy default: sectors held or contested by us were always visible.
	s.scanned           = d.get("scanned",
		s.control != SectorData.SectorControl.ENEMY)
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

	# Production point carryover (added post-v6). Pre-carryover saves default to 0.
	s.production_credit = int(d.get("production_credit", 0))
	# LOGISTIC_STRIKE penalty counter. Missing in pre-LOGISTIC saves → 0 (no debt).
	s.production_debit  = int(d.get("production_debit",  0))

	# Strength floats are derived from the fleet dicts (v2 schema).
	s.recompute_strength()
	return s
