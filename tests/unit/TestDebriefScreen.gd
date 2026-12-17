extends "res://tests/TestBase.gd"

# DebriefScreen's text formatters, called on a real (never mounted) screen.

const DebriefScript = preload("res://scripts/ui/DebriefScreen.gd")


func _init() -> void:
	super("DebriefScreen")


func run() -> void:
	var d: Node = DebriefScript.new()
	_test_format_duration(d)
	_test_wing_tag_letter(d)
	_test_control_colour_and_label(d)
	d.free()


func _test_format_duration(d: Node) -> void:
	eq("no time is a dash", d._format_duration(0.0), "—")
	eq("a negative time is a dash", d._format_duration(-5.0), "—")
	eq("under a minute", d._format_duration(7.0), "00:07")
	eq("fractions are dropped, not rounded", d._format_duration(59.9), "00:59")
	eq("exactly a minute", d._format_duration(60.0), "01:00")
	eq("minutes and seconds", d._format_duration(754.0), "12:34")
	eq("past an hour the minutes keep counting", d._format_duration(3725.0), "62:05")


func _test_wing_tag_letter(d: Node) -> void:
	var letters: Dictionary = {
		"SCOUT": "A", "FIGHTER": "B", "HEAVY FIGHTER": "C", "BOMBER": "D",
		"GUNSHIP": "E", "SHUTTLE": "F", "RECON": "R",
		"FRIGATE": "G", "DESTROYER": "H", "CRUISER": "I",
	}
	for wing_type: String in letters:
		eq("%s tag letter" % wing_type, d._wing_tag_letter(wing_type), letters[wing_type])
	eq("the match ignores case", d._wing_tag_letter("heavy fighter"), "C")
	eq("an unknown type falls back to W", d._wing_tag_letter("DREADNOUGHT"), "W")
	eq("an empty type falls back to W", d._wing_tag_letter(""), "W")


func _test_control_colour_and_label(d: Node) -> void:
	var s := SectorData.new()
	for control: int in SectorData.SectorControl.values():
		s.control = control
		eq("label of control %d matches SectorData" % control,
			d._ctrl_lbl(control), s.control_label())
	eq("FRIENDLY colour", d._ctrl_col(SectorData.SectorControl.FRIENDLY), DebriefScript.C_FRIENDLY)
	eq("CONTESTED colour", d._ctrl_col(SectorData.SectorControl.CONTESTED), DebriefScript.C_CONTESTED)
	eq("ENEMY colour", d._ctrl_col(SectorData.SectorControl.ENEMY), DebriefScript.C_ENEMY)
	eq("an unknown control is dim", d._ctrl_col(99), DebriefScript.C_DIM)
	eq("a negative control is dim", d._ctrl_col(-1), DebriefScript.C_DIM)
	eq("an unknown control reads ?", d._ctrl_lbl(99), "?")
	eq("a negative control reads ?", d._ctrl_lbl(-1), "?")
