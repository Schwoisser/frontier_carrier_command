extends "res://tests/TestBase.gd"

# ── Multiplayer sim-behaviour regressions ────────────────────────────────────
#
# Guards for the class of bug a code review caught after the multiplayer work
# landed: code that still asked "is this team 0?" when it meant "is this
# player-commanded?" or "is this on MY side?". Single-player can never
# distinguish the three (the local player is always team 0 and owns everything),
# so these only bite in PvP — and the lockstep harnesses can't see most of them
# either, because a wrong-but-consistent answer still hashes identically.
#
# NetManager is put into an "active" state directly (_active / players / mode)
# rather than opening a real socket: these are sim-logic assertions, not
# transport ones, and the two-process test (tests/tools/mp_match_test.sh)
# already covers the wire.

const TacticalScene = preload("res://scenes/TacticalView.tscn")


func _init() -> void:
	super("MultiplayerSim")


func run() -> void:
	_test_dead_local_carrier_does_not_end_the_sim()
	_test_team_elimination_fires_when_a_side_is_gone()
	_test_no_sector_travel_or_resupply_in_a_match()
	_test_passive_abilities_work_for_a_team1_human()
	_test_view_helpers_are_side_relative()
	_test_shot_colours_are_side_relative()
	_cleanup_net()
	_test_sim_clock_runs_after_mission_resolves()
	_test_wing_leader_peek_does_not_promote()
	_test_draw_paths_do_not_mutate_sim_state()
	_test_commanders_in_sector_is_order_independent()
	_test_debrief_tag_reaches_the_screen()


# ── Harness ─────────────────────────────────────────────────────────────────

# Put NetManager into a plausible 2v2 "live match" state without a socket.
func _fake_match(mode: String, roster: Array) -> void:
	NetManager._active = true
	NetManager._is_host = true
	NetManager.match_mode = mode
	NetManager.match_seed = 4242
	NetManager.players = roster
	NetManager.local_peer_id = int(roster[0]["peer_id"])
	GameManager.local_peer_id = NetManager.local_peer_id


func _cleanup_net() -> void:
	NetManager._active = false
	NetManager._is_host = false
	NetManager.players = []
	NetManager.match_mode = ""
	NetManager.match_seed = 0
	NetManager.local_peer_id = 0
	GameManager.local_peer_id = 0


func _roster(n: int, teams: Array) -> Array:
	var out: Array = []
	for i in n:
		out.append({"peer_id": i + 1, "team": int(teams[i]), "name": "P%d" % (i + 1)})
	return out


# Boot a tactical view inside a fake match. Caller frees it.
func _mount(mode: String, roster: Array) -> Node:
	_fake_match(mode, roster)
	GameManager.new_campaign(18, 4242)
	GameManager.init_skirmish_players(4242, roster)
	var tree := Engine.get_main_loop() as SceneTree
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	tree.root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	tree.root.remove_child(v)
	v.free()


# ── Tests ───────────────────────────────────────────────────────────────────

# The desync this guards: in a team match, a player whose OWN carrier dies while
# a teammate survives must not resolve the mission. _mission_state = "failure"
# stops _mission_time advancing on that client alone, and every
# `*_until > _mission_time` ability gate (cloak, siege, surge, broadside, PD
# bubble, Phantom Veil) then diverges from the other peers.
func _test_dead_local_carrier_does_not_end_the_sim() -> void:
	var v := _mount("2v2", _roster(4, [0, 0, 1, 1]))
	for i in 10:
		v.sim_step_once()
	var t_before: float = v._mission_time

	# Kill ONLY the local player's carrier.
	(v._units[v._carrier_id] as Object).hull = 0.0
	for i in 30:
		v.sim_step_once()

	eq("mission still active after local carrier loss", v._mission_state, "active")
	eq("no winner declared while a teammate lives", v._match_winner_team, -1)
	ok("mission clock kept advancing", v._mission_time > t_before)
	ok("player was told", v._local_carrier_lost)
	_unmount(v)


