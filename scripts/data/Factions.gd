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

enum Id { FEDERATION, CAVE_CATS, LYCEUM, CANTICLE }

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
	Id.CANTICLE: {
		"name": "Canticle",
		"tag": "CAN",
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
