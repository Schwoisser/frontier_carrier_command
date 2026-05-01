extends Node2D

# =============================================================================
#  JumpTransition — animated hyperspace jump screen.
#  Plays for DURATION seconds then advances to TACTICAL.
#  All rendering via draw_* — no sprites.
# =============================================================================

const DURATION := 2.5

const C_BG     := Color(0.00, 0.00, 0.02)
const C_STREAK := Color(0.22, 0.92, 0.48)
const C_DIM    := Color(0.32, 0.50, 0.40)

var _timer       := 0.0
var _pulse       := 0.0
var _done        := false
var _sector_name := ""

# Each streak: {angle, base_len, speed_mult, width, alpha_mult}
var _streaks: Array = []


func _ready() -> void:
	if GameManager.current_mission != null:
		var idx := GameManager.current_mission.target_sector_idx
		if idx >= 0 and idx < WarStateManager.sectors.size():
			_sector_name = WarStateManager.sectors[idx].sector_name

	# Streaks per SPRITES.md §12 hyperspace tunnel: 80 rays from a small
	# central radius (16–36 px) sweeping outward.
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(_sector_name) ^ 0xC0FFEE
	for i in 80:
		_streaks.append({
			"angle":      (float(i) / 80.0) * TAU + rng.randf_range(-0.04, 0.04),
			"start_r":    32.0 + float(i % 6) * 8.0,   # SVG: 16+(i%6)*4 ×2 game scale
			"base_len":   rng.randf_range(40.0, 260.0),
			"speed_mult": rng.randf_range(0.6, 1.4),
			"width":      rng.randf_range(0.6, 1.6),
			"alpha_mult": 0.18 + float(i % 5) * 0.14,
		})

	SoundManager.jump_tone()


func _process(delta: float) -> void:
	_timer += delta
	_pulse  = fmod(_pulse + delta * 3.5, TAU)

	if _timer >= DURATION and not _done:
		_done = true
		get_node("/root/Main").go_to(GameManager.State.TACTICAL)

	queue_redraw()


func _draw() -> void:
	var font     := ThemeDB.fallback_font
	var progress := clampf(_timer / DURATION, 0.0, 1.0)
	var cx       := 640.0
	var cy       := 360.0

	# Background
	draw_rect(Rect2(0, 0, 1280, 720), C_BG)

	# Tunnel rotation — gives the streak field a slow swirl per SVG keyframes
	var swirl: float = _timer * 0.35

	# Streaks — emerge from centre and fly outward
	for st in _streaks:
		var cycle: float = fmod(_timer * float(st["speed_mult"]) * 0.55, 1.0)
		var env: float = float(sin(cycle * PI))
		var alpha: float = progress * env * float(st["alpha_mult"]) * 1.10
		if alpha < 0.02:
			continue

		var start_r: float = float(st["start_r"])
		var dist: float = start_r + cycle * 680.0 * (0.4 + progress * 0.6)
		var length: float = float(st["base_len"]) * (0.2 + progress * 1.8) \
			* (1.0 - cycle * 0.35)
		var ang: float = float(st["angle"]) + swirl
		var dir    := Vector2(cos(ang), sin(ang))
		var p1     := Vector2(cx, cy) + dir * dist
		var p2     := p1 + dir * length
		var col    := Color(C_STREAK.r, C_STREAK.g, C_STREAK.b, alpha)
		draw_line(p1, p2, col, st["width"])

	# Singularity per SVG §12 — black-fill circle with thin accent stroke,
	# faint outer ring at ~2.2× radius. Sits beneath the carrier blip.
	var sing_r := 20.0 + progress * 6.0
	draw_circle(Vector2(cx, cy), sing_r, Color(0, 0, 0, 1))
	draw_arc(Vector2(cx, cy), sing_r, 0.0, TAU, 48,
		Color(C_STREAK.r, C_STREAK.g, C_STREAK.b, 0.85), 1.0)
	draw_arc(Vector2(cx, cy), sing_r * 2.2, 0.0, TAU, 64,
		Color(C_STREAK.r, C_STREAK.g, C_STREAK.b, 0.40), 1.0)

	# Carrier blip at centre — size scales with carrier class (Escort/Fleet/Super)
	var carrier_class: int = GameManager.carrier_class \
		if "carrier_class" in GameManager else 0
	var base_sz: float = 12.0 + float(carrier_class) * 3.0
	var blip_col := Color(C_STREAK.r, C_STREAK.g, C_STREAK.b,
		0.70 + abs(sin(_pulse)) * 0.30)
	var sz := base_sz + progress * 4.0
	draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz),
		Color(blip_col.r, blip_col.g, blip_col.b, 0.18))
	draw_rect(Rect2(cx - sz * 0.5, cy - sz * 0.5, sz, sz), blip_col, false, 1.6)
	draw_line(Vector2(cx - sz * 0.44, cy), Vector2(cx + sz * 0.44, cy), blip_col, 1.2)
	draw_line(Vector2(cx, cy - sz * 0.44), Vector2(cx, cy + sz * 0.44), blip_col, 1.2)
	# Class-tier ticks above (Fleet+ adds extra mast detail)
	if carrier_class >= 1:
		draw_line(Vector2(cx, cy - sz * 0.5), Vector2(cx, cy - sz * 0.5 - 3.0),
			blip_col, 1.0)
	if carrier_class >= 2:
		draw_line(Vector2(cx - 2.0, cy - sz * 0.5 - 2.0),
			Vector2(cx + 2.0, cy - sz * 0.5 - 2.0), blip_col, 1.0)

	# Labels
	var pulse_a: float = 0.65 + float(abs(sin(_pulse * 1.3))) * 0.35
	draw_string(font, Vector2(cx - 68, cy - 60),
		"JUMP IN PROGRESS",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
		Color(C_STREAK.r, C_STREAK.g, C_STREAK.b, pulse_a))

	if _sector_name != "":
		var dest_lbl := "DESTINATION: %s" % _sector_name.to_upper()
		draw_string(font, Vector2(cx - dest_lbl.length() * 3.6, cy + 52),
			dest_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
			Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.85))

	# Progress bar
	draw_rect(Rect2(240, 692, 800, 5), Color(0.06, 0.10, 0.08))
	draw_rect(Rect2(240, 692, 800.0 * progress, 5),
		Color(C_STREAK.r, C_STREAK.g, C_STREAK.b, 0.80))
	draw_rect(Rect2(240, 692, 800, 5), Color(0.14, 0.26, 0.20), false, 0.8)

	# White flash at the very end (last 12% of animation)
	if progress > 0.88:
		var flash_a := clampf((progress - 0.88) / 0.12, 0.0, 1.0)
		draw_rect(Rect2(0, 0, 1280, 720),
			Color(1.0, 1.0, 1.0, flash_a * 0.95))
