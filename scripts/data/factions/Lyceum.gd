extends "res://scripts/data/factions/FactionBase.gd"

# Lyceum — faction package (specs/factions.md §1.3, work package F2).
#
# A research fleet: every gun is a lance beam. Beams reach further, are hard to
# dodge, never run dry and hit harder the longer they stay on one target. The
# price is thin hulls, slow small craft, expensive wings and a slow turnaround.
#
# What lives where:
#   HULLS / DEFAULTS  numbers per hull (shape: FactionBase.gd)
#   TRAITS            every trait number below, for tools and tests
#   hooks             beam accuracy, no ammunition, focus ramp, dock time,
#                     and the missile / torpedo intercept of the two screens
#   draw_placeholder  a simple ring-and-line silhouette per role
#
# All numbers are first-pass targets from the spec; balance is a later package.

const Factions = preload("res://scripts/data/Factions.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")

# ── Trait numbers (spec §1.3) ───────────────────────────────────────────────

# Lance beams.
const BEAM_RANGE_MUL: float = 1.25      # every gun reaches further
const BEAM_EVASION_MUL: float = 0.5     # a beam ignores half the target's evasion

# Focus: a beam held on one target ramps up.
const FOCUS_PER_SEC: float = 0.10       # +10 % damage per second on target
const FOCUS_MAX_BONUS: float = 0.50     # capped at +50 %
# A beam counts as "held" while it keeps firing at the same target. It may miss
# this many seconds past its own cooldown (turning, a blocked arc) before the
# ramp is lost.
const FOCUS_HOLD_GRACE: float = 1.0
const FOCUS_SLOTS: int = 8              # hardpoints per hull that track focus

# Deep sensors.
const SENSOR_MUL: float = 1.40
# The Archive carries the best sensors in the game: on top of SENSOR_MUL. The
# commander carrier's Federation detect range is 200 px, so this gives 1610 px,
# past the Lens scout's 1400 px.
const ARCHIVE_SENSOR_MUL: float = 5.75

# Research.
const ARMORY_COST_MUL: float = 0.6      # weapon variants and frame mods
const NEW_WING_MODEL: int = 0           # bought wings arrive on the Current model

# Drawbacks.
const HULL_MUL: float = 0.75            # frail: every ship
const SMALL_SPEED_MUL: float = 0.88     # slow small craft
const SMALL_TURN_MUL: float = 0.90
const COST_MUL: float = 1.4             # wing purchase and refill
const DOCK_TIME_MUL: float = 1.5        # rearm and repair

# Screens: the Mirror gunship and the Monitor frigate burn down hostile
# missiles and torpedoes. One attempt per cooldown at the nearest one in range.
const MIRROR_PD_RANGE: float = 320.0
const MIRROR_PD_COOLDOWN: float = 0.8
const MIRROR_PD_CHANCE: float = 0.55
const MONITOR_PD_RANGE: float = 520.0
const MONITOR_PD_COOLDOWN: float = 0.5
const MONITOR_PD_CHANCE: float = 0.65

const TRAITS: Dictionary = {
	"beam_range_mul": BEAM_RANGE_MUL,
	"beam_evasion_mul": BEAM_EVASION_MUL,
	"focus_per_sec": FOCUS_PER_SEC,
	"focus_max_bonus": FOCUS_MAX_BONUS,
	"focus_hold_grace": FOCUS_HOLD_GRACE,
	"sensor_mul": SENSOR_MUL,
	"archive_sensor_mul": ARCHIVE_SENSOR_MUL,
	"armory_cost_mul": ARMORY_COST_MUL,
	"new_wing_model": NEW_WING_MODEL,
	"hull_mul": HULL_MUL,
	"small_speed_mul": SMALL_SPEED_MUL,
	"small_turn_mul": SMALL_TURN_MUL,
	"cost_mul": COST_MUL,
	"dock_time_mul": DOCK_TIME_MUL,
	"mirror_pd_range": MIRROR_PD_RANGE,
	"mirror_pd_cooldown": MIRROR_PD_COOLDOWN,
	"mirror_pd_chance": MIRROR_PD_CHANCE,
	"monitor_pd_range": MONITOR_PD_RANGE,
	"monitor_pd_cooldown": MONITOR_PD_COOLDOWN,
	"monitor_pd_chance": MONITOR_PD_CHANCE,
}

