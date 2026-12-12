extends "res://tests/TestBase.gd"

# =============================================================================
#  TestLoadout — DEPLOY / RESERVE / STANDBY, the bay + escort budgets, and the
#  wing shop's purchase gates.
#
#  This suite used to be a MIRROR: it reimplemented the loadout rules over
#  Dictionary fakes and asserted against its own copy. Three of those copies
#  had drifted away from the game:
#
#    * BAY_SLOTS was missing RECON and all three capitals, so the escort
#      budget — the whole reason capitals do not compete for bays — was
#      invisible to it;
#    * WING_COSTS was missing RECON, the Frigate, the Destroyer and the
#      Cruiser, and knew nothing about the faction price multiplier or the
#      carrier-class gate on the Cruiser;
#    * the row-click "cycle" was flatly WRONG. It asserted DEPLOY → RESERVE on
#      a click; the live screen collapses a deployed wing straight to STANDBY
#      (LoadoutScreen._handle_row_click), so the mirror's happiest assertion
#      described behaviour the game does not have.
#
#  Everything below now drives the real objects: GameManager.set_default_loadout,
#  CampaignCommands (the apply path every overlay and bot routes through), and
#  a live LoadoutScreen taking real InputEventMouseButtons on the hit-rects its
#  own _seed_input_rects built. Nothing in this file reimplements a rule.
#
#  NOT reachable this way, and deliberately left out rather than mirrored: the
#  SHOP tab's own rows (refit list, mod chips, wing buy buttons) and the
#  loadout panel's budget readout. Their hit-rects are built inside
#  ShopPanel.draw_panel / _draw_right_panel, which need a real draw pass; the
#  purchase RULES they submit are covered here through CampaignCommands, and
#  the refit-availability rule the shop lists from — moved out of the screen
#  in RefactorPlan 5.2 — is CampaignCommands.available_refits, covered in
#  TestCampaignCommands. What IS asserted here is the seam: the screen owns a
#  ShopPanel and that panel submits through the screen's own command path.
# =============================================================================

const LoadoutScene = preload("res://scenes/LoadoutScreen.tscn")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const UIChrome = preload("res://scripts/ui/UIChrome.gd")

const FED: int = Factions.Id.FEDERATION
const CAT: int = Factions.Id.CAVE_CATS

const WT_SCOUT     := WingData.WingType.SCOUT
const WT_FIGHTER   := WingData.WingType.FIGHTER
const WT_HEAVY     := WingData.WingType.HEAVY_FIGHTER
const WT_BOMBER    := WingData.WingType.BOMBER
const WT_GUNSHIP   := WingData.WingType.GUNSHIP
const WT_SHUTTLE   := WingData.WingType.SHUTTLE
const WT_RECON     := WingData.WingType.RECON
const WT_FRIGATE   := WingData.WingType.FRIGATE
const WT_DESTROYER := WingData.WingType.DESTROYER
const WT_CRUISER   := WingData.WingType.CRUISER

# GameManager.CarrierClass — written as plain ints, the way every other suite
# does (TestGameManager, TestFactionLyceum).
const CLASS_ESCORT := 0
const CLASS_FLEET  := 1

var _screen: Node2D = null
var _closed_count := 0
var _closed_launched := false


func _init() -> void:
	super("Loadout")


func run() -> void:
	_mount_screen()

	_test_default_loadout_fills_up_to_bay_limit()
	_test_default_loadout_skips_inoperational_wings()
	_test_default_loadout_stops_at_bay_limit()
	_test_capitals_use_the_escort_budget()
	_test_bays_used_counts_deployed_and_reserve()

	_test_row_click_toggles_deploy_and_standby()
	_test_row_click_collapses_reserve_to_standby()
	_test_row_click_blocked_when_no_bay_space()
	_test_row_click_ignores_an_inoperational_wing()
	_test_set_wing_slot_reserve_and_rejections()

	_test_shop_panel_is_wired_to_the_screen()

	_test_launch_needs_a_wing()
	_test_back_closes_without_launching()

	_test_buy_wing_needs_points()
	_test_buy_wing_needs_a_free_bay()
	_test_buy_wing_needs_the_carrier_class()
	_test_buy_wing_needs_the_faction_to_roster_it()

	_test_slot_tables_are_complete()
	_test_shop_prices_cover_every_rostered_wing()
	_test_craft_ladder_keeps_its_own_thresholds()

	_teardown()


# ── Harness ─────────────────────────────────────────────────────────────────

