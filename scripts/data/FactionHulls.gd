extends RefCounted

# Faction-aware hull lookups — the one resolver for stats, weapons, ordnance,
# armory slots, cost and hull points by (faction, role). Spec: specs/factions.md
# §4. Reference it with
#   const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
#
# A faction hull is a set of overrides on the Federation hull of the same role
# (shape documented in scripts/data/factions/FactionBase.gd). So every lookup
# here takes the Federation value from the caller's own table and returns it
# untouched when the faction has nothing to say — which is always the case for
# the Federation and for a faction whose package is still a stub. That keeps
# the Federation tables (WING_STATS, ENEMY_STATS, Weapons.*, WING_COSTS) the
# single source of truth and this file free of any dependency on TacticalView.
#
# Everything here is a pure function of (faction, role) and static data, so it
# is safe on sim paths.

const Factions = preload("res://scripts/data/Factions.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")

# Indexed by Factions.Id.
const _SCRIPTS: Array = [
	preload("res://scripts/data/factions/Federation.gd"),
	preload("res://scripts/data/factions/CaveCats.gd"),
	preload("res://scripts/data/factions/Lyceum.gd"),
	preload("res://scripts/data/factions/Litany.gd"),
]

# Field order of the two Federation stat-line tables in TacticalView.gd.
const WING_FIELDS: Array = [
	"speed", "attack_power", "defense", "attack_range", "accel", "turn_rate",
	"detect_range"]
const NPC_FIELDS: Array = [
	"speed", "attack_power", "defense", "attack_range", "detect_range",
	"patrol_radius", "accel", "turn_rate"]

# What flies instead when a faction lacks a role and something still has to be
# fielded (the fixed starting roster, an NPC hangar's composition). First
# rostered entry wins; no entry (or none rostered) means the slot is skipped.
# Capitals and the carrier are never substituted.
const SUBSTITUTES: Dictionary = {
	"BOMBER": ["HEAVY_FIGHTER", "FIGHTER", "SCOUT"],
	"GUNSHIP": ["HEAVY_FIGHTER", "FIGHTER", "SCOUT"],
	"RECON": ["SCOUT", "FIGHTER"],
	"HEAVY_FIGHTER": ["FIGHTER", "SCOUT"],
	"FIGHTER": ["SCOUT", "HEAVY_FIGHTER"],
	"SCOUT": ["FIGHTER"],
}

# Unit type / wing type key / weapons-table key → roster role.
const _ROLE_OF: Dictionary = {
	"CARRIER": "CARRIER", "PLAYER_CARRIER": "CARRIER",
	"carrier": "CARRIER", "support_carrier": "CARRIER",
	"SCOUT": "SCOUT", "FIGHTER": "FIGHTER", "HEAVY_FIGHTER": "HEAVY_FIGHTER",
	"BOMBER": "BOMBER", "GUNSHIP": "GUNSHIP", "RECON": "RECON",
	"FRIGATE": "FRIGATE", "DESTROYER": "DESTROYER", "CRUISER": "CRUISER",
	"frigate": "FRIGATE", "destroyer": "DESTROYER", "cruiser": "CRUISER",
}

const _EMPTY: Dictionary = {}

static var _handlers: Dictionary = {}    # faction id → FactionBase instance
static var _hull_cache: Dictionary = {}  # "id:ROLE" → merged hull_def


# ── Handlers ────────────────────────────────────────────────────────────────

# The faction package instance for an id. An unknown id gets the Federation's,
# matching Factions.def().
static func handler(faction: int) -> RefCounted:
	var h: RefCounted = _handlers.get(faction, null)
	if h != null:
		return h
	if not Factions.is_valid(faction):
		return handler(Factions.DEFAULT)
	h = (_SCRIPTS[faction] as GDScript).new()
	_handlers[faction] = h
	return h


# The handler a unit of this faction carries as `TUnit.traits`: null for the
# Federation (and anything that resolves to it), so its hook call sites cost
# one null check.
static func traits(faction: int) -> RefCounted:
	if faction == Factions.DEFAULT:
		return null
	if not Factions.is_valid(faction) and not _handlers.has(faction):
		return null
	return handler(faction)


# Install a handler under an id — a faction that is not in the registry (tests
# use this to inject a double with its own roster, hulls and hooks).
static func register(faction: int, h: RefCounted) -> void:
	_handlers[faction] = h
	_hull_cache.clear()


static func unregister(faction: int) -> void:
	_handlers.erase(faction)
	_hull_cache.clear()


# ── Roles ───────────────────────────────────────────────────────────────────

