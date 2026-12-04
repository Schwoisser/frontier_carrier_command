class_name CommandData
extends RefCounted

# ── Command layer (multiplayer Phase 0 seam) ────────────────────────────────
#
# Every player action that MUTATES simulation state is expressed as a CommandData
# and routed through TacticalView.submit_command() → _apply_command(). In single-
# player, submit_command() applies the command immediately. Under deterministic
# lockstep (Phase 1, LockstepEngine), submit_command() instead stamps the command
# with the issuing peer + a target execution tick, broadcasts it to all peers, and
# every client calls _apply_command() on that tick — so all clients mutate state
# identically and in the same order.
#
# LOCAL-ONLY actions (NOT commands, never networked): camera pan/zoom, unit
# selection, inspect tooltip, order-rosette open/close, button hover. These never
# touch sim state, so they stay direct in _input.
#
# Campaign-surface actions (mission designation, shop, loadout, armory, carrier
# upgrade, drydock repair) are commands too (spec §11.5): every client runs the
# shared campaign, so a purchase or repair must land on every client on the same
# tick. They carry no unit (unit_id -1); _apply_command attributes them to the
# commander identified by peer_id. State-only kinds apply through
# scripts/net/CampaignCommands.gd.

enum Kind {
	SET_ORDER,         # wing leader order change (WingOrder value in i0)
	SET_STRIKE_TARGET, # wing strikes a specific enemy (enemy id in i0)
	ADD_WAYPOINT,      # append waypoint to unit (world pos in v0)
	CLEAR_WAYPOINTS,   # clear a unit's waypoint list
	DELETE_WAYPOINT,   # remove a single waypoint (index in i0)
	STANCE_TOGGLE,     # flip a wing stance key (key name in s0)
	LAUNCH_WING,       # launch a docked wing (unit_id)
	CALL_RESUPPLY,     # spawn the resupply transport (no payload)
	CARRIER_JUMP,      # begin carrier in-system jump to dest (world pos in v0)
	# ── Campaign surfaces (spec §11.5) — no unit; acts on peer_id's commander ──
	DESIGNATE_MISSION, # strategic overlay pick: target sector in i0, MissionType in i1
	LOADOUT_SET_WING,  # roster wing i0 → slot i1 (CampaignCommands.SLOT_*)
	LOADOUT_COMMIT,    # LAUNCH: reconcile live wing craft to the edited loadout
	SHOP_BUY_WING,     # buy a new wing of WingType i0
	SHOP_BUY_MOD,      # buy frame mod id s0
	SHOP_REFIT,        # refit roster wing i0; refit kind in s0 (refill/model/pilot)
	ARMORY_APPLY,      # roster wing i0; d0 = {choices, mods, perks} (String arrays)
	CARRIER_UPGRADE,   # accept the carrier-class upgrade (no payload)
	DRYDOCK_REPAIR,    # repair carrier hull to f0 (0..1); costs war ticks
	# ── Sector transitions (spec §11.4 / §11.7 WP2) ──
	TRAVEL_JUMP,       # carrier (unit_id) leaves its sector for adjacent sector i0
}

# Issuing player. 0 == local/single-player authority. Set by the lockstep engine
# to the originating peer; _apply_command uses it for ownership checks ("may this
# peer command this unit?").
var peer_id: int = 0

# Simulation tick on which this command executes. -1 == "apply immediately"
# (single-player). The lockstep engine stamps the real target tick.
var exec_tick: int = -1

var kind: int = -1
var unit_id: int = -1            # target unit (wing leader / carrier), -1 if N/A
var i0: int = 0                  # int arg: order value | enemy id | waypoint index
var s0: String = ""              # string arg: stance key
var v0: Vector2 = Vector2.ZERO   # vector arg: waypoint / jump destination
var i1: int = 0                  # second int arg: mission type | loadout slot
var f0: float = 0.0              # float arg: drydock target hull (64-bit, unlike v0)
var d0: Dictionary = {}          # structured arg: armory payload

# Sector instance this command acts in (spec §11.3). -1 == "the sender's sector":
# SectorSimDriver falls back to the instance holding the sender's carrier.
# submit_command stamps the issuing view's sector so routing is explicit.
var sector_idx: int = -1


# ── Builders ────────────────────────────────────────────────────────────────
# Static constructors keep call sites in _input terse and self-documenting.

static func _make(kind_: int, unit_id_: int) -> CommandData:
	var c := CommandData.new()
	c.kind = kind_
	c.unit_id = unit_id_
	return c

static func set_order(unit_id_: int, order_: int) -> CommandData:
	var c := _make(Kind.SET_ORDER, unit_id_)
	c.i0 = order_
	return c

