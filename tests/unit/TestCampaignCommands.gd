extends "res://tests/TestBase.gd"

# Campaign surfaces as commands (spec §11.7, work package 3). Every mutation the
# STRATEGIC / SHOP / LOADOUT / UPGRADE / DRYDOCK overlays make is a CommandData
# applied through TacticalView._apply_command, credited to the commander named
# by cmd.peer_id — never implicitly to the local player. These tests drive the
# REAL _apply_command on a mounted multi-commander TacticalView (same shape as
# TestCampaignBattle):
#
#   1. each kind lands on the issuing commander (local human → flat fields AND
#      the mirrored PlayerState; bot ally → only its PlayerState),
#   2. an unknown peer's command is dropped, not credited to the local player,
#   3. submit_command applies immediately outside a networked match (SP),
#   4. every new kind round-trips through to_dict / from_dict.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const BattleSpecScript = preload("res://scripts/net/BattleSpec.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")

const HUMAN := 0
const BOT_ALLY := 1_000_001
const BOT_FOE := 1_000_002
const UNKNOWN_PEER := 4242


func _init() -> void:
	super("CampaignCommands")


func run() -> void:
	_test_designate_mission()
	_test_loadout_set_wing()
	_test_loadout_commit_reconciles_issuer_only()
	_test_shop_buy_wing()
	_test_shop_buy_mod()
	_test_shop_refit()
	_test_available_refits()
	_test_armory_apply()
	_test_armory_apply_validates_the_payload()
	_test_carrier_upgrade()
	_test_drydock_repair()
	_test_unknown_peer_is_dropped()
	_test_submit_applies_immediately_outside_match()
	_test_round_trip_every_kind()
	_test_base_is_side_relative()
	_test_base_services_reach_an_enemy_side_commander()


# ---------------------------------------------------------------------------
# Fixture
# ---------------------------------------------------------------------------

func _seats() -> Array:
	return [
		{"peer_id": HUMAN,    "side": 0, "is_bot": false, "name": "HUMAN"},
		{"peer_id": BOT_ALLY, "side": 0, "is_bot": true,  "name": "ALLY"},
		{"peer_id": BOT_FOE,  "side": 1, "is_bot": true,  "name": "FOE"},
	]


func _spec() -> Object:
	var spec = BattleSpecScript.new()
	spec.sector_idx = 0
	spec.match_seed = 4242
	for seat: Dictionary in _seats():
		var cs = BattleSpecScript.CommanderSpec.new()
		cs.owner_id = int(seat["peer_id"])
		cs.team = int(seat["side"])
		cs.is_bot = bool(seat["is_bot"])
		cs.is_local_human = not cs.is_bot and cs.owner_id == GameManager.local_peer_id
		spec.commanders.append(cs)
	return spec


func _mount() -> Node:
	GameManager.local_peer_id = HUMAN
	GameManager.start_multi_commander_campaign(18, 4242, _seats())
	GameManager.push_local_to_state(HUMAN)
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	v.begin_battle(_spec())
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


# Stamp the issuing commander the way LockstepEngine.submit does.
func _as(cmd, pid: int):
	cmd.peer_id = pid
	return cmd


# Give both commanders a war chest so purchases are never score-gated.
func _fund(amount: int) -> void:
	GameManager.score = amount
	GameManager.push_local_to_state(HUMAN)
	GameManager.player(BOT_ALLY).score = amount


# ---------------------------------------------------------------------------
# Per-kind application
# ---------------------------------------------------------------------------

func _test_designate_mission() -> void:
	var v := _mount()
	var cands: Array[MissionData] = CampaignCmds.mission_candidates(0)
	ok("side-0 candidates exist", not cands.is_empty())
	if cands.is_empty():
		_unmount(v)
		return
	var pick: MissionData = cands[0]
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	GameManager.clear_designation()
	GameManager.push_local_to_state(HUMAN)

	v._apply_command(_as(CommandDataScript.designate_mission(
		pick.target_sector_idx, int(pick.mission_type)), BOT_ALLY))
	eq("ally target set", ally.designated_target_idx, pick.target_sector_idx)
	eq("ally mission type set", ally.designated_mission_type, int(pick.mission_type))
	eq("human designation untouched", GameManager.designated_target_idx, -1)
	ok("human MissionData untouched", GameManager.designated_mission == null)

	v._apply_command(_as(CommandDataScript.designate_mission(
		pick.target_sector_idx, int(pick.mission_type)), HUMAN))
	ok("human MissionData set", GameManager.designated_mission != null)
	eq("human target set", GameManager.designated_target_idx, pick.target_sector_idx)
	eq("human registry mirrored", GameManager.player(HUMAN).designated_target_idx,
		pick.target_sector_idx)

	# A pick that is not on offer (no candidate targets sector -1) is rejected.
	GameManager.clear_designation()
	v._apply_command(_as(CommandDataScript.designate_mission(-1, 0), HUMAN))
	ok("stale pick rejected", GameManager.designated_mission == null)
	_unmount(v)


