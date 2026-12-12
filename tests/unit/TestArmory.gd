extends "res://tests/TestBase.gd"

# =============================================================================
#  TestArmory — ArmoryScreen, the per-wing armory LoadoutScreen hosts.
#
#  RefactorPlan Phase 5.1 lifted ~700 lines of armory code out of the
#  2,150-line LoadoutScreen into scripts/ui/ArmoryScreen.gd. That extraction
#  had NO coverage at all, and TestLoadout could not catch a regression in it
#  (it was a mirror suite). This is the gate, written BEFORE the move and
#  re-pointed at the new home after it: every assertion survived, none was
#  weakened, and the only edits were the receiver (_screen → _armory) and the
#  names the move dropped the redundant `_armory_` prefix from.
#
#  Everything here drives the REAL objects — the real LoadoutScreen node and
#  the real ArmoryScreen child it hosts, the real CampaignCommands apply path,
#  and the real FactionHulls / Weapons tables. No logic is reimplemented in
#  this file; where a cost or an id is needed it is read out of the live table
#  rather than retyped (a variant's price is looked up with _vcost, never
#  written as a literal), so a data change moves the expectation with it and
#  only a BEHAVIOUR change can fail the suite.
#
#  What is covered
#    1. open / apply / cancel         — snapshot, commit, revert
#    2. pending-cost accounting       — dedup across slots, deselect, switch
#    3. perk picks                    — rank gate, slot cap, consumption, cancel
#    4. slot labels per (faction, role) — authored vs derived, every pair
#    5. gates                         — unaffordable, already-owned, no variants
#    6. command-side validation       — the apply path re-checks every gate the
#                                       screen draws (ARMORY_APPLY crosses the
#                                       wire, so the screen cannot be trusted)
#
#  ── Why there is a draw pass in here ───────────────────────────────────────
#
#  Half of the armory's rules live in _handle_click (the affordability
#  revert, the perk rank/pick/slot gates, the mod cap, APPLY's own price
#  check), and that function routes on the hit-rect arrays that _draw_page
#  builds. Reaching those rules honestly means a real draw.
#
#  queue_redraw() defers _draw() through the message queue and a suite's run()
#  is synchronous (TestRunner reads report() straight after it), so the only
#  draw a suite can get is the one in the flush BETWEEN construction and the
#  first process_frame — the same window TestStaticDraw uses. So the whole
#  click-driven scenario runs from the ARMORY screen's `draw` signal, which the
#  engine emits with that canvas item open for drawing; inside it `_draw_page`
#  may be called again and again to rebuild the rects after each click. Results
#  are recorded into `_obs` and asserted in run().
#
#  (Before Phase 5.1 the armory drew into LoadoutScreen's canvas item and this
#  hung off the HOST's draw signal. The rects moved with the code, so the
#  signal moved with them — and because a CanvasItem only draws while visible,
#  _init opens the armory before queueing its redraw.)
#
#  If that flush has not landed (it depends on the engine's first-iteration
#  physics step, not on anything this suite controls), run() replays the exact
#  same scenario directly. The rect arrays are plain GDScript appends, so they
#  still come out correct and every assertion still holds; the engine just
#  rejects the draw_* calls with "Drawing is only allowed inside
#  NOTIFICATION_DRAW" — loudly, so the log says why, rather than the suite
#  quietly skipping its click coverage.
# =============================================================================

const LoadoutScene = preload("res://scenes/LoadoutScreen.tscn")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionBase = preload("res://scripts/data/factions/FactionBase.gd")

const FED: int = Factions.Id.FEDERATION
const CAT: int = Factions.Id.CAVE_CATS
const LYC: int = Factions.Id.LYCEUM
const LIT: int = Factions.Id.LITANY

# A faction id the registry does not know — only the double below has it. Its
# hull mounts a slot class that has no entry in WEAPON_VARIANTS, which is the
# "slot whose class has no variants" case.
const EXO: int = 98
const EXOTIC_CLASS := "EXOTIC_BEAM"

# Roster indices of the fixture (see _fixture).
const W_FIGHTER := 0   # Federation — 5 slots, Federation-authored labels
const W_BOMBER  := 1   # Cave Cats  — own slot_classes, derived labels
const W_FRIGATE := 2   # Federation capital — captain perks, CAP_* classes
const W_SHUTTLE := 3   # no hardpoints at all
const W_GUNSHIP := 4   # Federation — authored labels that are NOT derivable
const W_EXOTIC  := 5   # unknown slot class

const WING_ROLES: Array = [
	"SCOUT", "FIGHTER", "HEAVY_FIGHTER", "BOMBER", "GUNSHIP", "RECON",
	"FRIGATE", "DESTROYER", "CRUISER"]


# A faction double whose fighter mounts one slot class nothing sells variants
# for. Registered for the life of the suite, unregistered in _teardown.
class ExoticFaction extends FactionBase:
	func faction_id() -> int:
		return 98

	func roster() -> Array:
		return ["FIGHTER"]

	func hulls() -> Dictionary:
		return {"FIGHTER": {"slot_classes": ["EXOTIC_BEAM", "L_CANNON"]}}


var _screen: Node2D = null
# The armory is its own screen now (RefactorPlan 5.1) — LoadoutScreen hosts one
# child instance and only forwards the eligibility predicate and the open. Every
# assertion below that used to read _screen._armory_* reads this node instead.
var _armory: Node2D = null
var _mounted := false
var _draw_passes := 0
var _obs: Dictionary = {}


func _init() -> void:
	super("Armory")
	_fixture()
	_screen = LoadoutScene.instantiate() as Node2D
	_mounted = _mount(_screen)
	if _mounted:
		_armory = _screen._armory
		# The hit-rects belong to the ARMORY node now, so the click scenario
		# has to run from ITS draw pass, not the host's. A CanvasItem only
		# draws when it is visible, and the armory is hidden until it opens —
		# so open it here, before queueing the redraw the flush will service.
		# (_drive re-opens on whatever wing each step needs.)
		_armory.open_armory(W_FIGHTER)
		_armory.draw.connect(_on_screen_draw)
		_armory.queue_redraw()


