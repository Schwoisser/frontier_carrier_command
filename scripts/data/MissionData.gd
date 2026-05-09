class_name MissionData
extends Resource

# Mirror of MissionGenerator.MissionType for convenience
enum MissionType {
	INTERCEPT,
	STRIKE,
	DEFEND,
	RECON,
	ESCORT,
	ESCORT_RESUPPLY,
	SWEEP,
	CARRIER_STRIKE,
	BATTLE,
	RELIEVE,
	LOGISTIC_STRIKE,
}

@export var mission_type: MissionType = MissionType.RECON
@export var target_sector_idx: int = -1
@export var difficulty: int = 1                   # 1–5
@export var primary_objective: String = ""
@export var secondary_objective: String = ""
@export var generated_reason: String = ""         # briefing flavour: why this mission exists
@export var threat_level: String = "CLEAR"
@export var recommended_wings: Array[String] = []
@export var enemy_fleet_snapshot: Dictionary = {}  # what intel shows in the sector
@export var friendly_fleet_snapshot: Dictionary = {}  # used by BATTLE — sector's own forces fight alongside us

# Shared mission hooks — populated by MissionGenerator / TacticalView for
# per-mission tweaks. Default values keep legacy behaviour untouched.
#   is_critical: set by MissionGenerator._try_critical_defend
#   archetype: generic per-mission subtype slot (each mission interprets locally; 0 = default).
#     STRIKE uses it as a posture seeded from hash(target_sector_idx):
#       0 ADVANCE / 1 REPAIRING / 2 WITHDRAWING.
#     BATTLE uses it as the layout key (0 MIXED_SCRAP / 1 CARRIER_DUEL / 2 CRUISER_LINE).
#   outcome_tier: written by TacticalView before _finish — 0=fail, 1=partial, 2=full success.
#     CARRIER_STRIKE / STRIKE use 1 for crippled-but-escaped (half score,
#     missions_succeeded NOT incremented). RELIEVE survivor reinforcement reads tier == 2.
#     SWEEP full-clear → 2 grants an intel reveal on the target sector.
#     ESCORT_RESUPPLY grades on transport delivery: 0=all lost / fail,
#     1–3=delivered transport count (partial credit at 1–2, full at 3).
#     RECON grades on scanned nodes: 0=fail, 1–3=scanned count (1–2 partial,
#     3 full clear) — scales score and gates intel reveal.
@export var is_critical: bool = false
@export var archetype: int = 0
@export var outcome_tier: int = 0


func type_label() -> String:
	match mission_type:
		MissionType.INTERCEPT:       return "INTERCEPT"
		MissionType.STRIKE:          return "STRIKE"
		MissionType.DEFEND:          return "DEFEND"
		MissionType.RECON:           return "RECON"
		MissionType.ESCORT:          return "ESCORT"
		MissionType.ESCORT_RESUPPLY: return "ESCORT RESUPPLY"
		MissionType.SWEEP:           return "SWEEP"
		MissionType.CARRIER_STRIKE:  return "CARRIER STRIKE"
		MissionType.BATTLE:          return "BATTLE"
		MissionType.RELIEVE:         return "RELIEVE"
		MissionType.LOGISTIC_STRIKE: return "LOGISTIC STRIKE"
	return "UNKNOWN"


func print_brief() -> void:
	var s: SectorData = WarStateManager.sectors[target_sector_idx]
	print("=== MISSION BRIEF ===")
	print("TYPE      : %s  [DIFFICULTY %d/5]" % [type_label(), difficulty])
	print("SECTOR    : %s  (%s)" % [s.sector_name, s.control_label()])
	print("THREAT    : %s" % threat_level)
	print("OBJECTIVE : %s" % primary_objective)
	if secondary_objective != "":
		print("SECONDARY : %s" % secondary_objective)
	print("INTEL     : %s" % _fleet_string(enemy_fleet_snapshot))
	print("REC. WINGS: %s" % ", ".join(recommended_wings))
	print("REASON    : %s" % generated_reason)
	print("====================")


static func _fleet_string(fleet: Dictionary) -> String:
	var parts: Array[String] = []
	for k in ["carriers", "cruisers", "destroyers", "frigates"]:
		var v: int = fleet.get(k, 0)
		if v > 0:
			parts.append("%d %s" % [v, k])
	if parts.is_empty():
		return "no contacts"
	return ", ".join(parts)