func _test_loadout_set_wing() -> void:
	var v := _mount()
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	ok("ally has a deployed wing", not ally.deployed_wing_indices.is_empty())
	var widx: int = int(ally.deployed_wing_indices[0])
	var human_deploy: Array = GameManager.deployed_wing_indices.duplicate()

	v._apply_command(_as(CommandDataScript.loadout_set_wing(widx,
		CampaignCmds.SLOT_STANDBY), BOT_ALLY))
	ok("ally wing moved to standby", not ally.deployed_wing_indices.has(widx)
		and not ally.reserve_wing_indices.has(widx))
	eq("human deploy untouched", GameManager.deployed_wing_indices, human_deploy)

	v._apply_command(_as(CommandDataScript.loadout_set_wing(widx,
		CampaignCmds.SLOT_RESERVE), BOT_ALLY))
	ok("ally wing moved to reserve", ally.reserve_wing_indices.has(widx))

	var hidx: int = int(GameManager.deployed_wing_indices[0])
	v._apply_command(_as(CommandDataScript.loadout_set_wing(hidx,
		CampaignCmds.SLOT_STANDBY), HUMAN))
	ok("human wing moved to standby", not GameManager.deployed_wing_indices.has(hidx))
	ok("human registry mirrored",
		not GameManager.player(HUMAN).deployed_wing_indices.has(hidx))
	_unmount(v)


func _test_loadout_commit_reconciles_issuer_only() -> void:
	var v := _mount()
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	var widx: int = int(ally.deployed_wing_indices[0])
	var ally_off: int = v._peer_wing_offset(BOT_ALLY)
	var ally_team: int = int(v._units[v._carrier_ids[BOT_ALLY]].team)
	var human_airborne_before: int = _airborne_count(v, HUMAN)

	v._apply_command(_as(CommandDataScript.loadout_set_wing(widx,
		CampaignCmds.SLOT_STANDBY), BOT_ALLY))
	v._apply_command(_as(CommandDataScript.loadout_commit(), BOT_ALLY))

	var live: Array = v._wing_craft(widx + ally_off, ally_team)
	ok("ally wing has live craft", not live.is_empty())
	var all_docked := true
	for c in live:
		if not c.docked:
			all_docked = false
	ok("ally standby wing docked by its commit", all_docked)
	eq("human airborne craft untouched", _airborne_count(v, HUMAN), human_airborne_before)
	_unmount(v)


func _airborne_count(v: Node, owner: int) -> int:
	var n := 0
	for u in v._units.values():
		if u.is_wing and u.owner_peer_id == owner and u.hull > 0.0 and not u.docked:
			n += 1
	return n


func _test_shop_buy_wing() -> void:
	var v := _mount()
	_fund(5000)
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	# Starting rosters fill the Escort carrier's bays; a Super carrier has room.
	ally.carrier_class = GameManager.CarrierClass.SUPER
	GameManager.carrier_class = GameManager.CarrierClass.SUPER
	GameManager.push_local_to_state(HUMAN)
	var wtype: int = WingData.WingType.FIGHTER
	var cost: int = int(CampaignCmds.WING_COSTS[wtype])
	var ally_n: int = ally.wings.size()
	var human_n: int = GameManager.wings.size()

	v._apply_command(_as(CommandDataScript.shop_buy_wing(wtype), BOT_ALLY))
	eq("ally roster grew", ally.wings.size(), ally_n + 1)
	eq("ally charged", ally.score, 5000 - cost)
	eq("human roster untouched", GameManager.wings.size(), human_n)
	eq("human score untouched", GameManager.score, 5000)
	var bought: WingData = ally.wings[ally_n]
	ok("bought wing has a pilot", bought.pilot != null)

	v._apply_command(_as(CommandDataScript.shop_buy_wing(wtype), HUMAN))
	eq("human roster grew", GameManager.wings.size(), human_n + 1)
	eq("human charged", GameManager.score, 5000 - cost)
	eq("human registry score mirrored", GameManager.player(HUMAN).score, 5000 - cost)
	_unmount(v)


