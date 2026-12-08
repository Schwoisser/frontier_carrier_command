extends "res://tests/TestBase.gd"


func _init() -> void:
	super("SaveManager")


func run() -> void:
	_test_ser_des_pilot()
	_test_ser_des_wing()
	_test_ser_des_sector()
	_test_pilot_null_roundtrip()
	_test_ser_des_player()
	_test_tool_runs_never_hit_the_real_save()


func _make_sm() -> Node:
	return load("res://scripts/autoloads/SaveManager.gd").new()


func _test_ser_des_pilot() -> void:
	var sm: Node = _make_sm()
	var p := PilotData.new()
	p.pilot_name              = "Yara"
	p.callsign                = "Ghost"
	p.kills                   = 7
	p.missions_flown          = 12
	p.xp                      = 250
	p.skill_level             = 3
	p.status                  = PilotData.Status.WOUNDED
	p.wound_missions_remaining = 1

	var d: Dictionary = sm._ser_pilot(p)
	var p2: PilotData = sm._des_pilot(d)

	eq("pilot_name roundtrip",   p2.pilot_name,              p.pilot_name)
	eq("callsign roundtrip",     p2.callsign,                p.callsign)
	eq("kills roundtrip",        p2.kills,                   p.kills)
	eq("missions_flown roundtrip", p2.missions_flown,        p.missions_flown)
	eq("xp roundtrip",           p2.xp,                      p.xp)
	eq("skill_level roundtrip",  p2.skill_level,             p.skill_level)
	eq("status roundtrip",       p2.status,                  p.status)
	eq("wound_missions roundtrip", p2.wound_missions_remaining, p.wound_missions_remaining)
	sm.free()


func _test_pilot_null_roundtrip() -> void:
	var sm: Node = _make_sm()
	var d: Dictionary = sm._ser_pilot(null)
	ok("null pilot serialises to empty dict", d.is_empty())
	var p: PilotData = sm._des_pilot({})
	ok("empty dict deserialises to null pilot", p == null)
	sm.free()


# v11 — a bot commander's PlayerState round-trips (identity + position + roster).
func _test_ser_des_player() -> void:
	var sm: Node = _make_sm()
	var ps := PlayerState.new()
	ps.peer_id = 1000002
	ps.team = 1
	ps.side = 1
	ps.is_bot = true
	ps.commander_id = 1000002
	ps.display_name = "BOT BRAVO"
	ps.carrier_class = 2
	ps.carrier_hull_pct = 0.6
	ps.score = 340
	ps.current_sector_idx = 7
	ps.designated_target_idx = 3
	ps.designated_mission_type = 5
	ps.ai_scratch = {"route": [3, 2]}   # must NOT persist
	var w := WingData.new()
	w.wing_type = WingData.WingType.CRUISER
	w.bay_index = 0
	w.craft_count = 1
	w.max_craft = 1
	ps.wings = [w]

	var d: Dictionary = sm._ser_player(ps)
	var ps2: PlayerState = sm._des_player(d)

	eq("peer_id roundtrip", ps2.peer_id, 1000002)
	eq("side roundtrip", ps2.side, 1)
	ok("is_bot roundtrip", ps2.is_bot)
	eq("commander_id roundtrip", ps2.commander_id, 1000002)
	eq("carrier_class roundtrip", ps2.carrier_class, 2)
	approx("carrier_hull roundtrip", ps2.carrier_hull_pct, 0.6)
	eq("current_sector roundtrip", ps2.current_sector_idx, 7)
	eq("designated_target roundtrip", ps2.designated_target_idx, 3)
	eq("score roundtrip", ps2.score, 340)
	eq("wing count roundtrip", ps2.wings.size(), 1)
	eq("wing type roundtrip", ps2.wings[0].wing_type, WingData.WingType.CRUISER)
	ok("ai_scratch is NOT persisted (regenerated empty)", ps2.ai_scratch.is_empty())
	sm.free()