func run() -> void:
	_quiet()
	ok("harness: the loadout screen is mounted", _mounted)
	ok("harness: the host built its armory screen", _armory != null)
	if _draw_passes == 0:
		print("[Armory] no draw pass before run(); replaying the click scenario "
			+ "directly — the 'Drawing is only allowed…' errors below are that.")
		_fixture()
		_drive()
	_fixture()

	# 1 — open / apply / cancel
	_test_open_snapshots_the_wing()
	_test_open_refuses_hullless_and_bad_index()
	_test_apply_commits_exactly_the_pending()
	_test_cancel_reverts()
	_test_escape_cancels()
	_test_apply_rejects_what_it_cannot_afford()

	# 2 — pending cost
	_test_cost_ignores_stock_and_empty()
	_test_cost_dedups_across_slots()
	_test_cost_clears_on_deselect()
	_test_cost_does_not_leak_when_switching()
	_test_cost_is_zero_for_owned()
	_test_cost_follows_the_commanders_faction()

	# 3 — perks
	_test_perk_pick_is_consumed_on_apply()
	_test_cancel_does_not_consume_a_pick()
	_test_apply_rejects_more_perks_than_picks()
	_test_capital_wing_uses_captain_perks()
	_test_perk_swap_costs_a_pick()
	_test_apply_enforces_rank()
	_test_apply_enforces_perk_slots()
	_test_apply_rejects_an_unknown_perk()
	_test_apply_rejects_a_foreign_variant_id()

	# 4 — slot labels
	_test_labels_authored_for_a_federation_hull()
	_test_labels_derived_for_a_faction_hull()
	_test_every_faction_role_has_a_label_per_slot()
	_test_unknown_slot_class_still_gets_a_label()

	# 5 — the click-driven gates (recorded during the draw pass)
	_test_click_rows_match_the_hardpoints()
	_test_click_unaffordable_variant_reverts()
	_test_click_same_variant_twice_charges_once()
	_test_click_switch_and_dedup()
	_test_click_mod_slots_are_capped()
	_test_click_perk_rank_gate()
	_test_click_perk_pick_gate()
	_test_click_apply_cancel_reset()
	_test_click_no_variant_class()
	_test_wheel_scrolls_the_panel_under_the_cursor()

	_teardown()


# ── Fixture ─────────────────────────────────────────────────────────────────

# A deterministic commander + roster. Set directly rather than through
# new_campaign: the armory reads only these fields, and leaving
# WarStateManager alone keeps the suite from disturbing its neighbours.
func _fixture() -> void:
	FactionHulls.register(EXO, ExoticFaction.new())
	GameManager.local_peer_id = 0
	GameManager.faction = FED
	GameManager.carrier_class = GameManager.CarrierClass.ESCORT
	GameManager.score = 2000
	GameManager.owned_mods = _mod_keys().slice(0, 3)
	GameManager.owned_variants = {}
	GameManager.current_mission = null
	GameManager.deployed_wing_indices = []
	GameManager.reserve_wing_indices = []
	GameManager.wings = [
		_wing(WingData.WingType.FIGHTER, FED, 1, 1),
		_wing(WingData.WingType.BOMBER,  CAT, 1, 1),
		_wing(WingData.WingType.FRIGATE, FED, 1, 1, true),
		_wing(WingData.WingType.SHUTTLE, FED, 1, 1),
		_wing(WingData.WingType.GUNSHIP, FED, 1, 1),
		_wing(WingData.WingType.FIGHTER, EXO, 1, 1),
	]


func _wing(wtype: int, faction: int, skill: int, picks: int,
		captain: bool = false) -> WingData:
	var w := WingData.new()
	w.wing_type = wtype as WingData.WingType
	w.faction   = faction
	var fixed: int = int(WingData.FIXED_CRAFT.get(wtype, 5))
	w.craft_count = fixed
	w.max_craft   = fixed
	var p := PilotData.new()
	p.pilot_name = "Test %d" % wtype
	p.callsign   = "TST%d" % wtype
	p.skill_level = skill
	p.perk_picks_available = picks
	p.is_captain = captain
	w.pilot = p
	return w


func _mount(n: Node) -> bool:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null:
		return false
	var host: Node = tree.current_scene
	if host != null and is_instance_valid(host):
		host.add_child(n)
		if n.is_inside_tree():
			return true
	if tree.root != null and not n.is_inside_tree():
		tree.root.add_child(n)
	return n.is_inside_tree()


# Stop the screens redrawing on their own. Both _process methods queue a redraw
# every frame, and later suites replace GameManager.wings under them — a draw
# against a roster that no longer holds _wing_idx would be a runtime error in
# somebody else's suite.
func _quiet() -> void:
	if _screen == null:
		return
	_screen.set_process(false)
	_screen.visible = false
	if _armory != null:
		# Hiding the host hides the child too, but stop its pulse as well so
		# nothing queues a redraw against a roster the next suite replaced.
		_armory.set_process(false)


func _teardown() -> void:
	FactionHulls.unregister(EXO)
	if _screen != null:
		if _screen.is_inside_tree():
			_screen.get_parent().remove_child(_screen)
		_screen.queue_free()
		_screen = null
	_armory = null


# ── Live-table lookups (never retype a price or an id) ──────────────────────

func _variants(slot_class: String) -> Array:
	return Weapons.WEAPON_VARIANTS.get(slot_class, [])


# The nth variant id of a class (0 = stock).
func _vid(slot_class: String, n: int) -> String:
	var arr: Array = _variants(slot_class)
	if n < 0 or n >= arr.size():
		return ""
	return String((arr[n] as Dictionary)["id"])


func _vcost(slot_class: String, vid: String) -> int:
	for v_var in _variants(slot_class):
		var v: Dictionary = v_var
		if String(v["id"]) == vid:
			return int(v.get("cost", 0))
	return 0


func _mod_keys() -> Array:
	return Weapons.MOD_DEFS.keys()


func _perk_at_rank(catalog: Dictionary, rank: int) -> String:
	for k in catalog:
		if int((catalog[k] as Dictionary).get("rank_req", 1)) == rank:
			return String(k)
	return ""


# Another rank-1 perk from the same catalog — the partner of a swap / a second
# slot. Read out of the live table so a catalog edit moves with it.
func _other_perk_at_rank1(catalog: Dictionary, besides: String) -> String:
	for k in catalog:
		if String(k) != besides and int((catalog[k] as Dictionary)
				.get("rank_req", 1)) == 1:
			return String(k)
	return ""


# ── Direct tests: open / apply / cancel ─────────────────────────────────────

func _test_open_snapshots_the_wing() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.weapon_choices = []
	s.open_armory(W_FIGHTER)
	var classes: Array = s._slot_classes()
	ok("open: armory is open", s._is_open)
	eq("open: on the clicked wing", s._wing_idx, W_FIGHTER)
	eq("open: first slot selected", s._selected_slot, 0)
	eq("open: one pending entry per hardpoint",
		s._pending_choices.size(), classes.size())
	eq("open: snapshot matches pending",
		s._snapshot_choices, s._pending_choices)
	eq("open: snapshot keeps the pilot's picks",
		s._snapshot_picks, w.pilot.perk_picks_available)
	# Pending must be a copy — the revert depends on it.
	s._pending_choices[0] = _vid("L_CANNON", 1)
	ok("open: pending is a copy of the snapshot",
		String(s._snapshot_choices[0]) == "")
	s.close_armory(false)


func _test_open_refuses_hullless_and_bad_index() -> void:
	var s := _armory
	s.open_armory(W_SHUTTLE)
	ok("open: a wing with no hardpoints has no armory", not s._is_open)
	ok("shuttle reports no hardpoints",
		not _screen._wing_has_hardpoints(GameManager.wings[W_SHUTTLE]))
	ok("fighter reports hardpoints",
		_screen._wing_has_hardpoints(GameManager.wings[W_FIGHTER]))
	s.open_armory(GameManager.wings.size() + 4)
	ok("open: out-of-range index refused", not s._is_open)
	s.open_armory(-1)
	ok("open: negative index refused", not s._is_open)


