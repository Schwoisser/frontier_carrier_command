extends SceneTree

# ── Headless faction duel (specs/factions.md §5, F4) ─────────────────────────
#
# Two bot commanders, one per faction, each with the same budget, buy their own
# faction's wings through the bot shop (BotCommander.shop → CampaignCommands.
# buy_wing) and fight it out in an empty sector until one carrier dies. Every
# pairing of the four factions runs over N seeds; the faction sides swap on
# every other seed. Prints a win-rate table and per-pairing details for tuning.
#
# Run (from the project root):
#   godot --headless --path . --script res://tests/tools/FactionDuel.gd -- [options]
#
# Options (all optional):
#   --seeds N        battles per pairing (default 8)
#   --budget P       points each bot spends (default 5000)
#   --class C        carrier class 0 Escort / 1 Fleet / 2 Super (default 2)
#   --minutes M      sim-time cap per battle (default 8)
#   --pairs LIST     comma list of pairings, e.g. FED-CAT,LYC-LIT (default all six)
#   --seed S         base seed (default 1)
#
# Bots play as they do in the campaign and a battle ends when a commander
# carrier dies. The bot holds its carrier at a standoff behind its wings and
# sends the wings at role-picked targets, so the wing fight decides most
# battles (see TacticalBotController and specs/factions.md §7.10).
#   --verbose        one line per battle
#
# Deterministic: the sim draws only from SimRandom, the seed picks the campaign
# map (and so the battle sector and its hazards), and the bots' choices are pure
# functions of synchronized state. Same options, same table.
#
# A battle is decided when a commander carrier dies. At the time cap the side
# with the larger surviving fraction of its purchase cost (carrier hull counted
# as one more purchase of the average wing price) takes the win on points; equal
# fractions are a draw (half a win each). The sim is stepped through
# TacticalView._sim_step directly, not the sector driver, so the strategic
# clock (bot travel, production) never runs mid-battle.

# Loaded at run time, not preloaded: these scripts name autoloads, which a
# SceneTree script cannot resolve at its own parse time.
var FactionsScript
var BotCommanderScript
var CampaignCmds
var WingDataScript
var PlayerStateScript
var TacticalScene: PackedScene
var SimRand

const SECTORS: int = 18
# Bot peer ids are virtual; they shift with the seed because wing formation
# jitter is keyed on the owner id (BOT_BASE + seed * 16 + 1 / + 2).
const BOT_BASE: int = 1_000_000
# Per-seed start jitter: each side's whole group (carrier + wings) is shifted
# by a SimRandom offset of up to this much before the first tick, so seeds
# differ in approach geometry, not only in the map.
const START_JITTER := Vector2(600.0, 2500.0)
const _SALT_JITTER: int = 0xD0E1
const LOCAL: int = 0
const SIM_HZ: float = 30.0
const PILOT_SKILL: int = 3   # GameManager.SKIRMISH_PILOT_SKILL: no skill roll decides a duel

const DUEL_SAVE_PATH := "user://faction_duel_save.json"
const FLEET_KEYS: Array = ["frigates", "destroyers", "cruisers", "support_carriers", "carriers"]

var _gm: Node
var _wsm: Node
var _conductor: Node

var _seeds: int = 8
var _budget: int = 5000
var _class: int = 2
var _minutes: float = 8.0
var _base_seed: int = 1
var _verbose: bool = false
var _pairs: Array = []


func _init() -> void:
	await process_frame
	_gm = root.get_node("GameManager")
	_wsm = root.get_node("WarStateManager")
	_conductor = root.get_node("StrategicConductor")
	FactionsScript = load("res://scripts/data/Factions.gd")
	BotCommanderScript = load("res://scripts/net/BotCommander.gd")
	CampaignCmds = load("res://scripts/net/CampaignCommands.gd")
	WingDataScript = load("res://scripts/data/WingData.gd")
	PlayerStateScript = load("res://scripts/net/PlayerState.gd")
	TacticalScene = load("res://scenes/TacticalView.tscn")
	SimRand = load("res://scripts/net/SimRandom.gd")
	# Battle ends save the campaign: keep that off the player's real save.
	var save_mgr: Node = root.get_node("SaveManager")
	save_mgr.save_path = DUEL_SAVE_PATH
	if not _parse_args():
		quit(2)
		return
	_run()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(DUEL_SAVE_PATH))
	quit(0)


