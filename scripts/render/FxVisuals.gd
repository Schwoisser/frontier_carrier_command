extends RefCounted

# Image-sprite effects: engine glows, muzzle flashes, projectile heads, beams,
# cannon tracers, explosions, jump bursts and the Litany shield bubble. Specs:
# specs/sprite-assets.md §6, docs/rendering.md § Sprites. Reference it with
#   const FxVisuals = preload("res://scripts/render/FxVisuals.gd")
#
# RENDER ONLY. Nothing here is read by the sim, nothing here writes sim state,
# and the cosmetic time base (Time.get_ticks_msec) never feeds a sim read.
# Every texture lookup tolerates a missing file: the caller then keeps its
# procedural look, so a partial asset set always runs.
#
# Sizes are SCREEN px, like the procedural blips: the radar view draws ships
# and effects at a fixed on-screen size at every zoom.

const Factions = preload("res://scripts/data/Factions.gd")

const FX_DIR: String = "res://assets/sprites/fx/"

static var _tex: Dictionary = {}   # fx name → Texture2D or null
static var _UV: PackedVector2Array = PackedVector2Array([
	Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])


# ── Textures and the quad primitive ─────────────────────────────────────────

static func tex(fx_name: String) -> Texture2D:
	if not _tex.has(fx_name):
		var path: String = "%s%s.png" % [FX_DIR, fx_name]
		_tex[fx_name] = load(path) if ResourceLoader.exists(path) else null
	return _tex[fx_name]


# Draw `t` as a rotated quad: `up` is the screen direction of the image's top
# edge (a sprite's nose), `right` the image's +x. hw / hh are half extents in
# screen px. One draw_primitive, no transform state to reset.
static func quad(canvas: CanvasItem, t: Texture2D, c: Vector2, up: Vector2,
		right: Vector2, hw: float, hh: float, mod: Color) -> void:
	var rw: Vector2 = right * hw
	var uh: Vector2 = up * hh
	canvas.draw_primitive(PackedVector2Array([
		c - rw + uh, c + rw + uh, c + rw - uh, c - rw - uh]),
		PackedColorArray([mod, mod, mod, mod]), _UV, t)


# An unrotated square sprite centred on `c` (glows, bubbles, bursts).
static func blob(canvas: CanvasItem, t: Texture2D, c: Vector2, radius: float,
		mod: Color) -> void:
	canvas.draw_texture_rect(t, Rect2(c.x - radius, c.y - radius,
		radius * 2.0, radius * 2.0), false, mod)


static func now() -> float:
	return float(Time.get_ticks_msec()) * 0.001


# ── Faction looks ───────────────────────────────────────────────────────────

# Engine exhaust per faction (sprite-assets.md §6 engine_glow, tinted):
#   core / glow  inner and outer colour
#   plume        exhaust length in nozzle radii at full thrust
#   flicker      brightness wobble amplitude, hz its rate
#   ragged       noisy, uneven flicker per nozzle (Cave Cats)
#   ring         a soft ring pulses out of the nozzle (Lyceum)
const ENGINE: Dictionary = {
	Factions.Id.FEDERATION: {
		"core": Color(0.90, 0.96, 1.0), "glow": Color(0.40, 0.64, 1.0),
		"plume": 5.0, "flicker": 0.08, "hz": 21.0, "ragged": false, "ring": false},
	Factions.Id.CAVE_CATS: {
		"core": Color(1.0, 0.88, 0.58), "glow": Color(1.0, 0.52, 0.10),
		"plume": 4.0, "flicker": 0.40, "hz": 13.0, "ragged": true, "ring": false},
	Factions.Id.LYCEUM: {
		"core": Color(0.95, 0.88, 1.0), "glow": Color(0.64, 0.38, 1.0),
		"plume": 2.4, "flicker": 0.03, "hz": 1.5, "ragged": false, "ring": true},
	Factions.Id.LITANY: {
		"core": Color(0.86, 0.93, 1.0), "glow": Color(0.98, 0.82, 0.46),
		"plume": 3.2, "flicker": 0.05, "hz": 0.7, "ragged": false, "ring": false},
}

