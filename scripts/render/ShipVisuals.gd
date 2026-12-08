extends RefCounted

# The one draw entry point for a ship, keyed by (faction, role). Used by the
# tactical view and the loadout / shop screen. Specs: specs/factions.md §4,
# specs/sprite-assets.md §2.3. Reference it with
#   const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
#
# A ship is drawn by the first of these that applies:
#   1. its image sprite            — res://assets/sprites/ships/<key>.png, found
#                                    by sprite_entry() through key_chain(), drawn
#                                    at LENGTH_PX with a side-colour outline
#   2. its faction's placeholder   — FactionBase.draw_placeholder()
#   3. the Federation blip         — the canvas' own _draw_federation_ship()
# Engine glows sit on the nozzles listed in <faction>/mounts.json
# (draw_engines); weapon and explosion sprites live in FxVisuals.gd.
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
# Simplified per-faction icons for the wing panel, shop and loadout rows
# (20-36 px), same <faction>/<role>.png keys as the ships. draw_icon.
const ICON_DIR: String = "res://assets/sprites/icons/"

# Indexed by Factions.Id — the <faction> half of a visual key.
const FACTION_SLUGS: Array = ["federation", "cave_cats", "lyceum", "litany"]

# Commander carrier class (GameManager.CarrierClass) → the <role> half.
const CARRIER_ROLE_BY_CLASS: Array = ["carrier_escort", "carrier", "carrier_super"]

# Hulls beyond the roster that every faction can show (sprite-assets.md §5).
const VARIANT_ROLES: Array = [
	"carrier_escort", "carrier_super", "support_carrier", "transport", "station"]

static var _tex_cache: Dictionary = {}   # texture path → Texture2D or null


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


# The sprite for a ship, or null when no file in its chain exists. Results are
# cached, so a missing file costs one lookup per session.
static func texture_for(faction: int, unit_type: String, carrier_class: int = 1) -> Texture2D:
	for key: String in key_chain(faction, unit_type, carrier_class):
		var tex: Texture2D = _load_tex(key)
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




# ── Sizes and mounts (render data) ──────────────────────────────────────────

# On-screen length in px of each hull's longest dimension at REF_ZOOM and
# closer (the base numbers match each old blip's extent). Zoomed out past
# REF_ZOOM the tactical view shrinks a sprite with the zoom until it reaches
# its floor (zoomed_length). A DATA TABLE: never derived from a texture.
const LENGTH_PX: Dictionary = {
	"scout": 13.0, "fighter": 15.0, "heavy_fighter": 18.0, "bomber": 19.0,
	"gunship": 19.0, "recon": 17.0, "shuttle": 13.0,
	"frigate": 48.0, "destroyer": 64.0, "cruiser": 84.0,
	"support_carrier": 58.0, "carrier": 84.0,
	"transport": 20.0, "station": 64.0,
}
# A commander's own carrier, by class (Escort / Fleet / Super).
const CARRIER_LENGTH_PX: Array = [72.0, 100.0, 128.0]
# Small craft draw at twice their old blip's length (a fighter is 30 px), so
# their sprite detail reads next to the capitals.
const SMALL_CRAFT_MUL: float = 2.0
# Zoom scaling (tactical view only). At REF_ZOOM and closer a hull draws at its
# full length_px; further out it shrinks in step with the zoom, so capitals
# stop piling onto each other at the default zoom (0.16), until it reaches its
# floor: MIN_FRAC of its full length, but never under MIN_PX (still clickable
# and readable), never over the full length. The floor keeps the size order
# (fighter < frigate < cruiser < super carrier) at the widest zoom (0.045).
const REF_ZOOM: float = 0.45
const MIN_PX: float = 12.0
const MIN_FRAC: float = 0.32
# The ship spans this much of its square canvas (sprite-assets.md §2).
const SPRITE_FILL: float = 0.88
# Silhouettes for the side outline are built at most this many px square.
const SILHOUETTE_RES: int = 128
# Side outline: thickness in px (a hull drawn shorter than OUTLINE_FULL_LEN px
# gets a thinner one, down to 0.7 of it), and its opacity.
const OUTLINE_PX: float = 1.1
const OUTLINE_FULL_LEN: float = 40.0
const OUTLINE_ALPHA: float = 0.95
# The outline is one quad of a baked, dilated silhouette (one draw instead of
# eight offset copies). It is baked lazily per dilation radius in texels; the
# draw picks the radius that gives the OUTLINE_PX screen width at the drawn
# size. Without a baked outline (no image to bake from) the eight-copy path runs.
const OUTLINE_LEVELS: Array = [1, 2, 3, 4, 6, 8]
# Below this drawn length (px) a hull's engines draw as one glow at their
# centroid instead of a plume + halo + core per nozzle.
const ENGINE_LOD_PX: float = 28.0
# Hull fraction below which a sprite darkens, and below which it smokes.
const DAMAGE_HULL: float = 0.5
const SMOKE_HULL: float = 0.3