func _mount_screen() -> void:
	_fixture([])
	_screen = LoadoutScene.instantiate() as Node2D
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return
	# Never visible and never processing: the screen is here for its input
	# routing and its seeded hit-rects, not to draw.
	_screen.visible = false
	tree.root.add_child(_screen)
	_screen.set_process(false)
	_screen.closed.connect(_on_closed)


func _teardown() -> void:
	if _screen == null:
		return
	if _screen.is_inside_tree():
		_screen.get_parent().remove_child(_screen)
	_screen.queue_free()
	_screen = null


func _on_closed(launched: bool) -> void:
	_closed_count += 1
	_closed_launched = launched


# Put the local commander on a known roster. Wings are real WingData with real
# pilots, so is_operational() / bay_slots_used() / escort_slots_used() answer
# for themselves.
func _fixture(types: Array, carrier_class: int = CLASS_ESCORT,
		faction: int = FED) -> void:
	GameManager.local_peer_id = 0
	GameManager.faction = faction
	GameManager.carrier_class = carrier_class
	GameManager.score = 0
	GameManager.current_mission = null
	GameManager.deployed_wing_indices = []
	GameManager.reserve_wing_indices = []
	GameManager.wings = []
	for t in types:
		GameManager.wings.append(_wing(int(t), faction))
	if _screen != null:
		_screen._seed_input_rects()


func _wing(wtype: int, faction: int = FED) -> WingData:
	var w := WingData.new()
	w.wing_type = wtype as WingData.WingType
	w.faction   = faction
	var fixed: int = int(WingData.FIXED_CRAFT.get(wtype, 5))
	w.max_craft   = fixed
	w.craft_count = fixed
	var p := PilotData.new()
	p.pilot_name = "Pilot %d" % wtype
	p.callsign   = "CS%d" % wtype
	w.pilot = p
	return w


# A real left-click at `p`, through the screen's own _input routing.
func _click(p: Vector2) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.position = p
	_screen._input(ev)


func _click_rect(r: Rect2) -> void:
	_click(r.position + r.size * 0.5)


# Centre-left of a wing row — clear of the ARMORY button, which sits on the
# row's right edge and takes click priority.
func _row_point(idx: int) -> Vector2:
	var r: Rect2 = _screen._row_rects[idx]
	return Vector2(r.position.x + 24.0, r.position.y + r.size.y * 0.5)


func _deployed() -> Array:
	return GameManager.deployed_wing_indices


func _reserve() -> Array:
	return GameManager.reserve_wing_indices


# ── Default loadout (GameManager.set_default_loadout) ───────────────────────

func _test_default_loadout_fills_up_to_bay_limit() -> void:
	# 1 + 1 + 2 bays against an Escort carrier's 6 — everything fits.
	_fixture([WT_FIGHTER, WT_FIGHTER, WT_BOMBER])
	GameManager.set_default_loadout()
	eq("default: all three wings deployed when they fit", _deployed().size(), 3)
	eq("default: nothing parked in reserve", _reserve().size(), 0)
	eq("default: bays used is the sum of the wings",
		CampaignCmds.bays_used(GameManager), 4)


func _test_default_loadout_skips_inoperational_wings() -> void:
	_fixture([WT_FIGHTER, WT_FIGHTER])
	(GameManager.wings[0] as WingData).craft_count = 0      # wiped out
	ok("default: the wiped wing is not operational",
		not (GameManager.wings[0] as WingData).is_operational())
	GameManager.set_default_loadout()
	eq("default: an inoperational wing is skipped", _deployed().size(), 1)
	eq("default: the operational one is deployed", int(_deployed()[0]), 1)


func _test_default_loadout_stops_at_bay_limit() -> void:
	var types: Array = []
	for i in 8:
		types.append(WT_FIGHTER)
	_fixture(types)
	var bays: int = GameManager.carrier_bay_count()
	GameManager.set_default_loadout()
	eq("default: deployment stops at the bay count", _deployed().size(), bays)
	eq("default: and the budget is exactly full",
		CampaignCmds.bays_used(GameManager), bays)


func _test_capitals_use_the_escort_budget() -> void:
	# Six fighters fill every bay; the capitals must still deploy, because they
	# draw on the escort budget instead (this is what the old mirror could not
	# see — it had no capitals in its table at all).
	_fixture([WT_FIGHTER, WT_FIGHTER, WT_FIGHTER, WT_FIGHTER, WT_FIGHTER,
		WT_FIGHTER, WT_FRIGATE, WT_FRIGATE, WT_FRIGATE])
	var bays: int = GameManager.carrier_bay_count()
	var escorts: int = GameManager.carrier_escort_count()
	GameManager.set_default_loadout()
	eq("escorts: capitals cost no bays",
		CampaignCmds.bays_used(GameManager), bays)
	eq("escorts: the escort budget fills separately",
		CampaignCmds.escorts_used(GameManager), escorts)
	eq("escorts: six small craft plus the escorts that fit",
		_deployed().size(), bays + escorts)
	eq("escorts: a frigate claims no bay slot",
		(GameManager.wings[6] as WingData).bay_slots_used(), 0)


