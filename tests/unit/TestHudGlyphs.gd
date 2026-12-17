extends "res://tests/TestBase.gd"

# Every string literal in the drawn UI / render scripts must use only glyphs
# the default font has (ThemeDB.fallback_font). A missing glyph (→ ▶ ▸ ...)
# makes Godot fall back to a system font on every draw_string /
# get_string_size call — measured at 0.2-0.9 ms per call, ~13 ms/frame in a
# late battle HUD. Render only; nothing here touches the sim.
#
# Comments are skipped; only text inside "..." / '...' literals is checked.

# Data scripts hold names and labels the HUD draws. Autoloads are left out:
# their non-ASCII is console print() decoration, not drawn text.
const SCAN_DIRS := ["res://scripts/ui", "res://scripts/ui/tactical", "res://scripts/render", "res://scripts/data",
	"res://scripts/data/factions"]


func _init() -> void:
	super("HudGlyphs")


func run() -> void:
	var font: Font = ThemeDB.fallback_font
	ok("fallback font exists", font != null)
	if font == null:
		return
	var files := 0
	for dir in SCAN_DIRS:
		for f in DirAccess.get_files_at(dir):
			if not f.ends_with(".gd"):
				continue
			files += 1
			_scan_file("%s/%s" % [dir, f], font)
	ok("scanned some files", files > 5)


func _scan_file(path: String, font: Font) -> void:
	var src := FileAccess.get_file_as_string(path)
	var lines := src.split("\n")
	var bad: Array = []
	for li in lines.size():
		for s in _literals(lines[li]):
			for i in (s as String).length():
				var c: int = (s as String).unicode_at(i)
				if c < 128:
					continue
				if not font.has_char(c):
					bad.append("%s:%d U+%04X '%s'" % [path.get_file(), li + 1, c, String.chr(c)])
	ok("no glyphs missing from the default font in %s: %s" % [path.get_file(), str(bad)], bad.is_empty())


# String literals on one line, comment tail excluded. Triple-quoted strings
# spanning lines are rare in these scripts and are only checked on the line
# they open on — good enough for a regression guard.
static func _literals(line: String) -> Array:
	var out: Array = []
	var i := 0
	var n := line.length()
	while i < n:
		var ch := line[i]
		if ch == "#":
			break
		if ch == "\"" or ch == "'":
			var q := ch
			var j := i + 1
			var buf := ""
			while j < n and line[j] != q:
				if line[j] == "\\" and j + 1 < n:
					j += 2
					continue
				buf += line[j]
				j += 1
			out.append(buf)
			i = j + 1
			continue
		i += 1
	return out