const FxVisuals = preload("res://scripts/render/FxVisuals.gd")

static var _entries: Dictionary = {}    # unit_type → {faction*4+class → entry}
static var _icon_entries: Dictionary = {}   # same, for the icon set
static var _mounts: Dictionary = {}     # faction slug → parsed mounts.json
static var _OUTLINE_DIRS: Array = [
	Vector2(1, 0), Vector2(-1, 0), Vector2(0, 1), Vector2(0, -1),
	Vector2(0.7, 0.7), Vector2(-0.7, 0.7), Vector2(0.7, -0.7), Vector2(-0.7, -0.7)]


static func length_px(unit_type: String, carrier_class: int = 1) -> float:
	if unit_type == "CARRIER":
		return float(CARRIER_LENGTH_PX[clampi(carrier_class, 0, 2)])
	var role: String = unit_type.to_lower()
	var px: float = float(LENGTH_PX.get(role, LENGTH_PX["cruiser"]))
	return px * SMALL_CRAFT_MUL if px < 30.0 else px


# On-screen length of a hull drawn at camera zoom `zoom` (see REF_ZOOM).
# Render only: cam_zoom feeds this and never the sim.
static func zoomed_length(unit_type: String, carrier_class: int, zoom: float) -> float:
	return scale_for_zoom(length_px(unit_type, carrier_class), zoom)


# `full_len` (a length_px value) at camera zoom `zoom`.
static func scale_for_zoom(full_len: float, zoom: float) -> float:
	var floor_px: float = minf(full_len, maxf(MIN_PX, full_len * MIN_FRAC))
	return maxf(floor_px, full_len * clampf(zoom / REF_ZOOM, 0.0, 1.0))


# The faction's mounts.json (engine and gun points), parsed once. Render data:
# the sim never reads it.
static func mounts_for(slug: String) -> Dictionary:
	if not _mounts.has(slug):
		var path: String = "%s%s/mounts.json" % [SPRITE_DIR, slug]
		var parsed: Variant = null
		if FileAccess.file_exists(path):
			parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
		_mounts[slug] = parsed if parsed is Dictionary else {}
	return _mounts[slug]


# Everything the draw needs for one (faction, unit type, class), resolved once:
#   tex   the sprite        sil  its white silhouette (null when unavailable)
#   key   the visual key that resolved, e.g. "lyceum/carrier"
#   len   on-screen length  mounts  that key's mounts.json entry ({} if none)
#   eng_c / eng_r / eng_n   engine centroid (canvas fractions, as mounts.json),
#         combined nozzle radius and nozzle count — for the far-zoom engine
#         glow and exhaust trails
#   sil_img / outlines      the silhouette image and its baked outlines
# Empty when no file in the chain exists (the caller falls back).
static func sprite_entry(faction: int, unit_type: String, carrier_class: int = 1) -> Dictionary:
	var by_type: Dictionary = _entries.get(unit_type, {})
	if by_type.is_empty():
		_entries[unit_type] = by_type
	var slot: int = faction * 4 + clampi(carrier_class, 0, 2)
	if by_type.has(slot):
		return by_type[slot]
	var entry: Dictionary = {}
	for key: String in key_chain(faction, unit_type, carrier_class):
		var t: Texture2D = _load_tex(key)
		if t == null:
			continue
		var parts: PackedStringArray = key.split("/")
		var m: Dictionary = mounts_for(parts[0])
		entry = _make_entry(t, key, length_px(unit_type, carrier_class),
			m.get(parts[1], {}))
		break
	by_type[slot] = entry
	return entry