func _test_bays_used_counts_deployed_and_reserve() -> void:
	_fixture([WT_FIGHTER, WT_HEAVY, WT_BOMBER])
	GameManager.deployed_wing_indices = [0]
	GameManager.reserve_wing_indices  = [1]
	eq("bays: deployed and reserve both count",
		CampaignCmds.bays_used(GameManager),
		(GameManager.wings[0] as WingData).bay_slots_used()
			+ (GameManager.wings[1] as WingData).bay_slots_used())
	eq("bays: a standby wing costs nothing",
		CampaignCmds.escorts_used(GameManager), 0)


# ── Row clicks on the live screen ───────────────────────────────────────────

func _test_row_click_toggles_deploy_and_standby() -> void:
	_fixture([WT_FIGHTER])
	_click(_row_point(0))
	ok("row click: STANDBY → DEPLOY", _deployed().has(0))
	ok("row click: and not into reserve", not _reserve().has(0))
	_click(_row_point(0))
	# The live screen frees the bay immediately — it does NOT step through
	# RESERVE on the way out.
	ok("row click: DEPLOY → STANDBY, not RESERVE", not _deployed().has(0))
	ok("row click: still not in reserve", not _reserve().has(0))


func _test_row_click_collapses_reserve_to_standby() -> void:
	_fixture([WT_FIGHTER])
	GameManager.reserve_wing_indices = [0]
	_click(_row_point(0))
	ok("row click: RESERVE → STANDBY", not _reserve().has(0))
	ok("row click: and not into deploy", not _deployed().has(0))


func _test_row_click_blocked_when_no_bay_space() -> void:
	# Six fighters fill the Escort carrier's bays; the bomber cannot get in.
	_fixture([WT_FIGHTER, WT_FIGHTER, WT_FIGHTER, WT_FIGHTER, WT_FIGHTER,
		WT_FIGHTER, WT_BOMBER])
	GameManager.set_default_loadout()
	var before: int = _deployed().size()
	_click(_row_point(6))
	eq("row click: a wing that does not fit stays put",
		_deployed().size(), before)
	ok("row click: and lands in neither list",
		not _deployed().has(6) and not _reserve().has(6))


func _test_row_click_ignores_an_inoperational_wing() -> void:
	_fixture([WT_FIGHTER])
	(GameManager.wings[0] as WingData).craft_count = 0
	_click(_row_point(0))
	ok("row click: a wiped wing cannot be deployed", not _deployed().has(0))


func _test_set_wing_slot_reserve_and_rejections() -> void:
	_fixture([WT_FIGHTER, WT_BOMBER])
	ok("slot: RESERVE is reachable through the command",
		CampaignCmds.set_wing_slot(GameManager, 0, CampaignCmds.SLOT_RESERVE))
	ok("slot: the wing is in reserve", _reserve().has(0))
	ok("slot: STANDBY clears it",
		CampaignCmds.set_wing_slot(GameManager, 0, CampaignCmds.SLOT_STANDBY))
	ok("slot: and it is in neither list",
		not _reserve().has(0) and not _deployed().has(0))
	ok("slot: an out-of-range index is rejected",
		not CampaignCmds.set_wing_slot(GameManager, 7, CampaignCmds.SLOT_DEPLOY))
	(GameManager.wings[1] as WingData).craft_count = 0
	ok("slot: an inoperational wing is rejected",
		not CampaignCmds.set_wing_slot(GameManager, 1, CampaignCmds.SLOT_DEPLOY))