func _test_shop_buy_mod() -> void:
	var v := _mount()
	_fund(5000)
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	var cost: int = int(Weapons.MOD_DEFS["AVIONICS"]["cost"])

	v._apply_command(_as(CommandDataScript.shop_buy_mod("AVIONICS"), BOT_ALLY))
	ok("ally owns mod", ally.owned_mods.has("AVIONICS"))
	eq("ally charged", ally.score, 5000 - cost)
	ok("human does not own mod", not GameManager.owned_mods.has("AVIONICS"))

	v._apply_command(_as(CommandDataScript.shop_buy_mod("AVIONICS"), BOT_ALLY))
	eq("second buy of an owned mod rejected", ally.score, 5000 - cost)
	v._apply_command(_as(CommandDataScript.shop_buy_mod("NOT_A_MOD"), BOT_ALLY))
	eq("unknown mod rejected", ally.score, 5000 - cost)

	v._apply_command(_as(CommandDataScript.shop_buy_mod("AVIONICS"), HUMAN))
	ok("human owns mod", GameManager.owned_mods.has("AVIONICS"))
	ok("human registry mirrored", GameManager.player(HUMAN).owned_mods.has("AVIONICS"))
	_unmount(v)


func _test_shop_refit() -> void:
	var v := _mount()
	_fund(5000)
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	var aw: WingData = ally.wings[0]
	var hw: WingData = GameManager.wings[0]
	aw.craft_count = aw.max_craft - 1
	hw.craft_count = hw.max_craft - 1
	var cost: int = CampaignCmds.refit_cost(aw, CampaignCmds.REFIT_REFILL)
	ok("refill applies", cost > 0)

	v._apply_command(_as(CommandDataScript.shop_refit(0, CampaignCmds.REFIT_REFILL), BOT_ALLY))
	eq("ally wing refilled", aw.craft_count, aw.max_craft)
	eq("ally charged", ally.score, 5000 - cost)
	eq("human wing still short", hw.craft_count, hw.max_craft - 1)
	eq("human score untouched", GameManager.score, 5000)

	v._apply_command(_as(CommandDataScript.shop_refit(0, CampaignCmds.REFIT_REFILL), BOT_ALLY))
	eq("refill of a full wing rejected", ally.score, 5000 - cost)

	# Pilot replacement mints the same pilot on every client: same key in, same
	# pilot out.
	aw.pilot = null
	v._apply_command(_as(CommandDataScript.shop_refit(0, CampaignCmds.REFIT_PILOT), BOT_ALLY))
	ok("ally wing got a pilot", aw.pilot != null)

	v._apply_command(_as(CommandDataScript.shop_refit(0, CampaignCmds.REFIT_REFILL), HUMAN))
	eq("human wing refilled", hw.craft_count, hw.max_craft)
	eq("human registry score mirrored", GameManager.player(HUMAN).score, 5000 - cost)
	_unmount(v)


