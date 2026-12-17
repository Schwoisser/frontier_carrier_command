extends RefCounted

# Missile positions and torpedo hit radii. Projectiles owns flight and impact.

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


# Returns the average position of inbound missile/torpedo projectiles
# (opposite team to wing) inside `radius` of `from`, but only if at least
# PANIC_MISSILE_THRESHOLD are present. Returns Vector2.INF as the "no
# qualifying centroid" sentinel — caller checks `!= Vector2.INF`.
func _enemy_missile_centroid(from: Vector2, radius: float) -> Vector2:
	# Friendly fighters scan the enemy bucket; enemy fighters scan the
	# friendly bucket. Callers of this helper are wing-AI so they pass
	# wing.position; we infer the observer team from the calling context by
	# checking both buckets and biasing to whichever has the closer cluster.
	# Simpler path: this helper is only called by enemy fighters today, so
	# walk the friendly bucket directly.
	var hits: Array = tv._projectiles_near_bucket(tv._friendly_proj_bucket, from, radius)
	if hits.size() < Balance.PANIC_MISSILE_THRESHOLD:
		return Vector2.INF
	var sum := Vector2.ZERO
	var n := 0
	var r2 := radius * radius
	for p: Dictionary in hits:
		var pp: Vector2 = p["pos"]
		if pp.distance_squared_to(from) > r2:
			continue
		sum += pp
		n += 1
	if n < Balance.PANIC_MISSILE_THRESHOLD:
		return Vector2.INF
	return sum / float(n)


func _torpedo_hit_radius(tgt: TV.TUnit) -> float:
	# Bigger ships → bigger effective hit area. Tuned so torpedoes feel
	# reliable vs the capitals they're meant for, while small craft can
	# still dodge them.
	if tgt.is_carrier or tgt.unit_type == "carrier":
		return 48.0
	if tgt.is_station:
		return 42.0
	match tgt.unit_type:
		"support_carrier":        return 38.0
		"cruiser",   "CRUISER":   return 40.0
		"destroyer", "DESTROYER": return 32.0
		"frigate",   "FRIGATE":   return 26.0
	if tgt.is_escort_target:
		return 30.0
	# Wings / small craft — torpedoes shouldn't reliably hit these.
	return 14.0
