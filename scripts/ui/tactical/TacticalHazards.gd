extends RefCounted

# TacticalHazards — extracted from TacticalView.gd (pure structural move).
# All sim state stays on the view; this helper reads and writes it through
# `tv`. Code is moved verbatim apart from the tv. / TV. prefixes, so RNG draw
# order, iteration order and float expression order are unchanged.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")
const TUnit = TV.TUnit
const SimRand = preload("res://scripts/net/SimRandom.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func _apply_hazard_pushback(delta: float) -> void:
	# Asteroid fields repel capitals only; small craft fly through freely.
	if tv._asteroid_hazards.is_empty():
		return
	# Lazy 1s rebuild of capital-ID list. Robust against mid-mission spawn waves
	# (DEFEND reinforcements, CARRIER_STRIKE jump-ins) without instrumenting every
	# _units[u.id] = u site. Dead/erased ids are filtered at iteration time.
	if tv._capital_ids_built_until <= tv._mission_time:
		tv._capital_ids.clear()
		for u: TUnit in tv._units.values():
			if u.is_carrier:
				continue
			if not tv._is_capital(u):
				continue
			tv._capital_ids.append(u.id)
		tv._capital_ids_built_until = tv._mission_time + 1.0
	for id in tv._capital_ids:
		if not (id in tv._units):
			continue
		var a: TUnit = tv._units[id]
		if a.hull <= 0.0 or a.docked:
			continue
		if a.speed <= 0.0:
			continue
		var nudge := Vector2.ZERO
		for h in tv._asteroid_hazards:
			var hc: Vector2 = h["center"]
			var hr: float   = float(h["radius"]) + Balance.ASTEROID_PUSH_MARGIN
			var off := a.position - hc
			var d := off.length()
			if d > 0.01 and d < hr:
				nudge += off.normalized() * (hr - d) * 1.6
		if nudge != Vector2.ZERO:
			var max_push := a.speed * 0.6
			a.velocity += nudge.limit_length(max_push * delta * 4.0)


func _spawn_hazards() -> void:
	var rng := RandomNumberGenerator.new()
	# Deterministic (Agent #5): was rng.randomize(). A sector-load builder must
	# lay the identical battlefield on every lockstep peer, so the seed comes
	# from the sector + match seed instead of wall-clock entropy.
	rng.seed = SimRand.mix([tv._sector_seed(), 12])
	# Symmetric spawn corridors at both ends are kept hazard-free so neither
	# the player carrier (left) nor enemy capitals jumping in from the right
	# deploy inside a hazard. See docs/combat.md § Hazards.
	var x_min := 3680.0
	var x_max := TV.WORLD_W - 3680.0
	var y_min := 1130.0
	var y_max := TV.WORLD_H - 1130.0

	var nebula_count := rng.randi_range(2, 4)
	for _i in nebula_count:
		var center := Vector2(rng.randf_range(x_min, x_max), rng.randf_range(y_min, y_max))
		if not _hazard_spot_clear(center, 700.0):
			continue
		var radius := rng.randf_range(420.0, 720.0)
		var blobs: Array = []
		var blob_n := rng.randi_range(5, 9)
		for _b in blob_n:
			var off := Vector2(cos(rng.randf() * TAU), sin(rng.randf() * TAU)) \
				* rng.randf_range(0.0, radius * 0.55)
			var r := rng.randf_range(radius * 0.45, radius * 0.85)
			blobs.append({"off": off, "r": r})
		tv._hazards.append({
			"kind": "nebula",
			"center": center,
			"radius": radius,
			"blobs": blobs,
		})

	var field_count := rng.randi_range(1, 3)
	for _i in field_count:
		var center := Vector2(rng.randf_range(x_min, x_max), rng.randf_range(y_min, y_max))
		if not _hazard_spot_clear(center, 600.0):
			continue
		var radius := rng.randf_range(260.0, 460.0)
		var rocks: Array = []
		var rock_n := int(radius * 0.18)
		for _r in rock_n:
			# Bias toward edges for visual density
			var ang := rng.randf() * TAU
			var dist := sqrt(rng.randf()) * radius
			rocks.append({
				"off": Vector2(cos(ang), sin(ang)) * dist,
				"r":   rng.randf_range(1.4, 3.6),
			})
		tv._hazards.append({
			"kind": "asteroid",
			"center": center,
			"radius": radius,
			"rocks": rocks,
		})

	tv._asteroid_hazards.clear()
	for h in tv._hazards:
		if String(h["kind"]) == "asteroid":
			tv._asteroid_hazards.append(h)


func _hazard_spot_clear(center: Vector2, min_sep: float) -> bool:
	for h in tv._hazards:
		var hc: Vector2 = h["center"]
		var hr: float   = h["radius"]
		if center.distance_to(hc) < min_sep + hr:
			return false
	return true


func _in_nebula(pos: Vector2) -> bool:
	for h in tv._hazards:
		if String(h["kind"]) != "nebula":
			continue
		var c: Vector2 = h["center"]
		# Outer sphere check first; then per-blob for the irregular silhouette.
		var rr := float(h["radius"]) * 1.05
		if pos.distance_squared_to(c) > rr * rr:
			continue
		for b in h["blobs"]:
			var br := float(b["r"])
			if pos.distance_squared_to(c + (b["off"] as Vector2)) < br * br:
				return true
	return false
