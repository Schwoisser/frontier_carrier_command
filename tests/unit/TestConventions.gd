extends "res://tests/TestBase.gd"

# Mechanical guards for the docs/conventions.md rules that have actually bitten,
# as opposed to the ones that merely could.
#
# A convention in prose is advice. These are the ones where advice demonstrably
# did not hold: each check here exists because the rule was documented, read,
# and then broken anyway — in one case in a file written two days after the note
# went in. A source scan costs milliseconds and fails with a file:line; the
# alternative cost four full suite runs.


func _init() -> void:
	super("Conventions")


func run() -> void:
	_test_no_script_reflection_on_a_preload_const()


# docs/conventions.md § Reflection on scripts.
#
# `const X = preload(...)` resolves to the CLASS, so `X.get_script_method_list()`
# is a PARSE error, not a runtime one — which aborts TestRunner at suite
# construction and yields zero results rather than one red suite. The fix is a
# Script-typed local: `var sc: Script = X`.
#
# `load("res://...")` is fine: it returns a Script OBJECT at runtime, so the same
# call on it is legal. Only the preloaded-const form is caught here.
func _test_no_script_reflection_on_a_preload_const() -> void:
	var offenders: Array = []
	var scanned := 0
	for path: String in _gd_files("res://tests") + _gd_files("res://scripts"):
		var text: String = _read(path)
		if text == "":
			continue
		scanned += 1
		# Names bound to a preloaded script in THIS file.
		var consts: Array = []
		var re_const := RegEx.new()
		re_const.compile("(?m)^const\\s+([A-Za-z_][A-Za-z0-9_]*)\\s*:?=\\s*preload\\(")
		for m in re_const.search_all(text):
			consts.append(m.get_string(1))
		if consts.is_empty():
			continue
		var lines: PackedStringArray = text.split("\n")
		for i in lines.size():
			var line: String = lines[i]
			if line.strip_edges().begins_with("#"):
				continue
			for name_v in consts:
				var n: String = String(name_v)
				if line.contains(n + ".get_script_"):
					offenders.append("%s:%d  %s.get_script_*" % [path, i + 1, n])
	ok("the convention scan read the tree (%d files)" % scanned, scanned > 40)
	offenders.sort()
	eq("no Script reflection on a preload const (use `var sc: Script = X`): %s"
		% str(offenders), offenders, [])


func _gd_files(root: String) -> Array:
	var out: Array = []
	var d := DirAccess.open(root)
	if d == null:
		return out
	d.list_dir_begin()
	var name := d.get_next()
	while name != "":
		if d.current_is_dir():
			if not name.begins_with("."):
				out.append_array(_gd_files(root.path_join(name)))
		elif name.ends_with(".gd"):
			out.append(root.path_join(name))
		name = d.get_next()
	d.list_dir_end()
	return out


func _read(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_as_text()
	f.close()
	return s