# ── Hulls ───────────────────────────────────────────────────────────────────

const _SMALL_CRAFT: Dictionary = {"speed": SMALL_SPEED_MUL, "turn_rate": SMALL_TURN_MUL}

# Merged under every role. "weapon_mul" scales the ranges below by
# BEAM_RANGE_MUL, so every range in this file is written BEFORE that bonus.
const DEFAULTS: Dictionary = {
	"stat_mul": {"detect_range": SENSOR_MUL},
	"weapon_mul": {"cannon": {"range": BEAM_RANGE_MUL}},
	"hull_mul": HULL_MUL,
	"cost_mul": COST_MUL,
	"armory_cost_mul": ARMORY_COST_MUL,
	"new_wing_model": NEW_WING_MODEL,
}

# Every hardpoint is a hitscan beam ("cannon") that draws no ammunition
# ("none"). No hull carries a missile or a torpedo.

# Lens — scout. One light beam; its job is the sensor.
const _LENS: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 230.0, "cd_max": 0.50, "damage_mul": 0.55, "hp_x": 0.0, "hp_y": -11.0},
]

# Prism — fighter. Twin beams.
const _PRISM: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 280.0, "cd_max": 0.45, "damage_mul": 1.05, "hp_x": 0.0, "hp_y": -12.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 280.0, "cd_max": 0.45, "damage_mul": 1.05, "hp_x": 0.0, "hp_y": -12.0},
]

# Lancet — heavy fighter. One anti-capital lance and two beams.
const _LANCET: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 360.0, "cd_max": 0.90, "damage_mul": 2.2, "bias_capital": 1.6, "hp_x": 0.0, "hp_y": -15.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.95, "hp_x": 0.0, "hp_y": -15.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 0.55, "damage_mul": 0.95, "hp_x": 0.0, "hp_y": -15.0},
]

# Mirror — gunship. Two all-round beams; also a missile screen (MIRROR_PD_*).
const _MIRROR: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_OMNI, "range": 260.0, "cd_max": 0.55, "damage_mul": 0.90, "bias_fighter": 1.2, "hp_x": -11.5, "hp_y": -11.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_OMNI, "range": 260.0, "cd_max": 0.55, "damage_mul": 0.90, "bias_fighter": 1.2, "hp_x": 11.5, "hp_y": -11.5},
]

# Null — cloaked striker. One strike lance and a light beam.
const _NULL: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 300.0, "cd_max": 1.20, "damage_mul": 2.6, "bias_capital": 1.5, "hp_x": 0.0, "hp_y": -14.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0, "arc_half": Weapons.ARC_NARROW, "range": 260.0, "cd_max": 0.45, "damage_mul": 0.50, "hp_x": 0.0, "hp_y": -14.0},
]

# Monitor — frigate. Point-defence picket: anti-fighter beams on three sides,
# and the stronger missile screen (MONITOR_PD_*).
const _MONITOR: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 620.0, "cd_max": 0.90, "damage_mul": 0.55, "bias_fighter": 1.3, "hp_x": 0.0, "hp_y": -43.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,   "range": 560.0, "cd_max": 0.85, "damage_mul": 0.45, "bias_fighter": 1.4, "hp_x": -8.5, "hp_y": -8.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,   "range": 560.0, "cd_max": 0.85, "damage_mul": 0.45, "bias_fighter": 1.4, "hp_x": 8.5, "hp_y": -8.0},
]

# Theorem — destroyer. One long beam (1200 px after the range bonus, so it
# reaches from the destroyer's standoff ring) and two light side beams.
const _THEOREM: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 960.0, "cd_max": 1.60, "damage_mul": 1.9, "bias_capital": 1.5, "hp_x": 0.0, "hp_y": -54.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,   "range": 580.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": 0.0, "hp_y": -54.5},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,   "range": 580.0, "cd_max": 0.85, "damage_mul": 0.40, "bias_fighter": 1.4, "hp_x": 0.0, "hp_y": -54.5},
]