# ── The SHOP panel seam (RefactorPlan 5.2) ──────────────────────────────────
#
# SHOP is a right-panel MODE, not a page: the panel draws onto this screen's
# canvas and this screen keeps routing the page's input. The one thing that
# must hold without a draw pass is the command path — a purchase has to leave
# through the screen's own _submit, which is what TacticalView replaces with
# submit_command when the screen is hosted. A panel holding its own sink would
# bypass lockstep in a campaign match and desync it.
func _test_shop_panel_is_wired_to_the_screen() -> void:
	if _screen == null:
		return
	var shop: RefCounted = _screen._shop
	ok("shop: the screen owns a ShopPanel", shop != null)
	if shop == null:
		return
	ok("shop: purchases route through the screen's own command path",
		shop.command_sink == Callable(_screen, "_submit"))
	# Nothing drawn yet in this suite, so no row exists to hit: the router must
	# say so rather than submitting a command on a stale rect.
	_fixture([WT_FIGHTER])
	GameManager.score = 99999
	ok("shop: a click with no rows submits nothing",
		not shop.handle_click(Vector2(1000, 400)))
	eq("shop: and spends nothing", GameManager.score, 99999)
	eq("shop: and mints nothing", GameManager.wings.size(), 1)


# ── Bottom bar ──────────────────────────────────────────────────────────────

func _test_launch_needs_a_wing() -> void:
	_fixture([WT_FIGHTER])
	_closed_count = 0
	_click_rect(_screen._btn_launch)
	eq("launch: refused with nothing deployed or in reserve", _closed_count, 0)

	GameManager.reserve_wing_indices = [0]
	_click_rect(_screen._btn_launch)
	eq("launch: a reserve wing alone is enough", _closed_count, 1)
	ok("launch: the screen closes as a launch", _closed_launched)

	GameManager.reserve_wing_indices = []
	GameManager.deployed_wing_indices = [0]
	_click_rect(_screen._btn_launch)
	eq("launch: a deployed wing alone is enough", _closed_count, 2)


func _test_back_closes_without_launching() -> void:
	_fixture([WT_FIGHTER])
	_closed_count = 0
	_closed_launched = true
	_click_rect(_screen._btn_back)
	eq("back: closes the overlay", _closed_count, 1)
	ok("back: and does not launch", not _closed_launched)


# ── Shop purchase gates (CampaignCommands.buy_wing) ─────────────────────────

func _test_buy_wing_needs_points() -> void:
	_fixture([])
	GameManager.score = CampaignCmds.wing_cost(FED, WT_FIGHTER) - 1
	ok("shop: a purchase one point short is refused",
		not CampaignCmds.buy_wing(GameManager, WT_FIGHTER, 1))
	eq("shop: nothing was minted", GameManager.wings.size(), 0)
	GameManager.score = CampaignCmds.wing_cost(FED, WT_FIGHTER)
	ok("shop: the exact price buys it",
		CampaignCmds.buy_wing(GameManager, WT_FIGHTER, 1))
	eq("shop: the wing joined the roster", GameManager.wings.size(), 1)
	eq("shop: the points were spent", GameManager.score, 0)
	ok("shop: a bought wing gets a pilot",
		(GameManager.wings[0] as WingData).pilot != null)
	ok("shop: and auto-deploys when a bay is free", _deployed().has(0))


func _test_buy_wing_needs_a_free_bay() -> void:
	_fixture([WT_FIGHTER, WT_FIGHTER, WT_FIGHTER, WT_FIGHTER, WT_FIGHTER,
		WT_FIGHTER])
	GameManager.set_default_loadout()
	GameManager.score = 99999
	ok("shop: no bay left, no purchase",
		not CampaignCmds.buy_wing(GameManager, WT_FIGHTER, 1))
	eq("shop: and no points taken", GameManager.score, 99999)


func _test_buy_wing_needs_the_carrier_class() -> void:
	_fixture([], CLASS_ESCORT)
	GameManager.score = 99999
	ok("shop: the Cruiser is gated on the carrier class",
		not CampaignCmds.buy_wing(GameManager, WT_CRUISER, 1))
	_fixture([], CLASS_FLEET)
	GameManager.score = 99999
	ok("shop: a Fleet carrier may buy one",
		CampaignCmds.buy_wing(GameManager, WT_CRUISER, 1))
	eq("shop: it costs escort slots, not bays",
		CampaignCmds.bays_used(GameManager), 0)
	ok("shop: and fills the escort budget",
		CampaignCmds.escorts_used(GameManager) > 0)


func _test_buy_wing_needs_the_faction_to_roster_it() -> void:
	_fixture([], CLASS_ESCORT, CAT)
	GameManager.score = 99999
	eq("shop: a role the faction lacks has no price",
		CampaignCmds.wing_cost(CAT, WT_GUNSHIP), -1)
	ok("shop: and cannot be bought",
		not CampaignCmds.buy_wing(GameManager, WT_GUNSHIP, 1))
	ok("shop: a role it does roster can be",
		CampaignCmds.buy_wing(GameManager, WT_FIGHTER, 1))
	eq("shop: the wing flies the buyer's faction",
		(GameManager.wings[0] as WingData).faction, CAT)
	_fixture([])


