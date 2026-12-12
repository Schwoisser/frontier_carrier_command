extends "res://tests/TestBase.gd"

# Faction sim foundation (specs/factions.md §4, work package F0a).
#
#   1. Registry integrity: every rostered role of every faction resolves stats,
#      weapons, ordnance, cost, armory slots, a name and a visual key; a faction
#      whose package is still a stub resolves to the Federation hull.
#   2. The draw seam: one entry point, the visual-key manifest, the sprite
#      fallback chain, a faction placeholder taking over from the blip.
#   3. A hull definition's numbers reach the unit (stat / weapon / hull / cost
#      multipliers, ordnance, cloak reveal).
#   4. Missing roles: the substitution rule, the starting roster, the shop and
#      the purchase gate, an NPC hangar.
#   5. Faction stamping on every spawn path: the local fleet, a co-located
#      battle, match fleets, NPC fleets, hangar wings, props, both sides.
#   6. Save round-trip, and a pre-faction save loading as Federation.
#   7. Every trait hook is called at its site and its return value is used.
#   8. Determinism: an all-Federation game hashes exactly as before factions
#      existed, a stub-faction game plays out identically, a replay agrees.

const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const FactionBase = preload("res://scripts/data/factions/FactionBase.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const SimRand = preload("res://scripts/net/SimRandom.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const BattleSpecScript = preload("res://scripts/net/BattleSpec.gd")
const TacticalScript = preload("res://scripts/ui/TacticalView.gd")
const TacticalScene = preload("res://scenes/TacticalView.tscn")

const SEED: int = 0x5EED_1234
const SECTORS: int = 18

const FED: int = Factions.Id.FEDERATION
const CAT: int = Factions.Id.CAVE_CATS
const LYC: int = Factions.Id.LYCEUM
const LIT: int = Factions.Id.LITANY
# A faction id the registry does not know — only the injected double has it.
const FAKE: int = 99

const HUMAN := 0
const BOT_ALLY := 1_000_001
const BOT_FOE := 1_000_002

const WING_ROLES: Array = [
	"SCOUT", "FIGHTER", "HEAVY_FIGHTER", "BOMBER", "GUNSHIP", "RECON",
	"FRIGATE", "DESTROYER", "CRUISER"]
const NPC_HULLS: Array = ["carrier", "support_carrier", "cruiser", "destroyer", "frigate"]


# A faction double: its own roster, a hull definition with every kind of
# override, and hooks that count their calls and bend their return values.
class FakeFaction extends FactionBase:
	var roles: Array = ["CARRIER", "SCOUT", "FIGHTER", "FRIGATE"]
	var calls: Dictionary = {}
	var last_kind: String = ""
	var out_mul: float = 1.0
	var absorb: bool = false
	var evade_all: bool = false
	var free_shots: bool = false
	var shot_as: String = "keep"
	var dock_mul: float = 1.0
	var draws: bool = false

	func _hit(hook: String) -> void:
		calls[hook] = int(calls.get(hook, 0)) + 1

	func n(hook: String) -> int:
		return int(calls.get(hook, 0))

	func faction_id() -> int:
		return 99

	func roster() -> Array:
		return roles

	func defaults() -> Dictionary:
		return {"stat_mul": {"detect_range": 0.5}}

	func hulls() -> Dictionary:
		return {
			"FIGHTER": {
				"stat_mul": {"speed": 1.5, "detect_range": 2.0},
				"hull_mul": 2.0,
				"cost_mul": 1.5,
				"weapon_mul": {"cannon": {"range": 2.0}},
				"ordnance": [1, 2, 3],
			},
			"CARRIER": {
				"stat_mul": {"speed": 2.0},
				"cloak_reveal_range": 450.0,
				"weapons": {"carrier": "frigate"},
			},
			"CRUISER": {"weapons": "frigate"},
		}

	func on_spawn(_view, u: TUnitScript) -> void:
		_hit("on_spawn")
		u.fstate["spawned"] = true

	func on_weapons(_view, _u: TUnitScript) -> void:
		_hit("on_weapons")

	func on_tick(_view, _dt: float) -> void:
		_hit("on_tick")

	func on_visibility(_view) -> void:
		_hit("on_visibility")

	func outgoing_damage(_view, _attacker: TUnitScript, _w: Dictionary,
			_defender: TUnitScript, dmg: float) -> float:
		_hit("outgoing_damage")
		return dmg * out_mul

	func incoming_damage(_view, _attacker: TUnitScript, _defender: TUnitScript,
			dmg: float, kind: String) -> float:
		_hit("incoming_damage")
		last_kind = kind
		return 0.0 if absorb else dmg

	func target_evasion(_view, _attacker: TUnitScript, _w: Dictionary,
			_defender: TUnitScript, evasion: float) -> float:
		_hit("target_evasion")
		return 100.0 if evade_all else evasion

	func on_kill(_view, _attacker: TUnitScript, _victim: TUnitScript) -> void:
		_hit("on_kill")

	func on_death(_view, _victim: TUnitScript, _attacker: TUnitScript) -> void:
		_hit("on_death")

	func dock_time(_view, _u: TUnitScript, seconds: float) -> float:
		_hit("dock_time")
		return seconds * dock_mul

	func shot_ordnance(_view, _u: TUnitScript, _w: Dictionary, ordnance: String) -> String:
		_hit("shot_ordnance")
		return "none" if free_shots else ordnance

	func shot_kind(_view, _attacker: TUnitScript, _w: Dictionary,
			_target: TUnitScript, kind: String) -> String:
		_hit("shot_kind")
		return kind if shot_as == "keep" else shot_as

	func draw_placeholder(_canvas, _role: String, _pos: Vector2, _facing: float,
			_col: Color, _carrier_class: int) -> bool:
		_hit("draw_placeholder")
		return draws


# Stands in for a view at the draw seam: records what the Federation blip step
# was asked to draw instead of drawing it.
class FakeCanvas extends Node2D:
	var drawn: Array = []

	func _draw_federation_ship(unit_type: String, carrier_class: int, _pos: Vector2,
			_facing: float, _col: Color, _hull: float, variant: String) -> void:
		drawn.append([unit_type, carrier_class, variant])


func _init() -> void:
	super("Factions")


func run() -> void:
	_test_registry()
	_test_visual_keys()
	_test_draw_seam()
	_test_hull_definition()
	_test_substitution_and_starting_roster()
	_test_shop_gating()
	_test_stamping_single_player()
	_test_stamping_battle()
	_test_stamping_match_fleet()
	_test_hangar_gating()
	_test_save_round_trip()
	_test_hooks()
	_test_determinism()
	_cleanup()


# ── Harness ─────────────────────────────────────────────────────────────────

func _fake(roles: Array = []) -> FakeFaction:
	var h := FakeFaction.new()
	if not roles.is_empty():
		h.roles = roles
	FactionHulls.register(FAKE, h)
	return h


func _mount(spec = null) -> Node:
	var v: Node = TacticalScene.instantiate()
	v.set_process(false)
	if spec != null:
		v.begin_battle(spec)
	(Engine.get_main_loop() as SceneTree).root.add_child(v)
	return v


func _unmount(v: Node) -> void:
	(Engine.get_main_loop() as SceneTree).root.remove_child(v)
	v.free()


func _rng() -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = 77
	return rng


func _cleanup() -> void:
	FactionHulls.unregister(FAKE)
	GameManager.local_peer_id = HUMAN
	GameManager.new_campaign(SECTORS, SEED)
	SaveManager.delete_save()


func _first(v: Node, pred: Callable):
	var ids: Array = v._units.keys()
	ids.sort()
	for id: int in ids:
		if pred.call(v._units[id]):
			return v._units[id]
	return null


func _cannon_of(u) -> Dictionary:
	for w: Dictionary in u.weapons:
		if String(w["kind"]) == "cannon":
			return w
	return {}


# compute_state_hash WITHOUT the faction fold, and nothing else different.
#
# The point of the comparison is narrow: for an all-Federation game the faction
# fold must never fire, so the live hash and this one must agree exactly. That
# makes this a mirror, and mirrors drift — so when a field is added to
# compute_state_hash's unit loop it must be added here in the same commit, or
# this test fails for the wrong reason. (It just did, for `craft_idx`.)
#
# The per-hardpoint / charge / ability-window summaries call back into the view's
# own helpers rather than re-deriving the bit layouts here: the field LIST is
# what this mirror is pinning, and three hand-copied bitmasks would drift without
# telling us anything the list does not.
func _legacy_hash(v: Node) -> int:
	var ids: Array = v._units.keys()
	ids.sort()
	var h: int = SimRand.mix([
		v._sim_tick, int(round(v._mission_time * 100.0)), v._next_id, ids.size()])
	for uid: int in ids:
		var u = v._units[uid]
		h = SimRand.mix([
			h, u.id, u.team,
			int(round(u.position.x)), int(round(u.position.y)),
			int(round(u.hull * 1000.0)), int(round(u.facing * 1000.0)),
			int(round(u.insys_jump_remaining * 100.0)),
			int(round(u.insys_jump_cooldown * 100.0)),
			int(u.craft_idx),
			int(u.order), u.target_id, u.strike_target_id, u.ai_state.hash(),
			1 if u.docked else 0,
			int(round(u.dock_timer * 100.0)),
			u.missiles, u.ammo, u.torpedoes, u.kills,
			v._weapon_cd_fold(u),
			v._ability_charge_fold(u),
			v._ability_state_fold(u),
			int(round(u.launch_cooldown * 100.0)),
		])
		if not u.waypoints.is_empty():
			var wp0: Vector2 = u.waypoints[0]
			h = SimRand.mix([
				h, u.waypoints.size(), int(round(wp0.x)), int(round(wp0.y))])
		if not u.stance.is_empty():
			h = SimRand.mix([h, v._fstate_hash(u.stance)])
	h = SimRand.mix([h, v._proj_next_id, v._projectiles.size()])
	for p: Dictionary in v._projectiles:
		var ppos: Vector2 = p["pos"]
		h = SimRand.mix([h, int(p["pid"]), String(p["kind"]).hash(), int(p["target_id"]),
			int(round(ppos.x)), int(round(ppos.y))])
	return h


# ── 1. Registry ─────────────────────────────────────────────────────────────

func _test_registry() -> void:
	ok("Federation units carry no hook handler", FactionHulls.traits(FED) == null)
	ok("an unknown faction resolves to the Federation handler",
		FactionHulls.handler(1234) == FactionHulls.handler(FED))
	ok("an unknown faction has no hooks", FactionHulls.traits(1234) == null)
	for f: int in Factions.COUNT:
		var tag: String = Factions.tag(f)
		eq("%s handler reports its own id" % tag, FactionHulls.handler(f).faction_id(), f)
		if f != FED:
			ok("%s units carry its handler" % tag,
				FactionHulls.traits(f) == FactionHulls.handler(f))
		for role_v in Factions.roles(f):
			var role: String = String(role_v)
			var label: String = "%s %s" % [tag, role]
			ok("%s is rostered" % label, FactionHulls.has_role(f, role))
			ok("%s has a name" % label, Factions.hull_name(f, role) != "")
			ok("%s hull multiplier is positive" % label, FactionHulls.hull_mul(f, role) > 0.0)
			ok("%s cost is positive" % label, FactionHulls.cost(f, role, 100) > 0)
			ok("%s has a visual key" % label,
				ShipVisuals.roster_keys().has(ShipVisuals.visual_key(f, role, 1)))
			if role == "CARRIER":
				ok("%s has weapons" % label,
					not FactionHulls.weapons(f, "PLAYER_CARRIER").is_empty())
				ok("%s speed resolves" % label,
					FactionHulls.stat(f, "CARRIER", "speed", 28.0) > 0.0)
				continue
			var line: Array = FactionHulls.wing_stats(f, role, TacticalScript.WING_STATS[role])
			eq("%s stat line is complete" % label, line.size(), 7)
			ok("%s speed is positive" % label, float(line[0]) > 0.0)
			ok("%s has weapons" % label, not FactionHulls.weapons(f, role).is_empty())
			eq("%s ordnance has three pools" % label, FactionHulls.ordnance(f, role).size(), 3)
			var wtype: int = int(WingData.WingType[role])
			ok("%s is on sale" % label, CampaignCmds.wing_cost(f, wtype) > 0)
			ok("%s is in the shop list" % label, CampaignCmds.shop_wing_types(f).has(wtype))
		# NPC hulls of the faction's side (garrisons, mission fleets).
		for hull_v in NPC_HULLS:
			var hull: String = String(hull_v)
			eq("%s NPC %s stat line is complete" % [tag, hull],
				FactionHulls.npc_stats(f, hull, TacticalScript.ENEMY_STATS[hull]).size(), 8)
			ok("%s NPC %s has weapons" % [tag, hull],
				not FactionHulls.weapons(f, hull).is_empty())

	# A package that is still a stub is the Federation hull, number for number.
	for f: int in Factions.COUNT:
		if not FactionHulls.handler(f).hulls().is_empty() \
				or not FactionHulls.handler(f).defaults().is_empty():
			continue
		for role_v in WING_ROLES:
			var role: String = String(role_v)
			eq("stub %d %s stats are the Federation's" % [f, role],
				FactionHulls.wing_stats(f, role, TacticalScript.WING_STATS[role]),
				TacticalScript.WING_STATS[role])
			eq("stub %d %s weapons are the Federation's" % [f, role],
				FactionHulls.weapons(f, role), Weapons.WEAPONS_TABLE.get(role, []))
			eq("stub %d %s ordnance is the Federation's" % [f, role],
				FactionHulls.ordnance(f, role), Weapons.WING_ORDNANCE.get(role, [0, 0, 0]))
			eq("stub %d %s slots are the Federation's" % [f, role],
				FactionHulls.slot_classes(f, role), Weapons.WING_SLOT_CLASS.get(role, []))
			eq("stub %d %s cost is the Federation's" % [f, role],
				FactionHulls.cost(f, role, 137), 137)
			approx("stub %d %s hull is the Federation's" % [f, role],
				FactionHulls.hull_mul(f, role), 1.0)

	# The Federation shop is exactly today's price table.
	for wtype: int in CampaignCmds.WING_COSTS:
		eq("Federation price of wing type %d" % wtype,
			CampaignCmds.wing_cost(FED, wtype), int(CampaignCmds.WING_COSTS[wtype]))
	eq("Federation shop offers every priced wing",
		CampaignCmds.shop_wing_types(FED).size(), CampaignCmds.WING_COSTS.size())


# ── 2. Visual keys and the draw seam ────────────────────────────────────────

func _test_visual_keys() -> void:
	var roster: Array = ShipVisuals.roster_keys()
	var variants: Array = ShipVisuals.variant_keys()
	eq("one roster key per rostered hull", roster.size(), 35)
	eq("variant keys", variants.size(), 21)
	var seen: Dictionary = {}
	for key in roster + variants:
		seen[key] = true
	eq("no key is listed twice", seen.size(), roster.size() + variants.size())

	eq("wing key", ShipVisuals.visual_key(CAT, "HEAVY_FIGHTER", 1), "cave_cats/heavy_fighter")
	eq("NPC hull key", ShipVisuals.visual_key(LIT, "support_carrier", 1), "litany/support_carrier")
	eq("escort carrier key", ShipVisuals.visual_key(LYC, "CARRIER", 0), "lyceum/carrier_escort")
	eq("fleet carrier key", ShipVisuals.visual_key(FED, "CARRIER", 1), "federation/carrier")
	eq("super carrier key", ShipVisuals.visual_key(FED, "CARRIER", 2), "federation/carrier_super")
	eq("unknown faction keys as the Federation",
		ShipVisuals.visual_key(1234, "FIGHTER", 1), "federation/fighter")
	eq("texture path", ShipVisuals.texture_path("cave_cats/fighter"),
		"res://assets/sprites/ships/cave_cats/fighter.png")

	eq("a rostered hull has only its own key",
		ShipVisuals.key_chain(CAT, "FIGHTER", 1), ["cave_cats/fighter"])
	eq("carrier class falls back to the faction carrier",
		ShipVisuals.key_chain(CAT, "CARRIER", 2), ["cave_cats/carrier_super", "cave_cats/carrier"])
	eq("support carrier falls back to the faction carrier",
		ShipVisuals.key_chain(LIT, "support_carrier", 1),
		["litany/support_carrier", "litany/carrier"])
	eq("transport falls back to the Federation's",
		ShipVisuals.key_chain(LYC, "transport", 1), ["lyceum/transport", "federation/transport"])
	eq("the Federation transport has no further fallback",
		ShipVisuals.key_chain(FED, "station", 1), ["federation/station"])
	for key in roster + variants:
		ok("%s is under the sprite directory" % key,
			ShipVisuals.texture_path(String(key)).begins_with(ShipVisuals.SPRITE_DIR))


func _test_draw_seam() -> void:
	var canvas := FakeCanvas.new()
	# A hull with no sprite file ends at the Federation blip, with the hull key
	# passed through, unless its faction package draws a placeholder for it
	# (each package's own suite covers its placeholders). Hulls with a sprite
	# never reach the blip; TestShipSprites covers them (drawing one needs a
	# live _draw, so it is not drawn here).
	for f: int in Factions.COUNT:
		if FactionHulls.traits(f) != null:
			continue
		for role_v in Factions.roles(f):
			if not ShipVisuals.sprite_entry(f, String(role_v), 2).is_empty():
				continue
			canvas.drawn.clear()
			ShipVisuals.draw_ship(canvas, f, String(role_v), 2, Vector2.ZERO, 0.0, Color.WHITE)
			eq("%s %s draws one Federation blip" % [Factions.tag(f), role_v],
				canvas.drawn, [[String(role_v), 2, ""]])
	canvas.drawn.clear()
	ShipVisuals.draw_ship(canvas, FED, "transport", 1, Vector2.ZERO, 0.0, Color.WHITE, 0.5, "decoy")
	eq("the variant reaches the blip", canvas.drawn, [["transport", 1, "decoy"]])

	# A placeholder sits between the sprite and the blip, so ask with a hull
	# that has no sprite anywhere in its chain.
	var h := _fake()
	canvas.drawn.clear()
	ShipVisuals.draw_ship(canvas, FAKE, "transport", 1, Vector2.ZERO, 0.0, Color.WHITE)
	eq("a faction is asked for a placeholder", h.n("draw_placeholder"), 1)
	eq("a declined placeholder falls back to the blip", canvas.drawn.size(), 1)
	h.draws = true
	canvas.drawn.clear()
	ShipVisuals.draw_ship(canvas, FAKE, "transport", 1, Vector2.ZERO, 0.0, Color.WHITE)
	eq("a drawn placeholder replaces the blip", canvas.drawn.size(), 0)
	FactionHulls.unregister(FAKE)
	canvas.free()

	ok("a delivered sprite is found",
		ShipVisuals.texture_for(CAT, "FIGHTER", 1) != null)
	ok("no sprite is found for a hull without a file",
		ShipVisuals.texture_for(CAT, "station", 1) == null)


# ── 3. Hull definition ──────────────────────────────────────────────────────

func _test_hull_definition() -> void:
	_fake()
	var fed_line: Array = TacticalScript.WING_STATS["FIGHTER"]
	var line: Array = FactionHulls.wing_stats(FAKE, "FIGHTER", fed_line)
	approx("stat_mul scales the field", float(line[0]), float(fed_line[0]) * 1.5)
	approx("defaults and the role multiply together", float(line[6]), float(fed_line[6]) * 1.0)
	approx("an untouched field is unchanged", float(line[1]), float(fed_line[1]))
	ok("the Federation line itself is not mutated",
		float(TacticalScript.WING_STATS["FIGHTER"][0]) == float(fed_line[0]))
	var scout: Array = FactionHulls.wing_stats(FAKE, "SCOUT", TacticalScript.WING_STATS["SCOUT"])
	approx("defaults reach a role with no definition of its own",
		float(scout[6]), float(TacticalScript.WING_STATS["SCOUT"][6]) * 0.5)
	approx("hull_mul", FactionHulls.hull_mul(FAKE, "FIGHTER"), 2.0)
	eq("cost_mul rounds", FactionHulls.cost(FAKE, "FIGHTER", 101), 152)
	eq("ordnance override", FactionHulls.ordnance(FAKE, "FIGHTER"), [1, 2, 3])
	approx("cloak_reveal_range", FactionHulls.cloak_reveal_range(FAKE, "CARRIER"), 450.0)
	approx("no reveal range by default", FactionHulls.cloak_reveal_range(FAKE, "FIGHTER"), 0.0)

	var fed_rows: Array = Weapons.WEAPONS_TABLE["FIGHTER"]
	var rows: Array = FactionHulls.weapons(FAKE, "FIGHTER")
	eq("weapon_mul keeps the hardpoint count", rows.size(), fed_rows.size())
	for i in rows.size():
		var mul: float = 2.0 if String(fed_rows[i]["kind"]) == "cannon" else 1.0
		approx("weapon_mul scales hardpoint %d by kind" % i,
			float(rows[i]["range"]), float(fed_rows[i]["range"]) * mul)
	eq("a borrowed list (String) replaces every table of the role",
		FactionHulls.weapons(FAKE, "CRUISER"), Weapons.WEAPONS_TABLE["frigate"])
	eq("a per-table list (Dictionary) replaces the named table",
		FactionHulls.weapons(FAKE, "carrier"), Weapons.WEAPONS_TABLE["frigate"])
	eq("…and leaves the role's other tables alone",
		FactionHulls.weapons(FAKE, "PLAYER_CARRIER"), Weapons.WEAPONS_TABLE["PLAYER_CARRIER"])
	FactionHulls.unregister(FAKE)
	eq("an unregistered faction is the Federation again",
		FactionHulls.wing_stats(FAKE, "FIGHTER", fed_line), fed_line)


# ── 4. Missing roles ────────────────────────────────────────────────────────

func _test_substitution_and_starting_roster() -> void:
	for role_v in WING_ROLES:
		eq("the Federation fields %s itself" % role_v,
			FactionHulls.substitute_role(FED, String(role_v)), String(role_v))
	eq("no gunship → heavy fighter", FactionHulls.substitute_role(CAT, "GUNSHIP"), "HEAVY_FIGHTER")
	eq("no recon → scout", FactionHulls.substitute_role(LIT, "RECON"), "SCOUT")
	eq("no bomber → heavy fighter", FactionHulls.substitute_role(LYC, "BOMBER"), "HEAVY_FIGHTER")

	_fake(["CARRIER", "SCOUT", "FRIGATE"])
	eq("the chain is walked to the first rostered role",
		FactionHulls.substitute_role(FAKE, "BOMBER"), "SCOUT")
	eq("a capital is never substituted", FactionHulls.substitute_role(FAKE, "CRUISER"), "")
	_fake(["CARRIER", "FRIGATE"])
	eq("no substitute → the slot is skipped", FactionHulls.substitute_role(FAKE, "FIGHTER"), "")
	eq("a faction with no small craft starts with none", GameManager.starting_loadout(FAKE), [])
	FactionHulls.unregister(FAKE)

	eq("the Federation starting roster is unchanged",
		GameManager.starting_loadout(FED), GameManager.STARTING_LOADOUT)
	for f: int in Factions.COUNT:
		var wings: Array = GameManager._build_starting_wings(SEED, f)
		eq("%s starts with a full roster" % Factions.tag(f),
			wings.size(), GameManager.STARTING_LOADOUT.size())
		for w: WingData in wings:
			eq("%s starting wing is stamped" % Factions.tag(f), w.faction, f)
			ok("%s starts only with hulls it rosters (%s)" % [Factions.tag(f), w.role_key()],
				Factions.has_role(f, w.role_key()))
			eq("%s wing shows its faction's hull name" % Factions.tag(f),
				w.type_label(), Factions.hull_name(f, w.role_key()))
	var lyc_types: Array = GameManager.starting_loadout(LYC)
	ok("Lyceum starts without a bomber", not lyc_types.has(WingData.WingType.BOMBER))
	eq("…and with a second heavy fighter instead",
		lyc_types.count(WingData.WingType.HEAVY_FIGHTER), 2)
	for w: WingData in GameManager.generate_skirmish_roster(SEED, 1, LYC):
		eq("skirmish roster wing is stamped", w.faction, LYC)
		ok("skirmish roster holds only rostered hulls", Factions.has_role(LYC, w.role_key()))


func _test_shop_gating() -> void:
	ok("Cave Cats shop has no gunship",
		not CampaignCmds.shop_wing_types(CAT).has(WingData.WingType.GUNSHIP))
	ok("Cave Cats shop has no recon",
		not CampaignCmds.shop_wing_types(CAT).has(WingData.WingType.RECON))
	ok("Lyceum shop has no bomber",
		not CampaignCmds.shop_wing_types(LYC).has(WingData.WingType.BOMBER))
	eq("an unrostered hull has no price", CampaignCmds.wing_cost(LYC, WingData.WingType.BOMBER), -1)

	_fake()
	var offered: Array = CampaignCmds.shop_wing_types(FAKE)
	for wtype: int in offered:
		ok("the shop offers only rostered hulls (%d)" % wtype,
			FactionHulls.has_role(FAKE, CampaignCmds.wing_type_key(wtype)))
	ok("the shop offers the rostered fighter", offered.has(WingData.WingType.FIGHTER))
	ok("the shop hides the missing bomber", not offered.has(WingData.WingType.BOMBER))
	eq("the shop price carries the hull's cost multiplier",
		CampaignCmds.wing_cost(FAKE, WingData.WingType.FIGHTER),
		int(round(float(CampaignCmds.WING_COSTS[WingData.WingType.FIGHTER]) * 1.5)))

	# The purchase gate — the shop UI and any bot go through buy_wing.
	GameManager.new_campaign(SECTORS, SEED, FAKE, FED)
	GameManager.wings.clear()
	GameManager.deployed_wing_indices.clear()
	GameManager.reserve_wing_indices.clear()
	GameManager.score = 100000
	ok("a hull the faction lacks cannot be bought",
		not CampaignCmds.buy_wing(GameManager, WingData.WingType.BOMBER, 1))
	eq("…and costs nothing", GameManager.score, 100000)
	eq("…and adds no wing", GameManager.wings.size(), 0)
	ok("a rostered hull can be bought",
		CampaignCmds.buy_wing(GameManager, WingData.WingType.FIGHTER, 1))
	eq("the bought wing flies the buyer's faction", (GameManager.wings[0] as WingData).faction, FAKE)
	eq("the buyer pays the faction price", GameManager.score,
		100000 - CampaignCmds.wing_cost(FAKE, WingData.WingType.FIGHTER))
	var bought: WingData = GameManager.wings[0]
	bought.craft_count = bought.max_craft - 2
	eq("refill is priced per craft with the hull's cost multiplier",
		CampaignCmds.refit_cost(bought, CampaignCmds.REFIT_REFILL),
		int(round(float(CampaignCmds.COST_REFILL_PER_CRAFT) * 1.5)) * 2)
	FactionHulls.unregister(FAKE)

	GameManager.new_campaign(SECTORS, SEED, LYC, FED)
	GameManager.wings.clear()
	GameManager.deployed_wing_indices.clear()
	GameManager.reserve_wing_indices.clear()
	GameManager.score = 100000
	ok("Lyceum cannot buy a bomber",
		not CampaignCmds.buy_wing(GameManager, WingData.WingType.BOMBER, 1))
	ok("Lyceum can buy a fighter",
		CampaignCmds.buy_wing(GameManager, WingData.WingType.FIGHTER, 1))
	eq("a Lyceum fighter is charged the Lyceum price",
		GameManager.score, 100000 - CampaignCmds.wing_cost(LYC, WingData.WingType.FIGHTER))


# ── 5. Stamping ─────────────────────────────────────────────────────────────

func _test_stamping_single_player() -> void:
	GameManager.local_peer_id = HUMAN
	GameManager.new_campaign(SECTORS, SEED, CAT, LIT)
	var v := _mount()
	var carrier = v._units[v._carrier_id]
	eq("the local carrier flies the local faction", int(carrier.faction), CAT)
	ok("…and carries its handler", carrier.traits == FactionHulls.handler(CAT))
	var wings := 0
	for u in v._units.values():
		eq("unit %d (%s) of team %d is stamped with its side's faction" % [
			u.id, u.unit_type, u.team], int(u.faction), CAT if u.team == 0 else LIT)
		if u.is_wing and not u.ai_controlled:
			wings += 1
			eq("a wing craft flies its WingData's faction",
				int(u.faction), v._wing_data_for(u).faction)
	ok("the local fleet has wing craft", wings > 0)

	var foe = v._new_enemy("carrier", Vector2(4000.0, 3000.0), _rng())
	eq("an NPC enemy flies the enemy side's faction", int(foe.faction), LIT)
	ok("…and carries its handler", foe.traits == FactionHulls.handler(LIT))
	var hangar := 0
	for u in v._units.values():
		if u.is_wing and u.parent_id == foe.id:
			hangar += 1
			eq("a hangar wing flies its carrier's faction", int(u.faction), LIT)
	ok("the enemy carrier has hangar wings", hangar > 0)
	var ally = v._new_npc_friendly("cruiser", Vector2(2000.0, 3000.0), _rng())
	eq("an allied NPC capital flies the friendly side's faction", int(ally.faction), CAT)

	# Looks follow the faction; the Federation keeps the role key it always showed.
	var craft = _first(v, func(u): return u.is_wing and not u.ai_controlled)
	eq("a faction hull is labelled with its own name", v._hull_label(craft),
		Factions.hull_name(CAT, craft.unit_type).to_upper())
	eq("an NPC hull is labelled with its faction's name", v._hull_label(foe),
		Factions.hull_name(LIT, "CARRIER").to_upper())
	v._update_visibility()
	for id: int in v._last_known_for(0):
		eq("a last-known contact remembers its faction",
			int(v._last_known_for(0)[id].get("faction", -1)), int(v._units[id].faction))
	_unmount(v)

	GameManager.new_campaign(SECTORS, SEED)
	v = _mount()
	for u in v._units.values():
		eq("an all-Federation unit is Federation", int(u.faction), FED)
		ok("…with no handler", u.traits == null)
	craft = _first(v, func(u): return u.is_wing and not u.ai_controlled)
	eq("a Federation hull keeps its role key as label", v._hull_label(craft),
		String(craft.unit_type).to_upper())
	_unmount(v)


func _battle_seats() -> Array:
	return [
		{"peer_id": HUMAN,    "side": 0, "is_bot": false, "name": "HUMAN", "faction": LYC},
		{"peer_id": BOT_ALLY, "side": 0, "is_bot": true,  "name": "ALLY",  "faction": CAT},
		{"peer_id": BOT_FOE,  "side": 1, "is_bot": true,  "name": "FOE",   "faction": LIT},
	]


func _test_stamping_battle() -> void:
	GameManager.local_peer_id = HUMAN
	GameManager.start_multi_commander_campaign(SECTORS, 4242, _battle_seats())
	var here: Array = []
	for seat: Dictionary in _battle_seats():
		here.append(GameManager.player(int(seat["peer_id"])))
	var spec = StrategicConductor._spec_for(0, here)
	ok("a battle spec is built", spec != null)
	if spec == null:
		return
	for i in spec.commanders.size():
		eq("commander spec %d carries its faction" % i,
			int(spec.commanders[i].faction), int(_battle_seats()[i]["faction"]))
	eq("the friendly NPC fleet spec carries side 0's faction",
		int(spec.npc_fleets[0].faction), WarStateManager.side_faction(0))
	eq("the enemy NPC fleet spec carries side 1's faction",
		int(spec.npc_fleets[1].faction), WarStateManager.side_faction(1))
	eq("side 1 flies its commander's faction", WarStateManager.side_faction(1), LIT)

	var v := _mount(spec)
	for seat: Dictionary in _battle_seats():
		var pid: int = int(seat["peer_id"])
		var want: int = int(seat["faction"])
		ok("commander %d has a carrier" % pid, v._carrier_ids.has(pid))
		if not v._carrier_ids.has(pid):
			continue
		eq("commander %d's carrier flies its faction" % pid,
			int(v._units[v._carrier_ids[pid]].faction), want)
		var craft := 0
		for u in v._units.values():
			if u.is_wing and not u.ai_controlled and u.owner_peer_id == pid:
				craft += 1
				eq("commander %d's wing craft flies its faction" % pid, int(u.faction), want)
		ok("commander %d has wing craft" % pid, craft > 0)
	_unmount(v)


func _test_stamping_match_fleet() -> void:
	# Skirmish rosters: the peer's faction when the lobby entry carries one,
	# the Federation when it does not.
	GameManager.local_peer_id = 1
	GameManager.new_campaign(SECTORS, SEED)
	GameManager.init_skirmish_players(SEED, [
		{"peer_id": 1, "team": 0, "name": "HOST", "faction": CAT},
		{"peer_id": 2, "team": 1, "name": "JOINER"},
	])
	eq("a roster entry's faction reaches the PlayerState", GameManager.player(1).faction, CAT)
	eq("an entry without one is Federation", GameManager.player(2).faction, FED)
	for w: WingData in GameManager.player(1).wings:
		eq("the peer's wings are stamped", w.faction, CAT)

	# The match spawn path itself, on both sides.
	GameManager.local_peer_id = HUMAN
	var v := _mount()
	for entry in [[1, 0, CAT], [2, 1, FED]]:
		var pid: int = entry[0]
		var ps: PlayerState = GameManager.player(pid)
		var carrier = v._spawn_match_carrier(pid, int(entry[1]), ps)
		eq("match carrier of peer %d flies its faction" % pid, int(carrier.faction), int(entry[2]))
		eq("…on its own side", int(carrier.team), int(entry[1]))
		var before: Dictionary = v._units.duplicate()
		v._spawn_match_wings(pid, int(entry[1]), ps, carrier)
		var craft := 0
		for id: int in v._units:
			if not before.has(id):
				craft += 1
				eq("match wing craft of peer %d flies its faction" % pid,
					int(v._units[id].faction), int(entry[2]))
		ok("peer %d has wing craft" % pid, craft > 0)
	_unmount(v)
	GameManager.players.erase(1)
	GameManager.players.erase(2)


func _test_hangar_gating() -> void:
	# FAKE rosters FIGHTER but neither HEAVY_FIGHTER nor BOMBER: both are flown
	# by their substitute, so the hangar keeps its wing count.
	_fake()
	GameManager.local_peer_id = HUMAN
	GameManager.new_campaign(SECTORS, SEED, FED, FAKE)
	var v := _mount()
	var foe = v._new_enemy("carrier", Vector2(4000.0, 3000.0), _rng())
	var types: Dictionary = {}
	var wing_ids: Dictionary = {}
	for u in v._units.values():
		if u.is_wing and u.parent_id == foe.id:
			types[u.unit_type] = true
			wing_ids[u.wing_idx] = true
			eq("a substituted hangar wing is stamped", int(u.faction), FAKE)
	eq("the hangar launches only rostered hulls", types.keys(), ["FIGHTER"])
	var want_wings := 0
	for entry in TacticalScript.ENEMY_HANGAR_COMPOSITION["carrier"]:
		want_wings += int(entry[1])
	eq("every hangar slot is filled by a substitute", wing_ids.size(), want_wings)
	_unmount(v)

	# No small craft at all: the hangar stays empty, the carrier still spawns.
	_fake(["CARRIER", "FRIGATE"])
	GameManager.new_campaign(SECTORS, SEED, FED, FAKE)
	v = _mount()
	foe = v._new_enemy("carrier", Vector2(4000.0, 3000.0), _rng())
	var hangar := 0
	for u in v._units.values():
		if u.is_wing and u.parent_id == foe.id:
			hangar += 1
	eq("a faction with no small craft launches none", hangar, 0)
	ok("its carrier still spawns", foe != null and foe.hull > 0.0)
	_unmount(v)
	FactionHulls.unregister(FAKE)


# ── 6. Save ─────────────────────────────────────────────────────────────────

func _test_save_round_trip() -> void:
	GameManager.local_peer_id = HUMAN
	GameManager.start_multi_commander_campaign(SECTORS, 4242, _battle_seats())
	eq("the local commander's faction is set", GameManager.faction, LYC)
	SaveManager.save_game()
	ok("a save was written", SaveManager.has_save())

	GameManager.new_campaign(SECTORS, SEED)
	ok("the save loads", SaveManager.load_game())
	eq("local faction survives", GameManager.faction, LYC)
	eq("side factions survive",
		[WarStateManager.side_faction(0), WarStateManager.side_faction(1)], [LYC, LIT])
	ok("the local roster survives", not GameManager.wings.is_empty())
	for w: WingData in GameManager.wings:
		eq("a local wing's faction survives", w.faction, LYC)
	for seat: Dictionary in _battle_seats():
		var pid: int = int(seat["peer_id"])
		ok("commander %d survives" % pid, GameManager.players.has(pid))
		if not GameManager.players.has(pid):
			continue
		eq("commander %d's faction survives" % pid,
			GameManager.player(pid).faction, int(seat["faction"]))
		for w: WingData in GameManager.player(pid).wings:
			eq("commander %d's wing faction survives" % pid, w.faction, int(seat["faction"]))

	# A save from before factions: no faction key anywhere → everyone Federation.
	var file := FileAccess.open(SaveManager.save_path, FileAccess.READ)
	var data: Dictionary = JSON.parse_string(file.get_as_text())
	file.close()
	eq("the save is the current version", int(data["version"]), SaveManager.SAVE_VERSION)
	data["version"] = 11
	(data["game"] as Dictionary).erase("faction")
	(data["war"] as Dictionary).erase("side_factions")
	for wd in data["game"]["wings"]:
		(wd as Dictionary).erase("faction")
	for cd in data["commanders"]:
		(cd as Dictionary).erase("faction")
		for wd in cd["wings"]:
			(wd as Dictionary).erase("faction")
	file = FileAccess.open(SaveManager.save_path, FileAccess.WRITE)
	file.store_string(JSON.stringify(data))
	file.close()

	ok("a pre-faction save loads", SaveManager.load_game())
	eq("old save: local faction is Federation", GameManager.faction, FED)
	eq("old save: both sides are Federation",
		[WarStateManager.side_faction(0), WarStateManager.side_faction(1)], [FED, FED])
	for w: WingData in GameManager.wings:
		eq("old save: local wings are Federation", w.faction, FED)
	for pid in GameManager.players:
		eq("old save: commander %d is Federation" % pid, GameManager.player(pid).faction, FED)
		for w: WingData in GameManager.player(pid).wings:
			eq("old save: commander wings are Federation", w.faction, FED)

	# An id the registry does not know never reaches a unit.
	eq("an unknown saved faction loads as Federation", SaveManager._des_faction(42), FED)
	eq("a known saved faction loads as itself", SaveManager._des_faction(LIT), LIT)
	SaveManager.delete_save()
	GameManager.players.clear()


# ── 7. Hooks ────────────────────────────────────────────────────────────────

func _test_hooks() -> void:
	var h := _fake()
	GameManager.local_peer_id = HUMAN
	GameManager.new_campaign(SECTORS, SEED, FAKE, FED)
	var v := _mount()
	var fake_units := 0
	for u in v._units.values():
		if u.traits == h:
			fake_units += 1
			ok("on_spawn ran for unit %d" % u.id, bool(u.fstate.get("spawned", false)))
	ok("the fake faction has units", fake_units > 1)
	eq("on_spawn ran once per unit", h.n("on_spawn"), fake_units)
	ok("on_weapons ran for every unit", h.n("on_weapons") >= fake_units)
	eq("the faction is registered for ticks", v._active_factions, [FAKE])

	# Hull-definition numbers on the spawned units.
	var carrier = v._units[v._carrier_id]
	var fighter = _first(v, func(u): return u.traits == h and u.unit_type == "FIGHTER")
	ok("a fake fighter spawned", fighter != null)
	if fighter == null:
		_unmount(v)
		FactionHulls.unregister(FAKE)
		return
	var fed_line: Array = TacticalScript.WING_STATS["FIGHTER"]
	approx("unit speed carries stat_mul", fighter.speed, float(fed_line[0]) * 1.5)
	approx("unit detect range carries defaults × role", fighter.detect_range, float(fed_line[6]))
	approx("hull_mul halves incoming damage", fighter.hull_damage_mul, 0.5)
	eq("unit ordnance carries the override",
		[fighter.max_missiles, fighter.max_ammo, fighter.max_torpedoes], [1, 2, 3])
	var cannon: Dictionary = _cannon_of(fighter)
	var fed_cannon_range: float = 0.0
	for row: Dictionary in Weapons.WEAPONS_TABLE["FIGHTER"]:
		if String(row["kind"]) == "cannon":
			fed_cannon_range = float(row["range"])
			break
	ok("the fake fighter has a cannon", not cannon.is_empty())
	approx("unit cannon range carries weapon_mul (stock variant)",
		float(cannon["range"]), fed_cannon_range * 2.0, fed_cannon_range * 0.6)
	approx("carrier speed carries stat_mul", carrier.speed, 56.0)
	approx("carrier detect range carries the defaults", carrier.detect_range, 100.0)
	approx("carrier reveals cloaks", carrier.cloak_reveal_range, 450.0)
	var revealers := 0
	for u in v._units.values():
		if u.cloak_reveal_range > 0.0:
			revealers += 1
			eq("only the carrier role reveals (%s)" % u.unit_type,
				FactionHulls.role_of(u.unit_type), "CARRIER")
	ok("the carrier is a revealer", revealers >= 1)
	eq("the reveal pass counts every revealing hull", v._cloak_revealers, revealers)

	# on_tick / on_visibility — once per sim step.
	var ticks: int = h.n("on_tick")
	var vis: int = h.n("on_visibility")
	v.sim_step_once()
	eq("on_tick runs once per step", h.n("on_tick"), ticks + 1)
	eq("on_visibility runs once per step", h.n("on_visibility"), vis + 1)

	# A Federation enemy to shoot at and be shot by.
	var foe = v._new_enemy("cruiser", fighter.position + Vector2(60.0, 0.0), _rng())
	ok("the enemy has no handler", foe.traits == null)
	fighter.docked = false

	# outgoing_damage — the return value is the damage dealt.
	var key: int = SimRand.mix([1, 2, 3])
	var base_dmg: float = v._roll_damage(fighter, cannon, foe, key)
	h.out_mul = 3.0
	approx("outgoing_damage scales the roll", v._roll_damage(fighter, cannon, foe, key),
		base_dmg * 3.0, 0.0001)
	h.out_mul = 1.0
	var calls: int = h.n("outgoing_damage")
	v._roll_damage(foe, _cannon_of(foe), fighter, key)
	eq("a Federation attacker never reaches the hook", h.n("outgoing_damage"), calls)

	# incoming_damage — after the hull multiplier, with the weapon kind.
	fighter.hull = 1.0
	v._apply_damage(foe, fighter, 0.2)
	approx("a hit lands through hull_mul", fighter.hull, 0.9, 0.0001)
	eq("a default hit is a cannon hit", h.last_kind, "cannon")
	v._apply_damage(foe, fighter, 0.2, "torpedo")
	eq("the weapon kind reaches the hook", h.last_kind, "torpedo")
	h.absorb = true
	var hull_before: float = fighter.hull
	v._apply_damage(foe, fighter, 0.2)
	approx("an absorbed hit does no damage", fighter.hull, hull_before, 0.0001)
	h.absorb = false

	# dock_time.
	var fed_dock: float = TacticalScript.REARM_TIME + 0.5 * TacticalScript.REPAIR_TIME_SCALE
	approx("a Federation craft docks for the base time", v._dock_time(foe, 0.5), fed_dock)
	h.dock_mul = 0.5
	approx("dock_time changes the time docked", v._dock_time(fighter, 0.5), fed_dock * 0.5)
	h.dock_mul = 1.0

	# shot_ordnance — a weapon that stops drawing from its pool.
	var gun: Dictionary = {}
	for w: Dictionary in fighter.weapons:
		if String(w.get("ordnance", "none")) == "ammo":
			gun = w
	ok("the fake fighter has an ammo-fed weapon", not gun.is_empty())
	if not gun.is_empty():
		fighter.ammo = 0
		ok("an empty pool blocks the shot", not v._weapon_can_fire(fighter, gun))
		h.free_shots = true
		ok("a free weapon fires from an empty pool", v._weapon_can_fire(fighter, gun))
		fighter.ammo = 2
		v._fire_weapon(fighter, gun, foe)
		eq("a free weapon draws no ammo", fighter.ammo, 2)
		h.free_shots = false
		v._fire_weapon(fighter, gun, foe)
		eq("a normal shot draws one", fighter.ammo, 1)

	# shot_kind / target_evasion — reroute a hitscan cannon.
	fighter.ammo = 50
	foe.hull = 1.0
	var evasions: int = h.n("target_evasion")
	h.evade_all = true
	v._fire_weapon(fighter, cannon, foe)
	eq("a hitscan shot asks for the target's evasion", h.n("target_evasion"), evasions + 1)
	approx("a fully evaded shot misses", foe.hull, 1.0, 0.0001)
	h.evade_all = false
	var projectiles: int = v._projectiles.size()
	h.shot_as = "missile"
	v._fire_weapon(fighter, cannon, foe)
	eq("a cannon rerouted to a projectile spawns one", v._projectiles.size(), projectiles + 1)
	eq("…of the returned kind", String(v._projectiles[v._projectiles.size() - 1]["kind"]), "missile")
	h.shot_as = ""
	var tracers: int = v._tracers.size()
	projectiles = v._projectiles.size()
	evasions = h.n("target_evasion")
	cannon["cd"] = 0.0
	v._fire_weapon(fighter, cannon, foe)
	eq("a shot the faction resolved spawns no projectile", v._projectiles.size(), projectiles)
	eq("…and no tracer", v._tracers.size(), tracers)
	eq("…and rolls no hit", h.n("target_evasion"), evasions)
	ok("…but still spends the cooldown", float(cannon["cd"]) > 0.0)
	h.shot_as = "keep"

	# Cloak reveal — a cloaked enemy next to a revealing hull is held decloaked.
	var ghost = v._new_enemy("frigate", carrier.position + Vector2(60.0, 0.0), _rng())
	ghost.cloak_until = v._mission_time + 100.0
	ghost.cloak_decloak_until = 0.0
	var armed: int = v._cloak_revealers
	v._cloak_revealers = 0
	v._update_visibility()
	ok("without a revealer a cloaked enemy stays hidden", not v._vis_set_for(0).has(ghost.id))
	v._cloak_revealers = armed
	v._update_visibility()
	ok("a revealing hull in range exposes it", v._vis_set_for(0).has(ghost.id))
	ghost.position = carrier.position + Vector2(5000.0, 0.0)
	ghost.cloak_decloak_until = 0.0
	v._update_visibility()
	ok("out of reveal range it stays cloaked", ghost.cloak_decloak_until <= v._mission_time)

	# Trait state is desync-checked.
	var h0: int = v.compute_state_hash()
	fighter.fstate["pounce"] = 1.5
	var h1: int = v.compute_state_hash()
	ok("trait state changes the state hash", h1 != h0)
	fighter.fstate["pounce"] = 2.5
	ok("a trait value changes the state hash", v.compute_state_hash() != h1)
	fighter.fstate.erase("pounce")
	eq("the hash is a pure function of the state", v.compute_state_hash(), h0)

	# on_kill / on_death.
	var kills: int = h.n("on_kill")
	foe.hull = 0.01
	v._apply_damage(fighter, foe, 5.0)
	eq("on_kill runs for the killer's faction", h.n("on_kill"), kills + 1)
	eq("on_death is not called for a Federation victim", h.n("on_death"), 0)
	var foe2 = v._new_enemy("cruiser", fighter.position + Vector2(60.0, 0.0), _rng())
	fighter.hull = 0.01
	v._apply_damage(foe2, fighter, 5.0)
	eq("on_death runs for the victim's faction", h.n("on_death"), 1)
	eq("on_kill is not called for a Federation killer", h.n("on_kill"), kills + 1)

	_unmount(v)
	FactionHulls.unregister(FAKE)


# ── 8. Determinism ──────────────────────────────────────────────────────────

const DET_TICKS: int = 240
const DET_CHECKPOINTS: Array = [1, 60, 150, 240]

# The busiest enemy-held sector of the seeded map: carriers (with hangars),
# capitals and a friendly garrison, so every spawn path and weapon kind runs.
func _busiest_sector() -> int:
	var pick := 0
	var best := -1
	for i in WarStateManager.sectors.size():
		var s: SectorData = WarStateManager.sectors[i]
		var score: int = int(s.enemy_fleet.get("carriers", 0)) * 10 \
			+ int(s.enemy_fleet.get("support_carriers", 0)) * 5 \
			+ int(s.enemy_fleet.get("cruisers", 0)) + int(s.friendly_fleet.get("frigates", 0))
		if score > best:
			best = score
			pick = i
	return pick


# Fly the local fleet into a melee in that sector and record, at each
# checkpoint, the live state hash and the pre-faction (legacy) hash.
func _run_brawl(player_faction: int, enemy_faction: int) -> Dictionary:
	GameManager.local_peer_id = HUMAN
	GameManager.new_campaign(SECTORS, SEED, player_faction, enemy_faction)
	var sector: int = _busiest_sector()
	GameManager.current_sector_idx = sector
	WarStateManager.set_current_sector(sector)
	var v := _mount()
	var out: Dictionary = {"hashes": [], "legacy": [], "units": v._units.size(),
		"unstamped": 0, "damage": 0.0}
	for u in v._units.values():
		if int(u.faction) != (player_faction if u.team == 0 else enemy_faction):
			out["unstamped"] = int(out["unstamped"]) + 1
	for t in range(1, DET_TICKS + 1):
		if t == 2:
			# Drop every team-0 unit beside the team-1 centroid.
			var ids: Array = v._units.keys()
			ids.sort()
			var centre := Vector2.ZERO
			var count := 0
			for id: int in ids:
				if v._units[id].team == 1:
					centre += v._units[id].position
					count += 1
			if count > 0:
				centre /= float(count)
			var k := 0
			for id: int in ids:
				if v._units[id].team == 0:
					v._units[id].position = centre + Vector2(
						300.0 + 12.0 * float(k % 9), 14.0 * float(k / 9))
					k += 1
		if t == 3:
			for i in 40:
				v.apply_command_external(CommandDataScript.launch_wing(i))
		if t == 6:
			for i in 40:
				v.apply_command_external(CommandDataScript.set_order(i, 1))   # ATTACK
		v.sim_step_once()
		if DET_CHECKPOINTS.has(t):
			(out["hashes"] as Array).append(v.compute_state_hash())
			(out["legacy"] as Array).append(_legacy_hash(v))
	for u in v._units.values():
		out["damage"] = float(out["damage"]) + (1.0 - float(u.hull))
	_unmount(v)
	return out


func _test_determinism() -> void:
	var fed: Dictionary = _run_brawl(FED, FED)
	ok("the brawl has units", int(fed["units"]) > 20)
	ok("the brawl does damage", float(fed["damage"]) > 0.5)
	eq("an all-Federation game hashes exactly as before factions",
		fed["hashes"], fed["legacy"])
	ok("the hash moves with the sim", fed["hashes"][0] != fed["hashes"][DET_CHECKPOINTS.size() - 1])

	# Empty packages on both sides: every unit is stamped, every hook call site
	# runs and is a no-op, so the battle plays out move for move like the
	# Federation one and only the faction fold differs. The real packages are
	# swapped out for the run and put back after it.
	var real_cat: RefCounted = FactionHulls.handler(CAT)
	var real_lit: RefCounted = FactionHulls.handler(LIT)
	FactionHulls.register(CAT, FactionBase.new())
	FactionHulls.register(LIT, FactionBase.new())
	var stub: Dictionary = _run_brawl(CAT, LIT)
	var stub_again: Dictionary = _run_brawl(CAT, LIT)
	FactionHulls.register(CAT, real_cat)
	FactionHulls.register(LIT, real_lit)
	eq("every unit of a faction game is stamped with its side's faction",
		int(stub["unstamped"]), 0)
	eq("a stub-faction game has the same units", int(stub["units"]), int(fed["units"]))
	eq("a stub-faction game plays out exactly like the Federation one",
		stub["legacy"], fed["legacy"])
	for i in DET_CHECKPOINTS.size():
		ok("faction is part of the state hash @ tick %d" % DET_CHECKPOINTS[i],
			stub["hashes"][i] != fed["hashes"][i])

	eq("a stub-faction game replays to the same hashes",
		stub_again["hashes"], stub["hashes"])

	# The real packages, mixed: a replay agrees.
	var real: Dictionary = _run_brawl(CAT, LIT)
	var again: Dictionary = _run_brawl(CAT, LIT)
	eq("a faction game replays to the same hashes", again["hashes"], real["hashes"])
