class_name TacticalHud
extends RefCounted

# ---------------------------------------------------------------------------
# TacticalHud — the tactical HUD, peeled off TacticalView (RefactorPlan
# Phase 4, step 15).
#
#     const TacticalHud = preload("res://scripts/ui/TacticalHud.gd")
#
# STATELESS BY CONSTRUCTION. Every entry is a `static func` taking the canvas
# and plain data; this module holds no state at all.
#
# That is not a style preference. SectorSimDriver keeps several live
# TacticalView instances at once, so a static member here would be SHARED
# between them — the same cross-instance trap that kept CombatResolution's
# `_wcand*` scratch buffers on the view. In particular the nine HUD hit rects
# (`_btn_strategic`, `_btn_shop`, `_btn_drydock`, `_btn_insysjump`,
# `_btn_jump`, `_btn_resupply`, `_order_btn_rects`, `_btn_launch_wing`,
# `_hangar_row_rects`) STAY per-view members, because `_input` and
# `_handle_left_click` stay on the view and read them there.
#
# ENTRY SHAPE — `static func draw_x(canvas: CanvasItem, …plain data…)`.
# Two reasons, both load-bearing:
#   * tests/unit/TestStaticDraw.gd discovers an entry by finding `: CanvasItem`
#     in its signature and then FAILS unless a hand-written case covers it. A
#     `(view, …)` signature — the convention for the sim modules under
#     scripts/sim — is invisible to that scan, so taking the view would give
#     up the only free gate this step has.
#   * Resolving the data view-side keeps `_local_team` from crossing into a
#     render module, which is the invariant step 11 established for
#     MinimapVisuals (see `_minimap_blips` / `_minimap_jp_rings`).
#
# WHAT IS COVERED. tests/unit/TestTacticalHud.gd (177 assertions) pins the
# hit-rect contract: each rect's geometry, then the ROUND TRIP — click the
# rect the draw pass produced and assert the command or overlay that results.
# Anything peeled here that writes a rect is gated by that suite.
# tests/unit/TestStaticDraw.gd smoke-covers every entry below.
#
# A NOTE ON THE GUARD THAT NEARLY WENT BLIND.
# TestMultiplayerSim._test_draw_paths_do_not_mutate_sim_state walks the draw
# call graph asserting nothing reachable mints a leader or a player record. It
# used to scan the literal path "res://scripts/ui/TacticalView.gd", so moving
# draw code into this file would have left it PASSING over a shrinking root
# set. It now scans both files. Any future HUD file must be added there too.
# ---------------------------------------------------------------------------

const Pal = preload("res://scripts/render/TacticalPalette.gd")
const TUnit = preload("res://scripts/sim/TUnit.gd")
const WingData = preload("res://scripts/data/WingData.gd")


# ---------------------------------------------------------------------------
# F3 performance overlay
# ---------------------------------------------------------------------------

