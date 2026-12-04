extends Node

# =============================================================================
#  PerfBench — synthetic 200-unit BATTLE benchmark.
#
#  Runs in a real scene tree (TacticalView is a Node2D, not RefCounted) and
#  needs the GameManager / WarStateManager autoloads. Execute with:
#
#      godot --headless tests/perf/PerfBench.tscn
#
#  The bench seeds a heavy-capital BATTLE in a sector adjacent to HQ, mounts
#  TacticalView, lets it warm up, samples N frames, and prints the phase
#  report. Headless Godot still runs _process / _draw — actual GPU submission
#  is a no-op in this mode but the CPU-side iteration (which dominates) is
#  exercised normally.
# =============================================================================

const WARMUP_FRAMES := 60
const SAMPLE_FRAMES := 180   # 3 s worth at 60 fps; large enough for p95


func _ready() -> void:
	print("\n[BENCH] starting synthetic BATTLE perf bench …")

	# Bring up a deterministic campaign.
	GameManager.new_campaign(35, 12345)

	# Find a sector adjacent to HQ to make CONTESTED with a heavy fleet on
	# both sides. BATTLE selection requires ≥1 heavy capital per side, so we
	# pile cruisers + a support carrier on each.
	var sectors: Array = WarStateManager.sectors
	var hq_idx := -1
	for i in sectors.size():
		var s: SectorData = sectors[i]
		if s.is_hq:
			hq_idx = i
			break
	if hq_idx < 0:
		push_error("[BENCH] HQ sector not found")
		get_tree().quit(1)
		return

	var battle_idx := -1
	for nb in (sectors[hq_idx] as SectorData).adjacent_indices:
		var s: SectorData = sectors[nb]
		# Prefer a non-HQ neighbour we can stamp CONTESTED.
		if s.is_hq:
			continue
		s.control = SectorData.SectorControl.CONTESTED
		s.friendly_fleet = {
			"frigates":         12,
			"destroyers":       6,
			"cruisers":         3,
			"support_carriers": 2,
			"carriers":         0,
		}
		s.enemy_fleet = {
			"frigates":         12,
			"destroyers":       6,
			"cruisers":         3,
			"support_carriers": 2,
			"carriers":         0,
		}
		s.recompute_strength()
		battle_idx = nb
		break
	if battle_idx < 0:
		push_error("[BENCH] no HQ-adjacent sector available")
		get_tree().quit(1)
		return

	var m := MissionData.new()
	m.mission_type            = MissionData.MissionType.BATTLE
	m.target_sector_idx       = battle_idx
	m.archetype               = 0   # MIXED_SCRAP
	m.difficulty              = 5
	# MissionData.threat_level is a String label ("CLEAR" / "LOW" / … ), not a
	# 1-5 int — it changed shape after this bench was written, which left the
	# bench failing to parse and therefore silently unrunnable.
	m.threat_level            = "SEVERE"
	m.primary_objective       = "Bench"
	m.secondary_objective     = "Bench"
	m.generated_reason        = "Synthetic perf bench"
	m.recommended_wings       = []
	m.enemy_fleet_snapshot    = (sectors[battle_idx] as SectorData).enemy_fleet.duplicate()
	m.friendly_fleet_snapshot = (sectors[battle_idx] as SectorData).friendly_fleet.duplicate()
	GameManager.current_mission = m

	# Mount the real TacticalView scene.
	var tv_scene := load("res://scenes/TacticalView.tscn") as PackedScene
	if tv_scene == null:
		push_error("[BENCH] TacticalView.tscn not found")
		get_tree().quit(1)
		return
	var tv: Node = tv_scene.instantiate()
	add_child(tv)

	# Let _ready run and _spawn_all populate _units.
	await get_tree().process_frame
	var n_units: int = (tv.get("_units") as Dictionary).size()
	print("[BENCH] mounted TacticalView — initial units = %d" % n_units)

	# Warm-up so spawn waves stabilise and the spatial-hash / projectile-bucket
	# steady states are reached before sampling.
	for i in WARMUP_FRAMES:
		await get_tree().process_frame

	# Drive the camera to a fixed strategic zoom for reproducible draw cost.
	tv.set("cam_zoom", 0.16)

	for i in SAMPLE_FRAMES:
		await get_tree().process_frame

	print("[BENCH] sampled %d frames at zoom 0.16 — dumping perf:" % SAMPLE_FRAMES)
	tv.call("_perf_dump")

	# Zoomed-out pass — exercises the LOW_ZOOM_GATE cull paths.
	tv.set("_perf_samples", {})
	tv.set("cam_zoom", 0.06)
	for i in SAMPLE_FRAMES:
		await get_tree().process_frame
	print("[BENCH] sampled %d frames at zoom 0.06 (zoom-cull active):" % SAMPLE_FRAMES)
	tv.call("_perf_dump")

	get_tree().quit()
