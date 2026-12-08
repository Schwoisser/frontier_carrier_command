extends Node2D

# Painted space backdrop for the tactical view: a few parallax layers per
# REGION of space, and a region per strategic sector. Specs:
# specs/backgrounds.md, docs/rendering.md § Space backdrop. Reference it with
#   const SpaceBackdrop = preload("res://scripts/render/SpaceBackdrop.gd")
#
# RENDER ONLY. The region of a sector is derived from synchronized campaign
# data (campaign seed, sector positions, the HQ flag), so every client and
# every save shows the same sky — but nothing in the sim may read it, it is
# not part of compute_state_hash, and no hazard, sensor or movement rule
# depends on it. cam_pos / cam_zoom / wall-clock time here never feed a sim
# read.
#
# It is a child node drawn BEHIND its parent (show_behind_parent) because the
# tiled layers need texture_repeat, which is per canvas item and would bleed
# the edges of ship and fx sprites if it were set on TacticalView itself. A
# side effect: its draw commands are kept by the renderer and only re-issued
# when the camera, the sector or a crossfade changes.
#
# Layers, far to near (screen = 1280 x 720):
#   far   opaque tile, the sky colour of the region        1 quad
#   body  one big object (planet, star, galaxy), optional  1 quad
#   mid   transparent gas / dust tile                      1 quad
# The parent draws its procedural star layers on top of all three.

enum Region { DEEP_VOID, AZURE_NEBULA, EMBER_NEBULA, CORE_GLOW, ICE_CLUSTER,
	GIANT_EDGE, VOID_RIFT }
const COUNT: int = 7

const DIR: String = "res://assets/backgrounds/"
const SCREEN := Vector2(1280.0, 720.0)
const CENTER := Vector2(640.0, 360.0)
# The zoom at which every layer is drawn at its base scale (the game's default
# camera zoom). Away from it a layer scales by (zoom / REF_ZOOM) ^ its `zoom`
# exponent — far layers barely react, nearer ones react more.
const REF_ZOOM: float = 0.16
const FADE_TIME: float = 0.9

# Parallax per layer: `pan` = layer px moved per world px of camera travel at
# REF_ZOOM (the play field itself moves REF_ZOOM px), `zoom` = the exponent
# above, `scale` = screen px per texel at REF_ZOOM. Kept low enough that every
# layer still moves slower than the play field at the widest zoom (0.045).
const LAYER_FAR: Dictionary = {"pan": 0.012, "zoom": 0.10, "scale": 1.5}
const LAYER_BODY: Dictionary = {"pan": 0.020, "zoom": 0.18}
const LAYER_MID: Dictionary = {"pan": 0.034, "zoom": 0.30, "scale": 1.9}

# One entry per Region, same order. far / mid / body_mod tint the layers (keep
# them dim: ships, side outlines, beams and the HUD have to read on top).
# body_px = the body's on-screen size at REF_ZOOM; a region without "body_px"
# has no body. body_chance = share of that region's sectors that show it.
const REGIONS: Array = [
	{"id": "deep_void", "name": "Deep Void",
		"far": Color(0.80, 0.80, 0.80), "mid": Color(1, 1, 1, 0.40),
		"body_px": 260.0, "body_mod": Color(1, 1, 1, 0.50), "body_chance": 0.7},
	{"id": "azure_nebula", "name": "Azure Nebula",
		"far": Color(0.60, 0.60, 0.60), "mid": Color(1, 1, 1, 0.38),
		"body_px": 240.0, "body_mod": Color(0.42, 0.42, 0.42), "body_chance": 0.5},
	{"id": "ember_nebula", "name": "Ember Nebula",
		"far": Color(0.50, 0.50, 0.50), "mid": Color(1, 1, 1, 0.34),
		"body_px": 300.0, "body_mod": Color(1, 1, 1, 0.42), "body_chance": 0.6},
	{"id": "core_glow", "name": "Core Glow",
		"far": Color(0.42, 0.42, 0.42), "mid": Color(1, 1, 1, 0.28)},
	{"id": "ice_cluster", "name": "Ice Cluster",
		"far": Color(0.65, 0.65, 0.65), "mid": Color(1, 1, 1, 0.30),
		"body_px": 300.0, "body_mod": Color(1, 1, 1, 0.36), "body_chance": 0.7},
	{"id": "giant_edge", "name": "Giant's Edge",
		"far": Color(0.80, 0.80, 0.80), "mid": Color(1, 1, 1, 0.34),
		"body_px": 540.0, "body_mod": Color(0.36, 0.36, 0.36), "body_chance": 1.0},
	{"id": "void_rift", "name": "Void Rift",
		"far": Color(0.72, 0.72, 0.72), "mid": Color(1, 1, 1, 0.45),
		"body_px": 360.0, "body_mod": Color(1, 1, 1, 0.65), "body_chance": 0.6},
]

static var _tex: Dictionary = {}       # "region/layer" → Texture2D or null
static var _sets: Dictionary = {}      # region → {far, mid, body} (null = no art)

# Master switch (tools, perf A/B). Off → the parent draws its procedural sky.
static var enabled: bool = true


