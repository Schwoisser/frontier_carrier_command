extends Node

# =============================================================================
#  MpPerfBench — multiplayer-scale perf bench.
#
#      godot --headless tests/perf/MpPerfBench.tscn [-- <mode> <players>]
#
#  Stands up a real match (NetManager put into an active state without a
#  socket — this measures SIM + DRAW cost, not the wire), mounts the real
#  TacticalView, and dumps the phase report.
#
#  Why a separate bench from PerfBench: a match's cost profile is different in
#  kind, not just degree.
#    * PerfBench is ~200 hulls on TWO sides with ONE player fleet.
#    * A 4v4 is 8 player fleets — 8 carriers + 32 wings x 5 craft = 168 hulls,
#      all of them weapon-bearing, order-driven craft rather than capitals.
#    * Several per-frame costs are O(players x units) rather than O(units):
#      the MP roster panel, per-side visibility, per-side last-known memory.
#  Those only show up with a real roster, which PerfBench has no notion of.
# =============================================================================

# Ticks, not frames — see the note at the sampling loop.
const WARMUP_TICKS := 120   # 4 s of sim: fleets close, first volleys land
const SAMPLE_TICKS := 300   # 10 s of sustained contact
const DRAW_FRAMES  := 120


func _ready() -> void:
	var mode := "4v4"
	var players := 8
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		mode = String(args[0])
	if args.size() > 1:
		players = maxi(2, int(args[1]))

	print("\n[MPBENCH] %s, %d players — building match …" % [mode, players])

	# Fake an active match: these are sim-cost measurements, so no socket.
	var roster: Array = []
	var per_team: int = int(NetManager.MODE_TEAMS[mode]["per_team"])
	for i in players:
		var team: int = 0
		if mode != "coop":
			team = 0 if i < per_team else 1
		roster.append({"peer_id": i + 1, "team": team, "name": "P%d" % (i + 1)})
	NetManager._active = true
	NetManager._is_host = true
	NetManager.match_mode = mode
	NetManager.match_seed = 99887766
	NetManager.players = roster
	NetManager.local_peer_id = 1
	GameManager.local_peer_id = 1

	GameManager.new_campaign(NetManager.MATCH_MAP_SIZE, NetManager.match_seed)
	GameManager.init_skirmish_players(NetManager.match_seed, roster)

	var tv: Node = (load("res://scenes/TacticalView.tscn") as PackedScene).instantiate()
	add_child(tv)
	await get_tree().process_frame
	print("[MPBENCH] mounted — units = %d" % (tv.get("_units") as Dictionary).size())

	# Collapse the two deployment corridors onto one another. The default
	# anchors are ~17 km apart, so an un-nudged bench measures two fleets
	# cruising through empty space — the CHEAPEST state, and not the one that
	# matters. Pull every hull into a single contested box so targeting,
	# weapons, projectiles and the spatial hash all run loaded.
	var fleet: Dictionary = tv.get("_units") as Dictionary
	var cx: float = tv.get("WORLD_W") * 0.5
	var cy: float = tv.get("WORLD_H") * 0.5
	var i_u := 0
	for u in fleet.values():
		# Interleave the sides inside the box rather than stacking each team in
		# its own corner, so every unit has opponents in weapon range.
		var ring: float = 900.0 + float(i_u % 7) * 260.0
		var ang: float = float(i_u) * 2.39996  # golden angle — even scatter
		u.position = Vector2(cx + cos(ang) * ring, cy + sin(ang) * ring)
		u.velocity = Vector2.ZERO
		i_u += 1

	# ATTACK is the expensive AI path (targeting + weapons + projectiles) and
	# the state a contested match actually sits in.
	var CommandDataScript = load("res://scripts/net/CommandData.gd")
	for u in fleet.values():
		if u.is_wing and u.craft_idx == 0 and not u.ai_controlled:
			tv.call("apply_command_external", CommandDataScript.set_order(u.id, 1))

	# Step a FIXED number of sim ticks rather than sampling wall-clock frames.
	# Frame sampling is not comparable across runs: a faster build simulates
	# more ticks in the same 180 frames, so the engagement is deeper and the
	# per-tick numbers look worse than they are. A fixed tick count measures
	# the same slice of the same battle every time.
	tv.set("cam_zoom", 0.16)
	for i in WARMUP_TICKS:
		tv.call("sim_step_once")
	tv.set("_perf_samples", {})

	var t0 := Time.get_ticks_usec()
	for i in SAMPLE_TICKS:
		tv.call("sim_step_once")
	var sim_us := Time.get_ticks_usec() - t0

	# Draw cost is still per-frame, so sample it separately.
	var t1 := Time.get_ticks_usec()
	for i in DRAW_FRAMES:
		await get_tree().process_frame
	var frame_us := Time.get_ticks_usec() - t1

	var units: Dictionary = tv.get("_units") as Dictionary
	print("[MPBENCH] %d sim ticks: %.2f ms/tick  (30 Hz budget = 33.3 ms)"
		% [SAMPLE_TICKS, float(sim_us) / float(SAMPLE_TICKS) / 1000.0])
	print("[MPBENCH] end state: units=%d projectiles=%d"
		% [units.size(), (tv.get("_projectiles") as Array).size()])
	print("[MPBENCH] %d render frames: %.2f ms/frame"
		% [DRAW_FRAMES, float(frame_us) / float(DRAW_FRAMES) / 1000.0])
	tv.call("_perf_dump")
	get_tree().quit()
