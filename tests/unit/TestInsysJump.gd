extends "res://tests/TestBase.gd"

# ── Carrier in-system jump ("WARP") ─────────────────────────────────────────
#
# Drives the REAL TacticalView sim on a mounted scene (same shape as
# TestMultiplayerSim): a fake 2v2 match gives us, in one battlefield, the local
# carrier (peer 1), a teammate's fleet (peer 2, same side, other owner) and the
# opposing side (peers 3/4), so "who rides along" can be asserted against every
# kind of neighbour at once.
#
# The jump is issued through the command path (`_apply_command(carrier_jump)`)
# and the channel is run down with `sim_step_once()`. The single tick that
# RESOLVES the jump is driven through `_tick_insys_jumps(SIM_DT)` — exactly the
# first thing `_sim_step` does with the jump — so the formation can be compared
# against a snapshot taken immediately before the teleport, without one tick of
# post-arrival movement blurring offsets and velocities.
#
# Covered:
#   1. destination clamped to CARRIER_INSYS_JUMP_RANGE and to world bounds,
#   2. channel starts; carrier + owned wings (airborne and docked) teleport with
#      their offsets preserved, offsets past GATHER collapsed onto the ring,
#      velocity zeroed,
#   3. teammate / enemy / NPC units stay put,
#   4. cooldown set on arrival; re-issue rejected while channeling or cooling
#      down; accepted again once the cooldown has run out,
#   5. carrier death mid-channel cancels (no teleport, no cooldown),
#   6. damage mid-channel does NOT cancel,
#   7. the local-player camera snap fires for THIS client's carrier only, and
#      the cluster has exactly one definition — scripts/sim/InsysJump.gd
#      (RefactorPlan Phase 4, step 10b). `cam_pos` is render-local, so the
#      snap deliberately stayed on the view while the sim moved out.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")

const LOCAL := 1
const MATE := 2
const FOE := 3

# Mid-map jump request. From the team-0 spawn it is past CARRIER_INSYS_JUMP_RANGE,
# so it is clamped onto the reach ring — assertions compare against the stored
# insys_jump_dest, never MID itself. Either way it lands well inside the map.
const MID := Vector2(9900.0, 7070.0)


func _init() -> void:
	super("InsysJump")


func run() -> void:
	_test_clamp_is_pure_range_and_bounds()
	_test_command_clamps_destination()
	_test_channel_runs_in_whole_sim_steps()
	_test_fleet_teleports_in_formation()
	_test_non_riders_stay_put()
	_test_cooldown_and_rejections()
	_test_non_owner_and_non_carrier_rejected()
	_test_death_mid_channel_cancels()
	_test_damage_mid_channel_does_not_cancel()
	_test_camera_snap_is_local_only()
	_test_single_definition_in_insys_jump_module()
	_cleanup_net()


# ── Harness ─────────────────────────────────────────────────────────────────

func _fake_match(roster: Array) -> void:
	NetManager._active = true
	NetManager._is_host = true
	NetManager.match_mode = "2v2"
	NetManager.match_seed = 4242
	NetManager.players = roster
	NetManager.local_peer_id = int(roster[0]["peer_id"])
	GameManager.local_peer_id = NetManager.local_peer_id


func _cleanup_net() -> void:
	NetManager._active = false
	NetManager._is_host = false
	NetManager.players = []
	NetManager.match_mode = ""
	NetManager.match_seed = 0
	NetManager.local_peer_id = 0
	GameManager.local_peer_id = 0


func _mount() -> Node:
	var roster: Array = []
	var teams: Array = [0, 0, 1, 1]
	for i in 4:
		roster.append({"peer_id": i + 1, "team": int(teams[i]), "name": "P%d" % (i + 1)})
	_fake_match(roster)
	GameManager.new_campaign(18, 4242)
	GameManager.init_skirmish_players(4242, roster)
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _carrier(v: Node, pid: int) -> Object:
	return v._units[int(v._carrier_ids[pid])]


func _jump(v: Node, unit_id: int, dest: Vector2, peer_id: int = 0) -> void:
	var cmd = CommandDataScript.carrier_jump(unit_id, dest)
	cmd.peer_id = peer_id
	v._apply_command(cmd)


# Live wings owned by `pid` (airborne and docked).
func _wings_of(v: Node, pid: int) -> Array:
	var out: Array = []
	for u in v._units.values():
		if u.is_wing and u.owner_peer_id == pid and u.hull > 0.0:
			out.append(u)
	return out