# ── Region mapping (pure, static, render only) ──────────────────────────────

static func region_id(region: int) -> String:
	return String(REGIONS[clampi(region, 0, COUNT - 1)]["id"])


static func region_name(region: int) -> String:
	return String(REGIONS[clampi(region, 0, COUNT - 1)]["name"])


# A stable integer mix (no engine hash(): its value for a given input is not
# promised across versions, and saves outlive versions).
static func _mix(a: int, b: int) -> int:
	var h: int = (a * 0x9E3779B1 + b * 0x85EBCA6B + 0x27D4EB2F) & 0x7FFFFFFF
	h = ((h ^ (h >> 15)) * 0x2C1B3C6D) & 0x7FFFFFFF
	h = ((h ^ (h >> 12)) * 0x297A2D39) & 0x7FFFFFFF
	return h ^ (h >> 15)


# The region of every sector of a map: Array-of-SectorData + campaign seed →
# one Region per sector index.
#
# Regions are contiguous patches of the war map. COUNT anchor sectors are
# picked — the HQ first, then each time the sector farthest from all anchors
# so far — and every sector takes the region of its nearest anchor. The HQ's
# patch is always GIANT_EDGE (the home system); the other anchors get the
# remaining regions in a seed-shuffled order. A map with at least COUNT
# sectors therefore shows every region. Positions are rounded to whole units
# first, so a save round-trip cannot move a sector across a border.
static func region_map(sectors: Array, seed_val: int) -> PackedInt32Array:
	var n: int = sectors.size()
	var out := PackedInt32Array()
	out.resize(n)
	if n == 0:
		return out
	var px := PackedInt32Array()
	var py := PackedInt32Array()
	px.resize(n)
	py.resize(n)
	var hq: int = 0
	for i in n:
		var s: SectorData = sectors[i]
		px[i] = roundi(s.position.x)
		py[i] = roundi(s.position.y)
		if s.is_hq:
			hq = i
	# Region order for the anchors: GIANT_EDGE, then a seeded shuffle of the rest.
	var order: Array[int] = []
	for r in COUNT:
		if r != Region.GIANT_EDGE:
			order.append(r)
	for i in range(order.size() - 1, 0, -1):
		var j: int = _mix(seed_val, i) % (i + 1)
		var t: int = order[i]
		order[i] = order[j]
		order[j] = t
	order.push_front(Region.GIANT_EDGE)
	# Farthest-point anchors. near[i] = squared distance to the closest anchor.
	var near := PackedInt64Array()
	near.resize(n)
	near.fill(0x7FFFFFFFFFFF)
	var anchor: int = hq
	for a in mini(COUNT, n):
		var far_i: int = -1
		var far_d: int = -1
		for i in n:
			var dx: int = px[i] - px[anchor]
			var dy: int = py[i] - py[anchor]
			var d: int = dx * dx + dy * dy
			if d < near[i]:       # strict: ties keep the earlier anchor
				near[i] = d
				out[i] = order[a]
			if near[i] > far_d:   # strict: ties keep the lower index
				far_d = near[i]
				far_i = i
		anchor = far_i
	return out


# The region of one sector of the running campaign. -1 or a stale index (the
# standalone / test paths) still answers, from the index alone.
static func region_for_sector(sector_idx: int) -> int:
	var sectors: Array = WarStateManager.sectors
	if sector_idx < 0 or sector_idx >= sectors.size():
		return _mix(int(WarStateManager.campaign_seed), sector_idx) % COUNT
	return region_map(sectors, int(WarStateManager.campaign_seed))[sector_idx]


# Per-sector look inside a region (layer offsets, where the body sits), so two
# sectors of one region are not the same picture.
static func sector_variant(sector_idx: int) -> int:
	return _mix(int(WarStateManager.campaign_seed) ^ 0x5BD1E995, sector_idx)


# ── Textures ────────────────────────────────────────────────────────────────

static func tex(region: int, layer: String) -> Texture2D:
	var key: String = "%s/%s" % [region_id(region), layer]
	if not _tex.has(key):
		var path: String = "%s%s.png" % [DIR, key]
		_tex[key] = load(path) if ResourceLoader.exists(path) else null
	return _tex[key]


# A region can be drawn when its far tile exists; mid and body are optional.
static func has_art(region: int) -> bool:
	return tex(region, "far") != null


static func _set_for(region: int) -> Dictionary:
	if not _sets.has(region):
		_sets[region] = {"far": tex(region, "far"), "mid": tex(region, "mid"),
			"body": tex(region, "body") if REGIONS[region].has("body_px") else null}
	return _sets[region]


# ── The node ────────────────────────────────────────────────────────────────

var _cam: Vector2 = Vector2.ZERO
var _zoom: float = REF_ZOOM
var _sector: int = -2            # last sector passed to update_view
var _region: int = -1            # region on screen (-1 = none: parent draws its own sky)
var _variant: int = 0
var _prev_region: int = -1       # fading out
var _prev_variant: int = 0
var _fade: float = 0.0           # 1 → 0 while _prev_region fades out