# available_refits (RefactorPlan 5.2) is the canonical refit-availability rule:
# the shop used to re-derive it row by row next to refit_cost's own match. The
# statement that matters is that the list and the GATE are one rule — every
# entry it offers is an entry `refit` accepts, and once they are taken there is
# nothing left to offer.
func _test_available_refits() -> void:
	var v := _mount()
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	# A roster in perfect shape: full craft, current model, every seat filled.
	for w_v: Variant in ally.wings:
		var w: WingData = w_v
		w.craft_count = w.max_craft
		w.model_variant = 0
		if w.pilot == null:
			var fresh := PilotData.new()
			fresh.pilot_name = "Test Pilot"
			fresh.callsign = "TEST"
			w.pilot = fresh
	eq("refits: a roster in perfect shape offers nothing",
		CampaignCmds.available_refits(ally).size(), 0)

	# One wing short of craft, one model behind, and with an empty seat.
	var aw: WingData = ally.wings[0]
	aw.craft_count = maxi(0, aw.max_craft - 2)
	aw.model_variant = 1
	aw.pilot = null
	ally.score = 0
	var items: Array = CampaignCmds.available_refits(ally)
	eq("refits: three kinds on offer for the one broken wing", items.size(), 3)
	var kinds: Array = []
	var on_wing_0 := true
	for it_v: Variant in items:
		var it: Dictionary = it_v
		kinds.append(String(it["kind"]))
		if int(it["wing_idx"]) != 0:
			on_wing_0 = false
	eq("refits: listed in REFIT_KINDS order", kinds, CampaignCmds.REFIT_KINDS)
	ok("refits: every entry names the wing it belongs to", on_wing_0)
	eq("refits: the price is refit_cost's, not a second table",
		int((items[0] as Dictionary)["cost"]),
		CampaignCmds.refit_cost(aw, CampaignCmds.REFIT_REFILL))
	ok("refits: availability is not affordability — a broke commander still "
		+ "sees the rows", ally.score == 0 and not items.is_empty())

	# The apply path accepts exactly what was listed.
	ally.score = 50000
	var applied := 0
	for it_v: Variant in items:
		var it: Dictionary = it_v
		if CampaignCmds.refit(ally, int(it["wing_idx"]), String(it["kind"]), 11):
			applied += 1
	eq("refits: every listed refit is accepted by the apply path", applied, 3)
	eq("refits: and the list empties once they are taken",
		CampaignCmds.available_refits(ally).size(), 0)
	_unmount(v)


# A (wing_idx, slot index, non-stock variant id) on `wings`, or {} if none.
func _armory_pick(wings: Array) -> Dictionary:
	for i in wings.size():
		var w: WingData = wings[i]
		var classes: Array = CampaignCmds.slot_classes(w)
		for s in classes.size():
			var variants: Array = Weapons.WEAPON_VARIANTS.get(classes[s], [])
			if variants.size() >= 2:
				return {"wing": i, "slot": s, "class": String(classes[s]),
					"vid": String((variants[1] as Dictionary)["id"])}
	return {}


func _test_armory_apply() -> void:
	var v := _mount()
	_fund(5000)
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	var pick: Dictionary = _armory_pick(ally.wings)
	ok("ally has an armory-capable wing", not pick.is_empty())
	if pick.is_empty():
		_unmount(v)
		return
	var widx: int = int(pick["wing"])
	var w: WingData = ally.wings[widx]
	var classes: Array = CampaignCmds.slot_classes(w)
	var choices: Array = []
	for s in classes.size():
		choices.append(String(pick["vid"]) if s == int(pick["slot"]) else "")
	var cost: int = CampaignCmds.armory_cost(ally, classes, choices)
	var perks: Array = []
	if w.pilot != null:
		perks = w.pilot.perks.duplicate()
		perks.append("ACE_PILOT")
		w.pilot.perk_picks_available = 1
	var human_score: int = GameManager.score

	v._apply_command(_as(CommandDataScript.armory_apply(widx, choices,
		["AVIONICS"], perks), BOT_ALLY))
	eq("ally weapon choices set", w.weapon_choices, choices)
	eq("ally mods set", w.mods, ["AVIONICS"])
	eq("ally charged", ally.score, 5000 - cost)
	ok("ally variant unlocked", CampaignCmds.is_variant_owned(ally,
		String(pick["class"]), String(pick["vid"])))
	ok("human variant not unlocked", not CampaignCmds.is_variant_owned(GameManager,
		String(pick["class"]), String(pick["vid"])))
	eq("human score untouched", GameManager.score, human_score)
	if w.pilot != null:
		ok("ally perk added", w.pilot.perks.has("ACE_PILOT"))
		eq("ally pick spent", w.pilot.perk_picks_available, 0)

	v._apply_command(_as(CommandDataScript.armory_apply(widx, choices,
		["AVIONICS", "THRUSTERS", "ECM_SUITE"], []), BOT_ALLY))
	eq("over-slotted mods rejected", w.mods, ["AVIONICS"])
	_unmount(v)


