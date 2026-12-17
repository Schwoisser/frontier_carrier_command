extends "res://tests/TestBase.gd"

# Palette + chrome drift guard (RefactorPlan Phase 3).
#
# scripts/render/TacticalPalette.gd is the destination for the radar palette.
# The migration is deliberately partial: a token is canonical there only where
# every file that declares it already agrees byte for byte, and the genuine
# conflicts keep separate named tokens with a documented recommendation.
#
# This suite pins both halves, by parsing the palette literals back out of the
# sources rather than retyping them (the mirror-suite trap the Phase 0 audit
# called out):
#
#   1. Every token name that is already unanimous in scripts/ui +
#      scripts/render still is, and TacticalPalette carries that same value —
#      so a screen that re-drifts a shared colour fails here.
#   2. The set of CONFLICTING token names is exactly the set TacticalPalette
#      documents. Resolving one (or introducing a new one) fails this suite
#      until the file's conflict notes are updated to match.
#   3. UIChrome's local aliases resolve to the palette values.
#   4. The two behavioural conflicts the chrome helpers had to arbitrate —
#      pct_col's 0.60 / 0.30 boundary and zebra striping parity — behave as
#      documented, including the override that restores the other copy.

const Pal = preload("res://scripts/render/TacticalPalette.gd")
const UIChrome = preload("res://scripts/ui/UIChrome.gd")

const SCAN_DIRS: Array = ["res://scripts/ui", "res://scripts/ui/tactical", "res://scripts/render"]

# name -> number of distinct values across the scanned sources. Every entry is
# a drift TacticalPalette documents, with a recommendation, in its section 2/3.
# Only the conflicts that still exist AFTER Phase 3 wave 2 (2026-12-12).
# Resolved that round, by the owner's decision, and deliberately NOT listed:
#   C_DANGER     PilotPortrait's +0.03 red unified onto the 7-file value.
#   C_CONTESTED  DebriefScreen's orphan yellow now points at C_WARN.
#   C_SELECT     WarMapDisplay's C_SELECTED unified onto TacticalView's value.
#   C_FRIENDLY   not unified — SPLIT INTO TWO NAMED FAMILIES. The war map
#   C_ENEMY      deliberately uses the HUD semantic trio while tactical screens
#                use the deeper blip trio, so they are CTRL_STRATEGIC /
#                CTRL_TACTICAL now and the name-keyed scan sees one value each.
#   C_DIM        down to a single declarer: every migrated screen aliases
#                C_DIM_MENU, and TacticalView (unmigrated, Phase 4 owns it)
#                is the only file still declaring a C_DIM literal.
const EXPECTED_CONFLICTS: Dictionary = {
	"C_BG": 2,          # 9 menus + palette vs TacticalView's darker world fill
	"C_GRID": 2,        # world radar grid (has alpha) vs MainMenu's backdrop
}


func _init() -> void:
	super("TacticalPalette")


func run() -> void:
	var groups: Dictionary = _scan_palette_literals()
	ok("the palette scan read the sources (%d token names)" % groups.size(),
		groups.size() > 20)

	# Through a Script-typed local: calling a non-static Script method straight
	# off the preload const is a parse error, because the const resolves to the
	# class rather than to a Script object.
	var pal_script: Script = Pal
	var pal_consts: Dictionary = pal_script.get_script_constant_map()
	ok("TacticalPalette exposes its tokens (%d consts)" % pal_consts.size(),
		pal_consts.size() > 30)

	_test_unanimous_tokens(groups, pal_consts)
	_test_conflicts_are_the_documented_ones(groups)
	_test_uichrome_aliases(pal_consts)
	_test_pct_col()
	_test_zebra()
	_test_control_color()


# 1. Unanimous today, and TacticalPalette agrees.
func _test_unanimous_tokens(groups: Dictionary, pal_consts: Dictionary) -> void:
	var checked: int = 0
	var wrong: Array = []
	for name_v: Variant in groups.keys():
		var name: String = String(name_v)
		var vals: Dictionary = groups[name]
		if vals.size() != 1:
			continue
		if not pal_consts.has(name):
			continue
		var only: Color = vals.keys()[0]
		checked += 1
		if not _same(pal_consts[name], only):
			wrong.append("%s: palette=%s sources=%s"
				% [name, str(pal_consts[name]), str(only)])
	ok("checked the unanimous tokens against the palette (%d)" % checked,
		checked >= 10)
	ok("no unanimous token disagrees with TacticalPalette: %s" % str(wrong),
		wrong.is_empty())


