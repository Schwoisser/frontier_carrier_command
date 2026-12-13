extends "res://tests/TestBase.gd"

# =============================================================================
#  TestTacticalHud — pins the TacticalView HUD HIT-RECT CONTRACT.
#
#  WHY THIS EXISTS. Nothing else in tests/ executes a single HUD function. All
#  nine clickable rects could be zeroed, shifted or left stale and the whole
#  suite run would stay green. The one structural guard
#  (TestMultiplayerSim._test_draw_paths_do_not_mutate_sim_state) scans the
#  literal path "res://scripts/ui/TacticalView.gd", so the moment HUD code
#  moves to scripts/ui/TacticalHud.gd that guard goes blind WITHOUT going red.
#  This suite is what stands between the planned HUD extraction and a dead
#  button.
#
#  THE CONTRACT. Every rect is WRITTEN by a `_draw_hud*` function and READ by
#  `_input` (hover) and `_handle_left_click` (action):
#
#    _btn_strategic    written _draw_hud              read _input / _handle_left_click
#    _btn_shop         written _draw_hud              read _input / _handle_left_click
#    _btn_drydock      written _draw_hud              read _input / _handle_left_click
#    _btn_insysjump    written _draw_hud (measured)   read _input / _handle_left_click
#    _btn_jump         written _draw_hud              read _input / _handle_left_click
#    _btn_resupply     written _draw_hud              read _input / _handle_left_click
#    _order_btn_rects  cleared _draw_hud, appended _draw_wing_panel
#    _btn_launch_wing  reset   _draw_hud, set      _draw_docked_wing_panel
#    _hangar_row_rects cleared/filled _draw_hangar_panel
#
#  FOUR LAYERS:
#    1. EXACT GEOMETRY — the five literal rects byte-for-byte; the font-measured
#       WARP chip by its four-way state ladder and its digit-count sensitivity.
#    2. ROUND TRIP — take the rect the draw pass produced, click its centre
#       through the REAL `_handle_left_click`, assert the effect.
#    3. STALENESS — a hangar row disappears when its wing dies; the dict is
#       EMPTY (not stale) on the empty-roster early return.
#    4. BASE GATING — SHOP / DRYDOCK are inert away from a friendly base.
#
#  NO MIRROR. Nothing here reimplements HUD logic. The expected rects are the
#  source literals (that is what a characterisation test is); every derived
#  value — the WARP chip width, the fall-through behaviour, the hangar ordering
#  — is read back off the live view, never recomputed here.
#
#  HOW THE DRAW PASS IS RUN. `_draw_hud()` is called directly rather than via a
#  real `_draw()`: a suite's run() is synchronous, so `queue_redraw()` cannot be
#  flushed between the ~20 differently-stated passes this file needs.
#  Godot answers every `draw_*` outside NOTIFICATION_DRAW with an engine ERROR,
#  so `Engine.print_error_messages` is switched off for the duration of the
#  call ONLY (never around a click handler). The cost of that is that a script
#  error inside the pass would not reach run_tests.sh's "SCRIPT ERROR" grep —
#  so every pass drops a sentinel into `_btn_launch_wing` first and checks the
#  pass overwrote it, which an aborted `_draw_hud` cannot do. `_incomplete` is
#  asserted zero at the end of the run.
# =============================================================================

const TV = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")
const Cmd = preload("res://scripts/net/CommandData.gd")

const SEED: int = 0x5EEDB0D
const SECTORS: int = 18

# World anchor for the controlled fleet. Far from the camera (see CAM_AWAY) so
# a click that falls THROUGH a HUD rect lands on empty space, never on a unit.
const BASE_POS := Vector2(5000.0, 5000.0)
const CAM_AWAY := Vector2(18000.0, 13000.0)

# A screen point inside no HUD rect — the fall-through control (see
# _test_fallthrough_control).
const EMPTY_SCREEN := Vector2(700.0, 300.0)

# ── Expected geometry: the literals `_draw_hud` writes. ─────────────────────
const R_STRATEGIC := Rect2(402, 2, 82, 20)
const R_SHOP      := Rect2(490, 2, 64, 20)
const R_DRYDOCK   := Rect2(560, 2, 76, 20)
const R_JUMP      := Rect2(790, 2, 156, 19)
const R_RESUPPLY  := Rect2(960, 0, 320, 44)

# `_draw_docked_wing_panel`: Rect2(440, panel_y + 10, 400, 50), panel_y = 720-72.
const R_LAUNCH := Rect2(440, 658, 400, 50)