# ARMORY_APPLY carries a payload straight from a client's overlay, so the
# COMMAND owns every gate the armory screen draws — a payload that never went
# through LoadoutScreen (a bot, a remote peer, a stale overlay) is rejected on
# every client alike. And rejected means nothing moved: no points, no ownership
# row, no spent pick, no half-applied wing.
func _test_armory_apply_validates_the_payload() -> void:
	var v := _mount()
	_fund(5000)
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	var pick: Dictionary = _armory_pick(ally.wings)
	ok("armory gate: the ally has an armory-capable wing", not pick.is_empty())
	if pick.is_empty():
		_unmount(v)
		return
	var widx: int = int(pick["wing"])
	var w: WingData = ally.wings[widx]
	var slot: int = int(pick["slot"])
	var slot_class: String = String(pick["class"])
	var classes: Array = CampaignCmds.slot_classes(w)
	var choices_before: Array = w.weapon_choices.duplicate()
	var mods_before: Array = w.mods.duplicate()

	# A real variant id of the WRONG class on that hardpoint. It prices at 0
	# (the lookup misses), so only the slot-class check can stop it.
	var foreign: String = _foreign_variant_id(slot_class)
	ok("armory gate: a variant id from another class exists", foreign != "")
	var bad_choices: Array = []
	for s in classes.size():
		bad_choices.append(foreign if s == slot else "")
	v._apply_command(_as(CommandDataScript.armory_apply(widx, bad_choices, [],
		w.pilot.perks.duplicate() if w.pilot != null else []), BOT_ALLY))
	eq("armory gate: a foreign variant id does not equip",
		w.weapon_choices, choices_before)
	ok("armory gate: and leaves no ownership row",
		not CampaignCmds.is_variant_owned(ally, slot_class, foreign))
	eq("armory gate: ally score untouched", ally.score, 5000)

	# An over-rank perk on the same wing: the pilot's rank gate is the
	# command's job too, not the screen's.
	if w.pilot != null:
		var catalog: Dictionary = CampaignCmds.perk_catalog(w)
		var over := ""
		for k in catalog:
			if int((catalog[k] as Dictionary).get("rank_req", 1)) \
					> w.pilot.skill_level:
				over = String(k)
				break
		ok("armory gate: the catalog has a perk above the pilot's rank", over != "")
		w.pilot.perks = []
		w.pilot.perk_picks_available = 1
		v._apply_command(_as(CommandDataScript.armory_apply(widx,
			choices_before, [], [over]), BOT_ALLY))
		eq("armory gate: an over-rank perk does not equip", w.pilot.perks, [])
		eq("armory gate: and the pick is not spent",
			w.pilot.perk_picks_available, 1)
	eq("armory gate: mods untouched throughout", w.mods, mods_before)
	eq("armory gate: ally still unbilled", ally.score, 5000)

	# The same edit with a variant that belongs to the slot still goes through.
	var good_choices: Array = []
	for s in classes.size():
		good_choices.append(String(pick["vid"]) if s == slot else "")
	var cost: int = CampaignCmds.armory_cost(ally, classes, good_choices)
	v._apply_command(_as(CommandDataScript.armory_apply(widx, good_choices,
		[], []), BOT_ALLY))
	eq("armory gate: a legitimate edit still applies",
		w.weapon_choices, good_choices)
	eq("armory gate: and is billed exactly once", ally.score, 5000 - cost)
	_unmount(v)


# A non-stock variant id from some class OTHER than `slot_class` — a real id
# that is nonetheless illegal on a `slot_class` hardpoint.
func _foreign_variant_id(slot_class: String) -> String:
	for k in Weapons.WEAPON_VARIANTS:
		if String(k) == slot_class:
			continue
		var variants: Array = Weapons.WEAPON_VARIANTS[k]
		if variants.size() >= 2:
			return String((variants[1] as Dictionary)["id"])
	return ""


func _test_carrier_upgrade() -> void:
	var v := _mount()
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	ally.carrier_class = 0
	ally.missions_succeeded = 0
	v._apply_command(_as(CommandDataScript.carrier_upgrade(), BOT_ALLY))
	eq("upgrade gated on missions", ally.carrier_class, 0)

	ally.missions_succeeded = GameManager.CARRIER_UPGRADE_MISSIONS
	var human_class: int = int(GameManager.carrier_class)
	v._apply_command(_as(CommandDataScript.carrier_upgrade(), BOT_ALLY))
	eq("ally carrier upgraded", ally.carrier_class, 1)
	eq("human carrier untouched", int(GameManager.carrier_class), human_class)

	GameManager.missions_succeeded = GameManager.CARRIER_UPGRADE_MISSIONS
	GameManager.push_local_to_state(HUMAN)
	v._apply_command(_as(CommandDataScript.carrier_upgrade(), HUMAN))
	eq("human carrier upgraded", int(GameManager.carrier_class), human_class + 1)
	eq("human registry mirrored", GameManager.player(HUMAN).carrier_class, human_class + 1)
	_unmount(v)