func _test_apply_commits_exactly_the_pending() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FIGHTER]
	var vid := _vid("L_CANNON", 1)
	var cost := _vcost("L_CANNON", vid)
	var mod_id := String(GameManager.owned_mods[0])
	var perk_id := _perk_at_rank(Weapons.PERK_DEFS, 1)
	var score_before: int = GameManager.score

	s.open_armory(W_FIGHTER)
	s._pending_choices[0] = vid
	s._pending_mods.append(mod_id)
	s._pending_perks.append(perk_id)
	eq("apply: pending cost is the unlock price", s._pending_cost(), cost)
	s.close_armory(true)

	ok("apply: armory closed", not s._is_open)
	eq("apply: the choice reached the wing", String(w.weapon_choices[0]), vid)
	eq("apply: untouched slots stay stock", String(w.weapon_choices[1]), "")
	eq("apply: mods committed", w.mods, [mod_id])
	eq("apply: perks committed", w.pilot.perks, [perk_id])
	eq("apply: exactly the pending cost was charged",
		GameManager.score, score_before - cost)
	ok("apply: the variant is now owned campaign-wide",
		GameManager.is_variant_owned("L_CANNON", vid))


func _test_cancel_reverts() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FIGHTER]
	# Commit a known baseline first, then cancel a second edit on top of it.
	var kept := _vid("L_CANNON", 1)
	w.weapon_choices = [kept, "", "", "", ""]
	w.mods = []
	w.pilot.perks = []
	w.pilot.perk_picks_available = 1
	var score_before: int = GameManager.score
	var owned_before: bool = GameManager.is_variant_owned("M_CANNON", _vid("M_CANNON", 1))

	s.open_armory(W_FIGHTER)
	s._pending_choices[0] = _vid("L_CANNON", 2)
	s._pending_choices[2] = _vid("M_CANNON", 1)
	s._pending_mods.append(String(GameManager.owned_mods[0]))
	s._pending_perks.append(_perk_at_rank(Weapons.PERK_DEFS, 1))
	ok("cancel: there was something pending", s._pending_cost() > 0)
	s.close_armory(false)

	ok("cancel: armory closed", not s._is_open)
	eq("cancel: weapon choices untouched", w.weapon_choices, [kept, "", "", "", ""])
	eq("cancel: mods untouched", w.mods, [])
	eq("cancel: perks untouched", w.pilot.perks, [])
	eq("cancel: picks untouched", w.pilot.perk_picks_available, 1)
	eq("cancel: nothing charged", GameManager.score, score_before)
	eq("cancel: nothing unlocked",
		GameManager.is_variant_owned("M_CANNON", _vid("M_CANNON", 1)), owned_before)
	eq("cancel: pending list dropped", s._pending_choices.size(), 0)


# Esc is the armory's other exit. The armory is its own input client now, so
# this drives ITS _input; the host is handed the same event first to pin the
# other half of the handshake — while the armory is open LoadoutScreen must
# ignore everything. Esc must cancel, never apply.
func _test_escape_cancels() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.weapon_choices = []
	var score_before: int = GameManager.score
	s.open_armory(W_FIGHTER)
	s._pending_choices[0] = _vid("L_CANNON", 2)
	var ev := InputEventKey.new()
	ev.keycode = KEY_ESCAPE
	ev.pressed = true
	_screen._input(ev)
	ok("escape: the host ignores input while the armory is open", s._is_open)
	s._input(ev)
	ok("escape: closes the armory", not s._is_open)
	eq("escape: commits nothing", w.weapon_choices, [])
	eq("escape: charges nothing", GameManager.score, score_before)


func _test_apply_rejects_what_it_cannot_afford() -> void:
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.weapon_choices = []
	var vid := _vid("L_CANNON", 2)            # slot 0 of the Federation fighter
	GameManager.score = 1
	GameManager.owned_variants = {}

	# The command path re-checks the price; it must reject the whole edit, not
	# commit it at a discount or take the points for a partial apply.
	var ok_apply: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER,
		{"choices": [vid], "mods": [], "perks": []})
	ok("apply: an unaffordable edit is rejected", not ok_apply)
	eq("apply: no points taken on rejection", GameManager.score, 1)
	eq("apply: nothing equipped on rejection", w.weapon_choices, [])
	ok("apply: nothing unlocked on rejection",
		not GameManager.is_variant_owned("L_CANNON", vid))
	GameManager.score = 2000


# ── Direct tests: pending-cost accounting ───────────────────────────────────

func _test_cost_ignores_stock_and_empty() -> void:
	var s := _armory
	s.open_armory(W_FIGHTER)
	eq("cost: an untouched armory is free", s._pending_cost(), 0)
	s._pending_choices[0] = _vid("L_CANNON", 0)   # stock
	eq("cost: the stock variant is free", s._pending_cost(), 0)
	eq("cost: stock id comes from the table",
		s._stock_id("L_CANNON"), _vid("L_CANNON", 0))
	s.close_armory(false)


func _test_cost_dedups_across_slots() -> void:
	var s := _armory
	GameManager.owned_variants = {}
	var vid := _vid("L_CANNON", 1)
	var cost := _vcost("L_CANNON", vid)
	s.open_armory(W_FIGHTER)
	# The Federation fighter carries two L_CANNON hardpoints.
	s._pending_choices[0] = vid
	eq("cost: one slot charges once", s._pending_cost(), cost)
	s._pending_choices[1] = vid
	eq("cost: the same variant on a second slot is not charged twice",
		s._pending_cost(), cost)
	# A different class unlocks separately — ownership is per (class, id).
	var m_vid := _vid("M_CANNON", 1)
	s._pending_choices[2] = m_vid
	eq("cost: a second class is its own unlock",
		s._pending_cost(), cost + _vcost("M_CANNON", m_vid))
	s.close_armory(false)


func _test_cost_clears_on_deselect() -> void:
	var s := _armory
	GameManager.owned_variants = {}
	var vid := _vid("L_CANNON", 1)
	s.open_armory(W_FIGHTER)
	s._pending_choices[0] = vid
	ok("cost: selected costs something", s._pending_cost() > 0)
	s._pending_choices[0] = _vid("L_CANNON", 0)
	eq("cost: back to stock costs nothing", s._pending_cost(), 0)
	s._pending_choices[0] = vid
	s._pending_choices[0] = ""
	eq("cost: cleared slot costs nothing", s._pending_cost(), 0)
	s.close_armory(false)


func _test_cost_does_not_leak_when_switching() -> void:
	var s := _armory
	GameManager.owned_variants = {}
	var a := _vid("L_CANNON", 1)
	var b := _vid("L_CANNON", 2)
	s.open_armory(W_FIGHTER)
	s._pending_choices[0] = a
	s._pending_choices[0] = b
	eq("cost: switching a slot charges only the variant that stayed",
		s._pending_cost(), _vcost("L_CANNON", b))
	s.close_armory(false)


func _test_cost_is_zero_for_owned() -> void:
	var s := _armory
	var vid := _vid("M_CANNON", 2)
	GameManager.owned_variants = {"M_CANNON": [vid]}
	GameManager.score = 0
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.weapon_choices = []
	s.open_armory(W_FIGHTER)
	s._pending_choices[2] = vid
	s._pending_choices[3] = vid
	eq("cost: an owned variant is free on every slot", s._pending_cost(), 0)
	s.close_armory(true)
	eq("owned: equipping it with no points left still commits",
		String(w.weapon_choices[2]), vid)
	eq("owned: and charges nothing", GameManager.score, 0)
	GameManager.score = 2000
	GameManager.owned_variants = {}
	# Reset the COMMITTED choices too, not just the ownership pool. open_armory
	# re-seeds pending from w.weapon_choices, so leaving an M_CANNON variant on
	# slots 2-3 while clearing owned_variants makes it chargeable again and the
	# next test bills it on top of its own slot-0 pick.
	w.weapon_choices = []