# Proof — cruiser. One siege lance and two broadside beams.
const _PROOF: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": 0.0,       "arc_half": Weapons.ARC_QUARTER, "range": 900.0, "cd_max": 1.50, "damage_mul": 2.6, "bias_capital": 1.4, "hp_x": 0.0, "hp_y": -66.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.55, "hp_x": 0.0, "hp_y": -66.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_BROAD,   "range": 700.0, "cd_max": 0.95, "damage_mul": 0.55, "hp_x": 0.0, "hp_y": -66.0},
]

# Archive — carrier. Two weak side beams; it fights with its sensors and wings.
const _ARCHIVE_COMMAND: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_REAR, "range": 600.0, "cd_max": 1.5, "damage_mul": 0.40, "hp_x": -9.5, "hp_y": -58.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_REAR, "range": 600.0, "cd_max": 1.5, "damage_mul": 0.40, "hp_x": 9.5, "hp_y": -58.0},
]
const _ARCHIVE_NPC: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_REAR, "range": 680.0, "cd_max": 1.5, "damage_mul": 0.50, "hp_x": -9.5, "hp_y": -58.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_REAR, "range": 680.0, "cd_max": 1.5, "damage_mul": 0.50, "hp_x": 9.5, "hp_y": -58.0},
]
const _ARCHIVE_SUPPORT: Array = [
	{"kind": "cannon", "ordnance": "none", "arc_center": -PI / 2.0, "arc_half": Weapons.ARC_REAR, "range": 760.0, "cd_max": 1.4, "damage_mul": 0.40, "hp_x": -9.5, "hp_y": -58.0},
	{"kind": "cannon", "ordnance": "none", "arc_center": PI / 2.0,  "arc_half": Weapons.ARC_REAR, "range": 760.0, "cd_max": 1.4, "damage_mul": 0.40, "hp_x": 9.5, "hp_y": -58.0},
]

const _NO_ORDNANCE: Array = [0, 0, 0]

const HULLS: Dictionary = {
	"CARRIER": {
		"stat_mul": {"detect_range": ARCHIVE_SENSOR_MUL},
		"weapons": {
			"PLAYER_CARRIER": _ARCHIVE_COMMAND,
			"carrier": _ARCHIVE_NPC,
			"support_carrier": _ARCHIVE_SUPPORT,
		},
	},
	"SCOUT": {
		"stat_mul": _SMALL_CRAFT,
		"weapons": _LENS,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["L_CANNON"],
	},
	"FIGHTER": {
		"stat_mul": _SMALL_CRAFT,
		"weapons": _PRISM,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["M_CANNON", "M_CANNON"],
	},
	"HEAVY_FIGHTER": {
		"stat_mul": _SMALL_CRAFT,
		"weapons": _LANCET,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["H_CANNON", "M_CANNON", "M_CANNON"],
	},
	"GUNSHIP": {
		"stat_mul": _SMALL_CRAFT,
		"weapons": _MIRROR,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["M_CANNON", "M_CANNON"],
	},
	"RECON": {
		"stat_mul": _SMALL_CRAFT,
		"weapons": _NULL,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["H_CANNON", "L_CANNON"],
	},
	"FRIGATE": {
		"weapons": _MONITOR,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT"],
	},
	"DESTROYER": {
		"weapons": _THEOREM,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["CAP_CANNON_HEAVY", "CAP_CANNON_LIGHT", "CAP_CANNON_LIGHT"],
	},
	"CRUISER": {
		"weapons": _PROOF,
		"ordnance": _NO_ORDNANCE,
		"slot_classes": ["CAP_CANNON_HEAVY", "CAP_CANNON_MEDIUM", "CAP_CANNON_MEDIUM"],
	},
}

