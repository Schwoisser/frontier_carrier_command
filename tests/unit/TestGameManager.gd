extends "res://tests/TestBase.gd"


func _init() -> void:
	super("GameManager")


func run() -> void:
	_test_carrier_bay_count()
	_test_can_upgrade_carrier()
	_test_upgrade_carrier()
	_test_consume_resources()
	_test_resupply()
	_test_add_score()
	_test_apply_wing_result()
	_test_commander_views()
	_test_roster_builders_agree()
	_test_default_deploy_rule()


func _make_gm() -> Node:
	# Instantiate GameManager standalone — no autoload dependencies called
	return load("res://scripts/autoloads/GameManager.gd").new()


func _test_carrier_bay_count() -> void:
	var gm: Node = _make_gm()
	gm.carrier_class = 0  # ESCORT
	eq("Escort = 6 bays", gm.carrier_bay_count(), 6)
	gm.carrier_class = 1  # FLEET
	eq("Fleet = 8 bays", gm.carrier_bay_count(), 8)
	gm.carrier_class = 2  # SUPER
	eq("Super = 12 bays", gm.carrier_bay_count(), 12)
	gm.free()


func _test_can_upgrade_carrier() -> void:
	var gm: Node = _make_gm()
	gm.carrier_class = 0          # ESCORT
	gm.missions_succeeded = 0
	ok("cannot upgrade at 0 missions", not gm.can_upgrade_carrier())

	gm.missions_succeeded = 9
	ok("cannot upgrade at 9 missions", not gm.can_upgrade_carrier())

	gm.missions_succeeded = 10
	ok("can upgrade at 10 missions", gm.can_upgrade_carrier())

	gm.carrier_class = 1          # FLEET — threshold is 20
	gm.missions_succeeded = 19
	ok("cannot upgrade Fleet at 19 missions", not gm.can_upgrade_carrier())
	gm.missions_succeeded = 20
	ok("can upgrade Fleet at 20 missions", gm.can_upgrade_carrier())

	gm.carrier_class = 2          # SUPER — never upgrades
	gm.missions_succeeded = 999
	ok("Supercarrier cannot upgrade", not gm.can_upgrade_carrier())
	gm.free()


func _test_upgrade_carrier() -> void:
	var gm: Node = _make_gm()
	gm.carrier_class = 0
	gm.missions_succeeded = 10
	gm.upgrade_carrier()
	eq("ESCORT upgrades to FLEET", gm.carrier_class, 1)

	gm.missions_succeeded = 20
	gm.upgrade_carrier()
	eq("FLEET upgrades to SUPER", gm.carrier_class, 2)

	# Upgrade from SUPER should do nothing
	gm.missions_succeeded = 999
	gm.upgrade_carrier()
	eq("SUPER stays SUPER", gm.carrier_class, 2)
	gm.free()


func _test_consume_resources() -> void:
	var gm: Node = _make_gm()
	gm.fuel      = 1.0
	gm.rockets   = 1.0
	gm.torpedoes = 1.0
	gm.munitions = 1.0
	gm.consume_resources(0.3, 0.2, 0.1, 0.5)
	approx("fuel consumed", gm.fuel,      0.7)
	approx("rockets consumed", gm.rockets,   0.8)
	approx("torpedoes consumed", gm.torpedoes, 0.9)
	approx("munitions consumed", gm.munitions, 0.5)
	# Floor at 0
	gm.consume_resources(10.0, 0.0, 0.0, 0.0)
	approx("fuel floors at 0", gm.fuel, 0.0)
	gm.free()


func _test_resupply() -> void:
	var gm: Node = _make_gm()
	gm.fuel      = 0.5
	gm.rockets   = 0.4
	gm.torpedoes = 0.3
	gm.munitions = 0.2
	gm.resupply(0.3, 0.3, 0.3, 0.3)
	approx("fuel resupplied", gm.fuel,      0.8)
	approx("rockets resupplied", gm.rockets,   0.7)
	# Cap at 1.0
	gm.resupply(1.0, 1.0, 1.0, 1.0)
	approx("fuel caps at 1.0", gm.fuel,      1.0)
	approx("rockets caps at 1.0", gm.rockets,   1.0)
	gm.free()


func _test_add_score() -> void:
	var gm: Node = _make_gm()
	gm.score = 0
	gm.add_score(150)
	eq("score += 150", gm.score, 150)
	gm.add_score(50)
	eq("score += 50 more", gm.score, 200)
	gm.free()