# `_draw_wing_panel` order grid: btn 100x52, gap 4, six wide, centred on 1280,
# at panel_y + 8 = 656.
const ORDER_X0: float    = 330.0
const ORDER_PITCH: float = 104.0
const ORDER_Y: float     = 656.0
const ORDER_SIZE := Vector2(100.0, 52.0)

# `_draw_hangar_panel`: PANEL_W 232, ROW_H 40, ROW_GAP 4, first row at
# py(44) + HDR_H(20) + PAD(6).
const HANGAR_X: float     = 0.0
const HANGAR_Y0: float    = 70.0
const HANGAR_PITCH: float = 44.0
const HANGAR_SIZE := Vector2(232.0, 40.0)

# The WARP chip's fixed corner; only its width is font-measured.
const INSYS_POS := Vector2(560.0, 24.0)
const INSYS_H: float = 18.0

# Sentinel written into _btn_launch_wing before every pass. `_draw_hud`
# unconditionally overwrites it (`_btn_launch_wing = Rect2()`), so seeing it
# survive means the pass aborted part-way.
const SENTINEL := Rect2(-7, -7, -7, -7)

# Controlled unit ids. Deliberately NOT inserted in wing_idx order, so the
# hangar panel's sort is actually exercised.
const ID_AIR: int  = 9101   # airborne wing,       wing_idx 0
const ID_RDY: int  = 9102   # docked, rearmed,     wing_idx 1
const ID_REARM: int = 9103  # docked, still rearming, wing_idx 2


# Stands in for LockstepEngine so `submit_command` hands us the CommandData
# instead of applying it. Duck-typed against the two members submit_command
# touches (`active`, `submit`); `confirmed_tick` is there only because the MP
# panel reads it if it ever draws.
class CmdSink extends Node:
	var active: bool = true
	var confirmed_tick: int = 0
	var sent: Array = []

	func submit(cmd) -> void:
		sent.append(cmd)

	func clear() -> void:
		sent.clear()


var _sink: CmdSink = null
var _passes: int = 0
var _incomplete: int = 0


func _init() -> void:
	super("TacticalHud")


func run() -> void:
	GameManager.new_campaign(SECTORS, SEED)
	var v := _mount()
	var real_lockstep: Node = v._lockstep
	var fuel_before: float = GameManager.fuel
	_sink = CmdSink.new()
	v._lockstep = _sink

	# The controlled scenes reuse the live carrier's id, so every rect that is
	# keyed on it (the hangar's carrier row) stays addressable.
	ok("the mounted view spawned a carrier", v._carrier_id >= 0)
	ok("the controlled wing ids do not collide with the carrier's",
		v._carrier_id != ID_AIR and v._carrier_id != ID_RDY \
			and v._carrier_id != ID_REARM)

	# 1 — geometry
	_test_fixed_button_geometry(v)
	_test_buttons_do_not_overlap(v)
	_test_insysjump_chip_geometry(v)
	_test_order_button_grid(v)
	_test_launch_button_rect(v)
	_test_hangar_row_rects(v)

	# 3 — staleness
	_test_hangar_rows_go_stale(v)

	# 2 — round trip
	_test_fallthrough_control(v)
	_test_click_strategic(v)
	_test_click_shop_and_drydock_at_base(v)
	_test_click_resupply(v)
	_test_click_launch(v)
	_test_click_order_buttons(v)
	_test_click_hangar_row(v)
	_test_click_warp_chip(v)
	_test_click_jump_is_swallowed(v)

	# 4 — base gating
	_test_shop_drydock_inert_away_from_base(v)

	# hover side of the contract
	_test_hover_reads_every_rect(v)

	eq("every HUD pass ran to completion (no aborted _draw_hud)", _incomplete, 0)
	ok("the suite actually ran HUD passes", _passes > 0)

	v._lockstep = real_lockstep
	GameManager.fuel = fuel_before
	_sink.free()
	_sink = null
	_unmount(v)
	GameManager.new_campaign(SECTORS, SEED)


# ---------------------------------------------------------------------------
# Harness
# ---------------------------------------------------------------------------

func _mount() -> Node:
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _mk(id: int, utype: String, is_wing: bool, docked: bool):
	var u = TV.TUnit.new()
	u.id = id
	u.team = 0
	u.owner_peer_id = GameManager.local_peer_id
	u.ai_controlled = false       # default is TRUE — _is_local_unit needs false
	u.hull = 1.0
	u.unit_type = utype
	u.is_wing = is_wing
	u.docked = docked
	u.roster_idx = -1             # no WingData; every panel has a null fallback
	u.craft_idx = 0
	u.position = BASE_POS
	return u