func _test_cost_follows_the_commanders_faction() -> void:
	var s := _armory
	# Prices scale with the COMMANDER's faction (armory_cost_mul), not the
	# wing's — a seam worth pinning before the screen moves.
	var vid := _vid("L_CANNON", 1)
	var base := _vcost("L_CANNON", vid)
	GameManager.owned_variants = {}
	GameManager.faction = FED
	s.open_armory(W_FIGHTER)
	s._pending_choices[0] = vid
	eq("cost: Federation pays list price", s._pending_cost(), base)
	GameManager.faction = LYC
	eq("cost: a faction price multiplier is applied",
		s._pending_cost(), FactionHulls.armory_cost(LYC, base))
	ok("cost: the Lyceum discount is real (guards the multiplier itself)",
		FactionHulls.armory_cost(LYC, base) != base)
	s.close_armory(false)
	GameManager.faction = FED


# ── Direct tests: perks ─────────────────────────────────────────────────────

func _test_perk_pick_is_consumed_on_apply() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.pilot.perks = []
	w.pilot.perk_picks_available = 1
	var perk := _perk_at_rank(Weapons.PERK_DEFS, 1)
	s.open_armory(W_FIGHTER)
	s._pending_perks.append(perk)
	s.close_armory(true)
	eq("perk: equipped on apply", w.pilot.perks, [perk])
	eq("perk: one pick consumed", w.pilot.perk_picks_available, 0)


func _test_cancel_does_not_consume_a_pick() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.pilot.perks = []
	w.pilot.perk_picks_available = 1
	s.open_armory(W_FIGHTER)
	s._pending_perks.append(_perk_at_rank(Weapons.PERK_DEFS, 1))
	s.close_armory(false)
	eq("perk: cancel leaves the pick unspent", w.pilot.perk_picks_available, 1)
	eq("perk: cancel leaves the pilot bare", w.pilot.perks, [])


func _test_apply_rejects_more_perks_than_picks() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.pilot.perks = []
	w.pilot.perk_picks_available = 1
	w.pilot.skill_level = 4          # two slots, so only picks can bind
	w.weapon_choices = []
	var p1 := _perk_at_rank(Weapons.PERK_DEFS, 1)
	var p4 := _perk_at_rank(Weapons.PERK_DEFS, 4)
	var vid := _vid("L_CANNON", 2)
	GameManager.owned_variants = {}
	var score_before: int = GameManager.score

	var applied: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [vid], "mods": [], "perks": [p1, p4]})
	ok("perk: two perks on one pick is rejected", not applied)
	eq("perk: the pick survives the rejection", w.pilot.perk_picks_available, 1)
	eq("perk: nothing equipped", w.pilot.perks, [])
	eq("perk: the weapon half of the same edit was not committed either",
		w.weapon_choices, [])
	eq("perk: and nothing was charged", GameManager.score, score_before)
	w.pilot.skill_level = 1


func _test_capital_wing_uses_captain_perks() -> void:
	var s := _armory
	var w: WingData = GameManager.wings[W_FRIGATE]
	ok("capital: the frigate is a capital wing", w.is_capital())
	w.pilot.perks = []
	w.pilot.perk_picks_available = 1
	var cap_perk := _perk_at_rank(Weapons.CAPITAL_PERK_DEFS, 1)
	ok("capital: the captain catalog is a separate pool",
		not Weapons.PERK_DEFS.has(cap_perk))
	s.open_armory(W_FRIGATE)
	eq("capital: CAP_* slot classes",
		String(s._slot_classes()[0]), "CAP_CANNON_LIGHT")
	s._pending_perks.append(cap_perk)
	s.close_armory(true)
	eq("capital: captain perk equipped", w.pilot.perks, [cap_perk])
	eq("capital: captain pick consumed", w.pilot.perk_picks_available, 0)


# Picks are charged per perk the pilot does not already HOLD, so swapping one
# perk for another costs one. (Until the accounting was fixed, picks were
# charged on the GROWTH of the list and a same-size swap was free even at 0
# picks — a free respec the screen's own click gate refuses, since it demands
# picks_left > 0 before adding any perk, swap included. See
# _test_click_perk_pick_gate: the two now agree.)
func _test_perk_swap_costs_a_pick() -> void:
	var w: WingData = GameManager.wings[W_FIGHTER]
	var p_a := _perk_at_rank(Weapons.PERK_DEFS, 1)
	var p_b := _other_perk_at_rank1(Weapons.PERK_DEFS, p_a)
	ok("perk: the catalog has two rank-1 perks to swap between", p_b != "")
	w.pilot.skill_level = 1
	w.pilot.perks = [p_a]
	w.pilot.perk_picks_available = 0
	w.weapon_choices = []
	GameManager.score = 2000

	var at_zero: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [], "mods": [], "perks": [p_b]})
	ok("perk: a same-size swap is refused at 0 picks", not at_zero)
	eq("perk: the old perk is still the equipped one", w.pilot.perks, [p_a])
	eq("perk: no pick was spent", w.pilot.perk_picks_available, 0)
	eq("perk: nothing charged", GameManager.score, 2000)

	w.pilot.perk_picks_available = 1
	var with_pick: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [], "mods": [], "perks": [p_b]})
	ok("perk: and accepted with a pick in hand", with_pick)
	eq("perk: the swap landed", w.pilot.perks, [p_b])
	eq("perk: and cost the pick", w.pilot.perk_picks_available, 0)

	# Re-committing the list the pilot already holds buys nothing, so it must
	# stay free — only a perk that is NEW to the pilot is billed.
	var unchanged: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [], "mods": [], "perks": [p_b]})
	ok("perk: re-applying an unchanged list is accepted at 0 picks", unchanged)
	eq("perk: and costs nothing", w.pilot.perk_picks_available, 0)
	w.pilot.perks = []
	w.pilot.perk_picks_available = 1


# ARMORY_APPLY crosses the wire, so the apply path cannot lean on the screen
# for validation: it re-checks `rank_req` itself. (This pinned the opposite
# while the rank gate lived only in _handle_click — a payload that never
# went through the screen equipped a rank-5 perk on a rookie.)
func _test_apply_enforces_rank() -> void:
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.pilot.perks = []
	w.pilot.skill_level = 1
	w.pilot.perk_picks_available = 1
	w.weapon_choices = []
	w.mods = []
	GameManager.owned_variants = {}
	GameManager.score = 2000
	var p5 := _perk_at_rank(Weapons.PERK_DEFS, 5)
	var vid := _vid("L_CANNON", 1)

	var applied: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [vid], "mods": [], "perks": [p5]})
	ok("rank: an over-rank perk is rejected by the apply path", not applied)
	eq("rank: nothing equipped", w.pilot.perks, [])
	eq("rank: the pick survives the rejection", w.pilot.perk_picks_available, 1)
	eq("rank: the weapon half of the same edit did not land", w.weapon_choices, [])
	eq("rank: nothing charged", GameManager.score, 2000)
	ok("rank: and nothing unlocked",
		not GameManager.is_variant_owned("L_CANNON", vid))

	# The gate is the RANK, not the perk: promote the pilot and it goes through.
	w.pilot.skill_level = 5
	var promoted: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [], "mods": [], "perks": [p5]})
	ok("rank: the same perk applies once the pilot has the rank", promoted)
	eq("rank: equipped", w.pilot.perks, [p5])
	eq("rank: and billed one pick", w.pilot.perk_picks_available, 0)
	w.pilot.perks = []
	w.pilot.skill_level = 1
	w.pilot.perk_picks_available = 1