static func set_strike_target(unit_id_: int, enemy_id_: int) -> CommandData:
	var c := _make(Kind.SET_STRIKE_TARGET, unit_id_)
	c.i0 = enemy_id_
	return c

static func add_waypoint(unit_id_: int, world_pos: Vector2) -> CommandData:
	var c := _make(Kind.ADD_WAYPOINT, unit_id_)
	c.v0 = world_pos
	return c

static func clear_waypoints(unit_id_: int) -> CommandData:
	return _make(Kind.CLEAR_WAYPOINTS, unit_id_)

static func delete_waypoint(unit_id_: int, index_: int) -> CommandData:
	var c := _make(Kind.DELETE_WAYPOINT, unit_id_)
	c.i0 = index_
	return c

static func stance_toggle(unit_id_: int, key_: String) -> CommandData:
	var c := _make(Kind.STANCE_TOGGLE, unit_id_)
	c.s0 = key_
	return c

static func launch_wing(unit_id_: int) -> CommandData:
	return _make(Kind.LAUNCH_WING, unit_id_)

static func call_resupply() -> CommandData:
	return _make(Kind.CALL_RESUPPLY, -1)

static func carrier_jump(unit_id_: int, dest: Vector2) -> CommandData:
	var c := _make(Kind.CARRIER_JUMP, unit_id_)
	c.v0 = dest
	return c

static func travel_jump(unit_id_: int, dest_sector: int) -> CommandData:
	var c := _make(Kind.TRAVEL_JUMP, unit_id_)
	c.i0 = dest_sector
	return c

static func designate_mission(sector_idx: int, mission_type: int) -> CommandData:
	var c := _make(Kind.DESIGNATE_MISSION, -1)
	c.i0 = sector_idx
	c.i1 = mission_type
	return c

static func loadout_set_wing(wing_idx: int, slot: int) -> CommandData:
	var c := _make(Kind.LOADOUT_SET_WING, -1)
	c.i0 = wing_idx
	c.i1 = slot
	return c

static func loadout_commit() -> CommandData:
	return _make(Kind.LOADOUT_COMMIT, -1)

static func shop_buy_wing(wing_type: int) -> CommandData:
	var c := _make(Kind.SHOP_BUY_WING, -1)
	c.i0 = wing_type
	return c

static func shop_buy_mod(mod_id: String) -> CommandData:
	var c := _make(Kind.SHOP_BUY_MOD, -1)
	c.s0 = mod_id
	return c

static func shop_refit(wing_idx: int, refit_kind: String) -> CommandData:
	var c := _make(Kind.SHOP_REFIT, -1)
	c.i0 = wing_idx
	c.s0 = refit_kind
	return c

static func armory_apply(wing_idx: int, choices: Array, mods: Array,
		perks: Array) -> CommandData:
	var c := _make(Kind.ARMORY_APPLY, -1)
	c.i0 = wing_idx
	c.d0 = {
		"choices": choices.duplicate(),
		"mods": mods.duplicate(),
		"perks": perks.duplicate(),
	}
	return c

static func carrier_upgrade() -> CommandData:
	return _make(Kind.CARRIER_UPGRADE, -1)

static func drydock_repair(target_hull: float) -> CommandData:
	var c := _make(Kind.DRYDOCK_REPAIR, -1)
	c.f0 = target_hull
	return c


# ── Wire format ───────────────────────────────────────────────────────────
# Plain Dictionary so the lockstep engine can var_to_bytes() it for ENet without
# coupling CommandData to a transport. Vector2 components are stored as floats;
# determinism does not depend on the wire (all peers receive identical bytes) —
# it depends on _apply_command running them in identical tick order.

func to_dict() -> Dictionary:
	return {
		"p": peer_id, "t": exec_tick, "k": kind, "u": unit_id,
		"i": i0, "s": s0, "x": v0.x, "y": v0.y,
		"j": i1, "f": f0, "d": d0.duplicate(true), "q": sector_idx,
	}

static func from_dict(d: Dictionary) -> CommandData:
	var c := CommandData.new()
	c.peer_id   = int(d.get("p", 0))
	c.exec_tick = int(d.get("t", -1))
	c.kind      = int(d.get("k", -1))
	c.unit_id   = int(d.get("u", -1))
	c.i0        = int(d.get("i", 0))
	c.s0        = String(d.get("s", ""))
	c.v0        = Vector2(float(d.get("x", 0.0)), float(d.get("y", 0.0)))
	c.i1        = int(d.get("j", 0))
	c.f0        = float(d.get("f", 0.0))
	c.sector_idx = int(d.get("q", -1))
	var payload: Variant = d.get("d", {})
	c.d0        = (payload as Dictionary).duplicate(true) if payload is Dictionary else {}
	return c