# Install the controlled scene. `sel` is the id to leave selected (-1 = none).
# Everything the HUD pass reads that is not under test is neutralised here, so
# a pass exercises exactly the ladder the calling test is about.
func _scene(v: Node, sel: int, carrier: bool = true) -> void:
	var cid: int = v._carrier_id
	v._units.clear()

	if carrier:
		var c = _mk(cid, "carrier", false, false)
		c.is_carrier = true
		v._units[cid] = c
		v._carrier_ids = {GameManager.local_peer_id: cid}
	else:
		v._carrier_ids = {}

	# Inserted 2, 0, 1 — the panel must sort them back to 0, 1, 2.
	var w_rearm = _mk(ID_REARM, "BOMBER", true, true)
	w_rearm.wing_idx = 2
	w_rearm.dock_timer = 7.0
	w_rearm.dock_total = 12.0
	var w_air = _mk(ID_AIR, "FIGHTER", true, false)
	w_air.wing_idx = 0
	var w_rdy = _mk(ID_RDY, "FIGHTER", true, true)
	w_rdy.wing_idx = 1
	w_rdy.dock_timer = 0.0
	for u in [w_rearm, w_air, w_rdy]:
		v._units[u.id] = u

	v._wing_index = {}            # _wing_craft reads this, not _units
	v._primary_id = -1
	v._mission = null
	v._mission_state = "active"
	v._selected_id = sel
	v._inspect_id = -1
	v._rosette_open = false
	v._drag_active = false
	v._minimap_dragging = false
	v._insysjump_armed = false
	v._order_btn_hover = -1
	v._hangar_hover_id = -1
	v._launch_wing_hover = false
	v._scan_nodes = []
	v._wave_data = []
	v._notif_ttl = 0.0
	v._resupply_msg_ttl = 0.0
	v._travel_jps = []            # guarantees _carrier_on_travel_jp() == -1
	v._resupply_runs = {}
	v.cam_pos = CAM_AWAY
	_dock_at_base(v, true)


# Park (or un-park) the carrier at its own side's base. `_carrier_at_friendly_base`
# reads _base_side / _base_pos and the carrier's distance; -1 side means "no base
# in this sector", which is the away-from-base case.
func _dock_at_base(v: Node, docked: bool) -> void:
	if docked:
		v._base_side = 0
		v._base_pos = BASE_POS
	else:
		v._base_side = -1
		v._base_pos = Vector2.ZERO


# One HUD draw pass. See the header for why error printing is muted and why the
# sentinel is needed.
func _hud_pass(v: Node) -> void:
	v._btn_launch_wing = SENTINEL
	var prev := Engine.print_error_messages
	Engine.print_error_messages = false
	v._draw_hud()
	Engine.print_error_messages = prev
	_passes += 1
	if v._btn_launch_wing == SENTINEL:
		_incomplete += 1


func _click(v: Node, p: Vector2) -> void:
	_sink.clear()
	v._handle_left_click(p)


