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
