extends RefCounted

# Mouse / keyboard input for TacticalView. Local state (camera, selection,
# hover) changes directly; anything that touches the sim goes through
# tv.submit_command().
#
# Helper owned by TacticalView; all state lives on the view (`tv`).

const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV


func _init(view: TV) -> void:
	tv = view


func handle_input(event: InputEvent) -> void:
	# Overlay capture (Part 10). While an overlay owns the screen, the hosted
	# child scene receives its own _input/_gui_input through the tree — we only
	# handle Esc (close) here and otherwise swallow all world input so selection,
	# camera, zoom and the rosette stay frozen behind the scrim.
	if tv._overlay_active():
		if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
			# The debrief is display-only: the mission was already cleared on the
			# sim tick it resolved (_resolve_mission), so every overlay closes
			# plainly.
			tv.close_overlay()
			tv.get_viewport().set_input_as_handled()
		return

	# Scroll zoom
	if event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				tv.cam_zoom = minf(TV.ZOOM_MAX, tv.cam_zoom * 1.12)
				tv.queue_redraw()
			MOUSE_BUTTON_WHEEL_DOWN:
				tv.cam_zoom = maxf(TV.ZOOM_MIN, tv.cam_zoom / 1.12)
				tv.queue_redraw()
			MOUSE_BUTTON_RIGHT:
				if event.pressed:
					var _hit := tv._unit_at_any_team(tv.s2w(event.position))
					if _hit != null and _hit.is_wing and tv._is_local_unit(_hit) \
							and not _hit.docked:
						# §16: open order rosette on the wing — normalise to leader
						var _lead: TV.TUnit = tv._resolve_to_leader(_hit)
						var _target_id: int = _lead.id if _lead != null else _hit.id
						tv._selected_id      = _target_id
						tv._rosette_open     = true
						tv._rosette_wing_id  = _target_id
						tv._rosette_center   = event.position
						tv._rosette_cursor   = event.position
						tv._rosette_hover    = -1
						tv.queue_redraw()
					elif _hit != null:
						tv._inspect_id = _hit.id if tv._inspect_id != _hit.id else -1
						tv.queue_redraw()
					elif not _try_delete_waypoint(event.position):
						tv._inspect_id = -1
						tv._drag_active       = true
						tv._drag_screen_start = event.position
						tv._drag_cam_start    = tv.cam_pos
				else:
					tv._drag_active = false
					if tv._rosette_open:
						# Release: issue highlighted order if any, then close.
						if tv._rosette_hover >= 0 \
								and tv._rosette_wing_id in tv._units \
								and tv._units[tv._rosette_wing_id].is_wing:
							tv.submit_command(TV.CommandDataScript.set_order(tv._rosette_wing_id, tv._rosette_hover))
						tv._rosette_open    = false
						tv._rosette_wing_id = -1
						tv._rosette_hover   = -1
						tv.queue_redraw()
			MOUSE_BUTTON_LEFT:
				if event.pressed:
					# Minimap click-to-pan takes precedence over selection /
					# waypoint clicks: a press inside the minimap rect starts a
					# pan-drag and consumes the event.
					if tv._minimap_rect().has_point(event.position):
						tv._minimap_dragging = true
						tv.cam_pos = tv._minimap_to_world(event.position)
						tv.queue_redraw()
						return
					_handle_left_click(event.position)
				else:
					tv._minimap_dragging = false

	if event is InputEventMouseMotion:
		if tv._minimap_dragging:
			tv.cam_pos = tv._minimap_to_world(event.position)
			tv.queue_redraw()
		elif tv._rosette_open:
			tv._rosette_cursor = event.position
			tv._rosette_hover  = tv._hud._rosette_slice_at(event.position)
			tv.queue_redraw()
		elif tv._drag_active:
			var delta: Vector2 = event.position - tv._drag_screen_start
			tv.cam_pos = tv._drag_cam_start - delta / tv.cam_zoom
			tv.queue_redraw()
		else:
			# Resupply button hover
			var prev_rs := tv._resupply_hover
			tv._resupply_hover = tv._btn_resupply.has_point(event.position)
			# Jump button hover
			var prev_jp := tv._jump_hover
			tv._jump_hover = tv._btn_jump.has_point(event.position)
			# Strategic button hover
			var prev_st := tv._strategic_hover
			tv._strategic_hover = tv._btn_strategic.has_point(event.position)
			# In-system jump chip hover (Agent #6)
			var prev_ts := tv._insysjump_hover
			tv._insysjump_hover = tv._btn_insysjump.has_point(event.position)
			# Shop / Drydock context-button hover (Part 6)
			var prev_sh := tv._shop_hover
			tv._shop_hover = tv._btn_shop.has_point(event.position)
			var prev_dd := tv._drydock_hover
			tv._drydock_hover = tv._btn_drydock.has_point(event.position)
			# Order button hover
			var prev := tv._order_btn_hover
			tv._order_btn_hover = -1
			for i in tv._order_btn_rects.size():
				if tv._order_btn_rects[i].has_point(event.position):
					tv._order_btn_hover = i
					break
			# Hangar row hover
			var prev_hh := tv._hangar_hover_id
			tv._hangar_hover_id = -1
			for uid: int in tv._hangar_row_rects:
				if (tv._hangar_row_rects[uid] as Rect2).has_point(event.position):
					tv._hangar_hover_id = uid
					break
			# Launch wing button hover
			var prev_lw := tv._launch_wing_hover
			tv._launch_wing_hover = tv._btn_launch_wing.has_point(event.position)
			if prev != tv._order_btn_hover or prev_rs != tv._resupply_hover \
					or prev_jp != tv._jump_hover \
					or prev_st != tv._strategic_hover \
					or prev_ts != tv._insysjump_hover \
					or tv._insysjump_armed \
					or prev_sh != tv._shop_hover or prev_dd != tv._drydock_hover \
					or prev_hh != tv._hangar_hover_id or prev_lw != tv._launch_wing_hover:
				tv.queue_redraw()

	if event is InputEventKey:
		tv._held_keys[event.keycode] = event.pressed
		if event.pressed:
			match event.keycode:
				KEY_SPACE:
					# Pause is single-player only. One peer pausing would stop
					# it reporting to the tick barrier, freezing the sim for
					# EVERYONE (surfaced as WAITING FOR PLAYERS on every other
					# client) — so the key is simply inert in a match.
					if not tv._mp_active():
						tv._paused = not tv._paused
						tv.queue_redraw()
				KEY_F11:
					tv._perf_dump()
				KEY_F3:
					tv._perf_hud_visible = not tv._perf_hud_visible
					tv.queue_redraw()
				KEY_J:
					# Arm the Carrier In-System Jump (chip-click equivalent).
					var jc: TV.TUnit = tv._units.get(tv._carrier_id) as TV.TUnit
					if jc != null and jc.insys_jump_remaining <= 0.0 \
							and jc.insys_jump_cooldown <= 0.0:
						tv._insysjump_armed = not tv._insysjump_armed
						SoundManager.ui_click()
					tv.queue_redraw()
				KEY_ESCAPE:
					if tv._insysjump_armed:
						tv._insysjump_armed = false
					elif tv._rosette_open:
						tv._rosette_open    = false
						tv._rosette_wing_id = -1
						tv._rosette_hover   = -1
					else:
						tv._selected_id = -1
					tv.queue_redraw()
				KEY_1: _hotkey_order(0)
				KEY_2: _hotkey_order(1)
				KEY_3: _hotkey_order(2)
				KEY_4: _hotkey_order(3)
				KEY_5: _hotkey_order(4)
				KEY_6: _hotkey_order(5)
				# Signature ability hotkeys (Ping/Dive/Salvo/Flak/Cloak/Surge/
				# Long Lance/Siege) are gone — abilities now fire from passive AI
				# triggers (proximity, target class, charge state, order context).
				# The _try_fire_*_for handlers stay in place as AI-internal calls;
				# see per-unit AI branches in _move_wing / _capital_ai_step.
				#
				# [V] cycles per-wing stance toggles (AUTO-SALVO / AUTO-SIEGE /
				# HOLD-GROUND etc). Each press flips the next stance registered on
				# the selected wing leader. Stance defaults are ON — flip OFF to
				# hold fire, opt out of an auto-behavior, etc.
				KEY_V:
					if tv._selected_id in tv._units and tv._units[tv._selected_id].is_wing:
						var sw: TV.TUnit = tv._resolve_to_leader(tv._units[tv._selected_id])
						if sw and not sw.stance.is_empty():
							var keys: Array = sw.stance.keys()
							var i: int = sw.stance_cursor % keys.size()
							tv.submit_command(TV.CommandDataScript.stance_toggle(sw.id, String(keys[i])))
							sw.stance_cursor = (i + 1) % keys.size()
				# Right-click carrier waypoint clear
				KEY_X:
					if tv._selected_id in tv._units and tv._units[tv._selected_id].is_wing:
						tv.submit_command(TV.CommandDataScript.clear_waypoints(tv._units[tv._selected_id].id))
					elif tv._carrier_id in tv._units:
						tv.submit_command(TV.CommandDataScript.clear_waypoints(tv._carrier_id))
					tv.queue_redraw()


