extends Node

# =============================================================================
#  BackdropShowcase — screenshots of every space-backdrop region, for
#  eyeballing (scripts/render/SpaceBackdrop.gd, specs/backgrounds.md).
#
#  Needs a real renderer (not --headless). From the project root:
#
#      godot --path . res://tests/tools/BackdropShowcase.tscn -- --out DIR
#
#  Starts one live BATTLE (so ships, outlines, beams and the HUD are on top),
#  then forces each region in turn and writes into DIR (default
#  user://backdrop_showcase/):
#    <region>_z<zoom>.png   each region at 3 zooms
#    fade_<a>_<b>.png       one frame from the middle of a region crossfade
#    procedural_z016.png    the fallback sky with the backdrop switched off
#  and quits. Render only: it reads the sim, never steers it. Saves go to a
#  test save path, never user://save.json.
# =============================================================================

const SpaceBackdrop = preload("res://scripts/render/SpaceBackdrop.gd")

const ZOOMS: Array = [0.06, 0.16, 0.6]
const WARMUP_FRAMES := 500
const SHOWCASE_SAVE_PATH := "user://backdrop_showcase_save.json"

var _out: String = "user://backdrop_showcase/"


func _ready() -> void:
	SaveManager.save_path = SHOWCASE_SAVE_PATH
	var args: PackedStringArray = OS.get_cmdline_user_args()
	var oi: int = args.find("--out")
	if oi >= 0 and oi + 1 < args.size():
		_out = args[oi + 1]
	if not _out.ends_with("/"):
		_out += "/"
	DirAccess.make_dir_recursive_absolute(_out)
	get_window().size = Vector2i(1280, 720)
	await get_tree().process_frame

	var tv: Node = await _start_battle()
	var bd: Node = tv.get("_backdrop")
	var spot: Vector2 = _hot_spot(tv)
	for r: int in SpaceBackdrop.COUNT:
		bd.call("show_region", r, SpaceBackdrop.sector_variant(r * 7 + 3), true)
		for z: float in ZOOMS:
			tv.set("cam_zoom", z)
			tv.set("cam_pos", spot)
			for i in 3:
				await get_tree().process_frame
			await _shot("%s_z%03d" % [SpaceBackdrop.region_id(r), int(z * 100.0)])
	# Crossfade, caught half way.
	tv.set("cam_zoom", 0.16)
	bd.call("show_region", SpaceBackdrop.Region.AZURE_NEBULA, 1, true)
	await get_tree().process_frame
	bd.call("show_region", SpaceBackdrop.Region.EMBER_NEBULA, 2, false)
	await get_tree().create_timer(SpaceBackdrop.FADE_TIME * 0.5).timeout
	await _shot("fade_azure_ember")
	# The procedural fallback.
	SpaceBackdrop.enabled = false
	for i in 3:
		await get_tree().process_frame
	await _shot("procedural_z016")
	SpaceBackdrop.enabled = true

	print("[BACKDROP] done → %s" % ProjectSettings.globalize_path(_out))
	SaveManager.delete_save()
	get_tree().quit()


func _shot(shot_name: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var path: String = _out + shot_name + ".png"
	img.save_png(path)
	print("[BACKDROP] %s" % ProjectSettings.globalize_path(path))


func _start_battle() -> Node:
	GameManager.new_campaign(35, 4243, 0, 3)
	var sectors: Array = WarStateManager.sectors
	var hq_idx: int = WarStateManager.hq_index()
	var battle_idx: int = (sectors[hq_idx] as SectorData).adjacent_indices[0]
	var s: SectorData = sectors[battle_idx]
	s.control = SectorData.SectorControl.CONTESTED
	var fleet := {"frigates": 3, "destroyers": 2, "cruisers": 1,
		"support_carriers": 1, "carriers": 1}
	s.friendly_fleet = fleet.duplicate()
	s.enemy_fleet = fleet.duplicate()
	s.recompute_strength()
	var m := MissionData.new()
	m.mission_type = MissionData.MissionType.BATTLE
	m.target_sector_idx = battle_idx
	m.archetype = 0
	m.difficulty = 3
	m.threat_level = "HIGH"
	m.primary_objective = "Showcase"
	m.secondary_objective = "Showcase"
	m.generated_reason = "Backdrop showcase"
	m.recommended_wings = []
	m.enemy_fleet_snapshot = s.enemy_fleet.duplicate()
	m.friendly_fleet_snapshot = s.friendly_fleet.duplicate()
	GameManager.current_mission = m

	var tv: Node = (load("res://scenes/TacticalView.tscn") as PackedScene).instantiate()
	add_child(tv)
	await get_tree().process_frame
	var units: Dictionary = tv.get("_units")
	var launched: Dictionary = {}
	for u in units.values():
		if u.team == 0 and u.is_wing and u.docked and not launched.has(u.wing_idx):
			launched[u.wing_idx] = true
			tv.call("_launch_wing", u)
	Engine.time_scale = 3.0
	for i in WARMUP_FRAMES:
		await get_tree().process_frame
	Engine.time_scale = 1.0
	return tv


# The live unit with the most live enemies near it.
func _hot_spot(tv: Node) -> Vector2:
	var units: Array = (tv.get("_units") as Dictionary).values()
	var best: Vector2 = tv.get("cam_pos")
	var best_n: int = -1
	for a in units:
		if a.hull <= 0.0 or a.docked:
			continue
		var n: int = 0
		for b in units:
			if b.hull > 0.0 and not b.docked and b.team != a.team \
					and a.position.distance_to(b.position) < 2600.0:
				n += 1
		if n > best_n:
			best_n = n
			best = a.position
	return best