static func _load_tex(key: String, dir: String = SPRITE_DIR) -> Texture2D:
	var path: String = "%s%s.png" % [dir, key]
	if not _tex_cache.has(path):
		_tex_cache[path] = load(path) if ResourceLoader.exists(path) else null
	return _tex_cache[path]


static func _make_entry(t: Texture2D, key: String, length: float,
		mounts: Dictionary) -> Dictionary:
	var sil_img: Image = _silhouette_image(t)
	var sil: Texture2D = null
	if sil_img != null:
		var mip: Image = sil_img.duplicate()
		mip.generate_mipmaps()
		sil = ImageTexture.create_from_image(mip)
	var engines: Array = mounts.get("engines", [])
	var c := Vector2.ZERO
	var r2: float = 0.0
	for n_v: Variant in engines:
		var n: Array = n_v
		c += Vector2(float(n[0]), float(n[1]))
		var r: float = float(n[2]) if n.size() > 2 else 0.03
		r2 += r * r
	if not engines.is_empty():
		c /= float(engines.size())
	return {
		"tex": t, "sil": sil, "sil_img": sil_img, "outlines": {},
		"key": key, "len": length, "mounts": mounts,
		"eng_c": c, "eng_r": sqrt(r2), "eng_n": engines.size(),
	}


# A white copy of the sprite's shape, drawn in the side colour under the sprite
# as its outline. Built once per texture from the image's alpha; null when the
# renderer cannot hand back the image. Unmipmapped (the outline bake reads it).
static func _silhouette_image(t: Texture2D) -> Image:
	var img: Image = t.get_image()
	if img == null or img.is_empty():
		return null
	img = img.duplicate()
	if img.is_compressed():
		img.decompress()
	img.clear_mipmaps()
	img.convert(Image.FORMAT_RGBA8)
	var side: int = mini(SILHOUETTE_RES, img.get_width())
	if img.get_width() != side or img.get_height() != side:
		img.resize(side, side, Image.INTERPOLATE_BILINEAR)
	var white := Image.create(side, side, false, Image.FORMAT_RGBA8)
	white.fill(Color.WHITE)
	var out := Image.create(side, side, false, Image.FORMAT_RGBA8)
	out.blit_rect_mask(white, img, Rect2i(0, 0, side, side), Vector2i.ZERO)
	return out


# The silhouette dilated by `radius` texels (a square kernel, done as a
# horizontal then a vertical pass), as one texture: the side outline in a
# single quad. Baked on first use per radius and cached in the entry; null
# when the entry has no silhouette image.
static func outline_texture(e: Dictionary, radius: int) -> Texture2D:
	var cache: Dictionary = e.get("outlines", {})
	if cache.has(radius):
		return cache[radius]
	var src: Image = e.get("sil_img")
	if src == null:
		return null
	var side: int = src.get_width()
	var full := Rect2i(0, 0, side, side)
	var out: Image = src.duplicate()
	for axis: Vector2i in [Vector2i(1, 0), Vector2i(0, 1)]:
		# Grow the covered radius c by step k <= 2c + 1 each pass (union with
		# copies shifted ±k stays gap-free): radius 8 in 3 passes, not 8.
		var c: int = 0
		while c < radius:
			var k: int = mini(2 * c + 1, radius - c)
			var prev: Image = out.duplicate()
			out.blend_rect(prev, full, axis * k)
			out.blend_rect(prev, full, -axis * k)
			c += k
	out.generate_mipmaps()
	var tex := ImageTexture.create_from_image(out)
	cache[radius] = tex
	e["outlines"] = cache
	return tex


