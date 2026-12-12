extends "res://tests/TestBase.gd"

# Networked CAMPAIGN match boot (specs/multiplayer-plan.md §11.7 WP4a), driven
# without a socket by faking NetManager's match state:
#
#   1. Seat building: humans first in roster order, bot fill per side, capped
#      by the mode (coop keeps side 0 human-only).
#   2. Two simulated clients boot the campaign from the SAME lobby inputs with a
#      different local peer. Each mounts its own root (its local commander's
#      sector) plus hidden instances for every other human sector, so the
#      sector one client looks at is a hidden instance on the other. The
#      commander registry, strategic hash and combined driver hash must match
#      at boot, after a strategic round, after a scripted TRAVEL_JUMP and after
#      a base-dock replenish that mints a replacement pilot.
#   3. Campaign gates are ON in a campaign match and OFF in a skirmish: travel
#      jump points, navigation, friendly base, strategic clock, co-location.
#   4. No overlay pauses the sim in a match.
#   5. Base-service commands re-check the issuer's dock on the sim side.
#   6. No campaign save is written in a match; the war-tick exemption ignores
#      the client-local current sector.
#   7. MatchBoot is the ONE implementation of the match shape (RefactorPlan 5.4):
#      NetManager's constants and statics delegate to it, team assignment and
#      seats are deterministic, boot() depends on its local-peer argument only
#      through the flat mirror, and the transport no longer navigates.

const TacticalScene = preload("res://scenes/TacticalView.tscn")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const MatchBoot = preload("res://scripts/net/MatchBoot.gd")
const Factions = preload("res://scripts/data/Factions.gd")

const SEED: int = 777123
const HOST_PID := 1
const CLIENT_PID := 2

var _seen_views: Array = []


func _init() -> void:
	super("CampaignMatch")


func run() -> void:
	_test_build_seats()
	_test_matchboot_is_the_one_implementation()
	_test_assign_teams_per_mode()
	_test_boot_is_deterministic()
	_test_two_clients_boot_identically()
	_test_campaign_gates_on()
	_test_skirmish_gates_off()
	_test_overlays_never_pause_a_match()
	_test_base_services_check_dock_sim_side()
	_test_no_save_and_sync_exemption_in_match()
	_cleanup_net()


# ── Harness ─────────────────────────────────────────────────────────────────

# Lobby roster as the host finalizes it: host on side 0, the joiner on side 1.
func _roster() -> Array:
	return [
		{"peer_id": HOST_PID,   "team": 0, "name": "HOST"},
		{"peer_id": CLIENT_PID, "team": 1, "name": "JOINER"},
	]


# Put NetManager into a live match as `local_pid` would see it after the start
# handshake, without a socket, and build the match's starting state exactly as
# NetManager._begin_local does (minus match_started, which arms the engine).
func _fake_client(kind: String, local_pid: int, mode: String = "2v2",
		bots: int = 1) -> void:
	NetManager._active = true
	NetManager._is_host = local_pid == HOST_PID
	NetManager.match_kind = kind
	NetManager.match_mode = mode
	NetManager.match_seed = SEED
	NetManager.bots_per_team = bots
	NetManager.players = _roster()
	NetManager.local_peer_id = local_pid
	NetManager.seats = NetManager.build_seats(_roster(), mode, bots) \
		if kind == NetManager.KIND_CAMPAIGN else []
	NetManager.boot_match_state(SEED, _roster())


func _cleanup_net() -> void:
	NetManager._active = false
	NetManager._is_host = false
	NetManager.players = []
	NetManager.match_mode = ""
	NetManager.match_kind = ""
	NetManager.match_seed = 0
	NetManager.seats = []
	NetManager.bots_per_team = 0
	NetManager.local_peer_id = 0
	GameManager.local_peer_id = 0
	GameManager.players.clear()


func _mount() -> Node:
	_seen_views.clear()
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


# Free the mounted root and every instance the driver spawned, immediately.
func _unmount(root: Node) -> void:
	var d = root._driver
	if d != null:
		for view: Node in d._instances:
			if not _seen_views.has(view):
				_seen_views.append(view)
	for view in _seen_views:
		if view == root or not is_instance_valid(view):
			continue
		if d != null:
			d._instances.erase(view)
		(view as Node)._driver = null
		if (view as Node).get_parent() != null:
			(view as Node).get_parent().remove_child(view)
		(view as Node).free()
	_seen_views.clear()
	(Engine.get_main_loop() as SceneTree).root.remove_child(root)
	root.free()