# The other screen-only gate: perk_slots() (2 at rank 4+, otherwise 1). With
# picks to spare it is the slot count that has to bind, and only the command
# can enforce that on a payload that never passed through the perk panel.
func _test_apply_enforces_perk_slots() -> void:
	var w: WingData = GameManager.wings[W_FIGHTER]
	var p_a := _perk_at_rank(Weapons.PERK_DEFS, 1)
	var p_b := _other_perk_at_rank1(Weapons.PERK_DEFS, p_a)
	w.pilot.perks = []
	w.pilot.skill_level = 1              # one slot …
	w.pilot.perk_picks_available = 2     # … with picks to spare, so slots bind
	GameManager.score = 2000
	eq("slots: a rank-1 pilot has one perk slot", w.pilot.perk_slots(), 1)

	var applied: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [], "mods": [], "perks": [p_a, p_b]})
	ok("slots: two perks in one slot is rejected", not applied)
	eq("slots: nothing equipped", w.pilot.perks, [])
	eq("slots: no pick spent", w.pilot.perk_picks_available, 2)
	eq("slots: nothing charged", GameManager.score, 2000)

	w.pilot.skill_level = 4              # rank 4 opens the second slot
	eq("slots: a rank-4 pilot has two", w.pilot.perk_slots(), 2)
	ok("slots: and the same pair fits",
		CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
			"choices": [], "mods": [], "perks": [p_a, p_b]}))
	eq("slots: both equipped", w.pilot.perks, [p_a, p_b])
	eq("slots: two picks spent", w.pilot.perk_picks_available, 0)
	w.pilot.perks = []
	w.pilot.skill_level = 1
	w.pilot.perk_picks_available = 1


# A perk id the wing's catalog does not know is REJECTED, not filtered out:
# committing a shorter list than the payload asked for would leave the sender's
# view and the committed state disagreeing. The two catalogs are separate
# pools, so a captain perk is "unknown" on a fighter and vice versa.
func _test_apply_rejects_an_unknown_perk() -> void:
	var w: WingData = GameManager.wings[W_FIGHTER]
	w.pilot.perks = []
	w.pilot.skill_level = 5              # rank can never be what binds here
	w.pilot.perk_picks_available = 2
	GameManager.score = 2000

	var junk: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [], "mods": [], "perks": ["NOT_A_PERK"]})
	ok("catalog: an unknown perk id is rejected, not dropped", not junk)
	eq("catalog: nothing equipped", w.pilot.perks, [])
	eq("catalog: no pick spent", w.pilot.perk_picks_available, 2)
	eq("catalog: nothing charged", GameManager.score, 2000)

	var cap_perk := _perk_at_rank(Weapons.CAPITAL_PERK_DEFS, 1)
	ok("catalog: a captain perk is not in the pilot pool",
		not Weapons.PERK_DEFS.has(cap_perk))
	ok("catalog: so it cannot be equipped on a fighter pilot",
		not CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
			"choices": [], "mods": [], "perks": [cap_perk]}))
	eq("catalog: the fighter pilot is still bare", w.pilot.perks, [])

	# The same id listed twice would fill two slots on one pick.
	var p1 := _perk_at_rank(Weapons.PERK_DEFS, 1)
	w.pilot.skill_level = 4
	ok("catalog: the same perk twice is rejected",
		not CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
			"choices": [], "mods": [], "perks": [p1, p1]}))
	eq("catalog: still bare", w.pilot.perks, [])
	eq("catalog: still holding both picks", w.pilot.perk_picks_available, 2)
	w.pilot.skill_level = 1
	w.pilot.perk_picks_available = 1

	# Mirror image: a pilot perk on a captain.
	var cap: WingData = GameManager.wings[W_FRIGATE]
	cap.pilot.perks = []
	cap.pilot.skill_level = 5
	cap.pilot.perk_picks_available = 1
	ok("catalog: a pilot perk does not fit a captain",
		not CampaignCmds.armory_apply(GameManager, W_FRIGATE, {
			"choices": [], "mods": [], "perks": [p1]}))
	eq("catalog: the captain is unchanged", cap.pilot.perks, [])
	eq("catalog: and keeps the pick", cap.pilot.perk_picks_available, 1)


# A variant id belonging to a DIFFERENT slot class used to slip through: it
# priced at 0 (find_variant misses on the wrong class), was stored verbatim on
# the wing as a choice the sim cannot resolve, and left a junk ownership row
# under the wrong class. Every non-empty, non-stock choice is now checked
# against the class of the hardpoint it sits on.
func _test_apply_rejects_a_foreign_variant_id() -> void:
	var w: WingData = GameManager.wings[W_FIGHTER]
	var kept := _vid("L_CANNON", 1)
	w.weapon_choices = [kept, "", "", "", ""]
	w.mods = []
	w.pilot.perks = []
	w.pilot.skill_level = 1
	w.pilot.perk_picks_available = 1
	GameManager.owned_variants = {"L_CANNON": [kept]}
	GameManager.score = 2000
	var classes: Array = CampaignCmds.slot_classes(w)
	eq("foreign: slot 0 mounts an L_CANNON", String(classes[0]), "L_CANNON")

	var foreign := _vid("MISSILE", 1)
	ok("foreign: the id is a real variant of its own class",
		not CampaignCmds.find_variant("MISSILE", foreign).is_empty())
	ok("foreign: and unknown on an L_CANNON mount",
		CampaignCmds.find_variant("L_CANNON", foreign).is_empty())

	var applied: bool = CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
		"choices": [foreign], "mods": [], "perks": []})
	ok("foreign: the edit is rejected", not applied)
	eq("foreign: the wing keeps what it had",
		w.weapon_choices, [kept, "", "", "", ""])
	eq("foreign: nothing charged", GameManager.score, 2000)
	ok("foreign: no junk ownership row",
		not GameManager.is_variant_owned("L_CANNON", foreign))
	eq("foreign: the ownership pool is untouched",
		(GameManager.owned_variants.get("L_CANNON", []) as Array).size(), 1)

	# An id in no catalog at all goes the same way.
	ok("foreign: an id in no catalog is rejected too",
		not CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
			"choices": ["", "", "NOT_A_VARIANT"], "mods": [], "perks": []}))
	ok("foreign: and leaves no row behind",
		not GameManager.is_variant_owned("M_CANNON", "NOT_A_VARIANT"))
	eq("foreign: still nothing charged", GameManager.score, 2000)

	# … and so does a list longer than the hull has hardpoints.
	var over: Array = []
	for _i in classes.size() + 1:
		over.append("")
	ok("foreign: more choices than hardpoints is rejected",
		not CampaignCmds.armory_apply(GameManager, W_FIGHTER,
			{"choices": over, "mods": [], "perks": []}))
	eq("foreign: the wing still carries its own slot count",
		w.weapon_choices.size(), classes.size())

	# The legitimate edit on the very same hardpoint still applies.
	var legit := _vid("L_CANNON", 2)
	var cost := _vcost("L_CANNON", legit)
	ok("foreign: a variant of the slot's own class still applies",
		CampaignCmds.armory_apply(GameManager, W_FIGHTER, {
			"choices": [legit], "mods": [], "perks": []}))
	eq("foreign: and lands on the wing", String(w.weapon_choices[0]), legit)
	eq("foreign: charging the list price", GameManager.score,
		2000 - CampaignCmds.armory_price(GameManager, cost))
	ok("foreign: unlocking it under its own class",
		GameManager.is_variant_owned("L_CANNON", legit))
	GameManager.owned_variants = {}
	GameManager.score = 2000


