extends RefCounted

# World-space drawing for TacticalView: starfield, grid, hazards, units, blips,
# projectiles and FX. Render only: the only view state it writes is render
# caches (starfield, shield-hit FX timestamps), never sim state.
#
# Helper owned by TacticalView; all state lives on the view (`tv`).

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func _draw_world() -> void:
	var pulse_t: float = tv._pulse
	var all_units: Dictionary = tv._units
	var cam_zoom: float = tv.cam_zoom
	var mission_time: float = tv._mission_time
	var local_team: int = tv._local_team
	# Background: the painted region backdrop (a child node drawn behind this
	# one) or, where its art is missing, the flat fill + procedural galaxies.
	tv._profiler.begin("draw_starfield")
	var painted: bool = tv._backdrop_view()
	if not painted:
		tv.draw_rect(Rect2(0, 0, 1280, 720), Style.C_BG)
	_draw_starfield(painted)
	tv._profiler.finish("draw_starfield")
	tv._profiler.begin("draw_grid")
	_draw_grid()
	tv._profiler.finish("draw_grid")

	# Map hazards (drawn early so units render on top)
	tv._profiler.begin("draw_hazards")
	_draw_hazards()
	tv._profiler.finish("draw_hazards")

	# Mixed world overlays — pings, jump-out ring, scan zones, escort marker,
	# jump points, retreat JP, station hull bar, waypoints, range rings. Wrapped
	# as a single section to flush out the ~15 ms previously unattributed inside
	# draw_world; sub-split if any single overlay dominates.
	tv._profiler.begin("draw_overlays")

	# Active sensor pings — expanding ring + faint reveal disk. Drawn early so
	# blips sit on top.
	if not tv._pings.is_empty():
		for ping: Dictionary in tv._pings:
			var pp: Vector2 = ping.get("pos", Vector2.ZERO)
			var pttl: float = ping.get("ttl", 0.0)
			var plife: float = ping.get("life", Balance.PING_DURATION)
			if plife <= 0.0:
				continue
			var t: float = clamp(1.0 - pttl / plife, 0.0, 1.0)   # 0 → 1 over life
			var r_ring: float = Balance.PING_RADIUS * t * cam_zoom
			var sp: Vector2 = tv.w2s(pp)
			# Expanding wavefront — bright ring fading as it widens
			var ring_a: float = (1.0 - t) * 0.85
			tv.draw_arc(sp, r_ring, 0.0, TAU, 48,
				Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, ring_a), 1.4)
			# Faint reveal disk — full radius, gentle fade
			var disk_r: float = Balance.PING_RADIUS * cam_zoom
			tv.draw_arc(sp, disk_r, 0.0, TAU, 56,
				Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.10 * (1.0 - t)), 1.0)

	# CARRIER_STRIKE — jump-out charge ring around the primary enemy carrier
	# while its hyperspace drive is spooling. Pulsing accent ring scales with
	# remaining time (large at start of timer, contracts as the carrier
	# nears jump-out). Reuses C_ACCENT (cyan-green) — see rendering.md palette.
	if tv._mission != null \
			and tv._mission.mission_type == MissionData.MissionType.CARRIER_STRIKE \
			and tv._primary_id in all_units:
		var pcar: TV.TUnit = all_units[tv._primary_id] as TV.TUnit
		if pcar.jump_out_threshold_triggered and pcar.jump_out_until > 0.0:
			var remaining: float = maxf(0.0, pcar.jump_out_until - mission_time)
			var frac: float = clampf(remaining / Balance.CARRIER_JUMP_DURATION, 0.0, 1.0)
			var sp_c: Vector2 = tv.w2s(pcar.position)
			# Outer ring contracts from ~180 px world space → ~60 px as the
			# timer expires; alpha pulses with _pulse for a "charging" feel.
			var r_outer: float = (60.0 + 120.0 * frac) * cam_zoom
			var pulse_a: float = 0.55 + absf(sin(pulse_t * 1.6)) * 0.35
			tv.draw_arc(sp_c, r_outer, 0.0, TAU, 48,
				Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, pulse_a), 1.6)
			# Inner ring at half radius — steady but slightly dimmer.
			tv.draw_arc(sp_c, r_outer * 0.55, 0.0, TAU, 36,
				Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.35), 1.0)

	# Carrier In-System Jump — charge ring + destination marker for EVERY
	# channeling carrier, friend or foe (Agent #6). The telegraph is deliberate:
	# the channel is uninterruptible, so the only counter is killing the carrier
	# before it lands, and that requires seeing it charge. Cyan accent for your
	# own, danger red for an enemy's. The dashed line to the destination tells
	# the opponent where the fleet is about to appear.
	for ijc: TV.TUnit in all_units.values():
		if not ijc.is_carrier or ijc.insys_jump_remaining <= 0.0:
			continue
		if tv._fog_hidden(ijc):
			continue
		var ij_frac: float = clampf(
			ijc.insys_jump_remaining / Balance.CARRIER_INSYS_JUMP_CHANNEL, 0.0, 1.0)
		var ij_sp: Vector2 = tv.w2s(ijc.position)
		# Side-relative, like every other blip: cyan for a carrier on YOUR side
		# (C_ACCENT rather than _side_color's green — the charge ring is an
		# ability tell, not a hull), danger red for the opposition.
		var ij_col: Color = Style.C_ACCENT if tv._is_friendly_view(ijc) else Style.C_ENEMY
		# Ring CONTRACTS as the jump nears — a filling gauge read inward.
		var ij_r: float = (70.0 + 150.0 * ij_frac) * cam_zoom
		var ij_a: float = 0.55 + absf(sin(pulse_t * 2.2)) * 0.35
		tv.draw_arc(ij_sp, ij_r, 0.0, TAU, 48,
			Color(ij_col.r, ij_col.g, ij_col.b, ij_a), 1.8)
		tv.draw_arc(ij_sp, ij_r * 0.5, 0.0, TAU, 32,
			Color(ij_col.r, ij_col.g, ij_col.b, 0.3), 1.0)
		var ij_dsp: Vector2 = tv.w2s(ijc.insys_jump_dest)
		_draw_dashed_line(ij_sp, ij_dsp,
			Color(ij_col.r, ij_col.g, ij_col.b, 0.35), 1.0, 10.0, 8.0)
		tv.draw_arc(ij_dsp, 22.0 * cam_zoom, 0.0, TAU, 24,
			Color(ij_col.r, ij_col.g, ij_col.b, 0.5), 1.2)

	# Armed in-system jump — preview ring at the cursor-clamped destination plus
	# the ability's reach, so the player sees the envelope before committing.
	if tv.ui.insysjump_armed and tv._carrier_id in all_units:
		var ij_src: TV.TUnit = all_units[tv._carrier_id]
		var ij_ssp: Vector2 = tv.w2s(ij_src.position)
		tv.draw_arc(ij_ssp, Balance.CARRIER_INSYS_JUMP_RANGE * cam_zoom, 0.0, TAU, 72,
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.22), 1.0)
		var ij_prev: Vector2 = tv.w2s(tv._clamp_insys_jump_dest(
			ij_src.position, tv.s2w(tv.get_local_mouse_position())))
		tv.draw_arc(ij_prev, 26.0 * cam_zoom, 0.0, TAU, 28,
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.75), 1.6)
		_draw_dashed_line(ij_ssp, ij_prev,
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.4), 1.0, 10.0, 8.0)

	# Scan zone(s)
	if not tv._scan_nodes.is_empty():
		_draw_scan_zone()

	# Escort destination marker
	if tv._escort_dest != Vector2.ZERO:
		var dsp := tv.w2s(tv._escort_dest)
		if tv._on_screen(dsp, 40.0):
			tv.draw_arc(dsp, 18.0, 0.0, TAU, 24, Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.55), 1.2)
			tv.draw_arc(dsp, 6.0,  0.0, TAU, 12, Style.C_ACCENT, 1.5)
			tv.draw_string(ThemeDB.fallback_font, dsp + Vector2(10, 4),
				"EXIT", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DIM)

	# NOTE: the old red "JP" rings (drawn from _jump_points) were removed — those
	# were legacy enemy-wave / stealth spawn origins from the pre-persistent-hub
	# system, not player-interactable jump points, so they read as "red circles
	# that do nothing". The functional player jump points are the destination-
	# tinted travel JPs (_travel_jps), drawn below with the JUMP affordance.
	# _jump_points stays as invisible spawn-origin data for ambient stealth
	# encounters (_maybe_stealth_encounter); only the misleading draw is gone.

	# (The dedicated exit/retreat jump node was removed — leaving / abandoning a
	# mission now goes through the normal travel jump points, so there's no
	# separate node to draw.)

	# Friendly base (Part 6) — station blip + dock-zone ring. C_ACCENT when the
	# carrier is in dock range, C_DIM otherwise; a small concentric station glyph
	# marks the dockable point.
	if tv._base_pos != Vector2.ZERO:
		var bsp := tv.w2s(tv._base_pos)
		if tv._on_screen(bsp, 80.0):
			var docked: bool = tv._logistics._carrier_at_friendly_base()
			var bpulse: float = 0.45 + abs(sin(pulse_t * 1.2)) * 0.35
			var bcol: Color = Style.C_ACCENT if docked else Style.C_DIM
			var bring := Color(bcol.r, bcol.g, bcol.b, bpulse)
			var bfaint := Color(bcol.r, bcol.g, bcol.b, bpulse * 0.45)
			# Dock-zone activation radius (matches DOCK_RADIUS, scales with zoom).
			var dr: float = Balance.DOCK_RADIUS * cam_zoom
			tv.draw_arc(bsp, dr, 0.0, TAU, 36, bfaint, 1.0)
			# Station glyph — hexagon ring + inner hub (radar-station read).
			var hex := PackedVector2Array()
			for i in 6:
				var a: float = float(i) / 6.0 * TAU + pulse_t * 0.15
				hex.append(bsp + Vector2(cos(a), sin(a)) * 14.0)
			hex.append(hex[0])
			tv.draw_polyline(hex, bring, 1.6)
			tv.draw_arc(bsp, 6.0, 0.0, TAU, 16, bring, 1.4)
			tv.draw_circle(bsp, 1.8, bring)
			# Four docking spokes
			for i in 4:
				var sa: float = float(i) / 4.0 * TAU + PI * 0.25
				var sd := Vector2(cos(sa), sin(sa))
				tv.draw_line(bsp + sd * 7.0, bsp + sd * 13.0, bfaint, 1.2)
			# Label — "FRIENDLY BASE" above, dock prompt below when docked.
			tv.draw_string(ThemeDB.fallback_font, bsp + Vector2(-32, -24),
				"FRIENDLY BASE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, bcol)
			if docked:
				tv.draw_string(ThemeDB.fallback_font, bsp + Vector2(-30, 30),
					"[ DOCKED — SHOP / DRYDOCK ]", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_ACCENT)

	# Travel jump points (Part 2) — one per adjacent sector. Ring tinted by the
	# DESTINATION sector's control color (friendly green / contested amber /
	# enemy red), with the destination sector name. The carrier's parked-on JP
	# highlights with a "[ JUMP READY ]" prompt (mirrors the retreat-zone prompt).
	var on_travel_jp := tv._carrier_on_travel_jp()
	# Objective routing (Part 3): the next-hop neighbour toward the designated
	# mission target. The travel JP whose neighbor_idx == this hop gets a
	# C_PRIMARY ring + "OBJECTIVE" tag so the player can see which jump advances
	# the mission. -1 when no designation / unreachable.
	var objective_hop := -1
	if GameManager.designated_target_idx >= 0:
		objective_hop = tv._missions._next_hop_toward(GameManager.designated_target_idx)
		if objective_hop < 0:
			# Fall back to direct adjacency to the designated target.
			objective_hop = GameManager.designated_target_idx
	for jp in tv._travel_jps:
		var n_idx: int = int(jp["neighbor_idx"])
		var jp_world: Vector2 = jp["pos"]
		var jsp := tv.w2s(jp_world)
		if not tv._on_screen(jsp, 80.0):
			continue
		var here: bool = (n_idx == on_travel_jp)
		var is_objective: bool = (objective_hop >= 0 and n_idx == objective_hop)
		var dest_col: Color = tv._sector_control_color(n_idx)
		var pulse: float = 0.45 + abs(sin(pulse_t * 1.4)) * 0.35
		var ring_col := Color(dest_col.r, dest_col.g, dest_col.b, pulse if here else pulse * 0.7)
		var faint_col := Color(dest_col.r, dest_col.g, dest_col.b, pulse * 0.40)
		# Activation radius (matches TRAVEL_JP_RADIUS, scales with zoom).
		var tr: float = Balance.TRAVEL_JP_RADIUS * cam_zoom
		tv.draw_arc(jsp, tr, 0.0, TAU, 36, faint_col, 1.0)
		# Dashed outer ring (8 dashes), brighter when the carrier is parked here.
		var outer_r: float = 18.0
		for i in 16:
			if i % 2 == 0:
				var a0: float = float(i) / 16.0 * TAU - pulse_t * 0.5
				var a1: float = float(i + 1) / 16.0 * TAU - pulse_t * 0.5
				tv.draw_arc(jsp, outer_r, a0, a1, 4, ring_col, 1.4)
		# Solid inner ring + centre dot
		tv.draw_arc(jsp, 10.0, 0.0, TAU, 16, ring_col, 1.6)
		tv.draw_circle(jsp, 1.6, ring_col)
		# Three forward chevrons (▸▸▸) pointing out of the sector toward the dest.
		var dir: Vector2 = (jp_world - Vector2(TV.WORLD_W * 0.5, TV.WORLD_H * 0.5))
		if dir.length() < 1.0:
			dir = Vector2.RIGHT
		dir = dir.normalized()
		var perp := Vector2(-dir.y, dir.x)
		for i in 3:
			var base: Vector2 = jsp + dir * (22.0 + float(i) * 6.0)
			var alpha: float = 1.0 - float(i) * 0.28
			var c_col := Color(dest_col.r, dest_col.g, dest_col.b, pulse * alpha)
			tv.draw_line(base, base - dir * 4.0 + perp * 3.0, c_col, 1.4)
			tv.draw_line(base, base - dir * 4.0 - perp * 3.0, c_col, 1.4)
		# Destination sector name label.
		var dest_name := tv._sector_name_for(n_idx)
		tv.draw_string(ThemeDB.fallback_font, jsp + Vector2(-22, -26),
			dest_name, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, dest_col)
		if here:
			tv.draw_string(ThemeDB.fallback_font, jsp + Vector2(-22, 32),
				"[ JUMP READY ]", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_ACCENT)
		# Objective highlight — extra orange ring + "OBJECTIVE" tag on the JP that
		# advances the designated mission, drawn on top of the destination ring.
		if is_objective:
			var obj_pulse: float = 0.55 + abs(sin(pulse_t * 1.4)) * 0.4
			var obj_col := Color(Style.C_PRIMARY.r, Style.C_PRIMARY.g, Style.C_PRIMARY.b, obj_pulse)
			tv.draw_arc(jsp, 23.0, 0.0, TAU, 36, obj_col, 2.0)
			var obj_lbl := "OBJECTIVE"
			var obj_w := ThemeDB.fallback_font.get_string_size(
				obj_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
			tv.draw_string(ThemeDB.fallback_font, jsp + Vector2(-obj_w * 0.5, -38),
				obj_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, obj_col)

	# Station hull bar in world space
	if tv._station_id in all_units:
		var st: TV.TUnit = all_units[tv._station_id]
		if st.hull > 0.0:
			var ssp := tv.w2s(st.position)
			tv._hud._draw_hull_bar(ssp.x - 24, ssp.y - 30, 48, 5, st.hull, Style.percentage_color(st.hull))

	# Carrier waypoints
	if tv._carrier_id in all_units:
		_draw_waypoints(all_units[tv._carrier_id])

	# Wing waypoints (selected wing only)
	if tv.ui.selected_id in all_units:
		var sw: TV.TUnit = all_units[tv.ui.selected_id]
		if sw.is_wing and not sw.waypoints.is_empty():
			_draw_wing_waypoints(sw)

	# Unit range rings for selected wing
	if tv.ui.selected_id in all_units:
		var su: TV.TUnit = all_units[tv.ui.selected_id]
		if su.is_wing and not su.docked:
			var rsp := tv.w2s(su.position)
			tv.draw_arc(rsp, su.attack_range * cam_zoom, 0.0, TAU, 48,
				Color(Style.C_FRIENDLY.r, Style.C_FRIENDLY.g, Style.C_FRIENDLY.b, 0.18), 1.0)

	# Primary target range ring (always visible)
	if tv._primary_id in all_units:
		var pt: TV.TUnit = all_units[tv._primary_id]
		if pt.hull > 0.0:
			var psp := tv.w2s(pt.position)
			tv.draw_arc(psp, pt.attack_range * cam_zoom, 0.0, TAU, 48,
				Color(Style.C_PRIMARY.r, Style.C_PRIMARY.g, Style.C_PRIMARY.b, 0.15), 1.0)

	tv._profiler.finish("draw_overlays")

	# Detection radius rings for friendly units (§06 F6: outer disk + ring,
	# inner ring at ~55% radius, all at low alpha). Skipped at strategic zoom —
	# rings collapse to noise and the loop is the heaviest per-unit draw.
	tv._profiler.begin("draw_detect_arcs")
	if cam_zoom >= Style.LOW_ZOOM_GATE:
		for unit: TV.TUnit in all_units.values():
			if unit.team != local_team or unit.hull <= 0.0 or unit.docked \
					or unit.detect_range <= 0.0:
				continue
			# Wing followers fly within a few px of the leader; their detect
			# arcs visually stack into one fatter mess. Draw the leader's only.
			if unit.is_wing and unit.craft_idx != 0:
				continue
			var dsp := tv.w2s(unit.position)
			var r_out: float = unit.detect_range * cam_zoom
			# Bounding-box cull: skip when the entire arc bounding rect is off
			# the viewport. Preserves rims that clip the screen edge.
			if dsp.x + r_out < 0.0 or dsp.x - r_out > 1280.0:
				continue
			if dsp.y + r_out < 0.0 or dsp.y - r_out > 720.0:
				continue
			var r_in:  float = r_out * 0.556       # 20/36 from F6 spec
			# Faint disk fill (8% accent): one native filled circle.
			tv.draw_circle(dsp, r_out, Color(Style.C_FRIENDLY.r, Style.C_FRIENDLY.g, Style.C_FRIENDLY.b, 0.05))
			# Outer rim (40% alpha)
			tv.draw_arc(dsp, r_out, 0.0, TAU, 48,
				Color(Style.C_FRIENDLY.r, Style.C_FRIENDLY.g, Style.C_FRIENDLY.b, 0.18), 0.8)
			# Inner ring (40% alpha, thin)
			tv.draw_arc(dsp, r_in, 0.0, TAU, 36,
				Color(Style.C_FRIENDLY.r, Style.C_FRIENDLY.g, Style.C_FRIENDLY.b, 0.14), 0.6)
	tv._profiler.finish("draw_detect_arcs")

	# Trails — F1 6-dot fade: nose-anchored dots sized 1.0→0.4, opacity 1→0.16,
	# first 3 in unit colour and last 3 dimmed. Skipped at strategic zoom —
	# six 1 px dots per unit per frame become a single pixel cluster.
	tv._profiler.begin("draw_trails")
	if cam_zoom >= Style.LOW_ZOOM_GATE:
		for unit: TV.TUnit in all_units.values():
			if unit.hull <= 0.0 or unit.docked:
				continue
			if tv._fog_hidden(unit):
				continue
			# Trails are nose-anchored short tails — a 40 px screen-margin cull
			# covers the longest plausible trail span at any zoom we draw at.
			if not tv._on_screen(tv.w2s(unit.position), 40.0):
				continue
			if unit.trail.size() >= 2 and (unit.is_wing or unit.unit_type == "frigate"):
				var col := tv._side_color(unit)
				var dim := Color(col.r * 0.55, col.g * 0.55, col.b * 0.55)
				var diving: bool = unit.speed_mul > 1.0
				var trail_scale: float = 1.7 if diving else 1.0
				var cloaked: bool = unit.cloak_until > mission_time \
					and unit.cloak_decloak_until <= mission_time
				var trail_alpha_mul: float = 0.30 if cloaked else 1.0
				if cloaked:
					trail_scale *= 0.55
				# Replaces a 6× draw_circle fan-out with one draw_polyline_colors:
				# preserves the F1 newest→oldest alpha fade via per-vertex colors
				# at the cost of the per-dot radius fade (constant width instead).
				var n_trail: int = unit.trail.size()
				var pts := PackedVector2Array()
				var cols := PackedColorArray()
				# A sprite hull's trail is its exhaust: it leaves the engines
				# (mounts.json), the newest stretch in the faction's exhaust
				# colour, then fades into the side colour.
				var trail_e: Dictionary = TV.ShipVisuals.sprite_entry(
					unit.faction, unit.unit_type, 1)
				var sprite_trail: bool = not trail_e.is_empty()
				var exhaust: Color = TV.FxVisuals.engine_look(unit.faction)["glow"]
				for k in 6:
					var idx: int = n_trail - 1 - k * 2
					if idx < 0:
						break
					if k == 0 and sprite_trail:
						pts.append(TV.ShipVisuals.entry_engine_anchor(trail_e,
							tv.w2s(unit.trail[idx]), unit.facing,
							TV.ShipVisuals.scale_for_zoom(float(trail_e["len"]), cam_zoom)))
					else:
						pts.append(tv.w2s(unit.trail[idx]))
					var c: Color = col if k < 3 else dim
					if sprite_trail and k < 2:
						c = exhaust
					if diving:
						c = Color(min(1.0, c.r + 0.30), min(1.0, c.g + 0.20), c.b)
					var op: float = (1.0 - k * 0.14) * trail_alpha_mul
					cols.append(Color(c.r, c.g, c.b, op))
				if pts.size() >= 2:
					tv.draw_polyline_colors(pts, cols, trail_scale)
	tv._profiler.finish("draw_trails")

	# Jump-in flashes — F8: white core line + accent flanks, ≈92 px tall
	for j in tv._effects.jump_flashes:
		var jp := tv.w2s(j.pos)
		var t: float = clampf(j.ttl / j.life, 0.0, 1.0)        # 1 → 0
		var half: float = 46.0
		TV.FxVisuals.draw_jump_flash(tv, jp, 30.0 * (1.4 - t * 0.4), t * 0.9)
		tv.draw_line(jp + Vector2(0, -half), jp + Vector2(0,  half),
			Color(1, 1, 1, t), 2.0)
		tv.draw_line(jp + Vector2(0, -half), jp + Vector2(0,  half),
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.6 * t), 1.0)
		tv.draw_line(jp + Vector2(-2, -half), jp + Vector2(-2,  half),
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.3 * t), 0.4)
		tv.draw_line(jp + Vector2( 2, -half), jp + Vector2( 2,  half),
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.3 * t), 0.4)

	# Jump FX — world-anchored hyperspace burst (arrival / departure)
	tv._effects._draw_jump_fx()

	# Units
	tv._profiler.begin("draw_units")
	for unit: TV.TUnit in all_units.values():
		if unit.docked:
			continue
		if tv._fog_hidden(unit):
			continue
		_draw_unit(unit)
	tv._profiler.finish("draw_units")

	# Ghost blips for enemies last seen but currently out of fog-of-war detection
	tv._profiler.begin("draw_ghosts")
	var ghost_mem: Dictionary = tv._last_known_for(local_team)
	var ghost_vis: Dictionary = tv._vis_set_for(local_team)
	for id: int in ghost_mem:
		if ghost_vis.has(id):
			continue   # currently visible — already drawn above
		var lk: Dictionary = ghost_mem[id]
		var ghost_sp := tv.w2s(lk["pos"] as Vector2)
		if not tv._on_screen(ghost_sp, 24.0):
			continue
		var ghost_col := Color(Style.C_DIM.r, Style.C_DIM.g, Style.C_DIM.b, 0.45)
		var ghost_facing: float = float(lk.get("facing", -PI * 0.5))
		var lk_type: String = lk["type"] as String
		# A contact that is not one of the known ghost shapes reads as a cruiser.
		var ghost_type: String = lk_type if Style._GHOST_HULL_TYPES.has(lk_type) else "cruiser"
		var ghost_len: float = TV.ShipVisuals.zoomed_length(ghost_type, 1, cam_zoom)
		TV.ShipVisuals.draw_ship(tv, int(lk.get("faction", 0)), ghost_type, 1,
			ghost_sp, ghost_facing, ghost_col, 1.0, "ghost", ghost_len)
		# §06 F7 — dashed-diamond tracking bracket around ghost. It sizes to
		# the drawn hull (32 px at full size), so zoomed out the brackets of a
		# lost fleet shrink with their silhouettes instead of piling up.
		# br_px: the bracket's screen radius; the SVG points are in _SVG_S units.
		var br_px: float = clampf(ghost_len * 0.6 + 3.0, 6.0, 16.0)
		var br: float = br_px / TV._SVG_S
		var bracket: Array = [
			Vector2(0, -br), Vector2(br, 0), Vector2(0, br), Vector2(-br, 0)
		]
		var small_br: bool = br_px < 11.0
		var dash: float = 2.0 if small_br else 3.0
		_svg_dashed_poly(ghost_sp, Style._CAP_FWD, Style._CAP_PERP, bracket,
			Color(Style.C_DIM.r, Style.C_DIM.g, Style.C_DIM.b, 0.5), 1.0 if small_br else 1.2, dash, dash)
		# "?" marker beside ghost + "LAST KNOWN T-MM:SS" sublabel (§11). The
		# sublabel only reads close in; zoomed out the "?" alone marks it.
		var dim_col := Color(Style.C_DIM.r, Style.C_DIM.g, Style.C_DIM.b, 0.65)
		tv.draw_string(ThemeDB.fallback_font, ghost_sp + Vector2(br_px * 0.9, -br_px * 0.6),
			"?", HORIZONTAL_ALIGNMENT_LEFT, -1, 9 if small_br else 12, dim_col)
		if cam_zoom >= Style.GHOST_LABEL_ZOOM:
			var since: float = mission_time - float(lk.get("last_seen", mission_time))
			var lk_lbl := "LAST KNOWN T-%02d:%02d" % [int(since / 60.0), int(since) % 60]
			tv.draw_string(ThemeDB.fallback_font, ghost_sp + Vector2(-32, br_px + 10.0),
				lk_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
				Color(Style.C_DIM.r, Style.C_DIM.g, Style.C_DIM.b, 0.55))
	tv._profiler.finish("draw_ghosts")

	# Projectiles — missiles (dot + fading trail) and torpedoes (wave-line).
	# Variant role overlays (heavy/long/rapid) scale head size, trail length,
	# trail alpha and apply a tint to the team-coloured base. Stock variants
	# fall through to the default geometry.
	# At strategic zoom we still draw the head dot / line so the player can read
	# in-flight ordnance, but skip the per-projectile trail flourish.
	var draw_proj_flourish: bool = cam_zoom >= Style.LOW_ZOOM_GATE
	tv._profiler.begin("draw_projectiles")
	for p: Dictionary in tv._projectiles:
		var psp := tv.w2s(p["pos"] as Vector2)
		# Off-screen cull before any per-shot work. The margin covers the
		# head sprite, the trail / tail and the launch flash near the shooter.
		if not tv._on_screen(psp, Style.PROJ_CULL_MARGIN):
			continue
		var base_pcol: Color = tv._team_color(int(p["team"]))
		var pfx: Dictionary = Style._variant_fx(String(p.get("variant_id", "")))
		var pcol: Color = Style._variant_tint(base_pcol, pfx)
		var pdim := Color(pcol.r * 0.55, pcol.g * 0.55, pcol.b * 0.55)
		var head_mul: float = float(pfx.get("head_mul", 1.0))
		var trail_mul: float = float(pfx.get("trail_mul", 1.0))
		var trail_alpha_mul: float = float(pfx.get("trail_alpha_mul", 1.0))
		var vel: Vector2 = p["vel"]
		var back := -vel.normalized()
		if String(p["kind"]) == "missile":
			# Default 6-dot trail; long-range variants stretch to ~9, heavy
			# compresses to ~4. Per-dot size and alpha curve preserved.
			var dot_count: int = clampi(roundi(6.0 * trail_mul), 3, 10)
			if draw_proj_flourish:
				var step: float = 5.0 if dot_count == 6 else 30.0 / float(dot_count)
				for k in dot_count:
					var tr_p := psp + back * (4.0 + k * step) * cam_zoom
					var r: float = maxf(0.25, 1.0 * head_mul - k * 0.12)
					var op: float = clampf(
						(1.0 - k * 0.14) * trail_alpha_mul, 0.0, 1.0)
					var first_half: int = dot_count / 2
					var c: Color = pcol if k < first_half else pdim
					tv.draw_circle(tr_p, r, Color(c.r, c.g, c.b, op))
			# Side-coloured halo under the faction's missile / rocket sprite.
			tv.draw_circle(psp, 2.6 * head_mul, Color(pcol.r, pcol.g, pcol.b, 0.55))
			if not TV.FxVisuals.draw_projectile(tv, p, psp, -back, head_mul):
				tv.draw_circle(psp, 1.6 * head_mul, pcol)
		elif String(p["kind"]) == "bolt":
			# Bolt: a short streak in the side colour under the plasma sprite.
			var bolt_tail := psp + back * maxf(5.0, 9.0 * cam_zoom)
			tv.draw_line(bolt_tail, psp, Color(pcol.r, pcol.g, pcol.b, 0.55), 2.6)
			if not TV.FxVisuals.draw_projectile(tv, p, psp, -back, head_mul):
				tv.draw_line((bolt_tail + psp) * 0.5, psp, pcol.lerp(Color.WHITE, 0.6), 1.4)
		else:
			if String(p.get("look", "")) == "plasma":
				# Plasma torpedo: a glowing head on the ordinary torpedo line.
				tv.draw_circle(psp, 3.4, Color(pcol.r, pcol.g, pcol.b, 0.35))
				tv.draw_circle(psp, 1.8, pcol.lerp(Color.WHITE, 0.6))
			# Torpedo: solid line, slight wave. Heavy = thicker + shorter,
			# long = longer + thinner, rapid = shorter brighter.
			var tail_len: float = 14.0 * trail_mul
			var line_w: float = 2.0 * head_mul
			var tail := psp + back * tail_len * cam_zoom
			tv.draw_line(tail, psp, pcol, line_w)
			if draw_proj_flourish:
				# Wave kink — perpendicular jitter at midpoint
				var perp := Vector2(-back.y, back.x)
				var mid := (tail + psp) * 0.5 + perp * sin(pulse_t * 4.0) * 1.5
				var wave_alpha: float = clampf(0.6 * trail_alpha_mul, 0.0, 1.0)
				var wave_w: float = 1.4 * head_mul
				tv.draw_line(tail, mid, Color(pcol.r, pcol.g, pcol.b, wave_alpha), wave_w)
				tv.draw_line(mid, psp, Color(pcol.r, pcol.g, pcol.b, wave_alpha), wave_w)
			TV.FxVisuals.draw_projectile(tv, p, psp, -back, head_mul)
		# Launch flash at the muzzle for the first moments of flight.
		if draw_proj_flourish:
			var age: float = float(p["life"]) - float(p["ttl"])
			if age < Style.PROJ_MUZZLE_TIME:
				# On the shooter's painted gun (render only).
				TV.FxVisuals.draw_muzzle(tv, _muzzle_screen(int(p.get("attacker_id", -1)),
						p.get("hp"), (p["pos"] as Vector2) - vel * age),
					int(p.get("faction", 0)), 7.0 * head_mul * _fx_zoom_mul(),
					1.0 - age / Style.PROJ_MUZZLE_TIME)
	tv._profiler.finish("draw_projectiles")

	# Cannon tracers — short fading line shooter→target. Width is per-shot
	# (cannon class × variant role); legacy tracers without a width key fall
	# back to 1 px. Skip the entire pass at strategic zoom.
	tv._profiler.begin("draw_effects")
	if cam_zoom >= Style.LOW_ZOOM_GATE:
		for tr: Dictionary in tv._effects.tracers:
			# Cull only when both ends sit off the same side of the screen: a
			# beam whose ends are both off-screen can still cross it.
			var tb := tv.w2s(tr["to"] as Vector2)
			if _segment_off_screen(tv.w2s(tr["from"] as Vector2), tb, Style.PROJ_CULL_MARGIN):
				continue
			var t_alpha: float = clampf(float(tr["ttl"]) / float(tr["life"]), 0.0, 1.0)
			var tc: Color = tv._tracer_color(tr)
			var tw: float = float(tr.get("width", 1.0))
			# The shot leaves the shooter's painted gun (render only).
			var ta := _muzzle_screen(int(tr.get("src", -1)), tr.get("hp"),
				tr["from"] as Vector2)
			if not tr.has("team"):
				# Cosmetic cue (Cave Cats pounce streaks): its own colour, a line.
				tv.draw_line(ta, tb, Color(tc.r, tc.g, tc.b, t_alpha), tw)
				continue
			# The side-coloured line stays under every faction look, so who
			# fired reads at a glance; the faction sprite rides on top.
			var tfac: int = int(tr.get("faction", 0))
			var beam: bool = tr.has("lighten") or tfac == TV.Factions.Id.LYCEUM
			tv.draw_line(ta, tb, Color(tc.r, tc.g, tc.b, t_alpha * (0.55 if beam else 0.45)),
				maxf(1.0, tw * (0.8 if beam else 0.7)))
			if beam:
				TV.FxVisuals.draw_beam(tv, ta, tb, tw, t_alpha)
			else:
				TV.FxVisuals.draw_cannon_tracer(tv, ta, tb, 1.0 - t_alpha, tw, tfac, t_alpha)
			if t_alpha > 0.45:
				TV.FxVisuals.draw_muzzle(tv, ta, tfac, (4.0 + tw * 1.5) * _fx_zoom_mul(),
					(t_alpha - 0.45) / 0.55)

	# Hit flashes — F3 burst: cross + diagonals + bright center. 6 px crosses
	# collapse to a single pixel at low zoom; skip.
	if cam_zoom >= Style.LOW_ZOOM_GATE:
		for f in tv._effects.flashes:
			var sp := tv.w2s(f.pos)
			if not tv._on_screen(sp, 10.0):
				continue
			var alpha := clampf(f.ttl / 0.28, 0.0, 1.0)
			var col := Color(Style.C_FLASH.r, Style.C_FLASH.g, Style.C_FLASH.b, alpha)
			var diag := Color(Style.C_FLASH.r, Style.C_FLASH.g, Style.C_FLASH.b, alpha * 0.5)
			tv.draw_line(sp + Vector2(0, -6), sp + Vector2(0,  6), col, 1.4)
			tv.draw_line(sp + Vector2(-6, 0), sp + Vector2( 6, 0), col, 1.4)
			tv.draw_line(sp + Vector2(-4, -4), sp + Vector2( 4, 4), diag, 1.4)
			tv.draw_line(sp + Vector2( 4, -4), sp + Vector2(-4, 4), diag, 1.4)
			tv.draw_circle(sp, 1.0, Color(1, 1, 1, alpha))

	# Unit-death explosions — geometry mirrors SVG §6 F4/F5 with progression
	# scaling t in [0,1] over the explosion's lifetime.
	# F4 small  : ACC r=14 @0.4 sw=0.8 / WARN r=9 @0.7 sw=1.0 / cream r=4 fill
	# F5 capital: ACC r=36 @0.25 sw=0.6 / ACC r=28 @0.4 sw=0.8 / WARN r=20 @0.6
	#             sw=1.0 / amber r=12 @0.85 sw=1.4 / cream r=6 fill + 6 debris
	var C_F_AMBER := Color(1.0, 0.70, 0.23)          # #FFB23A inner ring
	var C_F_CREAM := Color(1.0, 0.92, 0.63)          # #FFEAA0 core
	for e in tv._effects.explosions:
		var sp := tv.w2s(e.pos)
		# Largest burst: a capital's sprite (~90 px) or its 36 px * scale ring.
		if not tv._on_screen(sp, maxf(100.0, 40.0 * float(e.scale))):
			continue
		var t: float = 1.0 - clampf(e.ttl / e.life, 0.0, 1.0)   # 0 → 1
		var fade: float = 1.0 - t
		var s: float = e.scale                                  # ring radius factor
		var ekind: String = String(e.get("kind", "death"))
		if tv._effects._draw_explosion_sprite(e, sp, t, ekind):
			continue
		match ekind:
			"torpedo":
				# Impact-tier torpedo — punchier than missile, smaller than a
				# small-craft death. Two rings + 3 debris arcs.
				tv.draw_arc(sp, 11.0 * s * t, 0.0, TAU, 22,
					Color(0.92, 0.82, 0.12, 0.65 * fade), 1.0)
				tv.draw_arc(sp, 6.5 * s * t, 0.0, TAU, 18,
					Color(C_F_AMBER.r, C_F_AMBER.g, C_F_AMBER.b, 0.85 * fade), 1.2)
				var core_rT: float = 3.0 * s * (1.0 - t * 0.4)
				tv.draw_circle(sp, core_rT,
					Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))
				for d in e.debris:
					var dpT: Vector2 = d
					tv.draw_circle(sp + dpT * t, 0.9,
						Color(0.92, 0.82, 0.12, fade * 0.85))
			"missile":
				# Impact-tier missile — single bright ring + cream core. Fast.
				tv.draw_arc(sp, 7.0 * s * t, 0.0, TAU, 18,
					Color(C_F_AMBER.r, C_F_AMBER.g, C_F_AMBER.b, 0.80 * fade), 1.0)
				var core_rM: float = 2.2 * s * (1.0 - t * 0.4)
				tv.draw_circle(sp, core_rM,
					Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))
			_:
				# Unit-death tier (legacy F4/F5 layout).
				if e.capital:
					tv.draw_arc(sp, 36.0 * s * t, 0.0, TAU, 32,
						Color(0.22, 0.92, 0.48, 0.25 * fade), 0.6)
					tv.draw_arc(sp, 28.0 * s * t, 0.0, TAU, 28,
						Color(0.22, 0.92, 0.48, 0.40 * fade), 0.8)
					tv.draw_arc(sp, 20.0 * s * t, 0.0, TAU, 24,
						Color(0.92, 0.82, 0.12, 0.60 * fade), 1.0)
					tv.draw_arc(sp, 12.0 * s * t, 0.0, TAU, 20,
						Color(C_F_AMBER.r, C_F_AMBER.g, C_F_AMBER.b, 0.85 * fade), 1.4)
					var core_r5: float = 6.0 * s * (1.0 - t * 0.4)
					tv.draw_circle(sp, core_r5,
						Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))
					for d in e.debris:
						var dp: Vector2 = d
						tv.draw_circle(sp + dp * t, 1.0,
							Color(0.92, 0.82, 0.12, fade))
				else:
					tv.draw_arc(sp, 14.0 * s * t, 0.0, TAU, 24,
						Color(0.22, 0.92, 0.48, 0.40 * fade), 0.8)
					tv.draw_arc(sp, 9.0 * s * t, 0.0, TAU, 20,
						Color(0.92, 0.82, 0.12, 0.70 * fade), 1.0)
					var core_r4: float = 4.0 * s * (1.0 - t * 0.4)
					tv.draw_circle(sp, core_r4,
						Color(C_F_CREAM.r, C_F_CREAM.g, C_F_CREAM.b, fade))

	# Carrier hit vignette (full-screen red tint)
	if tv._effects.carrier_hit_flash > 0.0:
		var fa := clampf(tv._effects.carrier_hit_flash * 0.55, 0.0, 0.38)
		tv.draw_rect(Rect2(0, 0, 1280, 720), Color(0.85, 0.04, 0.04, fa))
	tv._profiler.finish("draw_effects")