func _parse_args() -> bool:
	var args := OS.get_cmdline_user_args()
	var i := 0
	while i < args.size():
		var a: String = args[i]
		var nxt: String = args[i + 1] if i + 1 < args.size() else ""
		match a:
			"--seeds": _seeds = maxi(1, int(nxt)); i += 1
			"--budget": _budget = maxi(0, int(nxt)); i += 1
			"--class": _class = clampi(int(nxt), 0, 2); i += 1
			"--minutes": _minutes = maxf(0.5, float(nxt)); i += 1
			"--seed": _base_seed = int(nxt); i += 1
			"--verbose": _verbose = true
			"--pairs":
				for p in nxt.split(",", false):
					var ab: PackedStringArray = p.strip_edges().split("-")
					if ab.size() != 2 or _fid(ab[0]) < 0 or _fid(ab[1]) < 0:
						printerr("[DUEL] bad pairing: %s" % p)
						return false
					_pairs.append([_fid(ab[0]), _fid(ab[1])])
				i += 1
			_:
				printerr("[DUEL] unknown option: %s" % a)
				return false
		i += 1
	if _pairs.is_empty():
		for a in FactionsScript.COUNT:
			for b in range(a + 1, FactionsScript.COUNT):
				_pairs.append([a, b])
	return true


func _fid(tag: String) -> int:
	for id in FactionsScript.COUNT:
		if FactionsScript.tag(id) == tag.strip_edges().to_upper():
			return id
	return -1


# ── Run ─────────────────────────────────────────────────────────────────────

func _run() -> void:
	print("[DUEL] seeds=%d budget=%d class=%d cap=%.1f min base_seed=%d" % [
		_seeds, _budget, _class, _minutes, _base_seed])
	_print_fleets()
	var rows: Array = []
	var per_faction: Dictionary = {}   # id -> [points, games]
	for pair: Array in _pairs:
		var a: int = pair[0]
		var b: int = pair[1]
		var agg := {"a": a, "b": b, "a_pts": 0.0, "kills": 0, "timeouts": 0, "draws": 0,
			"kill_secs": 0.0, "a_surv": 0.0, "b_surv": 0.0, "win_surv": 0.0, "win_n": 0,
			"secs": 0.0}
		for s in _seeds:
			var seed_v: int = _base_seed + s
			var swap: bool = (s % 2) == 1
			var r: Dictionary = _battle(b if swap else a, a if swap else b, seed_v)
			# Re-map side 0 / side 1 to faction A / B.
			var a_surv: float = float(r["surv1"]) if swap else float(r["surv0"])
			var b_surv: float = float(r["surv0"]) if swap else float(r["surv1"])
			var winner: int = int(r["winner"])   # 0 / 1 side, -1 draw
			var a_won: float = 0.5
			if winner >= 0:
				a_won = 1.0 if (winner == 1) == swap else 0.0
			agg["a_pts"] = float(agg["a_pts"]) + a_won
			agg["a_surv"] = float(agg["a_surv"]) + a_surv
			agg["b_surv"] = float(agg["b_surv"]) + b_surv
			agg["secs"] = float(agg["secs"]) + float(r["secs"])
			if bool(r["kill"]):
				agg["kills"] = int(agg["kills"]) + 1
				agg["kill_secs"] = float(agg["kill_secs"]) + float(r["secs"])
			else:
				agg["timeouts"] = int(agg["timeouts"]) + 1
			if winner < 0:
				agg["draws"] = int(agg["draws"]) + 1
			else:
				agg["win_surv"] = float(agg["win_surv"]) + (a_surv if a_won > 0.5 else b_surv)
				agg["win_n"] = int(agg["win_n"]) + 1
			if _verbose:
				print("[DUEL]   %s vs %s seed %d%s: %s in %.0f s (%s)  surv %s %.0f%% / %s %.0f%%" % [
					FactionsScript.tag(a), FactionsScript.tag(b), seed_v, " (swapped)" if swap else "",
					"draw" if winner < 0 else "%s (side %d)" % [FactionsScript.tag(a) if a_won > 0.5 else FactionsScript.tag(b), winner],
					float(r["secs"]), "carrier kill" if bool(r["kill"]) else "time cap, on points",
					FactionsScript.tag(a), a_surv * 100.0, FactionsScript.tag(b), b_surv * 100.0])
		rows.append(agg)
		for f in [a, b]:
			if not per_faction.has(f):
				per_faction[f] = [0.0, 0]
		per_faction[a][0] = float(per_faction[a][0]) + float(agg["a_pts"])
		per_faction[a][1] = int(per_faction[a][1]) + _seeds
		per_faction[b][0] = float(per_faction[b][0]) + float(_seeds) - float(agg["a_pts"])
		per_faction[b][1] = int(per_faction[b][1]) + _seeds
	_print_table(rows, per_faction)