# Step whole sim ticks until the NEXT tick would complete the channel. Mirrors
# _tick_insys_jumps' own `remaining -= delta; if remaining <= 0` arithmetic, so
# the subsequent _tick_insys_jumps(SIM_DT) call is guaranteed to resolve.
# Returns the number of whole ticks stepped.
func _step_until_resolve_tick(v: Node, c: Object) -> int:
	var n := 0
	while c.insys_jump_remaining > 0.0 and c.insys_jump_remaining - v.SIM_DT > 0.0:
		v.sim_step_once()
		n += 1
		if n > 400:
			break
	return n


func _snapshot(v: Node) -> Dictionary:
	var out: Dictionary = {}
	for u in v._units.values():
		out[u.id] = u.position
	return out


# ── Tests ───────────────────────────────────────────────────────────────────

# 1a. The clamp is a pure function of two points: inside range it only clamps
# to the world rect; past range it walks the ray to RANGE, then clamps.
func _test_clamp_is_pure_range_and_bounds() -> void:
	var v := _mount()
	var R: float = v.CARRIER_INSYS_JUMP_RANGE
	var W: float = v.WORLD_W
	var H: float = v.WORLD_H
	var src := Vector2(5000.0, 5000.0)

	eq("in range: unchanged",
		v._clamp_insys_jump_dest(src, Vector2(8000.0, 6000.0)), Vector2(8000.0, 6000.0))
	eq("past range: pulled onto the RANGE ring along the ray",
		v._clamp_insys_jump_dest(src, Vector2(5000.0 + 20000.0, 5000.0)),
		Vector2(5000.0 + R, 5000.0))
	var diag: Vector2 = v._clamp_insys_jump_dest(src, src + Vector2(9000.0, 9000.0))
	approx("past range diagonal: exactly RANGE away", src.distance_to(diag), R, 0.01)
	eq("exactly at range: unchanged",
		v._clamp_insys_jump_dest(src, src + Vector2(0.0, R)), src + Vector2(0.0, R))
	eq("in range but off-map: clamped to world rect",
		v._clamp_insys_jump_dest(Vector2(500.0, 500.0), Vector2(-1000.0, -2000.0)),
		Vector2(0.0, 0.0))
	eq("past range AND off-map: range first, then world rect",
		v._clamp_insys_jump_dest(Vector2(W - 800.0, H - 500.0),
			Vector2(W + 20000.0, H - 500.0)),
		Vector2(W, H - 500.0))
	eq("zero-length request: stays at source",
		v._clamp_insys_jump_dest(src, src), src)
	_unmount(v)


# 1b. The command path stores the CLAMPED destination, measured from the
# carrier's position when the command applies.
func _test_command_clamps_destination() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	var R: float = v.CARRIER_INSYS_JUMP_RANGE
	c.position = Vector2(3000.0, 7000.0)
	_jump(v, c.id, Vector2(3000.0 + 15000.0, 7000.0))
	eq("command stores the range-clamped destination",
		c.insys_jump_dest, Vector2(3000.0 + R, 7000.0))

	var m: Object = _carrier(v, MATE)
	m.position = Vector2(2000.0, 600.0)
	_jump(v, m.id, Vector2(2000.0, -4000.0))
	eq("command stores the bounds-clamped destination",
		m.insys_jump_dest, Vector2(2000.0, 0.0))
	_unmount(v)


# 2a. The channel is wired into _sim_step: it starts at CHANNEL and completes
# after CHANNEL seconds of whole SIM_DT steps — not before.
func _test_channel_runs_in_whole_sim_steps() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	var start: Vector2 = c.position
	_jump(v, c.id, MID)
	approx("channel starts at CHANNEL", c.insys_jump_remaining, v.CARRIER_INSYS_JUMP_CHANNEL)
	eq("no cooldown while channeling", c.insys_jump_cooldown, 0.0)

	var ticks := 0
	while c.insys_jump_remaining > 0.0 and ticks < 400:
		v.sim_step_once()
		ticks += 1
		if ticks == 150:
			ok("halfway: still channeling", c.insys_jump_remaining > 0.0)
			ok("halfway: carrier has not teleported", c.position.distance_to(start) < 500.0)
	var expected_ticks: int = int(round(v.CARRIER_INSYS_JUMP_CHANNEL / v.SIM_DT))
	ok("channel completes in ~CHANNEL/SIM_DT ticks (got %d)" % ticks,
		absi(ticks - expected_ticks) <= 1)
	eq("channel marker reset to -1", c.insys_jump_remaining, -1.0)
	# One tick of post-arrival movement only — carrier speed is tiny.
	ok("carrier landed at the (range-clamped) destination",
		c.position.distance_to(c.insys_jump_dest) < 20.0)
	ok("carrier actually moved", c.position.distance_to(start) > 1000.0)
	_unmount(v)


