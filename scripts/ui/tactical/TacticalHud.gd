extends RefCounted

# Screen-space HUD for TacticalView: top bar, wing / hangar panels, multiplayer
# panel, tooltips, rosette, minimap. Render only: the only view state it
# writes is the button / row hit rects that TacticalInput reads, never sim state.
#
# Helper owned by TacticalView; all state lives on the view (`tv`).

const Balance = preload("res://scripts/ui/tactical/TacticalBalance.gd")
const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func _draw_hud() -> void:
	var units: Dictionary = tv._units
	var font := ThemeDB.fallback_font

	# ── Top status bar (two rows, 44 px total) ────────────────────────────
	# Layout per SPRITES.md §7: left grid (mission/target row + resbar row),
	# right RESUPPLY panel with danger-tint left border.
	tv.draw_rect(Rect2(0, 0, 1280, 44), Style.C_HUD_BG)
	tv.draw_line(Vector2(0, 44), Vector2(1280, 44), Style.C_HUD_BDR, 1.0)

	# Cluster dividers (UI.html board 1) — thin 1px rules separating the four
	# top-bar clusters: OPS | NAV | TRAVEL | RESUPPLY. Drawn faint so they group
	# without competing with the content. Boundaries sit just inside each gap.
	var div_col := Color(0.10, 0.16, 0.13)
	for dx: float in [392.0, 786.0, 950.0]:
		tv.draw_line(Vector2(dx, 6), Vector2(dx, 38), div_col, 1.0)

	# ── OPS cluster — mission badge · mission tag · target + hull bar ──────
	# Mission badge (left edge, vertically centered across both rows)
	if tv._mission:
		TV.MissionBadge.draw(tv, Vector2(22, 22),
			tv._mission.mission_type, tv._mission.threat_level, 0.55)

	# Row 1 — mission type → primary target name + inline hp bar
	var mt_label: String = tv._mission.type_label() if tv._mission else "TACTICAL"
	tv.draw_string(font, Vector2(46, 16), mt_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Style.C_ACCENT)
	var arrow_x := 46.0 + font.get_string_size(mt_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x + 6.0
	# Drawn, not a "→" glyph: the default font lacks it, and the system-font
	# fallback costs ~1 ms per call (TestHudGlyphs guards the strings).
	tv.draw_line(Vector2(arrow_x, 12), Vector2(arrow_x + 7.0, 12), Style.C_DIM, 1.0)
	tv.draw_colored_polygon(PackedVector2Array([Vector2(arrow_x + 10.0, 12),
		Vector2(arrow_x + 6.0, 9), Vector2(arrow_x + 6.0, 15)]), Style.C_DIM)

	var target_x := arrow_x + 14.0
	if tv._primary_id in units:
		var pt: TV.TUnit = units[tv._primary_id]
		var pt_name: String = WarStateManager.sectors[tv._mission.target_sector_idx].sector_name \
			if tv._mission else "TARGET"
		var ut: String = tv._hull_label(pt) if pt.unit_type != "" else "TARGET"
		var t_label := "%s · \"%s\"" % [ut, pt_name.to_upper()]
		tv.draw_string(font, Vector2(target_x, 16), t_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DANGER)
		# Inline mini hp bar — only drawn if it fits inside the OPS cluster
		# (before the divider at x=392), so it never bleeds into NAV.
		var ihp_x := target_x + font.get_string_size(t_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 8.0
		if ihp_x + 70.0 <= 388.0:
			_draw_resbar_track(ihp_x, 11, 70, 6, pt.hull, Style.C_DANGER)

	# ── Context-button cluster (Part 6 / Part 10) — STRATEGIC · SHOP · DRYDOCK
	# share row 1 of the band 540..786 (just left of the JUMP/RETREAT column at
	# x=790; does NOT disturb RESUPPLY). STRATEGIC is always enabled; SHOP and
	# DRYDOCK enable only while the carrier is docked at a friendly base, else
	# they dim with a "DOCK AT BASE" hint. The ZOOM readout drops to row 2.
	var at_base := tv._logistics._carrier_at_friendly_base()

	# STRATEGIC — always enabled. Context buttons share a baseline grid on row 1.
	tv.ui.btn_strategic = Rect2(402, 2, 82, 20)
	_draw_button_state(font, tv.ui.btn_strategic, "[ STRATEGIC ]",
		tv.ui.strategic_hover, false)

	# SHOP — base-gated.
	tv.ui.btn_shop = Rect2(490, 2, 64, 20)
	_draw_ctx_button(font, tv.ui.btn_shop, "[ SHOP ]", "DOCK AT BASE",
		at_base, tv.ui.shop_hover)

	# DRYDOCK — base-gated.
	tv.ui.btn_drydock = Rect2(560, 2, 76, 20)
	_draw_ctx_button(font, tv.ui.btn_drydock, "[ DRYDOCK ]", "DOCK AT BASE",
		at_base, tv.ui.drydock_hover)

	# Zoom indicator — NAV cluster, row 2, beneath the STRATEGIC button.
	tv.draw_string(font, Vector2(430, 40), "ZOOM %.1fx" % tv.cam_zoom,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DIM)

	# Carrier In-System Jump chip — NAV cluster, row 2, right of the ZOOM readout
	# (the slot the removed TIME-acceleration chip held). Four states, each with
	# its own label so the chip alone tells the player what the ability is doing:
	#   CHANNELING  — windup running, counts down (danger tint; uninterruptible)
	#   PICK DEST   — armed, waiting for the destination click (accent)
	#   WARP READY  — charged and idle (accent)
	#   WARP  Ns    — on cooldown (dim, counts down)
	# Width is font-metric driven so the longest label can't overflow the chip.
	var ij_carrier: TV.TUnit = units.get(tv._carrier_id) as TV.TUnit
	var ij_label := "WARP  --"
	var ij_col := Style.C_DIM
	var ij_active := false
	if ij_carrier != null:
		if ij_carrier.insys_jump_remaining > 0.0:
			ij_label = "CHANNELING %ds" % int(ceil(ij_carrier.insys_jump_remaining))
			ij_col = Style.C_DANGER
			ij_active = true
		elif tv.ui.insysjump_armed:
			ij_label = "PICK DEST"
			ij_col = Style.C_ACCENT
			ij_active = true
		elif ij_carrier.insys_jump_cooldown > 0.0:
			ij_label = "WARP  %ds" % int(ceil(ij_carrier.insys_jump_cooldown))
		else:
			ij_label = "WARP READY"
			ij_col = Style.C_ACCENT
			ij_active = true
	var ij_w := font.get_string_size(ij_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x + 16.0
	tv.ui.btn_insysjump = Rect2(560, 24, ij_w, 18)
	_draw_button_state(font, tv.ui.btn_insysjump, ij_label, tv.ui.insysjump_hover,
		ij_active, 9, ij_col)
	# Row 2 — carrier resbar trio: HULL · FUEL · AMMO, compacted into the OPS
	# cluster (x < 392) so they don't collide with the NAV button band.
	if tv._carrier_id in units:
		var ch: float = (units[tv._carrier_id] as TV.TUnit).hull
		_draw_resbar(font, 12, 28, "HULL", ch, Style.percentage_color(ch))
		_draw_resbar(font, 138, 28, "FUEL", GameManager.fuel, Style.percentage_color(GameManager.fuel))
		_draw_resbar(font, 264, 28, "AMMO", GameManager.munitions, Style.percentage_color(GameManager.munitions))

	# ── JUMP button — sits between resource bars and resupply panel, row 1 of
	# the 790..946 column (RETREAT takes row 2). Active (accent) when the carrier
	# is parked on a travel jump point and there's enough fuel; otherwise dim
	# with a "MOVE TO JUMP POINT" / "LOW FUEL" hint. Mirrors RETREAT chrome.
	var jump_neighbor := tv._carrier_on_travel_jp()
	var low_fuel := GameManager.fuel < Balance.JUMP_FUEL_COST
	var can_jump := jump_neighbor >= 0 and not low_fuel and tv._can_navigate()
	tv.ui.btn_jump = Rect2(790, 2, 156, 19)
	if can_jump:
		_draw_button_state(font, tv.ui.btn_jump, "[ JUMP > ]  -10% FUEL",
			tv.ui.jump_hover, true)
	else:
		var jp_hint: String = "LOW FUEL" if (jump_neighbor >= 0 and low_fuel) \
			else "MOVE TO JUMP POINT"
		if tv._mp_skirmish():
			jp_hint = "SKIRMISH — ONE MAP"
		_draw_button_disabled(font, tv.ui.btn_jump, "JUMP", jp_hint)

	# (RETREAT button removed — abandoning a mission is now just jumping out via
	# a normal travel jump point; see _begin_jump.)

	# ── CALL RESUPPLY panel (right cluster, spans both rows) ──────────────
	# Three states by colour: ready (accent) · in-transit (warn) · gated
	# (danger). Left accent stripe shared with the chip language; secondary
	# line carries the "one call · adjacent friendly sector" rule.
	var can_resupply := tv._can_call_resupply()
	tv.ui.btn_resupply = Rect2(960, 0, 320, 44)
	var local_run: Dictionary = tv._logistics._resupply_run(GameManager.local_peer_id)
	var in_transit := not local_run.is_empty() and not bool(local_run["done"])
	var rb_bg: Color
	var rb_bdr: Color
	var rb_txt: Color
	if can_resupply:
		rb_bg = Color(0.05, 0.14, 0.09) if tv.ui.resupply_hover else Style.C_PANEL_HI
		rb_bdr = Style.C_ACCENT
		rb_txt = Style.C_ACCENT
	elif in_transit:
		rb_bg = Color(0.10, 0.08, 0.02)
		rb_bdr = Style.C_WARN
		rb_txt = Style.C_WARN
	else:
		rb_bg = Color(0.071, 0.027, 0.027)
		rb_bdr = Color(0.55, 0.18, 0.18)
		rb_txt = Style.C_DANGER
	tv.draw_rect(tv.ui.btn_resupply, rb_bg)
	tv.draw_rect(tv.ui.btn_resupply, Color(rb_bdr.r, rb_bdr.g, rb_bdr.b, 0.55), false, 1.0)
	# Left edge accent stripe (3px, chip-language)
	tv.draw_rect(Rect2(tv.ui.btn_resupply.position.x, 0, 3.0, 44.0), rb_bdr)
	# Bracket-style primary label, centred on row 1
	var rb_label := "[ RESUPPLY > ]" if can_resupply \
		else ("[ IN TRANSIT ]" if in_transit else "[ NO SUPPLY ROUTE ]")
	var rb_label_w := font.get_string_size(rb_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
	tv.draw_string(font, Vector2(tv.ui.btn_resupply.position.x + (320 - rb_label_w) * 0.5, 24),
		rb_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, rb_txt)
	# Secondary rule line
	var rb_sub := "ONE CALL · ADJACENT FRIENDLY SECTOR" if can_resupply \
		else ("INBOUND" if in_transit else "NO ADJACENT FRIENDLY SECTOR")
	var rb_sub_w := font.get_string_size(rb_sub,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	tv.draw_string(font, Vector2(tv.ui.btn_resupply.position.x + (320 - rb_sub_w) * 0.5, 38),
		rb_sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_DIM)

	# Resupply notification
	if tv._feedback.resupply_msg_ttl > 0.0:
		var alpha := clampf(tv._feedback.resupply_msg_ttl, 0.0, 1.0)
		var msg_col := Style.C_TRANSPORT if tv._feedback.resupply_msg.begins_with("RESUPPLY") \
			else Style.C_DANGER
		var rm_w := font.get_string_size(tv._feedback.resupply_msg,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		tv.draw_string(font, Vector2(640.0 - rm_w * 0.5, 66),
			tv._feedback.resupply_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
			Color(msg_col.r, msg_col.g, msg_col.b, alpha))

	# CARRIER_STRIKE — jump-out countdown chip. Sits just below the top-bar
	# while the primary enemy carrier is charging its hyperspace drive. Uses
	# C_PRIMARY (orange) to read against the radar palette and match the
	# "primary target" theme. Shows seconds remaining, ticking each frame.
	if tv._mission != null \
			and tv._mission.mission_type == MissionData.MissionType.CARRIER_STRIKE \
			and tv._primary_id in units:
		var pcar2: TV.TUnit = units[tv._primary_id] as TV.TUnit
		if pcar2.jump_out_threshold_triggered and pcar2.jump_out_until > 0.0:
			var remaining_s: float = maxf(0.0, pcar2.jump_out_until - tv._mission_time)
			var chip_msg := "ENEMY CARRIER JUMPING — %ds" % int(ceil(remaining_s))
			var chip_size := font.get_string_size(chip_msg,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 13)
			var chip_w := chip_size.x + 36.0
			var chip_x := 640.0 - chip_w * 0.5
			var pulse_a := 0.78 + absf(sin(tv._pulse * 2.4)) * 0.20
			tv.draw_rect(Rect2(chip_x, 50, chip_w, 22),
				Color(0.10, 0.06, 0.02, 0.85))
			tv.draw_rect(Rect2(chip_x, 50, chip_w, 22),
				Color(Style.C_PRIMARY.r, Style.C_PRIMARY.g, Style.C_PRIMARY.b, pulse_a), false, 1.4)
			# 3px left accent stripe (chip language)
			tv.draw_rect(Rect2(chip_x, 50, 3.0, 22),
				Color(Style.C_PRIMARY.r, Style.C_PRIMARY.g, Style.C_PRIMARY.b, pulse_a))
			tv.draw_string(font, Vector2(chip_x + 18, 66),
				chip_msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 13,
				Color(Style.C_PRIMARY.r, Style.C_PRIMARY.g, Style.C_PRIMARY.b, pulse_a))

	# General notification (wave incoming, stealth encounter, etc.) — §11 chip:
	# warn-tinted chrome slab with left accent stripe, routed through the shared
	# chip primitive so it matches the war-tick stack.
	if tv._feedback.notif_ttl > 0.0:
		var n_alpha := clampf(tv._feedback.notif_ttl, 0.0, 1.0)
		tv._feedback._draw_chip(font, Vector2(640.0, 76.0), tv._feedback.notif_msg, Style.C_WARN, n_alpha, 12)

	# War-tick feedback chips (Part 10) — flips/advance stacked below the bar.
	tv._feedback._draw_wartick_chips(font)

	# RECON — three node bars below top bar (only during RECON missions).
	# Hidden nodes draw a faint dashed placeholder slot rather than a progress
	# bar — the player can see the slot exists ("3 nodes total") but has no
	# position cue until the node is surfaced.
	if not tv._scan_nodes.is_empty():
		var nd := tv._missions._nodes_done()
		var total: int = tv._scan_nodes.size()
		tv.draw_string(font, Vector2(8, 62), "NODES %d/%d" % [nd, total],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)
		var bx := 70
		for i in total:
			var node: Dictionary = tv._scan_nodes[i]
			if not bool(node.get("revealed", false)):
				tv.draw_rect(Rect2(bx + i * 36, 52, 32, 8),
					Color(Style.C_DIM.r, Style.C_DIM.g, Style.C_DIM.b, 0.35), false, 1.0)
				tv.draw_string(font, Vector2(bx + i * 36 + 12, 60),
					"?", HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)
				continue
			var pct: float = node["progress"] / Balance.SCAN_NODE_DURATION
			var col: Color = Style.C_ACCENT if node["done"] else Style.C_ACCENT
			_draw_hull_bar(bx + i * 36, 52, 32, 8, pct, col)
		if tv._scan_done:
			tv.draw_string(font, Vector2(bx + total * 36 + 4, 62), "DONE",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_ACCENT)

	# DEFEND — wave counter + depot status below top bar
	if not tv._wave_data.is_empty():
		var w_txt := "WAVE %d/%d" % [mini(tv._wave_num, tv._wave_data.size()), tv._wave_data.size()]
		tv.draw_string(font, Vector2(8, 62), w_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 10,
			Style.C_WARN if not tv._all_waves_spawned else Style.C_DIM)
		if tv._depot_initial_count > 0:
			var lost := tv._missions._depots_lost()
			var alive := tv._depot_initial_count - lost
			var d_txt := "DEPOTS %d/%d" % [alive, tv._depot_initial_count]
			var d_col: Color = Style.C_ACCENT
			if lost > tv._depot_initial_count / 2:
				d_col = Style.C_DANGER
			elif lost > 0:
				d_col = Style.C_WARN
			tv.draw_string(font, Vector2(80, 62), d_txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, d_col)
		if tv._command_target_id != -1:
			tv.draw_string(font, Vector2(170, 62), "CMD CRUISER",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DANGER)

	# ── Wings panel (persistent top-left) ────────────────────────────────
	_draw_hangar_panel(font)

	# ── §16 Order rosette ─────────────────────────────────────────────────
	if tv.ui.rosette_open and tv.ui.rosette_wing_id in units:
		_draw_rosette(font, units[tv.ui.rosette_wing_id] as TV.TUnit)

	# ── PAUSED indicator ── small chip above the bottom bar; no screen dim
	if tv._paused:
		var letters := ["—", " ", "P", "A", "U", "S", "E", "D", " ", "—"]
		var step := 9.0
		var lbl_w := step * float(letters.size() - 1) + 8.0
		var lbl_x := 640.0 - lbl_w * 0.5
		var chip_y := 624.0
		tv.draw_rect(Rect2(lbl_x - 12, chip_y, lbl_w + 24, 20),
			Color(0.03, 0.06, 0.04, 0.85))
		tv.draw_rect(Rect2(lbl_x - 12, chip_y, lbl_w + 24, 20),
			Style.C_ACCENT, false, 1.0)
		for i in letters.size():
			tv.draw_string(font, Vector2(lbl_x + float(i) * step, chip_y + 14),
				letters[i], HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_ACCENT)

	# ── §11 status readouts: SECTOR (BL) · MISSION TIMER (BR) ─────────────
	# Drawn above the wing-order panel band so they remain visible.
	_draw_engagement_readouts(font)

	# ── Wing order panel (bottom, shown when wing selected) ───────────────
	tv.ui.order_btn_rects.clear()
	tv.ui.btn_launch_wing = Rect2()
	if tv.ui.selected_id in units:
		var su: TV.TUnit = units[tv.ui.selected_id]
		if su.is_wing and not su.docked:
			_draw_wing_panel(su, font)
		elif su.is_wing and su.docked:
			_draw_docked_wing_panel(su, font)

	# ── Mission state overlay ─────────────────────────────────────────────
	# Only the brief success/failure flash before the debrief overlay opens —
	# "resolved" (post-debrief, player back in the live sector) shows nothing.
	# Colour is the LOCAL side's result (_end_local_won); _mission_state is the
	# mission owner's, which in PvP is the other side half the time.
	if tv._mission_state == "success" or tv._mission_state == "failure":
		var bg_col := Color(0.0, 0.28, 0.10, 0.82) if tv._end_local_won \
			else Color(0.28, 0.0, 0.0, 0.82)
		tv.draw_rect(Rect2(340, 290, 600, 80), bg_col)
		tv.draw_rect(Rect2(340, 290, 600, 80), Style.C_HUD_BDR, false, 1.5)
		var oc := Style.C_ACCENT if tv._end_local_won else Style.C_DANGER
		var el_w := font.get_string_size(tv._end_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 18).x
		tv.draw_string(font, Vector2(640.0 - el_w * 0.5, 340),
			tv._end_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 18, oc)

	# ── Enemy inspect tooltip ───────────────────────────────────────────
	if tv.ui.inspect_id in units:
		_draw_inspect_tooltip(units[tv.ui.inspect_id] as TV.TUnit, font)

	# ── Multiplayer roster / net status (Agent #8) ────────────────────────
	# Drawn before the minimap so the panel's lower edge can run right up to it.
	if tv._mp_active():
		_draw_mp_panel(font)

	# ── Minimap ───────────────────────────────────────────────────────────
	tv._profiler.begin("draw_minimap")
	_draw_minimap(font)
	tv._profiler.finish("draw_minimap")

	# ── Overlay scrim (Part 10) ───────────────────────────────────────────
	# Dims the world + HUD behind an open overlay. The hosted overlay node lives
	# on a child CanvasLayer (layer 50) and draws its opaque UI above this scrim.
	if tv._overlay_active():
		tv.draw_rect(Rect2(0, 0, 1280, 720),
			Color(Style.C_BG.r, Style.C_BG.g, Style.C_BG.b, 0.82))


func _draw_mp_panel(font: Font) -> void:
	var local_team: int = tv._local_team
	var nm = NetManager
	var roster: Array = nm.players
	# Header + one row per player + a team divider per side.
	var h: float = 22.0 + float(roster.size()) * Style.MP_ROW_H + 14.0
	tv.draw_rect(Rect2(Style.MP_PANEL_X, Style.MP_PANEL_Y, Style.MP_PANEL_W, h), Style.C_HUD_BG)
	tv.draw_rect(Rect2(Style.MP_PANEL_X, Style.MP_PANEL_Y, Style.MP_PANEL_W, h), Style.C_HUD_BDR, false, 1.0)

	var mode_label: String = String(nm.match_mode).to_upper()
	if nm.is_coop():
		mode_label += " · " + ["RECRUIT", "VETERAN", "ELITE"][tv._factions._coop_difficulty()]
	tv.draw_string(font, Vector2(Style.MP_PANEL_X + 8, Style.MP_PANEL_Y + 15), mode_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_ACCENT)
	var tick_label := "T %d" % (tv._lockstep.confirmed_tick if tv._lockstep != null else tv._sim_tick)
	var tw := font.get_string_size(tick_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
	tv.draw_string(font, Vector2(Style.MP_PANEL_X + Style.MP_PANEL_W - 8 - tw, Style.MP_PANEL_Y + 15),
		tick_label, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DIM)

	# Live-craft counts for EVERY player in one pass over _units. Drawing them
	# per row meant walking all units once per player — O(players x units) every
	# frame, which at 4v4 is 8 x 168 for a number that fits in one sweep.
	var live_by_peer: Dictionary = {}
	for u: TV.TUnit in tv._units.values():
		if u.is_wing and not u.ai_controlled and u.hull > 0.0:
			live_by_peer[u.owner_peer_id] = int(live_by_peer.get(u.owner_peer_id, 0)) + 1
	# ENet's connected-peer list is the same for every row; fetch it once rather
	# than letting each row rebuild the array.
	var connected: Array = tv.multiplayer.get_peers() if nm.is_active() else []

	# Players, grouped by side with the local player's side first so your own
	# team reads top-down without hunting for it.
	var y: float = Style.MP_PANEL_Y + 26.0
	for side in [local_team, 1 - local_team]:
		for entry in roster:
			if int(entry["team"]) != side:
				continue
			_draw_mp_player_row(font, entry, y,
				int(live_by_peer.get(int(entry["peer_id"]), 0)), connected)
			y += Style.MP_ROW_H

	_draw_net_status(font, Style.MP_PANEL_Y + h + 6.0)


func _draw_mp_player_row(font: Font, entry: Dictionary, y: float,
		live: int, connected: Array) -> void:
	var pid := int(entry["peer_id"])
	var side := int(entry["team"])
	var is_me: bool = pid == GameManager.local_peer_id
	var carrier: TV.TUnit = tv._units.get(tv._carrier_ids.get(pid, -1)) as TV.TUnit
	var dead: bool = carrier == null or carrier.hull <= 0.0

	# Side stripe — the same three-way read the blips use, so the panel and the
	# map agree at a glance.
	var stripe: Color = Style.C_ENEMY
	if side == tv._local_team:
		stripe = Style.C_FRIENDLY if is_me else Style.C_ALLY
	tv.draw_rect(Rect2(Style.MP_PANEL_X + 4, y, 3, Style.MP_ROW_H - 6), stripe)

	# Faction tag, then the name. The tag stays dim: colour means side (the
	# stripe), never faction (specs/factions.md §2).
	var fac_tag: String = NetManager.entry_faction_tag(entry)
	tv.draw_string(font, Vector2(Style.MP_PANEL_X + 13, y + 10), fac_tag,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_DIM)
	var name_x: float = Style.MP_PANEL_X + 19.0 \
		+ font.get_string_size(fac_tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	var name_col: Color = Style.C_DIM if dead else Style.C_TEXT
	var pname: String = String(entry["name"])
	if is_me:
		pname += "  (YOU)"
	tv.draw_string(font, Vector2(name_x, y + 10), pname,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, name_col)

	if dead:
		tv.draw_string(font, Vector2(Style.MP_PANEL_X + Style.MP_PANEL_W - 52, y + 10),
			"DESTROYED", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_DANGER)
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
	tv.draw_string(font, Vector2(Style.MP_PANEL_X + Style.MP_PANEL_W - 8 - cw, y + 10),
		cnt, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_DIM)

	# Micro resource strip: hull (from the live TUnit — the authoritative sim
	# value) plus that player's own fuel / ammo stores.
	var ps: PlayerState = GameManager.player(pid)
	var fuel: float = GameManager.fuel if is_me else ps.fuel
	var ammo: float = GameManager.munitions if is_me else ps.munitions
	_draw_mp_microbar(Style.MP_PANEL_X + 13,  y + 15, 110.0, carrier.hull, Style.percentage_color(carrier.hull))
	_draw_mp_microbar(Style.MP_PANEL_X + 129, y + 15,  52.0, fuel, Style.C_DIM)
	_draw_mp_microbar(Style.MP_PANEL_X + 187, y + 15,  52.0, ammo, Style.C_DIM)


func _draw_mp_microbar(x: float, y: float, w: float, pct: float, col: Color) -> void:
	tv.draw_rect(Rect2(x, y, w, 4), Color(Style.C_HUD_BDR.r, Style.C_HUD_BDR.g, Style.C_HUD_BDR.b, 0.8))
	tv.draw_rect(Rect2(x, y, w * clampf(pct, 0.0, 1.0), 4), col)


# Why is the world frozen? A lockstep stall and a dropped peer both look like a
# hang; this is the line that distinguishes them. Connection loss is sticky —
# v1 has no reconnect (spec §8) — so it outranks the transient stall warning.
func _draw_net_status(font: Font, y: float) -> void:
	var msg := ""
	var col := Style.C_WARN
	if not tv._feedback.net_lost_msg.is_empty():
		msg = tv._feedback.net_lost_msg
		col = Style.C_DANGER
	elif tv._lockstep != null and tv._lockstep.active \
			and tv._feedback.lockstep_stall_frames >= tv._feedback.LOCKSTEP_STALL_FRAMES_WARN:
		msg = "WAITING FOR PLAYERS…"
	if msg.is_empty():
		return
	var w := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x + 16.0
	tv.draw_rect(Rect2(Style.MP_PANEL_X, y, w, 20), Style.C_HUD_BG)
	tv.draw_rect(Rect2(Style.MP_PANEL_X, y, 2, 20), col)
	tv.draw_string(font, Vector2(Style.MP_PANEL_X + 8, y + 14), msg,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)


func _draw_wing_panel(su: TV.TUnit, font: Font) -> void:
	var panel_h := 72.0
	var panel_y := 720.0 - panel_h
	tv.draw_rect(Rect2(0, panel_y, 1280, panel_h), Style.C_HUD_BG)
	tv.draw_line(Vector2(0, panel_y), Vector2(1280, panel_y), Style.C_HUD_BDR, 1.0)

	# Wing info
	var wdata: WingData = tv._wing_data_for(su)
	var wing_label := wdata.type_label() if wdata else su.unit_type
	var pilot_label := ("'%s' Sk%d" % [wdata.pilot.callsign, wdata.pilot.skill_level]) \
		if (wdata and wdata.pilot) else "NO PILOT"
	# §08 portrait at left edge
	if wdata and wdata.pilot:
		TV.PilotPortrait.draw(tv, Vector2(8, panel_y + 8), wdata.pilot, 0.75)
	tv.draw_string(font, Vector2(40, panel_y + 18), wing_label.to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Style.C_FRIENDLY)
	tv.draw_string(font, Vector2(40, panel_y + 34), pilot_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)
	_draw_hull_bar(8, panel_y + 42, 120, 8, su.hull, Style.percentage_color(su.hull))
	tv.draw_string(font, Vector2(8, panel_y + 60), "K:%d" % su.kills,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)

	# Ordnance readout
	_draw_ordnance_row(font, su, 136.0, panel_y + 8.0)
	if tv._wing_is_dry(su):
		tv.draw_string(font, Vector2(136.0, panel_y + 60), "WINCHESTER",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DANGER)

	# Order buttons
	var btn_w    := 100.0
	var btn_h    := 52.0
	var btn_gap  := 4.0
	var total_w  := (btn_w + btn_gap) * 6.0 - btn_gap
	var start_x  := (1280.0 - total_w) * 0.5

	for i in 6:
		var bx := start_x + i * (btn_w + btn_gap)
		var br := Rect2(bx, panel_y + 8, btn_w, btn_h)
		tv.ui.order_btn_rects.append(br)

		var is_current := su.order == i
		var is_hover   := tv.ui.order_btn_hover == i
		# BUTTON-STATE recipe — current order = active (C_PANEL_HI + stripe +
		# 1.5px border). Label colour: accent when current/hover, C_TEXT when idle.
		# (The helper draws the label once in the passed tint — no re-stamp.)
		var lbl: String = TV.ORDER_LABELS[i]
		var lcol: Color = Style.C_ACCENT if (is_current or is_hover) else Style.C_TEXT
		_draw_button_state(font, br, lbl, is_hover, is_current, 11, lcol)
		# Keyboard shortcut hint, top-right.
		tv.draw_string(font, Vector2(bx + btn_w - 14, panel_y + 18),
			str(i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DIM)


# Ordnance row drawn inside the wing panel for the selected wing.
func _draw_ordnance_row(font: Font, wing: TV.TUnit, x: float, y: float) -> void:
	if wing.max_missiles == 0 and wing.max_ammo == 0 and wing.max_torpedoes == 0:
		return   # shuttle / no weapons
	const BAR_W := 52.0
	const BAR_H := 7.0
	const GAP   := 6.0
	var cx := x
	if wing.max_missiles > 0:
		var pct := float(wing.missiles) / float(wing.max_missiles)
		tv.draw_string(font, Vector2(cx, y + 11), "MSL", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_DIM)
		_draw_hull_bar(cx, y + 14, BAR_W, BAR_H, pct,
			Style.C_DANGER if wing.missiles == 0 else Style.C_ACCENT)
		tv.draw_string(font, Vector2(cx, y + 30), "%d" % wing.missiles,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
			Style.C_DANGER if wing.missiles == 0 else Style.C_DIM)
		cx += BAR_W + GAP
	if wing.max_torpedoes > 0:
		var pct := float(wing.torpedoes) / float(wing.max_torpedoes)
		tv.draw_string(font, Vector2(cx, y + 11), "TORP", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_DIM)
		_draw_hull_bar(cx, y + 14, BAR_W, BAR_H, pct,
			Style.C_DANGER if wing.torpedoes == 0 else Style.C_PRIMARY)
		tv.draw_string(font, Vector2(cx, y + 30), "%d" % wing.torpedoes,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
			Style.C_DANGER if wing.torpedoes == 0 else Style.C_DIM)
		cx += BAR_W + GAP
	if wing.max_ammo > 0:
		var pct := float(wing.ammo) / float(wing.max_ammo)
		tv.draw_string(font, Vector2(cx, y + 11), "AMMO", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_DIM)
		_draw_hull_bar(cx, y + 14, BAR_W, BAR_H, pct,
			Style.C_DANGER if wing.ammo == 0 else Style.C_WARN)
		tv.draw_string(font, Vector2(cx, y + 30), "%d" % wing.ammo,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8,
			Style.C_DANGER if wing.ammo == 0 else Style.C_DIM)

	# Signature ability charge readout — info-class, C_INTEL. Sits to the right
	# of the ordnance bars (UI.html board 1 §5), clear of the WINCHESTER row.
	var ability := _ability_readout(wing)
	if ability != "":
		var ax := maxf(cx + BAR_W + GAP * 2.0, x + 64.0)
		tv.draw_string(font, Vector2(ax, y + 24), ability,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Style.C_INTEL)


# Signature-ability status string for the selected wing (e.g. "PING 1 [P]",
# "DIVE ACTIVE [B]"). Empty for airframes without a tracked signature.
func _ability_readout(unit: TV.TUnit) -> String:
	var mission_time: float = tv._mission_time
	match unit.unit_type:
		"SCOUT":
			return "PING %d [P]" % unit.ping_charges
		"HEAVY_FIGHTER":
			return "DIVE ACTIVE [B]" if unit.speed_mul > 1.0 \
				else "DIVE %d [B]" % unit.dive_charges
		"BOMBER":
			return "SALVO %d [T]" % unit.salvo_charges
		"GUNSHIP":
			return "FLAK %d [F]" % unit.flak_charges
		"RECON":
			return "CLOAK ACTIVE [C]" if unit.cloak_until > mission_time \
				else "CLOAK %d [C]" % unit.cloak_charges
		"FRIGATE":
			return "SURGE ACTIVE [G]" if unit.surge_until > mission_time \
				else "SURGE %d [G]" % unit.surge_charges
		"DESTROYER":
			return "SALVO %d [L]" % unit.salvo_charges
		"CRUISER":
			return "SIEGE ACTIVE [Y]" if unit.siege_until > mission_time \
				else "SIEGE %d [Y]" % unit.siege_charges
	return ""


# Persistent left panel — always shows all wings with HP and status.
func _draw_hangar_panel(font: Font) -> void:
	var units: Dictionary = tv._units
	# Roster panel per SPRITES.md §7: 200×32 rows — sprite cell, bay-code +
	# type ident, hp pill, order/status code on the right. The carrier sits at
	# the top of the panel as its own selectable row.
	tv.ui.hangar_row_rects.clear()
	# Multi-craft wings have N TUnits sharing wing_idx; the panel shows one row
	# per wing_idx, anchored on the leader. Pick the leader (or promoted
	# survivor) for each wing_idx.
	var seen_wing_idx: Dictionary = {}
	var all_wings: Array = []
	for unit: TV.TUnit in units.values():
		if not (unit.is_wing and tv._is_local_unit(unit) and unit.hull > 0.0):
			continue
		if seen_wing_idx.has(unit.wing_idx):
			continue
		seen_wing_idx[unit.wing_idx] = true
		var lead: TV.TUnit = tv._wing_leader(unit.wing_idx, 0)
		all_wings.append(lead if lead != null else unit)
	all_wings.sort_custom(func(a: TV.TUnit, b: TV.TUnit) -> bool: return a.wing_idx < b.wing_idx)

	var carrier: TV.TUnit = units[tv._carrier_id] if tv._carrier_id in units else null
	var row_count := all_wings.size() + (1 if carrier != null else 0)
	if row_count == 0:
		return

	const ROW_H   := 40.0
	const ROW_GAP := 4.0
	const PANEL_W := 232.0
	const HDR_H   := 20.0
	const PAD     := 6.0
	var panel_h   := HDR_H + PAD + row_count * (ROW_H + ROW_GAP)
	var px        := 0.0
	var py        := 44.0   # below top status bar

	# Frame
	tv.draw_rect(Rect2(px, py, PANEL_W, panel_h), Style.C_HUD_BG)
	tv.draw_line(Vector2(px + PANEL_W, py), Vector2(px + PANEL_W, py + panel_h),
		Style.C_HUD_BDR, 1.0)

	# Header band — filled C_PANEL_HI + 3px accent left stripe + accent label.
	tv.draw_rect(Rect2(px, py, PANEL_W, HDR_H), Style.C_PANEL_HI)
	tv.draw_rect(Rect2(px, py, 3.0, HDR_H), Style.C_ACCENT)
	tv.draw_string(font, Vector2(px + 10.0, py + 14.0),
		"WINGS · %d" % all_wings.size(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_ACCENT)

	var ry := py + HDR_H + PAD

	# Carrier row (always at top) — two-line cell, flying-state rail.
	if carrier != null:
		var crow := Rect2(px, ry, PANEL_W, ROW_H)
		tv.ui.hangar_row_rects[carrier.id] = crow
		var c_sel := carrier.id == tv.ui.selected_id
		var c_hov := carrier.id == tv.ui.hangar_hover_id
		_draw_wing_cell_frame(crow, c_sel, c_hov, true)   # carrier always "flying"
		# Carrier icon — small square+cross (matches enemy_carrier convention)
		var c_center := Vector2(px + 22.0, ry + 20.0)
		tv.draw_rect(Rect2(c_center.x - 7.0, c_center.y - 5.0, 14.0, 10.0),
			Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, 0.18))
		tv.draw_rect(Rect2(c_center.x - 7.0, c_center.y - 5.0, 14.0, 10.0),
			Style.C_ACCENT, false, 1.2)
		tv.draw_line(c_center + Vector2(-9.0, 0.0), c_center + Vector2(9.0, 0.0),
			Style.C_ACCENT, 0.9)
		# Line 1 — bay code + type
		tv.draw_string(font, Vector2(px + 40.0, ry + 14.0), "CV1",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_ACCENT)
		tv.draw_string(font, Vector2(px + 64.0, ry + 14.0), "CARRIER",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_TEXT)
		# Line 2 — hull bar + waypoint/hold status
		_draw_resbar_track(px + 40.0, ry + 24.0, 120, 7, carrier.hull,
			Style.percentage_color(carrier.hull))
		var wp_str: String = "WP%d" % carrier.waypoints.size() \
			if carrier.waypoints.size() > 0 else "HOLD"
		var wp_col := Style.C_ACCENT if carrier.waypoints.size() > 0 else Style.C_DIM
		var wp_w := font.get_string_size(wp_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
		tv.draw_string(font, Vector2(px + PANEL_W - 8.0 - wp_w, ry + 14.0), wp_str,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, wp_col)
		ry += ROW_H + ROW_GAP

	for unit: TV.TUnit in all_wings:
		var row := Rect2(px, ry, PANEL_W, ROW_H)
		tv.ui.hangar_row_rects[unit.id] = row
		var is_sel := unit.id == tv.ui.selected_id
		var is_hov := unit.id == tv.ui.hangar_hover_id
		_draw_wing_cell_frame(row, is_sel, is_hov, not unit.docked)

		# Sprite cell — wing blip drawn nose-up (facing = -PI/2)
		var sprite_center := Vector2(px + 22.0, ry + 20.0)
		var sprite_col := Color(Style.C_DIM, 0.6) if unit.docked else Style.C_ACCENT
		TV.ShipVisuals.draw_icon(tv, unit.faction, unit.unit_type, 1, sprite_center,
			sprite_col, 26.0)

		# Bay code + type label (e.g. "B3 Fighter MkII")
		var wdata: WingData = tv._wing_data_for(unit)
		var bay_code := _bay_code(unit.unit_type, wdata.bay_index if wdata else unit.wing_idx)
		var type_label: String = wdata.type_label() if wdata else unit.unit_type.capitalize()
		var mk_label := _mk_suffix(wdata.model_variant if wdata else 0)

		var ident_x := px + 40.0
		# Line 1 — bay code (accent) + type + Mk (text/dim)
		tv.draw_string(font, Vector2(ident_x, ry + 14.0), bay_code,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_ACCENT)
		var name_col := Style.C_DIM if unit.docked else Style.C_TEXT
		tv.draw_string(font, Vector2(ident_x + 24.0, ry + 14.0),
			"%s %s" % [type_label, mk_label],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, name_col)

		# Live craft count badge — line 1 right, colour by completeness.
		var live_count: int = tv._wing_craft(unit.wing_idx, 0).size()
		var max_count: int = wdata.max_craft if wdata else maxi(live_count, 1)
		if max_count > 1:
			var count_str := "%d/%d" % [live_count, max_count]
			var count_col: Color = Style.C_TEXT if live_count == max_count \
				else (Style.C_WARN if live_count > 0 else Style.C_DANGER)
			var cw := font.get_string_size(count_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			tv.draw_string(font, Vector2(px + PANEL_W - 8.0 - cw, ry + 14.0), count_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, count_col)

		# Line 2 — HP bar + order/dock/pilot status.
		var mean_hull: float = tv._wing_flights._wing_mean_hull(unit.wing_idx, 0) if max_count > 1 else unit.hull
		_draw_resbar_track(ident_x, ry + 24.0, 120, 7, mean_hull, Style.percentage_color(mean_hull))

		var status_str: String
		var status_col: Color
		if tv._wing_is_dry(unit) and not unit.docked:
			status_str = "WINCHESTER"
			status_col = Style.C_DANGER
		elif unit.docked:
			# A wing relaunches as a group: status must track the SLOWEST craft
			# (max dock_timer) and only read READY when every craft is ready —
			# not the leader's own timer (which can finish first on a damaged wing).
			var hwd: WingData = tv._wing_data_for(unit)
			var hmulti: bool = hwd != null and hwd.max_craft > 1
			var hready: bool = tv._wing_all_ready_to_launch(unit.wing_idx, unit.team) if hmulti \
				else unit.dock_timer <= 0.0
			if hready:
				status_str = "READY"
				status_col = Style.C_ACCENT
			else:
				var hleft: float = tv._wing_max_dock_timer(unit.wing_idx, 0) if hmulti \
					else unit.dock_timer
				status_str = "REARM %ds" % maxi(1, int(ceil(hleft)))
				status_col = Style.C_WARN
		else:
			status_str = _order_code(unit.order)
			status_col = _order_code_col(unit.order)
		var sw := font.get_string_size(status_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 9).x
		tv.draw_string(font, Vector2(px + PANEL_W - 8.0 - sw, ry + 14.0), status_str,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 9, status_col)

		ry += ROW_H + ROW_GAP


# Wings-panel cell chrome: fill tier + 6px left state rail (accent flying /
# dim docked) + selected = C_PANEL_HI fill + 1.5px accent border. Hover lifts
# the fill toward the faint-green button-hover tone.
func _draw_wing_cell_frame(row: Rect2, selected: bool, hover: bool,
		flying: bool) -> void:
	var bg: Color
	if selected:
		bg = Style.C_PANEL_HI
	elif hover:
		bg = Color(0.05, 0.14, 0.09)
	else:
		bg = Style.C_PANEL
	tv.draw_rect(row, bg)
	# Left state rail (6px)
	var rail_col: Color = Style.C_ACCENT if flying else Style.C_DIM
	tv.draw_rect(Rect2(row.position.x, row.position.y, 6.0, row.size.y), rail_col)
	if selected:
		tv.draw_rect(row, Style.C_ACCENT, false, 1.5)
	else:
		tv.draw_rect(row, Style.C_HUD_BDR, false, 1.0)


# Bay letter derived from wing class — A scouts, B fighters, C bombers, etc.
func _bay_code(wtype: String, bay_index: int) -> String:
	var letter := "W"
	match wtype:
		"SCOUT", "RECON":          letter = "A"
		"FIGHTER", "HEAVY_FIGHTER": letter = "B"
		"BOMBER", "GUNSHIP":       letter = "C"
		"SHUTTLE":                 letter = "S"
		"FRIGATE", "DESTROYER", "CRUISER": letter = "E"
	return "%s%d" % [letter, bay_index + 1]


func _mk_suffix(model_variant: int) -> String:
	match model_variant:
		0: return "MkIII"   # current generation
		1: return "MkII"    # outdated
		2: return "MkI"     # obsolete
	return ""


func _order_code(order: int) -> String:
	match order:
		TV.WingOrder.ESCORT:    return "ESC"
		TV.WingOrder.ATTACK:    return "ATK"
		TV.WingOrder.STRIKE:    return "STRK"
		TV.WingOrder.PATROL:    return "PTL"
		TV.WingOrder.RECALL:    return "RCL"
		TV.WingOrder.RECON:     return "REC"
		TV.WingOrder.WAYPOINT:  return "WPT"
	return "---"


func _order_code_col(order: int) -> Color:
	match order:
		TV.WingOrder.STRIKE, TV.WingOrder.ATTACK: return Style.C_WARN
		TV.WingOrder.RECALL:                   return Style.C_TRANSPORT
		TV.WingOrder.RECON:                    return Style.C_ACCENT
	return Style.C_DIM


# Bottom bar shown when the selected wing is docked — wing info, HP, rearm timer, LAUNCH.
func _draw_docked_wing_panel(su: TV.TUnit, font: Font) -> void:
	var panel_h := 72.0
	var panel_y := 720.0 - panel_h
	tv.draw_rect(Rect2(0, panel_y, 1280, panel_h), Style.C_HUD_BG)
	tv.draw_line(Vector2(0, panel_y), Vector2(1280, panel_y), Style.C_HUD_BDR, 1.0)

	var wdata: WingData = tv._wing_data_for(su)
	var wing_label  := wdata.type_label() if wdata else su.unit_type
	var pilot_label := ("'%s' Sk%d" % [wdata.pilot.callsign, wdata.pilot.skill_level]) \
		if (wdata and wdata.pilot) else "NO PILOT"
	# §08 portrait at left edge
	if wdata and wdata.pilot:
		TV.PilotPortrait.draw(tv, Vector2(8, panel_y + 8), wdata.pilot, 0.75)
	tv.draw_string(font, Vector2(40, panel_y + 18), wing_label.to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Style.C_WARN)
	tv.draw_string(font, Vector2(40, panel_y + 34), pilot_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)
	_draw_hull_bar(8, panel_y + 42, 120, 8, su.hull, Style.percentage_color(su.hull))

	# Rearm section — right of info area. Multi-craft wings: every live craft
	# must be docked and rearmed before the LAUNCH button arms.
	var wd_max: int = wdata.max_craft if wdata else 1
	var ready: bool = tv._wing_all_ready_to_launch(su.wing_idx, 0) if wd_max > 1 \
		else su.dock_timer <= 0.0
	var rearm_left: float = tv._wing_max_dock_timer(su.wing_idx, 0) if wd_max > 1 \
		else su.dock_timer
	var rearm_total: float = tv._wing_flights._wing_max_dock_total(su.wing_idx, 0) if wd_max > 1 \
		else su.dock_total
	if ready:
		# LAUNCH — primary action: raised fill + pulsing accent border.
		tv.ui.btn_launch_wing = Rect2(440, panel_y + 10, 400, 50)
		var lbg  := Color(0.05, 0.14, 0.09) if tv.ui.launch_wing_hover else Style.C_PANEL_HI
		var lbdr_a: float = 0.65 + absf(sin(tv._pulse)) * 0.35
		tv.draw_rect(tv.ui.btn_launch_wing, lbg)
		tv.draw_rect(Rect2(tv.ui.btn_launch_wing.position.x, tv.ui.btn_launch_wing.position.y,
			3.0, tv.ui.btn_launch_wing.size.y), Style.C_ACCENT)
		tv.draw_rect(tv.ui.btn_launch_wing, Color(Style.C_ACCENT.r, Style.C_ACCENT.g, Style.C_ACCENT.b, lbdr_a), false, 1.5)
		var lbl := "[ LAUNCH ]"
		var lw := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x
		var lx  := 440.0 + (400.0 - lw) * 0.5
		tv.draw_string(font, Vector2(lx, panel_y + 41), lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Style.C_ACCENT)
	else:
		# Rearming — timer and progress bar, no clickable button
		tv.ui.btn_launch_wing = Rect2()
		var pct := 1.0 - (rearm_left / maxf(rearm_total, 0.001))
		tv.draw_rect(Rect2(440, panel_y + 10, 400, 50), Color(0.04, 0.06, 0.04))
		tv.draw_rect(Rect2(440, panel_y + 10, 400, 50), Style.C_HUD_BDR, false, 1.0)
		_draw_hull_bar(452, panel_y + 38, 376, 10, pct, Style.C_WARN)
		var secs := int(ceil(rearm_left))
		var rearm_lbl := "REARMING — %ds" % secs
		var rl_w := font.get_string_size(rearm_lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
		tv.draw_string(font, Vector2(640.0 - rl_w * 0.5, panel_y + 28), rearm_lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Style.C_WARN)


func _draw_inspect_tooltip(unit: TV.TUnit, font: Font) -> void:
	var mission_time: float = tv._mission_time
	var sp  := tv.w2s(unit.position)
	var tx  := clampf(sp.x + 14.0, 4.0, 1180.0)
	var ty  := clampf(sp.y - 54.0, 4.0, 660.0)
	var accent: Color = tv._side_color(unit)

	var type_lbl: String = tv._hull_label(unit)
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
	if unit.traits != null:   # HOOK inspect_lines (render only), under HULL
		var trait_lines: Array = unit.traits.inspect_lines(tv, unit)
		for k in trait_lines.size():
			lines.insert(2 + k, trait_lines[k])

	# Friendly-specific fields
	if tv._is_friendly_view(unit) and unit.is_wing:
		var order_lbl: String = "WAYPOINT" if unit.order == TV.WingOrder.WAYPOINT \
			else (TV.ORDER_LABELS[unit.order] if unit.order < TV.ORDER_LABELS.size() else "?")
		lines.append("ORDER  %s" % order_lbl)
		lines.append("KILLS  %d" % unit.kills)
		var wd: WingData = tv._wing_data_for(unit)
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
		if tv._wing_is_dry(unit):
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

	tv.draw_rect(Rect2(bx, by, bw, bh), Color(Style.C_PANEL.r, Style.C_PANEL.g, Style.C_PANEL.b, 0.94))
	tv.draw_rect(Rect2(bx, by, bw, bh), accent, false, 1.0)
	# Accent rule under the type header (board 2).
	var rule_y := by + lh + pad * 1.5
	tv.draw_line(Vector2(bx, rule_y), Vector2(bx + bw, rule_y), accent, 1.0)

	for i in lines.size():
		var line: String = lines[i]
		if i == 0:
			tv.draw_string(font, Vector2(bx + pad, by + pad + lh - 2.0),
				line, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, accent)
			continue
		# Aligned key/value columns: split a "KEY   VALUE" line on the first run
		# of >=2 spaces so the value right-aligns to the panel edge.
		var ly := by + pad + lh * (i + 1) - 2.0
		var sp_idx := line.find("  ")
		if sp_idx > 0:
			var key := line.substr(0, sp_idx).strip_edges(false, true)
			var val := line.substr(sp_idx).strip_edges(true, false)
			tv.draw_string(font, Vector2(bx + pad, ly), key,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)
			var vw := font.get_string_size(val, HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			tv.draw_string(font, Vector2(bx + bw - pad - vw, ly), val,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_TEXT)
		else:
			tv.draw_string(font, Vector2(bx + pad, ly), line,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_TEXT)

	tv.draw_circle(sp, 3.5, accent)


func _draw_hull_bar(x: float, y: float, w: float, h: float,
		pct: float, col: Color) -> void:
	tv.draw_rect(Rect2(x, y, w, h), Color(0.08, 0.12, 0.08))
	tv.draw_rect(Rect2(x, y, w * clampf(pct, 0.0, 1.0), h), col)
	tv.draw_rect(Rect2(x, y, w, h), Style.C_HUD_BDR, false, 0.8)


# Resbar per SPRITES.md §7: deep-bg track, 1 px grid border, color-coded fill.
func _draw_resbar_track(x: float, y: float, w: float, h: float,
		pct: float, col: Color) -> void:
	tv.draw_rect(Rect2(x, y, w, h), Color(0.02, 0.04, 0.03))
	tv.draw_rect(Rect2(x, y, w * clampf(pct, 0.0, 1.0), h), col)
	tv.draw_rect(Rect2(x, y, w, h), Style.C_HUD_BDR, false, 1.0)


# Full resbar row: [LABEL][120 × 8 track][pct%]
# Draw a context button (Part 6) — accent chrome when enabled (hover lightens
# the fill), dim chrome + disabled-hint label when not. Mirrors the JUMP/RETREAT
# button styling so the whole cluster reads uniformly.
func _draw_ctx_button(font: Font, rect: Rect2, label: String, hint: String,
		enabled: bool, hover: bool) -> void:
	# Disabled buttons keep their reason inline (the hint) so a gated action
	# reads "DOCK AT BASE" rather than just dimming. See UI.html § Components.
	if enabled:
		_draw_button_state(font, rect, label, hover, false)
	else:
		_draw_button_disabled(font, rect, label, hint)


# Shared BUTTON-STATE recipe (UI.html § Components):
#   idle   = C_PANEL fill + 1px C_HUD_BDR border
#   hover  = faint green fill + 1px C_ACCENT border
#   active = C_PANEL_HI fill + 3px C_ACCENT left stripe + 1.5px C_ACCENT border
# State is never signalled by alpha alone. `tint` recolours the active/idle
# accent (e.g. C_DANGER for RETREAT, C_PRIMARY) — defaults to C_ACCENT.
func _draw_button_state(font: Font, rect: Rect2, label: String,
		hover: bool, active: bool, size: int = 9,
		tint: Color = Style.C_ACCENT) -> void:
	var bg: Color
	var bdr: Color
	var bw: float
	if active:
		bg = Style.C_PANEL_HI
		bdr = tint
		bw = 1.5
	elif hover:
		bg = Color(0.05, 0.14, 0.09)
		bdr = tint
		bw = 1.0
	else:
		bg = Style.C_PANEL
		bdr = Style.C_HUD_BDR
		bw = 1.0
	tv.draw_rect(rect, bg)
	if active:
		tv.draw_rect(Rect2(rect.position.x, rect.position.y, 3.0, rect.size.y), tint)
	tv.draw_rect(rect, bdr, false, bw)
	var lbl_w := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	tv.draw_string(font, Vector2(rect.position.x + (rect.size.x - lbl_w) * 0.5,
		rect.position.y + rect.size.y * 0.5 + size * 0.35),
		label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, tint)


# Disabled button: darker fill + dim border + the reason hint in C_DIM, on a
# second line when the rect is tall enough to host one.
func _draw_button_disabled(font: Font, rect: Rect2, label: String,
		hint: String, size: int = 9) -> void:
	tv.draw_rect(rect, Color(0.024, 0.043, 0.063))
	tv.draw_rect(rect, Color(0.10, 0.16, 0.13), false, 1.0)
	if hint != "" and rect.size.y >= 26.0:
		var lw := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
		tv.draw_string(font, Vector2(rect.position.x + (rect.size.x - lw) * 0.5,
			rect.position.y + rect.size.y * 0.5 - 1.0),
			label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, Style.C_DIM)
		var hw := font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 7).x
		tv.draw_string(font, Vector2(rect.position.x + (rect.size.x - hw) * 0.5,
			rect.position.y + rect.size.y - 4.0),
			hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 7, Color(0.23, 0.31, 0.28))
	else:
		var lbl := hint if hint != "" else label
		var lbl_w := font.get_string_size(lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
		tv.draw_string(font, Vector2(rect.position.x + (rect.size.x - lbl_w) * 0.5,
			rect.position.y + rect.size.y * 0.5 + size * 0.35),
			lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, size, Style.C_DIM)


func _draw_resbar(font: Font, x: float, y: float, label: String,
		pct: float, col: Color) -> void:
	# Compact resbar for the OPS cluster: [LABEL][60 × 8 track][pct%], ~120 px.
	tv.draw_string(font, Vector2(x, y + 8), label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DIM)
	var tx := x + 34.0
	_draw_resbar_track(tx, y + 1, 60, 8, pct, col)
	tv.draw_string(font, Vector2(tx + 64, y + 8),
		"%d%%" % int(round(pct * 100.0)),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_TEXT)


func _rosette_slice_angle(i: int) -> float:
	# Slice 0 sits at top (-π/2). Increases CW.
	return -PI * 0.5 + (float(i) / float(Style.ROSETTE_SLICES)) * TAU


func _rosette_slice_at(screen_pos: Vector2) -> int:
	var d: Vector2 = screen_pos - tv.ui.rosette_center
	var dist: float = d.length()
	if dist < Style.ROSETTE_R_IN or dist > Style.ROSETTE_R_OUT + 22.0:
		return -1
	var ang: float = atan2(d.y, d.x)
	# Snap angle into [-π/2, 3π/2] so slice 0 (top) is the first range
	var rel: float = fposmod(ang - (-PI * 0.5 - PI / float(Style.ROSETTE_SLICES)), TAU)
	return int(rel / (TAU / float(Style.ROSETTE_SLICES))) % Style.ROSETTE_SLICES


func _draw_rosette(font: Font, wing: TV.TUnit) -> void:
	var c := tv.ui.rosette_center
	# Backdrop dim ring + crosshairs (mirrors §16 grid)
	tv.draw_arc(c, Style.ROSETTE_R_OUT + 18.0, 0.0, TAU, 64,
		Color(0.14, 0.26, 0.20, 0.55), 0.6)
	tv.draw_line(c + Vector2(-Style.ROSETTE_R_OUT - 28.0, 0),
		c + Vector2(Style.ROSETTE_R_OUT + 28.0, 0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)
	tv.draw_line(c + Vector2(0, -Style.ROSETTE_R_OUT - 28.0),
		c + Vector2(0,  Style.ROSETTE_R_OUT + 28.0),
		Color(0.14, 0.26, 0.20, 0.5), 0.5)

	var step: float = TAU / float(Style.ROSETTE_SLICES)

	# Slice donut wedges
	for i in Style.ROSETTE_SLICES:
		var a0: float = _rosette_slice_angle(i) - step * 0.5
		var a1: float = _rosette_slice_angle(i) + step * 0.5
		var pts := PackedVector2Array()
		# Outer arc forward
		var n_arc := 10
		for k in range(n_arc + 1):
			var t: float = float(k) / float(n_arc)
			var ang: float = lerp(a0, a1, t)
			pts.append(c + Vector2(cos(ang), sin(ang)) * Style.ROSETTE_R_OUT)
		# Inner arc back
		for k in range(n_arc + 1):
			var t: float = float(k) / float(n_arc)
			var ang: float = lerp(a1, a0, t)
			pts.append(c + Vector2(cos(ang), sin(ang)) * Style.ROSETTE_R_IN)
		var hi: bool = (i == tv.ui.rosette_hover)
		# Hover slice lifts toward C_SELECT (UI.html board 2); idle stays a
		# faint panel-green wedge.
		var fill: Color = Color(Style.C_SELECT.r, Style.C_SELECT.g, Style.C_SELECT.b, 0.28) if hi \
			else Color(0.06, 0.22, 0.12, 0.55)
		tv.draw_colored_polygon(pts, fill)
		pts.append(pts[0])
		tv.draw_polyline(pts, Style.C_SELECT if hi else Style.C_ACCENT, 1.4 if hi else 1.0)

		# Glyph at radial midpoint
		var mid_a: float = _rosette_slice_angle(i)
		var mid_r: float = (Style.ROSETTE_R_OUT + Style.ROSETTE_R_IN) * 0.5
		var gp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * mid_r
		_rosette_glyph(gp, i)

		# Outer label
		var lp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (Style.ROSETTE_R_OUT + 14.0)
		var lab: String = Style.ROSETTE_LABELS[i]
		var l_size := font.get_string_size(lab,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
		var l_col: Color = Style.C_SELECT if hi else Style.C_FRIENDLY
		tv.draw_string(font, lp - Vector2(l_size.x * 0.5, -3.5),
			lab, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, l_col)

		# Inner key digit
		var kp: Vector2 = c + Vector2(cos(mid_a), sin(mid_a)) * (Style.ROSETTE_R_IN + 12.0)
		tv.draw_string(font, kp + Vector2(-3, 4),
			"%d" % (i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_DIM)

	# Center hub: bay tag + class
	tv.draw_circle(c, Style.ROSETTE_R_IN, Color(0.04, 0.06, 0.10, 0.95))
	tv.draw_arc(c, Style.ROSETTE_R_IN, 0.0, TAU, 48, Style.C_ACCENT, 1.4)
	var bay_lbl := "B%d" % (wing.wing_idx + 1)
	var bay_size := font.get_string_size(bay_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
	tv.draw_string(font, c + Vector2(-bay_size.x * 0.5, -2),
		bay_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, Style.C_ACCENT)
	var cls_lbl: String = tv._hull_label(wing)
	var cls_size := font.get_string_size(cls_lbl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9)
	tv.draw_string(font, c + Vector2(-cls_size.x * 0.5, 12),
		cls_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_FRIENDLY)


func _rosette_glyph(p: Vector2, slice_idx: int) -> void:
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
			tv.draw_polyline(pts, Style.C_ACCENT, 1.2)
		1:   # ATTACK — solid triangle
			var pts := PackedVector2Array([
				p + Vector2( 0, -7),
				p + Vector2( 6,  5),
				p + Vector2(-6,  5),
			])
			tv.draw_colored_polygon(pts, Style.C_ACCENT)
		2:   # STRIKE — circle + crosshair line
			tv.draw_arc(p, 6.0, 0.0, TAU, 24, Style.C_ACCENT, 1.2)
			tv.draw_line(p + Vector2(0, -9), p + Vector2(0, 6), Style.C_ACCENT, 1.2)
		3:   # PATROL — dashed circle + center dot
			var seg := 12
			for k in seg:
				if k % 2 == 0:
					var a0: float = float(k) / float(seg) * TAU
					var a1: float = float(k + 1) / float(seg) * TAU
					tv.draw_line(
						p + Vector2(cos(a0), sin(a0)) * 6.0,
						p + Vector2(cos(a1), sin(a1)) * 6.0,
						Style.C_ACCENT, 1.0)
			tv.draw_circle(p, 1.4, Style.C_ACCENT)
		4:   # RECALL — chevron + downstroke
			tv.draw_line(p + Vector2(-6, -4), p + Vector2(0, 2), Style.C_ACCENT, 1.4)
			tv.draw_line(p + Vector2(0, 2), p + Vector2(6, -4), Style.C_ACCENT, 1.4)
			tv.draw_line(p + Vector2(0, 2), p + Vector2(0, 9), Style.C_ACCENT, 1.4)
		5:   # RECON — cross + center dot
			tv.draw_line(p + Vector2(0, -7), p + Vector2(0, 7), Style.C_ACCENT, 1.2)
			tv.draw_line(p + Vector2(-7, 0), p + Vector2(7, 0), Style.C_ACCENT, 1.2)
			tv.draw_circle(p, 1.4, Style.C_ACCENT)


func _draw_engagement_readouts(font: Font) -> void:
	# §11: bottom-left "SECTOR ID · NAME" / bottom-right "T+MM:SS · TICK NNNN".
	# Sits in the 12-px gap directly above the wing-order panel (y=648).
	const Y := 638.0
	# Sector readout (bottom-left)
	if tv._mission != null:
		var sector: SectorData = WarStateManager.sectors[tv._mission.target_sector_idx]
		var sector_label: String = "SECTOR %d-%s · %s" % [
			tv._mission.target_sector_idx,
			char(int("A".unicode_at(0)) + (tv._mission.target_sector_idx % 7)),
			sector.sector_name.to_upper(),
		]
		tv.draw_string(font, Vector2(20, Y), sector_label,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)
	# Mission timer (bottom-right)
	var mm: int = int(tv._mission_time / 60.0)
	var ss: int = int(tv._mission_time) % 60
	var tick: int = WarStateManager.war_tick_count
	var timer_label := "T+%02d:%02d · TICK %d" % [mm, ss, tick]
	var t_size := font.get_string_size(timer_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
	tv.draw_string(font, Vector2(1280.0 - 20.0 - t_size.x, Y), timer_label,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, Style.C_DIM)


func _draw_minimap(font: Font) -> void:
	tv.draw_rect(Rect2(Style.MM_X - 1, Style.MM_Y - 1, Style.MM_W + 2, Style.MM_H + 2), Style.C_HUD_BDR)
	tv.draw_rect(Rect2(Style.MM_X, Style.MM_Y, Style.MM_W, Style.MM_H), Style.C_HUD_BG)

	# Hazards beneath units
	for h in tv._hazards:
		var hc: Vector2 = h["center"]
		var hr: float   = h["radius"]
		var mx := Style.MM_X + (hc.x / TV.WORLD_W) * Style.MM_W
		var my := Style.MM_Y + (hc.y / TV.WORLD_H) * Style.MM_H
		var mr := (hr / TV.WORLD_W) * Style.MM_W
		if String(h["kind"]) == "nebula":
			tv.draw_circle(Vector2(mx, my), mr, Color(0.45, 0.78, 0.92, 0.18))
		else:
			tv.draw_circle(Vector2(mx, my), mr, Color(0.70, 0.58, 0.38, 0.30))
			tv.draw_arc(Vector2(mx, my), mr, 0.0, TAU, 16,
				Color(0.70, 0.58, 0.38, 0.65), 0.6)

	# Travel jump points — small ring tinted by destination control color.
	for jp in tv._travel_jps:
		var jpos: Vector2 = jp["pos"]
		var jx := Style.MM_X + (jpos.x / TV.WORLD_W) * Style.MM_W
		var jy := Style.MM_Y + (jpos.y / TV.WORLD_H) * Style.MM_H
		var jcol: Color = tv._sector_control_color(int(jp["neighbor_idx"]))
		tv.draw_arc(Vector2(jx, jy), 2.6, 0.0, TAU, 10,
			Color(jcol.r, jcol.g, jcol.b, 0.85), 0.8)

	for unit: TV.TUnit in tv._units.values():
		if unit.hull <= 0.0 or unit.docked:
			continue
		if tv._fog_hidden(unit):
			continue
		var mx := Style.MM_X + (unit.position.x / TV.WORLD_W) * Style.MM_W
		var my := Style.MM_Y + (unit.position.y / TV.WORLD_H) * Style.MM_H
		var col := tv._side_color(unit)
		if unit.is_primary_target:
			col = Style.C_PRIMARY
		var r := 3.0 if unit.is_carrier else (2.5 if not unit.is_wing else 1.8)
		tv.draw_circle(Vector2(mx, my), r, col)

	# Viewport rect on minimap. Top edge starts at y=44 to clear the 44 px top
	# bar; bottom stays at 648 to clear the 72 px docked-wing panel (720 - 72).
	var vt := tv.s2w(Vector2(0, 44))
	var vb := tv.s2w(Vector2(1280, 648))
	var vx  := Style.MM_X + (vt.x / TV.WORLD_W) * Style.MM_W
	var vy  := Style.MM_Y + (vt.y / TV.WORLD_H) * Style.MM_H
	var vw  := ((vb.x - vt.x) / TV.WORLD_W) * Style.MM_W
	var vh  := ((vb.y - vt.y) / TV.WORLD_H) * Style.MM_H
	tv.draw_rect(Rect2(vx, vy, vw, vh), Color(1, 1, 1, 0.18), false, 0.8)

	# Corner reticle — two 1px C_ACCENT L-brackets framing the instrument.
	var br_len := 10.0
	tv.draw_line(Vector2(Style.MM_X, Style.MM_Y + br_len), Vector2(Style.MM_X, Style.MM_Y), Style.C_ACCENT, 1.0)
	tv.draw_line(Vector2(Style.MM_X, Style.MM_Y), Vector2(Style.MM_X + br_len, Style.MM_Y), Style.C_ACCENT, 1.0)
	tv.draw_line(Vector2(Style.MM_X + Style.MM_W - br_len, Style.MM_Y + Style.MM_H),
		Vector2(Style.MM_X + Style.MM_W, Style.MM_Y + Style.MM_H), Style.C_ACCENT, 1.0)
	tv.draw_line(Vector2(Style.MM_X + Style.MM_W, Style.MM_Y + Style.MM_H),
		Vector2(Style.MM_X + Style.MM_W, Style.MM_Y + Style.MM_H - br_len), Style.C_ACCENT, 1.0)

	# MAP header tab — filled C_PANEL_HI patch top-left with accent label.
	tv.draw_rect(Rect2(Style.MM_X, Style.MM_Y, 40.0, 14.0), Style.C_PANEL_HI)
	tv.draw_string(font, Vector2(Style.MM_X + 6.0, Style.MM_Y + 11.0), "MAP",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 9, Style.C_ACCENT)
