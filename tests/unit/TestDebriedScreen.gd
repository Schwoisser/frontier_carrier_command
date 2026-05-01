extends "res://tests/TestBase.gd"

# =============================================================================
#  TestDebriedScreen — covers the pure helpers in DebriedScreen.gd:
#    * outcome → won/primary/verdict mapping (regression for Variant inference
#      bug at line 165–166: `_data.get("outcome", "") == "success"` returned
#      Variant, breaking ternary inference on the next line)
#    * _format_duration
#    * _wing_tag_letter
#    * _ctrl_col / _ctrl_lbl
#  Mirrors logic instead of instantiating Node2D — same pattern as
#  TestUpgradeScreen / TestNewFeatures.
# =============================================================================

const C_FRIENDLY := Color(0.20, 0.90, 0.45)
const C_CONTESTED:= Color(0.90, 0.80, 0.10)
const C_ENEMY    := Color(0.90, 0.22, 0.22)
const C_DIM      := Color(0.35, 0.52, 0.43)


func _init() -> void:
	super("DebriedScreen")


func run() -> void:
	_test_outcome_won_mapping()
	_test_outcome_primary_label()
	_test_outcome_verdict_label()
	_test_format_duration()
	_test_wing_tag_letter()
	_test_ctrl_col()
	_test_ctrl_lbl()
	_test_wing_tag_from_report()


# ---------------------------------------------------------------------------
# Mirror of the (fixed) outcome computation at line 165–166
# ---------------------------------------------------------------------------
func _won_from_data(data: Dictionary) -> bool:
	# Wrapped with str(...) so Dictionary.get's Variant return still resolves to
	# a clean bool — the regression guard is that this expression must compile
	# AND return bool (not Variant).
	return str(data.get("outcome", "")) == "success"


func _primary_from_data(data: Dictionary) -> String:
	var won: bool = _won_from_data(data)
	# This ternary was the line that failed inference before the fix.
	var primary: String = "DESTROYED" if won else "SURVIVED"
	return primary


func _verdict_from_data(data: Dictionary) -> String:
	var won: bool = _won_from_data(data)
	return "VICTORY" if won else "DEFEAT"


func _test_outcome_won_mapping() -> void:
	ok("success → won",         _won_from_data({"outcome": "success"}))
	ok("failure → not won", not _won_from_data({"outcome": "failure"}))
	ok("missing key → not won", not _won_from_data({}))
	ok("empty string → not won", not _won_from_data({"outcome": ""}))
	ok("uppercase 'SUCCESS' → not won (case-sensitive)",
		not _won_from_data({"outcome": "SUCCESS"}))
	ok("'unknown' → not won", not _won_from_data({"outcome": "unknown"}))


func _test_outcome_primary_label() -> void:
	eq("success → DESTROYED",
		_primary_from_data({"outcome": "success"}), "DESTROYED")
	eq("failure → SURVIVED",
		_primary_from_data({"outcome": "failure"}), "SURVIVED")
	eq("missing → SURVIVED (default)",
		_primary_from_data({}), "SURVIVED")


func _test_outcome_verdict_label() -> void:
	eq("success → VICTORY",
		_verdict_from_data({"outcome": "success"}), "VICTORY")
	eq("failure → DEFEAT",
		_verdict_from_data({"outcome": "failure"}), "DEFEAT")
	eq("unknown → DEFEAT",
		_verdict_from_data({"outcome": "unknown"}), "DEFEAT")


# ---------------------------------------------------------------------------
# Mirror of _format_duration
# ---------------------------------------------------------------------------
func _format_duration(secs: float) -> String:
	if secs <= 0.0:
		return "—"
	var m := int(secs) / 60
	var s := int(secs) % 60
	return "%02d:%02d" % [m, s]


func _test_format_duration() -> void:
	eq("zero → em-dash",        _format_duration(0.0),    "—")
	eq("negative → em-dash",    _format_duration(-5.0),   "—")
	eq("under a minute",        _format_duration(45.0),   "00:45")
	eq("exactly 1 minute",      _format_duration(60.0),   "01:00")
	eq("65 seconds",            _format_duration(65.0),   "01:05")
	eq("rounds via int trunc",  _format_duration(125.9),  "02:05")
	eq("padded leading zero",   _format_duration(7.0),    "00:07")


# ---------------------------------------------------------------------------
# Mirror of _wing_tag_letter
# ---------------------------------------------------------------------------
func _wing_tag_letter(wing_type_str: String) -> String:
	match wing_type_str.to_upper():
		"SCOUT":         return "A"
		"FIGHTER":       return "B"
		"HEAVY FIGHTER": return "C"
		"BOMBER":        return "D"
		"GUNSHIP":       return "E"
		"SHUTTLE":       return "F"
		"RECON":         return "R"
		"FRIGATE":       return "G"
		"DESTROYER":     return "H"
		"CRUISER":       return "I"
	return "W"