# ── Direct tests: slot labels ───────────────────────────────────────────────

func _test_labels_authored_for_a_federation_hull() -> void:
	var s := _armory
	s.open_armory(W_GUNSHIP)
	var classes: Array = s._slot_classes()
	var labels: Array = s._slot_labels()
	eq("labels: one per hardpoint (fed gunship)", labels.size(), classes.size())
	eq("labels: the authored Federation list is used",
		labels, Weapons.federation_slot_labels("GUNSHIP"))
	ok("labels: authored geometry, not class names",
		labels != Weapons.derived_slot_labels(classes))
	eq("labels: first gunship hardpoint", String(labels[0]), "Turret FL")
	s.close_armory(false)


func _test_labels_derived_for_a_faction_hull() -> void:
	var s := _armory
	s.open_armory(W_BOMBER)      # Cave Cats — declares its own slot_classes
	var classes: Array = s._slot_classes()
	var labels: Array = s._slot_labels()
	ok("labels: the faction hull has its own slot list",
		classes != Weapons.WING_SLOT_CLASS["BOMBER"])
	eq("labels: one per hardpoint (cave cats bomber)",
		labels.size(), classes.size())
	eq("labels: derived from the hull's own classes",
		labels, Weapons.derived_slot_labels(classes))
	ok("labels: the Federation's authored names are not borrowed",
		labels != Weapons.federation_slot_labels("BOMBER"))
	s.close_armory(false)


func _test_every_faction_role_has_a_label_per_slot() -> void:
	# The bug this replaced rendered "Slot N" placeholders, so the invariant is
	# swept over every (faction, role) the registry rosters.
	var pairs := 0
	var bad_len := 0
	var bad_label := 0
	for faction: int in [FED, CAT, LYC, LIT, EXO]:
		for role_v in WING_ROLES:
			var role: String = role_v
			if not FactionHulls.has_role(faction, role):
				continue
			var classes: Array = FactionHulls.slot_classes(faction, role)
			if classes.is_empty():
				continue
			pairs += 1
			var labels: Array = FactionHulls.slot_labels(faction, role)
			if labels.size() != classes.size():
				bad_len += 1
			for l_v in labels:
				var l: String = String(l_v)
				if l.strip_edges() == "" or l.begins_with("Slot "):
					bad_label += 1
	ok("labels: the sweep found hulls to check", pairs >= 20)
	eq("labels: every rostered hull has one label per slot", bad_len, 0)
	eq("labels: no blank or 'Slot N' placeholder anywhere", bad_label, 0)


func _test_unknown_slot_class_still_gets_a_label() -> void:
	var s := _armory
	s.open_armory(W_EXOTIC)
	var classes: Array = s._slot_classes()
	var labels: Array = s._slot_labels()
	eq("exotic: the double's slot list is used", String(classes[0]), EXOTIC_CLASS)
	eq("exotic: one label per slot", labels.size(), classes.size())
	ok("exotic: a class with no label table still reads as a name",
		String(labels[0]) != "" and not String(labels[0]).begins_with("Slot "))
	eq("exotic: a class with no variants has no stock id",
		s._stock_id(EXOTIC_CLASS), "")
	ok("exotic: and no variant to look up",
		s._find_variant(EXOTIC_CLASS, "ANYTHING").is_empty())
	s._pending_choices[0] = "WHATEVER"
	eq("exotic: an unpriceable slot adds no cost", s._pending_cost(), 0)
	s.close_armory(false)


# ── Click-driven assertions (recorded in _drive) ────────────────────────────

func _test_click_rows_match_the_hardpoints() -> void:
	eq("rows: one slot row per hardpoint",
		_i("gun_slot_rows"), _i("gun_classes"))
	eq("rows: one variant row per catalog entry",
		_i("gun_var_rows"), _variants("M_CANNON").size())
	eq("rows: clicking a slot row selects it", _i("gun_sel"), 4)
	eq("rows: the catalog follows the selected slot",
		_i("gun_var_rows_missile"), _variants("MISSILE").size())
	eq("rows: and lists that class' variants",
		_obs.get("gun_var_ids_missile", []), _ids_of("MISSILE"))


func _test_click_unaffordable_variant_reverts() -> void:
	eq("click: an unaffordable variant does not equip",
		_s("unafford_choice"), "")
	eq("click: and adds no pending cost", _i("unafford_cost"), 0)
	eq("click: the same variant equips once it is affordable",
		_s("afford_choice"), _vid("L_CANNON", 1))
	eq("click: charging the list price",
		_i("afford_cost"), _vcost("L_CANNON", _vid("L_CANNON", 1)))


func _test_click_same_variant_twice_charges_once() -> void:
	eq("click: re-clicking the equipped variant keeps it",
		_s("dup_choice"), _vid("L_CANNON", 1))
	eq("click: and does not charge twice",
		_i("dup_cost"), _vcost("L_CANNON", _vid("L_CANNON", 1)))


func _test_click_switch_and_dedup() -> void:
	eq("click: switching variants on one slot charges only the new one",
		_i("switch_cost"), _vcost("L_CANNON", _vid("L_CANNON", 2)))
	eq("click: back to stock costs nothing", _i("destock_cost"), 0)
	eq("click: the same variant on a second slot is one unlock",
		_i("dedup_cost"), _vcost("L_CANNON", _vid("L_CANNON", 1)))
	eq("click: both slots carry it", _s("dedup_choice1"), _vid("L_CANNON", 1))


func _test_click_mod_slots_are_capped() -> void:
	eq("mods: two clicks fill both frame slots", _i("mod_two"), 2)
	eq("mods: a third owned mod does not fit",
		_i("mod_full"), WingData.MAX_MOD_SLOTS)
	ok("mods: an unowned mod cannot be slotted", _b("mod_unowned_blocked"))
	ok("mods: clicking a slotted mod unslots it", _b("mod_unslot"))


func _test_click_perk_rank_gate() -> void:
	ok("perks: a perk above the pilot's rank cannot be picked",
		_b("perk_rank_blocked"))
	ok("perks: a rank-1 perk can", _b("perk_added"))
	eq("perks: a rank-1 pilot has one slot", _i("perk_slot_cap"), 1)
	ok("perks: clicking an equipped perk removes it", _b("perk_removed"))