# Commander registry, flattened in commander_id order: everything the boot and
# the strategic layer decide per commander, including each wing's pilot.
func _registry_snapshot() -> Array:
	var out: Array = []
	var ids: Array = GameManager.players.keys()
	ids.sort()
	for pid: int in ids:
		var ps: PlayerState = GameManager.player(pid)
		var wings: Array = []
		for w: WingData in ps.wings:
			wings.append([int(w.wing_type), int(w.craft_count), int(w.model_variant),
				"" if w.pilot == null else w.pilot.pilot_name + "/" + w.pilot.callsign])
		out.append([pid, int(ps.side), bool(ps.is_bot), int(ps.current_sector_idx),
			snappedf(float(ps.carrier_hull_pct), 0.0001), snappedf(float(ps.fuel), 0.0001),
			int(ps.designated_target_idx), wings,
			Array(ps.deployed_wing_indices), Array(ps.reserve_wing_indices)])
	return out


func _sector_of(pid: int) -> int:
	return int(GameManager.player(pid).current_sector_idx)


func _view_for(root: Node, sector: int) -> Node:
	return root._get_driver().instance_for_sector(sector)


# One client's whole run. Returns the checkpoints the two clients must agree on.
func _run_client(local_pid: int) -> Dictionary:
	_fake_client(NetManager.KIND_CAMPAIGN, local_pid)
	var out: Dictionary = {}
	out["registry_boot"] = _registry_snapshot()
	out["strategic_boot"] = StrategicConductor.compute_strategic_hash()
	var root := _mount()
	var drv = root._get_driver()
	out["root_sector"] = int(root._current_sector_idx)
	out["k_boot"] = drv.instance_count()
	out["hash_boot"] = drv.compute_state_hash()

	# Base dock with a pilot to replace: the host's carrier sits in the HQ
	# sector, which always has the friendly base. Same mutation on both clients.
	var hq_view: Node = _view_for(root, _sector_of(HOST_PID))
	out["hq_has_base"] = hq_view != null and hq_view._base_pos != Vector2.ZERO
	var host_ps: PlayerState = GameManager.player(HOST_PID)
	var host_target: Object = CampaignCmds.commander(HOST_PID)
	(host_target.wings[0] as WingData).pilot = null
	CampaignCmds.sync_local(host_target)
	if hq_view != null:
		var hc = hq_view._carrier_of(HOST_PID)
		if hc != null:
			hc.position = hq_view._base_pos
			hc.velocity = Vector2.ZERO
	for _i in 5:
		drv.sim_step_once()
	out["replacement_pilot"] = "" if host_ps.wings[0].pilot == null \
		else (host_ps.wings[0] as WingData).pilot.pilot_name

	# Cross one strategic round.
	for _i in StrategicConductor.STRATEGIC_TICK_INTERVAL:
		drv.sim_step_once()
	out["registry_round"] = _registry_snapshot()
	out["strategic_round"] = StrategicConductor.compute_strategic_hash()
	out["hash_round"] = drv.compute_state_hash()

	# Scripted TRAVEL_JUMP: the joiner's carrier leaves for its first neighbour.
	var src: Node = _view_for(root, _sector_of(CLIENT_PID))
	var dest: int = -1
	if src != null:
		var adj: Array = WarStateManager.sectors[int(src._current_sector_idx)].adjacent_indices
		dest = int(adj[0])
		var cmd = CommandDataScript.travel_jump(int(src._carrier_ids[CLIENT_PID]), dest)
		cmd.peer_id = CLIENT_PID
		drv.apply_command_external(cmd)
		drv.process_transitions()
	out["travel_dest"] = dest
	out["client_sector_after_jump"] = _sector_of(CLIENT_PID)
	for _i in 60:
		drv.sim_step_once()
	out["registry_jump"] = _registry_snapshot()
	out["hash_jump"] = drv.compute_state_hash()
	_unmount(root)
	_cleanup_net()
	return out


# ── Tests ───────────────────────────────────────────────────────────────────