func _test_wing_tag_letter() -> void:
	eq("SCOUT → A",         _wing_tag_letter("SCOUT"),         "A")
	eq("FIGHTER → B",       _wing_tag_letter("FIGHTER"),       "B")
	eq("HEAVY FIGHTER → C", _wing_tag_letter("HEAVY FIGHTER"), "C")
	eq("BOMBER → D",        _wing_tag_letter("BOMBER"),        "D")
	eq("GUNSHIP → E",       _wing_tag_letter("GUNSHIP"),       "E")
	eq("SHUTTLE → F",       _wing_tag_letter("SHUTTLE"),       "F")
	eq("RECON → R",         _wing_tag_letter("RECON"),         "R")
	eq("FRIGATE → G",       _wing_tag_letter("FRIGATE"),       "G")
	eq("DESTROYER → H",     _wing_tag_letter("DESTROYER"),     "H")
	eq("CRUISER → I",       _wing_tag_letter("CRUISER"),       "I")
	# Case-insensitive lookup
	eq("lowercase scout → A", _wing_tag_letter("scout"), "A")
	# Unknown class falls back to W
	eq("unknown → W",       _wing_tag_letter("???"),           "W")
	eq("empty → W",         _wing_tag_letter(""),              "W")
	# Letters cover all 10 wing types — no collisions
	var letters := {}
	for t in ["SCOUT", "FIGHTER", "HEAVY FIGHTER", "BOMBER", "GUNSHIP",
			"SHUTTLE", "RECON", "FRIGATE", "DESTROYER", "CRUISER"]:
		letters[_wing_tag_letter(t)] = true
	eq("10 distinct tag letters", letters.size(), 10)


# ---------------------------------------------------------------------------
# Mirror of _ctrl_col / _ctrl_lbl (matches SectorData.SectorControl ordering)
# ---------------------------------------------------------------------------
func _ctrl_col(control: int) -> Color:
	match control:
		0: return C_FRIENDLY
		1: return C_CONTESTED
		2: return C_ENEMY
	return C_DIM


func _ctrl_lbl(control: int) -> String:
	match control:
		0: return "FRIENDLY"
		1: return "CONTESTED"
		2: return "ENEMY"
	return "?"


func _test_ctrl_col() -> void:
	eq("0 → friendly green", _ctrl_col(0), C_FRIENDLY)
	eq("1 → contested gold", _ctrl_col(1), C_CONTESTED)
	eq("2 → enemy red",      _ctrl_col(2), C_ENEMY)
	eq("out of range → dim", _ctrl_col(99), C_DIM)
	eq("negative → dim",     _ctrl_col(-1), C_DIM)


# ---------------------------------------------------------------------------
# Mirror of the wing-tag derivation at DebriedScreen.gd:212.
# Regression: `Dictionary.get()` returns Variant — assigning to `var tag :=`
# without an explicit type annotation infers Variant and trips the
# "Untyped Variant inference" warning (warning treated as error). The fix
# wraps the expression in `str(...)` and types `tag: String`.
# ---------------------------------------------------------------------------
func _wing_tag_from_report(wr: Dictionary, i: int) -> String:
	# This expression must compile AND return String, not Variant.
	return str(wr.get("tag", "%s%d" % [_wing_tag_letter(str(wr.get("wing_type", "?"))), i + 1]))


func _test_wing_tag_from_report() -> void:
	# Tag explicitly provided in the report → use it verbatim
	eq("explicit tag is preserved",
		_wing_tag_from_report({"tag": "B3", "wing_type": "FIGHTER"}, 2), "B3")
	# Missing tag → composed from wing_type letter + (i + 1)
	eq("missing tag, fighter wing 0 → B1",
		_wing_tag_from_report({"wing_type": "FIGHTER"}, 0), "B1")
	eq("missing tag, bomber wing 1 → D2",
		_wing_tag_from_report({"wing_type": "BOMBER"}, 1), "D2")
	eq("missing tag, gunship wing 4 → E5",
		_wing_tag_from_report({"wing_type": "GUNSHIP"}, 4), "E5")
	# Missing wing_type → falls back to ? letter (then mapped to W by lookup)
	eq("missing wing_type → W1",
		_wing_tag_from_report({}, 0), "W1")
	# Empty dict + non-zero index
	eq("empty report, index 9 → W10",
		_wing_tag_from_report({}, 9), "W10")
	# Non-string default for wing_type would fail without the str() wrap;
	# this is the regression guard.
	var dyn: Dictionary = {"wing_type": "scout"}  # lowercase → still maps via to_upper
	eq("lowercase wing_type still composes A1",
		_wing_tag_from_report(dyn, 0), "A1")


func _test_ctrl_lbl() -> void:
	eq("0 → FRIENDLY",  _ctrl_lbl(0), "FRIENDLY")
	eq("1 → CONTESTED", _ctrl_lbl(1), "CONTESTED")
	eq("2 → ENEMY",     _ctrl_lbl(2), "ENEMY")
	eq("out of range → ?", _ctrl_lbl(99), "?")
	eq("negative → ?",  _ctrl_lbl(-1), "?")
	# Indices match SectorData.SectorControl constants
	eq("FRIENDLY index = SectorData.SectorControl.FRIENDLY",
		0, SectorData.SectorControl.FRIENDLY)
	eq("CONTESTED index = SectorData.SectorControl.CONTESTED",
		1, SectorData.SectorControl.CONTESTED)
	eq("ENEMY index = SectorData.SectorControl.ENEMY",
		2, SectorData.SectorControl.ENEMY)