# Unit type → [range px, cooldown s, chance] for the hulls that screen.
const _PD_BY_TYPE: Dictionary = {
	"GUNSHIP": [MIRROR_PD_RANGE, MIRROR_PD_COOLDOWN, MIRROR_PD_CHANCE],
	"FRIGATE": [MONITOR_PD_RANGE, MONITOR_PD_COOLDOWN, MONITOR_PD_CHANCE],
	"frigate": [MONITOR_PD_RANGE, MONITOR_PD_COOLDOWN, MONITOR_PD_CHANCE],
}

# ── Trait state (u.fstate; all ints, hashed) ────────────────────────────────
# Per hardpoint i:  "ft<i>" target id the beam is held on
#                   "fs<i>" sim tick the hold began
#                   "fx<i>" sim tick after which the hold is lost
# Per screen hull:  "pd"    sim tick of its next intercept attempt
const _K_TARGET: Array = ["ft0", "ft1", "ft2", "ft3", "ft4", "ft5", "ft6", "ft7"]
const _K_START: Array = ["fs0", "fs1", "fs2", "fs3", "fs4", "fs5", "fs6", "fs7"]
const _K_EXPIRE: Array = ["fx0", "fx1", "fx2", "fx3", "fx4", "fx5", "fx6", "fx7"]
const _K_PD: String = "pd"
# Static config stamped on each hardpoint copy: its index in u.weapons.
const _W_INDEX: String = "beam_idx"

const _SALT_INTERCEPT: int = 0x4C59_5044

# Render-only numbers for the beam line.
const _BEAM_LIFE: float = 0.22
const _BEAM_WIDTH: float = 1.0
const _BEAM_FOCUS_WIDTH: float = 2.0
# The beam is the shooter's side colour (picked by the view at draw time), lightened.
const _BEAM_LIGHTEN: float = 0.35


func faction_id() -> int:
	return Factions.Id.LYCEUM


func hulls() -> Dictionary:
	return HULLS


func defaults() -> Dictionary:
	return DEFAULTS


func trait_constants() -> Dictionary:
	return TRAITS


# ── Lance beams ─────────────────────────────────────────────────────────────

# Each hardpoint copy learns its own index, so focus can be tracked per beam.
func on_weapons(_view, u: TUnitScript) -> void:
	for i in u.weapons.size():
		(u.weapons[i] as Dictionary)[_W_INDEX] = i


# A beam ignores half the target's evasion.
func target_evasion(_view, _attacker: TUnitScript, _w: Dictionary,
		_defender: TUnitScript, evasion: float) -> float:
	return evasion * BEAM_EVASION_MUL


# A beam draws no ammunition, whatever the hardpoint row says.
func shot_ordnance(_view, _u: TUnitScript, _w: Dictionary, _ordnance: String) -> String:
	return "none"


# ── Focus ───────────────────────────────────────────────────────────────────

# Damage bonus (0 .. FOCUS_MAX_BONUS) after `ticks` sim steps on one target.
static func focus_bonus(ticks: int, sim_dt: float) -> float:
	return clampf(FOCUS_PER_SEC * float(ticks) * sim_dt, 0.0, FOCUS_MAX_BONUS)


# The bonus hardpoint `w` of `u` currently holds against `target_id`.
func focus_on(view, u, w: Dictionary, target_id: int) -> float:
	var i: int = int(w.get(_W_INDEX, -1))
	if i < 0 or i >= FOCUS_SLOTS:
		return 0.0
	var fs: Dictionary = u.fstate
	if int(fs.get(_K_TARGET[i], -1)) != target_id:
		return 0.0
	var now: int = view._sim_tick
	return focus_bonus(now - int(fs.get(_K_START[i], now)), view.SIM_DT)


# Every shot: keep or restart the hold. The ramp restarts when the beam moves
# to another target or stopped firing for longer than its cooldown plus the
# grace. `w["cd"]` was just set to the real time until the next shot.
func shot_kind(view, attacker: TUnitScript, w: Dictionary,
		target: TUnitScript, kind: String) -> String:
	var i: int = int(w.get(_W_INDEX, -1))
	if i < 0 or i >= FOCUS_SLOTS or target == null:
		return kind
	var now: int = view._sim_tick
	var fs: Dictionary = attacker.fstate
	var tid: int = target.id
	if int(fs.get(_K_TARGET[i], -1)) != tid or now > int(fs.get(_K_EXPIRE[i], -1)):
		fs[_K_TARGET[i]] = tid
		fs[_K_START[i]] = now
	fs[_K_EXPIRE[i]] = now + int(ceil(
		(float(w.get("cd", 0.0)) + FOCUS_HOLD_GRACE) / view.SIM_DT))
	return kind