# 2. The drift set is exactly what the palette documents.
func _test_conflicts_are_the_documented_ones(groups: Dictionary) -> void:
	var found: Dictionary = {}
	for name_v: Variant in groups.keys():
		var vals: Dictionary = groups[name_v]
		if vals.size() > 1:
			found[String(name_v)] = vals.size()

	var unexpected: Array = []
	for name_v: Variant in found.keys():
		var name: String = String(name_v)
		if not EXPECTED_CONFLICTS.has(name):
			unexpected.append("%s (%d values)" % [name, found[name]])
		elif int(EXPECTED_CONFLICTS[name]) != int(found[name]):
			unexpected.append("%s: %d values, palette documents %d"
				% [name, found[name], EXPECTED_CONFLICTS[name]])
	unexpected.sort()
	ok("no undocumented palette drift: %s" % str(unexpected),
		unexpected.is_empty())

	var resolved: Array = []
	for name_v: Variant in EXPECTED_CONFLICTS.keys():
		if not found.has(String(name_v)):
			resolved.append(String(name_v))
	resolved.sort()
	# Not a failure to want: this fires when someone UNIFIES a drifted token,
	# which is the point of the exercise. It fails so the conflict note in
	# TacticalPalette gets deleted in the same commit instead of rotting.
	ok("every documented conflict still exists; resolved (delete its note in TacticalPalette and its row here): %s" % str(resolved),
		resolved.is_empty())


# 3. UIChrome aliases resolve to the palette.
func _test_uichrome_aliases(pal_consts: Dictionary) -> void:
	var chrome_script: Script = UIChrome
	var chrome: Dictionary = chrome_script.get_script_constant_map()
	var pairs: Dictionary = {
		"C_BG": "C_BG", "C_BORDER": "C_BORDER", "C_HEADER": "C_HEADER",
		"C_TEXT": "C_TEXT", "C_DIM": "C_DIM_MENU", "C_ACCENT": "C_ACCENT",
		"C_WARN": "C_WARN", "C_DANGER": "C_DANGER", "C_PANEL": "C_PANEL",
		"C_PANEL_HI": "C_PANEL_HI",
	}
	var bad: Array = []
	for k_v: Variant in pairs.keys():
		var k: String = String(k_v)
		var p: String = String(pairs[k])
		if not chrome.has(k) or not pal_consts.has(p):
			bad.append("%s missing" % k)
		elif not _same(chrome[k], pal_consts[p]):
			bad.append("%s != Pal.%s" % [k, p])
	ok("UIChrome tokens come from TacticalPalette: %s" % str(bad), bad.is_empty())
	# The alias swap must not have moved any colour: UIChrome's dim is the
	# 8-file menu value, NOT TacticalView's or the war map's.
	ok("UIChrome.C_DIM is still the menu dim",
		_same(UIChrome.C_DIM, Color(0.35, 0.52, 0.43)))


# 4a. pct_col — the 0.60 / 0.30 boundary the copies disagreed on.
func _test_pct_col() -> void:
	# Canonical (inclusive) form: the boundary value reads as the HEALTHIER
	# band. This is DrydockOverlay's and DebriefScreen's behaviour; it is the
	# opposite of TacticalView's and StrategicOverlay's `>` form.
	ok("pct_col(0.60) is accent (inclusive form)",
		_same(UIChrome.pct_col(0.60), UIChrome.C_ACCENT))
	ok("pct_col(0.30) is warn (inclusive form)",
		_same(UIChrome.pct_col(0.30), UIChrome.C_WARN))
	# Away from the boundary every copy always agreed.
	ok("pct_col(1.00) is accent", _same(UIChrome.pct_col(1.0), UIChrome.C_ACCENT))
	ok("pct_col(0.59) is warn", _same(UIChrome.pct_col(0.59), UIChrome.C_WARN))
	ok("pct_col(0.29) is danger", _same(UIChrome.pct_col(0.29), UIChrome.C_DANGER))
	ok("pct_col(0.00) is danger", _same(UIChrome.pct_col(0.0), UIChrome.C_DANGER))
	# LoadoutScreen._craft_col is a different ladder, not a drifted copy of
	# this one; the thresholds stay available.
	ok("the 0.66/0.33 craft ladder survives as an override",
		_same(UIChrome.pct_col(0.60, 0.66, 0.33), UIChrome.C_WARN)
		and _same(UIChrome.pct_col(0.66, 0.66, 0.33), UIChrome.C_ACCENT)
		and _same(UIChrome.pct_col(0.32, 0.66, 0.33), UIChrome.C_DANGER))