func _test_team_elimination_fires_when_a_side_is_gone() -> void:
	var v := _mount("1v1", _roster(2, [0, 1]))
	for i in 5:
		v.sim_step_once()
	# Kill every carrier on team 1.
	for u in v._units.values():
		if u.is_carrier and u.team == 1:
			u.hull = 0.0
	for i in 5:
		v.sim_step_once()
	eq("team 0 wins once team 1 has no carrier", v._match_winner_team, 0)
	_unmount(v)


# Sector travel (TRAVEL_JUMP) needs the strategic layer a skirmish does not
# run until work package 4. Resupply draws on the strategic war state. Both
# are campaign surfaces with no place in a skirmish.
func _test_no_sector_travel_or_resupply_in_a_match() -> void:
	var v := _mount("1v1", _roster(2, [0, 1]))
	eq("no travel jump points in a match", (v._travel_jps as Array).size(), 0)
	eq("no friendly base in a match", v._base_pos, Vector2.ZERO)
	# A sector holds the base of whichever side controls it, but a SKIRMISH has
	# no strategic layer at all — neither side gets one. -1 is "no base here".
	eq("…and no side owns one", v._base_side, -1)
	ok("navigation refused in a match", not v._can_navigate())
	ok("resupply refused in a match", not v._can_call_resupply())
	_unmount(v)


# Every passive ability used to start with `if unit.team != 0: return`, which
# silently disabled Ping / Siege / Long Lance / Surge / Flak and the carrier
# broadside for whichever player drew team 1 in PvP.
func _test_passive_abilities_work_for_a_team1_human() -> void:
	var v := _mount("1v1", _roster(2, [0, 1]))
	# Find a human-commanded wing on each side and confirm the gate accepts both.
	var t0: Object = null
	var t1: Object = null
	for u in v._units.values():
		if u.is_wing and not u.ai_controlled:
			if u.team == 0 and t0 == null:
				t0 = u
			elif u.team == 1 and t1 == null:
				t1 = u
	ok("a human wing exists on team 0", t0 != null)
	ok("a human wing exists on team 1", t1 != null)
	if t1 != null:
		# The gate under test is `ai_controlled`, not `team == 0`.
		ok("team-1 human wing is not AI-driven", not t1.ai_controlled)
	# Carrier broadside buff gate: must accept a human carrier on either side.
	var w: Dictionary = {"arc_center": PI * 0.5, "kind": "cannon"}
	for u in v._units.values():
		if u.is_carrier and not u.ai_controlled:
			u.broadside_until = v._mission_time + 1.0
			ok("broadside gate accepts team-%d carrier" % u.team,
				v._broadside_buff_active(u, w))
	_unmount(v)


# Rendering / fog helpers must resolve against _local_team, not a hard-coded 0.
func _test_view_helpers_are_side_relative() -> void:
	# Mount as the TEAM 1 player (roster slot 0 is the local peer).
	var v := _mount("1v1", _roster(2, [1, 0]))
	eq("local team resolved from the roster", v._local_team, 1)
	var mine: Object = null
	var theirs: Object = null
	for u in v._units.values():
		if not u.is_carrier:
			continue
		if u.team == 1 and mine == null:
			mine = u
		elif u.team == 0 and theirs == null:
			theirs = u
	ok("found both carriers", mine != null and theirs != null)
	if mine != null and theirs != null:
		eq("own carrier reads friendly", v._side_color(mine), v.C_FRIENDLY)
		eq("opposing carrier reads enemy", v._side_color(theirs), v.C_ENEMY)
		ok("own carrier is never fog-hidden", not v._fog_hidden(mine))
		ok("own carrier is on my side", v._is_friendly_view(mine))
		ok("opposing carrier is not", not v._is_friendly_view(theirs))
	_unmount(v)