func _test_build_seats() -> void:
	var s2: Array = NetManager.build_seats(_roster(), "2v2", 1)
	eq("2v2: 2 humans + 1 bot per side", s2.size(), 4)
	eq("humans first, roster order", int(s2[0]["peer_id"]), HOST_PID)
	eq("joiner second", int(s2[1]["peer_id"]), CLIENT_PID)
	eq("joiner on side 1", int(s2[1]["side"]), 1)
	eq("first bot id", int(s2[2]["peer_id"]), NetManager.BOT_PEER_BASE)
	eq("first bot side 0", int(s2[2]["side"]), 0)
	eq("second bot side 1", int(s2[3]["side"]), 1)
	ok("bots flagged", bool(s2[2]["is_bot"]) and bool(s2[3]["is_bot"]))

	var s1: Array = NetManager.build_seats(_roster(), "1v1", 3)
	eq("1v1: no room for bots", s1.size(), 2)

	var coop_roster: Array = [
		{"peer_id": 1, "team": 0, "name": "A"}, {"peer_id": 5, "team": 0, "name": "B"}]
	var sc: Array = NetManager.build_seats(coop_roster, "coop", 2)
	eq("coop: 2 humans + 2 enemy bots", sc.size(), 4)
	ok("coop bots are all side 1",
		int(sc[2]["side"]) == 1 and int(sc[3]["side"]) == 1)


# ── MatchBoot seam (RefactorPlan 5.4) ───────────────────────────────────────

# Both humans on side 0: the side with no human is the one whose faction the
# host's ai_side_faction decides, so this roster is what exercises `ai_choice`.
func _coop_roster() -> Array:
	return [
		{"peer_id": HOST_PID,   "team": 0, "name": "HOST"},
		{"peer_id": CLIENT_PID, "team": 0, "name": "WINGMAN"},
	]


# NetManager's match-shape surface must be a re-export of MatchBoot, not a
# second copy that can drift: a drifting seat rule is a desync, and the
# multi-process harness is the only other thing that would catch it.
func _test_matchboot_is_the_one_implementation() -> void:
	eq("MODE_TEAMS re-export", NetManager.MODE_TEAMS, MatchBoot.MODE_TEAMS)
	eq("MAX_CLIENTS re-export", NetManager.MAX_CLIENTS, MatchBoot.MAX_CLIENTS)
	eq("TEAM_AI re-export", NetManager.TEAM_AI, MatchBoot.TEAM_AI)
	eq("MATCH_MAP_SIZE re-export", NetManager.MATCH_MAP_SIZE, MatchBoot.MATCH_MAP_SIZE)
	eq("BOT_PEER_BASE re-export", NetManager.BOT_PEER_BASE, MatchBoot.BOT_PEER_BASE)
	eq("match kinds re-export",
		[NetManager.KIND_CAMPAIGN, NetManager.KIND_SKIRMISH, NetManager.MATCH_KINDS],
		[MatchBoot.KIND_CAMPAIGN, MatchBoot.KIND_SKIRMISH, MatchBoot.MATCH_KINDS])

	# Seats: same answer through the autoload and direct, and the same answer
	# twice — the property the whole lockstep boot rests on.
	for mode: String in ["1v1", "2v2", "4v4", "coop"]:
		for bots: int in [0, 1, 3]:
			for ai: int in [Factions.RANDOM, Factions.Id.LITANY]:
				# ri 0: one human a side. ri 1: both humans on side 0, so side 1
				# has none and `ai` decides its faction.
				for ri: int in 2:
					var roster: Array = _roster() if ri == 0 else _coop_roster()
					var label := "%s/%d bots/ai %d/roster %d" % [mode, bots, ai, ri]
					var direct: Array = MatchBoot.build_seats(roster, mode, bots, SEED, ai)
					eq("%s: NetManager delegates" % label,
						NetManager.build_seats(roster, mode, bots, SEED, ai), direct)
					eq("%s: same inputs, same seats" % label,
						MatchBoot.build_seats(roster, mode, bots, SEED, ai), direct)
					# ...and build_seats is not an implementation at all: it is
					# the shared seat builder composed with the mode's fill rule
					# (RefactorPlan 5.5). The single-player setup screen calls
					# the same seats_for with a literal fill.
					eq("%s: seats_for + bot_fill_for_mode" % label,
						MatchBoot.seats_for(roster,
							MatchBoot.bot_fill_for_mode(roster, mode, bots),
							SEED, ai), direct)
					eq("%s: side factions delegate" % label,
						NetManager.side_factions_of(roster, SEED, ai),
						MatchBoot.side_factions_of(roster, SEED, ai))
	eq("entry_faction delegates",
		NetManager.entry_faction({"peer_id": 1, "team": 0, "name": "X",
			"faction": Factions.Id.LYCEUM}),
		MatchBoot.entry_faction({"peer_id": 1, "team": 0, "name": "X",
			"faction": Factions.Id.LYCEUM}))
	eq("entry_faction_tag delegates",
		NetManager.entry_faction_tag({"peer_id": 1, "team": 0, "name": "X"}),
		MatchBoot.entry_faction_tag({"peer_id": 1, "team": 0, "name": "X"}))

	# The transport announces the match; the lobby navigates.
	ok("the transport no longer navigates",
		not NetManager.has_method("_enter_tactical"))
	var lobby_methods: Array = []
	for m: Dictionary in load("res://scripts/ui/LobbyScreen.gd").get_script_method_list():
		lobby_methods.append(String(m["name"]))
	ok("the lobby owns the handoff", lobby_methods.has("_on_match_started"))