func _hotkey_order(order: int) -> void:
	if tv._selected_id in tv._units and tv._units[tv._selected_id].is_wing:
		tv.submit_command(TV.CommandDataScript.set_order(tv._selected_id, order))
		tv.queue_redraw()


# Resolve the currently selected wing to its leader if appropriate. Returns
# null if the selection isn't an in-flight wing of the requested unit_type.
# Used by ability hotkeys so they always operate on the leader (charges live
# on the leader; followers inherit fan-out effects).
func _selected_wing_leader(unit_type: String) -> TV.TUnit:
	if not (tv._selected_id in tv._units):
		return null
	var u: TV.TUnit = tv._resolve_to_leader(tv._units[tv._selected_id])
	if u == null or not u.is_wing or u.docked or u.hull <= 0.0:
		return null
	if unit_type != "" and u.unit_type != unit_type:
		return null
	# Re-anchor selection on the leader so subsequent input goes to the leader.
	tv._selected_id = u.id
	return u


func _try_delete_waypoint(screen_pos: Vector2) -> bool:
	# Hit-test ONLY — the actual remove_at happens in _apply_command so the
	# mutation stays on the command path. Returns true if a waypoint was hit
	# (and a DELETE_WAYPOINT command submitted), false otherwise.
	var hit_r: float = 14.0 / tv.cam_zoom
	# Check selected wing waypoints first
	if tv._selected_id in tv._units:
		var sw: TV.TUnit = tv._units[tv._selected_id]
		if sw.is_wing:
			for i in sw.waypoints.size():
				var wp: Vector2 = sw.waypoints[i]
				if tv.w2s(wp).distance_to(screen_pos) <= hit_r * tv.cam_zoom:
					tv.submit_command(TV.CommandDataScript.delete_waypoint(sw.id, i))
					return true
	# Fall back to carrier waypoints
	if not (tv._carrier_id in tv._units):
		return false
	var carrier: TV.TUnit = tv._units[tv._carrier_id]
	for i in carrier.waypoints.size():
		var wp: Vector2 = carrier.waypoints[i]
		if tv.w2s(wp).distance_to(screen_pos) <= hit_r * tv.cam_zoom:
			tv.submit_command(TV.CommandDataScript.delete_waypoint(tv._carrier_id, i))
			return true
	return false