# A hit: apply the focus the beam has built on this target.
func outgoing_damage(view, attacker: TUnitScript, w: Dictionary,
		defender: TUnitScript, dmg: float) -> float:
	if not w.has(_W_INDEX):
		return dmg
	var bonus: float = focus_on(view, attacker, w, defender.id)
	# Beam line — render-only, never read by the sim. Thicker as focus builds.
	view._tracers.append({
		"from": view._hardpoint_world(attacker, w), "to": defender.position,
		"ttl": _BEAM_LIFE, "life": _BEAM_LIFE,
		"team": attacker.team, "lighten": _BEAM_LIGHTEN,
		"width": _BEAM_WIDTH + _BEAM_FOCUS_WIDTH * (bonus / FOCUS_MAX_BONUS),
	})
	return dmg * (1.0 + bonus)


# ── Turnaround ──────────────────────────────────────────────────────────────

func dock_time(_view, _u: TUnitScript, seconds: float) -> float:
	return seconds * DOCK_TIME_MUL


# ── Screens (Mirror, Monitor) ───────────────────────────────────────────────

# Each screen hull that is ready tries to burn down the nearest hostile missile
# or torpedo inside its range. Only those two kinds are ever touched.
func on_tick(view, _dt: float) -> void:
	var projectiles: Array = view._projectiles
	if projectiles.is_empty():
		return
	var now: int = view._sim_tick
	for u in view._units.values():
		if u.traits != self or u.docked or u.hull <= 0.0:
			continue
		if not _PD_BY_TYPE.has(u.unit_type):
			continue
		if int(u.fstate.get(_K_PD, 0)) > now:
			continue
		var pd: Array = _PD_BY_TYPE[u.unit_type]
		var idx: int = _nearest_ordnance(projectiles, u, float(pd[0]))
		if idx < 0:
			continue
		u.fstate[_K_PD] = now + int(ceil(float(pd[1]) / view.SIM_DT))
		var p: Dictionary = projectiles[idx]
		var hit: bool = SimRand.chance(
			SimRand.mix([now, u.id, int(p["pid"]), _SALT_INTERCEPT]), float(pd[2]))
		var at: Vector2 = p["pos"]
		# Render-only: the intercept beam, and a flash when it lands.
		view._tracers.append({
			"from": u.position, "to": at, "ttl": _BEAM_LIFE, "life": _BEAM_LIFE,
			"team": u.team, "lighten": _BEAM_LIGHTEN,
			"width": _BEAM_WIDTH,
		})
		if hit:
			projectiles.remove_at(idx)
			view._flashes.append({"pos": at, "ttl": 0.28})
			if projectiles.is_empty():
				return


# Index of the nearest hostile missile / torpedo within `reach` of `u`, or -1.
# The first one in list order wins a tie.
func _nearest_ordnance(projectiles: Array, u, reach: float) -> int:
	var best: int = -1
	var best_d2: float = reach * reach
	var team: int = u.team
	var from: Vector2 = u.position
	for i in projectiles.size():
		var p: Dictionary = projectiles[i]
		var kind: String = String(p.get("kind", ""))
		if kind != "missile" and kind != "torpedo":
			continue
		if int(p.get("team", team)) == team:
			continue
		var d2: float = from.distance_squared_to(p["pos"] as Vector2)
		if d2 < best_d2:
			best_d2 = d2
			best = i
	return best


# ── Placeholder silhouettes ─────────────────────────────────────────────────
# Rings and thin lines, one per role, until the sprites exist. Render-only.

