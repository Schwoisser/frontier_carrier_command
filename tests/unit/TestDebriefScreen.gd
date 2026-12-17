extends "res://tests/TestBase.gd"

const WingDataScript = preload("res://scripts/data/WingData.gd")
const DebriefScript = preload("res://scripts/ui/DebriefScreen.gd")
const Pal = preload("res://scripts/render/TacticalPalette.gd")

# =============================================================================
#  TestDebriefScreen — covers the pure helpers in DebriefScreen.gd:
#    * outcome → won/primary/verdict mapping (regression for Variant inference
#      bug at line 165–166: `_data.get("outcome", "") == "success"` returned
#      Variant, breaking ternary inference on the next line)
#    * _format_duration
#    * the wing tag (now one table on WingData, shared with the hangar panel)
#    * _ctrl_col / _ctrl_lbl
#  Calls the real duration, label and colour helpers on an unmounted screen.
# =============================================================================

# Expected sector-control colours, written out as literals so this suite still
# pins the values rather than restating whatever the palette happens to say.
# The debrief is a TACTICAL surface: the deeper blip green / red, with C_WARN
# standing in for contested (Phase 3 owner decision — the screen's own
# (0.90, 0.80, 0.10) was a fourth yellow existing nowhere else).
const C_FRIENDLY := Color(0.20, 0.90, 0.45)
const C_CONTESTED:= Color(0.92, 0.82, 0.12)   # == TacticalPalette.C_WARN
const C_ENEMY    := Color(0.90, 0.22, 0.22)
const C_TEXT     := Color(0.65, 0.88, 0.75)   # out-of-range fallback


func _init() -> void:
	super("DebriefScreen")


func run() -> void:
	var screen: Node = DebriefScript.new()
	_test_outcome_won_mapping()
	_test_outcome_primary_label()
	_test_outcome_verdict_label()
	_test_format_duration(screen)
	_test_ctrl_col(screen)
	_test_ctrl_lbl(screen)
	_test_wing_tag_from_report()
	_test_wing_tag_is_faction_independent()
	screen.free()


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
# Duration formatting on the debrief screen
# ---------------------------------------------------------------------------
func _test_format_duration(screen: Node) -> void:
	eq("past an hour the minutes keep counting", screen._format_duration(3725.0), "62:05")
	eq("fractions are truncated", screen._format_duration(59.9), "00:59")
	eq("zero → em-dash",        screen._format_duration(0.0),    "—")
	eq("negative → em-dash",    screen._format_duration(-5.0),   "—")
	eq("under a minute",        screen._format_duration(45.0),   "00:45")
	eq("exactly 1 minute",      screen._format_duration(60.0),   "01:00")
	eq("65 seconds",            screen._format_duration(65.0),   "01:05")
	eq("rounds via int trunc",  screen._format_duration(125.9),  "02:05")
	eq("padded leading zero",   screen._format_duration(7.0),    "00:07")


func _test_ctrl_col(screen: Node) -> void:
	eq("0 → friendly blip green", screen._ctrl_col(0), C_FRIENDLY)
	eq("1 → contested warn amber", screen._ctrl_col(1), C_CONTESTED)
	eq("2 → enemy blip red",      screen._ctrl_col(2), C_ENEMY)
	eq("out of range → text",     screen._ctrl_col(99), C_TEXT)
	eq("negative → text",         screen._ctrl_col(-1), C_TEXT)
	# The tactical trio must stay distinct from the strategic one: a debrief
	# that silently started drawing accent green would pass every test above.
	var tac_friendly: Color = Pal.CTRL_TACTICAL[0]
	var str_friendly: Color = Pal.CTRL_STRATEGIC[0]
	ok("tactical friendly != strategic friendly", tac_friendly != str_friendly)
	eq("tactical trio has three members", Pal.CTRL_TACTICAL.size(), 3)


