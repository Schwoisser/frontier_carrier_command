extends "res://tests/TestBase.gd"

# Carrier In-System Jump (MP ability, replaces time-acceleration) — Agent #6.
#
# Exercises the REAL TacticalView methods (no re-implementation): _begin_insys_jump
# arms the channel, _tick_insys_jumps counts it down in sim ticks and fires the
# per-carrier fleet teleport, the channel is uninterruptible (only death cancels),
# the cooldown gates re-issue, and compute_state_hash folds the jump state so two
# clients agree. Both the human path (submit_command → _apply_command) and a bot
# path (_apply_command directly) reach the same mutation.
#
# Constructed via .new() (no scene tree / _ready) — the jump methods only touch
# _units / _carrier_id / _sim_tick, so they run scene-free. Per-carrier resolution
# (by owner_peer_id, not _carrier_id) is covered by the multi-carrier teleport test.

const TacticalViewScript = preload("res://scripts/ui/TacticalView.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")


func _init() -> void:
	super("CarrierJump")


func run() -> void:
	_test_begin_arms_channel()
	_test_begin_rejects_non_carrier()
	_test_begin_rejects_on_cooldown()
	_test_begin_rejects_double_issue()
	_test_channel_counts_down_in_ticks()
	_test_fire_teleports_carrier_and_owned_fleet()
	_test_fire_preserves_relative_formation()
	_test_uninterruptible_only_death_cancels()
	_test_cooldown_then_ready_again()
	_test_dest_clamped_into_world()
	_test_state_hash_reflects_channel()
	_test_apply_command_dispatches_jump()
	_test_per_carrier_only_owner_fleet_moves()


# Build a bare TacticalView (no tree). Returns the view; caller populates _units.
func _make_view():
	var v = TacticalViewScript.new()
	v._units = {}
	v._carrier_id = -1
	v._sim_tick = 0
	return v


# Mint a TUnit via the inner class. owner defaults 0 (local/single-player).
func _mk_unit(v, id: int, is_carrier: bool, is_wing: bool, pos: Vector2, owner: int = 0):
	var u = TacticalViewScript.TUnit.new()
	u.id = id
	u.is_carrier = is_carrier
	u.is_wing = is_wing
	u.owner_peer_id = owner
	u.team = 0
	u.position = pos
	u.hull = 1.0
	v._units[id] = u
	return u


# ---------------------------------------------------------------------------
# Begin / guards
# ---------------------------------------------------------------------------
func _test_begin_arms_channel() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(100, 100))
	v._carrier_id = 1
	v._begin_insys_jump(c, Vector2(500, 400))
	eq("channel armed to full ticks", c.insys_jump_ticks_left, v.INSYS_JUMP_CHANNEL_TICKS)
	eq("dest stored", c.insys_jump_dest, Vector2(500, 400))
	eq("cooldown not started yet", c.insys_jump_cd_ticks, 0)
	v.free()


func _test_begin_rejects_non_carrier() -> void:
	var v = _make_view()
	var w = _mk_unit(v, 2, false, true, Vector2(0, 0))
	v._begin_insys_jump(w, Vector2(500, 400))
	eq("a wing cannot begin a jump", w.insys_jump_ticks_left, -1)
	v.free()


func _test_begin_rejects_on_cooldown() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	c.insys_jump_cd_ticks = 50
	v._begin_insys_jump(c, Vector2(500, 400))
	eq("on cooldown → no channel", c.insys_jump_ticks_left, -1)
	v.free()


func _test_begin_rejects_double_issue() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	v._carrier_id = 1
	v._begin_insys_jump(c, Vector2(500, 400))
	# Re-issue to a different dest mid-channel must NOT retarget or recharge.
	c.insys_jump_ticks_left = 120
	v._begin_insys_jump(c, Vector2(900, 900))
	eq("re-issue ignored — ticks unchanged", c.insys_jump_ticks_left, 120)
	eq("re-issue ignored — dest unchanged", c.insys_jump_dest, Vector2(500, 400))
	v.free()


# ---------------------------------------------------------------------------
# Channel countdown + teleport
# ---------------------------------------------------------------------------
func _test_channel_counts_down_in_ticks() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	v._carrier_id = 1
	c.insys_jump_ticks_left = 3
	c.insys_jump_dest = Vector2(1000, 0)
	v._tick_insys_jumps()
	eq("tick 1 → 2", c.insys_jump_ticks_left, 2)
	v._tick_insys_jumps()
	eq("tick 2 → 1", c.insys_jump_ticks_left, 1)
	v._tick_insys_jumps()
	# Hit 0 → fires → channel cleared, cooldown set, carrier teleported.
	eq("channel cleared on fire", c.insys_jump_ticks_left, -1)
	eq("cooldown started", c.insys_jump_cd_ticks, v.INSYS_JUMP_COOLDOWN_TICKS)
	eq("carrier teleported to dest", c.position, Vector2(1000, 0))
	v.free()


func _test_fire_teleports_carrier_and_owned_fleet() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(100, 100))
	var w = _mk_unit(v, 2, false, true, Vector2(150, 120))   # owned wing
	v._carrier_id = 1
	c.insys_jump_dest = Vector2(1100, 100)  # +1000 x shift
	v._fire_insys_jump(c)
	eq("carrier moved", c.position, Vector2(1100, 100))
	eq("owned wing moved by same delta", w.position, Vector2(1150, 120))
	v.free()