func _init() -> void:
	show_behind_parent = true
	texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	set_process(false)


# The parent's hook, once per frame from its background pass. Returns true
# when the backdrop covers the screen (the parent then skips its own clear and
# its procedural galaxies). Redraws only when something changed.
func update_view(cam_pos: Vector2, cam_zoom: float, sector_idx: int) -> bool:
	if not enabled:
		if _region >= 0:
			_region = -1
			_prev_region = -1
			_sector = -2
			queue_redraw()
		return false
	if sector_idx != _sector:
		var first: bool = _sector == -2
		_sector = sector_idx
		show_region(region_for_sector(sector_idx), sector_variant(sector_idx), first)
	if _region < 0:
		return false
	if cam_pos != _cam or cam_zoom != _zoom:
		_cam = cam_pos
		_zoom = cam_zoom
		queue_redraw()
	return true


# Switch to `region` (crossfading from the current one unless `instant`). A
# region without art leaves the backdrop off.
func show_region(region: int, variant: int, instant: bool = false) -> void:
	var next: int = region if (region >= 0 and region < COUNT and has_art(region)) else -1
	if next == _region and variant == _variant:
		return
	if instant or _region < 0 or next < 0:
		_prev_region = -1
		_fade = 0.0
	else:
		_prev_region = _region
		_prev_variant = _variant
		_fade = 1.0
		set_process(true)
	_region = next
	_variant = variant
	queue_redraw()


func current_region() -> int:
	return _region


func _process(delta: float) -> void:
	_fade = maxf(0.0, _fade - delta / FADE_TIME)
	if _fade <= 0.0:
		_prev_region = -1
		set_process(false)
	queue_redraw()


func _draw() -> void:
	if _region < 0:
		return
	_draw_region(_region, _variant, 1.0)
	if _prev_region >= 0 and _fade > 0.0:
		# Smoothstep the outgoing sky over the new one.
		_draw_region(_prev_region, _prev_variant, _fade * _fade * (3.0 - 2.0 * _fade))


func _draw_region(region: int, variant: int, alpha: float) -> void:
	var cfg: Dictionary = REGIONS[region]
	var art: Dictionary = _set_for(region)
	var z: float = maxf(_zoom, 0.001) / REF_ZOOM
	var far_mod: Color = cfg["far"]
	_draw_tile(art["far"], LAYER_FAR, z, variant & 0x3FF, (variant >> 10) & 0x3FF,
		Color(far_mod.r, far_mod.g, far_mod.b, alpha))
	var body: Texture2D = art["body"]
	if body != null and float((variant >> 20) & 0xFF) / 255.0 <= float(cfg["body_chance"]):
		var bm: Color = cfg["body_mod"]
		_draw_body(body, float(cfg["body_px"]), z, variant,
			Color(bm.r, bm.g, bm.b, bm.a * alpha))
	var mid: Texture2D = art["mid"]
	if mid != null:
		var mm: Color = cfg["mid"]
		_draw_tile(mid, LAYER_MID, z, (variant >> 7) & 0x3FF, (variant >> 3) & 0x3FF,
			Color(mm.r, mm.g, mm.b, mm.a * alpha))


# One screen-filling quad of a repeating texture. The layer's own camera sits
# at cam * pan; the screen shows SCREEN / (zs * scale) texels around it.
func _draw_tile(t: Texture2D, layer: Dictionary, z: float, off_x: int, off_y: int,
		mod: Color) -> void:
	var zs: float = pow(z, float(layer["zoom"])) * float(layer["scale"])
	var size: Vector2 = SCREEN / zs
	var mid_texel: Vector2 = _cam * (float(layer["pan"]) / float(layer["scale"])) \
		+ Vector2(off_x, off_y)
	draw_texture_rect_region(t, Rect2(Vector2.ZERO, SCREEN),
		Rect2(mid_texel - size * 0.5, size), mod)


# The body sits at a fixed spot of its layer, picked per sector so it is on or
# near the screen from anywhere on the map: within the layer camera's travel
# range (the world is ~19800 x 14140) plus a margin.
func _draw_body(t: Texture2D, px: float, z: float, variant: int, mod: Color) -> void:
	var pan: float = float(LAYER_BODY["pan"])
	var zs: float = pow(z, float(LAYER_BODY["zoom"]))
	var fx: float = float((variant >> 4) & 0xFF) / 255.0
	var fy: float = float((variant >> 12) & 0xFF) / 255.0
	var spot := Vector2(lerpf(-380.0, 380.0, fx) + 9900.0 * pan,
		lerpf(-200.0, 200.0, fy) + 7070.0 * pan)
	var size: float = px * lerpf(0.85, 1.2, float((variant >> 16) & 0xF) / 15.0) * zs
	var c: Vector2 = CENTER + (spot - _cam * pan) * zs
	if c.x + size * 0.5 < 0.0 or c.x - size * 0.5 > SCREEN.x \
			or c.y + size * 0.5 < 0.0 or c.y - size * 0.5 > SCREEN.y:
		return
	draw_texture_rect(t, Rect2(c.x - size * 0.5, c.y - size * 0.5, size, size), false, mod)