func _test_click_perk_pick_gate() -> void:
	ok("perks: with no picks left nothing can be equipped",
		_b("perk_no_picks"))
	eq("perks: a cancelled session leaves the pick unspent",
		_i("perk_cancel_picks"), 1)
	eq("perks: and the pilot unchanged", _obs.get("perk_cancel_perks", null), [])
	eq("perks: a capital wing lists the captain catalog",
		_obs.get("cap_perk_ids", []), Weapons.CAPITAL_PERK_DEFS.keys())
	eq("perks: and equips from it",
		_obs.get("cap_perk_applied", null),
		[_perk_at_rank(Weapons.CAPITAL_PERK_DEFS, 1)])


func _test_click_apply_cancel_reset() -> void:
	ok("buttons: APPLY is refused when the price moved out of reach",
		_b("apply_blocked_open"))
	eq("buttons: and charges nothing", _i("apply_blocked_score"), 10)
	ok("buttons: CANCEL closes the armory", _b("cancel_closed"))
	# The "<missing>" defaults sit on one side only, so a scenario that never
	# ran fails here instead of comparing null to null and passing.
	eq("buttons: CANCEL commits nothing", _obs.get("cancel_choices", null),
		_obs.get("cancel_choices_before", "<missing>"))
	eq("buttons: RESET restores the snapshot",
		_obs.get("reset_choices", null), _obs.get("reset_snapshot", "<missing>"))
	ok("buttons: APPLY closes the armory", _b("apply_closed"))
	eq("buttons: APPLY charges the pending cost", _i("apply_score"),
		_i("apply_score_before") - _i("apply_cost"))
	ok("buttons: APPLY unlocks the variant", _b("apply_owned"))


func _test_click_no_variant_class() -> void:
	eq("exotic: a class with no variants lists no rows", _i("exo_var_rows"), 0)
	eq("exotic: its slot row is still there and still clickable",
		_i("exo_slot_rows"), 2)
	eq("exotic: the next slot lists its own class normally",
		_i("exo_var_rows_1"), _variants("L_CANNON").size())


# The hardpoint list of an 11-slot hull overflows its panel, so rows below the
# fold are only clickable once it scrolls — and the wheel is routed by which
# panel the cursor is over, not by a single screen-wide scroll.
func _test_wheel_scrolls_the_panel_under_the_cursor() -> void:
	ok("wheel: the 11-hardpoint list overflows its panel", _b("wheel_slot_overflows"))
	ok("wheel: the hardpoint panel scrolls down", _f("wheel_slot_down") > 0.0)
	ok("wheel: and back up to the top", _f("wheel_slot_up") == 0.0)
	ok("wheel: a catalog that fits does not scroll", _f("wheel_var_down") == 0.0)


func _ids_of(slot_class: String) -> Array:
	var out: Array = []
	for v_var in _variants(slot_class):
		out.append(String((v_var as Dictionary)["id"]))
	return out


func _i(key: String) -> int:
	return int(_obs.get(key, -9999))


func _s(key: String) -> String:
	return String(_obs.get(key, "<missing>"))


func _b(key: String) -> bool:
	return bool(_obs.get(key, false))


func _f(key: String) -> float:
	return float(_obs.get(key, -9999.0))


# ── The click scenario (runs inside the ARMORY screen's draw pass) ──────────

func _on_screen_draw() -> void:
	if _draw_passes > 0:
		return
	_draw_passes += 1
	_drive()


func _font() -> Font:
	return ThemeDB.fallback_font


# Rebuild the hit-rects. _draw_page is what owns them, so every click is
# preceded by a fresh layout — exactly what a real frame does between two
# clicks.
func _relayout() -> void:
	if _armory._is_open:
		_armory._draw_page(_font())


func _center(r: Rect2) -> Vector2:
	return r.position + r.size * 0.5


func _click_slot(idx: int) -> void:
	_relayout()
	for e_var in _armory._slot_rects:
		var e: Dictionary = e_var
		if int(e["slot_idx"]) == idx:
			_armory._handle_click(_center(e["rect"]))
			return


func _click_variant(vid: String) -> void:
	_relayout()
	for e_var in _armory._var_rects:
		var e: Dictionary = e_var
		if String(e["variant_id"]) == vid:
			_armory._handle_click(_center(e["rect"]))
			return


func _click_mod(mod_id: String) -> void:
	_relayout()
	for e_var in _armory._mod_rects:
		var e: Dictionary = e_var
		if String(e["mod_id"]) == mod_id:
			_armory._handle_click(_center(e["rect"]))
			return


func _click_perk(perk_id: String) -> void:
	_relayout()
	for e_var in _armory._perk_rects:
		var e: Dictionary = e_var
		if String(e["perk_id"]) == perk_id:
			_armory._handle_click(_center(e["rect"]))
			return


func _click_rect(r: Rect2) -> void:
	_relayout()
	_armory._handle_click(_center(r))


# A wheel notch over `r`, through the armory's own event router.
func _wheel(r: Rect2, up: bool) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_WHEEL_UP if up else MOUSE_BUTTON_WHEEL_DOWN
	ev.pressed = true
	ev.position = _center(r)
	_armory._input(ev)