# 4b. Zebra parity — LoadoutScreen striped odd rows, DebriefScreen even.
func _test_zebra() -> void:
	ok("row 0 sits on the base fill (canonical)",
		_same(UIChrome.zebra_col(0), UIChrome.C_PANEL))
	ok("row 1 is raised (canonical)",
		_same(UIChrome.zebra_col(1), UIChrome.C_PANEL_HI))
	ok("stripe_odd=false restores DebriefScreen's parity",
		_same(UIChrome.zebra_col(0, false), UIChrome.C_PANEL_HI)
		and _same(UIChrome.zebra_col(1, false), UIChrome.C_PANEL))


# 4c. The two sector-control families stay separate.
func _test_control_color() -> void:
	ok("strategic FRIENDLY is the HUD accent green",
		_same(UIChrome.control_color(0, Pal.CTRL_STRATEGIC), Pal.C_ACCENT))
	ok("tactical FRIENDLY is the blip green",
		_same(UIChrome.control_color(0, Pal.CTRL_TACTICAL), Pal.C_FRIENDLY_BLIP))
	ok("the two families really differ on FRIENDLY",
		not _same(Pal.C_ACCENT, Pal.C_FRIENDLY_BLIP))
	ok("both families share CONTESTED (C_WARN)",
		_same(UIChrome.control_color(1, Pal.CTRL_STRATEGIC), Pal.C_WARN)
		and _same(UIChrome.control_color(1, Pal.CTRL_TACTICAL), Pal.C_WARN))
	ok("strategic ENEMY is danger red",
		_same(UIChrome.control_color(2, Pal.CTRL_STRATEGIC), Pal.C_DANGER))
	ok("tactical ENEMY is the blip red",
		_same(UIChrome.control_color(2, Pal.CTRL_TACTICAL), Pal.C_ENEMY_BLIP))
	ok("an out-of-range control falls back to text",
		_same(UIChrome.control_color(-1, Pal.CTRL_STRATEGIC), Pal.C_TEXT)
		and _same(UIChrome.control_color(9, Pal.CTRL_TACTICAL), Pal.C_TEXT))


# ---------------------------------------------------------------------------
# Scanning
# ---------------------------------------------------------------------------

# token name -> { Color: [ "<file>", ... ] } for every `const C_X := Color(...)`
# declared in the scanned directories. Aliases (`const C_X = C_Y`) are skipped
# on purpose: only literal declarations can drift.
func _scan_palette_literals() -> Dictionary:
	var out: Dictionary = {}
	var re := RegEx.new()
	re.compile("^const\\s+(C_[A-Z_0-9]+)\\s*:?=\\s*Color\\(([^)]*)\\)")
	for dir_v: Variant in SCAN_DIRS:
		var dir: String = String(dir_v)
		for f: String in DirAccess.get_files_at(dir):
			if not f.ends_with(".gd"):
				continue
			var src: String = FileAccess.get_file_as_string("%s/%s" % [dir, f])
			for line: String in src.split("\n"):
				var m: RegExMatch = re.search(line)
				if m == null:
					continue
				var name: String = m.get_string(1)
				var col: Color = _parse_color(m.get_string(2))
				if not out.has(name):
					out[name] = {}
				var vals: Dictionary = out[name]
				if not vals.has(col):
					vals[col] = []
				(vals[col] as Array).append(f)
	return out


func _parse_color(args: String) -> Color:
	var parts: PackedStringArray = args.split(",")
	var c := Color(0, 0, 0, 1)
	if parts.size() > 0: c.r = float(parts[0].strip_edges())
	if parts.size() > 1: c.g = float(parts[1].strip_edges())
	if parts.size() > 2: c.b = float(parts[2].strip_edges())
	if parts.size() > 3: c.a = float(parts[3].strip_edges())
	return c


# Colors round-trip through text, so compare with a tolerance rather than ==.
func _same(a: Variant, b: Variant) -> bool:
	if typeof(a) != TYPE_COLOR or typeof(b) != TYPE_COLOR:
		return false
	var x: Color = a
	var y: Color = b
	return absf(x.r - y.r) < 0.0005 and absf(x.g - y.g) < 0.0005 \
		and absf(x.b - y.b) < 0.0005 and absf(x.a - y.a) < 0.0005
