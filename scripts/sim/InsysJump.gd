class_name InsysJump
extends RefCounted

# ---------------------------------------------------------------------------
# InsysJump — the carrier in-system jump ability (RefactorPlan Phase 4,
# step 10b; specs/multiplayer-plan.md §4, Agent #6).
#
#     const InsysJump = preload("res://scripts/sim/InsysJump.gd")
#
# The whole cluster: destination clamping, the CARRIER_JUMP command handler,
# the per-tick channel/cooldown advance, and the fleet teleport that resolves
# it. All of it is SIM state (TUnit.insys_*), ticked in whole SIM_DT steps
# from _sim_step and folded into the lockstep state hash.
#
# Moved out of TacticalView BYTE-FOR-BYTE — the only edits are the mechanical
# ones listed under TRANSFORMS. No behaviour change is intended; the golden
# determinism fixture (tests/fixtures/determinism_golden.json) and
# tests/unit/TestInsysJump.gd are the gates that say so. TestInsysJump drives
# the view's forwarders (`v._clamp_insys_jump_dest`, `v._tick_insys_jumps`),
# which is why every one of them survives by name.
#
# NOT PURE — every function except the leaf `jumps_with_carrier` takes the
# TacticalView as `view` (untyped, the pattern FactionBase.gd:69-71
# documents). The seam is small: three shared members.
#
#   state      _units, _carrier_id
#   calls out  spawn_jump_fx, _notif, _resolve_insys_jump (deliberately via
#              the view forwarder — see below)
#   consts     read off the view (`view.CARRIER_INSYS_JUMP_RANGE`,
#              `_CHANNEL`, `_COOLDOWN`, `_GATHER`, `view.WORLD_W/H`).
#              NOTHING MOVED: CARRIER_INSYS_JUMP_RANGE and
#              CARRIER_INSYS_JUMP_GATHER stay declared on TacticalView
#              because TacticalBotController and three suites read them as
#              `TacticalView.X`. Leaving them put beats leaving aliases.
#
# CAMERA. `_resolve_insys_jump` used to write `cam_pos` — camera state, which
# is RENDER-LOCAL and must never be read back by the sim (CLAUDE.md §
# Multiplayer). Verified: nothing in the sim path reads `cam_pos` / `cam_zoom`
# and `compute_state_hash` does not fold them. Rather than hand this module
# camera access, `resolve_insys_jump` returns "that was the local player's
# carrier" and TacticalView's forwarder does the `cam_pos` snap and the
# notification chip, in the original order. This is also why
# `tick_insys_jumps` calls `view._resolve_insys_jump(u)` rather than
# `InsysJump.resolve_insys_jump(view, u)` — the view forwarder is where the
# local tail lives, and bypassing it would silently drop the camera snap.
#
# TRANSFORMS applied to the moved bodies, and nothing else:
#   1. `func _name(` → `static func name(view, ` (leading underscore dropped,
#      `view` prepended). EXCEPTION: `jumps_with_carrier` reads no view
#      state, so it takes no `view` (an unused parameter would warn).
#   2. calls between moved functions lose the underscore and gain `view` as
#      the first argument, QUALIFIED as `InsysJump.name(...)` — see the
#      `rotate_toward` incident in docs/conventions.md § Reflection on
#      scripts. None of these five names shadows a Godot global today; the
#      qualification keeps it that way if one ever does.
#   3. every other `_identifier` → `view._identifier`; the public
#      `spawn_jump_fx(` → `view.spawn_jump_fx(`.
#   4. every TacticalView const → `view.CONST`.
#   5. `_resolve_insys_jump`'s call site inside `tick_insys_jumps` stays on
#      the view (rule 3, not rule 2) — see CAMERA above.
#   6. `resolve_insys_jump` returns `bool` instead of `void`, and its final
#      two local-player lines move to the view forwarder. The ONLY deviation
#      from a byte-exact move, and the only one not reversible by rule.
# Comment text was left untouched otherwise, which is why the inverse of the
# rules above reproduces the original bytes exactly.
# ---------------------------------------------------------------------------

const TUnit = preload("res://scripts/sim/TUnit.gd")


# Clamp a requested destination onto the ability's reach. Pure function of two
# world points — identical on every client, so it is safe to call BEFORE the
# command is submitted (the clamped value is what travels on the wire).
static func clamp_insys_jump_dest(view, src: Vector2, dest: Vector2) -> Vector2:
	var d: Vector2 = dest - src
	var l: float = d.length()
	if l <= view.CARRIER_INSYS_JUMP_RANGE or l <= 0.001:
		return Vector2(clampf(dest.x, 0.0, view.WORLD_W), clampf(dest.y, 0.0, view.WORLD_H))
	var reached: Vector2 = src + d / l * view.CARRIER_INSYS_JUMP_RANGE
	return Vector2(clampf(reached.x, 0.0, view.WORLD_W), clampf(reached.y, 0.0, view.WORLD_H))