func _test_fire_preserves_relative_formation() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	var w1 = _mk_unit(v, 2, false, true, Vector2(50, -30))
	var w2 = _mk_unit(v, 3, false, true, Vector2(-40, 60))
	v._carrier_id = 1
	var rel1: Vector2 = w1.position - c.position
	var rel2: Vector2 = w2.position - c.position
	c.insys_jump_dest = Vector2(5000, 3000)
	v._fire_insys_jump(c)
	eq("formation offset 1 preserved", w1.position - c.position, rel1)
	eq("formation offset 2 preserved", w2.position - c.position, rel2)
	v.free()


# ---------------------------------------------------------------------------
# Cancel rules
# ---------------------------------------------------------------------------
func _test_uninterruptible_only_death_cancels() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	v._carrier_id = 1
	c.insys_jump_ticks_left = 5
	c.insys_jump_dest = Vector2(800, 0)
	# Taking damage (hull drop, but alive) does NOT cancel — channel keeps ticking.
	c.hull = 0.2
	v._tick_insys_jumps()
	eq("damaged-but-alive keeps channeling", c.insys_jump_ticks_left, 4)
	# Death cancels: channel abandoned, no teleport, position unchanged.
	c.hull = 0.0
	v._tick_insys_jumps()
	eq("death cancels channel", c.insys_jump_ticks_left, -1)
	eq("dead carrier did not teleport", c.position, Vector2(0, 0))
	eq("no cooldown set on a cancelled (dead) jump", c.insys_jump_cd_ticks, 0)
	v.free()


# ---------------------------------------------------------------------------
# Cooldown
# ---------------------------------------------------------------------------
func _test_cooldown_then_ready_again() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	v._carrier_id = 1
	c.insys_jump_cd_ticks = 2
	v._tick_insys_jumps()
	eq("cooldown 2 → 1", c.insys_jump_cd_ticks, 1)
	v._tick_insys_jumps()
	eq("cooldown 1 → 0", c.insys_jump_cd_ticks, 0)
	# Now off cooldown — a fresh begin arms again.
	v._begin_insys_jump(c, Vector2(400, 400))
	eq("ready again after cooldown", c.insys_jump_ticks_left, v.INSYS_JUMP_CHANNEL_TICKS)
	v.free()


func _test_dest_clamped_into_world() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	v._carrier_id = 1
	v._begin_insys_jump(c, Vector2(-500, 99999.0))
	eq("dest x clamped to 0", c.insys_jump_dest.x, 0.0)
	eq("dest y clamped to WORLD_H", c.insys_jump_dest.y, v.WORLD_H)
	v.free()


# ---------------------------------------------------------------------------
# State hash
# ---------------------------------------------------------------------------
func _test_state_hash_reflects_channel() -> void:
	var va = _make_view()
	var vb = _make_view()
	_mk_unit(va, 1, true, false, Vector2(0, 0))
	_mk_unit(vb, 1, true, false, Vector2(0, 0))
	# Identical state → identical hash.
	eq("identical carriers hash equal", va.compute_state_hash(), vb.compute_state_hash())
	# Divergent channel progress → divergent hash (desync would be caught).
	va._units[1].insys_jump_ticks_left = 100
	vb._units[1].insys_jump_ticks_left = 50
	ok("differing channel ticks trip the hash",
		va.compute_state_hash() != vb.compute_state_hash())
	# Same channel ticks → equal again.
	vb._units[1].insys_jump_ticks_left = 100
	eq("matched channel ticks hash equal again",
		va.compute_state_hash(), vb.compute_state_hash())
	# Cooldown also folds.
	va._units[1].insys_jump_cd_ticks = 7
	ok("differing cooldown trips the hash",
		va.compute_state_hash() != vb.compute_state_hash())
	va.free()
	vb.free()


# ---------------------------------------------------------------------------
# Command dispatch (human submit path AND bot _apply_command path share this)
# ---------------------------------------------------------------------------
func _test_apply_command_dispatches_jump() -> void:
	var v = _make_view()
	var c = _mk_unit(v, 1, true, false, Vector2(0, 0))
	v._carrier_id = 1
	# _lockstep null → submit_command applies immediately; build the command the
	# same way the human input path (CommandDataScript.carrier_jump) does.
	var cmd = CommandDataScript.carrier_jump(1, Vector2(600, 600))
	v._apply_command(cmd)   # bot path: direct apply; human path routes here too
	eq("CARRIER_JUMP command armed the channel",
		c.insys_jump_ticks_left, v.INSYS_JUMP_CHANNEL_TICKS)
	eq("command dest applied", c.insys_jump_dest, Vector2(600, 600))
	v.free()


func _test_per_carrier_only_owner_fleet_moves() -> void:
	var v = _make_view()
	# Two carriers owned by different peers, each with one wing.
	var c1 = _mk_unit(v, 1, true, false, Vector2(0, 0), 1)
	var w1 = _mk_unit(v, 2, false, true, Vector2(10, 0), 1)
	var c2 = _mk_unit(v, 3, true, false, Vector2(2000, 0), 2)
	var w2 = _mk_unit(v, 4, false, true, Vector2(2010, 0), 2)
	# Peer 1's carrier jumps; peer 2's fleet must NOT move.
	c1.insys_jump_dest = Vector2(500, 0)   # +500 x
	v._fire_insys_jump(c1)
	eq("peer-1 carrier moved", c1.position, Vector2(500, 0))
	eq("peer-1 wing moved", w1.position, Vector2(510, 0))
	eq("peer-2 carrier untouched", c2.position, Vector2(2000, 0))
	eq("peer-2 wing untouched", w2.position, Vector2(2010, 0))
	v.free()