# Muzzle flash colour per faction.
const MUZZLE: Dictionary = {
	Factions.Id.FEDERATION: Color(1.0, 0.93, 0.68),
	Factions.Id.CAVE_CATS: Color(1.0, 0.64, 0.24),
	Factions.Id.LYCEUM: Color(0.82, 0.64, 1.0),
	Factions.Id.LITANY: Color(1.0, 0.88, 0.56),
}

# Cannon tracer tint per faction (the texture is yellow-white).
const TRACER_TINT: Dictionary = {
	Factions.Id.FEDERATION: Color(1.0, 1.0, 1.0),
	Factions.Id.CAVE_CATS: Color(1.0, 0.74, 0.42),
}

# Projectile head: on-screen canvas size in px (the 64² canvas, not the body).
const PROJ_PX: Dictionary = {
	"missile": 13.0, "rocket": 12.0, "torpedo": 17.0,
	"plasma_bolt": 13.0, "plasma_torpedo": 18.0,
}

# Explosion frames: name prefix, frame count, which frames are smoke (normal
# blend, softer), and the on-screen canvas size for each use.
const EXPLOSION_SMALL_FRAMES: int = 4
const EXPLOSION_CAPITAL_FRAMES: int = 6


static func engine_look(faction: int) -> Dictionary:
	return ENGINE.get(faction, ENGINE[Factions.DEFAULT])


static func muzzle_color(faction: int) -> Color:
	return MUZZLE.get(faction, MUZZLE[Factions.DEFAULT])


# The fx sprite for a projectile dict: its kind, its optional render "look"
# and the shooter's faction (render data stamped at spawn; default Federation).
static func projectile_sprite(p: Dictionary) -> String:
	var kind: String = String(p.get("kind", ""))
	if kind == "bolt":
		return "plasma_bolt"
	if String(p.get("look", "")) == "plasma":
		return "plasma_torpedo"
	if int(p.get("faction", Factions.DEFAULT)) == Factions.Id.CAVE_CATS:
		return "rocket"
	return "torpedo" if kind == "torpedo" else "missile"


# ── Engines ─────────────────────────────────────────────────────────────────

# One nozzle's exhaust. n = nozzle on screen, back = unit vector out of the
# nozzle (the ship's tail direction), r = nozzle radius in px, thrust 0..~1.3,
# alpha the ship's own alpha, phase varies the flicker phase per nozzle.
static func draw_engine(canvas: CanvasItem, look: Dictionary, n: Vector2,
		back: Vector2, r: float, thrust: float, alpha: float, phase: float,
		t_now: float, plume_on: bool) -> void:
	var g: Texture2D = tex("engine_glow")
	var amp: float = float(look["flicker"])
	var hz: float = float(look["hz"])
	var k: float
	if bool(look["ragged"]):
		# Two incommensurate waves plus a fast stutter: a rough, uneven burn.
		var w: float = sin(t_now * hz + phase * 3.1) * 0.5 \
			+ sin(t_now * hz * 2.37 + phase * 7.7) * 0.35 \
			+ sin(t_now * hz * 5.9 + phase * 1.3) * 0.15
		k = 1.0 + amp * w
	else:
		k = 1.0 + amp * sin(t_now * TAU * hz + phase * 2.3)
	var th: float = clampf(thrust, 0.0, 1.4)
	var core_c: Color = look["core"]
	var glow_c: Color = look["glow"]
	var rr: float = maxf(r, 1.3)
	if g == null:
		canvas.draw_circle(n, rr * 1.6 * k, Color(glow_c.r, glow_c.g, glow_c.b, 0.5 * alpha))
		canvas.draw_circle(n, rr * 0.8, Color(core_c.r, core_c.g, core_c.b, 0.9 * alpha))
		return
	# Plume: the glow stretched out behind the nozzle, longer with thrust.
	if plume_on and th > 0.05:
		var plen: float = rr * float(look["plume"]) * (0.35 + 0.65 * th) * k
		var side := Vector2(-back.y, back.x)
		quad(canvas, g, n + back * plen * 0.55, back, side, rr * 1.5, plen * 0.75,
			Color(glow_c.r, glow_c.g, glow_c.b, 0.55 * alpha * minf(1.0, th + 0.2)))
	# Halo and hot core at the nozzle.
	blob(canvas, g, n, rr * (2.6 + 1.0 * th) * k,
		Color(glow_c.r, glow_c.g, glow_c.b, (0.55 + 0.30 * th) * alpha))
	blob(canvas, g, n, rr * 1.25 * k,
		Color(core_c.r, core_c.g, core_c.b, 0.95 * alpha))
	if bool(look["ring"]):
		# A soft ring drifts out of the emitter and fades (Lyceum).
		var ph: float = fmod(t_now * 0.75 + phase * 0.37, 1.0)
		canvas.draw_arc(n, rr * (1.4 + 2.8 * ph), 0.0, TAU, 20,
			Color(glow_c.r, glow_c.g, glow_c.b, 0.45 * (1.0 - ph) * alpha), 1.0)