func _draw_grid() -> void:
	const GRID_STEP := 200.0
	# At strategic zoom the grid collapses to single-pixel noise — skip the whole
	# pass; hazards and unit blips already convey scale.
	if tv.cam_zoom < Style.LOW_ZOOM_GATE:
		return
	var start := tv.s2w(Vector2.ZERO)
	var end   := tv.s2w(Vector2(1280, 720))
	# Batch every dot into one draw_multiline call. Each "dot" is a 1.6 px
	# horizontal segment with 1.2 px width — visually indistinguishable from
	# the prior draw_circle(1.2) but ~1 canvas command instead of ~900/frame.
	var pts := PackedVector2Array()
	var x: float = ceil(start.x / GRID_STEP) * GRID_STEP
	while x < end.x:
		var y: float = ceil(start.y / GRID_STEP) * GRID_STEP
		while y < end.y:
			var sp := tv.w2s(Vector2(x, y))
			pts.append(sp - Vector2(0.8, 0.0))
			pts.append(sp + Vector2(0.8, 0.0))
			y += GRID_STEP
		x += GRID_STEP
	if not pts.is_empty():
		tv.draw_multiline(pts, Style.C_GRID, 1.2)


func _draw_hazards() -> void:
	var cam_zoom: float = tv.cam_zoom
	# Nebulas first (gas clouds), then asteroid fields on top.
	for h in tv._hazards:
		var kind: String = h["kind"]
		var center: Vector2 = h["center"]
		var radius: float   = h["radius"]
		var csp := tv.w2s(center)
		# Cull hazards whose bounding circle is fully off-screen.
		if csp.x + radius * cam_zoom < -40.0 or csp.x - radius * cam_zoom > 1320.0:
			continue
		if csp.y + radius * cam_zoom < -40.0 or csp.y - radius * cam_zoom > 760.0:
			continue
		if kind == "nebula":
			_draw_nebula(h)
		elif kind == "asteroid":
			_draw_asteroid_field(h)