func _test_apply_wing_result() -> void:
	var gm: Node = _make_gm()
	var w := WingData.new()
	w.craft_count = 4
	w.max_craft   = 4
	var p := PilotData.new()
	p.pilot_name = "Test"
	p.callsign   = "Alpha"
	p.kills      = 0
	p.xp         = 0
	w.pilot = p
	gm.wings = [w]

	# Normal result — 1 craft lost, 2 kills, 50 XP
	gm.apply_wing_result(0, 1, false, false, 2, 50)
	eq("craft lost", (gm.wings[0] as WingData).craft_count, 3)
	eq("pilot kills", (gm.wings[0] as WingData).pilot.kills, 2)
	eq("pilot xp", (gm.wings[0] as WingData).pilot.xp, 50)

	# Pilot wounded
	gm.apply_wing_result(0, 0, false, true, 0, 0)
	eq("pilot wounded", (gm.wings[0] as WingData).pilot.status, PilotData.Status.WOUNDED)

	# Pilot KIA — pilot reference cleared
	gm.apply_wing_result(0, 0, true, false, 0, 0)
	ok("pilot KIA clears pilot reference", (gm.wings[0] as WingData).pilot == null)
	gm.free()


# commander_views() is the canonical display reader for the commander registry
# (it replaces the copy-pasted _read_commanders in StrategicOverlay and
# WarMapDisplay). Two properties matter and neither is obvious from the code:
# it must NOT mint registry entries (insertion order is a sim input), and its
# order must be stable across clients rather than Dictionary insertion order.
func _test_commander_views() -> void:
	var gm: Node = _make_gm()
	gm.local_peer_id = 7

	# Insert out of commander_id order so insertion order != sorted order.
	for spec in [[9, 2, 1, true, "BRAVO"], [7, 0, 0, false, "ALPHA"]]:
		var ps := PlayerState.new()
		ps.peer_id = int(spec[0])
		ps.commander_id = int(spec[1])
		ps.side = int(spec[2])
		ps.is_bot = bool(spec[3])
		ps.display_name = String(spec[4])
		ps.current_sector_idx = ps.commander_id + 3
		ps.faction = 1
		ps.designated_mission_type = 4
		gm.players[ps.peer_id] = ps

	var before: int = gm.players.size()
	var views: Array = gm.commander_views()
	eq("one view per registered commander", views.size(), 2)
	eq("read is non-minting", gm.players.size(), before)

	# Sorted by commander_id, NOT by Dictionary insertion order.
	eq("sorted by commander_id", String((views[0] as Dictionary)["name"]), "ALPHA")
	var v: Dictionary = views[0]
	eq("sector projected", int(v["sector"]), 3)
	eq("side projected", int(v["side"]), 0)
	ok("is_bot projected", not bool(v["is_bot"]))
	ok("local commander flagged", bool(v["is_local"]))
	eq("faction projected", int(v["faction"]), 1)
	eq("designation projected", int(v["designation"]), 4)
	ok("remote commander not flagged local", not bool((views[1] as Dictionary)["is_local"]))

	# An unknown peer must not appear just because something asked about it.
	ok("player_or_null does not mint", gm.player_or_null(4242) == null)
	eq("registry still untouched", gm.players.size(), before)

	# Empty registry -> empty list (callers draw nothing); still no minting.
	gm.players = {}
	eq("empty registry yields no views", (gm.commander_views() as Array).size(), 0)
	gm.free()