# CARRIER_JUMP command handler. Starts the uninterruptible channel on the issuing
# peer's carrier. Runs inside _apply_command, so it executes on the SAME sim tick
# on every client. Rejected (silently, like every other command gate) if the unit
# is not a live carrier, is already channeling, or is on cooldown.
static func begin_insys_jump(view, unit, dest: Vector2) -> void:
	var u: TUnit = unit as TUnit
	if u == null or not u.is_carrier or u.hull <= 0.0:
		return
	if u.insys_jump_remaining > 0.0 or u.insys_jump_cooldown > 0.0:
		return
	u.insys_jump_remaining = view.CARRIER_INSYS_JUMP_CHANNEL
	u.insys_jump_dest = InsysJump.clamp_insys_jump_dest(view, u.position, dest)
	# Readability: the channel is visible to everyone (charge ring + chip), so the
	# notification is not an information leak — it is the telegraph.
	# Local-only cue + chip (Agent #8). The enemy's charge ring is the telegraph
	# everyone sees; the audio confirm belongs to the player who pressed it.
	if u.id == view._carrier_id:
		view._notif("IN-SYSTEM JUMP CHARGING — %ds" % int(view.CARRIER_INSYS_JUMP_CHANNEL), 3.0)
		SoundManager.jump_tone()


# Per-tick channel + cooldown advance for every carrier. Called from _sim_step so
# it only ever runs in whole SIM_DT steps (lockstep requirement). A carrier that
# dies mid-channel is the ONLY cancel — handled here by the hull test rather than
# in _apply_damage so the rule lives next to the timer it governs.
static func tick_insys_jumps(view, delta: float) -> void:
	for u: TUnit in view._units.values():
		if not u.is_carrier:
			continue
		if u.insys_jump_cooldown > 0.0:
			u.insys_jump_cooldown = maxf(0.0, u.insys_jump_cooldown - delta)
		if u.insys_jump_remaining <= 0.0:
			continue
		if u.hull <= 0.0:
			# Death is the only cancel. No cooldown is charged — the carrier is gone.
			u.insys_jump_remaining = -1.0
			continue
		u.insys_jump_remaining -= delta
		if u.insys_jump_remaining <= 0.0:
			u.insys_jump_remaining = -1.0
			view._resolve_insys_jump(u)


# Teleport the carrier and EVERY unit it owns (wings / escorts, airborne or
# docked) to the destination, preserving each unit's offset relative to the
# carrier so the fleet rematerialises in formation. Offsets beyond
# CARRIER_INSYS_JUMP_GATHER are collapsed onto that ring — a wing that was
# halfway across the map arrives with the fleet instead of an equal distance from
# the destination.
static func resolve_insys_jump(view, carrier: TUnit) -> bool:
	var src: Vector2 = carrier.position
	var dest: Vector2 = carrier.insys_jump_dest
	view.spawn_jump_fx(src, "departure")

	for u: TUnit in view._units.values():
		if u.hull <= 0.0:
			continue
		if u.id != carrier.id and not InsysJump.jumps_with_carrier(u, carrier):
			continue
		var off: Vector2 = u.position - src
		var l: float = off.length()
		if l > view.CARRIER_INSYS_JUMP_GATHER:
			off = off / l * view.CARRIER_INSYS_JUMP_GATHER
		u.position = Vector2(
			clampf(dest.x + off.x, 0.0, view.WORLD_W),
			clampf(dest.y + off.y, 0.0, view.WORLD_H))
		# Momentum does not survive a hyperspace hop; the trail would otherwise
		# draw a map-long streak between origin and destination.
		u.velocity = Vector2.ZERO
		u.clear_trail()

	carrier.insys_jump_cooldown = view.CARRIER_INSYS_JUMP_COOLDOWN
	view.spawn_jump_fx(dest, "arrival")
	# RENDER-LOCAL TAIL (transform 6). `cam_pos` is camera state, not sim state,
	# so the snap and its chip stay on the view: this returns "that was the local
	# player's carrier" and TacticalView._resolve_insys_jump does the two lines,
	# in the original order. `dest` is carrier.insys_jump_dest, unmodified above.
	return carrier.id == view._carrier_id


# Does this unit ride along on its carrier's in-system jump? Everything the same
# peer owns on the same side: wings, escort capitals, docked craft. NPC allies and
# mission props stay put — the ability redeploys YOUR fleet, not the sector.
static func jumps_with_carrier(u: TUnit, carrier: TUnit) -> bool:
	if u.team != carrier.team or u.owner_peer_id != carrier.owner_peer_id:
		return false
	return u.is_wing or u.is_carrier