func _draw_nebula(h: Dictionary) -> void:
	var cam_zoom: float = tv.cam_zoom
	var center: Vector2 = h["center"]
	# Soft greenish-purple gas — three layered hues so it reads as gas, not fog.
	var fill_a := Color(0.18, 0.42, 0.55, 0.10)
	var fill_b := Color(0.32, 0.18, 0.50, 0.08)
	var rim    := Color(0.45, 0.78, 0.92, 0.55)
	for b in h["blobs"]:
		var bp: Vector2 = center + (b["off"] as Vector2)
		var br: float = float(b["r"])
		var bsp := tv.w2s(bp)
		var sr := br * cam_zoom
		# Two filled passes for layered colour
		tv.draw_circle(bsp, sr,        fill_a)
		tv.draw_circle(bsp, sr * 0.70, fill_b)
	# Dashed rim along each blob's perimeter (subtle — keeps "gas not fortress")
	for b in h["blobs"]:
		var bp: Vector2 = center + (b["off"] as Vector2)
		var br: float = float(b["r"])
		var bsp := tv.w2s(bp)
		var sr := br * cam_zoom
		var dash_n := 36
		for k in dash_n:
			if k % 2 == 1:
				continue
			var a0 := TAU * float(k) / float(dash_n)
			var a1 := TAU * float(k + 1) / float(dash_n)
			tv.draw_arc(bsp, sr, a0, a1, 4, rim, 1.0)