# Far-zoom engine glow: every nozzle of a few-px hull as one blob at the
# engine centroid (`r` = the nozzles' combined radius). One draw, no plume.
static func draw_engine_lod(canvas: CanvasItem, look: Dictionary, n: Vector2,
		r: float, thrust: float, alpha: float, phase: float, t_now: float) -> void:
	var k: float = 1.0 + float(look["flicker"]) * sin(t_now * TAU * float(look["hz"]) + phase * 2.3)
	var th: float = clampf(thrust, 0.0, 1.4)
	var glow_c: Color = look["glow"]
	var core_c: Color = look["core"]
	var c: Color = glow_c.lerp(core_c, 0.35)
	var rr: float = maxf(r, 1.0) * (1.8 + 0.8 * th) * k
	var g: Texture2D = tex("engine_glow")
	if g == null:
		canvas.draw_circle(n, rr * 0.5, Color(c.r, c.g, c.b, 0.8 * alpha))
		return
	blob(canvas, g, n, rr, Color(c.r, c.g, c.b, (0.75 + 0.2 * th) * alpha))


# ── Weapons ─────────────────────────────────────────────────────────────────

# A short star-burst at a muzzle; `a` 0..1 is what is left of the flash.
static func draw_muzzle(canvas: CanvasItem, at: Vector2, faction: int,
		size_px: float, a: float) -> void:
	var g: Texture2D = tex("engine_glow")
	var c: Color = muzzle_color(faction)
	if g == null:
		canvas.draw_circle(at, size_px * 0.5 * a, Color(c.r, c.g, c.b, a))
		return
	blob(canvas, g, at, size_px * (0.6 + 0.4 * a), Color(c.r, c.g, c.b, 0.85 * a))
	blob(canvas, g, at, size_px * 0.4, Color(1, 1, 1, a))


# A projectile head sprite pointing along `dir`. Returns false when the
# sprite is missing so the caller can keep its procedural head.
static func draw_projectile(canvas: CanvasItem, p: Dictionary, sp: Vector2,
		dir: Vector2, mul: float) -> bool:
	var sprite: String = projectile_sprite(p)
	var t: Texture2D = tex(sprite)
	if t == null:
		return false
	var half: float = float(PROJ_PX.get(sprite, 13.0)) * 0.5 * mul
	quad(canvas, t, sp, dir, Vector2(-dir.y, dir.x), half, half, Color.WHITE)
	return true