func _test_drydock_repair() -> void:
	var v := _mount()
	var ally: PlayerState = GameManager.player(BOT_ALLY)
	var ally_carrier = v._units[v._carrier_ids[BOT_ALLY]]
	ally.carrier_hull_pct = 0.5
	ally_carrier.hull = 0.5
	GameManager.carrier_hull_pct = 0.4
	GameManager.push_local_to_state(HUMAN)
	var ticks_before: int = WarStateManager.war_tick_count

	v._apply_command(_as(CommandDataScript.drydock_repair(0.8), BOT_ALLY))
	approx("ally hull repaired", ally.carrier_hull_pct, 0.8)
	approx("ally carrier unit repaired", ally_carrier.hull, 0.8)
	eq("war advanced by repair ticks", WarStateManager.war_tick_count,
		ticks_before + WarStateManager.ticks_for_repair(0.5, 0.8))
	approx("human hull untouched", GameManager.carrier_hull_pct, 0.4)

	var ticks_mid: int = WarStateManager.war_tick_count
	v._apply_command(_as(CommandDataScript.drydock_repair(0.6), BOT_ALLY))
	approx("downgrade is a no-op", ally.carrier_hull_pct, 0.8)
	eq("no-op costs no ticks", WarStateManager.war_tick_count, ticks_mid)

	v._apply_command(_as(CommandDataScript.drydock_repair(1.5), HUMAN))
	approx("human hull clamped to full", GameManager.carrier_hull_pct, 1.0)
	approx("human registry mirrored", GameManager.player(HUMAN).carrier_hull_pct, 1.0)
	approx("human carrier unit repaired", v._units[v._carrier_id].hull, 1.0)
	_unmount(v)


func _test_unknown_peer_is_dropped() -> void:
	var v := _mount()
	_fund(5000)
	GameManager.carrier_class = GameManager.CarrierClass.SUPER   # room to buy
	GameManager.carrier_hull_pct = 0.5
	GameManager.push_local_to_state(HUMAN)
	var human_n: int = GameManager.wings.size()
	v._apply_command(_as(CommandDataScript.shop_buy_wing(WingData.WingType.FIGHTER),
		UNKNOWN_PEER))
	v._apply_command(_as(CommandDataScript.shop_buy_mod("AVIONICS"), UNKNOWN_PEER))
	v._apply_command(_as(CommandDataScript.drydock_repair(1.0), UNKNOWN_PEER))
	eq("no wing credited to local player", GameManager.wings.size(), human_n)
	eq("no score charged to local player", GameManager.score, 5000)
	ok("no mod credited to local player", not GameManager.owned_mods.has("AVIONICS"))
	approx("no repair credited to local player", GameManager.carrier_hull_pct, 0.5)
	ok("no registry entry minted", not GameManager.players.has(UNKNOWN_PEER))
	_unmount(v)


func _test_submit_applies_immediately_outside_match() -> void:
	var v := _mount()
	_fund(5000)
	ok("not a networked match", not v._mp_active())
	v.submit_command(CommandDataScript.shop_buy_mod("AUTOLOADER"))
	ok("submit applied without a lockstep barrier",
		GameManager.owned_mods.has("AUTOLOADER"))
	_unmount(v)


# ---------------------------------------------------------------------------
# Serialization
# ---------------------------------------------------------------------------

func _round_trip(label: String, cmd) -> Object:
	cmd.peer_id = BOT_ALLY
	cmd.exec_tick = 77
	var back = CommandDataScript.from_dict(cmd.to_dict())
	eq(label + " kind", back.kind, cmd.kind)
	eq(label + " peer", back.peer_id, BOT_ALLY)
	eq(label + " tick", back.exec_tick, 77)
	eq(label + " unit", back.unit_id, cmd.unit_id)
	eq(label + " i0", back.i0, cmd.i0)
	eq(label + " i1", back.i1, cmd.i1)
	eq(label + " s0", back.s0, cmd.s0)
	eq(label + " f0", back.f0, cmd.f0)
	eq(label + " d0", back.d0, cmd.d0)
	return back


