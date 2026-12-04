class_name Factions
extends RefCounted

# Faction registry — the single source of truth for which factions exist, what
# they are called and which ship roles each one fields. Spec: specs/factions.md.
#
# This file is the CONTRACT every faction work package builds on. Identity data
# (ids, names, roster roles, hull names) lives here; per-faction stats, weapons,
# blips and trait mechanics are added by the faction work packages (spec §5).
#
# Reference it with `const Factions = preload("res://scripts/data/Factions.gd")`
# (docs/conventions.md: a new class_name is not safe as a bare global on a cold
# headless boot).
#
# A faction id is SYNCHRONIZED state: it travels in the lobby roster / seat
# array, lives on PlayerState.faction and on every unit, and may be read by the
# sim. It is never derived from anything client-local.

enum Id { FEDERATION, CAVE_CATS, LYCEUM, LITANY }

const COUNT: int = 4
const DEFAULT: int = Id.FEDERATION

# Roles are the existing behaviour slots: the WingData.WingType names for
# anything a commander can field, plus "CARRIER" for the commander's own ship.
# A hull keeps its role's order state machine / AI; the faction changes its
# name, numbers, weapons, silhouette and traits. A role missing from a roster
# is a deliberate gap (a weakness), not an omission.
const DEFS: Dictionary = {
	Id.FEDERATION: {
		"name": "Federation",
		"tag": "FED",
		"blurb": "Human combined-arms fleet. Guided ordnance, point defence, deep logistics.",
		"strengths": ["Balanced roster with every role", "Guided missiles and torpedoes", "Point-defence curtain"],
		"weaknesses": ["No standout edge", "Runs dry: ordnance-dependent"],
		"hulls": {
			"CARRIER": "Carrier",
			"SCOUT": "Scout",
			"FIGHTER": "Fighter",
			"HEAVY_FIGHTER": "Heavy Fighter",
			"BOMBER": "Bomber",
			"GUNSHIP": "Gunship",
			"RECON": "Stealth Fighter",
			"FRIGATE": "Frigate",
			"DESTROYER": "Destroyer",
			"CRUISER": "Cruiser",
		},
	},
	Id.CAVE_CATS: {
		"name": "Cave Cats",
		"tag": "CAT",
		"blurb": "Pride-clans from a lightless world. Ambush brawlers: fast, close, fragile.",
		"strengths": ["Fastest small craft", "Heavy short-range guns", "Pounce and blood scent", "Dark-sight spots cloaked ships up close"],
		"weaknesses": ["Thin hulls", "Almost no guided weapons", "Weak point defence", "Short sensor range", "No gunship, no stealth craft"],
		"hulls": {
			"CARRIER": "Den Ship",
			"SCOUT": "Whisker",
			"FIGHTER": "Claw",
			"HEAVY_FIGHTER": "Fang",
			"BOMBER": "Maul",
			"FRIGATE": "Prowler",
			"DESTROYER": "Ravager",
			"CRUISER": "Pride Ship",
		},
	},
	Id.LYCEUM: {
		"name": "Lyceum",
		"tag": "LYC",
		"blurb": "A collective of frail scholars. Few ships, superior beams and sensors.",
		"strengths": ["Lance beams: long range, hard to evade, never run dry", "Beam focus ramps on one target", "Deep sensors", "Cheaper research"],
		"weaknesses": ["Frail hulls", "Slow craft", "Expensive ships", "Slow rearm and repair", "No bomber, no torpedoes"],
		"hulls": {
			"CARRIER": "Archive",
			"SCOUT": "Lens",
			"FIGHTER": "Prism",
			"HEAVY_FIGHTER": "Lancet",
			"GUNSHIP": "Mirror",
			"RECON": "Null",
			"FRIGATE": "Monitor",
			"DESTROYER": "Theorem",
			"CRUISER": "Proof",
		},
	},
	Id.LITANY: {
		"name": "Litany",
		"tag": "LIT",
		"blurb": "A theocratic host of client peoples. Shielded hulls, plasma, towering capitals.",
		"strengths": ["Regenerating aegis shields", "Heavy plasma bolts", "Massive capitals", "Zeal near a capital"],
		"weaknesses": ["Slow bolts miss agile craft", "Long recharge once a shield breaks", "Rout when the leading ship dies", "Slow small craft", "No gunship, no stealth craft"],
		"hulls": {
			"CARRIER": "Reliquary",
			"SCOUT": "Votary",
			"FIGHTER": "Acolyte",
			"HEAVY_FIGHTER": "Penitent",
			"BOMBER": "Censer",
			"FRIGATE": "Verger",
			"DESTROYER": "Deacon",
			"CRUISER": "Basilica",
		},
	},
}


static func is_valid(id: int) -> bool:
	return DEFS.has(id)


# Unknown ids fall back to the Federation, so an old save or a stale seat can
# never crash a lookup.
static func def(id: int) -> Dictionary:
	return DEFS.get(id, DEFS[DEFAULT])


static func display_name(id: int) -> String:
	return String(def(id)["name"])


static func tag(id: int) -> String:
	return String(def(id)["tag"])


# Role names this faction fields, in roster order ("CARRIER" included).
static func roles(id: int) -> Array:
	return (def(id)["hulls"] as Dictionary).keys()


static func has_role(id: int, role: String) -> bool:
	return (def(id)["hulls"] as Dictionary).has(role)


# Faction-specific ship name for a role ("FIGHTER" → "Claw"). Falls back to the
# Federation name, then to the role itself.
static func hull_name(id: int, role: String) -> String:
	var hulls: Dictionary = def(id)["hulls"]
	if hulls.has(role):
		return String(hulls[role])
	var fed: Dictionary = DEFS[DEFAULT]["hulls"]
	return String(fed.get(role, role))


# ── Choosing a faction (spec §3) ─────────────────────────────────────────────
const SimRand = preload("res://scripts/net/SimRandom.gd")

# Picker sentinel: "let the seed decide". A UI value only — it is never stored
# on a seat, a roster entry, PlayerState.faction or side_factions. Turn it into
# a real id with resolve_choice() before it reaches any of those.
const RANDOM: int = -1
const _PICK_SALT: int = 0x46414354   # "FACT" — keeps the pick off other seed uses


# The faction of a side nobody picked for: the single-player enemy on RANDOM, a
# side of bots with no human, the co-op AI team. A pure function of the campaign
# / match seed and the side, so every client derives the same id. `exclude` is
# the opposing side's faction and is never returned, so the pick is always a
# different faction from the one it fights; pass -1 to draw from all four.
static func seeded_pick(seed_val: int, side: int, exclude: int = -1) -> int:
	var pool: Array[int] = []
	for id: int in COUNT:
		if id != exclude:
			pool.append(id)
	var roll: int = SimRand.randi_range_key(
		SimRand.mix([seed_val, _PICK_SALT, side]), 0, pool.size() - 1)
	return pool[roll]


# A picker value → a real faction id: a valid id passes through, anything else
# (RANDOM) becomes the seeded pick for that side.
static func resolve_choice(choice: int, seed_val: int, side: int, exclude: int = -1) -> int:
	return choice if is_valid(choice) else seeded_pick(seed_val, side, exclude)