# Cannon tracer (Federation, Cave Cats): a bright streak running from muzzle
# to impact over the tracer's life. `prog` 0..1 is how far it has flown.
static func draw_cannon_tracer(canvas: CanvasItem, a: Vector2, b: Vector2,
		prog: float, width: float, faction: int, alpha: float) -> bool:
	var t: Texture2D = tex("cannon_tracer")
	if t == null:
		return false
	var d: Vector2 = b - a
	var dist: float = d.length()
	if dist < 0.5:
		return true
	var dir: Vector2 = d / dist
	var len_px: float = clampf(dist * 0.45, 6.0, 16.0)
	var head: Vector2 = a + d * clampf(0.15 + prog * 0.85, 0.0, 1.0)
	var tint: Color = TRACER_TINT.get(faction, Color.WHITE)
	quad(canvas, t, head - dir * len_px * 0.5, dir, Vector2(-dir.y, dir.x),
		maxf(1.6, width * 1.6), len_px * 0.5,
		Color(tint.r, tint.g, tint.b, alpha))
	return true


# Lyceum lance: beam_segment stretched muzzle → target (its rows are
# identical, so one quad stretches cleanly).
static func draw_beam(canvas: CanvasItem, a: Vector2, b: Vector2,
		width: float, alpha: float) -> bool:
	var t: Texture2D = tex("beam_segment")
	if t == null:
		return false
	var d: Vector2 = b - a
	var dist: float = d.length()
	if dist < 0.5:
		return true
	var dir: Vector2 = d / dist
	quad(canvas, t, (a + b) * 0.5, dir, Vector2(-dir.y, dir.x),
		maxf(2.0, width * 2.2), dist * 0.5, Color(1, 1, 1, alpha))
	var g: Texture2D = tex("engine_glow")
	if g != null:
		var c: Color = MUZZLE[Factions.Id.LYCEUM]
		blob(canvas, g, b, 3.0 + width * 1.5, Color(c.r, c.g, c.b, 0.8 * alpha))
	return true


# ── Explosions, jumps, shields ──────────────────────────────────────────────

# Explosion flipbook. `t` 0..1 through the effect; neighbouring frames are
# cross-faded. `size_px` is the on-screen canvas size. Returns false when the
# frames are missing.
static func draw_explosion(canvas: CanvasItem, sp: Vector2, t: float,
		capital: bool, size_px: float, rot: float) -> bool:
	var n: int = EXPLOSION_CAPITAL_FRAMES if capital else EXPLOSION_SMALL_FRAMES
	var prefix: String = "explosion_capital_" if capital else "explosion_small_"
	var f: float = clampf(t, 0.0, 0.999) * float(n)
	var i0: int = int(f)
	var frac: float = f - float(i0)
	var t0: Texture2D = tex("%s%d" % [prefix, i0 + 1])
	if t0 == null:
		return false
	var up := Vector2(cos(rot), sin(rot))
	var right := Vector2(-up.y, up.x)
	var half: float = size_px * 0.5 * (0.85 + 0.25 * t)
	# Late frames fade out with the effect.
	var fade: float = clampf((1.0 - t) * 2.2, 0.0, 1.0)
	quad(canvas, t0, sp, up, right, half, half, Color(1, 1, 1, (1.0 - frac) * fade))
	if i0 + 1 < n and frac > 0.02:
		var t1: Texture2D = tex("%s%d" % [prefix, i0 + 2])
		if t1 != null:
			quad(canvas, t1, sp, up, right, half, half, Color(1, 1, 1, frac * fade))
	return true


static func draw_jump_flash(canvas: CanvasItem, sp: Vector2, radius: float,
		alpha: float) -> void:
	var t: Texture2D = tex("jump_flash")
	if t != null:
		blob(canvas, t, sp, radius, Color(1, 1, 1, alpha))


# The Litany aegis lighting up as it takes a hit. `a` 0..1 fades it out.
static func draw_shield_hit(canvas: CanvasItem, sp: Vector2, radius: float,
		a: float) -> void:
	var t: Texture2D = tex("shield_bubble")
	if t != null:
		blob(canvas, t, sp, radius * (1.0 + 0.08 * (1.0 - a)), Color(1, 1, 1, 0.9 * a))