func _test_round_trip_every_kind() -> void:
	var K := CommandDataScript.Kind
	var c = _round_trip("designate", CommandDataScript.designate_mission(7, 3))
	eq("designate kind", c.kind, K.DESIGNATE_MISSION)
	eq("designate sector", c.i0, 7)
	eq("designate type", c.i1, 3)

	c = _round_trip("set_wing", CommandDataScript.loadout_set_wing(4,
		CampaignCmds.SLOT_RESERVE))
	eq("set_wing kind", c.kind, K.LOADOUT_SET_WING)
	eq("set_wing slot", c.i1, CampaignCmds.SLOT_RESERVE)

	c = _round_trip("commit", CommandDataScript.loadout_commit())
	eq("commit kind", c.kind, K.LOADOUT_COMMIT)

	c = _round_trip("buy_wing", CommandDataScript.shop_buy_wing(WingData.WingType.BOMBER))
	eq("buy_wing kind", c.kind, K.SHOP_BUY_WING)
	eq("buy_wing type", c.i0, WingData.WingType.BOMBER)

	c = _round_trip("buy_mod", CommandDataScript.shop_buy_mod("ECM_SUITE"))
	eq("buy_mod kind", c.kind, K.SHOP_BUY_MOD)
	eq("buy_mod id", c.s0, "ECM_SUITE")

	c = _round_trip("refit", CommandDataScript.shop_refit(2, CampaignCmds.REFIT_MODEL))
	eq("refit kind", c.kind, K.SHOP_REFIT)
	eq("refit wing", c.i0, 2)
	eq("refit what", c.s0, CampaignCmds.REFIT_MODEL)

	var choices: Array = ["", "HEAVY"]
	c = _round_trip("armory", CommandDataScript.armory_apply(1, choices,
		["AVIONICS"], ["ACE_PILOT"]))
	eq("armory kind", c.kind, K.ARMORY_APPLY)
	eq("armory choices", c.d0.get("choices"), ["", "HEAVY"])
	eq("armory mods", c.d0.get("mods"), ["AVIONICS"])
	eq("armory perks", c.d0.get("perks"), ["ACE_PILOT"])
	choices.append("MUTATED")
	eq("armory payload does not alias the caller", (c.d0["choices"] as Array).size(), 2)

	c = _round_trip("upgrade", CommandDataScript.carrier_upgrade())
	eq("upgrade kind", c.kind, K.CARRIER_UPGRADE)

	c = _round_trip("drydock", CommandDataScript.drydock_repair(0.73))
	eq("drydock kind", c.kind, K.DRYDOCK_REPAIR)
	eq("drydock hull exact", c.f0, 0.73)

	var lenient = CommandDataScript.from_dict({"k": K.ARMORY_APPLY, "d": "garbage"})
	eq("non-dict payload decodes to empty", lenient.d0, {})


# ---------------------------------------------------------------------------
# Side-relative base (§11.9 hazard 7 — the last open sub-item)
# ---------------------------------------------------------------------------