# Shot colours are picked at draw time from the shooter's team against
# _local_team; the sim only stores the team. A team-1 player sees their own
# fire in the friendly colour.
func _test_shot_colours_are_side_relative() -> void:
	var v := _mount("1v1", _roster(2, [1, 0]))
	eq("own side's shots read friendly", v._team_color(1), v.C_FRIENDLY)
	eq("the other side's shots read enemy", v._team_color(0), v.C_ENEMY)
	var mine: Object = null
	var theirs: Object = null
	for u in v._units.values():
		if not u.is_carrier:
			continue
		if u.team == 1 and mine == null:
			mine = u
		elif u.team == 0 and theirs == null:
			theirs = u
	var gun: Dictionary = {}
	if mine != null:
		for w: Dictionary in mine.weapons:
			if String(w["kind"]) == "cannon":
				gun = w
				break
	ok("a team-1 carrier with a gun and a target", not gun.is_empty() and theirs != null)
	if not gun.is_empty() and theirs != null:
		var n: int = v._tracers.size()
		v._apply_cannon_damage(mine, gun, theirs)
		eq("a cannon shot leaves one tracer", v._tracers.size(), n + 1)
		var tr: Dictionary = v._tracers[v._tracers.size() - 1]
		eq("the tracer stores the shooter's team", int(tr.get("team", -1)), 1)
		ok("…and no colour baked in by the sim", not tr.has("col"))
		eq("…and draws in the friendly colour for its own side", v._tracer_color(tr),
			v._variant_tint(v.C_FRIENDLY, v._variant_fx(String(gun.get("variant_id", "")))))
	eq("a lightened shot is lightened from the side colour",
		v._tracer_color({"team": 0, "lighten": 0.35}), v.C_ENEMY.lightened(0.35))
	var fixed := Color(1.0, 0.78, 0.30)
	eq("a fixed-colour effect keeps its colour", v._tracer_color({"col": fixed}), fixed)
	_unmount(v)


# The sector stays live after its mission resolves (persistent hub): combat
# continues, so every `*_until > _mission_time` gate and timed cache must keep
# expiring. _mission_time used to advance only while _mission_state ==
# "active", so after resolve a dive boost, a cloak or a cache stamped in the
# sector never expired. Single-player mount (no fake match).
func _test_sim_clock_runs_after_mission_resolves() -> void:
	GameManager.new_campaign(18, 4242)
	var tree := Engine.get_main_loop() as SceneTree
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	tree.root.add_child(v)
	for i in 5:
		v.sim_step_once()
	v._clear_designated_mission()
	eq("mission resolved in place", v._mission_state, "resolved")
	var t0: float = v._mission_time
	var u = v._units[v._carrier_id]
	u.speed_mul = 1.5
	u.dive_until = t0 + 0.5
	for i in 30:
		v.sim_step_once()
	ok("sim clock keeps running after resolve (%.3f -> %.3f)" % [t0, v._mission_time],
		v._mission_time > t0 + 0.9)
	eq("a timed boost stamped after resolve expires", u.speed_mul, 1.0)
	tree.root.remove_child(v)
	v.free()


# ── Draw/sim boundary ───────────────────────────────────────────────────────
#
# A hidden instance (SectorSimDriver's non-root sectors) has `visible = false`
# and never runs its draw pass, so ANY sim-state write from a `_draw_*` function
# happens on some clients and not others. These three guard the sites a review
# found: leader promotion, registry minting, and carrier team assignment.

# _wing_leader promotes the lowest survivor to craft_idx 0 in place — that write
# picks which branch of the wing state machine runs, so it is sim state. The
# _peek variant is what render callers must use.
func _test_wing_leader_peek_does_not_promote() -> void:
	var v := _mount("1v1", _roster(2, [0, 1]))
	# Take two live local craft and force their craft_idx so no craft 0 survives.
	var crew: Array = []
	for u in v._units.values():
		if u.is_wing and u.team == 0:
			crew.append(u)
		if crew.size() >= 2:
			break
	if crew.size() < 2:
		ok("wing craft available for the peek test", false)
		_unmount(v)
		return
	var wi: int = int(crew[0].wing_idx)
	crew[1].wing_idx = wi
	crew[1].team = crew[0].team
	crew[0].craft_idx = 2
	crew[1].craft_idx = 1
	v._rebuild_wing_index()

	var peeked = v._wing_leader_peek(wi, crew[0].team)
	ok("peek returns the lowest live craft_idx", peeked == crew[1])
	eq("peek left craft_idx alone", int(crew[1].craft_idx), 1)

	var led = v._wing_leader(wi, crew[0].team)
	ok("the sim path still returns the same craft", led == crew[1])
	eq("the sim path is what promotes", int(crew[1].craft_idx), 0)
	_unmount(v)
	_cleanup_net()