# The baked outline level whose dilation is closest to `w_px` screen px on a
# canvas drawn `side_px` wide from a `res`-texel silhouette.
static func outline_level(w_px: float, side_px: float, res: int) -> int:
	if side_px <= 0.0:
		return int(OUTLINE_LEVELS[0])
	var want: float = w_px * float(res) / side_px
	var best: int = int(OUTLINE_LEVELS[0])
	for l_v: Variant in OUTLINE_LEVELS:
		var l: int = l_v
		if absf(float(l) - want) < absf(float(best) - want):
			best = l
	return best


# ── Drawing ─────────────────────────────────────────────────────────────────

# Draw one ship on `canvas` (a CanvasItem, from inside its _draw).
#   pos, facing — canvas coordinates and heading (radians, 0 = +x)
#   col         — the side colour (friend / ally / enemy). A sprite keeps its
#                 own colours and gets an outline in `col`; a procedural blip is
#                 drawn in it. col.a scales the whole ship (cloak, ghosts).
#   hull        — 0..1: a sprite darkens below DAMAGE_HULL and smokes below
#                 SMOKE_HULL; blips show damage their own way
#   variant     — "" | "stealth" (flickers in and out) | "decoy" (washed out)
#                 | "ghost" (a last-known contact: the silhouette only)
#   size_px     — the on-screen length (the tactical view passes the zoomed
#                 length); 0 = the full LENGTH_PX table. HUD / shop icons go
#                 through draw_icon instead. A procedural blip ignores it.
static func draw_ship(canvas: CanvasItem, faction: int, unit_type: String,
		carrier_class: int, pos: Vector2, facing: float, col: Color,
		hull: float = 1.0, variant: String = "", size_px: float = 0.0) -> void:
	var e: Dictionary = sprite_entry(faction, unit_type, carrier_class)
	if not e.is_empty():
		_draw_sprite(canvas, e, pos, facing, col, hull, variant, size_px)
		return
	var traits: RefCounted = FactionHulls.traits(faction)
	if traits != null and traits.draw_placeholder(canvas,
			role_slug(unit_type, carrier_class), pos, facing, col, carrier_class):
		return
	canvas.call("_draw_federation_ship", unit_type, carrier_class, pos, facing,
		col, hull, variant)


# Draw a ship's list icon (wing panel, shop, loadout rows), nose up, `size_px`
# long, outlined in `col` like draw_ship. Uses the simplified icon from
# assets/sprites/icons/<key>.png when the key chain has one, else the full
# sprite (then the placeholder / blip) through draw_ship.
static func draw_icon(canvas: CanvasItem, faction: int, unit_type: String,
		carrier_class: int, pos: Vector2, col: Color, size_px: float,
		facing: float = -PI * 0.5) -> void:
	var e: Dictionary = icon_entry(faction, unit_type, carrier_class)
	if e.is_empty():
		draw_ship(canvas, faction, unit_type, carrier_class, pos, facing, col,
			1.0, "", size_px)
		return
	_draw_sprite(canvas, e, pos, facing, col, 1.0, "", size_px)


# Like sprite_entry, for the icon set: {} when no icon in the key chain exists.
static func icon_entry(faction: int, unit_type: String, carrier_class: int = 1) -> Dictionary:
	var by_type: Dictionary = _icon_entries.get(unit_type, {})
	if by_type.is_empty():
		_icon_entries[unit_type] = by_type
	var slot: int = faction * 4 + clampi(carrier_class, 0, 2)
	if by_type.has(slot):
		return by_type[slot]
	var entry: Dictionary = {}
	for key: String in key_chain(faction, unit_type, carrier_class):
		var t: Texture2D = _load_tex(key, ICON_DIR)
		if t != null:
			entry = _make_entry(t, key, length_px(unit_type, carrier_class), {})
			break
	by_type[slot] = entry
	return entry