func draw_placeholder(canvas, role: String, pos: Vector2, facing: float,
		col: Color, _carrier_class: int) -> bool:
	var fwd := Vector2(cos(facing), sin(facing))
	var side := Vector2(-fwd.y, fwd.x)
	match role:
		"scout":      # Lens — a small ring and a sight line
			canvas.draw_arc(pos, 3.0, 0.0, TAU, 12, col, 1.0)
			canvas.draw_line(pos + fwd * 3.0, pos + fwd * 7.0, col, 1.0)
		"fighter":    # Prism — an open triangle
			_tri(canvas, pos, fwd, side, 6.0, 4.0, col)
		"heavy_fighter":   # Lancet — a needle with a ring at the tail
			canvas.draw_line(pos - fwd * 3.0, pos + fwd * 9.0, col, 1.4)
			canvas.draw_arc(pos - fwd * 3.0, 3.0, 0.0, TAU, 12, col, 1.0)
		"gunship":    # Mirror — a ring behind a flat plate
			canvas.draw_arc(pos, 4.5, 0.0, TAU, 14, col, 1.0)
			canvas.draw_line(pos + fwd * 6.0 - side * 6.0,
				pos + fwd * 6.0 + side * 6.0, col, 1.4)
		"recon":      # Null — a broken ring around a dot
			canvas.draw_arc(pos, 4.5, facing + 0.6, facing + PI - 0.6, 8, col, 1.0)
			canvas.draw_arc(pos, 4.5, facing + PI + 0.6, facing + TAU - 0.6, 8, col, 1.0)
			canvas.draw_circle(pos, 1.2, col)
		"frigate":    # Monitor — a ring, a core and a short spine
			canvas.draw_arc(pos, 8.0, 0.0, TAU, 20, col, 1.2)
			canvas.draw_circle(pos, 2.0, col)
			canvas.draw_line(pos + fwd * 8.0, pos + fwd * 12.0, col, 1.2)
		"destroyer":  # Theorem — a long spine with a ring aft
			canvas.draw_line(pos - fwd * 10.0, pos + fwd * 16.0, col, 1.4)
			canvas.draw_arc(pos - fwd * 5.0, 6.0, 0.0, TAU, 18, col, 1.2)
		"cruiser":    # Proof — two rings on a heavy spine
			canvas.draw_arc(pos, 12.0, 0.0, TAU, 24, col, 1.4)
			canvas.draw_arc(pos, 6.0, 0.0, TAU, 16, col, 1.0)
			canvas.draw_line(pos - fwd * 12.0, pos + fwd * 20.0, col, 1.6)
		"carrier_escort":
			_archive(canvas, pos, fwd, side, 14.0, col)
		"carrier":
			_archive(canvas, pos, fwd, side, 17.0, col)
		"carrier_super":
			_archive(canvas, pos, fwd, side, 21.0, col)
		"support_carrier":
			_archive(canvas, pos, fwd, side, 12.0, col)
		_:
			return false   # transport, station, shuttle: the Federation blip
	return true


func _tri(canvas, pos: Vector2, fwd: Vector2, side: Vector2, length: float,
		half_width: float, col: Color) -> void:
	var nose: Vector2 = pos + fwd * length
	var left: Vector2 = pos - fwd * (length * 0.6) - side * half_width
	var right: Vector2 = pos - fwd * (length * 0.6) + side * half_width
	canvas.draw_line(nose, left, col, 1.0)
	canvas.draw_line(left, right, col, 1.0)
	canvas.draw_line(right, nose, col, 1.0)


# Archive — a wide dish: outer ring, inner ring, a cross-bar and a short prow.
func _archive(canvas, pos: Vector2, fwd: Vector2, side: Vector2, r: float,
		col: Color) -> void:
	canvas.draw_arc(pos, r, 0.0, TAU, 32, col, 1.4)
	canvas.draw_arc(pos, r * 0.45, 0.0, TAU, 18, col, 1.0)
	canvas.draw_line(pos - side * r, pos + side * r, col, 1.0)
	canvas.draw_line(pos + fwd * r, pos + fwd * (r + 5.0), col, 1.4)