# Fixed bottom-left, three compact lines of live rolling means. TacticalView
# draws this LAST so the overlay's own cost is excluded from the draw_hud
# measurement, and gates it on `_perf_hud_visible` before calling.
#
# `mean_us` is a Callable (phase name -> microseconds); the phase lists live
# here rather than on the view so the labels and their order are owned in one
# place. Passing the lookup instead of a pre-built Dictionary is what keeps
# the view from having to know the phase names at all.
static func draw_perf_hud(canvas: CanvasItem, font: Font, mean_us: Callable,
		unit_count: int, proj_count: int, zoom: float) -> void:
	var compute_phases: Array = ["ai_friendly", "ai_enemy", "hazard", "weapons",
		"projectiles", "fog", "dock_repair", "mission"]
	var draw_phases: Array = ["draw_hazards", "draw_units", "draw_ghosts",
		"draw_detect_arcs", "draw_trails", "draw_projectiles", "draw_effects",
		"draw_hud", "draw_minimap"]
	var line1 := "P "
	for ph: String in compute_phases:
		line1 += "%s %.1f " % [ph.substr(0, 4), float(mean_us.call(ph)) / 1000.0]
	var line2 := "D "
	for ph: String in draw_phases:
		var tag: String = ph.replace("draw_", "")
		line2 += "%s %.1f " % [tag.substr(0, 4), float(mean_us.call(ph)) / 1000.0]
	var total_us: float = float(mean_us.call("process_total")) \
		+ float(mean_us.call("draw_total"))
	var total_ms: float = total_us / 1000.0
	var fps: float = (1000.0 / total_ms) if total_ms > 0.0 else 0.0
	var line3 := "TOT %.2f ms (%.1f fps) units=%d proj=%d zoom=%.3f" \
		% [total_ms, fps, unit_count, proj_count, zoom]
	var bg_h: float = 44.0
	var y0: float = 720.0 - bg_h - 6.0
	canvas.draw_rect(Rect2(4, y0, 1100, bg_h), Color(0, 0, 0, 0.55))
	canvas.draw_string(font, Vector2(8, y0 + 12), line1,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_TEXT)
	canvas.draw_string(font, Vector2(8, y0 + 24), line2,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_TEXT)
	canvas.draw_string(font, Vector2(8, y0 + 38), line3,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_ACCENT)


# ---------------------------------------------------------------------------
# Order rosette (§16)
# ---------------------------------------------------------------------------
#
# Geometry is pure trig around a centre point `_input` supplies, so unlike the
# rest of the HUD the rosette has NO draw->input dependency: nothing here
# writes a hit rect. `rosette_slice_at` is the inverse of
# `rosette_slice_angle`, and TacticalView calls it straight out of `_input`
# through a forwarder — the same shape `_svg_pt` keeps for `BlipVisuals`.
# tests/unit/TestStaticDraw.gd pins the two against each other, as it already
# does for `MinimapVisuals.minimap_rect` / `minimap_to_world`; a drift between
# them is a "clicked ATTACK, got PATROL" bug.
#
# Palette note: the hover/idle label colour is `Pal.C_FRIENDLY_BLIP`, which is
# TacticalView's `C_FRIENDLY` under the palette's own name — identical value
# (0.20, 0.90, 0.45), see TacticalPalette's C_FRIENDLY_BLIP comment.

const ROSETTE_R_OUT := 92.0
const ROSETTE_R_IN  := 32.0
const ROSETTE_SLICES := 6
# One definition, two readers. TacticalView used to carry a byte-identical
# ORDER_LABELS for the wing panel and the inspect tooltip while the rosette
# carried this copy; they are the same six WingOrder labels (WAYPOINT, the
# seventh enum value, is deliberately unlabelled in both). Merged when the
# tooltip moved here. The view reads TacticalHud.ORDER_LABELS for the wing
# panel it still owns.
const ORDER_LABELS := ["ESCORT", "ATTACK", "STRIKE",
	"PATROL", "RECALL", "RECON"]
const ROSETTE_LABELS := ORDER_LABELS

# TacticalView.WingOrder.WAYPOINT, the one order with no label. This module
# cannot preload TacticalView to name the enum — the view preloads THIS file,
# so the dependency only runs one way. The index is pinned against the real
# enum by TestStaticDraw._test_rosette_geometry, which is what keeps a new
# order inserted mid-enum from silently relabelling every slice.
const ORDER_WAYPOINT: int = 6


static func rosette_slice_angle(i: int) -> float:
	# Slice 0 sits at top (-π/2). Increases CW.
	return -PI * 0.5 + (float(i) / float(ROSETTE_SLICES)) * TAU

static func rosette_slice_at(screen_pos: Vector2, center: Vector2) -> int:
	var d: Vector2 = screen_pos - center
	var dist: float = d.length()
	if dist < ROSETTE_R_IN or dist > ROSETTE_R_OUT + 22.0:
		return -1
	var ang: float = atan2(d.y, d.x)
	# Snap angle into [-π/2, 3π/2] so slice 0 (top) is the first range
	var rel: float = fposmod(ang - (-PI * 0.5 - PI / float(ROSETTE_SLICES)), TAU)
	return int(rel / (TAU / float(ROSETTE_SLICES))) % ROSETTE_SLICES