static func _draw_sprite(canvas: CanvasItem, e: Dictionary, pos: Vector2,
		facing: float, col: Color, hull: float, variant: String,
		size_px: float) -> void:
	# Mipmapped sampling: a 512 px carrier drawn at 100 px must not shimmer.
	if canvas.texture_filter != CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS:
		canvas.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	var length: float = size_px if size_px > 0.0 else float(e["len"])
	var half: float = length / SPRITE_FILL * 0.5
	var up := Vector2(cos(facing), sin(facing))      # image top = the nose
	var right := Vector2(-up.y, up.x)
	var sil: Texture2D = e["sil"]
	var alpha: float = col.a
	match variant:
		"ghost":
			if sil != null:
				FxVisuals.quad(canvas, sil, pos, up, right, half, half,
					Color(col.r, col.g, col.b, col.a * 0.6))
			return
		"stealth":
			var t_now: float = FxVisuals.now()
			var phase: float = sin(t_now * 1.3 + pos.y * 0.004)
			if phase < -0.25:
				return   # off-phase — invisible, like the stealth blip
			alpha *= 0.20 + 0.55 * absf(sin(t_now * 4.8 + pos.x * 0.007)) \
				* (0.5 + phase * 0.5)
		"decoy":
			alpha *= 0.55
	if sil != null:
		var oc := Color(col.r, col.g, col.b, OUTLINE_ALPHA * alpha)
		var w: float = OUTLINE_PX * clampf(length / OUTLINE_FULL_LEN, 0.7, 1.0)
		var sil_img: Image = e.get("sil_img")
		var ol: Texture2D = null
		if sil_img != null:
			ol = outline_texture(e, outline_level(w, half * 2.0, sil_img.get_width()))
		if ol != null:
			FxVisuals.quad(canvas, ol, pos, up, right, half, half, oc)
		else:
			for d: Vector2 in _OUTLINE_DIRS:
				FxVisuals.quad(canvas, sil, pos + d * w, up, right, half, half, oc)
	var mod := Color(1, 1, 1, alpha)
	if hull <= 0.0:
		mod = Color(0.34, 0.33, 0.33, alpha * 0.85)   # a wreck
	elif variant == "decoy":
		mod = Color(0.62, 0.64, 0.70, alpha)
	elif hull < DAMAGE_HULL:
		var dk: float = 1.0 - clampf((DAMAGE_HULL - hull) / DAMAGE_HULL, 0.0, 1.0) * 0.5
		mod = Color(dk, dk * 0.94, dk * 0.90, alpha)
	FxVisuals.quad(canvas, e["tex"], pos, up, right, half, half, mod)
	if hull > 0.0 and hull < SMOKE_HULL and length >= 20.0:
		_draw_damage(canvas, e, pos, up, right, length, hull, alpha)


# Smoke and sparks on a badly hit hull. Spots are fixed per hull type (hashed
# from its key), the flicker runs on the cosmetic clock.
static func _draw_damage(canvas: CanvasItem, e: Dictionary, pos: Vector2,
		up: Vector2, right: Vector2, length: float, hull: float, alpha: float) -> void:
	var t_now: float = FxVisuals.now()
	var h: int = String(e["key"]).hash()
	var spots: int = 2 if length < 40.0 else 4
	var sev: float = clampf((SMOKE_HULL - hull) / SMOKE_HULL, 0.0, 1.0)
	for i in spots:
		var hx: float = float((h >> (i * 5)) & 31) / 31.0 - 0.5
		var hy: float = float((h >> (i * 5 + 13)) & 31) / 31.0 - 0.5
		var spot: Vector2 = pos + right * hx * length * 0.35 + up * hy * length * 0.6
		var ph: float = fmod(t_now * 0.9 + float(i) * 0.37, 1.0)
		# Smoke puff drifting aft, growing and fading.
		var sr: float = maxf(1.5, length * 0.05) * (1.0 + ph * 1.6)
		canvas.draw_circle(spot - up * ph * length * 0.25, sr,
			Color(0.42, 0.40, 0.38, (0.35 + 0.25 * sev) * (1.0 - ph) * alpha))
		# Spark flicker.
		var fl: float = absf(sin(t_now * 11.0 + float(i) * 2.1 + float(h & 7)))
		if fl > 0.55:
			canvas.draw_circle(spot, maxf(0.8, length * 0.018),
				Color(1.0, 0.72, 0.30, fl * alpha))