# Team assignment is join-order + mode capacity, with a least-full fallback once
# the mode is over capacity. Host-only, but every client's seats are built from
# the result, so it has to be a function of the roster alone.
func _test_assign_teams_per_mode() -> void:
	var want := {
		"1v1":  [0, 1, 0, 1, 0],
		"2v2":  [0, 0, 1, 1, 0],
		"4v4":  [0, 0, 0, 0, 1],
		"coop": [0, 0, 0, 0, 0],
	}
	for mode: String in want.keys():
		var roster: Array = _join_order(5)
		MatchBoot.assign_teams(roster, mode)
		eq("%s: teams by join order" % mode, _teams_of(roster), want[mode])
		# Running it again on the result is a no-op, and a fresh roster gives the
		# same answer: no hidden state between calls.
		MatchBoot.assign_teams(roster, mode)
		eq("%s: assignment is stable" % mode, _teams_of(roster), want[mode])
		var fresh: Array = _join_order(5)
		MatchBoot.assign_teams(fresh, mode)
		eq("%s: assignment is a function of the roster" % mode,
			_teams_of(fresh), want[mode])
	var unknown: Array = _join_order(3)
	MatchBoot.assign_teams(unknown, "7v7")
	eq("an unknown mode falls back to 1v1", _teams_of(unknown), [0, 1, 0])


func _join_order(n: int) -> Array:
	var out: Array = []
	for i in n:
		out.append({"peer_id": i + 1, "team": -1, "name": "P%d" % i})
	return out


func _teams_of(roster: Array) -> Array:
	var out: Array = []
	for p: Dictionary in roster:
		out.append(int(p["team"]))
	return out


# boot() is the world construction itself. Same inputs → same world, and its one
# per-client input (local_peer) may move the FLAT mirror and nothing else.
func _test_boot_is_deterministic() -> void:
	var seats: Array = MatchBoot.build_seats(_roster(), "2v2", 1, SEED)

	MatchBoot.boot(SEED, _roster(), MatchBoot.KIND_CAMPAIGN, seats, HOST_PID,
		Factions.RANDOM)
	var reg_host: Array = _registry_snapshot()
	var sides_host: Array = Array(WarStateManager.side_factions)
	MatchBoot.boot(SEED, _roster(), MatchBoot.KIND_CAMPAIGN, seats, HOST_PID,
		Factions.RANDOM)
	eq("campaign boot: same inputs, same registry", _registry_snapshot(), reg_host)
	eq("campaign boot: same inputs, same side factions",
		Array(WarStateManager.side_factions), sides_host)

	MatchBoot.boot(SEED, _roster(), MatchBoot.KIND_CAMPAIGN, seats, CLIENT_PID,
		Factions.RANDOM)
	eq("campaign boot: the world ignores which peer is local",
		_registry_snapshot(), reg_host)
	eq("campaign boot: side factions ignore which peer is local",
		Array(WarStateManager.side_factions), sides_host)
	eq("campaign boot: the flat fields mirror the LOCAL commander",
		int(GameManager.current_sector_idx),
		int(GameManager.player(CLIENT_PID).current_sector_idx))

	# Skirmish takes the other branch: no seats, a per-player skirmish fleet.
	# The registry is cleared by hand each time because — unlike the campaign
	# branch — skirmish boot writes one entry per roster seat and leaves any
	# other entry alone (here, the bot commanders the campaign boots above left).
	GameManager.players.clear()
	MatchBoot.boot(SEED, _roster(), MatchBoot.KIND_SKIRMISH, [], HOST_PID,
		Factions.RANDOM)
	var reg_skirmish: Array = _registry_snapshot()
	var sides_skirmish: Array = Array(WarStateManager.side_factions)
	eq("skirmish boot: one PlayerState per roster entry",
		GameManager.players.size(), _roster().size())
	GameManager.players.clear()
	MatchBoot.boot(SEED, _roster(), MatchBoot.KIND_SKIRMISH, [], HOST_PID,
		Factions.RANDOM)
	eq("skirmish boot: same inputs, same registry",
		_registry_snapshot(), reg_skirmish)
	eq("skirmish boot: same inputs, same side factions",
		Array(WarStateManager.side_factions), sides_skirmish)
	GameManager.players.clear()
	MatchBoot.boot(SEED, _roster(), MatchBoot.KIND_SKIRMISH, [], CLIENT_PID,
		Factions.RANDOM)
	eq("skirmish boot: the world ignores which peer is local",
		_registry_snapshot(), reg_skirmish)
	_cleanup_net()