func _motion(v: Node, p: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.position = p
	v._input(ev)


func _kinds() -> Array:
	var out: Array = []
	for c in _sink.sent:
		out.append(int(c.kind))
	return out


# ---------------------------------------------------------------------------
# 1 — EXACT GEOMETRY
# ---------------------------------------------------------------------------

# The five literal rects. A layout/draw split that "hoists the Rect2 line" into
# a new file and rounds, re-origins or drops one fails right here.
func _test_fixed_button_geometry(v: Node) -> void:
	_scene(v, -1)
	_hud_pass(v)
	eq("_btn_strategic geometry", v._btn_strategic, R_STRATEGIC)
	eq("_btn_shop geometry",      v._btn_shop,      R_SHOP)
	eq("_btn_drydock geometry",   v._btn_drydock,   R_DRYDOCK)
	eq("_btn_jump geometry",      v._btn_jump,      R_JUMP)
	eq("_btn_resupply geometry",  v._btn_resupply,  R_RESUPPLY)

	# The five are written unconditionally — the base gate and the jump gate
	# change the CHROME, never the rect. Re-draw with every gate flipped and
	# the geometry must be identical.
	_dock_at_base(v, false)
	var fuel_was: float = GameManager.fuel
	GameManager.fuel = 0.0
	_hud_pass(v)
	eq("_btn_shop geometry is gate-independent",    v._btn_shop,    R_SHOP)
	eq("_btn_drydock geometry is gate-independent", v._btn_drydock, R_DRYDOCK)
	eq("_btn_jump geometry is gate-independent",    v._btn_jump,    R_JUMP)
	GameManager.fuel = fuel_was
	_dock_at_base(v, true)


# Two rects that overlap steal each other's clicks, and _handle_left_click
# checks them in a fixed order — so an overlap is a silently dead button.
# Derived from the live rects, so this fails on a shift as well as a resize.
func _test_buttons_do_not_overlap(v: Node) -> void:
	_scene(v, -1)
	_hud_pass(v)
	var named: Array = [
		["strategic", v._btn_strategic],
		["shop",      v._btn_shop],
		["drydock",   v._btn_drydock],
		["insysjump", v._btn_insysjump],
		["jump",      v._btn_jump],
		["resupply",  v._btn_resupply],
	]
	for i in named.size():
		for j in range(i + 1, named.size()):
			var a: Rect2 = named[i][1]
			var b: Rect2 = named[j][1]
			ok("%s and %s do not overlap" % [named[i][0], named[j][0]],
				not a.intersects(b))

	# Every top-bar rect must stay inside the 44 px band, or it covers world
	# the player expects to click.
	for entry in named:
		var r: Rect2 = entry[1]
		ok("%s sits inside the 44px top bar" % entry[0],
			r.position.y >= 0.0 and r.end.y <= 44.0)
		ok("%s sits inside the 1280px viewport" % entry[0],
			r.position.x >= 0.0 and r.end.x <= 1280.0)


# The hard one. The chip's WIDTH is font-measured from a label chosen by a
# four-way ladder on carrier state, so the clickable width moves with the digit
# count of a second counter. A naive "hoist the Rect2 line" extraction that
# leaves the label ladder behind (or hard-codes a width) dies here.
func _test_insysjump_chip_geometry(v: Node) -> void:
	_scene(v, -1)
	var c = v._units[v._carrier_id]

	# ready: remaining <= 0, cooldown == 0, not armed
	c.insys_jump_remaining = -1.0
	c.insys_jump_cooldown = 0.0
	v._insysjump_armed = false
	_hud_pass(v)
	var r_ready: Rect2 = v._btn_insysjump

	# armed
	v._insysjump_armed = true
	_hud_pass(v)
	var r_armed: Rect2 = v._btn_insysjump
	v._insysjump_armed = false

	# channeling
	c.insys_jump_remaining = 10.0
	_hud_pass(v)
	var r_chan: Rect2 = v._btn_insysjump
	c.insys_jump_remaining = 99.5          # ceil -> 100s, one more digit
	_hud_pass(v)
	var r_chan3: Rect2 = v._btn_insysjump
	c.insys_jump_remaining = -1.0

	# cooldown
	c.insys_jump_cooldown = 9.0
	_hud_pass(v)
	var r_cd1: Rect2 = v._btn_insysjump
	c.insys_jump_cooldown = 60.0
	_hud_pass(v)
	var r_cd2: Rect2 = v._btn_insysjump
	c.insys_jump_cooldown = 0.0

	for pair in [["ready", r_ready], ["armed", r_armed], ["channeling", r_chan],
			["cooldown", r_cd1]]:
		var r: Rect2 = pair[1]
		eq("WARP chip corner is fixed in the %s state" % pair[0],
			r.position, INSYS_POS)
		approx("WARP chip height is fixed in the %s state" % pair[0],
			r.size.y, INSYS_H)
		ok("WARP chip has a clickable width in the %s state" % pair[0],
			r.size.x > 0.0)

	# Digit-count sensitivity — the whole reason this rect is measured.
	ok("the channeling chip widens when the counter gains a digit (%.1f -> %.1f)"
			% [r_chan.size.x, r_chan3.size.x],
		r_chan3.size.x > r_chan.size.x)
	ok("the cooldown chip widens when the counter gains a digit (%.1f -> %.1f)"
			% [r_cd1.size.x, r_cd2.size.x],
		r_cd2.size.x > r_cd1.size.x)
	ok("the channeling label is wider than the ready label",
		r_chan.size.x > r_ready.size.x)

	# Ladder PRECEDENCE, expressed in widths — no label literals retyped.
	# Preconditions first, so a font that happens to measure two labels alike
	# fails loudly instead of making the precedence check vacuous.
	ok("precondition: the armed and cooldown labels measure differently",
		absf(r_armed.size.x - r_cd1.size.x) > 0.01)
	ok("precondition: the channeling and armed labels measure differently",
		absf(r_chan.size.x - r_armed.size.x) > 0.01)

	c.insys_jump_remaining = 10.0
	v._insysjump_armed = true
	_hud_pass(v)
	eq("channeling outranks armed in the label ladder",
		v._btn_insysjump, r_chan)
	c.insys_jump_remaining = -1.0
	c.insys_jump_cooldown = 9.0
	_hud_pass(v)
	eq("armed outranks cooldown in the label ladder",
		v._btn_insysjump, r_armed)
	v._insysjump_armed = false
	c.insys_jump_cooldown = 0.0

	# No carrier at all: the chip is still laid out (it reads "WARP --"), which
	# is what makes the inert-click case below reachable.
	_scene(v, -1, false)
	_hud_pass(v)
	eq("the WARP chip keeps its corner with no carrier",
		v._btn_insysjump.position, INSYS_POS)
	ok("the WARP chip keeps a width with no carrier",
		v._btn_insysjump.size.x > 0.0)


func _test_order_button_grid(v: Node) -> void:
	# Airborne wing selected -> six buttons on the fixed grid.
	_scene(v, ID_AIR)
	_hud_pass(v)
	eq("an airborne selection lays out six order buttons",
		v._order_btn_rects.size(), 6)
	for i in mini(6, v._order_btn_rects.size()):
		eq("order button %d geometry" % i, v._order_btn_rects[i],
			Rect2(ORDER_X0 + ORDER_PITCH * float(i), ORDER_Y,
				ORDER_SIZE.x, ORDER_SIZE.y))
	if v._order_btn_rects.size() == 6:
		# Centred on the 1280 viewport — derived, so a pitch/width change that
		# keeps the first rect put still fails.
		approx("the order grid is centred on the viewport",
			float((v._order_btn_rects[0] as Rect2).position.x)
				+ float((v._order_btn_rects[5] as Rect2).end.x), 1280.0)

	# Docked selection -> the docked panel draws instead; no order buttons.
	_scene(v, ID_RDY)
	_hud_pass(v)
	eq("a docked selection lays out no order buttons",
		v._order_btn_rects.size(), 0)

	# Nothing selected -> cleared.
	_scene(v, -1)
	_hud_pass(v)
	eq("no selection lays out no order buttons", v._order_btn_rects.size(), 0)

	# The carrier is not a wing — neither bottom panel draws.
	_scene(v, v._carrier_id)
	_hud_pass(v)
	eq("a carrier selection lays out no order buttons",
		v._order_btn_rects.size(), 0)


func _test_launch_button_rect(v: Node) -> void:
	_scene(v, ID_RDY)
	_hud_pass(v)
	eq("a rearmed docked wing gets the LAUNCH rect", v._btn_launch_wing, R_LAUNCH)

	_scene(v, ID_REARM)
	_hud_pass(v)
	eq("a still-rearming wing gets NO LAUNCH rect",
		v._btn_launch_wing, Rect2())

	_scene(v, ID_AIR)
	_hud_pass(v)
	eq("an airborne wing gets no LAUNCH rect", v._btn_launch_wing, Rect2())

	_scene(v, -1)
	_hud_pass(v)
	eq("no selection gets no LAUNCH rect", v._btn_launch_wing, Rect2())

	# The rect arms off dock_timer alone for a single-craft wing: drive the
	# timer to zero on the rearming wing and it must appear on the next pass.
	_scene(v, ID_REARM)
	_hud_pass(v)
	ok("precondition: the rearming wing has no LAUNCH rect",
		v._btn_launch_wing == Rect2())
	var rearming = v._units[ID_REARM]
	rearming.dock_timer = 0.0
	_hud_pass(v)
	eq("the LAUNCH rect appears the pass after the wing finishes rearming",
		v._btn_launch_wing, R_LAUNCH)


func _test_hangar_row_rects(v: Node) -> void:
	_scene(v, -1)
	_hud_pass(v)
	var keys: Array = v._hangar_row_rects.keys()
	eq("the hangar panel lays out one row per hull (carrier + 3 wings)",
		keys.size(), 4)
	eq("the carrier row is first, then wings in wing_idx order",
		keys, [v._carrier_id, ID_AIR, ID_RDY, ID_REARM])
	for i in keys.size():
		var uid: int = keys[i]
		eq("hangar row %d geometry" % i, v._hangar_row_rects[uid] as Rect2,
			Rect2(HANGAR_X, HANGAR_Y0 + HANGAR_PITCH * float(i),
				HANGAR_SIZE.x, HANGAR_SIZE.y))

	# Rows must not collide with the top bar above them or with each other.
	ok("the first hangar row clears the 44px top bar",
		float((v._hangar_row_rects[v._carrier_id] as Rect2).position.y) >= 44.0)

	# A docked wing still gets a row — the panel lists airborne AND docked.
	ok("the docked wings are listed too",
		v._hangar_row_rects.has(ID_RDY) and v._hangar_row_rects.has(ID_REARM))


# ---------------------------------------------------------------------------
# 3 — STALENESS
# ---------------------------------------------------------------------------

func _test_hangar_rows_go_stale(v: Node) -> void:
	_scene(v, -1)
	_hud_pass(v)
	ok("precondition: the wing has a row", v._hangar_row_rects.has(ID_AIR))
	var before: int = v._hangar_row_rects.size()

	# Kill it. The row must be gone on the NEXT pass, not merely re-pointed —
	# a stale rect is a click that selects a corpse.
	var doomed = v._units[ID_AIR]
	doomed.hull = 0.0
	_hud_pass(v)
	ok("a dead wing loses its hangar row", not v._hangar_row_rects.has(ID_AIR))
	eq("…and the surviving rows close the gap",
		v._hangar_row_rects.size(), before - 1)
	# Rows re-pack from the top: the first wing row now sits where the dead
	# wing's row was.
	var keys2: Array = v._hangar_row_rects.keys()
	eq("the carrier is still the first row", int(keys2[0]), v._carrier_id)
	eq("the second row re-packs onto the first wing slot",
		v._hangar_row_rects[int(keys2[1])] as Rect2,
		Rect2(HANGAR_X, HANGAR_Y0 + HANGAR_PITCH, HANGAR_SIZE.x, HANGAR_SIZE.y))

	# Empty roster: `_draw_hangar_panel` early-returns on row_count == 0. The
	# clear() must already have happened, or every row from the last pass stays
	# clickable over an empty panel.
	v._units.clear()
	v._carrier_ids = {}
	_hud_pass(v)
	eq("an empty roster leaves the row dict EMPTY, not stale",
		v._hangar_row_rects.size(), 0)

	# SUSPECT (observed, not fixed): the carrier row is laid out from
	# `_units[_carrier_id]` with NO hull check, while wing rows are filtered on
	# `hull > 0.0`. A destroyed carrier therefore keeps a clickable hangar row.
	# Pinned as-is so an extraction preserves the asymmetry rather than
	# accidentally "fixing" it unnoticed.
	_scene(v, -1)
	var dead_cv = v._units[v._carrier_id]
	dead_cv.hull = 0.0
	_hud_pass(v)
	ok("SUSPECT: a dead carrier still gets a hangar row (unfiltered)",
		v._hangar_row_rects.has(v._carrier_id))


# ---------------------------------------------------------------------------
# 2 — ROUND TRIP
# ---------------------------------------------------------------------------

# The control for every "this click was swallowed" assertion below. A click on
# empty screen space with nothing selected falls all the way through
# _handle_left_click to the carrier waypoint. If THIS stops producing a
# command, the swallow assertions become vacuous — so it is asserted first.
func _test_fallthrough_control(v: Node) -> void:
	_scene(v, -1)
	_hud_pass(v)
	_click(v, EMPTY_SCREEN)
	eq("a click on empty space falls through to a carrier waypoint",
		_kinds(), [Cmd.Kind.ADD_WAYPOINT])


func _test_click_strategic(v: Node) -> void:
	_scene(v, -1)
	_hud_pass(v)
	eq("precondition: no overlay is open", int(v._overlay_kind),
		int(v.OverlayKind.NONE))
	_click(v, v._btn_strategic.get_center())
	eq("clicking STRATEGIC opens the strategic overlay",
		int(v._overlay_kind), int(v.OverlayKind.STRATEGIC))
	eq("…and issues no command", _kinds(), [])
	v.close_overlay()
	eq("…and the overlay closes again", int(v._overlay_kind),
		int(v.OverlayKind.NONE))


func _test_click_shop_and_drydock_at_base(v: Node) -> void:
	_scene(v, -1)
	_dock_at_base(v, true)
	ok("precondition: the carrier is docked at a friendly base",
		v._carrier_at_friendly_base())
	_hud_pass(v)

	_click(v, v._btn_shop.get_center())
	eq("clicking SHOP at base opens the shop overlay",
		int(v._overlay_kind), int(v.OverlayKind.SHOP))
	v.close_overlay()

	_hud_pass(v)
	_click(v, v._btn_drydock.get_center())
	eq("clicking DRYDOCK at base opens the drydock overlay",
		int(v._overlay_kind), int(v.OverlayKind.DRYDOCK))
	v.close_overlay()
	eq("the drydock overlay closes again", int(v._overlay_kind),
		int(v.OverlayKind.NONE))


func _test_click_resupply(v: Node) -> void:
	_scene(v, -1)
	# Make the call available: the current sector held by the player's side and
	# no run recorded yet.
	var idx: int = v._current_sector_idx
	ok("precondition: the view has a current sector",
		idx >= 0 and idx < WarStateManager.sectors.size())
	if idx < 0 or idx >= WarStateManager.sectors.size():
		return
	var sector: SectorData = WarStateManager.sectors[idx]
	var prev_control: int = sector.control
	sector.control = SectorData.SectorControl.FRIENDLY
	v._resupply_runs = {}
	ok("precondition: resupply is available", v._can_call_resupply())
	_hud_pass(v)
	_click(v, v._btn_resupply.get_center())
	eq("clicking RESUPPLY submits CALL_RESUPPLY",
		_kinds(), [Cmd.Kind.CALL_RESUPPLY])

	# Gated: one call per sector visit. With a run recorded the same click must
	# submit nothing AND must not fall through to a waypoint.
	v._resupply_runs = {GameManager.local_peer_id: {"done": false}}
	ok("precondition: resupply is now unavailable", not v._can_call_resupply())
	_hud_pass(v)
	_click(v, v._btn_resupply.get_center())
	eq("a gated RESUPPLY click submits nothing and is swallowed", _kinds(), [])
	v._resupply_runs = {}
	sector.control = prev_control


func _test_click_launch(v: Node) -> void:
	_scene(v, ID_RDY)
	_hud_pass(v)
	ok("precondition: the LAUNCH rect exists", v._btn_launch_wing.size.x > 0.0)
	_click(v, v._btn_launch_wing.get_center())
	eq("clicking LAUNCH submits LAUNCH_WING", _kinds(), [Cmd.Kind.LAUNCH_WING])
	if _sink.sent.size() == 1:
		eq("…for the selected docked wing", int(_sink.sent[0].unit_id), ID_RDY)

	# Rearming: the rect is Rect2(), so the same screen point must now fall
	# through to a world click instead of launching.
	_scene(v, ID_REARM)
	_hud_pass(v)
	_click(v, R_LAUNCH.get_center())
	eq("a rearming wing's LAUNCH point falls through to the world instead",
		_kinds(), [Cmd.Kind.ADD_WAYPOINT])


func _test_click_order_buttons(v: Node) -> void:
	_scene(v, ID_AIR)
	_hud_pass(v)
	eq("precondition: six order rects", v._order_btn_rects.size(), 6)
	for i in mini(6, v._order_btn_rects.size()):
		_click(v, (v._order_btn_rects[i] as Rect2).get_center())
		eq("clicking order button %d submits SET_ORDER" % i,
			_kinds(), [Cmd.Kind.SET_ORDER])
		if _sink.sent.size() == 1:
			eq("…carrying order value %d" % i, int(_sink.sent[0].i0), i)
			eq("…for the selected wing", int(_sink.sent[0].unit_id), ID_AIR)


func _test_click_hangar_row(v: Node) -> void:
	_scene(v, -1)
	_hud_pass(v)
	for uid: int in v._hangar_row_rects.keys():
		v._selected_id = -1
		_click(v, (v._hangar_row_rects[uid] as Rect2).get_center())
		eq("clicking hangar row %d selects that hull" % uid, int(v._selected_id), uid)
		eq("…and issues no command", _kinds(), [])


func _test_click_warp_chip(v: Node) -> void:
	_scene(v, -1)
	var c = v._units[v._carrier_id]
	c.insys_jump_remaining = -1.0
	c.insys_jump_cooldown = 0.0
	v._insysjump_armed = false
	_hud_pass(v)
	_click(v, v._btn_insysjump.get_center())
	ok("clicking the ready WARP chip arms the in-system jump", v._insysjump_armed)
	eq("…and issues no command yet", _kinds(), [])

	_hud_pass(v)
	_click(v, v._btn_insysjump.get_center())
	ok("clicking it again disarms", not v._insysjump_armed)

	# The measured width is load-bearing: a point inside the right edge must
	# still arm, and one pixel past it must not (it falls through to the world).
	_hud_pass(v)
	var r: Rect2 = v._btn_insysjump
	_click(v, Vector2(r.end.x - 1.0, r.get_center().y))
	ok("a click on the chip's measured right edge still arms", v._insysjump_armed)
	v._insysjump_armed = false
	_hud_pass(v)
	_click(v, Vector2(r.end.x + 2.0, r.get_center().y))
	ok("a click past the chip's measured width does not arm",
		not v._insysjump_armed)

	# Channeling / cooldown: the chip is drawn and swallows the click, but the
	# ability must not arm.
	v._insysjump_armed = false
	c.insys_jump_remaining = 10.0
	_hud_pass(v)
	_click(v, v._btn_insysjump.get_center())
	ok("the WARP chip does not arm while channeling", not v._insysjump_armed)
	eq("…and the click is swallowed", _kinds(), [])

	c.insys_jump_remaining = -1.0
	c.insys_jump_cooldown = 30.0
	_hud_pass(v)
	_click(v, v._btn_insysjump.get_center())
	ok("the WARP chip does not arm while on cooldown", not v._insysjump_armed)
	c.insys_jump_cooldown = 0.0


# The positive JUMP path is deliberately NOT driven: _begin_jump tears down and
# reloads the sector. What is pinned is that the rect is READ at all — the
# handler returns on the rect unconditionally, so a click there must never
# reach the world fall-through, even while the jump itself is gated off.
func _test_click_jump_is_swallowed(v: Node) -> void:
	_scene(v, -1)
	eq("precondition: the carrier is not on a travel jump point",
		v._carrier_on_travel_jp(), -1)
	var sector_before: int = v._current_sector_idx
	_hud_pass(v)
	_click(v, v._btn_jump.get_center())
	eq("a gated JUMP click is swallowed, not passed to the world", _kinds(), [])
	eq("…and the sector does not change", v._current_sector_idx, sector_before)


# ---------------------------------------------------------------------------
# 4 — BASE GATING
# ---------------------------------------------------------------------------

# A layout/draw split must not promote a disabled context button into a live
# one. Away from a base the rects still exist (the buttons are drawn dimmed),
# the click is still consumed, but no overlay may open.
func _test_shop_drydock_inert_away_from_base(v: Node) -> void:
	_scene(v, -1)
	_dock_at_base(v, false)
	ok("precondition: the carrier is NOT at a friendly base",
		not v._carrier_at_friendly_base())
	_hud_pass(v)
	eq("the SHOP rect is still laid out away from base", v._btn_shop, R_SHOP)
	eq("the DRYDOCK rect is still laid out away from base",
		v._btn_drydock, R_DRYDOCK)

	_click(v, v._btn_shop.get_center())
	eq("clicking SHOP away from base opens nothing",
		int(v._overlay_kind), int(v.OverlayKind.NONE))
	eq("…and is swallowed rather than becoming a world click", _kinds(), [])

	_click(v, v._btn_drydock.get_center())
	eq("clicking DRYDOCK away from base opens nothing",
		int(v._overlay_kind), int(v.OverlayKind.NONE))
	eq("…and is swallowed rather than becoming a world click", _kinds(), [])

	# STRATEGIC is NOT base-gated — the contrast is the point of the gate test.
	_click(v, v._btn_strategic.get_center())
	eq("STRATEGIC still opens away from base",
		int(v._overlay_kind), int(v.OverlayKind.STRATEGIC))
	v.close_overlay()
	_dock_at_base(v, true)


# ---------------------------------------------------------------------------
# The hover half of the contract — _input reads the same rects _draw_hud wrote.
# ---------------------------------------------------------------------------

func _test_hover_reads_every_rect(v: Node) -> void:
	_scene(v, ID_AIR)
	_hud_pass(v)

	_motion(v, v._btn_strategic.get_center())
	ok("hovering STRATEGIC sets _strategic_hover", v._strategic_hover)
	_motion(v, v._btn_shop.get_center())
	ok("hovering SHOP sets _shop_hover", v._shop_hover)
	ok("…and clears the STRATEGIC hover", not v._strategic_hover)
	_motion(v, v._btn_drydock.get_center())
	ok("hovering DRYDOCK sets _drydock_hover", v._drydock_hover)
	_motion(v, v._btn_insysjump.get_center())
	ok("hovering the WARP chip sets _insysjump_hover", v._insysjump_hover)
	_motion(v, v._btn_jump.get_center())
	ok("hovering JUMP sets _jump_hover", v._jump_hover)
	_motion(v, v._btn_resupply.get_center())
	ok("hovering RESUPPLY sets _resupply_hover", v._resupply_hover)

	for i in mini(6, v._order_btn_rects.size()):
		_motion(v, (v._order_btn_rects[i] as Rect2).get_center())
		eq("hovering order button %d sets _order_btn_hover" % i,
			v._order_btn_hover, i)

	for uid: int in v._hangar_row_rects.keys():
		_motion(v, (v._hangar_row_rects[uid] as Rect2).get_center())
		eq("hovering hangar row %d sets _hangar_hover_id" % uid,
			int(v._hangar_hover_id), uid)

	_motion(v, EMPTY_SCREEN)
	eq("moving off the panel clears the hangar hover", int(v._hangar_hover_id), -1)
	eq("…and the order hover", v._order_btn_hover, -1)

	# LAUNCH needs a docked, rearmed selection.
	_scene(v, ID_RDY)
	_hud_pass(v)
	_motion(v, v._btn_launch_wing.get_center())
	ok("hovering LAUNCH sets _launch_wing_hover", v._launch_wing_hover)
	_motion(v, EMPTY_SCREEN)
	ok("moving off LAUNCH clears the hover", not v._launch_wing_hover)