func _test_ser_des_wing() -> void:
	var sm: Node = _make_sm()
	var w := WingData.new()
	w.wing_type     = WingData.WingType.BOMBER
	w.bay_index     = 4
	w.craft_count   = 2
	w.max_craft     = 5
	w.model_variant = 1
	w.pilot         = null

	var d: Dictionary = sm._ser_wing(w)
	var w2: WingData = sm._des_wing(d)

	eq("wing_type roundtrip",   w2.wing_type,     w.wing_type)
	eq("bay_index roundtrip",   w2.bay_index,     w.bay_index)
	# Legacy undersized small-craft wings are normalized up to FIXED_CRAFT (5) on load.
	eq("craft_count normalized to fixed size", w2.craft_count, 5)
	eq("max_craft normalized to fixed size",   w2.max_craft,   5)
	eq("model_variant roundtrip", w2.model_variant, w.model_variant)
	ok("null pilot roundtrips as null", w2.pilot == null)
	sm.free()


func _test_ser_des_sector() -> void:
	var sm: Node = _make_sm()
	var s := SectorData.new()
	s.sector_name      = "Kalon Prime"
	s.position         = Vector2(123.4, 567.8)
	s.control          = SectorData.SectorControl.ENEMY
	s.strategic_value  = 5
	s.is_hq            = false
	s.is_enemy_origin  = true
	s.enemy_fleet      = {"frigates": 2, "destroyers": 1, "cruisers": 0, "carriers": 0}
	s.friendly_fleet   = {"frigates": 0, "destroyers": 0, "cruisers": 0, "carriers": 0}
	s.recompute_strength()
	s.adjacent_indices.append(3)
	s.adjacent_indices.append(7)

	var d: Dictionary = sm._ser_sector(s)
	var s2: SectorData = sm._des_sector(d)

	eq("sector_name roundtrip",     s2.sector_name,     s.sector_name)
	approx("pos.x roundtrip",       s2.position.x,      s.position.x)
	approx("pos.y roundtrip",       s2.position.y,      s.position.y)
	eq("control roundtrip",         s2.control,         s.control)
	eq("strategic_value roundtrip", s2.strategic_value, s.strategic_value)
	eq("is_enemy_origin roundtrip", s2.is_enemy_origin, s.is_enemy_origin)
	eq("enemy frigates roundtrip",  s2.enemy_fleet.get("frigates", -1), 2)
	eq("enemy destroyers roundtrip", s2.enemy_fleet.get("destroyers", -1), 1)
	approx("enemy_strength roundtrip", s2.enemy_strength, s.enemy_strength)
	eq("adjacent_indices roundtrip", s2.adjacent_indices, s.adjacent_indices)
	sm.free()


# A test or tool run must never write the player's campaign (user://save.json).
# SaveManager starts such a run on TOOL_SAVE_PATH by itself; on top of that
# every tool under tests/tools/ that can reach a save picks its own file, so
# two tools (or the clients of one mp_match_test run) never share one.
func _test_tool_runs_never_hit_the_real_save() -> void:
	const SM = preload("res://scripts/autoloads/SaveManager.gd")
	ok("this run does not save to the real save",
		SaveManager.save_path != SM.SAVE_PATH)
	ok("a test scene run is a tool run",
		SM.is_tool_run(PackedStringArray(["--headless", "--path", ".",
			"res://tests/TestRunner.tscn"])))
	ok("a --script run is a tool run",
		SM.is_tool_run(PackedStringArray(["--headless", "--script",
			"res://tests/tools/MpSmoke.gd"])))
	ok("a -s run is a tool run",
		SM.is_tool_run(PackedStringArray(["-s", "res://x.gd"])))
	ok("the game is not a tool run",
		not SM.is_tool_run(PackedStringArray(["--path", "."])))
	ok("the game's main scene is not a tool run",
		not SM.is_tool_run(PackedStringArray(["res://scenes/Main.tscn"])))
	ok("a tool run starts off the real save",
		SM.TOOL_SAVE_PATH != SM.SAVE_PATH)
	# Every tool that boots a campaign or the tactical view (both can autosave)
	# names its own save file.
	var dir := DirAccess.open("res://tests/tools/")
	ok("tests/tools/ opens", dir != null)
	if dir == null:
		return
	for f: String in dir.get_files():
		if not f.ends_with(".gd"):
			continue
		var src: String = FileAccess.get_file_as_string("res://tests/tools/" + f)
		var can_save: bool = src.contains("GameManager") \
			or src.contains("TacticalView") or src.contains("SaveManager")
		if can_save:
			ok("tests/tools/%s redirects SaveManager.save_path" % f,
				src.contains(".save_path ="))
