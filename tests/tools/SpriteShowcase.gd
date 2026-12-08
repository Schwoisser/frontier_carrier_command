extends Node

# =============================================================================
#  SpriteShowcase — screenshots of the ship and fx sprites, for eyeballing.
#
#  Needs a real renderer (not --headless). From the project root:
#
#      godot --path . res://tests/tools/SpriteShowcase.tscn -- --out DIR
#
#  Writes into DIR (default user://sprite_showcase/):
#    parade.png            every faction's roster at its in-game size, engines
#                          lit, friend / enemy outline, then variants and fx
#    parade_icons.png      every faction's list icons (draw_icon) at 20, 26
#                          and 36 px, the sizes of the loadout / panel / shop
#    <A>_vs_<B>_z<zoom>.png a live BATTLE between two factions, at 4 zooms
#                          (ships shrink past ShipVisuals.REF_ZOOM)
#  and quits. Render only: it reads the sim, never steers it.
# =============================================================================

const Factions = preload("res://scripts/data/Factions.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const FxVisuals = preload("res://scripts/render/FxVisuals.gd")

const PAIRS: Array = [[0, 1], [2, 3], [1, 2], [3, 0]]
const ZOOMS: Array = [0.06, 0.16, 0.45, 1.1]
const ICON_SIZES: Array = [20.0, 26.0, 36.0]
const BATTLE_WARMUP_FRAMES := 600

const SHOWCASE_SAVE_PATH := "user://sprite_showcase_save.json"

var _out: String = "user://sprite_showcase/"


class Parade extends Node2D:
	var icons: bool = false
	const C_FRIENDLY := Color(0.20, 0.90, 0.45)
	const C_ENEMY := Color(0.90, 0.22, 0.22)

	func _draw_federation_ship(_t: String, _c: int, pos: Vector2, _f: float,
			col: Color, _h: float, _v: String) -> void:
		draw_circle(pos, 4.0, col)   # never expected: every roster hull has a sprite

	func _process(_d: float) -> void:
		queue_redraw()

	func _draw() -> void:
		draw_rect(Rect2(0, 0, 1280, 720), Color(0.02, 0.04, 0.05))
		var font := ThemeDB.fallback_font
		if icons:
			_draw_icons(font)
			return
		var y: float = 70.0
		for f: int in Factions.COUNT:
			draw_string(font, Vector2(12, y + 4), Factions.tag(f),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color(0.7, 0.8, 0.75))
			var x: float = 70.0
			var i: int = 0
			for role_v in Factions.roles(f):
				var role: String = String(role_v)
				var cls: int = 1
				var len_px: float = ShipVisuals.length_px(role, cls)
				x += len_px * 0.5 + 10.0
				var col: Color = C_FRIENDLY if i % 2 == 0 else C_ENEMY
				var facing: float = -PI * 0.5 + 0.35 * float(i % 3 - 1)
				ShipVisuals.draw_ship(self, f, role, cls, Vector2(x, y), facing, col)
				# After the hull, as TacticalView draws them.
				ShipVisuals.draw_engines(self, f, role, cls, Vector2(x, y), facing,
					1.0, 1.0, float(i), true)
				draw_string(font, Vector2(x - 20, y + len_px * 0.5 + 20),
					role.to_lower().left(9), HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
					Color(0.5, 0.6, 0.55))
				x += len_px * 0.5 + 10.0
				i += 1
			y += 150.0
		# Variants: stealth, decoy, damaged, ghost — on a Litany destroyer.
		y = 660.0
		var vx: float = 70.0
		for v: Array in [["", 1.0], ["stealth", 1.0], ["decoy", 1.0], ["", 0.4],
				["", 0.15], ["ghost", 1.0]]:
			var vc: Color = C_ENEMY if v[0] != "ghost" else Color(0.5, 0.55, 0.5, 0.45)
			ShipVisuals.draw_ship(self, Factions.Id.LITANY, "destroyer", 1,
				Vector2(vx, y), 0.0, vc, float(v[1]), String(v[0]))
			draw_string(font, Vector2(vx - 30, y + 40), "%s %.2f" % [v[0], v[1]],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Color(0.6, 0.6, 0.6))
			vx += 90.0
		# Fx strip.
		var fx: float = 640.0
		var dir := Vector2(1, 0)
		for p: Dictionary in [{"kind": "missile", "faction": 0},
				{"kind": "torpedo", "faction": 0}, {"kind": "torpedo", "faction": 1},
				{"kind": "bolt", "faction": 3}, {"kind": "torpedo", "look": "plasma", "faction": 3}]:
			FxVisuals.draw_projectile(self, p, Vector2(fx, y - 20), dir, 1.0)
			fx += 26.0
		FxVisuals.draw_cannon_tracer(self, Vector2(640, y + 10), Vector2(760, y + 10),
			0.5, 1.2, 0, 1.0)
		FxVisuals.draw_cannon_tracer(self, Vector2(640, y + 22), Vector2(760, y + 22),
			0.5, 1.2, 1, 1.0)
		FxVisuals.draw_beam(self, Vector2(640, y + 36), Vector2(760, y + 36), 1.4, 1.0)
		for k in 4:
			FxVisuals.draw_explosion(self, Vector2(800 + k * 36, y - 10),
				(float(k) + 0.5) / 4.0, false, 34.0, 0.0)
		for k in 3:
			FxVisuals.draw_explosion(self, Vector2(960 + k * 100, y), (float(k) + 0.3) / 3.0,
				true, 100.0, 0.0)
		FxVisuals.draw_shield_hit(self, Vector2(820, y + 30), 22.0, 0.8)
		FxVisuals.draw_jump_flash(self, Vector2(880, y + 30), 26.0, 0.9)
		for k in 4:
			FxVisuals.draw_muzzle(self, Vector2(600 - k * 16, y + 30), k, 8.0, 1.0)

	# Each faction's wing roster as list icons, one block per icon size, in
	# the loadout's state colours (deployed / reserve / standby / unavailable).
	func _draw_icons(font: Font) -> void:
		var states: Array = [Color(0.20, 0.90, 0.45), Color(1.0, 0.70, 0.23),
			Color(0.45, 0.52, 0.55), Color(0.30, 0.32, 0.34)]
		var y: float = 40.0
		for sz_v in ICON_SIZES:
			var sz: float = float(sz_v)
			draw_string(font, Vector2(12, y - 14), "%d px" % int(sz),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.7, 0.8, 0.75))
			for f: int in Factions.COUNT:
				draw_string(font, Vector2(12, y + 4), Factions.tag(f),
					HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Color(0.7, 0.8, 0.75))
				var x: float = 60.0
				var i: int = 0
				for role_v in Factions.roles(f):
					var role: String = String(role_v)
					if role == "CARRIER":
						continue
					ShipVisuals.draw_icon(self, f, role, 1, Vector2(x, y),
						states[i % states.size()], sz)
					draw_string(font, Vector2(x + sz * 0.6, y + 4),
						role.to_lower().left(8), HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
						Color(0.5, 0.6, 0.55))
					x += maxf(110.0, sz * 1.2 + 60.0)
					i += 1
				y += sz + 12.0
			y += 22.0