# ── The tables the old mirror copied ────────────────────────────────────────

func _test_slot_tables_are_complete() -> void:
	var missing_bays := 0
	var missing_craft := 0
	for wtype_v in WingData.WingType.values():
		var wtype: int = int(wtype_v)
		if not WingData.BAY_SLOTS.has(wtype):
			missing_bays += 1
		if not WingData.FIXED_CRAFT.has(wtype):
			missing_craft += 1
	eq("tables: every wing type has a bay cost", missing_bays, 0)
	eq("tables: every wing type has a craft count", missing_craft, 0)
	for wtype_v in [WT_FRIGATE, WT_DESTROYER, WT_CRUISER]:
		var wtype: int = int(wtype_v)
		eq("tables: capital %d costs no bay" % wtype,
			int(WingData.BAY_SLOTS[wtype]), 0)
		ok("tables: capital %d costs escort slots" % wtype,
			int(WingData.ESCORT_SLOTS.get(wtype, 0)) > 0)
		eq("tables: capital %d flies as a single hull" % wtype,
			int(WingData.FIXED_CRAFT[wtype]), 1)
	for wtype_v in [WT_SCOUT, WT_FIGHTER, WT_RECON]:
		eq("tables: light airframe %d takes one bay" % int(wtype_v),
			int(WingData.BAY_SLOTS[int(wtype_v)]), 1)
	for wtype_v in [WT_HEAVY, WT_BOMBER, WT_GUNSHIP]:
		eq("tables: heavy airframe %d takes two bays" % int(wtype_v),
			int(WingData.BAY_SLOTS[int(wtype_v)]), 2)


func _test_shop_prices_cover_every_rostered_wing() -> void:
	# Every buyable type the Federation rosters must have a price; the only
	# wing type with no price is the Shuttle (not a shop item).
	var priced := 0
	for wtype_v in WingData.WingType.values():
		var wtype: int = int(wtype_v)
		var cost: int = CampaignCmds.wing_cost(FED, wtype)
		if wtype == WT_SHUTTLE:
			eq("prices: the shuttle is not for sale", cost, -1)
			continue
		ok("prices: %s has a price" % CampaignCmds.wing_type_key(wtype), cost > 0)
		priced += 1
	eq("prices: every airframe but the shuttle is priced",
		priced, WingData.WingType.values().size() - 1)
	ok("prices: RECON is in the shop", CampaignCmds.wing_cost(FED, WT_RECON) > 0)
	ok("prices: the shop list is faction-filtered",
		CampaignCmds.shop_wing_types(CAT).size()
			< CampaignCmds.shop_wing_types(FED).size())


# ── The craft-count ladder ──────────────────────────────────────────────────
#
# _craft_col is NOT the 0.60 / 0.30 hull ladder the rest of the game uses: it
# is thirds of a wing's craft count, and RefactorPlan Phase 3 kept it separate
# on purpose. Its body now routes through UIChrome.pct_col with its own
# thresholds, so pin the thresholds here — a future "cleanup" that drops the
# 0.66 / 0.33 arguments would silently recolour every craft-count readout.
func _test_craft_ladder_keeps_its_own_thresholds() -> void:
	if _screen == null:
		return
	ok("craft ladder: 1.00 is accent",
		_col_eq(_craft_col_at(1.0), UIChrome.C_ACCENT))
	ok("craft ladder: exactly 0.66 is still accent",
		_col_eq(_craft_col_at(0.66), UIChrome.C_ACCENT))
	ok("craft ladder: 0.60 is warn, not accent (the hull ladder would say accent)",
		_col_eq(_craft_col_at(0.60), UIChrome.C_WARN))
	ok("craft ladder: exactly 0.33 is warn",
		_col_eq(_craft_col_at(0.33), UIChrome.C_WARN))
	ok("craft ladder: 0.30 is danger (the hull ladder would say warn)",
		_col_eq(_craft_col_at(0.30), UIChrome.C_DANGER))
	ok("craft ladder: 0.00 is danger",
		_col_eq(_craft_col_at(0.0), UIChrome.C_DANGER))


func _craft_col_at(pct: float) -> Color:
	var c: Color = _screen.call("_craft_col", pct)
	return c


func _col_eq(a: Color, b: Color) -> bool:
	return absf(a.r - b.r) < 0.0005 and absf(a.g - b.g) < 0.0005 \
		and absf(a.b - b.b) < 0.0005 and absf(a.a - b.a) < 0.0005