# ── Roster generation (one builder behind both entry points) ────────────────
# _build_starting_wings and generate_skirmish_roster share _build_roster. The
# collapse rests on two properties: slot 0 is a seed no-op (so the campaign
# roster is unchanged — it feeds campaign boot and the lockstep match seed),
# and the only thing skirmish changes is the pinned pilot skill.
func _test_roster_builders_agree() -> void:
	var gm: Node = _make_gm()
	var rseed: int = 12345

	var campaign: Array = gm._build_starting_wings(rseed, 0)
	var skirmish: Array = gm.generate_skirmish_roster(rseed, 0, 0)
	ok("campaign roster is non-empty", campaign.size() > 0)
	eq("same composition at slot 0", skirmish.size(), campaign.size())
	for i in campaign.size():
		var c: WingData = campaign[i]
		var s: WingData = skirmish[i]
		eq("wing %d same airframe" % i, s.wing_type, c.wing_type)
		eq("wing %d same bay index" % i, s.bay_index, c.bay_index)
		eq("wing %d same craft count" % i, s.craft_count, c.craft_count)
		# Slot 0 makes the salt a no-op, so both draw off the identical rng
		# stream — names and callsigns must match draw for draw.
		eq("wing %d same pilot name" % i, s.pilot.pilot_name, c.pilot.pilot_name)
		eq("wing %d same callsign" % i, s.pilot.callsign, c.pilot.callsign)
		# ...and the ONLY divergence is the skill pin.
		eq("wing %d skirmish skill pinned to 3" % i, s.pilot.skill_level, 3)
		ok("wing %d campaign skill still rolled 1-2" % i,
			c.pilot.skill_level >= 1 and c.pilot.skill_level <= 2)

	# Same inputs, same roster — the lockstep guarantee.
	var repeat: Array = gm._build_starting_wings(rseed, 0)
	eq("campaign roster is reproducible",
		(repeat[0] as WingData).pilot.callsign, (campaign[0] as WingData).pilot.callsign)

	# A non-zero slot must actually move the stream, or two players in a match
	# would fly identically-named fleets.
	var slot1: Array = gm.generate_skirmish_roster(rseed, 1, 0)
	var a: WingData = slot1[0]
	var b: WingData = skirmish[0]
	ok("slot salt varies the roster",
		a.pilot.callsign != b.pilot.callsign or a.pilot.pilot_name != b.pilot.pilot_name)
	gm.free()


# ── Default loadout (one deploy rule behind both entry points) ──────────────
func _test_default_deploy_rule() -> void:
	var gm: Node = _make_gm()
	gm.carrier_class = 0   # ESCORT — 6 bays, 2 escorts
	gm.wings = gm._build_starting_wings(999, 0)
	gm.set_default_loadout()
	eq("escort carrier deploys the whole starting roster",
		gm.deployed_wing_indices.size(), gm.wings.size())
	eq("nothing starts in reserve", gm.reserve_wing_indices.size(), 0)

	# The PlayerState mirror used at campaign boot must pick the same set.
	var ps := PlayerState.new()
	ps.reset_defaults()
	ps.wings = gm.wings
	gm._assign_default_loadout(ps)
	eq("PlayerState mirror agrees with the flat default",
		ps.deployed_wing_indices, gm.deployed_wing_indices)
	eq("PlayerState mirror leaves reserve empty", ps.reserve_wing_indices.size(), 0)

	# set_default_loadout must mutate the index arrays IN PLACE:
	# push_local_to_state shares them by reference with the registry, so a
	# reassign would silently unlink the local commander's mirror.
	gm.local_peer_id = 0
	gm.push_local_to_state(0)
	var mirrored: PlayerState = gm.player(0)
	gm.set_default_loadout()
	ok("deploy array identity survives a re-default",
		is_same(mirrored.deployed_wing_indices, gm.deployed_wing_indices))
	ok("reserve array identity survives a re-default",
		is_same(mirrored.reserve_wing_indices, gm.reserve_wing_indices))

	# Bay budget: only the two 1-slot fighters fit in 2 bays; the 2-slot heavy
	# fighter and bomber are skipped (the walk never resumes past them here).
	eq("tight bay budget takes only what fits",
		gm._default_deploy_indices(gm.wings, 2, 0), [0, 1])

	# Capitals draw on the ESCORT budget, never on bays.
	var cap := WingData.new()
	cap.wing_type = WingData.WingType.DESTROYER   # 0 bay slots, 2 escort slots
	cap.craft_count = 1
	cap.max_craft = 1
	cap.pilot = PilotData.new()
	var mixed: Array = [cap, gm.wings[0]]
	eq("capital fits on escort slots with a 1-bay budget",
		gm._default_deploy_indices(mixed, 1, 2), [0, 1])
	eq("capital rejected when the escort budget is short",
		gm._default_deploy_indices(mixed, 1, 1), [1])

	# Non-operational wings never deploy.
	var dead: WingData = gm.wings[0]
	dead.craft_count = 0
	ok("wiped wing is not deployed",
		not (gm._default_deploy_indices(gm.wings, 6, 2) as Array).has(0))
	gm.free()