# Source-level guard: the draw pass may observe sim state, never write it.
# GameManager.player() lazily inserts into a registry whose insertion order
# decides carrier spawn order (and so unit ids); _wing_leader() promotes.
func _test_draw_paths_do_not_mutate_sim_state() -> void:
	# EVERY file that holds draw code must be listed here. This guard used to
	# scan TacticalView.gd alone; the Phase 4 step 15 HUD peel moves draw code
	# into TacticalHud.gd, and a single-path scan would have kept PASSING over
	# a shrinking root set — going blind without going red. Add the next HUD
	# file here in the same commit that creates it.
	const DRAW_SOURCES: Array = [
		"res://scripts/ui/TacticalView.gd",
		"res://scripts/ui/TacticalHud.gd",
	]
	var bodies: Dictionary = {}
	for src_v: Variant in DRAW_SOURCES:
		var src: String = String(src_v)
		var part: Dictionary = _func_bodies(src)
		ok("%s parsed" % src.get_file(), not part.is_empty())
		for k_v: Variant in part:
			bodies[String(k_v)] = part[k_v]
	ok("TacticalView.gd parsed", bodies.size() > 100)
	ok("the scanner found the draw entry points", bodies.has("_draw_world"))
	ok("the peeled HUD module's entries are parsed",
		bodies.has("draw_perf_hud"))

	# TRANSITIVE closure, not a name filter. The first version of this test
	# scanned only functions NAMED _draw*, and passed while _draw_hangar_panel
	# reached a minting call one hop away through _wing_data_for. A helper
	# called only from draw code is still a draw path.
	# Roots: private `_draw*` on the view AND public `draw_*` module entries.
	# Seeding the public ones is NOT belt-and-braces — `_callees` matches only
	# underscore-prefixed names and explicitly excludes a preceding ".", so a
	# `TacticalHud.draw_perf_hud(...)` call is invisible to the walk. Without
	# this seed a peeled entry sits in `bodies` unscanned, and the assertion
	# that it "parsed" would pass while nothing checked its body.
	var reached: Dictionary = {}
	var work: Array = []
	for name_v in bodies:
		var n: String = String(name_v)
		if n.begins_with("_draw") or n.begins_with("draw_"):
			work.append(n)
			reached[n] = true
	while not work.is_empty():
		var fname: String = String(work.pop_back())
		for callee_v in _callees(String(bodies[fname])):
			var callee: String = String(callee_v)
			if bodies.has(callee) and not reached.has(callee):
				reached[callee] = true
				work.append(callee)
	ok("the closure is larger than the _draw_* set alone", reached.size() > 50)
	ok("the peeled HUD module's entries are IN the scanned closure",
		reached.has("draw_perf_hud"))

	var minting: Array = []
	var promoting: Array = []
	for name_v in reached:
		var body: String = String(bodies[String(name_v)])
		if body.contains("GameManager.player("):
			minting.append(String(name_v))
		if body.contains("_wing_leader(") or body.contains("_resolve_to_leader("):
			promoting.append(String(name_v))
	eq("nothing reachable from _draw mints a registry entry (use player_or_null)",
		minting, [])
	eq("nothing reachable from _draw promotes a wing leader (use the _peek twins)",
		promoting, [])

	var spawn: String = String(bodies.get("_spawn_carrier", ""))
	ok("_spawn_carrier body found", spawn != "")
	# Word-boundary, not substring: "_resolve_local_team()" contains
	# "_local_team" and is the SANCTIONED helper, so a plain contains() would
	# fail on correct code the moment _spawn_carrier called it.
	ok("_spawn_carrier does not derive sim state from _local_team",
		not _mentions_identifier(spawn, "_local_team"))