# Engine glow at the sprite's nozzles (mounts.json), in the faction's exhaust
# look. thrust ~0 idle .. 1 cruise .. 1.3 boost; read from the unit's motion by
# the caller. `phase` varies the flicker per unit. No-op without a sprite or
# without engine mounts. plume_on = false draws only the nozzle glow.
# size_px is the hull's drawn length (as handed to draw_ship); 0 = full size.
static func draw_engines(canvas: CanvasItem, faction: int, unit_type: String,
		carrier_class: int, pos: Vector2, facing: float, thrust: float,
		alpha: float, phase: float, plume_on: bool = true, size_px: float = 0.0) -> void:
	var e: Dictionary = sprite_entry(faction, unit_type, carrier_class)
	if e.is_empty():
		return
	var m: Dictionary = e["mounts"]
	var engines: Array = m.get("engines", [])
	if engines.is_empty():
		return
	var length: float = size_px if size_px > 0.0 else float(e["len"])
	var side_px: float = length / SPRITE_FILL
	var up := Vector2(cos(facing), sin(facing))
	var right := Vector2(-up.y, up.x)
	var look: Dictionary = FxVisuals.engine_look(faction)
	var t_now: float = FxVisuals.now()
	if length < ENGINE_LOD_PX:
		# A few-px hull: one glow at the engine centroid, no plume.
		var c: Vector2 = e["eng_c"]
		FxVisuals.draw_engine_lod(canvas, look,
			pos + right * (c.x * side_px) - up * (c.y * side_px),
			float(e["eng_r"]) * side_px, thrust, alpha, phase, t_now)
		return
	var i: int = 0
	for n_v: Variant in engines:
		var n: Array = n_v
		var at: Vector2 = pos + right * (float(n[0]) * side_px) - up * (float(n[1]) * side_px)
		var r: float = float(n[2]) * side_px if n.size() > 2 else side_px * 0.03
		FxVisuals.draw_engine(canvas, look, at, -up, r, thrust, alpha,
			phase + float(i) * 1.7, t_now, plume_on)
		i += 1


# Screen point of the engines' centre (for exhaust trails), or `pos` when the
# hull has no sprite / no engine mounts. size_px as in draw_engines.
static func engine_anchor(faction: int, unit_type: String, carrier_class: int,
		pos: Vector2, facing: float, size_px: float = 0.0) -> Vector2:
	return entry_engine_anchor(sprite_entry(faction, unit_type, carrier_class),
		pos, facing, size_px)


# engine_anchor for an already-resolved sprite_entry (the centroid is cached
# in the entry, so this is one multiply).
static func entry_engine_anchor(e: Dictionary, pos: Vector2, facing: float,
		size_px: float = 0.0) -> Vector2:
	if e.is_empty() or int(e["eng_n"]) == 0:
		return pos
	var sy: float = (e["eng_c"] as Vector2).y
	var length: float = size_px if size_px > 0.0 else float(e["len"])
	return pos - Vector2(cos(facing), sin(facing)) * sy * length / SPRITE_FILL


# On-screen length of a hull as drawn at full size (sprite or not) — for
# effects that size to the ship (shield bubble, explosion); scale it with
# scale_for_zoom for the zoomed view.
static func drawn_length(unit_type: String, carrier_class: int = 1) -> float:
	return length_px(unit_type, carrier_class)


# ── Gun points ──────────────────────────────────────────────────────────────

# Screen point of a sim hardpoint on the drawn sprite. `local` is the
# hardpoint's offset from the hull centre in the sim's world units, in the
# hull's frame: Vector2(forward, right). `sim_len` is the hull's length in
# those same units; the offset keeps its fraction of the hull, so it lands on
# the painted gun at any zoom. Render only.
static func hardpoint_screen(pos: Vector2, facing: float, local: Vector2,
		sim_len: float, drawn_len: float) -> Vector2:
	if sim_len <= 0.0 or drawn_len <= 0.0:
		return pos
	var up := Vector2(cos(facing), sin(facing))
	var right := Vector2(-up.y, up.x)
	var k: float = drawn_len / sim_len
	return pos + up * (local.x * k) + right * (local.y * k)
