extends RefCounted

# The one draw entry point for a ship, keyed by (faction, role). Used by the
# tactical view and the loadout / shop screen. Specs: specs/factions.md §4,
# specs/sprite-assets.md §2.3. Reference it with
#   const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
#
# A ship is drawn by the first of these that applies:
#   1. its image sprite            — res://assets/sprites/ships/<key>.png, found
#                                    by texture_for() through key_chain()
#   2. its faction's placeholder   — FactionBase.draw_placeholder()
#   3. the Federation blip         — the canvas' own _draw_federation_ship()
# No sprite file exists yet and no faction draws a placeholder, so today every
# ship ends at step 3 and looks exactly as it did before this seam existed.
#
# RENDER ONLY. The sim never calls into this file and never reads a texture:
# hit radii, hardpoints, ranges and draw sizes come from data tables.
#
# `unit_type` is the string the sim already uses for the hull: a wing type key
# ("FIGHTER", "FRIGATE"), an NPC hull ("carrier", "support_carrier", "cruiser",
# "destroyer", "frigate"), "transport", "station", "SHUTTLE", or "CARRIER" for
# a commander's own carrier (its class picks the variant).

const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")

const SPRITE_DIR: String = "res://assets/sprites/ships/"

# Indexed by Factions.Id — the <faction> half of a visual key.
const FACTION_SLUGS: Array = ["federation", "cave_cats", "lyceum", "litany"]

# Commander carrier class (GameManager.CarrierClass) → the <role> half.
const CARRIER_ROLE_BY_CLASS: Array = ["carrier_escort", "carrier", "carrier_super"]

# Hulls beyond the roster that every faction can show (sprite-assets.md §5).
const VARIANT_ROLES: Array = [
	"carrier_escort", "carrier_super", "support_carrier", "transport", "station"]

static var _tex_cache: Dictionary = {}   # visual key → Texture2D or null


# ── Keys ────────────────────────────────────────────────────────────────────

static func faction_slug(faction: int) -> String:
	if faction < 0 or faction >= FACTION_SLUGS.size():
		return String(FACTION_SLUGS[Factions.DEFAULT])
	return String(FACTION_SLUGS[faction])


# The lower-case <role> half of the key. A commander carrier ("CARRIER") maps
# to carrier_escort / carrier / carrier_super by its class.
static func role_slug(unit_type: String, carrier_class: int = 1) -> String:
	if unit_type == "CARRIER":
		return String(CARRIER_ROLE_BY_CLASS[clampi(carrier_class, 0, 2)])
	return unit_type.to_lower()


# "<faction>/<role>", e.g. "cave_cats/fighter". Stable: it names the sprite
# file (texture_path) and is what a faction placeholder is asked to draw.
static func visual_key(faction: int, unit_type: String, carrier_class: int = 1) -> String:
	return "%s/%s" % [faction_slug(faction), role_slug(unit_type, carrier_class)]


static func texture_path(key: String) -> String:
	return "%s%s.png" % [SPRITE_DIR, key]


# The keys to try for a ship, most specific first (sprite-assets.md §2.3):
#   carrier_escort / carrier_super → that faction's carrier (scaled)
#   support_carrier                → that faction's carrier (scaled)
#   transport / station            → the Federation's
# A chain that finds no file ends at the procedural blip.
static func key_chain(faction: int, unit_type: String, carrier_class: int = 1) -> Array:
	var slug: String = faction_slug(faction)
	var role: String = role_slug(unit_type, carrier_class)
	var chain: Array = ["%s/%s" % [slug, role]]
	match role:
		"carrier_escort", "carrier_super", "support_carrier":
			chain.append("%s/carrier" % slug)
		"transport", "station":
			var fed_key: String = "%s/%s" % [faction_slug(Factions.DEFAULT), role]
			if not chain.has(fed_key):
				chain.append(fed_key)
	return chain


# The sprite for a ship, or null when no file in its chain exists (always, for
# now). Results are cached, so a missing file costs one lookup per session.
static func texture_for(faction: int, unit_type: String, carrier_class: int = 1) -> Texture2D:
	for key: String in key_chain(faction, unit_type, carrier_class):
		if not _tex_cache.has(key):
			var path: String = texture_path(key)
			_tex_cache[key] = load(path) if ResourceLoader.exists(path) else null
		var tex: Texture2D = _tex_cache[key]
		if tex != null:
			return tex
	return null


# ── Asset manifest ──────────────────────────────────────────────────────────

# One key per rostered hull of every faction, carriers included
# (sprite-assets.md group A).
static func roster_keys() -> Array:
	var keys: Array = []
	for faction: int in Factions.COUNT:
		for role in Factions.roles(faction):
			keys.append("%s/%s" % [faction_slug(faction), String(role).to_lower()])
	return keys


# Carrier class variants and the neutral hulls (sprite-assets.md group B).
static func variant_keys() -> Array:
	var keys: Array = []
	for faction: int in Factions.COUNT:
		for role in VARIANT_ROLES:
			keys.append("%s/%s" % [faction_slug(faction), String(role)])
	keys.append("%s/shuttle" % faction_slug(Factions.DEFAULT))
	return keys


# ── Drawing ─────────────────────────────────────────────────────────────────

# Draw one ship on `canvas` (a CanvasItem, from inside its _draw).
#   pos, facing — canvas coordinates and heading (radians, 0 = +x)
#   col         — the side colour (friend / ally / enemy) for a procedural blip
#   hull        — 0..1, for blips that show damage
#   variant     — "" | "stealth" | "decoy": a look only the procedural blip has
#
# The sprite step is not wired yet: when the first PNG lands, resolve it with
# texture_for() here, draw it at the length from the size table and draw the
# side marker around it instead of tinting (sprite-assets.md §3).
static func draw_ship(canvas: CanvasItem, faction: int, unit_type: String,
		carrier_class: int, pos: Vector2, facing: float, col: Color,
		hull: float = 1.0, variant: String = "") -> void:
	var traits: RefCounted = FactionHulls.traits(faction)
	if traits != null and traits.draw_placeholder(canvas,
			role_slug(unit_type, carrier_class), pos, facing, col, carrier_class):
		return
	canvas.call("_draw_federation_ship", unit_type, carrier_class, pos, facing,
		col, hull, variant)