func _print_fleets() -> void:
	print("[DUEL] fleets bought with %d points on carrier class %d:" % [_budget, _class])
	for f in FactionsScript.COUNT:
		var ps = _bought_fleet(f, BOT_BASE + 1, 0)
		var names: Array = []
		var spent := 0
		for w in ps.wings:
			names.append(FactionsScript.hull_name(f, String(WingDataScript.WingType.keys()[w.wing_type])))
			spent += CampaignCmds.wing_cost(f, w.wing_type)
		print("[DUEL]   %s (%d spent): %s" % [FactionsScript.tag(f), spent, ", ".join(names)])


func _print_table(rows: Array, per_faction: Dictionary) -> void:
	print("")
	print("[DUEL] RESULTS  (win % is the first faction's; draws count half)")
	print("[DUEL] %-9s %6s %5s %5s %5s %9s %9s %8s %8s" % [
		"pairing", "win%", "kill", "cap", "draw", "t_kill_s", "t_mean_s", "surv_A%", "surv_B%"])
	for agg: Dictionary in rows:
		var n := float(_seeds)
		var kills: int = int(agg["kills"])
		print("[DUEL] %-9s %6.1f %5d %5d %5d %9s %9.0f %8.1f %8.1f" % [
			"%s-%s" % [FactionsScript.tag(int(agg["a"])), FactionsScript.tag(int(agg["b"]))],
			float(agg["a_pts"]) / n * 100.0, kills, int(agg["timeouts"]), int(agg["draws"]),
			("%.0f" % (float(agg["kill_secs"]) / float(kills))) if kills > 0 else "-",
			float(agg["secs"]) / n,
			float(agg["a_surv"]) / n * 100.0, float(agg["b_surv"]) / n * 100.0])
	print("[DUEL] per faction (all its pairings):")
	var ids: Array = per_faction.keys()
	ids.sort()
	for f: int in ids:
		var rec: Array = per_faction[f]
		print("[DUEL]   %s %5.1f%% of %d" % [FactionsScript.tag(f),
			float(rec[0]) / float(maxi(1, int(rec[1]))) * 100.0, int(rec[1])])
	print("[DUEL] columns: kill = decided in play (a carrier kill)"
		+ ", cap = decided on points at the time cap, t_kill_s = mean seconds"
		+ " to that decision, surv = surviving share of the purchase value (wings by cost"
		+ " and hull, plus the carrier hull as one average wing).")


# ── One battle ──────────────────────────────────────────────────────────────

# Faction f0 on side 0 against f1 on side 1, on campaign seed `seed_v`.
# Returns {winner: 0/1/-1, kill: bool, secs: float, surv0: float, surv1: float}.
func _battle(f0: int, f1: int, seed_v: int) -> Dictionary:
	_gm.local_peer_id = LOCAL
	var BOT_A: int = BOT_BASE + seed_v * 16 + 1
	var BOT_B: int = BOT_BASE + seed_v * 16 + 2
	var seats := [
		{"peer_id": BOT_A, "side": 0, "is_bot": true, "name": "DUEL A", "faction": f0},
		{"peer_id": BOT_B, "side": 1, "is_bot": true, "name": "DUEL B", "faction": f1},
	]
	_gm.start_multi_commander_campaign(SECTORS, seed_v, seats)
	var sector: int = _pick_sector(seed_v)
	var here: Array = []
	for pid in [BOT_A, BOT_B]:
		var ps = _gm.player(pid)
		_outfit(ps, seed_v)
		ps.current_sector_idx = sector
		here.append(ps)
	_gm.current_sector_idx = sector
	_wsm.set_current_sector(sector)

	var spec = _conductor._spec_for(sector, here)
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	v.begin_battle(spec)
	root.add_child(v)
	v._encounter_timer = 1.0e12   # no ambient stealth encounter mid-duel
	_jitter_start(v, BOT_A, seed_v, 0)
	_jitter_start(v, BOT_B, seed_v, 1)

	var budget0 := _fleet_value(v, BOT_A, f0)
	var budget1 := _fleet_value(v, BOT_B, f1)
	var cap: int = int(_minutes * 60.0 * SIM_HZ)
	var ticks := 0
	while ticks < cap and v._battle_active:
		v._sim_step()
		ticks += 1
	var kill: bool = not v._battle_active
	var c0 = _carrier(v, BOT_A)
	var c1 = _carrier(v, BOT_B)
	var alive0: bool = c0 != null and c0.hull > 0.0
	var alive1: bool = c1 != null and c1.hull > 0.0
	var surv0: float = _fleet_value(v, BOT_A, f0) / maxf(budget0, 1.0)
	var surv1: float = _fleet_value(v, BOT_B, f1) / maxf(budget1, 1.0)
	var winner := -1
	if kill:
		if alive0 and not alive1:
			winner = 0
		elif alive1 and not alive0:
			winner = 1
	elif absf(surv0 - surv1) > 0.0005:
		winner = 0 if surv0 > surv1 else 1
	root.remove_child(v)
	v.free()
	return {"winner": winner, "kill": kill, "secs": float(ticks) / SIM_HZ,
		"surv0": surv0, "surv1": surv1}