# The roster role behind a unit type / wing type key / weapons-table key.
# "" for things no faction rosters (shuttle, transport, station).
static func role_of(unit_type: String) -> String:
	return String(_ROLE_OF.get(unit_type, ""))


static func has_role(faction: int, role: String) -> bool:
	var own: Array = handler(faction).roster()
	if not own.is_empty():
		return own.has(role)
	return Factions.has_role(faction, role)


# The role a faction fields in place of `role`: the role itself when rostered,
# else the first rostered entry of SUBSTITUTES[role], else "" (skip the slot).
static func substitute_role(faction: int, role: String) -> String:
	if has_role(faction, role):
		return role
	var chain: Array = SUBSTITUTES.get(role, [])
	for alt in chain:
		if has_role(faction, String(alt)):
			return String(alt)
	return ""


# ── Hull definitions ────────────────────────────────────────────────────────

# The merged hull_def of (faction, role): the faction's defaults() under its
# hulls()[role]. Empty for the Federation, a stub faction, or an unknown role.
static func hull(faction: int, role: String) -> Dictionary:
	if role == "":
		return _EMPTY
	var key: String = "%d:%s" % [faction, role]
	if _hull_cache.has(key):
		return _hull_cache[key]
	var h: RefCounted = handler(faction)
	var merged: Dictionary = _merge(h.defaults(), h.hulls().get(role, _EMPTY))
	_hull_cache[key] = merged
	return merged


static func _merge(base: Dictionary, over: Dictionary) -> Dictionary:
	if base.is_empty():
		return over
	if over.is_empty():
		return base
	var out: Dictionary = base.duplicate(true)
	for k in over:
		match String(k):
			"stat_mul":
				out[k] = _merge_mul(out.get(k, _EMPTY), over[k])
			"weapon_mul":
				var kinds: Dictionary = (out.get(k, _EMPTY) as Dictionary).duplicate(true)
				var over_kinds: Dictionary = over[k]
				for kind in over_kinds:
					kinds[kind] = _merge_mul(kinds.get(kind, _EMPTY), over_kinds[kind])
				out[k] = kinds
			_:
				out[k] = over[k]
	return out


static func _merge_mul(a: Dictionary, b: Dictionary) -> Dictionary:
	var out: Dictionary = a.duplicate()
	for f in b:
		out[f] = float(out.get(f, 1.0)) * float(b[f])
	return out


# ── Stats ───────────────────────────────────────────────────────────────────

# Multiplier a faction puts on one stat field of a role (1.0 = Federation).
static func stat_mul(faction: int, role: String, field: String) -> float:
	var muls: Dictionary = hull(faction, role).get("stat_mul", _EMPTY)
	return float(muls.get(field, 1.0))


# One Federation scalar scaled for the faction (the commander carrier's stats
# are scalars, not a table line).
static func stat(faction: int, role: String, field: String, base_value: float) -> float:
	var m: float = stat_mul(faction, role, field)
	return base_value if m == 1.0 else base_value * m


# A Federation stat line scaled for the faction. `fields` names each column
# (WING_FIELDS / NPC_FIELDS). Returns `base_line` itself when nothing changes.
static func stats(faction: int, role: String, base_line: Array, fields: Array) -> Array:
	var muls: Dictionary = hull(faction, role).get("stat_mul", _EMPTY)
	if muls.is_empty():
		return base_line
	var out: Array = base_line.duplicate()
	for i in mini(out.size(), fields.size()):
		if muls.has(fields[i]):
			out[i] = float(out[i]) * float(muls[fields[i]])
	return out


# WING_STATS line for a commander wing / escort type key ("FIGHTER").
static func wing_stats(faction: int, type_key: String, base_line: Array) -> Array:
	return stats(faction, role_of(type_key), base_line, WING_FIELDS)


# ENEMY_STATS line for an NPC hull unit type ("cruiser", "support_carrier").
static func npc_stats(faction: int, unit_type: String, base_line: Array) -> Array:
	return stats(faction, role_of(unit_type), base_line, NPC_FIELDS)


# Hull-point multiplier of a hull (1.0 = Federation).
static func hull_mul(faction: int, role: String) -> float:
	return maxf(0.01, float(hull(faction, role).get("hull_mul", 1.0)))


# Range inside which a hull sees cloaked enemies (0 = it does not).
static func cloak_reveal_range(faction: int, role: String) -> float:
	return float(hull(faction, role).get("cloak_reveal_range", 0.0))


# ── Weapons ─────────────────────────────────────────────────────────────────