# 2b. Carrier + every owned wing (airborne or docked) teleports, offsets kept,
# offsets past GATHER collapsed onto the GATHER ring, velocity zeroed.
func _test_fleet_teleports_in_formation() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	var G: float = v.CARRIER_INSYS_JUMP_GATHER
	var wings: Array = _wings_of(v, LOCAL)
	ok("local peer owns wings to test with", wings.size() >= 2)
	if wings.size() < 2:
		_unmount(v)
		return

	_jump(v, c.id, MID)
	_step_until_resolve_tick(v, c)

	# Arrange a known formation right before the teleport: one craft far out
	# (must be gathered), and one docked craft (must ride along regardless).
	var straggler: Object = wings[0]
	straggler.docked = false
	straggler.position = c.position + Vector2(3000.0, -4000.0)   # |off| = 5000
	var docked: Object = wings[1]
	docked.docked = true
	docked.position = c.position + Vector2(-40.0, 25.0)
	c.velocity = Vector2(12.0, -7.0)
	straggler.velocity = Vector2(80.0, 10.0)

	var src: Vector2 = c.position
	var dest: Vector2 = c.insys_jump_dest
	var before: Dictionary = _snapshot(v)
	v._tick_insys_jumps(v.SIM_DT)

	eq("channel resolved", c.insys_jump_remaining, -1.0)
	eq("carrier at destination", c.position, dest)
	eq("carrier velocity zeroed", c.velocity, Vector2.ZERO)

	var exp_strag: Vector2 = dest + Vector2(3000.0, -4000.0).normalized() * G
	ok("straggler collapsed onto the GATHER ring (got %s, want %s)"
		% [straggler.position, exp_strag], straggler.position.distance_to(exp_strag) < 0.01)
	approx("straggler is exactly GATHER from the carrier",
		straggler.position.distance_to(c.position), G, 0.01)
	eq("straggler velocity zeroed", straggler.velocity, Vector2.ZERO)
	ok("docked craft rode along with its offset",
		docked.position.distance_to(dest + Vector2(-40.0, 25.0)) < 0.01)

	var all_kept := true
	var all_still := true
	for w in wings:
		var off: Vector2 = (before[w.id] as Vector2) - src
		if off.length() > G:
			off = off.normalized() * G
		var want: Vector2 = Vector2(
			clampf(dest.x + off.x, 0.0, v.WORLD_W), clampf(dest.y + off.y, 0.0, v.WORLD_H))
		if w.position.distance_to(want) > 0.01:
			all_kept = false
			push_warning("wing %d at %s, want %s" % [w.id, w.position, want])
		if w.velocity != Vector2.ZERO:
			all_still = false
	ok("every owned wing kept its (gathered) offset", all_kept)
	ok("every owned wing has zero velocity", all_still)
	eq("cooldown armed on arrival", c.insys_jump_cooldown, v.CARRIER_INSYS_JUMP_COOLDOWN)
	_unmount(v)


# 3. Teammate (same side, other owner), enemy side and NPC allies stay put.
func _test_non_riders_stay_put() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	# A team-0 NPC capital (owner 0, AI-driven) parked right beside the carrier.
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var npc: Object = v._mission_spawns._new_npc_friendly("frigate", c.position + Vector2(150.0, 80.0), rng)
	# An enemy-side craft parked inside the formation radius, so proximity alone
	# can't be what keeps it out.
	var foe_wings: Array = _wings_of(v, FOE)
	ok("enemy side has wings to test with", not foe_wings.is_empty())

	_jump(v, c.id, MID)
	_step_until_resolve_tick(v, c)
	npc.position = c.position + Vector2(150.0, 80.0)
	if not foe_wings.is_empty():
		foe_wings[0].position = c.position + Vector2(-120.0, 60.0)
	var mate: Object = _carrier(v, MATE)
	mate.position = c.position + Vector2(0.0, 200.0)

	var before: Dictionary = _snapshot(v)
	v._tick_insys_jumps(v.SIM_DT)
	eq("local carrier jumped", c.position, c.insys_jump_dest)

	var moved_wrongly: Array = []
	for u in v._units.values():
		if u.id == c.id:
			continue
		var rider: bool = u.team == c.team and u.owner_peer_id == c.owner_peer_id \
				and (u.is_wing or u.is_carrier)
		if rider:
			continue
		if u.position != before[u.id]:
			moved_wrongly.append(u.id)
	eq("no non-rider moved on the resolve tick", moved_wrongly, [])
	eq("NPC ally stayed", npc.position, before[npc.id])
	eq("teammate carrier stayed", mate.position, before[mate.id])
	if not foe_wings.is_empty():
		eq("enemy craft inside the formation stayed", foe_wings[0].position,
			before[foe_wings[0].id])
	var mate_wings_ok := true
	for w in _wings_of(v, MATE):
		if w.position != before[w.id]:
			mate_wings_ok = false
	ok("teammate wings stayed", mate_wings_ok)
	eq("teammate carrier got no cooldown", mate.insys_jump_cooldown, 0.0)
	_unmount(v)


