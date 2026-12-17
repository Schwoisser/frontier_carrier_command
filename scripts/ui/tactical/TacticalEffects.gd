extends RefCounted

# Transient visual state, explosions, jumps and hit flashes for this sector.

const Weapons = preload("res://scripts/data/Weapons.gd")
const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const FxVisuals = preload("res://scripts/render/FxVisuals.gd")

var tv: TV
# Hit flash records {pos, ttl}
var flashes: Array = []
var explosions: Array = []   # [{pos, ttl, life, scale, capital, debris[]}]
var jump_flashes: Array = [] # [{pos, ttl, life}] — F8 jump-in flash

# Cannon tracers — short fading lines from shooter to target at fire-time.
var tracers: Array = []

# Full-screen red vignette when carrier takes damage
var carrier_hit_flash: float = 0.0

# Jump FX (Part 10) — world-anchored hyperspace burst transient, ticked via
# _decay_ttl_list and drawn in _draw_world. Each entry:
#   {pos: Vector2, ttl: float, life: float, kind: String}  kind="arrival"/"departure"
# Streak geometry mirrors JumpTransition; see _draw_jump_fx.
var jump_fx: Array = []
const JUMP_FX_LIFE := 0.7

# Litany aegis: when the unit's shield points ("sh", Litany.K_SHIELD) drop
# since the last frame, the shield_bubble sprite lights up around the hull for
# SHIELD_HIT_FX seconds. Render only: reads the sim, writes render dicts.
const SHIELD_HIT_FX: float = 0.35
var shield_seen: Dictionary = {}       # unit id → shield points last frame
var shield_hit_at: Dictionary = {}     # unit id → FxVisuals.now() of the hit


func _init(view: TV) -> void:
	tv = view


# A hardpoint's offset from its hull's centre in the sim (world units), in the
# hull's frame: Vector2(forward, right). Stamped on tracers and projectiles
# for the muzzle flash; render only — the sim never reads it back.
func hardpoint_offset(unit: TUnit, muzzle: Vector2) -> Vector2:
	var d: Vector2 = muzzle - unit.position
	var fwd := Vector2(cos(unit.facing), sin(unit.facing))
	return Vector2(d.dot(fwd), d.dot(Vector2(-fwd.y, fwd.x)))


# The renderer chooses the local side colour and draws the muzzle flash.
func cannon_tracer(attacker: TUnit, weapon: Dictionary, muzzle: Vector2, endpoint: Vector2) -> void:
	var variant_id := String(weapon.get("variant_id", ""))
	var slot_class := String(weapon.get("slot_class", ""))
	var fx := Style._variant_fx(variant_id)
	var base_width := float(Style._CANNON_BASE_WIDTH.get(slot_class, 1.0))
	tracers.append({
		"from": muzzle, "to": endpoint,
		"ttl": Weapons.TRACER_LIFE, "life": Weapons.TRACER_LIFE,
		"team": attacker.team, "variant_id": variant_id,
		"width": base_width * float(fx.get("width_mul", 1.0)),
		"faction": attacker.faction,
		"src": attacker.id, "hp": hardpoint_offset(attacker, muzzle),
	})


# Use procedural rings if the flipbook frames are missing.
func _draw_explosion_sprite(e: Dictionary, sp: Vector2, t: float, ekind: String) -> bool:
	var capital: bool = bool(e.get("capital", false))
	var size_px: float
	match ekind:
		"torpedo": size_px = 26.0
		"missile": size_px = 16.0
		_: size_px = ShipVisuals.scale_for_zoom(
			float(e.get("size", 90.0 if capital else 34.0)), tv.cam_zoom)
	return FxVisuals.draw_explosion(tv, sp, t, capital, size_px,
		float(e.get("rot", 0.0)))


# Spawn a jump FX burst at a world position. kind="departure" (carrier leaving)
# or "arrival" (carrier dropping in). Plays the shared jump tone.
func spawn_jump_fx(world_pos: Vector2, kind: String) -> void:
	jump_fx.append({
		"pos": world_pos,
		"ttl": JUMP_FX_LIFE,
		"life": JUMP_FX_LIFE,
		"kind": kind,
	})
	if SoundManager:
		SoundManager.jump_tone()