func _test_two_clients_boot_identically() -> void:
	var a: Dictionary = _run_client(HOST_PID)
	var b: Dictionary = _run_client(CLIENT_PID)

	ok("roots differ per client (each looks at its own sector)",
		int(a["root_sector"]) != int(b["root_sector"]))
	eq("host boots K=2", int(a["k_boot"]), 2)
	eq("joiner boots K=2", int(b["k_boot"]), 2)
	eq("registry identical at boot", a["registry_boot"], b["registry_boot"])
	eq("strategic hash identical at boot", a["strategic_boot"], b["strategic_boot"])
	eq("driver hash identical at boot", a["hash_boot"], b["hash_boot"])
	ok("HQ sector spawns the friendly base", bool(a["hq_has_base"]))
	ok("dock minted a replacement pilot", String(a["replacement_pilot"]) != "")
	eq("replacement pilot identical", a["replacement_pilot"], b["replacement_pilot"])
	eq("registry identical after a strategic round",
		a["registry_round"], b["registry_round"])
	eq("strategic hash identical after a round", a["strategic_round"], b["strategic_round"])
	eq("driver hash identical after a round", a["hash_round"], b["hash_round"])
	ok("travel jump had a destination", int(a["travel_dest"]) >= 0)
	eq("joiner moved to the jump destination",
		int(a["client_sector_after_jump"]), int(a["travel_dest"]))
	eq("jump identical on both clients",
		a["client_sector_after_jump"], b["client_sector_after_jump"])
	eq("registry identical after the jump", a["registry_jump"], b["registry_jump"])
	eq("driver hash identical after the jump", a["hash_jump"], b["hash_jump"])


func _test_campaign_gates_on() -> void:
	_fake_client(NetManager.KIND_CAMPAIGN, HOST_PID)
	var v := _mount()
	ok("campaign: is_campaign", NetManager.is_campaign())
	ok("campaign: not a skirmish", not v._mp_skirmish())
	ok("campaign: not coop", not NetManager.is_coop())
	ok("campaign: travel jump points exist", not (v._travel_jps as Array).is_empty())
	ok("campaign: navigation allowed", v._can_navigate())
	ok("campaign: friendly base at HQ", v._base_pos != Vector2.ZERO)
	ok("campaign: strategic clock live", v._get_driver()._strategic_live())
	ok("campaign: roster spawn (sector spec)", v._battle_roster != null)
	ok("campaign: resupply callable at HQ", v._can_call_resupply(HOST_PID))
	ok("campaign: joiner's sector is live",
		v._get_driver().instance_for_sector(_sector_of(CLIENT_PID)) != null)
	_unmount(v)
	_cleanup_net()