static func draw_rosette(canvas: CanvasItem, font: Font, center: Vector2, hover: int, wing_idx: int, class_label: String) -> void:
	var c := center
	# Backdrop dim ring + crosshairs (mirrors §16 grid)
	canvas.draw_arc(c, ROSETTE_R_OUT + 18.0, 0.0, TAU, 64,
		Color(0.14, 0.26, 0.20, 0.55), 0.6)
	canvas.draw_line(c + Vector2(-ROSETTE_R_OUT - 28.0, 0),
		c + Vector2(ROSETTE_R_OUT + 28.0, 0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)
	canvas.draw_line(c + Vector2(0, -ROSETTE_R_OUT - 28.0),
		c + Vector2(0,  ROSETTE_R_OUT + 28.0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)

	var step: float = TAU / float(ROSETTE_SLICES)

	# Slice donut wedges
	for i in ROSETTE_SLICES:
		var a0: float = rosette_slice_angle(i) - step * 0.5
		var a1: float = rosette_slice_angle(i) + step * 0.5
		var pts := PackedVector2Array()
		# Outer arc forward
		var n_arc := 10
		for k in range(n_arc + 1):
			var t: float = float(k) / float(n_arc)
			var ang: float = lerp(a0, a1, t)
			pts.append(c + Vector2(cos(ang), sin(ang)) * ROSETTE_R_OUT)
		# Inner arc back
		for k in range(n_arc + 1):
			var t: float = float(k) / float(n_arc)
			var ang: float = lerp(a1, a0, t)
			pts.append(c + Vector2(cos(ang), sin(ang)) * ROSETTE_R_IN)
		var hi: bool = (i == hover)
		# Hover slice lifts toward C_SELECT (UI.html board 2); idle stays a
		# faint panel-green wedge.
		var fill: Color = Color(Pal.C_SELECT.r, Pal.C_SELECT.g, Pal.C_SELECT.b, 0.28) if hi \
			else Color(0.06, 0.22, 0.12, 0.55)
		canvas.draw_colored_polygon(pts, fill)
		pts.append(pts[0])
		canvas.draw_polyline(pts, Pal.C_SELECT if hi else Pal.C_ACCENT, 1.4 if hi else 1.0)

		# Glyph at radial midpoint
		var mid_a: float = rosette_slice_angle(i)
		var mid_r: float = (ROSETTE_R_OUT + ROSETTE_R_IN) * 0.5
		var gp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * mid_r
		rosette_glyph(canvas, gp, i)

		# Outer label
		var lp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (ROSETTE_R_OUT + 14.0)
		var lab: String = ROSETTE_LABELS[i]
		var l_size := font.get_string_size(lab,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
		var l_col: Color = Pal.C_SELECT if hi else Pal.C_FRIENDLY_BLIP
		canvas.draw_string(font, lp - Vector2(l_size.x * 0.5, -3.5),
			lab, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, l_col)

		# Inner key digit
		var kp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (ROSETTE_R_IN + 12.0)
		canvas.draw_string(font, kp + Vector2(-3, 4),
			"%d" % (i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Pal.C_DIM)

	# Center hub: bay tag + class
	canvas.draw_circle(c, ROSETTE_R_IN, Color(0.04, 0.06, 0.10, 0.95))
	canvas.draw_arc(c, ROSETTE_R_IN, 0.0, TAU, 48, Pal.C_ACCENT, 1.4)
	var bay_lbl := "B%d" % (wing_idx + 1)
	var bay_size := font.get_string_size(bay_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	canvas.draw_string(font, c + Vector2(-bay_size.x * 0.5, -2),
		bay_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Pal.C_ACCENT)
	var cls_lbl: String = class_label
	var cls_size := font.get_string_size(cls_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	canvas.draw_string(font, c + Vector2(-cls_size.x * 0.5, 12),
		cls_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Pal.C_FRIENDLY_BLIP)

static func rosette_glyph(canvas: CanvasItem, p: Vector2, slice_idx: int) -> void:
	# Compact silhouettes per §16 — drawn relative to point p.
	match slice_idx:
		0:   # ESCORT — shield
			var pts := PackedVector2Array([
				p + Vector2( 0, -7),
				p + Vector2( 6, -3),
				p + Vector2( 6,  4),
				p + Vector2( 0,  8),
				p + Vector2(-6,  4),
				p + Vector2(-6, -3),
			])
			pts.append(pts[0])
			canvas.draw_polyline(pts, Pal.C_ACCENT, 1.2)
		1:   # ATTACK — solid triangle
			var pts := PackedVector2Array([
				p + Vector2( 0, -7),
				p + Vector2( 6,  5),
				p + Vector2(-6,  5),
			])
			canvas.draw_colored_polygon(pts, Pal.C_ACCENT)
		2:   # STRIKE — circle + crosshair line
			canvas.draw_arc(p, 6.0, 0.0, TAU, 24, Pal.C_ACCENT, 1.2)
			canvas.draw_line(p + Vector2(0, -9), p + Vector2(0, 6), Pal.C_ACCENT, 1.2)
		3:   # PATROL — dashed circle + center dot
			var seg := 12
			for k in seg:
				if k % 2 == 0:
					var a0: float = float(k) / float(seg) * TAU
					var a1: float = float(k + 1) / float(seg) * TAU
					canvas.draw_line(
						p + Vector2(cos(a0), sin(a0)) * 6.0,
						p + Vector2(cos(a1), sin(a1)) * 6.0,
						Pal.C_ACCENT, 1.0)
			canvas.draw_circle(p, 1.4, Pal.C_ACCENT)
		4:   # RECALL — chevron + downstroke
			canvas.draw_line(p + Vector2(-6, -4), p + Vector2(0, 2), Pal.C_ACCENT, 1.4)
			canvas.draw_line(p + Vector2(0, 2), p + Vector2(6, -4), Pal.C_ACCENT, 1.4)
			canvas.draw_line(p + Vector2(0, 2), p + Vector2(0, 9), Pal.C_ACCENT, 1.4)
		5:   # RECON — cross + center dot
			canvas.draw_line(p + Vector2(0, -7), p + Vector2(0, 7), Pal.C_ACCENT, 1.2)
			canvas.draw_line(p + Vector2(-7, 0), p + Vector2(7, 0), Pal.C_ACCENT, 1.2)
			canvas.draw_circle(p, 1.4, Pal.C_ACCENT)

# ---------------------------------------------------------------------------
# Multiplayer roster panel
# ---------------------------------------------------------------------------
#
# No hit rects — the panel is read-only chrome. Three view-only reads are
# resolved by TacticalView and handed in rather than reached for here:
#   * `connected` — `multiplayer` is a Node property and this is a RefCounted.
#     The view fetches the peer list ONCE per panel, as it already did.
#   * `tick_value` — the `_lockstep.confirmed_tick ?? _sim_tick` ladder.
#   * `stalled`    — `_lockstep.active and _lockstep_stall_frames >= WARN`.
# `local_team` IS a parameter, and that is correct: it only orders the rows so
# your own side reads top-down. That is presentation, which is exactly the
# scope CLAUDE.md gives `_local_team`; the sim never sees it.
#
# TWO CALLS THAT MUST STAY AS THEY ARE, both guarded by
# TestMultiplayerSim._test_draw_paths_do_not_mutate_sim_state:
#   * `GameManager.player_or_null(pid)` — NOT `player(pid)`, which lazily
#     INSERTS into a registry whose insertion order decides carrier spawn
#     order, and so unit ids.
#   * the local-side-first row loop — it is presentation order only and must
#     never be mistaken for a sim ordering.
#
# `pct_col` is passed as a Callable rather than using `UIChrome.pct_col`:
# TacticalView's is EXCLUSIVE (`> 0.6` / `> 0.3`) and UIChrome's is inclusive,
# so they disagree at exactly 60% and 30% hull. Adopting the shared one is a
# behaviour change that belongs in its own commit.

const MP_PANEL_X: float = 1016.0
const MP_PANEL_Y: float =   52.0
const MP_PANEL_W: float =  256.0
const MP_ROW_H:   float =   30.0


static func draw_mp_panel(canvas: CanvasItem, font: Font, units: Dictionary,
		carrier_ids: Dictionary, local_team: int, tick_value: int,
		coop_difficulty: int, connected: Array, pct_col: Callable,
		net_lost_msg: String, stalled: bool) -> void:
	var nm = NetManager
	var roster: Array = nm.players
	# Header + one row per player + a team divider per side.
	var h: float = 22.0 + float(roster.size()) * MP_ROW_H + 14.0
	canvas.draw_rect(Rect2(MP_PANEL_X, MP_PANEL_Y, MP_PANEL_W, h), Pal.C_HUD_BG)
	canvas.draw_rect(Rect2(MP_PANEL_X, MP_PANEL_Y, MP_PANEL_W, h), Pal.C_BORDER, false, 1.0)

	var mode_label: String = String(nm.match_mode).to_upper()
	if nm.is_coop():
		mode_label += " · " + ["RECRUIT", "VETERAN", "ELITE"][coop_difficulty]
	canvas.draw_string(font, Vector2(MP_PANEL_X + 8, MP_PANEL_Y + 15), mode_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_ACCENT)
	var tick_label := "T %d" % tick_value
	var tw := font.get_string_size(tick_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	canvas.draw_string(font, Vector2(MP_PANEL_X + MP_PANEL_W - 8 - tw, MP_PANEL_Y + 15),
		tick_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Pal.C_DIM)

	# Live-craft counts for EVERY player in one pass over _units. Drawing them
	# per row meant walking all units once per player — O(players x units) every
	# frame, which at 4v4 is 8 x 168 for a number that fits in one sweep.
	var live_by_peer: Dictionary = {}
	for u: TUnit in units.values():
		if u.is_wing and not u.ai_controlled and u.hull > 0.0:
			live_by_peer[u.owner_peer_id] = int(live_by_peer.get(u.owner_peer_id, 0)) + 1
	# `connected` (ENet's peer list) is resolved by the view and handed in:
	# `multiplayer` is a Node property and this module is a RefCounted. The
	# view still fetches it ONCE per panel, not once per row.

	# Players, grouped by side with the local player's side first so your own
	# team reads top-down without hunting for it.
	var y: float = MP_PANEL_Y + 26.0
	for side in [local_team, 1 - local_team]:
		for entry in roster:
			if int(entry["team"]) != side:
				continue
			draw_mp_player_row(canvas, font, entry, y,
				int(live_by_peer.get(int(entry["peer_id"]), 0)), connected,
				units, carrier_ids, local_team, pct_col)
			y += MP_ROW_H

	draw_net_status(canvas, font, MP_PANEL_Y + h + 6.0, net_lost_msg, stalled)


static func draw_mp_player_row(canvas: CanvasItem, font: Font, entry: Dictionary,
		y: float, live: int, connected: Array, units: Dictionary,
		carrier_ids: Dictionary, local_team: int, pct_col: Callable) -> void:
	var pid := int(entry["peer_id"])
	var side := int(entry["team"])
	var is_me: bool = pid == GameManager.local_peer_id
	var carrier: TUnit = units.get(carrier_ids.get(pid, -1)) as TUnit
	var dead: bool = carrier == null or carrier.hull <= 0.0

	# Side stripe — the same three-way read the blips use, so the panel and the
	# map agree at a glance.
	var stripe: Color = Pal.C_ENEMY_BLIP
	if side == local_team:
		stripe = Pal.C_FRIENDLY_BLIP if is_me else Pal.C_ALLY
	canvas.draw_rect(Rect2(MP_PANEL_X + 4, y, 3, MP_ROW_H - 6), stripe)

	# Faction tag, then the name. The tag stays dim: colour means side (the
	# stripe), never faction (specs/factions.md §2).
	var fac_tag: String = NetManager.entry_faction_tag(entry)
	canvas.draw_string(font, Vector2(MP_PANEL_X + 13, y + 10), fac_tag,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Pal.C_DIM)
	var name_x: float = MP_PANEL_X + 19.0 \
		+ font.get_string_size(fac_tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	var name_col: Color = Pal.C_DIM if dead else Pal.C_TEXT
	var pname: String = String(entry["name"])
	if is_me:
		pname += "  (YOU)"
	canvas.draw_string(font, Vector2(name_x, y + 10), pname,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, name_col)

	if dead:
		canvas.draw_string(font, Vector2(MP_PANEL_X + MP_PANEL_W - 52, y + 10),
			"DESTROYED", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Pal.C_DANGER)
		return

	# Live craft count (counted once for all rows by the caller) plus round-trip
	# time where ENet can tell us — the host sees every client, a client only
	# sees the server. RTT is informational; lockstep correctness never depends
	# on it, so an unknown value just drops off the row rather than showing "?".
	var cnt := "%d CRAFT" % live
	var rtt: int = NetManager.peer_rtt_ms(pid, connected)
	if rtt >= 0:
		cnt = "%d ms · %s" % [rtt, cnt]
	var cw := font.get_string_size(cnt, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	canvas.draw_string(font, Vector2(MP_PANEL_X + MP_PANEL_W - 8 - cw, y + 10),
		cnt, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Pal.C_DIM)

	# Micro resource strip: hull (from the live TUnit — the authoritative sim
	# value) plus that player's own fuel / ammo stores.
	# player_or_null, never player(): the lazy mint would insert registry
	# entries from a draw pass, in local-team-first order (see the loop in
	# _draw_mp_panel) — i.e. a different registry order per client, and that
	# order decides carrier spawn order and so unit ids.
	var ps: PlayerState = GameManager.player_or_null(pid)
	var fuel: float = GameManager.fuel if is_me else (ps.fuel if ps != null else 0.0)
	var ammo: float = GameManager.munitions if is_me else (ps.munitions if ps != null else 0.0)
	draw_mp_microbar(canvas, MP_PANEL_X + 13,  y + 15, 110.0, carrier.hull, pct_col.call(carrier.hull))
	draw_mp_microbar(canvas, MP_PANEL_X + 129, y + 15,  52.0, fuel, Pal.C_DIM)
	draw_mp_microbar(canvas, MP_PANEL_X + 187, y + 15,  52.0, ammo, Pal.C_DIM)


static func draw_mp_microbar(canvas: CanvasItem, x: float, y: float, w: float,
		pct: float, col: Color) -> void:
	canvas.draw_rect(Rect2(x, y, w, 4), Color(Pal.C_BORDER.r, Pal.C_BORDER.g, Pal.C_BORDER.b, 0.8))
	canvas.draw_rect(Rect2(x, y, w * clampf(pct, 0.0, 1.0), 4), col)


# Why is the world frozen? A lockstep stall and a dropped peer both look like a
# hang; this is the line that distinguishes them. Connection loss is sticky —
# v1 has no reconnect (spec §8) — so it outranks the transient stall warning.


static func draw_net_status(canvas: CanvasItem, font: Font, y: float,
		net_lost_msg: String, stalled: bool) -> void:
	var msg := ""
	var col := Pal.C_WARN
	if not net_lost_msg.is_empty():
		msg = net_lost_msg
		col = Pal.C_DANGER
	elif stalled:
		msg = "WAITING FOR PLAYERS…"
	if msg.is_empty():
		return
	var w := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 16.0
	canvas.draw_rect(Rect2(MP_PANEL_X, y, w, 20), Pal.C_HUD_BG)
	canvas.draw_rect(Rect2(MP_PANEL_X, y, 2, 20), col)
	canvas.draw_string(font, Vector2(MP_PANEL_X + 8, y + 14), msg,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)



# ---------------------------------------------------------------------------
# Inspect tooltip
# ---------------------------------------------------------------------------
#
# No hit rects — hovering is handled by the view, which decides WHICH unit to
# inspect and then hands the resolved facts here. Six view calls became
# parameters rather than being reached for: `_side_color`, `_hull_label`,
# `_is_friendly_view`, `_wing_data_for`, `_wing_is_dry` and `_mission_time`.
#
# `_wing_data_for` in particular stays on the view ON PURPOSE. It is one of
# four draw panels that reach it, and it is careful to use
# `GameManager.player_or_null` rather than `player()`, whose lazy insert would
# add a registry entry from a draw pass — on the drawing client only, since a
# hidden instance never draws, and the registry's insertion order feeds
# carrier spawn order and so unit ids. Keeping the call view-side keeps that
# hazard where TestMultiplayerSim's draw-path guard has always watched it.

static func draw_inspect_tooltip(canvas: CanvasItem, unit: TUnit, font: Font,
		accent: Color, type_label: String, friendly: bool, wd: WingData,
		is_dry: bool, mission_time: float, screen_pos: Vector2,
		trait_lines: Array) -> void:
	var tx  := clampf(screen_pos.x + 14.0, 4.0, 1180.0)
	var ty  := clampf(screen_pos.y - 54.0, 4.0, 660.0)

	var type_lbl: String = type_label
	var hull_pct := int(unit.hull * 100.0)
	var role_lbl: String
	match unit.unit_type:
		"carrier":         role_lbl = "CARRIER  — heavy, slow, high hull"
		"support_carrier": role_lbl = "SUPPORT CARRIER — mid-tier hangar boss"
		"cruiser":         role_lbl = "CRUISER  — long range, heavy guns"
		"destroyer":       role_lbl = "DESTROYER — anti-fighter, flak"
		"frigate":         role_lbl = "FRIGATE  — fast, stealth capable"
		_:                 role_lbl = type_lbl

	var lines: Array = [
		"[ %s ]" % type_lbl,
		"HULL   %d%%" % hull_pct,
		"ATK    %.2f  DEF %.2f" % [unit.attack_power, unit.defense],
		"RANGE  %.0f" % unit.attack_range,
		role_lbl,
	]
	# HOOK inspect_lines (render only), under HULL. The hook takes the VIEW, so
	# TacticalView calls it and hands the result in; the insertion position is
	# still owned here.
	if not trait_lines.is_empty():
		for k in trait_lines.size():
			lines.insert(2 + k, trait_lines[k])

	# Friendly-specific fields
	if friendly and unit.is_wing:
		var order_lbl: String = "WAYPOINT" if unit.order == ORDER_WAYPOINT \
			else (ORDER_LABELS[unit.order] if unit.order < ORDER_LABELS.size() else "?")
		lines.append("ORDER  %s" % order_lbl)
		lines.append("KILLS  %d" % unit.kills)
		if wd != null:
			lines.append("CRAFT  %d/%d" % [wd.craft_count, wd.max_craft])
			if wd.pilot:
				lines.append("PILOT  '%s' Sk%d" % [wd.pilot.callsign, wd.pilot.skill_level])
		if unit.max_missiles > 0:
			lines.append("MSL    %d/%d" % [unit.missiles, unit.max_missiles])
		if unit.max_torpedoes > 0:
			lines.append("TORP   %d/%d" % [unit.torpedoes, unit.max_torpedoes])
		if unit.max_ammo > 0:
			lines.append("AMMO   %d/%d" % [unit.ammo, unit.max_ammo])
		if is_dry:
			lines.append("WINCHESTER — RTB")
		# Signature ability state — abilities now fire from passive AI triggers,
		# so the readout is informational (charge counters + ACTIVE state).
		if unit.unit_type == "SCOUT":
			lines.append("PING   %d" % unit.ping_charges)
		if unit.unit_type == "HEAVY_FIGHTER":
			if unit.speed_mul > 1.0:
				lines.append("DIVE   ACTIVE")
			else:
				lines.append("DIVE   %d" % unit.dive_charges)
		if unit.unit_type == "BOMBER":
			lines.append("SALVO  %d" % unit.salvo_charges)
		if unit.unit_type == "GUNSHIP":
			lines.append("FLAK   %d" % unit.flak_charges)
		if unit.unit_type == "RECON":
			if unit.cloak_until > mission_time:
				lines.append("CLOAK  ACTIVE")
			else:
				lines.append("CLOAK  %d" % unit.cloak_charges)
		if unit.unit_type == "FRIGATE":
			if unit.surge_until > mission_time:
				lines.append("SURGE  ACTIVE")
			else:
				lines.append("SURGE  %d" % unit.surge_charges)
		if unit.unit_type == "DESTROYER":
			lines.append("SALVO  %d" % unit.salvo_charges)
		if unit.unit_type == "CRUISER":
			if unit.siege_until > mission_time:
				lines.append("SIEGE  ACTIVE")
			else:
				lines.append("SIEGE  %d" % unit.siege_charges)
		# Per-wing stance toggles (added by AI-passive rework). Stance flags
		# default to ON — agents register their flags via TUnit.stance dict.
		for stance_key: String in unit.stance.keys():
			var on: bool = bool(unit.stance.get(stance_key, true))
			lines.append("%s  %s" % [stance_key, "ON" if on else "OFF"])

	# Enemy-specific flags
	if unit.is_stealth:
		lines.append("STEALTH CAPABLE")
	if unit.is_primary_target:
		lines.append("PRIMARY TARGET")
	# LOGISTIC_STRIKE transport variant tag (debug / convoy intel).
	if unit.unit_type == "transport" and unit.variant != "":
		lines.append("VARIANT %s" % unit.variant)

	var pad  := 6.0
	var lh   := 14.0
	var bw   := 178.0
	var bh   := pad * 2.0 + lines.size() * lh
	var bx := clampf(tx, 4.0, 1280.0 - bw - 4.0)
	var by := clampf(ty, 4.0, 720.0 - bh - 4.0)

	canvas.draw_rect(Rect2(bx, by, bw, bh), Color(Pal.C_PANEL.r, Pal.C_PANEL.g, Pal.C_PANEL.b, 0.94))
	canvas.draw_rect(Rect2(bx, by, bw, bh), accent, false, 1.0)
	# Accent rule under the type header (board 2).
	var rule_y := by + lh + pad * 1.5
	canvas.draw_line(Vector2(bx, rule_y), Vector2(bx + bw, rule_y), accent, 1.0)

	for i in lines.size():
		var line: String = lines[i]
		if i == 0:
			canvas.draw_string(font, Vector2(bx + pad, by + pad + lh - 2.0),
				line, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, accent)
			continue
		# Aligned key/value columns: split a "KEY   VALUE" line on the first run
		# of >=2 spaces so the value right-aligns to the panel edge.
		var ly := by + pad + lh * (i + 1) - 2.0
		var sp_idx := line.find("  ")
		if sp_idx > 0:
			var key := line.substr(0, sp_idx).strip_edges(false, true)
			var val := line.substr(sp_idx).strip_edges(true, false)
			canvas.draw_string(font, Vector2(bx + pad, ly), key,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_DIM)
			var vw := font.get_string_size(val, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			canvas.draw_string(font, Vector2(bx + bw - pad - vw, ly), val,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_TEXT)
		else:
			canvas.draw_string(font, Vector2(bx + pad, ly), line,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Pal.C_TEXT)

	canvas.draw_circle(screen_pos, 3.5, accent)