func _draw_asteroid_field(h: Dictionary) -> void:
	var center: Vector2 = h["center"]
	var radius: float   = h["radius"]
	var csp := tv.w2s(center)
	# Faint dashed boundary so the player can see the no-go zone for capitals.
	var rim := Color(0.52, 0.42, 0.28, 0.55)
	var dash_n := 64
	for k in dash_n:
		if k % 2 == 1:
			continue
		var a0 := TAU * float(k) / float(dash_n)
		var a1 := TAU * float(k + 1) / float(dash_n)
		tv.draw_arc(csp, radius * tv.cam_zoom, a0, a1, 3, rim, 1.0)
	# Individual asteroid blips — flat ochre dots. Each field can carry dozens
	# of rocks; at strategic zoom they collapse to a single-pixel cluster, so
	# skip the per-rock pass and rely on the rim arc above to read the field.
	if tv.cam_zoom >= Style.LOW_ZOOM_GATE:
		var rock_col      := Color(0.70, 0.58, 0.38, 0.95)
		var rock_dim      := Color(0.50, 0.42, 0.28, 0.85)
		for r in h["rocks"]:
			var rp: Vector2 = center + (r["off"] as Vector2)
			var rsp := tv.w2s(rp)
			# Skip rocks well outside the screen
			if rsp.x < -8.0 or rsp.x > 1288.0 or rsp.y < -8.0 or rsp.y > 728.0:
				continue
			var rad: float = float(r["r"]) * tv.cam_zoom
			tv.draw_circle(rsp, rad, rock_col)
			# Tiny shadow dot offset by 1 px gives the field a textured look
			tv.draw_circle(rsp + Vector2(0.6, 0.6), maxf(0.5, rad * 0.55), rock_dim)
	# Centre tag
	if tv.cam_zoom >= 0.4:
		tv.draw_string(ThemeDB.fallback_font, csp + Vector2(-22, -radius * tv.cam_zoom - 6),
			"AST FIELD", HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(rim.r, rim.g, rim.b, 0.75))


# Screen-space dashed segment. The radar aesthetic uses dashed runs for
# "projected / not-yet-real" geometry (route lines, the in-system jump vector);
# this is the generic primitive for that. dash_on / dash_off are in SCREEN px, so
# the stitch stays legible at any cam_zoom.
func _draw_dashed_line(a: Vector2, b: Vector2, col: Color, width: float,
		dash_on: float, dash_off: float) -> void:
	var total: float = a.distance_to(b)
	if total <= 0.5:
		return
	var dir: Vector2 = (b - a) / total
	var step: float = maxf(1.0, dash_on + dash_off)
	var t: float = 0.0
	while t < total:
		var seg: float = minf(dash_on, total - t)
		tv.draw_line(a + dir * t, a + dir * (t + seg), col, width)
		t += step


func _draw_waypoints(carrier: TV.TUnit) -> void:
	if carrier.waypoints.is_empty():
		return
	var prev := tv.w2s(carrier.position)
	for wp in carrier.waypoints:
		var sp := tv.w2s(wp)
		tv.draw_line(prev, sp, Color(Style.C_WP.r, Style.C_WP.g, Style.C_WP.b, 0.45), 1.0)
		tv.draw_arc(sp, 5.0, 0.0, TAU, 12, Style.C_WP, 1.0)
		tv.draw_arc(sp, 2.0, 0.0, TAU, 8, Style.C_WP, 1.2)
		prev = sp


func _draw_wing_waypoints(wing: TV.TUnit) -> void:
	var c_wing_wp := Color(Style.C_FRIENDLY.r, Style.C_FRIENDLY.g, Style.C_FRIENDLY.b, 0.65)
	var prev := tv.w2s(wing.position)
	for wp in wing.waypoints:
		var sp := tv.w2s(wp)
		tv.draw_line(prev, sp, Color(c_wing_wp.r, c_wing_wp.g, c_wing_wp.b, 0.40), 1.0)
		tv.draw_arc(sp, 5.0, 0.0, TAU, 12, c_wing_wp, 1.0)
		tv.draw_arc(sp, 2.0, 0.0, TAU, 8, c_wing_wp, 1.2)
		prev = sp


