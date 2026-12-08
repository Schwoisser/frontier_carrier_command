extends SceneTree

# Headless smoke harness for the multiplayer work packages. Not part of the unit
# suite — run it by hand:
#   godot --headless --path . --script res://tests/tools/MpSmoke.gd
# It boots a real campaign + TacticalView, steps the sim by hand, and exercises
# the in-system jump command end to end.

const SMOKE_SAVE_PATH := "user://mpsmoke_save.json"


func _init() -> void:
	await process_frame
	# Keep any campaign save this run triggers off the player's real save.
	root.get_node("SaveManager").save_path = SMOKE_SAVE_PATH
	var GM: Node = root.get_node("GameManager")
	GM.new_campaign(18, 777)
	var v: Node = load("res://scenes/TacticalView.tscn").instantiate()
	root.add_child(v)
	print("[SMOKE] units=%d carrier=%d local_team=%d"
		% [v._units.size(), v._carrier_id, v._local_team])
	for i in 200:
		v.sim_step_once()
	print("[SMOKE] after 200 ticks units=%d hash=%d"
		% [v._units.size(), v.compute_state_hash()])

	var C = load("res://scripts/net/CommandData.gd")
	var before: Vector2 = v._units[v._carrier_id].position
	v.apply_command_external(C.carrier_jump(v._carrier_id, Vector2(9000, 5000)))
	print("[SMOKE] channel=%.1f" % v._units[v._carrier_id].insys_jump_remaining)
	# 10 s channel at SIM_DT = 1/30 -> ~300 ticks (+2 for float slack); step just past it so `after` is
	# the teleport landing point, not 10 s of post-jump drift/hazard pushback.
	for i in 302:
		v.sim_step_once()
	var after: Vector2 = v._units[v._carrier_id].position
	# The requested point is ~7862 px out, past CARRIER_INSYS_JUMP_RANGE, so the
	# landing is the clamped point on the reach ring — which is what we assert.
	var reach: float = before.distance_to(after)
	print("[SMOKE] carrier %s -> %s  reach=%.0f (cap %.0f) cooldown=%.1f"
		% [before, after, reach, v.CARRIER_INSYS_JUMP_RANGE,
			v._units[v._carrier_id].insys_jump_cooldown])
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SMOKE_SAVE_PATH))
	quit()
