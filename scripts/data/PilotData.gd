class_name PilotData
extends Resource

const Weapons = preload("res://scripts/data/Weapons.gd")

enum Status { ACTIVE, WOUNDED, KIA }

@export var pilot_name: String = ""
@export var callsign: String = ""
@export var kills: int = 0
@export var missions_flown: int = 0
@export var xp: int = 0
@export var skill_level: int = 1        # 1–5
@export var status: Status = Status.ACTIVE
@export var wound_missions_remaining: int = 0  # missions to sit out when WOUNDED

# Captain mode: PilotData also serves capital wings (Frigate/Destroyer/Cruiser).
# When `is_captain` is true rank labels switch to naval ranks and the perk
# catalog routes through Weapons.CAPITAL_PERK_DEFS instead of PERK_DEFS.
@export var is_captain: bool = false

# ── Perks ──────────────────────────────────────────────────────────────────
# perks: 0–perk_slots() ids from PERK_DEFS in scripts/data/Weapons.gd. Earned via
# perk_picks_available, granted on promotion at ranks 1, 3, 5.
@export var perks: Array              = []
@export var perk_picks_available: int = 1   # one starter pick at rank 1


func accuracy_bonus() -> float:
	return (skill_level - 1) * 0.05     # 0.00 … 0.20


func evasion_bonus() -> float:
	return (skill_level - 1) * 0.04     # 0.00 … 0.16


func formation_bonus() -> float:
	return (skill_level - 1) * 0.03     # 0.00 … 0.12


func ammo_efficiency() -> float:
	# Fraction of standard ammo consumed; lower is better
	return 1.0 - (skill_level - 1) * 0.05   # 1.00 … 0.80


func gain_xp(amount: int) -> void:
	xp += amount
	var threshold := skill_level * 100
	if xp >= threshold and skill_level < 5:
		skill_level += 1
		# Perk picks awarded at ranks 3 and 5 (rank 1 starter pick is granted
		# at construction). Rank 4 unlocks a second perk slot but no new pick;
		# the player chooses when (or if) to fill that slot.
		if skill_level == 3 or skill_level == 5:
			perk_picks_available += 1
		print("[Pilot] %s '%s' promoted to %s" % [pilot_name, callsign, rank_label()])


# Number of perk slots based on rank: 1 below rank 4, 2 at rank 4+.
func perk_slots() -> int:
	return 2 if skill_level >= 4 else 1


func begin_mission() -> void:
	missions_flown += 1


func mark_wounded() -> void:
	status = Status.WOUNDED
	wound_missions_remaining = 1


func mark_kia() -> void:
	status = Status.KIA
	wound_missions_remaining = 0


func tick_wound() -> void:
	# Call at start of each mission; clears WOUNDED when missions served
	if status == Status.WOUNDED:
		wound_missions_remaining -= 1
		if wound_missions_remaining <= 0:
			status = Status.ACTIVE


func is_available() -> bool:
	return status == Status.ACTIVE


func rank_label() -> String:
	if is_captain:
		var idx: int = clampi(skill_level - 1, 0, 4)
		return Weapons.CAPITAL_RANK_LABELS[idx]
	match skill_level:
		1: return "Rookie"
		2: return "Pilot"
		3: return "Senior Pilot"
		4: return "Veteran"
		5: return "Ace"
	return "Unknown"


# Title prefix for the role: "Lt." for capital captains, "Lt." also for pilots
# (kept generic for UI labels — most code just calls callsign directly).
func role_label() -> String:
	return "CAPT" if is_captain else "PILOT"


func status_label() -> String:
	match status:
		Status.ACTIVE:   return "ACTIVE"
		Status.WOUNDED:  return "WOUNDED"
		Status.KIA:      return "KIA"
	return "UNKNOWN"


func summary() -> String:
	return "%s '%s' [%s] Sk:%d K:%d M:%d XP:%d" % [
		pilot_name, callsign, status_label(),
		skill_level, kills, missions_flown, xp
	]


# §08 monogram — 2-letter portrait tag derived from callsign. Two-word
# callsigns ("KILO X" → "KX") use first letter of each word; single-word
# callsigns ("VIKING" → "VK") use first + middle letter.
func monogram() -> String:
	var src: String = callsign if callsign != "" else pilot_name
	src = src.strip_edges().to_upper()
	if src == "":
		return "??"
	var parts: PackedStringArray = src.split(" ", false)
	if parts.size() >= 2 and parts[0].length() > 0 and parts[1].length() > 0:
		return parts[0].substr(0, 1) + parts[1].substr(0, 1)
	if src.length() == 1:
		return src + src
	# Single word: first letter + a representative middle letter
	var mid: int = (src.length() - 1) / 2
	return src.substr(0, 1) + src.substr(mid, 1)