func _draw_unit(unit: TV.TUnit) -> void:
	var pulse_t: float = tv._pulse
	var mission_time: float = tv._mission_time
	var sp  := tv.w2s(unit.position)
	# 70 px margin: the largest sprite (a Super carrier) is ~145 px across.
	if not tv._on_screen(sp, 70.0):
		return
	var col := tv._side_color(unit)
	if unit.is_primary_target:
		col = Style.C_PRIMARY

	# Cloaked units (Stealth Fighter, Phantom-Veil frigate) render at low
	# alpha with a soft pulse — readable to the player but visually marked as
	# out-of-targeting. Firing decloaks for CLOAK_DECLOAK_DURATION
	# (cloak_decloak_until stamp); during that exposure window we render
	# full-bright so the player can see the unit is briefly targetable.
	# (Fully-cloaked enemies are dropped from _visible_enemy_ids and don't
	# reach _draw_unit at all; this branch only fires for visible cloaks.)
	var cloaked: bool = unit.cloak_until > mission_time \
		and unit.cloak_decloak_until <= mission_time
	# The hull's drawn length at this zoom (0 for a procedural blip); rings,
	# the hull bar and the carrier label size to it.
	var dl: float = _unit_draw_len(unit)
	var ring0: float = maxf(0.0, dl * 0.5 - 4.0)
	if cloaked:
		var pulse_a: float = 0.30 + 0.15 * abs(sin(pulse_t * 2.4))
		col = Color(col.r, col.g, col.b, pulse_a)
		var ring_a: float = 0.35 + 0.20 * abs(sin(pulse_t * 2.4))
		tv.draw_arc(sp, maxf(14.0, ring0), 0.0, TAU, 32, Color(col.r, col.g, col.b, ring_a), 0.8)

	# The hull first, so the hull bar and the rings read on top of a sprite.
	_draw_unit_hull(unit, sp, col, dl)

	# Hull bar above unit (clear of a large sprite's nose). It sizes to the
	# drawn hull, so zoomed out it shrinks with the sprite; there a wing's
	# followers drop theirs (the leader's stands for the wing) and, furthest
	# out, an undamaged hull shows none (_hull_bar_shown).
	if _hull_bar_shown(unit):
		var bar_w: float = 28.0 if dl <= 0.0 else clampf(dl * 0.8, 12.0, 28.0)
		var bar_h: float = 4.0 if bar_w >= 20.0 else 3.0
		var bar_y: float = sp.y - (20.0 if dl <= 0.0 else dl * 0.42 + 5.0)
		tv._hud._draw_hull_bar(sp.x - bar_w * 0.5, bar_y, bar_w, bar_h, unit.hull,
			Style.percentage_color(unit.hull) if unit.team == 0 else col.darkened(0.2))
	if unit.traits != null:   # HOOK draw_status (render only)
		unit.traits.draw_status(tv, unit, sp)

	# Selection ring
	if unit.id == tv.ui.selected_id:
		tv.draw_arc(sp, maxf(18.0, ring0 + 4.0) + abs(sin(pulse_t)) * 2.0, 0.0, TAU, 32,
			Style.C_SELECT, 1.5)

	# Primary target pulse ring
	if unit.is_primary_target and unit.hull > 0.0:
		var pr: float = maxf(22.0, ring0 + 8.0) + float(abs(sin(pulse_t * 1.5))) * 4.0
		tv.draw_arc(sp, pr, 0.0, TAU, 32, Color(Style.C_PRIMARY.r, Style.C_PRIMARY.g, Style.C_PRIMARY.b, 0.55), 1.2)

	# Focus broker pulse — a short-lived ring on the friendly wing the enemy
	# focus broker has just flipped to. The single highest-leverage tell that
	# enemy AI coordination is happening; without it the broker is invisible.
	if unit.team == 0 and unit.hull > 0.0 and unit.focus_pulse_until > mission_time:
		var t: float = (unit.focus_pulse_until - mission_time) / Balance.FOCUS_PULSE_DURATION
		t = clampf(t, 0.0, 1.0)
		var fr: float = maxf(18.0, ring0 + 4.0) + (1.0 - t) * 16.0
		tv.draw_arc(sp, fr, 0.0, TAU, 32, Color(Style.C_DANGER.r, Style.C_DANGER.g, Style.C_DANGER.b, t * 0.85), 1.6)

	# Dead unit mark
	if unit.hull <= 0.0:
		tv.draw_line(sp + Vector2(-7, -7), sp + Vector2(7,  7), Style.C_DIM, 1.5)
		tv.draw_line(sp + Vector2( 7, -7), sp + Vector2(-7, 7), Style.C_DIM, 1.5)


# The hull itself through ShipVisuals (sprite, placeholder or blip), plus the
# engine glow on a sprite's nozzles. Render only.
# `dl` is _unit_draw_len(unit): the hull's drawn length at this zoom.
func _draw_unit_hull(unit: TV.TUnit, sp: Vector2, col: Color, dl: float) -> void:
	if not _draw_unit_shape(unit, sp, col, dl):
		return
	if unit.fstate.has("sh"):
		_draw_shield_hit(unit, sp)
	if unit.hull <= 0.0 or tv.cam_zoom < Style.LOW_ZOOM_GATE:
		return
	var vt: Array = _unit_visual_type(unit)
	var thrust: float = clampf(unit.velocity.length() / maxf(unit.speed, 1.0), 0.0, 1.0)
	if unit.speed_mul > 1.0:
		thrust = minf(1.35, thrust * unit.speed_mul)
	var cloaked: bool = unit.cloak_until > tv._mission_time \
		and unit.cloak_decloak_until <= tv._mission_time
	TV.ShipVisuals.draw_engines(tv, unit.faction, String(vt[0]), int(vt[1]), sp,
		unit.facing, thrust, col.a * (0.35 if cloaked else 1.0),
		float(unit.id % 97) * 0.61, tv.cam_zoom >= Style.LOW_ZOOM_GATE * 1.2, dl)


func _draw_shield_hit(unit: TV.TUnit, sp: Vector2) -> void:
	var sh: float = float(unit.fstate.get("sh", 0.0))
	var last: float = float(tv._effects.shield_seen.get(unit.id, sh))
	tv._effects.shield_seen[unit.id] = sh
	var now: float = TV.FxVisuals.now()
	if sh < last - 0.0001:
		tv._effects.shield_hit_at[unit.id] = now
	if not tv._effects.shield_hit_at.has(unit.id):
		return
	var age: float = now - float(tv._effects.shield_hit_at[unit.id])
	if age > tv._effects.SHIELD_HIT_FX or age < 0.0:
		tv._effects.shield_hit_at.erase(unit.id)
		return
	var r: float = maxf(14.0, _unit_draw_len(unit) * 0.62)
	TV.FxVisuals.draw_shield_hit(tv, sp, r, 1.0 - age / tv._effects.SHIELD_HIT_FX)


# (unit_type, carrier_class) the hull is drawn as — the same keys
# _draw_unit_shape hands ShipVisuals.
func _unit_visual_type(unit: TV.TUnit) -> Array:
	if unit.unit_type == "transport" or unit.is_escort_target:
		return ["transport", 1]
	if unit.is_station:
		return ["station", 1]
	if unit.is_carrier:
		return ["CARRIER", int(GameManager.carrier_class)]
	if (unit.team == 1 or unit.is_npc_capital) and not unit.is_wing \
			and not Style._NPC_HULL_TYPES.has(unit.unit_type):
		return ["cruiser", 1]
	return [unit.unit_type, 1]


# On-screen length the hull's sprite is drawn at, at the current zoom
# (ShipVisuals.zoomed_length); 0 for a hull with no sprite (a procedural blip,
# which keeps its fixed screen size). Render and hit-test only: cam_zoom never
# feeds the sim.
func _unit_draw_len(unit: TV.TUnit) -> float:
	var vt: Array = _unit_visual_type(unit)
	if TV.ShipVisuals.sprite_entry(unit.faction, String(vt[0]), int(vt[1])).is_empty():
		return 0.0
	return TV.ShipVisuals.zoomed_length(String(vt[0]), int(vt[1]), tv.cam_zoom)


func _hull_bar_shown(unit: TV.TUnit) -> bool:
	if unit.id == tv.ui.selected_id or tv.cam_zoom >= Style.HULL_BAR_FOLLOWER_ZOOM:
		return true
	if unit.is_wing and unit.craft_idx != 0:
		return false
	return tv.cam_zoom >= Style.HULL_BAR_DAMAGED_ZOOM or unit.hull < 0.999


# The hull's sim length in world units: FactionHulls.hull_length (hardpoint
# hp units, Weapons.HULL_LENGTH) times _SVG_S, the hp → world scale
# _hardpoint_world uses. A hardpoint's offset / this = its fraction of the
# hull, which _muzzle_screen lays onto the drawn sprite. 0 when unknown.
func _sim_hull_len(unit: TV.TUnit) -> float:
	var hl: float = TV.FactionHulls.hull_length(unit.unit_type)
	if hl <= 0.0:
		hl = TV.FactionHulls.hull_length(String(_unit_visual_type(unit)[0]))
	return hl * TV._SVG_S


# Screen point of a shot's muzzle on the drawn sprite: the shooter's hardpoint
# (`local`, from hardpoint_offset) mapped onto its painted gun. Falls back to the sim
# muzzle point `world` when the shooter is gone or has no sprite.
func _muzzle_screen(shooter_id: int, local: Variant, world: Vector2) -> Vector2:
	var sh: TV.TUnit = tv._units.get(shooter_id)
	if sh == null or not (local is Vector2):
		return tv.w2s(world)
	var dl: float = _unit_draw_len(sh)
	var sim_len: float = _sim_hull_len(sh)
	if dl <= 0.0 or sim_len <= 0.0:
		return tv.w2s(world)
	return TV.ShipVisuals.hardpoint_screen(tv.w2s(sh.position), sh.facing, local, sim_len, dl)


# Size multiplier for ship-scaled effects (muzzle flashes): they shrink with
# the hulls past ShipVisuals.REF_ZOOM, to half size at most.
func _fx_zoom_mul() -> float:
	return clampf(tv.cam_zoom / TV.ShipVisuals.REF_ZOOM, 0.5, 1.0)


# Returns false for hulls that get no engine pass (transports, stations).
func _draw_unit_shape(unit: TV.TUnit, sp: Vector2, col: Color, dl: float) -> bool:
	if unit.unit_type == "transport":
		# Friendly transports (resupply / depots) render in the transport blue;
		# enemy transports (LOGISTIC_STRIKE convoy) render in the enemy palette.
		# DECOY convoy transports read with a faint/hollow "wrong signature" so a
		# player can deprioritise them at range instead of wasting a torpedo run.
		TV.ShipVisuals.draw_ship(tv, unit.faction, "transport", 1, sp, unit.facing,
			Style.C_TRANSPORT if unit.team == 0 else Style.C_ENEMY, unit.hull,
			"decoy" if unit.is_decoy else "", dl)
		return false
	if unit.is_station:
		TV.ShipVisuals.draw_ship(tv, unit.faction, "station", 1, sp, unit.facing,
			col, unit.hull, "", dl)
		return false
	if unit.is_escort_target:
		# same visual, friendly colour already correct
		TV.ShipVisuals.draw_ship(tv, unit.faction, "transport", 1, sp, unit.facing,
			Style.C_TRANSPORT, unit.hull, "", dl)
		return false
	if unit.is_carrier:
		TV.ShipVisuals.draw_ship(tv, unit.faction, "CARRIER", GameManager.carrier_class,
			sp, unit.facing, col, unit.hull, "", dl)
		# §11 floating callsign + hull readout above the carrier blip
		var cls_lbl: String = ["ESCORT", "FLEET", "SUPER"][int(GameManager.carrier_class)]
		var lbl := "CV · %s · HULL %d%%" % [cls_lbl, int(round(unit.hull * 100.0))]
		var lbl_y: float = -maxf(30.0, dl * 0.42 + 14.0)
		tv.draw_string(ThemeDB.fallback_font, sp + Vector2(-44, lbl_y),
			lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			Color(Style.C_FRIENDLY.r, Style.C_FRIENDLY.g, Style.C_FRIENDLY.b, 0.85))
	elif unit.team == 1 or unit.is_npc_capital:
		if unit.is_wing:
			# Enemy small craft fly the same airframes as player wings — same
			# hull key, drawn in the enemy palette.
			TV.ShipVisuals.draw_ship(tv, unit.faction, unit.unit_type, 1, sp,
				unit.facing, col, unit.hull, "", dl)
		else:
			# An NPC hull with no shape of its own reads as a cruiser.
			TV.ShipVisuals.draw_ship(tv, unit.faction,
				unit.unit_type if Style._NPC_HULL_TYPES.has(unit.unit_type) else "cruiser",
				1, sp, unit.facing, col, unit.hull,
				"stealth" if unit.is_stealth else "", dl)
	else:
		TV.ShipVisuals.draw_ship(tv, unit.faction, unit.unit_type, 1, sp,
			unit.facing, col, unit.hull, "", dl)
	return true


