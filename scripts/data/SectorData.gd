class_name SectorData
extends Resource

enum SectorControl { FRIENDLY, CONTESTED, ENEMY }

@export var sector_name: String = ""
@export var position: Vector2 = Vector2.ZERO
@export var control: SectorControl = SectorControl.CONTESTED
@export var strategic_value: int = 1
@export var is_hq: bool = false
@export var is_enemy_origin: bool = false

# Fleet composition — count of each ship class present
@export var enemy_fleet: Dictionary = {
	"frigates": 0,
	"destroyers": 0,
	"cruisers": 0,
	"carriers": 0,
}
@export var friendly_fleet: Dictionary = {
	"frigates": 0,
	"destroyers": 0,
	"cruisers": 0,
	"carriers": 0,
}

# Derived combat strength values, recomputed after fleet changes
var enemy_strength: float = 0.0
var friendly_strength: float = 0.0

# Indices into WarStateManager.sectors — resolved at generation time
var adjacent_indices: Array[int] = []


func recompute_strength() -> void:
	enemy_strength = _fleet_strength(enemy_fleet)
	friendly_strength = _fleet_strength(friendly_fleet)


# Per-class garrison cap derived from strategic_value (1–5).
# Anchor sectors (HQ / enemy origin) get a small bonus on the heavies.
func garrison_cap() -> Dictionary:
	var base: int = strategic_value
	var caps := {
		"frigates":   base * 2,
		"destroyers": base,
		"cruisers":   maxi(0, base - 1),
		"carriers":   1 if base >= 4 else 0,
	}
	if is_hq or is_enemy_origin:
		caps["cruisers"] = int(caps["cruisers"]) + 1
		caps["carriers"] = maxi(int(caps["carriers"]), 1)
	return caps


func is_at_cap(fleet: Dictionary) -> bool:
	var caps := garrison_cap()
	for k: String in caps:
		if int(fleet.get(k, 0)) < int(caps[k]):
			return false
	return true


func has_friendly_adjacent(sectors: Array) -> bool:
	for idx in adjacent_indices:
		if sectors[idx].control == SectorControl.FRIENDLY:
			return true
	return false


func threat_level() -> String:
	var heavy:  int = enemy_fleet.get("cruisers", 0) + enemy_fleet.get("carriers", 0)
	var medium: int = enemy_fleet.get("destroyers", 0)
	var light:  int = enemy_fleet.get("frigates", 0)
	if heavy > 0:
		return "CRITICAL"
	elif medium > 1:
		return "HIGH"
	elif medium > 0 or light > 1:
		return "MEDIUM"
	elif light > 0:
		return "LOW"
	return "CLEAR"


func control_label() -> String:
	match control:
		SectorControl.FRIENDLY: return "FRIENDLY"
		SectorControl.CONTESTED: return "CONTESTED"
		SectorControl.ENEMY:     return "ENEMY"
	return "UNKNOWN"


static func _fleet_strength(fleet: Dictionary) -> float:
	return (fleet.get("frigates",   0) * 1.0
		  + fleet.get("destroyers", 0) * 2.0
		  + fleet.get("cruisers",   0) * 4.0
		  + fleet.get("carriers",   0) * 6.0)