# Hardpoint rows (Weapons.WEAPONS_TABLE row shape) for a weapons-table key
# ("FIGHTER", "frigate", "PLAYER_CARRIER", …). The Federation list unless the
# faction's hull replaces or scales it. Callers copy rows before mutating.
static func weapons(faction: int, table_key: String) -> Array:
	var fed: Array = Weapons.WEAPONS_TABLE.get(table_key, [])
	var def: Dictionary = hull(faction, role_of(table_key))
	if def.is_empty():
		return fed
	var rows: Array = fed
	if def.has("weapons"):
		var spec: Variant = def["weapons"]
		if spec is Dictionary:
			spec = (spec as Dictionary).get(table_key, null)
		if spec is String:
			rows = Weapons.WEAPONS_TABLE.get(String(spec), fed)
		elif spec is Array:
			rows = spec
	var muls: Dictionary = def.get("weapon_mul", _EMPTY)
	if muls.is_empty():
		return rows
	var out: Array = []
	for row in rows:
		var w: Dictionary = (row as Dictionary).duplicate()
		var kind_muls: Dictionary = muls.get(String(w.get("kind", "")), _EMPTY)
		for f in kind_muls:
			w[f] = float(w.get(f, 1.0)) * float(kind_muls[f])
		out.append(w)
	return out


# Sim length of a hull, in the hull-local units of its hardpoints' hp_x / hp_y
# (Weapons.HULL_LENGTH). `hp / hull_length` is a hardpoint's offset as a
# fraction of the hull's length — what a renderer scales into the drawn sprite.
# One length per role for every faction; 0 for an unknown unit type.
static func hull_length(unit_type: String) -> float:
	var role: String = role_of(unit_type)
	var key: String = role if role != "" else unit_type
	return float(Weapons.HULL_LENGTH.get(key, 0.0))


# [missiles, ammo, torpedoes] per craft for a wing type key.
static func ordnance(faction: int, type_key: String) -> Array:
	var fed: Array = Weapons.WING_ORDNANCE.get(type_key, [0, 0, 0])
	return hull(faction, role_of(type_key)).get("ordnance", fed)


# Armory slot class per hardpoint for a wing type key.
static func slot_classes(faction: int, type_key: String) -> Array:
	var fed: Array = Weapons.WING_SLOT_CLASS.get(type_key, [])
	return hull(faction, role_of(type_key)).get("slot_classes", fed)


# Display label per hardpoint, always exactly slot_classes(...).size() long.
#
# A hull that declares its own `slot_classes` also mounts its guns on its own
# arcs, so it gets labels derived from the classes it carries; only a hull
# flying the Federation layout (no override — which is every Federation hull,
# since Federation.gd declares no slot_classes at all) gets the hand-written
# directional names. Keying on the hull rather than on the class list is what
# stops the Prowler and the Verger — whose class lists happen to equal the
# Federation frigate's — from being labelled with the wrong geometry.
static func slot_labels(faction: int, type_key: String) -> Array:
	var h: Dictionary = hull(faction, role_of(type_key))
	if h.has("slot_labels"):
		return Weapons.number_repeats(h["slot_labels"])
	if not h.has("slot_classes"):
		return Weapons.federation_slot_labels(type_key)
	return Weapons.derived_slot_labels(h["slot_classes"])


# ── Off-screen combat ───────────────────────────────────────────────────────

# Strength of one hull in an off-screen battle (AbstractCombat), relative to the
# Federation hull of the same role (1.0). Read from the hull_def's
# "abstract_mul"; a faction-wide value goes in defaults().
static func abstract_mul(faction: int, role: String) -> float:
	return maxf(0.0, float(hull(faction, role).get("abstract_mul", 1.0)))


# ── Cost ────────────────────────────────────────────────────────────────────

# A Federation price (shop price or per-craft refill) scaled for the faction.
static func cost(faction: int, role: String, base_cost: int) -> int:
	var m: float = float(hull(faction, role).get("cost_mul", 1.0))
	return base_cost if m == 1.0 else int(round(float(base_cost) * m))


# An armory price (weapon variant or frame mod) scaled for the faction.
# Faction-wide: read from defaults()["armory_cost_mul"], not from a role.
static func armory_cost(faction: int, base_cost: int) -> int:
	var m: float = float(handler(faction).defaults().get("armory_cost_mul", 1.0))
	return base_cost if m == 1.0 else int(round(float(base_cost) * m))


# The model variant (0 Current, 1 Outdated, 2 Obsolete) a newly bought wing
# arrives on. A faction pins it with defaults()["new_wing_model"].
static func new_wing_model(faction: int, base_model: int) -> int:
	return int(handler(faction).defaults().get("new_wing_model", base_model))