func _drive() -> void:
	var s := _armory
	if s == null:
		return

	# ── Hardpoint / catalog rows, and the slot→catalog link ────────────
	s.open_armory(W_GUNSHIP)
	_relayout()
	_obs["gun_slot_rows"] = s._slot_rects.size()
	_obs["gun_classes"]   = s._slot_classes().size()
	_obs["gun_var_rows"]  = s._var_rects.size()
	_click_slot(4)                                  # the first MISSILE mount
	_obs["gun_sel"] = s._selected_slot
	_relayout()
	_obs["gun_var_rows_missile"] = s._var_rects.size()
	var missile_ids: Array = []
	for e_var in s._var_rects:
		missile_ids.append(String((e_var as Dictionary)["variant_id"]))
	_obs["gun_var_ids_missile"] = missile_ids
	s.close_armory(false)

	# ── Wheel routing: each panel scrolls its own list ─────────────────
	s.open_armory(W_BOMBER)                        # 11 hardpoints — overflows
	_relayout()
	_obs["wheel_slot_overflows"] = s._slot_max > 0.0
	_wheel(s._slot_rect, false)
	_obs["wheel_slot_down"] = s._slot_scroll
	_wheel(s._var_rect, false)               # a 3-row catalog fits
	_obs["wheel_var_down"] = s._var_scroll
	_wheel(s._slot_rect, true)
	_obs["wheel_slot_up"] = s._slot_scroll
	s.close_armory(false)

	# ── Affordability revert, dedup, switching ─────────────────────────
	var l1 := _vid("L_CANNON", 1)
	var l2 := _vid("L_CANNON", 2)
	var l0 := _vid("L_CANNON", 0)
	GameManager.owned_variants = {}
	(GameManager.wings[W_FIGHTER] as WingData).weapon_choices = []
	GameManager.score = _vcost("L_CANNON", l1) - 1      # one point short
	s.open_armory(W_FIGHTER)
	_click_variant(l1)
	_obs["unafford_choice"] = String(s._pending_choices[0])
	_obs["unafford_cost"]   = s._pending_cost()

	GameManager.score = 2000
	_click_variant(l1)
	_obs["afford_choice"] = String(s._pending_choices[0])
	_obs["afford_cost"]   = s._pending_cost()
	_click_variant(l1)                               # same row again
	_obs["dup_choice"] = String(s._pending_choices[0])
	_obs["dup_cost"]   = s._pending_cost()
	_click_variant(l2)                               # switch on the same slot
	_obs["switch_cost"] = s._pending_cost()
	_click_variant(l0)                               # back to stock
	_obs["destock_cost"] = s._pending_cost()
	_click_variant(l1)
	_click_slot(1)                                   # the second L_CANNON mount
	_click_variant(l1)
	_obs["dedup_cost"]    = s._pending_cost()
	_obs["dedup_choice1"] = String(s._pending_choices[1])

	# APPLY commits what the pending chip showed.
	_obs["apply_cost"]        = s._pending_cost()
	_obs["apply_score_before"] = GameManager.score
	_click_rect(s._apply_rect)
	_obs["apply_closed"] = not s._is_open
	_obs["apply_score"]  = GameManager.score
	_obs["apply_owned"]  = GameManager.is_variant_owned("L_CANNON", l1)

	# ── APPLY refused when the price moved out of reach ────────────────
	GameManager.owned_variants = {}
	(GameManager.wings[W_FIGHTER] as WingData).weapon_choices = []
	GameManager.score = 2000
	s.open_armory(W_FIGHTER)
	_click_variant(l2)
	GameManager.score = 10                           # the points went elsewhere
	_click_rect(s._apply_rect)
	_obs["apply_blocked_open"]  = s._is_open
	_obs["apply_blocked_score"] = GameManager.score

	# CANCEL on the same session commits nothing.
	_obs["cancel_choices_before"] = \
		(GameManager.wings[W_FIGHTER] as WingData).weapon_choices.duplicate()
	_click_rect(s._cancel_rect)
	_obs["cancel_closed"]  = not s._is_open
	_obs["cancel_choices"] = \
		(GameManager.wings[W_FIGHTER] as WingData).weapon_choices.duplicate()

	# ── RESET restores the snapshot ────────────────────────────────────
	GameManager.score = 2000
	(GameManager.wings[W_FIGHTER] as WingData).weapon_choices = [l1, "", "", "", ""]
	GameManager.owned_variants = {"L_CANNON": [l1]}
	s.open_armory(W_FIGHTER)
	_obs["reset_snapshot"] = s._snapshot_choices.duplicate()
	_click_variant(l2)
	_click_rect(s._reset_rect)
	_obs["reset_choices"] = s._pending_choices.duplicate()
	s.close_armory(false)

	# ── Frame mods: the two-slot cap and the ownership gate ────────────
	var mods: Array = _mod_keys()
	GameManager.owned_mods = [String(mods[0]), String(mods[1]), String(mods[2])]
	var unowned_mod := String(mods[mods.size() - 1])
	s.open_armory(W_FIGHTER)
	_click_mod(String(mods[0]))
	_click_mod(String(mods[1]))
	_obs["mod_two"] = s._pending_mods.size()
	_click_mod(String(mods[2]))                      # owned, but no slot left
	_obs["mod_full"] = s._pending_mods.size()
	_click_mod(unowned_mod)
	_obs["mod_unowned_blocked"] = not s._pending_mods.has(unowned_mod)
	_click_mod(String(mods[0]))                      # slotted → unslot
	_obs["mod_unslot"] = not s._pending_mods.has(String(mods[0]))
	s.close_armory(false)

	# ── Pilot perks: rank gate, slot cap, pick gate ────────────────────
	var p_rank1 := _perk_at_rank(Weapons.PERK_DEFS, 1)
	var p_rank4 := _perk_at_rank(Weapons.PERK_DEFS, 4)
	var p_other := ""
	for k in Weapons.PERK_DEFS:
		if String(k) != p_rank1 and int((Weapons.PERK_DEFS[k] as Dictionary)
				.get("rank_req", 1)) == 1:
			p_other = String(k)
			break
	var pilot: PilotData = (GameManager.wings[W_FIGHTER] as WingData).pilot
	pilot.perks = []
	pilot.skill_level = 1                            # one perk slot
	pilot.perk_picks_available = 2                   # ... but picks to spare,
	s.open_armory(W_FIGHTER)                        #     so the SLOT is what binds
	_click_perk(p_rank4)
	_obs["perk_rank_blocked"] = not s._pending_perks.has(p_rank4)
	_click_perk(p_rank1)
	_obs["perk_added"] = s._pending_perks.has(p_rank1)
	_click_perk(p_other)                             # rank-1 pilot has 1 slot
	_obs["perk_slot_cap"] = s._pending_perks.size()
	_click_perk(p_rank1)                             # equipped → remove
	_obs["perk_removed"] = s._pending_perks.is_empty()
	s.close_armory(false)

	# No picks left: rank is fine, slots are free, the pick is what binds.
	pilot.perks = []
	pilot.skill_level = 4                            # two slots
	pilot.perk_picks_available = 0
	s.open_armory(W_FIGHTER)
	_click_perk(p_rank1)
	_obs["perk_no_picks"] = not s._pending_perks.has(p_rank1)
	s.close_armory(false)

	# Cancelling a session that picked a perk must not spend the pick.
	pilot.perk_picks_available = 1
	s.open_armory(W_FIGHTER)
	_click_perk(p_rank1)
	_click_rect(s._cancel_rect)
	_obs["perk_cancel_picks"] = pilot.perk_picks_available
	_obs["perk_cancel_perks"] = pilot.perks.duplicate()
	pilot.skill_level = 1

	# ── A capital wing shows captain perks ─────────────────────────────
	var cap_wing: WingData = GameManager.wings[W_FRIGATE]
	cap_wing.pilot.perks = []
	cap_wing.pilot.perk_picks_available = 1
	cap_wing.weapon_choices = []
	GameManager.score = 2000
	s.open_armory(W_FRIGATE)
	_relayout()
	var cap_ids: Array = []
	for e_var in s._perk_rects:
		cap_ids.append(String((e_var as Dictionary)["perk_id"]))
	_obs["cap_perk_ids"] = cap_ids
	_click_perk(_perk_at_rank(Weapons.CAPITAL_PERK_DEFS, 1))
	_click_rect(s._apply_rect)
	_obs["cap_perk_applied"] = cap_wing.pilot.perks.duplicate()

	# ── A slot class nothing sells variants for ────────────────────────
	s.open_armory(W_EXOTIC)
	_relayout()
	_obs["exo_slot_rows"] = s._slot_rects.size()
	_obs["exo_var_rows"]  = s._var_rects.size()
	_click_slot(1)                                   # the L_CANNON mount
	_relayout()
	_obs["exo_var_rows_1"] = s._var_rects.size()
	s.close_armory(false)

	# Leave the armory on a state its own _draw() (which the engine runs
	# straight after this signal) can render without touching anything the
	# next suite owns.
	s.open_armory(W_FIGHTER)
	_quiet()