# ---------------------------------------------------------------------------
# Mirror of the wing-tag derivation at DebriefScreen.gd:212.
# Regression: `Dictionary.get()` returns Variant — assigning to `var tag :=`
# without an explicit type annotation infers Variant and trips the
# "Untyped Variant inference" warning (warning treated as error). The fix
# wraps the expression in `str(...)` and types `tag: String`.
# ---------------------------------------------------------------------------
func _wing_tag_from_report(wr: Dictionary, i: int) -> String:
	# This expression must compile AND return String, not Variant.
	return str(wr.get("tag", "W%d" % (i + 1)))


func _test_wing_tag_from_report() -> void:
	# Tag explicitly provided in the report → use it verbatim
	eq("explicit tag is preserved",
		_wing_tag_from_report({"tag": "B3", "wing_type": "FIGHTER"}, 2), "B3")
	# Missing tag → positional label only. The debrief must NOT re-derive a
	# letter from "wing_type": that field holds the FACTION HULL NAME
	# (WingData.type_label() — "Claw", "Lancet", "Acolyte"), so the old string
	# match tagged every non-Federation wing "W" and disagreed with the bay code
	# the player saw in combat.
	eq("missing tag, index 0 → W1",
		_wing_tag_from_report({"wing_type": "Claw"}, 0), "W1")
	eq("empty report, index 9 → W10",
		_wing_tag_from_report({}, 9), "W10")


# The tag the debrief prints and the bay code the hangar panel prints are now
# one table on WingData, keyed on the enum — not two string matches.
func _test_wing_tag_is_faction_independent() -> void:
	var cases: Array = [
		[WingDataScript.WingType.SCOUT,         "A"],
		[WingDataScript.WingType.RECON,         "A"],
		[WingDataScript.WingType.FIGHTER,       "B"],
		[WingDataScript.WingType.HEAVY_FIGHTER, "B"],
		[WingDataScript.WingType.BOMBER,        "C"],
		[WingDataScript.WingType.GUNSHIP,       "C"],
		[WingDataScript.WingType.SHUTTLE,       "S"],
		[WingDataScript.WingType.FRIGATE,       "E"],
		[WingDataScript.WingType.DESTROYER,     "E"],
		[WingDataScript.WingType.CRUISER,       "E"],
	]
	for fac: int in 4:
		for c in cases:
			var wd = WingDataScript.new()
			wd.wing_type = int(c[0])
			wd.faction = fac
			wd.bay_index = 2
			eq("faction %d, type %d → %s3" % [fac, int(c[0]), String(c[1])],
				wd.tag(), "%s3" % String(c[1]))
	# Every rostered type has an entry — no silent "W" for a real wing.
	for t_v in WingDataScript.WingType.values():
		ok("WingType %d has a tag letter" % int(t_v),
			WingDataScript.TAG_LETTER.has(int(t_v)))


func _test_ctrl_lbl(screen: Node) -> void:
	var sector := SectorData.new()
	for control: int in SectorData.SectorControl.values():
		sector.control = control
		eq("control %d matches SectorData" % control, screen._ctrl_lbl(control), sector.control_label())
	eq("0 → FRIENDLY",  screen._ctrl_lbl(0), "FRIENDLY")
	eq("1 → CONTESTED", screen._ctrl_lbl(1), "CONTESTED")
	eq("2 → ENEMY",     screen._ctrl_lbl(2), "ENEMY")
	eq("out of range → ?", screen._ctrl_lbl(99), "?")
	eq("negative → ?",  screen._ctrl_lbl(-1), "?")
	# Indices match SectorData.SectorControl constants
	eq("FRIENDLY index = SectorData.SectorControl.FRIENDLY",
		0, SectorData.SectorControl.FRIENDLY)
	eq("CONTESTED index = SectorData.SectorControl.CONTESTED",
		1, SectorData.SectorControl.CONTESTED)
	eq("ENEMY index = SectorData.SectorControl.ENEMY",
		2, SectorData.SectorControl.ENEMY)
