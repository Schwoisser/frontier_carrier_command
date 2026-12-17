extends RefCounted

# Lockstep peers compare the same fields in the same order. Keep presentation
# state out of the inputs, and preserve the quantization when adding fields.
const SimRand = preload("res://scripts/net/SimRandom.gd")
const TUnit = preload("res://scripts/ui/tactical/TacticalUnit.gd")


static func compute(sim_tick: int, units: Dictionary, proj_next_id: int, projectiles: Array) -> int:
	var ids: Array = units.keys()
	ids.sort()
	# Quantize facing to 1/1000 rad brackets so float jitter below sim relevance
	# doesn't trip a false desync, mirroring the position/hull quantization.
	var h: int = SimRand.mix([sim_tick, ids.size()])
	for uid: int in ids:
		var u: TUnit = units[uid] as TUnit
		if u == null:
			continue
		h = SimRand.mix([
			h,
			u.id,
			u.team,
			int(round(u.position.x)),
			int(round(u.position.y)),
			int(round(u.hull * 1000.0)),
			int(round(u.facing * 1000.0)),
			# Carrier in-system jump channel / cooldown are sim state:
			# a client that disagrees about when a fleet teleports has desynced
			# even while every position still matches, so they must be hashed.
			int(round(u.insys_jump_remaining * 100.0)),
			int(round(u.insys_jump_cooldown * 100.0)),
		])
		# Faction and per-unit trait state. Folded only when there is any, so an
		# all-Federation game adds no faction fold to the unit loop.
		if u.faction != 0 or not u.fstate.is_empty():
			h = SimRand.mix([h, u.faction, _fstate_hash(u.fstate)])
	# Projectiles in flight are sim state too: a missile, torpedo or bolt that
	# disagrees between peers decides later damage. Folded in list order (the
	# list is built and pruned identically on every peer), position rounded to
	# whole px like the units.
	h = SimRand.mix([h, proj_next_id, projectiles.size()])
	for p: Dictionary in projectiles:
		var ppos: Vector2 = p["pos"]
		h = SimRand.mix([
			h,
			int(p["pid"]),
			String(p["kind"]).hash(),
			int(p["target_id"]),
			int(round(ppos.x)),
			int(round(ppos.y)),
		])
	return h


# Order-independent-by-construction fold of a unit's trait state: keys sorted,
# floats quantized to 1/1000 like the rest of the state hash.
static func _fstate_hash(fstate: Dictionary) -> int:
	if fstate.is_empty():
		return 0
	var keys: Array = fstate.keys()
	keys.sort()
	var h: int = keys.size()
	for k in keys:
		var v: Variant = fstate[k]
		var q: int = 0
		if v is bool:
			q = 1 if v else 0
		elif v is int:
			q = v
		elif v is float:
			q = int(round(float(v) * 1000.0))
		else:
			q = String(str(v)).hash()
		h = SimRand.mix([h, String(k).hash(), q])
	return h
