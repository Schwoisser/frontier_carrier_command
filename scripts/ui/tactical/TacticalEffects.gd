extends RefCounted

# Transient visual state, explosions, jumps and hit flashes for this sector.

const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV
var flashes: Array = []
var explosions: Array = []   # [{pos, ttl, life, scale, capital, debris[]}]
var jump_flashes: Array = [] # [{pos, ttl, life}] — F8 jump-in flash
var tracers: Array = []
var carrier_hit_flash: float = 0.0
var jump_fx: Array = []
var shield_seen: Dictionary = {}       # unit id → shield points last frame
var shield_hit_at: Dictionary = {}     # unit id → FxVisuals.now() of the hit


func _init(view: TV) -> void:
	tv = view


# Impact-tier explosion for missile/torpedo hits. Smaller and shorter than the
# unit-death tiers; no debris on missile, light debris on torpedo. `kind` is
# "missile" or "torpedo".
func _spawn_impact_explosion(pos: Vector2, kind: String) -> void:
	var life: float
	var scale: float
	var debris: Array = []
	if kind == "torpedo":
		life = 0.50
		scale = 1.10
		# Light debris — 3 short arcs. Smaller spread than a capital kill.
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for i in 3:
			var a: float = rng.randf() * TAU
			var d: float = scale * (16.0 + rng.randf() * 6.0)
			debris.append(Vector2(cos(a), sin(a)) * d)
	else:
		life = 0.30
		scale = 0.85
	explosions.append({
		"pos": pos,
		"ttl": life,
		"life": life,
		"scale": scale,
		"capital": false,
		"debris": debris,
		"kind": kind,    # "missile" / "torpedo" routes to impact-tier rendering
		"rot": fposmod(pos.x * 0.013 + pos.y * 0.029, TAU),   # sprite spin
	})


func _spawn_explosion(unit: TV.TUnit) -> void:
	# Geometry mirrors SVG §6 F4/F5 — radii are baked into _draw_world(); the
	# `scale` factor converts SVG units → in-game pixels (≈2×, as elsewhere).
	var capital := unit.is_carrier or unit.unit_type == "carrier" \
		or unit.unit_type == "support_carrier" \
		or unit.unit_type == "cruiser" or unit.unit_type == "destroyer"
	# Lives long enough for the explosion sprite frames to play out (render
	# only — nothing in the sim waits on _explosions).
	var life: float = 1.30 if capital else 0.70
	var scale: float = 1.7 if capital else 1.5
	var debris: Array = []
	if capital:
		var rng := RandomNumberGenerator.new()
		rng.randomize()
		for i in 6:
			var a: float = rng.randf() * TAU
			# SVG F5 debris sit between r≈30–40 (outside outermost ring); scale
			# matches ring radii so debris drift past the ACC@0.25 ring tip.
			var d: float = scale * (32.0 + rng.randf() * 10.0)
			debris.append(Vector2(cos(a), sin(a)) * d)
	explosions.append({
		"pos": unit.position,
		"ttl": life,
		"life": life,
		"scale": scale,
		"capital": capital,
		"debris": debris,
		"kind": "death",
		# Sprite flipbook: on-screen size from the hull's draw length, and a
		# fixed spin so neighbouring kills don't look stamped.
		"size": TV.ShipVisuals.drawn_length(
			"CARRIER" if unit.is_carrier else unit.unit_type,
			int(GameManager.carrier_class)) * (1.35 if capital else 2.0),
		"rot": fposmod(float(unit.id) * 1.37, TAU),
	})


# Explosion flipbook sprite for one _explosions entry. Returns false when the
# frames are missing (the procedural rings draw instead). Render only.
func _draw_explosion_sprite(e: Dictionary, sp: Vector2, t: float, ekind: String) -> bool:
	var capital: bool = bool(e.get("capital", false))
	var size_px: float
	match ekind:
		"torpedo": size_px = 26.0
		"missile": size_px = 16.0
		_: size_px = TV.ShipVisuals.scale_for_zoom(
			float(e.get("size", 90.0 if capital else 34.0)), tv.cam_zoom)
	return TV.FxVisuals.draw_explosion(tv, sp, t, capital, size_px,
		float(e.get("rot", 0.0)))


func _jump_in(pos: Vector2) -> void:
	# F8 spec ≈ 6 frames at 60 fps → 0.10 s; runs until decayed by _process.
	jump_flashes.append({"pos": pos, "ttl": 0.10, "life": 0.10})


# A hardpoint's offset from its hull's centre in the sim (world units), in the
# hull's frame: Vector2(forward, right). Stamped on tracers and projectiles
# for the muzzle flash; render only — the sim never reads it back.
func _hp_local(unit: TV.TUnit, muzzle: Vector2) -> Vector2:
	var d: Vector2 = muzzle - unit.position
	var fwd := Vector2(cos(unit.facing), sin(unit.facing))
	return Vector2(d.dot(fwd), d.dot(Vector2(-fwd.y, fwd.x)))


# Spawn a jump FX burst at a world position. kind="departure" (carrier leaving)
# or "arrival" (carrier dropping in). Plays the shared jump tone.
func spawn_jump_fx(world_pos: Vector2, kind: String) -> void:
	jump_fx.append({
		"pos": world_pos,
		"ttl": Style.JUMP_FX_LIFE,
		"life": Style.JUMP_FX_LIFE,
		"kind": kind,
	})
	if SoundManager:
		SoundManager.jump_tone()


func tick(delta: float) -> void:
	tv._decay_ttl_list(tracers, delta)
	tv._decay_ttl_list(flashes, delta)
	tv._decay_ttl_list(explosions, delta)
	tv._decay_ttl_list(jump_flashes, delta)
	tv._decay_ttl_list(jump_fx, delta)
	if carrier_hit_flash > 0.0:
		carrier_hit_flash = maxf(0.0, carrier_hit_flash - delta * 1.8)
