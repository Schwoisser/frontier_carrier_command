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
	"support_carriers": 0,
	"carriers": 0,
}
@export var friendly_fleet: Dictionary = {
	"frigates": 0,
	"destroyers": 0,
	"cruisers": 0,
	"support_carriers": 0,
	"carriers": 0,
}

# Derived combat strength values, recomputed after fleet changes
var enemy_strength: float = 0.0
var friendly_strength: float = 0.0

# Production point carryover. Each war tick the controlling side adds
# strategic_value points; unspent points (e.g. saving up for a class whose
# cost exceeds the per-tick budget) carry to the next tick. Without this,
# costs > strategic_value would never be reachable — SV1 sectors could
# never build destroyers, SV<5 sectors could never build carriers, etc.
@export var production_credit: int = 0

# Production debit — number of upcoming ticks where this sector skips
# production entirely (no points added, none spent). Used by LOGISTIC_STRIKE
# missions: a successful strike on the sector's transport convoy stalls its
# logistics for the next war tick. Decremented in WarStateManager._produce_for_sector.
@export var production_debit: int = 0

# Intel — when true, the player sees the enemy fleet roster in the strategic
# overview. Friendly/contested sectors are auto-scanned (we have eyes-on);
# enemy sectors only become scanned via a successful RECON mission, and the
# flag is sticky once set.
var scanned: bool = false

# Indices into WarStateManager.sectors — resolved at generation time
var adjacent_indices: Array[int] = []


func recompute_strength() -> void:
	enemy_strength = _fleet_strength(enemy_fleet)
	friendly_strength = _fleet_strength(friendly_fleet)


# Per-class garrison cap derived from strategic_value (1–5).
# Frigate-anchored fleet pyramid: 1 destroyer per 2 frigates,
# 1 cruiser per 3 frigates, 1 support carrier per 4 frigates.
# Anchor sectors (HQ / enemy origin) get a small bonus on the heavies.
func garrison_cap() -> Dictionary:
	var f: int = strategic_value + 1
	var caps := {
		"frigates":         f,
		"destroyers":       f / 2,
		"cruisers":         f / 3,
		"support_carriers": f / 4,
		"carriers":         1 if strategic_value >= 4 else 0,
	}
	if is_hq or is_enemy_origin:
		caps["cruisers"]         = int(caps["cruisers"]) + 1
		caps["support_carriers"] = maxi(int(caps["support_carriers"]), 1)
		caps["carriers"]         = maxi(int(caps["carriers"]), 1)
	return caps


func is_at_cap(fleet: Dictionary) -> bool:
	var caps := garrison_cap()
	for k: String in caps:
		if int(fleet.get(k, 0)) < int(caps[k]):
			return false
	return true


# True when this sector hosts SIDE 0's base. A sector qualifies whenever it is
# under friendly control; HQ is always FRIENDLY at generation so the campaign
# always opens with a base.
#
# This is the side-0 half of a rule that is now side-relative: a sector holds
# the base of whichever side controls it, so side 1's is the ENEMY-control
# mirror. The live gate is TacticalView._spawn_sector_base (via _side_control),
# which is why nothing in the sim calls this any more — it survives as the
# plain-English query on a SectorData.
func has_friendly_base() -> bool:
	return control == SectorControl.FRIENDLY


func has_friendly_adjacent(sectors: Array) -> bool:
	for idx in adjacent_indices:
		if sectors[idx].control == SectorControl.FRIENDLY:
			return true
	return false


func threat_level() -> String:
	var heavy:  int = (enemy_fleet.get("cruisers", 0)
					 + enemy_fleet.get("support_carriers", 0)
					 + enemy_fleet.get("carriers", 0))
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


func enemy_intel_visible() -> bool:
	# Player can see enemy roster when sector is friendly/contested (our forces
	# observe directly) or when a successful RECON has marked it scanned.
	return control != SectorControl.ENEMY or scanned


func control_label() -> String:
	match control:
		SectorControl.FRIENDLY: return "FRIENDLY"
		SectorControl.CONTESTED: return "CONTESTED"
		SectorControl.ENEMY:     return "ENEMY"
	return "UNKNOWN"


static func _fleet_strength(fleet: Dictionary) -> float:
	return (fleet.get("frigates",         0) * 1.0
		  + fleet.get("destroyers",       0) * 2.0
		  + fleet.get("cruisers",         0) * 4.0
		  + fleet.get("support_carriers", 0) * 5.0
		  + fleet.get("carriers",         0) * 6.0)