# 4. Cooldown set on arrival; re-issue rejected while channeling and while
# cooling down; accepted once the cooldown runs out.
func _test_cooldown_and_rejections() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	var first := Vector2(6000.0, 6000.0)
	_jump(v, c.id, first)
	for i in 30:
		v.sim_step_once()
	var rem_before: float = c.insys_jump_remaining
	var dest_before: Vector2 = c.insys_jump_dest
	_jump(v, c.id, Vector2(4000.0, 9000.0))
	eq("re-issue during channel: timer not reset", c.insys_jump_remaining, rem_before)
	eq("re-issue during channel: destination not changed", c.insys_jump_dest, dest_before)

	_step_until_resolve_tick(v, c)
	v._tick_insys_jumps(v.SIM_DT)
	eq("arrived", c.position, dest_before)
	eq("cooldown set on arrival", c.insys_jump_cooldown, v.CARRIER_INSYS_JUMP_COOLDOWN)

	# Cooldown is ticked by the real sim step.
	for i in 30:
		v.sim_step_once()
	approx("cooldown counts down with sim time",
		c.insys_jump_cooldown, v.CARRIER_INSYS_JUMP_COOLDOWN - 30.0 * v.SIM_DT, 0.001)

	_jump(v, c.id, Vector2(4000.0, 9000.0))
	eq("re-issue during cooldown: no channel", c.insys_jump_remaining, -1.0)
	eq("re-issue during cooldown: destination not changed", c.insys_jump_dest, dest_before)

	# Run the remaining cooldown down through the jump ticker itself (60 s of
	# full 2v2 sim steps would dominate the suite's runtime).
	var guard := 0
	while c.insys_jump_cooldown > 0.0 and guard < 3000:
		v._tick_insys_jumps(v.SIM_DT)
		guard += 1
	eq("cooldown reaches exactly 0", c.insys_jump_cooldown, 0.0)
	var ticks_total: int = 30 + guard
	ok("cooldown lasted ~COOLDOWN/SIM_DT ticks (got %d)" % ticks_total,
		absi(ticks_total - int(round(v.CARRIER_INSYS_JUMP_COOLDOWN / v.SIM_DT))) <= 1)

	_jump(v, c.id, Vector2(4000.0, 9000.0))
	approx("after cooldown: a new channel starts",
		c.insys_jump_remaining, v.CARRIER_INSYS_JUMP_CHANNEL)
	eq("after cooldown: new destination accepted", c.insys_jump_dest,
		v._clamp_insys_jump_dest(c.position, Vector2(4000.0, 9000.0)))
	_unmount(v)


# The command gate: a peer cannot warp someone else's carrier, and a non-carrier
# unit cannot channel at all.
func _test_non_owner_and_non_carrier_rejected() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	_jump(v, c.id, MID, MATE)
	eq("another peer's CARRIER_JUMP on my carrier is rejected", c.insys_jump_remaining, -1.0)
	_jump(v, c.id, MID, LOCAL)
	ok("owner's own networked CARRIER_JUMP is accepted", c.insys_jump_remaining > 0.0)

	var wings: Array = _wings_of(v, LOCAL)
	if not wings.is_empty():
		_jump(v, wings[0].id, MID)
		eq("a wing cannot channel a jump", wings[0].insys_jump_remaining, -1.0)

	var dead: Object = _carrier(v, MATE)
	dead.hull = 0.0
	_jump(v, dead.id, MID)
	eq("a dead carrier cannot start a jump", dead.insys_jump_remaining, -1.0)
	_unmount(v)