func _test_skirmish_gates_off() -> void:
	_fake_client(NetManager.KIND_SKIRMISH, HOST_PID, "1v1", 0)
	var v := _mount()
	ok("skirmish: not campaign", not NetManager.is_campaign())
	ok("skirmish: is a skirmish", v._mp_skirmish())
	ok("skirmish: no travel jump points", (v._travel_jps as Array).is_empty())
	ok("skirmish: navigation blocked", not v._can_navigate())
	ok("skirmish: no friendly base", v._base_pos == Vector2.ZERO)
	ok("skirmish: strategic clock off", not v._get_driver()._strategic_live())
	ok("skirmish: no roster spawn", v._battle_roster == null)
	ok("skirmish: no resupply", not v._can_call_resupply(HOST_PID))
	eq("skirmish: single instance", v._get_driver().instance_count(), 1)
	eq("skirmish: both carriers on one map", (v._carrier_ids as Dictionary).size(), 2)
	# Co-location is inert: a sync never adds a roster.
	v._sync_co_located_battle()
	ok("skirmish: co-location inert", v._battle_roster == null)
	_unmount(v)
	_cleanup_net()


func _test_overlays_never_pause_a_match() -> void:
	_fake_client(NetManager.KIND_CAMPAIGN, HOST_PID)
	var v := _mount()
	var K = v.OverlayKind
	for kind: int in [K.STRATEGIC, K.SHOP, K.DRYDOCK, K.DEBRIEF]:
		v._paused = false
		v.open_overlay(kind, Control.new())
		ok("overlay %d opened" % kind, v._overlay_active())
		ok("overlay %d does not pause the match" % kind, not v._paused)
		ok("strategic clock ignores overlay %d" % kind, v._get_driver()._strategic_live())
		v.close_overlay()
	_unmount(v)
	_cleanup_net()


func _test_base_services_check_dock_sim_side() -> void:
	_fake_client(NetManager.KIND_CAMPAIGN, HOST_PID)
	var v := _mount()
	var c = v._carrier_of(HOST_PID)
	ok("host carrier on the map", c != null)
	if c == null:
		_unmount(v)
		_cleanup_net()
		return
	GameManager.score = 100000
	CampaignCmds.sync_local(GameManager)

	# Away from the base: every base service is refused.
	c.position = v._base_pos + Vector2(DOCK_FAR, 0.0)
	var mods_before: int = (GameManager.owned_mods as Array).size()
	var cmd = CommandDataScript.shop_buy_mod("AVIONICS")
	cmd.peer_id = HOST_PID
	v._apply_command(cmd)
	eq("undocked buy refused", (GameManager.owned_mods as Array).size(), mods_before)
	GameManager.carrier_hull_pct = 0.5
	CampaignCmds.sync_local(GameManager)
	var dd = CommandDataScript.drydock_repair(1.0)
	dd.peer_id = HOST_PID
	v._apply_command(dd)
	eq("undocked drydock refused", GameManager.carrier_hull_pct, 0.5)

	# Designation is not a base service.
	var cands: Array[MissionData] = CampaignCmds.mission_candidates(0)
	if not cands.is_empty():
		var des = CommandDataScript.designate_mission(
			cands[0].target_sector_idx, int(cands[0].mission_type))
		des.peer_id = HOST_PID
		v._apply_command(des)
		eq("undocked designate accepted", GameManager.designated_target_idx,
			cands[0].target_sector_idx)

	# Docked: accepted.
	c.position = v._base_pos
	v._apply_command(cmd)
	eq("docked buy accepted", (GameManager.owned_mods as Array).size(), mods_before + 1)
	v._apply_command(dd)
	eq("docked drydock accepted", GameManager.carrier_hull_pct, 1.0)

	# The enemy-side commander never docks at the friendly base, even when its
	# carrier is parked on it (it has no carrier here; the check is side-first).
	ok("enemy-side commander never docks", not v._commander_at_friendly_base(CLIENT_PID))
	_unmount(v)
	_cleanup_net()


const DOCK_FAR := 2000.0


func _test_no_save_and_sync_exemption_in_match() -> void:
	_fake_client(NetManager.KIND_CAMPAIGN, HOST_PID)
	SaveManager.delete_save()
	SaveManager.save_game()
	ok("no campaign save written in a match", not FileAccess.file_exists(SaveManager.save_path))

	# The war-tick exemption must not read the client-local current sector.
	WarStateManager.set_occupied_sectors([])
	WarStateManager.set_current_sector(3)
	ok("match: local current sector not exempt", not WarStateManager._is_exempt(3))
	WarStateManager.set_occupied_sectors([3])
	ok("match: occupied sector exempt", WarStateManager._is_exempt(3))
	_cleanup_net()
	WarStateManager.set_occupied_sectors([])
	ok("single-player: current sector exempt", WarStateManager._is_exempt(3))