# A sector holds the base of WHICHEVER SIDE CONTROLS IT, and a commander docks
# only at its own side's. Before this, _spawn_sector_base placed a base only on
# FRIENDLY sectors and _commander_at_friendly_base hard-returned false for any
# pid with side != 0, so an enemy-side human could fly, fight, travel and
# designate but never dock: _base_service_allowed silently dropped all eight of
# its base-service commands and its roster could only degrade.
#
# Sector control is mutated directly here (and restored) because it is exactly
# the one input the rule reads — the point is that the base follows it both ways.
func _test_base_is_side_relative() -> void:
	var v := _mount()
	var sectors: Array = WarStateManager.sectors
	var idx: int = int(v._current_sector_idx)
	ok("mounted on a real sector", idx >= 0 and idx < sectors.size())
	if idx < 0 or idx >= sectors.size():
		_unmount(v)
		return
	var sec: SectorData = sectors[idx]
	var saved_control = sec.control   # untyped: assigning back avoids an int-as-enum cast
	var host_c = v._carrier_of(HUMAN)
	var foe_c = v._carrier_of(BOT_FOE)
	ok("both commanders have a carrier here", host_c != null and foe_c != null)
	if host_c == null or foe_c == null:
		sec.control = saved_control
		_unmount(v)
		return

	# FRIENDLY -> side 0's base, on side 0's half of the map.
	sec.control = SectorData.SectorControl.FRIENDLY
	v._spawn_sector_base()
	eq("a friendly sector holds side 0's base", v._base_side, 0)
	ok("…on side 0's half of the map", v._base_pos.x < v.WORLD_W * 0.5)
	var side0_pos: Vector2 = v._base_pos
	host_c.position = side0_pos
	foe_c.position = side0_pos
	ok("side 0 docks at side 0's base", v._commander_at_friendly_base(HUMAN))
	ok("side 1 never docks at side 0's base, even parked on it",
		not v._commander_at_friendly_base(BOT_FOE))

	# ENEMY -> side 1's base, mirrored across the map.
	sec.control = SectorData.SectorControl.ENEMY
	v._spawn_sector_base()
	eq("an enemy sector holds side 1's base", v._base_side, 1)
	ok("…on side 1's half of the map", v._base_pos.x > v.WORLD_W * 0.5)
	ok("the two bases are exact mirrors",
		is_equal_approx(v.WORLD_W - v._base_pos.x, side0_pos.x)
			and is_equal_approx(v._base_pos.y, side0_pos.y))
	host_c.position = v._base_pos
	foe_c.position = v._base_pos
	ok("side 1 docks at its own base", v._commander_at_friendly_base(BOT_FOE))
	ok("side 0 never docks at side 1's base", not v._commander_at_friendly_base(HUMAN))

	# CONTESTED -> neither side has a base (the enum values are exclusive, so
	# this is the only state in which the sector holds none).
	sec.control = SectorData.SectorControl.CONTESTED
	v._spawn_sector_base()
	eq("a contested sector holds no base", v._base_side, -1)
	eq("…and no base position", v._base_pos, Vector2.ZERO)
	ok("so nobody docks there",
		not v._commander_at_friendly_base(HUMAN)
			and not v._commander_at_friendly_base(BOT_FOE))

	sec.control = saved_control
	_unmount(v)


# The sim-side gate the eight base-service commands run through. It only bites
# in a match (single-player trusts the UI gate), so NetManager is flipped active
# for the duration — no socket, no lockstep, _apply_command is driven directly.
func _test_base_services_reach_an_enemy_side_commander() -> void:
	var v := _mount()
	_fund(5000)
	var foe: PlayerState = GameManager.player(BOT_FOE)
	foe.score = 5000
	var idx: int = int(v._current_sector_idx)
	var sectors: Array = WarStateManager.sectors
	if idx < 0 or idx >= sectors.size():
		ok("mounted on a real sector", false)
		_unmount(v)
		return
	var sec: SectorData = sectors[idx]
	var saved_control = sec.control   # untyped: assigning back avoids an int-as-enum cast
	var was_active: bool = NetManager._active
	NetManager._active = true

	# The sector is side 1's, and both carriers are parked on its base.
	sec.control = SectorData.SectorControl.ENEMY
	v._spawn_sector_base()
	var host_c = v._carrier_of(HUMAN)
	var foe_c = v._carrier_of(BOT_FOE)
	if host_c != null:
		host_c.position = v._base_pos
	if foe_c != null:
		foe_c.position = v._base_pos

	ok("the gate opens for the side that holds the sector",
		v._base_service_allowed(BOT_FOE))
	ok("…and stays shut for the other side on the same spot",
		not v._base_service_allowed(HUMAN))

	var cost: int = CampaignCmds.armory_price(foe,
		int(Weapons.MOD_DEFS["AVIONICS"]["cost"]))
	v._apply_command(_as(CommandDataScript.shop_buy_mod("AVIONICS"), BOT_FOE))
	ok("an enemy-side commander can buy at its own base",
		foe.owned_mods.has("AVIONICS"))
	eq("…and is charged for it", foe.score, 5000 - cost)
	v._apply_command(_as(CommandDataScript.shop_buy_mod("AVIONICS"), HUMAN))
	ok("the other side's commander is still refused there",
		not GameManager.owned_mods.has("AVIONICS"))

	# DRYDOCK_REPAIR takes the same gate (it is applied by TacticalView, not
	# CampaignCommands, so it is the second of the two code paths).
	foe.carrier_hull_pct = 0.5
	v._apply_command(_as(CommandDataScript.drydock_repair(1.0), BOT_FOE))
	eq("…and can repair there too", foe.carrier_hull_pct, 1.0)

	NetManager._active = was_active
	sec.control = saved_control
	_unmount(v)