# Shift one commander's whole group by a seeded offset (same for every unit, so
# the formation keeps its shape), clamped to stay well inside the world.
func _jitter_start(v: Node, pid: int, seed_v: int, side: int) -> void:
	var jx: float = SimRand.randf_range_key(SimRand.mix([_SALT_JITTER, seed_v, side, 0]),
		-START_JITTER.x, START_JITTER.x)
	var jy: float = SimRand.randf_range_key(SimRand.mix([_SALT_JITTER, seed_v, side, 1]),
		-START_JITTER.y, START_JITTER.y)
	var off := Vector2(jx, jy)
	for u in v._units.values():
		if u.owner_peer_id == pid:
			u.position += off


# An empty battlefield: a seed-picked sector with both garrisons removed and
# control set to contested (no friendly base to dock and heal at).
func _pick_sector(seed_v: int) -> int:
	var n: int = _wsm.sectors.size()
	var idx: int = absi(seed_v * 7 + 3) % n
	var s = _wsm.sectors[idx]
	for k in FLEET_KEYS:
		s.friendly_fleet[k] = 0
		s.enemy_fleet[k] = 0
	s.control = 1   # SectorData.SectorControl.CONTESTED
	s.recompute_strength()
	return idx


# Give a commander a fresh carrier of the duel class and let the bot shop
# spend the budget on its faction's wings.
func _outfit(ps, seed_v: int) -> void:
	ps.carrier_class = _class
	ps.carrier_hull_pct = 1.0
	ps.wings = []
	ps.deployed_wing_indices = []
	ps.reserve_wing_indices = []
	ps.score = _budget
	BotCommanderScript.new().shop(ps, seed_v * 31 + int(ps.commander_id))
	for w in ps.wings:
		if w.pilot != null:
			w.pilot.skill_level = PILOT_SKILL


func _bought_fleet(f: int, pid: int, seed_v: int):
	var ps = PlayerStateScript.new()
	ps.faction = f
	ps.commander_id = pid
	_outfit(ps, seed_v)
	return ps


func _carrier(v: Node, pid: int):
	if not v._carrier_ids.has(pid):
		return null
	return v._units.get(int(v._carrier_ids[pid]))


# Purchase value still flying: each wing's price × its live craft's summed hull
# / its craft count, plus the carrier's hull × the average wing price.
func _fleet_value(v: Node, pid: int, f: int) -> float:
	var ps = _gm.player(pid)
	var total := 0.0
	var spent := 0.0
	for ridx in (ps.wings as Array).size():
		var w = ps.wings[ridx]
		var price: float = float(CampaignCmds.wing_cost(f, w.wing_type))
		spent += price
		var hull_sum := 0.0
		for u in v._units.values():
			if u.owner_peer_id == pid and u.roster_idx == ridx and u.hull > 0.0:
				hull_sum += float(u.hull)
		total += price * hull_sum / float(maxi(1, w.max_craft))
	var avg: float = spent / float(maxi(1, (ps.wings as Array).size()))
	var c = _carrier(v, pid)
	if c != null and c.hull > 0.0:
		total += avg * float(c.hull)
	return total