# The procedural Federation blip for a hull — the last step of
# ShipVisuals.draw_ship (scripts/render/ShipVisuals.gd), which is the one entry
# point every ship is drawn through. Never call a _blip_* ship function from a
# draw site; add or swap a look in ShipVisuals instead.
func _draw_federation_ship(unit_type: String, carrier_class: int, pos: Vector2,
		facing: float, col: Color, hull: float, variant: String) -> void:
	match unit_type:
		"CARRIER":         _blip_player_carrier(pos, col, hull, carrier_class, facing)
		"transport":       _blip_transport(pos, col, variant == "decoy")
		"station":         _blip_station(pos, col)
		"carrier":         _blip_enemy_carrier(pos, col, facing)
		"support_carrier": _blip_support_carrier(pos, col, facing)
		"cruiser":         _blip_cruiser(pos, col, facing)
		"destroyer":       _blip_destroyer(pos, col, facing)
		"frigate":         _blip_frigate(pos, col, facing, variant == "stealth")
		_:                 _blip_wing(pos, facing, unit_type, col)


# Compute a draw_circle radius in capital-blip world space. draw_circle radii
# bypass the (fwd, perp) basis (which is already pre-scaled by _CAP_SPRITE_SCALE
# in capital blip functions), so the SVG-authored radius is multiplied by the
# SVG-to-pixel ratio AND the capital scale. The literal `* 2.0` mirrors the
# 2× capital-render convention shared with the basis pre-scale.
func _cap_radius(r: float) -> float:
	return r * TV._SVG_S * 2.0 * Style._CAP_SPRITE_SCALE


# Stroke a closed polygon defined by SVG points. Optional translucent fill.
func _svg_poly(sp: Vector2, fwd: Vector2, perp: Vector2,
		svg_pts: Array, col: Color, stroke_w: float, fill: Color = Color(0,0,0,0)) -> void:
	var pts := PackedVector2Array()
	for p in svg_pts:
		var v: Vector2 = p
		pts.append(tv._svg_pt(sp, fwd, perp, v.x, v.y))
	if fill.a > 0.0:
		tv.draw_colored_polygon(pts, fill)
	pts.append(pts[0])
	tv.draw_polyline(pts, col, stroke_w)


# Stroke a single line between two SVG points.
func _svg_line(sp: Vector2, fwd: Vector2, perp: Vector2,
		ax: float, ay: float, bx: float, by: float,
		col: Color, w: float) -> void:
	tv.draw_line(
		tv._svg_pt(sp, fwd, perp, ax, ay),
		tv._svg_pt(sp, fwd, perp, bx, by),
		col, w)


func _blip_wing(sp: Vector2, facing: float, wtype: String, col: Color) -> void:
	var fwd  := Vector2(cos(facing), sin(facing))
	var perp := Vector2(-sin(facing), cos(facing))
	# Player capitals share this dispatcher with small craft but render at the
	# capital sprite scale — pre-scale the basis so every routed _svg_pt point
	# doubles in world space (matches the enemy capital silhouette size).
	if wtype == "FRIGATE" or wtype == "DESTROYER" or wtype == "CRUISER":
		fwd *= Style._CAP_SPRITE_SCALE
		perp *= Style._CAP_SPRITE_SCALE
	var fill_30 := Color(col.r, col.g, col.b, 0.30)
	var fill_10 := Color(col.r, col.g, col.b, 0.10)

	match wtype:
		"SCOUT":
			# 6-dot fading tail behind nose, then center dot, then nose tick
			for i in 6:
				var p := tv._svg_pt(sp, fwd, perp, 0.0, 4.0 + float(i) * 3.5)
				var r: float = (1.6 - float(i) * 0.18) * TV._SVG_S
				var a: float = 0.85 - float(i) * 0.13
				tv.draw_circle(p, r, Color(col.r, col.g, col.b, a))
			tv.draw_circle(sp, 2.6 * TV._SVG_S, col)
			_svg_line(sp, fwd, perp, 0, -3, 0, -6, col, 0.8)

		"FIGHTER":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -12), Vector2(10, 8), Vector2(-10, 8)
			], col, 1.2)
			_svg_line(sp, fwd, perp, 0, -12, 0, -16, col, 1.0)

		"HEAVY_FIGHTER":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -15), Vector2(12, 11), Vector2(-12, 11)
			], col, 1.2)
			_svg_line(sp, fwd, perp, -12, 11, -18, 11, col, 1.2)
			_svg_line(sp, fwd, perp,  12, 11,  18, 11, col, 1.2)
			_svg_line(sp, fwd, perp, 0, -15, 0, -19, col, 1.0)

		"BOMBER":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -10), Vector2(16, 10), Vector2(-16, 10)
			], col, 1.2, fill_30)
			# Cockpit detail
			_svg_line(sp, fwd, perp, -6, -7, 6, -7,
				Color(col.r, col.g, col.b, 0.6), 0.8)
			_svg_line(sp, fwd, perp, 0, -10, 0, -14, col, 1.0)

		"GUNSHIP":
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -12), Vector2(12, 0), Vector2(0, 12), Vector2(-12, 0)
			], col, 1.2)
			# Outward ticks at each diamond vertex
			_svg_line(sp, fwd, perp, 0, -12, 0, -17, col, 1.0)
			_svg_line(sp, fwd, perp, 0,  12, 0,  17, col, 1.0)
			_svg_line(sp, fwd, perp, -12, 0, -17, 0, col, 1.0)
			_svg_line(sp, fwd, perp,  12, 0,  17, 0, col, 1.0)

		"SHUTTLE":
			# Rounded square (approximated as a plain rect at this scale)
			_svg_poly(sp, fwd, perp, [
				Vector2(-10, -10), Vector2(10, -10),
				Vector2(10, 10),   Vector2(-10, 10)
			], col, 1.2)
			# Faint horizontal bisect
			_svg_line(sp, fwd, perp, -6, 0, 6, 0,
				Color(col.r, col.g, col.b, 0.5), 0.6)

		"RECON":
			_svg_line(sp, fwd, perp, 0, -12, 0, 12, col, 1.2)
			_svg_line(sp, fwd, perp, -12, 0, 12, 0, col, 1.2)
			tv.draw_circle(sp, 1.8 * TV._SVG_S, col)

		"FRIGATE":
			# Elongated hex hull, central spine, hardpoint pips, engine bloom
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -20), Vector2(7, -13), Vector2(7, 13),
				Vector2(0,  20), Vector2(-7, 13), Vector2(-7, -13)
			], col, 1.4, fill_10)
			_svg_line(sp, fwd, perp, 0, -17, 0, 17, col, 1.0)
			_svg_line(sp, fwd, perp, 0, -20, 0, -25, col, 1.0)
			_svg_line(sp, fwd, perp,  7, 0,  10, 0, col, 0.9)
			_svg_line(sp, fwd, perp, -7, 0, -10, 0, col, 0.9)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp,  2.5, 18), _cap_radius(1.2), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp, -2.5, 18), _cap_radius(1.2), col)

		"DESTROYER":
			# Chamfered octagon hull, spine, deck divider, 4 turret pips, bridge
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -28), Vector2(8, -22), Vector2(11, -12),
				Vector2(11,  12), Vector2(8,  22), Vector2(0,  28),
				Vector2(-8,  22), Vector2(-11, 12), Vector2(-11, -12),
				Vector2(-8, -22)
			], col, 1.6, fill_10)
			_svg_line(sp, fwd, perp, 0, -25, 0, 25, col, 1.0)
			_svg_line(sp, fwd, perp, -11, 0, 11, 0, col, 0.9)
			_svg_line(sp, fwd, perp, 0, -28, 0, -34, col, 1.0)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp,  6, -12), _cap_radius(1.6), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp, -6, -12), _cap_radius(1.6), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp,  6,  12), _cap_radius(1.6), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp, -6,  12), _cap_radius(1.6), col)
			_svg_poly(sp, fwd, perp, [
				Vector2(-2, -3), Vector2(2, -3),
				Vector2(2,  3),  Vector2(-2, 3)
			], col, 0.8, col)

		"CRUISER":
			# Long chamfered octagon, thick spine, 2 deck dividers,
			# 6 turret pips, bridge bar — apex friendly escort
			_svg_poly(sp, fwd, perp, [
				Vector2(0, -38), Vector2(10, -30), Vector2(15, -18),
				Vector2(15,  18), Vector2(10,  30), Vector2(0,  38),
				Vector2(-10, 30), Vector2(-15, 18), Vector2(-15, -18),
				Vector2(-10, -30)
			], col, 1.6, fill_10)
			_svg_line(sp, fwd, perp, 0, -34, 0, 34, col, 1.4)
			_svg_line(sp, fwd, perp, -15, -12, 15, -12, col, 0.9)
			_svg_line(sp, fwd, perp, -15,  12, 15,  12, col, 0.9)
			_svg_line(sp, fwd, perp, 0, -38, 0, -44, col, 1.2)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp,  8, -22), _cap_radius(1.8), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp, -8, -22), _cap_radius(1.8), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp,  8,   0), _cap_radius(1.8), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp, -8,   0), _cap_radius(1.8), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp,  8,  22), _cap_radius(1.8), col)
			tv.draw_circle(tv._svg_pt(sp, fwd, perp, -8,  22), _cap_radius(1.8), col)
			_svg_poly(sp, fwd, perp, [
				Vector2(-3, -5), Vector2(3, -5),
				Vector2(3,  5),  Vector2(-3, 5)
			], col, 0.8, col)

		_:
			tv.draw_circle(sp, 5.0, col)


# Stroke a single edge between two SVG points with a dash pattern.
# dash_on/dash_off are SVG units (matches stroke-dasharray="N M").
func _svg_dashed_edge(sp: Vector2, fwd: Vector2, perp: Vector2,
		ax: float, ay: float, bx: float, by: float,
		col: Color, w: float, dash_on: float, dash_off: float) -> void:
	var a := tv._svg_pt(sp, fwd, perp, ax, ay)
	var b := tv._svg_pt(sp, fwd, perp, bx, by)
	var total := a.distance_to(b)
	if total <= 0.0:
		return
	var dir := (b - a) / total
	var step: float = (dash_on + dash_off) * TV._SVG_S
	var on_len: float = dash_on * TV._SVG_S
	var t: float = 0.0
	while t < total:
		var seg_end: float = minf(t + on_len, total)
		tv.draw_line(a + dir * t, a + dir * seg_end, col, w)
		t += step


# Stroke the perimeter of a polygon with a dash pattern (SVG units).
func _svg_dashed_poly(sp: Vector2, fwd: Vector2, perp: Vector2,
		svg_pts: Array, col: Color, w: float,
		dash_on: float, dash_off: float) -> void:
	var n: int = svg_pts.size()
	for i in n:
		var a: Vector2 = svg_pts[i]
		var b: Vector2 = svg_pts[(i + 1) % n]
		_svg_dashed_edge(sp, fwd, perp, a.x, a.y, b.x, b.y, col, w, dash_on, dash_off)