# Identifiers called as `name(` in a body, excluding method calls on another
# object (`x.name(`), which cannot be TacticalView's own function.
func _callees(body: String) -> Array:
	var out: Array = []
	var re := RegEx.new()
	re.compile("(?<![A-Za-z0-9_.])(_[A-Za-z0-9_]+)\\s*\\(")
	for m in re.search_all(body):
		out.append(m.get_string(1))
	return out


# True when `ident` appears as a whole identifier, not as part of a longer one.
func _mentions_identifier(body: String, ident: String) -> bool:
	var re := RegEx.new()
	re.compile("(?<![A-Za-z0-9_])" + ident + "(?![A-Za-z0-9_])")
	return re.search(body) != null


# Function bodies of a script, keyed by name, with whole-line comments dropped
# so a comment mentioning a call cannot trip the scans above.
func _func_bodies(path: String) -> Dictionary:
	var out: Dictionary = {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return out
	var cur := ""
	var buf := PackedStringArray()
	while not f.eof_reached():
		var line := f.get_line()
		# `static func` as well as `func` — the peeled render/HUD modules
		# declare every entry static, and a scanner that only knew `func `
		# returned an EMPTY body map for them, which would have made the
		# whole guard silently vacuous for those files.
		var head: int = -1
		if line.begins_with("func "):
			head = 5
		elif line.begins_with("static func "):
			head = 12
		if head > 0:
			if cur != "":
				out[cur] = "\n".join(buf)
			var paren: int = line.find("(")
			cur = line.substr(head, paren - head) if paren > head else line.substr(head)
			buf = PackedStringArray()
		elif cur != "":
			if not line.strip_edges().begins_with("#"):
				buf.append(line)
	if cur != "":
		out[cur] = "\n".join(buf)
	f.close()
	return out


# commanders_in_sector feeds StrategicConductor._spec_for, which feeds
# _spawn_battle_fleets, which mints one carrier per entry IN ORDER — so the
# order decides unit ids, and commands address units by id. `players` is a
# Dictionary: its insertion order is not synchronized, so the sort is the only
# thing making two clients agree.
func _test_commanders_in_sector_is_order_independent() -> void:
	var ids: Array = [7, 3, 9, 1]
	var forward: Array = _ids_in_sector(ids, 5)
	ids.reverse()
	var backward: Array = _ids_in_sector(ids, 5)
	eq("sorted by commander_id regardless of insertion order", forward, backward)
	eq("and it is ascending", forward, [1, 3, 7, 9])
	GameManager.players = {}


func _ids_in_sector(order: Array, sector: int) -> Array:
	GameManager.players = {}
	for cid_v in order:
		var cid: int = int(cid_v)
		var ps = GameManager.player(cid)
		ps.commander_id = cid
		ps.current_sector_idx = sector
	var out: Array = []
	for ps in GameManager.commanders_in_sector(sector):
		out.append(int(ps.commander_id))
	return out


# Producer/consumer contract for the debrief wing tag. DebriefScreen reads the
# tag out of `wing_reports[i]`, NOT `pilot_reports[i]` — writing it to the wrong
# dictionary makes every row silently fall back to "W1..Wn", which is what the
# first attempt at this fix did. TestDebriefScreen cannot catch that: it mirrors
# the lookup instead of driving the real producer.
func _test_debrief_tag_reaches_the_screen() -> void:
	var v := _mount("1v1", _roster(2, [0, 1]))
	var reports: Dictionary = v._evaluate_wing_reports()
	var wing_reps: Array = reports.get("wing_reports", [])
	ok("the producer emitted wing reports", not wing_reps.is_empty())
	var tagged: int = 0
	for e_v in wing_reps:
		var e: Dictionary = e_v
		ok("every wing report carries a tag", e.has("tag"))
		var tag: String = str(e.get("tag", ""))
		# The fallback DebriefScreen uses when the key is missing is "W<n>".
		# A real tag is one of the WingData.TAG_LETTER values.
		ok("tag %s is not the missing-key fallback" % tag,
			tag != "" and not tag.begins_with("W"))
		tagged += 1
	ok("at least one wing was reported", tagged > 0)
	_unmount(v)
	_cleanup_net()
