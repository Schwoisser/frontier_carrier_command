extends RefCounted

# Host one tactical screen at a time. Only single-player overlays pause
# the simulation. Gameplay changes go through the view’s command sink.

const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV
var _overlay_kind: int = TV.OverlayKind.NONE
var _overlay_layer: CanvasLayer = null
var _was_paused_before_overlay := false


func _init(view: TV) -> void:
	tv = view


func _overlay_active() -> bool:
	return _overlay_kind != TV.OverlayKind.NONE


# Open an overlay of the given kind, hosting `scene_or_node`. Accepts either a
# PackedScene / scene-path String to instantiate, or an already-built Node to
# host directly. Closes any open overlay first, then parents the hosted node
# under a fresh CanvasLayer (layer 50, below Main's fade layer 100), forces the
# sim to pause (saving the prior pause state), and plays the UI click.
# In a networked match the overlay does NOT pause (spec §11.5): one peer pausing
# would stall the lockstep barrier for everyone. Every overlay mutation is a
# command, so a non-pausing overlay stays deterministic.
func open_overlay(kind: int, scene_or_node) -> void:
	if kind == TV.OverlayKind.NONE:
		return
	# A hidden instance never surfaces an overlay: its CanvasLayer would draw over
	# the visible sector. Free a caller-built panel so it doesn't leak.
	if tv._hidden:
		if scene_or_node is Node:
			(scene_or_node as Node).queue_free()
		return
	if _overlay_active():
		close_overlay()

	var node: Node = null
	if scene_or_node is PackedScene:
		node = (scene_or_node as PackedScene).instantiate()
	elif scene_or_node is String:
		var ps: PackedScene = load(scene_or_node) as PackedScene
		if ps != null:
			node = ps.instantiate()
	elif scene_or_node is Node:
		node = scene_or_node as Node
	if node == null:
		return

	_overlay_layer = CanvasLayer.new()
	_overlay_layer.layer = 50
	tv.add_child(_overlay_layer)
	_overlay_layer.add_child(node)
	_overlay_kind = kind

	_was_paused_before_overlay = tv._paused
	if _overlay_pauses_sim():
		tv._paused = true
	if SoundManager:
		SoundManager.ui_click()
	tv.queue_redraw()


# Tear down the open overlay: free the hosted node + its CanvasLayer, reset the
# overlay kind, and restore the pause state that was in effect before opening.
func close_overlay() -> void:
	if not _overlay_active():
		return
	if _overlay_layer != null:
		_overlay_layer.queue_free()
	_overlay_layer = null
	_overlay_kind = TV.OverlayKind.NONE
	tv._paused = _was_paused_before_overlay
	tv.queue_redraw()


# Overlays force-pause the sim in single-player only (see open_overlay).
func _overlay_pauses_sim() -> bool:
	return not tv._mp_active()


func _open_strategic_overlay() -> void:
	var panel := TV.StrategicOverlayScene.new()
	panel.designated.connect(_on_strategic_designated)
	panel.dismissed.connect(close_overlay)
	panel.quit_to_menu.connect(_on_strategic_quit_to_menu)
	open_overlay(TV.OverlayKind.STRATEGIC, panel)


# SAVE & QUIT TO MENU handler — persist the campaign at the strategic overlay
# (a settled, mission-not-mid-resolution state), then exit to MainMenu. Mirrors
# the auto-save points (jump / drydock / shop / resolution) but here it's an
# explicit player-driven checkpoint before leaving the session.
func _on_strategic_quit_to_menu() -> void:
	SaveManager.save_game()   # no-op in a networked match
	close_overlay()
	if tv._mp_active():
		NetManager.leave()
	TV.MainNav.go_to(tv, GameManager.State.MENU)


# DESIGNATE handler — submit the pick as a DESIGNATE_MISSION command (the
# apply path regenerates the same candidate set from the synced war state and
# stamps it on the issuing commander), then close the overlay. Objective
# resolution happens on arrival (see _load_sector handoff).
func _on_strategic_designated(mission: MissionData) -> void:
	tv.submit_command(TV.CommandDataScript.designate_mission(
		mission.target_sector_idx, int(mission.mission_type)))
	close_overlay()
	tv.queue_redraw()


# SHOP — open the loadout/shop overlay (Part 7) if present, else a placeholder.
# Thin wrapper so the Part 6 button works before Part 7 lands.
func _open_shop_overlay() -> void:
	if has_method("open_loadout_overlay"):
		call("open_loadout_overlay")
		return
	# Placeholder Control until Part 7 wires the real LoadoutScreen overlay.
	var ph := Control.new()
	ph.set_anchors_preset(Control.PRESET_FULL_RECT)
	ph.mouse_filter = Control.MOUSE_FILTER_STOP
	var lbl := Label.new()
	lbl.text = "SHOP — (Part 7)\n\nEsc to close"
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.set_anchors_preset(Control.PRESET_CENTER)
	lbl.add_theme_color_override("font_color", Style.C_ACCENT)
	ph.add_child(lbl)
	open_overlay(TV.OverlayKind.SHOP, ph)


func open_loadout_overlay() -> void:
	var panel := TV.LoadoutScreenScene.instantiate()
	panel.command_sink = tv.submit_command
	panel.closed.connect(_on_loadout_closed)
	open_overlay(TV.OverlayKind.SHOP, panel)


# closed(launched): LAUNCH commits the loadout (LOADOUT_COMMIT reconciles live
# wings to match), BACK cancels (no reconcile). Either way the overlay tears down.
func _on_loadout_closed(launched: bool) -> void:
	if launched:
		tv.submit_command(TV.CommandDataScript.loadout_commit())
	close_overlay()
	tv.queue_redraw()


# DRYDOCK — open the hull-repair overlay. CONFIRM raises the hull and advances
# the war; CANCEL / Esc just closes.
func _open_drydock_overlay() -> void:
	var panel := TV.DrydockOverlayScene.new()
	panel.confirmed.connect(_on_drydock_confirmed)
	panel.dismissed.connect(close_overlay)
	open_overlay(TV.OverlayKind.DRYDOCK, panel)


func _on_drydock_confirmed(target_hull: float) -> void:
	close_overlay()
	tv.submit_command(TV.CommandDataScript.drydock_repair(target_hull))
	tv.queue_redraw()