# Player carrier — sized by class (Escort / Fleet / Super), with deck lines,
# dock notches, optional superstructure / antenna, hull-damage cracks, and
# venting flicker dots.
func _blip_player_carrier(sp: Vector2, col: Color, hull: float, class_idx: int, facing: float) -> void:
	# Player-carrier sprite has SVG +x as the long axis (forward); rotate the
	# basis so SVG +x aligns with `facing` and SVG -y is 90° left of nose.
	var c := cos(facing)
	var s := sin(facing)
	var perp := Vector2(c, s) * Style._CAP_SPRITE_SCALE
	var fwd  := Vector2(s, -c) * Style._CAP_SPRITE_SCALE

	# Class config: width × height in SVG units, deck line count, notch count
	var cfg: Array
	match class_idx:
		1:  cfg = [100.0, 56.0, 1, 6, true,  false]   # Fleet
		2:  cfg = [128.0, 68.0, 2, 8, true,  true]    # Super
		_:  cfg = [72.0,  44.0, 1, 4, false, false]   # Escort

	var w: float = cfg[0]
	var h: float = cfg[1]
	var decks: int = cfg[2]
	var notches: int = cfg[3]
	var supr: bool = cfg[4]
	var antenna: bool = cfg[5]

	var fill_12 := Color(col.r, col.g, col.b, 0.12 * col.a)

	# Hull rectangle
	_svg_poly(sp, fwd, perp, [
		Vector2(-w * 0.5, -h * 0.5), Vector2( w * 0.5, -h * 0.5),
		Vector2( w * 0.5,  h * 0.5), Vector2(-w * 0.5,  h * 0.5),
	], col, 1.4, fill_12)

	# Deck lines — horizontal strips inset 2 SVG units from each edge
	for i in decks:
		var y: float = -h * 0.5 + float(i + 1) * (h / float(decks + 1))
		_svg_line(sp, fwd, perp, -w * 0.5 + 2.0, y, w * 0.5 - 2.0, y, col, 0.9)

	# Dock notches — short ticks projecting from the top edge
	for i in notches:
		var x: float = -w * 0.5 + float(i + 1) * (w / float(notches + 1))
		_svg_line(sp, fwd, perp, x, -h * 0.5, x, -h * 0.5 + 4.0, col, 1.0)

	# Superstructure block
	if supr:
		var supr_col := Color(col.r, col.g, col.b, 0.5 * col.a)
		_svg_poly(sp, fwd, perp, [
			Vector2(w * 0.5 - 12.0, h * 0.5 - 2.0),
			Vector2(w * 0.5 - 2.0,  h * 0.5 - 2.0),
			Vector2(w * 0.5 - 2.0,  h * 0.5 + 4.0),
			Vector2(w * 0.5 - 12.0, h * 0.5 + 4.0),
		], col, 0.6, supr_col)

	# Antenna mast (Supercarrier only)
	if antenna:
		_svg_line(sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5,
			-w * 0.5 + 4.0, -h * 0.5 - 8.0, col, 0.8)
		_svg_line(sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5 - 8.0,
			-w * 0.5 + 1.0, -h * 0.5 - 10.0, col, 0.8)
		_svg_line(sp, fwd, perp, -w * 0.5 + 4.0, -h * 0.5 - 8.0,
			-w * 0.5 + 7.0, -h * 0.5 - 10.0, col, 0.8)

	# Hull-damage cracks (red zigzags, hull < 0.6)
	if hull < 0.6:
		var crack_col := Style.C_ENEMY
		var p0 := tv._svg_pt(sp, fwd, perp, -w * 0.5 +  6.0,  0.0)
		var p1 := tv._svg_pt(sp, fwd, perp, -w * 0.5 + 10.0, -3.0)
		var p2 := tv._svg_pt(sp, fwd, perp, -w * 0.5 + 14.0,  2.0)
		var p3 := tv._svg_pt(sp, fwd, perp, -w * 0.5 + 18.0, -2.0)
		tv.draw_polyline(PackedVector2Array([p0, p1, p2, p3]), crack_col, 1.0)
		var q0 := tv._svg_pt(sp, fwd, perp, 0.0, -h * 0.5 + 4.0)
		var q1 := tv._svg_pt(sp, fwd, perp, 4.0, -h * 0.5 + 8.0)
		var q2 := tv._svg_pt(sp, fwd, perp, -2.0, -h * 0.5 + 12.0)
		tv.draw_polyline(PackedVector2Array([q0, q1, q2]), crack_col, 1.0)

	# Venting flicker dots (hull < 0.3)
	if hull < 0.3:
		var flick: float = 0.4 + 0.6 * float(abs(sin(tv._pulse * 3.5 + sp.x * 0.01)))
		var dot := Color(Style.C_ENEMY.r, Style.C_ENEMY.g, Style.C_ENEMY.b, flick)
		tv.draw_circle(tv._svg_pt(sp, fwd, perp,  w * 0.5 - 4.0, -3.0), _cap_radius(1.0), dot)
		tv.draw_circle(tv._svg_pt(sp, fwd, perp, -w * 0.5 + 4.0,  6.0), _cap_radius(1.0), dot)
		tv.draw_circle(tv._svg_pt(sp, fwd, perp,  0.0, h * 0.5 - 2.0),  _cap_radius(1.0), dot)


# Capital-ship facing → SVG basis: SVG -y is forward (nose), SVG +x is right of
# nose. `facing` is the in-world heading angle (radians); 0 = +x. Pre-scaled by
# `_CAP_SPRITE_SCALE` so every _svg_pt call routed through this basis renders
# capitals 2× larger than small craft (which use unit basis vectors).
func _cap_basis(facing: float) -> Array:
	var fwd  := Vector2(cos(facing),  sin(facing)) * Style._CAP_SPRITE_SCALE
	var perp := Vector2(-sin(facing), cos(facing)) * Style._CAP_SPRITE_SCALE
	return [fwd, perp]


# Enemy carrier — boss silhouette with tapered prow and broad rear flight deck.
# 80 SVG long × 56 SVG wide → 40×28 px in-game. Heavily asymmetric so the
# heading reads instantly: pointed nose, four corner gun pips, stern hangar
# slit, central spine and cross-bar.
func _blip_enemy_carrier(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -40), Vector2(16, -28), Vector2(28, -10),
		Vector2(28,  24), Vector2(20,  34),
		Vector2(-20, 34), Vector2(-28, 24),
		Vector2(-28, -10), Vector2(-16, -28),
	], col, 1.6, fill_20)
	# Central spine (forward to mid-stern)
	_svg_line(sp, fwd, perp, 0, -36, 0, 30, col, 1.4)
	# Bulkhead crossbars
	_svg_line(sp, fwd, perp, -28,  -12, 28,  -12, col, 1.0)
	_svg_line(sp, fwd, perp, -28,    8, 28,    8, col, 1.2)
	_svg_line(sp, fwd, perp, -24,   22, 24,   22, col, 1.0)
	# 4 corner turret squares
	_svg_poly(sp, fwd, perp, [
		Vector2(-22, -22), Vector2(-18, -22),
		Vector2(-18, -18), Vector2(-22, -18),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 18, -22), Vector2( 22, -22),
		Vector2( 22, -18), Vector2( 18, -18),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-22,  18), Vector2(-18,  18),
		Vector2(-18,  22), Vector2(-22,  22),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 18,  18), Vector2( 22,  18),
		Vector2( 22,  22), Vector2( 18,  22),
	], col, 0.8, col)
	# Stern hangar slit
	_svg_line(sp, fwd, perp, -12, 30, 12, 30, col, 1.2)
	# Forward sensor tick beyond the prow
	_svg_line(sp, fwd, perp, 0, -40, 0, -48, col, 1.2)


# Support carrier — compact mini-carrier (~70 % of the fleet carrier).
# 56 SVG long × 36 wide → 28×18 px in-game. Tapered prow, two stern-corner
# turret pips, smaller hangar slit, central spine. Reads as "hangar boss
# escorting the line", not a fleet flagship.
func _blip_support_carrier(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -28), Vector2(12, -20), Vector2(18, -8),
		Vector2(18,  16), Vector2(14,  24),
		Vector2(-14, 24), Vector2(-18, 16),
		Vector2(-18, -8), Vector2(-12, -20),
	], col, 1.4, fill_20)
	# Central spine
	_svg_line(sp, fwd, perp, 0, -24, 0, 20, col, 1.2)
	# Single bulkhead crossbar
	_svg_line(sp, fwd, perp, -18, 4, 18, 4, col, 1.0)
	# Two stern-corner turret pips
	_svg_poly(sp, fwd, perp, [
		Vector2(-16, 12), Vector2(-12, 12),
		Vector2(-12, 16), Vector2(-16, 16),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 12, 12), Vector2( 16, 12),
		Vector2( 16, 16), Vector2( 12, 16),
	], col, 0.8, col)
	# Stern hangar slit (narrower than fleet carrier)
	_svg_line(sp, fwd, perp, -8, 22, 8, 22, col, 1.1)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -28, 0, -34, col, 1.0)


# Enemy cruiser — long predatory hull with pointed prow, splayed sponsons,
# and bulkhead-divided compartments. 88 SVG long × 52 wide → 44×26 px in-game
# (was 22×32 vertical fortress; reoriented so the long axis aligns with motion).
func _blip_cruiser(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_20 := Color(col.r, col.g, col.b, 0.20 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -44), Vector2(12, -32), Vector2(22, -12),
		Vector2(26,   6), Vector2(24,  22), Vector2(16,  32),
		Vector2(-16, 32), Vector2(-24, 22), Vector2(-26, 6),
		Vector2(-22, -12), Vector2(-12, -32),
	], col, 1.6, fill_20)
	# Bulkhead dividers — fore / mid / aft compartments
	_svg_line(sp, fwd, perp, -22, -16, 22, -16, col, 1.0)
	_svg_line(sp, fwd, perp, -26,   4, 26,   4, col, 1.2)
	_svg_line(sp, fwd, perp, -22,  24, 22,  24, col, 1.0)
	# Central spine (prow → stern)
	_svg_line(sp, fwd, perp, 0, -40, 0, 30, col, 1.4)
	# Bridge fill (forward, just behind prow)
	_svg_poly(sp, fwd, perp, [
		Vector2(-4, -20), Vector2(4, -20),
		Vector2(4,  -12), Vector2(-4, -12),
	], col, 0.8, col)
	# 6 turret pips — fore-corner, mid-sponson, aft-corner per side
	_svg_poly(sp, fwd, perp, [
		Vector2(-22, -24), Vector2(-18, -24),
		Vector2(-18, -20), Vector2(-22, -20),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 18, -24), Vector2( 22, -24),
		Vector2( 22, -20), Vector2( 18, -20),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-26,  10), Vector2(-22,  10),
		Vector2(-22,  14), Vector2(-26,  14),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 22,  10), Vector2( 26,  10),
		Vector2( 26,  14), Vector2( 22,  14),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-18,  26), Vector2(-14,  26),
		Vector2(-14,  30), Vector2(-18,  30),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2( 14,  26), Vector2( 18,  26),
		Vector2( 18,  30), Vector2( 14,  30),
	], col, 0.8, col)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -44, 0, -52, col, 1.2)


# Enemy destroyer — pointed gunship hull: sharp prow, broad shoulders, tapered
# stern with twin engine pips. 72 SVG long × 32 wide → 36×16 px in-game
# (was 56×26 SVG → 28×13).
func _blip_destroyer(sp: Vector2, col: Color, facing: float) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var fill_18 := Color(col.r, col.g, col.b, 0.18 * col.a)
	_svg_poly(sp, fwd, perp, [
		Vector2(0, -36), Vector2(10, -22), Vector2(16,  -4),
		Vector2(14,  18), Vector2(8,  28),
		Vector2(-8, 28), Vector2(-14, 18),
		Vector2(-16, -4), Vector2(-10, -22),
	], col, 1.5, fill_18)
	# Spine
	_svg_line(sp, fwd, perp, 0, -30, 0, 24, col, 1.0)
	# Forward bridge fill
	_svg_poly(sp, fwd, perp, [
		Vector2(-3, -14), Vector2(3, -14),
		Vector2(3,   -8), Vector2(-3, -8),
	], col, 0.8, col)
	# 2 turret pips per side, fore + aft of the bridge
	_svg_poly(sp, fwd, perp, [
		Vector2(-12, 2), Vector2(-8, 2),
		Vector2(-8,  6), Vector2(-12, 6),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(  8, 2), Vector2( 12, 2),
		Vector2( 12, 6), Vector2(  8, 6),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(-10, 16), Vector2(-6, 16),
		Vector2(-6,  20), Vector2(-10, 20),
	], col, 0.8, col)
	_svg_poly(sp, fwd, perp, [
		Vector2(  6, 16), Vector2( 10, 16),
		Vector2( 10, 20), Vector2(  6, 20),
	], col, 0.8, col)
	# Twin stern engine pips
	tv.draw_circle(tv._svg_pt(sp, fwd, perp, -4, 26), _cap_radius(1.2), col)
	tv.draw_circle(tv._svg_pt(sp, fwd, perp,  4, 26), _cap_radius(1.2), col)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -36, 0, -42, col, 1.0)