# 5. Death mid-channel cancels: no teleport (carrier or wings), no cooldown.
func _test_death_mid_channel_cancels() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	var foe: Object = _carrier(v, FOE)
	_jump(v, c.id, MID)
	for i in 60:
		v.sim_step_once()
	ok("channeling before the kill", c.insys_jump_remaining > 0.0)
	var dest: Vector2 = c.insys_jump_dest

	v._apply_damage(foe, c, 50.0)
	eq("carrier is dead", c.hull, 0.0)
	var wings_before: Dictionary = _snapshot(v)

	for i in 320:
		v.sim_step_once()
	eq("channel cancelled", c.insys_jump_remaining, -1.0)
	eq("no cooldown charged", c.insys_jump_cooldown, 0.0)
	ok("dead carrier did not teleport", c.position.distance_to(dest) > 1000.0)
	var any_wing_teleported := false
	for w in _wings_of(v, LOCAL):
		if (wings_before[w.id] as Vector2).distance_to(w.position) > 1000.0 \
				and w.position.distance_to(dest) < v.CARRIER_INSYS_JUMP_GATHER + 1.0:
			any_wing_teleported = true
	ok("orphaned wings did not teleport", not any_wing_teleported)
	_unmount(v)


# 6. Taking (non-lethal) damage mid-channel does NOT cancel.
func _test_damage_mid_channel_does_not_cancel() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	var foe: Object = _carrier(v, FOE)
	_jump(v, c.id, MID)
	for i in 60:
		v.sim_step_once()
	var rem: float = c.insys_jump_remaining
	var hull_before: float = c.hull
	v._apply_damage(foe, c, 0.1)
	ok("carrier took damage", c.hull < hull_before)
	ok("still alive", c.hull > 0.0)
	eq("channel untouched by the hit", c.insys_jump_remaining, rem)

	_step_until_resolve_tick(v, c)
	ok("still channeling after the hit", c.insys_jump_remaining > 0.0)
	v._tick_insys_jumps(v.SIM_DT)
	eq("jump completed despite the hit", c.position, c.insys_jump_dest)
	eq("cooldown armed", c.insys_jump_cooldown, v.CARRIER_INSYS_JUMP_COOLDOWN)
	_unmount(v)


# 7a. The camera snap is LOCAL. `cam_pos` is render-only state the sim must
# never read, which is why it stayed on TacticalView when the jump moved into
# scripts/sim/InsysJump.gd — the module returns "that was the local carrier"
# and the view does the snap. Guards both halves: this client's carrier snaps
# the camera, a teammate's identical jump does not.
func _test_camera_snap_is_local_only() -> void:
	var v := _mount()
	var c: Object = _carrier(v, LOCAL)
	_jump(v, c.id, MID)
	_step_until_resolve_tick(v, c)
	v.cam_pos = Vector2(-1.0, -1.0)
	var dest: Vector2 = c.insys_jump_dest
	v._tick_insys_jumps(v.SIM_DT)
	eq("local carrier's jump snaps the camera to the destination", v.cam_pos, dest)

	var m: Object = _carrier(v, MATE)
	_jump(v, m.id, Vector2(5000.0, 5000.0), MATE)
	_step_until_resolve_tick(v, m)
	var cam_before: Vector2 = v.cam_pos
	var mate_dest: Vector2 = m.insys_jump_dest
	v._tick_insys_jumps(v.SIM_DT)
	eq("teammate's jump resolved", m.position, mate_dest)
	eq("a teammate's jump does NOT move my camera", v.cam_pos, cam_before)
	_unmount(v)


# 7b. One definition, not two. The five functions live in InsysJump; the view
# keeps thin forwarders for the four with callers outside the module (this
# suite is one of them). A future step that re-implements any of these on the
# view would fork the sim silently — this is the tripwire.
func _test_single_definition_in_insys_jump_module() -> void:
	# A `const X = preload(...)` resolves to the CLASS; Script methods need a
	# Script-typed local (docs/conventions.md § Reflection on scripts).
	var sc: Script = preload("res://scripts/sim/InsysJump.gd")
	var names: Array = []
	for m in sc.get_script_method_list():
		names.append(String(m["name"]))
	for want in ["clamp_insys_jump_dest", "begin_insys_jump", "tick_insys_jumps",
			"resolve_insys_jump", "jumps_with_carrier"]:
		ok("InsysJump defines %s()" % want, want in names)

	var v := _mount()
	for fwd in ["_clamp_insys_jump_dest", "_begin_insys_jump", "_tick_insys_jumps",
			"_resolve_insys_jump"]:
		ok("TacticalView still answers to %s()" % fwd, v.has_method(fwd))
	ok("_jumps_with_carrier has no view forwarder (module-internal)",
		not v.has_method("_jumps_with_carrier"))
	_unmount(v)