func _ready() -> void:
	# The battles start campaigns that autosave: keep them off the real save.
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

	for icons: bool in [false, true]:
		var p := Parade.new()
		p.icons = icons
		add_child(p)
		for i in 4:
			await get_tree().process_frame
		await _shot("parade_icons" if icons else "parade")
		p.queue_free()
		await get_tree().process_frame

	for pair: Array in PAIRS:
		await _battle(int(pair[0]), int(pair[1]))
	print("[SHOWCASE] done → %s" % ProjectSettings.globalize_path(_out))
	SaveManager.delete_save()
	get_tree().quit()


func _shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var path: String = _out + name + ".png"
	img.save_png(path)
	print("[SHOWCASE] %s" % ProjectSettings.globalize_path(path))


func _battle(fa: int, fb: int) -> void:
	GameManager.new_campaign(35, 4242 + fa * 10 + fb, fa, fb)
	var sectors: Array = WarStateManager.sectors
	var hq_idx: int = -1
	for i in sectors.size():
		if (sectors[i] as SectorData).is_hq:
			hq_idx = i
			break
	var battle_idx: int = -1
	for nb in (sectors[hq_idx] as SectorData).adjacent_indices:
		var s: SectorData = sectors[nb]
		if s.is_hq:
			continue
		s.control = SectorData.SectorControl.CONTESTED
		var fleet := {"frigates": 3, "destroyers": 2, "cruisers": 1,
			"support_carriers": 1, "carriers": 1}
		s.friendly_fleet = fleet.duplicate()
		s.enemy_fleet = fleet.duplicate()
		s.recompute_strength()
		battle_idx = nb
		break
	var m := MissionData.new()
	m.mission_type = MissionData.MissionType.BATTLE
	m.target_sector_idx = battle_idx
	m.archetype = 0
	m.difficulty = 3
	m.threat_level = "HIGH"
	m.primary_objective = "Showcase"
	m.secondary_objective = "Showcase"
	m.generated_reason = "Sprite showcase"
	m.recommended_wings = []
	m.enemy_fleet_snapshot = (sectors[battle_idx] as SectorData).enemy_fleet.duplicate()
	m.friendly_fleet_snapshot = (sectors[battle_idx] as SectorData).friendly_fleet.duplicate()
	GameManager.current_mission = m

	var tv: Node = (load("res://scenes/TacticalView.tscn") as PackedScene).instantiate()
	add_child(tv)
	await get_tree().process_frame
	# Launch every player wing so small craft are in the fight.
	var units: Dictionary = tv.get("_units")
	var launched: Dictionary = {}
	for u in units.values():
		if u.team == 0 and u.is_wing and u.docked and not launched.has(u.wing_idx):
			launched[u.wing_idx] = true
			tv.call("_launch_wing", u)
	# Fast-forward into the fight, then back to real time for the captures.
	Engine.time_scale = 3.0
	for i in BATTLE_WARMUP_FRAMES:
		await get_tree().process_frame
	Engine.time_scale = 1.0
	var tag: String = "%s_vs_%s" % [Factions.tag(fa), Factions.tag(fb)]
	for z: float in ZOOMS:
		tv.set("cam_zoom", z)
		tv.set("cam_pos", _hot_spot(tv, z))
		for i in 3:
			await get_tree().process_frame
		await _shot("%s_z%03d" % [tag, int(z * 100.0)])
	tv.queue_free()
	await get_tree().process_frame


# Where the fight is thickest: the live unit with the most live units of the
# other side within a screen's reach at this zoom.
func _hot_spot(tv: Node, z: float) -> Vector2:
	var units: Array = (tv.get("_units") as Dictionary).values()
	var reach: float = 420.0 / z
	var best: Vector2 = tv.get("cam_pos")
	var best_n: int = -1
	for a in units:
		if a.hull <= 0.0 or a.docked:
			continue
		var n: int = 0
		for b in units:
			if b.hull > 0.0 and not b.docked and b.team != a.team \
					and a.position.distance_to(b.position) < reach:
				n += 1
		if n > best_n:
			best_n = n
			best = a.position
	return best