func _handle_left_click(screen_pos: Vector2) -> void:
	# Hangar panel row → select that docked wing
	for uid: int in tv._hangar_row_rects:
		if (tv._hangar_row_rects[uid] as Rect2).has_point(screen_pos):
			tv._selected_id = uid
			tv.queue_redraw()
			return

	# Launch button for selected docked wing
	if tv._btn_launch_wing.has_point(screen_pos) and tv._selected_id in tv._units:
		var dw: TV.TUnit = tv._units[tv._selected_id]
		if dw.is_wing and dw.docked:
			tv.submit_command(TV.CommandDataScript.launch_wing(dw.id))
			tv.queue_redraw()
			return

	# Resupply button
	if tv._btn_resupply.has_point(screen_pos) and tv._can_call_resupply():
		tv.submit_command(TV.CommandDataScript.call_resupply())
		tv.queue_redraw()
		return

	# STRATEGIC button — opens the strategic-map overlay (Part 3): WarMapDisplay
	# + 3 mission candidates + sector intel. DESIGNATE sets the persistent target
	# (no scene swap); the player then flies there via travel jump points. Always
	# enabled.
	if tv._btn_strategic.has_point(screen_pos):
		# The strategic map is a campaign surface with nothing to show in a
		# skirmish. In a campaign match it opens like single-player but does not
		# pause the sim (_overlay_pauses_sim).
		if not tv._mp_skirmish():
			tv._open_strategic_overlay()
		tv.queue_redraw()
		return

	# SHOP button (Part 6) — base-gated. Opens the loadout/shop overlay (Part 7)
	# when that landing exists, else a placeholder overlay.
	if tv._btn_shop.has_point(screen_pos):
		if tv._carrier_at_friendly_base():
			tv._open_shop_overlay()
			tv.queue_redraw()
		return

	# DRYDOCK button (Part 6) — base-gated. Opens the drydock repair overlay.
	if tv._btn_drydock.has_point(screen_pos):
		if tv._carrier_at_friendly_base():
			tv._open_drydock_overlay()
			tv.queue_redraw()
		return

	# In-system jump chip (Agent #6) — ARMS the ability. The next empty-space
	# left-click picks the destination and submits the networked command. Clicking
	# the chip again (or Esc) disarms. Blocked while channeling or on cooldown.
	if tv._btn_insysjump.has_point(screen_pos):
		var ijc: TV.TUnit = tv._units.get(tv._carrier_id) as TV.TUnit
		if ijc != null and ijc.insys_jump_remaining <= 0.0 and ijc.insys_jump_cooldown <= 0.0:
			tv._insysjump_armed = not tv._insysjump_armed
			SoundManager.ui_click()
		tv.queue_redraw()
		return

	# Jump button — only fires when the carrier is parked on a travel jump point
	# with enough fuel; hands off to _begin_jump (war tick + sector load). Allowed
	# while a mission is active OR after it has resolved (post-debrief jumping is
	# pure navigation — Part 8). The brief success/failure banner window blocks it.
	if tv._btn_jump.has_point(screen_pos):
		var jn := tv._carrier_on_travel_jp()
		if jn >= 0 and GameManager.fuel >= TV.JUMP_FUEL_COST and tv._can_navigate():
			tv._begin_jump(jn)
			tv.queue_redraw()
		return

	# (No RETREAT button — abandoning a designated mission is now done by jumping
	# out via a normal travel jump point, which resolves it as a withdrawal; see
	# _begin_jump.)

	# Check order buttons first
	for i in tv._order_btn_rects.size():
		if tv._order_btn_rects[i].has_point(screen_pos):
			if tv._selected_id in tv._units:
				tv.submit_command(TV.CommandDataScript.set_order(tv._selected_id, i))
			tv.queue_redraw()
			return

	var world_pos := tv.s2w(screen_pos)

	# Armed in-system jump — this world click IS the destination. Consumes the
	# click before selection / waypoint handling so arming never fights the
	# normal left-click verbs. Clamped to CARRIER_INSYS_JUMP_RANGE (clamping, not
	# rejecting, so a long click still does the sensible thing).
	if tv._insysjump_armed and tv._carrier_id in tv._units:
		tv._insysjump_armed = false
		var ijsrc: TV.TUnit = tv._units[tv._carrier_id]
		var ijdest: Vector2 = tv._clamp_insys_jump_dest(ijsrc.position, world_pos)
		tv.submit_command(TV.CommandDataScript.carrier_jump(tv._carrier_id, ijdest))
		tv.queue_redraw()
		return

	# Click on enemy → set as strike target for selected wing
	var clicked_enemy := tv._unit_at(world_pos, 1 - tv._local_team)
	if clicked_enemy != null and tv._selected_id in tv._units:
		var su: TV.TUnit = tv._resolve_to_leader(tv._units[tv._selected_id])
		if su != null and su.is_wing:
			tv._selected_id = su.id
			tv.submit_command(TV.CommandDataScript.set_strike_target(su.id, clicked_enemy.id))
			tv.queue_redraw()
			return

	# Click on friendly wing or carrier → select it (normalise wings to leader)
	var clicked_friendly := tv._unit_at(world_pos, tv._local_team)
	if clicked_friendly != null and (clicked_friendly.is_wing or clicked_friendly.is_carrier):
		var sel_target: TV.TUnit = tv._resolve_to_leader(clicked_friendly)
		tv._selected_id = sel_target.id if sel_target != null else clicked_friendly.id
		tv.queue_redraw()
		return

	# Click on world → wing waypoint if wing selected, else carrier waypoint
	if tv._selected_id in tv._units:
		var sel: TV.TUnit = tv._resolve_to_leader(tv._units[tv._selected_id])
		if sel != null and sel.is_wing and not sel.docked:
			tv._selected_id = sel.id
			tv.submit_command(TV.CommandDataScript.add_waypoint(sel.id, world_pos))
			tv.queue_redraw()
			return
	if tv._carrier_id in tv._units:
		tv.submit_command(TV.CommandDataScript.add_waypoint(tv._carrier_id, world_pos))
		tv.queue_redraw()