# Radial streak burst + expanding ring, world-anchored and scaled by cam_zoom.
# Mirrors the JumpTransition streak field (rays from a small central radius);
# arrival converges inward, departure flies outward. Drawn from _draw_world.
func _draw_jump_fx() -> void:
	for fx in jump_fx:
		var sp := tv.w2s(fx["pos"] as Vector2)
		if not tv._on_screen(sp, 220.0):
			continue
		var t: float = clampf(float(fx["ttl"]) / float(fx["life"]), 0.0, 1.0)  # 1→0
		var prog := 1.0 - t                                                    # 0→1
		var kind := String(fx["kind"])
		var col := Style.C_ACCENT
		var z := tv.cam_zoom
		# The jump_flash sprite under the streaks: a burst that blooms and fades.
		FxVisuals.draw_jump_flash(tv, sp,
			maxf(36.0, 300.0 * z) * (0.55 + 0.6 * prog), t * t)
		# Radial streaks — 24 rays. Departure: streaks fly outward as prog rises.
		# Arrival: streaks rush inward (start far, converge on the point).
		var rays := 24
		var swirl := prog * 0.6
		for i in rays:
			var ang: float = (float(i) / float(rays)) * TAU + swirl
			var dir := Vector2(cos(ang), sin(ang))
			var inner_r: float
			var outer_r: float
			if kind == "arrival":
				# Rush in: outer edge collapses toward the centre.
				inner_r = (60.0 + (1.0 - prog) * 520.0) * z
				outer_r = inner_r + (140.0 * t + 30.0) * z
			else:
				# Fly out: streaks extend away from the centre.
				inner_r = (40.0 + prog * 420.0) * z
				outer_r = inner_r + (160.0 * t + 30.0) * z
			var a: float = t * (0.16 + float(i % 4) * 0.12)
			var p1 := sp + dir * inner_r
			var p2 := sp + dir * outer_r
			tv.draw_line(p1, p2, Color(col.r, col.g, col.b, a), maxf(0.8, 1.4 * z * 6.0))
		# Expanding ring — bright early, fades out.
		var ring_r: float = (24.0 + prog * 220.0) * z
		tv.draw_arc(sp, ring_r, 0.0, TAU, 40,
			Color(col.r, col.g, col.b, 0.55 * t), maxf(0.8, 1.2))
		# White core flash, strongest at spawn.
		tv.draw_circle(sp, maxf(2.0, 14.0 * z) * (0.4 + t * 0.6),
			Color(1, 1, 1, 0.5 * t))


func clear_sector() -> void:
	tracers.clear()
	flashes.clear()
	explosions.clear()
	shield_seen.clear()
	shield_hit_at.clear()
	jump_flashes.clear()
	jump_fx.clear()


func tick(delta: float) -> void:
	tv._decay_ttl_list(tracers, delta)
	tv._decay_ttl_list(flashes, delta)
	tv._decay_ttl_list(explosions, delta)
	tv._decay_ttl_list(jump_flashes, delta)
	tv._decay_ttl_list(jump_fx, delta)
	if carrier_hit_flash > 0.0:
		carrier_hit_flash = maxf(0.0, carrier_hit_flash - delta * 1.8)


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


func _spawn_explosion(unit: TUnit) -> void:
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
		"size": ShipVisuals.drawn_length(
			"CARRIER" if unit.is_carrier else unit.unit_type,
			int(GameManager.carrier_class)) * (1.35 if capital else 2.0),
		"rot": fposmod(float(unit.id) * 1.37, TAU),
	})


func _jump_in(pos: Vector2) -> void:
	# F8 spec ≈ 6 frames at 60 fps → 0.10 s; runs until decayed by _process.
	jump_flashes.append({"pos": pos, "ttl": 0.10, "life": 0.10})