# Enemy frigate — sleek dart silhouette, dashed (stealth-capable). Asymmetric
# arrowhead with flared aft wings, twin stern engine pips, central crosshair.
# 50 SVG long × 22 wide → 25×11 px in-game (was 40×18 → 20×9).
# Stealth mode: visibility cycles in and out of phase, so the silhouette
# flickers between fully visible and gone.
func _blip_frigate(sp: Vector2, col: Color, facing: float, stealth: bool = false) -> void:
	var basis := _cap_basis(facing)
	var fwd: Vector2 = basis[0]
	var perp: Vector2 = basis[1]
	var dart := [
		Vector2(0, -25), Vector2(8, -8), Vector2(11,  10),
		Vector2(5,  22), Vector2(-5, 22), Vector2(-11, 10),
		Vector2(-8, -8),
	]
	if stealth:
		var stealth_phase: float = float(sin(tv._pulse * 0.65 + sp.y * 0.004))
		if stealth_phase < -0.25:
			return   # off-phase — invisible
		var flicker: float = float(abs(sin(tv._pulse * 2.4 + sp.x * 0.007))) \
			* (0.5 + stealth_phase * 0.5)
		var fc := Color(col.r, col.g, col.b, 0.20 + flicker * 0.55)
		_svg_dashed_poly(sp, fwd, perp, dart, fc, 1.2,
			3.0 * Style._CAP_SPRITE_SCALE, 3.0 * Style._CAP_SPRITE_SCALE)
		_svg_line(sp, fwd, perp, 0, -22, 0, 20, fc, 0.9)
		_svg_line(sp, fwd, perp, -3, -2, 3, -2, fc, 0.9)
		_svg_line(sp, fwd, perp, 0, -25, 0, -30, fc, 0.9)
		return
	_svg_dashed_poly(sp, fwd, perp, dart, col, 1.4,
		3.0 * Style._CAP_SPRITE_SCALE, 3.0 * Style._CAP_SPRITE_SCALE)
	_svg_line(sp, fwd, perp, 0, -22, 0, 20, col, 1.0)
	_svg_line(sp, fwd, perp, -3, -2, 3, -2, col, 0.9)
	# Twin stern engine pips
	tv.draw_circle(tv._svg_pt(sp, fwd, perp, -3, 19), _cap_radius(1.0), col)
	tv.draw_circle(tv._svg_pt(sp, fwd, perp,  3, 19), _cap_radius(1.0), col)
	# Forward sensor tick
	_svg_line(sp, fwd, perp, 0, -25, 0, -30, col, 1.0)


func _blip_transport(sp: Vector2, col: Color = Style.C_TRANSPORT, decoy: bool = false) -> void:
	var sz := 9.0
	# DECOY tell: desaturate the hull toward C_DIM and drop the solid centre dot
	# (hollow signature) — a faint "this one reads wrong" cue that's learnable at
	# blip range without a blaring label. Real transports keep the bright fill+dot.
	var blip_col := col
	if decoy:
		blip_col = Color(col.r, col.g, col.b).lerp(Style.C_DIM, 0.55)
	# Hollow square (shuttle-style)
	tv.draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		Color(blip_col.r, blip_col.g, blip_col.b, 0.12 if decoy else 0.25))
	tv.draw_rect(Rect2(sp - Vector2(sz, sz) * 0.5, Vector2(sz, sz)),
		blip_col, false, 1.4)
	# Centre dot — solid for a real transport, omitted for a decoy (the read).
	if not decoy:
		tv.draw_circle(sp, 2.0, blip_col)
	# "S" label
	tv.draw_string(ThemeDB.fallback_font, sp + Vector2(8, 4),
		"SUPPLY", HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
		Color(blip_col.r, blip_col.g, blip_col.b, 0.85))


func _generate_starfield() -> void:
	tv._starfield.clear()
	tv._galaxies.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(str(tv._mission.target_sector_idx if tv._mission else 31))

	for i in Style._STARFIELD_PARALLAX.size():
		var p: float = Style._STARFIELD_PARALLAX[i]
		var n: int = Style._STARFIELD_COUNTS[i]
		var span_w := TV.WORLD_W * p
		var span_h := TV.WORLD_H * p
		var stars: Array = []
		stars.resize(n)
		var is_near := (i == Style._STARFIELD_PARALLAX.size() - 1)
		var is_deep := (i == 0)
		for k in n:
			var pos := Vector2(rng.randf() * span_w, rng.randf() * span_h)
			var r: float
			var col: Color
			if is_deep:
				r = 1.0
				col = Color(Style.C_GRID.r, Style.C_GRID.g, Style.C_GRID.b, 0.22)
			elif is_near:
				r = rng.randf_range(1.4, 2.0)
				col = Color(Style.C_TEXT.r, Style.C_TEXT.g, Style.C_TEXT.b, rng.randf_range(0.45, 0.75))
			else:
				r = 1.0 if rng.randf() < 0.7 else 1.4
				col = Color(Style.C_DIM.r, Style.C_DIM.g, Style.C_DIM.b, 0.36)
			stars[k] = {
				"pos": pos,
				"r": r,
				"col": col,
				"twinkle": rng.randf() * TAU,
			}
		tv._starfield.append({"p": p, "stars": stars, "near": is_near})

	var galaxy_count := rng.randi_range(4, 8)
	var gp := Style._GALAXY_PARALLAX
	var g_span_w := TV.WORLD_W * gp
	var g_span_h := TV.WORLD_H * gp
	for _gi in galaxy_count:
		var roll := rng.randf()
		var tint: Color
		if roll < 0.125:
			tint = Style.C_GALAXY_WARM
		elif roll < 0.25:
			tint = Style.C_GALAXY_COOL
		else:
			tint = Color(Style.C_DIM.r, Style.C_DIM.g, Style.C_DIM.b, 0.18)
		tv._galaxies.append({
			"pos": Vector2(rng.randf() * g_span_w, rng.randf() * g_span_h),
			"rx":  rng.randf_range(620.0, 1180.0),
			"ry":  rng.randf_range(160.0, 320.0),
			"rot": rng.randf() * TAU,
			"tint": tint,
		})


func _draw_starfield(painted: bool = false) -> void:
	var cam_zoom: float = tv.cam_zoom
	var cam_pos: Vector2 = tv.cam_pos
	# Galaxies (mid-depth, p = _GALAXY_PARALLAX). Hidden at strategic zoom — they
	# turn to noise at full-map view. Drawn UNDER stars so the bright cores +
	# near-layer stars sit on top of any galaxy they overlap. The painted
	# backdrop replaces them.
	if not painted and cam_zoom >= Style.LOW_ZOOM_GATE and not tv._galaxies.is_empty():
		var gp := Style._GALAXY_PARALLAX
		var off := cam_pos * gp
		var center := Vector2(Style.HALF_W, Style.HALF_H)
		for g: Dictionary in tv._galaxies:
			var sp: Vector2 = (g.pos - off) * cam_zoom + center
			# Cull if galaxy bbox is fully offscreen (use rx as conservative radius).
			var r_screen: float = g.rx * cam_zoom
			if sp.x + r_screen < -32 or sp.x - r_screen > 1280 + 32 \
				or sp.y + r_screen < -32 or sp.y - r_screen > 720 + 32:
				continue
			var tint: Color = g.tint
			var rx: float = g.rx * cam_zoom
			var ry: float = g.ry * cam_zoom
			var rot: float = g.rot
			# 4 concentric ellipses, rising alpha. Use line polygons since Godot
			# lacks a direct draw_ellipse; 32 segments reads smooth at all zooms.
			_draw_galaxy_ellipse(sp, rx,        ry,        rot, Color(tint.r, tint.g, tint.b, tint.a * 0.3))
			_draw_galaxy_ellipse(sp, rx * 0.74, ry * 0.72, rot, Color(tint.r, tint.g, tint.b, tint.a * 0.55))
			_draw_galaxy_ellipse(sp, rx * 0.48, ry * 0.50, rot, Color(tint.r, tint.g, tint.b, tint.a * 0.85))
			_draw_galaxy_ellipse(sp, rx * 0.24, ry * 0.27, rot, Color(Style.C_TEXT.r, Style.C_TEXT.g, Style.C_TEXT.b, 0.28))
			# Bright core (only at moderate+ zoom — disappears into a smear otherwise).
			if cam_zoom > 0.20:
				tv.draw_circle(sp, 2.4, Color(1, 1, 1, 0.32))

	# Star layers (deep → mid → near). Per-layer parallax: deep barely moves
	# under camera pan; near tracks ~75% of cam motion.
	var center2 := Vector2(Style.HALF_W, Style.HALF_H)
	for layer: Dictionary in tv._starfield:
		var p: float = layer.p
		var is_near: bool = layer.near
		var off2 := cam_pos * p
		# Near-layer alpha modulates with _pulse for slow twinkle.
		for s: Dictionary in layer.stars:
			var sp2: Vector2 = (s.pos - off2) * cam_zoom + center2
			if sp2.x < -2 or sp2.x > 1282 or sp2.y < -2 or sp2.y > 722:
				continue
			var col: Color = s.col
			if is_near and not tv._paused:
				# 0.0 ± 0.18 alpha shimmer, per-star phase offset. Frozen on
				# pause so a paused frame reads as "stopped time".
				var t: float = sin(tv._pulse * 0.6 + s.twinkle) * 0.18
				col = Color(col.r, col.g, col.b, clampf(col.a + t, 0.0, 1.0))
			tv.draw_circle(sp2, s.r, col)


func _draw_galaxy_ellipse(center: Vector2, rx: float, ry: float, rot: float, col: Color) -> void:
	# Draw a filled ellipse as a triangle fan via draw_colored_polygon. 28
	# segments — smooth enough at any zoom, cheap.
	var pts := PackedVector2Array()
	var cos_r := cos(rot)
	var sin_r := sin(rot)
	var seg := 28
	pts.resize(seg)
	for i in seg:
		var a := TAU * float(i) / float(seg)
		var x := cos(a) * rx
		var y := sin(a) * ry
		pts[i] = center + Vector2(x * cos_r - y * sin_r, x * sin_r + y * cos_r)
	tv.draw_colored_polygon(pts, col)


func _blip_station(sp: Vector2, col: Color) -> void:
	# Outer hexagonal ring
	tv.draw_arc(sp, 16.0, 0.0, TAU, 6, col, 1.8)
	# Inner ring
	tv.draw_arc(sp, 8.0, 0.0, TAU, 6, col.darkened(0.3), 1.2)
	# Crosshairs
	tv.draw_line(sp + Vector2(-12, 0), sp + Vector2(12, 0), col, 1.0)
	tv.draw_line(sp + Vector2(0, -12), sp + Vector2(0, 12), col, 1.0)
	# Label
	tv.draw_string(ThemeDB.fallback_font, sp + Vector2(18, 4),
		"STN", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, col)


func _draw_scan_zone() -> void:
	for i in tv._scan_nodes.size():
		var node: Dictionary = tv._scan_nodes[i]
		# Hidden nodes draw nothing — no marker, no halo. The player must
		# surface them with Scout/Stealth Fighter detect or Active Ping.
		if not bool(node.get("revealed", false)):
			continue
		var ssp := tv.w2s(node["center"] as Vector2)
		var sr: float  = float(node["radius"]) * tv.cam_zoom
		var done: bool = node["done"]
		var amb: float = 0.06 if done else 0.12
		# Ambient ring
		tv.draw_arc(ssp, sr, 0.0, TAU, 48,
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, amb), 1.0)
		# Progress arc — full ring when done
		if done:
			tv.draw_arc(ssp, sr, 0.0, TAU, 48,
				Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.30), 1.5)
		else:
			var pct: float = float(node["progress"]) / Balance.SCAN_NODE_DURATION
			if pct > 0.0:
				tv.draw_arc(ssp, sr, -PI * 0.5, -PI * 0.5 + pct * TAU, 48,
					Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.55 + abs(sin(tv._pulse)) * 0.2), 2.0)
		# Center dot
		tv.draw_arc(ssp, 5.0, 0.0, TAU, 12,
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.5 if done else 1.0), 1.5)
		# Label
		if tv._on_screen(ssp, sr + 20.0):
			var label := "NODE %d  DONE" % (i + 1) if done else "NODE %d" % (i + 1)
			tv.draw_string(ThemeDB.fallback_font, ssp + Vector2(sr + 4, 4),
				label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DIM)


# True when the screen segment a-b cannot touch the (margin-grown) viewport:
# both ends lie past the same edge. Conservative — never drops a crossing beam.
func _segment_off_screen(a: Vector2, b: Vector2, margin: float) -> bool:
	return (a.x < -margin and b.x < -margin) or (a.y < -margin and b.y < -margin) \
		or (a.x > 1280.0 + margin and b.x > 1280.0 + margin) \
		or (a.y > 720.0 + margin and b.y > 720.0 + margin)
