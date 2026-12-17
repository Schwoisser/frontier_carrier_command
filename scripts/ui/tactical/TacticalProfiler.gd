extends RefCounted

# F3 shows rolling phase timings. F11 prints a percentile report.

const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV
const _PERF_WINDOW := 120
var samples: Dictionary = {}  # phase_name (String) -> Array[int] (usec)
var _started:      Dictionary = {}  # phase_name -> int (start usec)
var hud_visible: bool = false  # F3 toggles the on-screen perf overlay


func _init(view: TV) -> void:
	tv = view


func begin(phase: String) -> void:
	_started[phase] = Time.get_ticks_usec()


func finish(phase: String) -> void:
	var t1: int = Time.get_ticks_usec()
	var dt: int = t1 - int(_started.get(phase, t1))
	var arr: Array = samples.get(phase, [])
	arr.append(dt)
	if arr.size() > _PERF_WINDOW:
		arr.pop_front()
	samples[phase] = arr


func _mean_us(phase: String) -> float:
	var arr: Array = samples.get(phase, [])
	if arr.is_empty():
		return 0.0
	var sum := 0
	for v in arr:
		sum += int(v)
	return float(sum) / float(arr.size())


func draw_hud(font: Font) -> void:
	# F3 overlay — fixed bottom-left, two compact lines. Live rolling means.
	# Drawn last in _draw_hud so the overlay's own draw cost is excluded from
	# the draw_hud measurement.
	if not hud_visible:
		return
	var compute_phases: Array = ["ai_friendly", "ai_enemy", "hazard", "weapons",
		"projectiles", "fog", "dock_repair", "mission"]
	var draw_phases: Array = ["draw_hazards", "draw_units", "draw_ghosts",
		"draw_detect_arcs", "draw_trails", "draw_projectiles", "draw_effects",
		"draw_hud", "draw_minimap"]
	var line1 := "P "
	for ph: String in compute_phases:
		line1 += "%s %.1f " % [ph.substr(0, 4), _mean_us(ph) / 1000.0]
	var line2 := "D "
	for ph: String in draw_phases:
		var tag: String = ph.replace("draw_", "")
		line2 += "%s %.1f " % [tag.substr(0, 4), _mean_us(ph) / 1000.0]
	var total_us: float = _mean_us("process_total") + _mean_us("draw_total")
	var total_ms: float = total_us / 1000.0
	var fps: float = (1000.0 / total_ms) if total_ms > 0.0 else 0.0
	var line3 := "TOT %.2f ms (%.1f fps) units=%d proj=%d zoom=%.3f" \
		% [total_ms, fps, tv._units.size(), tv._projectiles.size(), tv.cam_zoom]
	var bg_h: float = 44.0
	var y0: float = 720.0 - bg_h - 6.0
	tv.draw_rect(Rect2(4, y0, 1100, bg_h), Color(0, 0, 0, 0.55))
	tv.draw_string(font, Vector2(8, y0 + 12),  line1, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_TEXT)
	tv.draw_string(font, Vector2(8, y0 + 24),  line2, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_TEXT)
	tv.draw_string(font, Vector2(8, y0 + 38),  line3, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_ACCENT)


func dump() -> void:
	if samples.is_empty():
		print("[PERF] no samples yet")
		return
	# Stable phase order: roughly mirroring the per-frame call order.
	var order: Array = [
		"process_total",
		"  ai_friendly",
		"  ai_enemy",
		"  hazard",
		"  weapons",
		"  projectiles",
		"  dock_repair",
		"  mission",
		"  fog",
		"draw_total",
		"  draw_world",
		"    draw_grid",
		"    draw_hazards",
		"    draw_overlays",
		"    draw_detect_arcs",
		"    draw_trails",
		"    draw_units",
		"    draw_ghosts",
		"    draw_projectiles",
		"    draw_effects",
		"  draw_hud",
		"  draw_minimap",
	]
	# Anything sampled but absent from the fixed order is appended rather than
	# dropped. Silently discarding unknown phases makes ad-hoc instrumentation
	# look like it measured nothing, which costs more time than the ordering
	# saves. Extras are prefixed so they read as additions to the tree.
	var known: Dictionary = {}
	for ph: String in order:
		known[ph.strip_edges()] = true
	var extra: Array = []
	for key: String in samples.keys():
		if not known.has(key):
			extra.append("  * " + key)
	extra.sort()
	order.append_array(extra)

	var total_mean := 0.0
	var rows: Array = []
	for ph: String in order:
		var key: String = ph.strip_edges().trim_prefix("* ")
		if not samples.has(key):
			continue
		var arr: Array = samples[key]
		if arr.is_empty():
			continue
		var s: Array = arr.duplicate()
		s.sort()
		var n := s.size()
		var sum := 0
		for v in s:
			sum += int(v)
		var mean := float(sum) / float(n)
		var p50 := int(s[n / 2])
		var p95 := int(s[mini(n - 1, int(n * 0.95))])
		var mx  := int(s[n - 1])
		rows.append([ph, mean, p50, p95, mx])
		# Only top-level rows (no leading spaces) feed the share total — sub-
		# phases nest inside process_total / draw_total and would double-count.
		if not ph.begins_with("  "):
			total_mean += mean
	var n_units: int = tv._units.size()
	var n_proj: int = tv._projectiles.size()
	print("\n[PERF] window=%d frames units=%d projectiles=%d zoom=%.3f" \
		% [_PERF_WINDOW, n_units, n_proj, tv.cam_zoom])
	print("  PHASE                  mean    p50    p95    max      %")
	for row in rows:
		var pct: float = 0.0
		if total_mean > 0.0 and not String(row[0]).begins_with("  "):
			pct = (float(row[1]) / total_mean) * 100.0
		var pct_s: String = "%5.1f" % pct if pct > 0.0 else "    -"
		print("  %-22s %5.0f  %5d  %5d  %5d   %s" \
			% [String(row[0]), float(row[1]), int(row[2]), int(row[3]), int(row[4]), pct_s])
	print("  TOTAL mean (process+draw): %.0f us  (60 fps budget = 16667 us)" \
		% total_mean)
