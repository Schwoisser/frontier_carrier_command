extends RefCounted

# Local messages and war updates. Hidden sectors suppress notifications.

const Style = preload("res://scripts/ui/tactical/TacticalStyle.gd")
const TV = preload("res://scripts/ui/TacticalView.gd")

var tv: TV
var wartick_chips: Array = []
var wartick_pending_flips: Array = []   # buffered [{idx, control}] within a tick
var notif_msg: String = ""
var notif_ttl: float  = 0.0
var resupply_msg     := ""
var resupply_msg_ttl := 0.0
var lockstep_stall_frames: int = 0
var net_lost_msg: String = ""


func _init(view: TV) -> void:
	tv = view


func _on_net_peer_dropped(peer_id: int) -> void:
	var pname := "PLAYER %d" % peer_id
	for entry in NetManager.players:
		if int(entry["peer_id"]) == peer_id:
			pname = String(entry["name"])
			break
	net_lost_msg = "%s DISCONNECTED" % pname
	_notif("%s DISCONNECTED" % pname, 5.0)
	tv.queue_redraw()


func _on_net_match_ended() -> void:
	# Fires on a clean leave as well as a lost host; only the latter leaves the
	# player sitting in a live tactical view, which is the case worth flagging.
	if net_lost_msg.is_empty():
		net_lost_msg = "CONNECTION LOST"
	tv.queue_redraw()


func _on_sector_control_changed(sector_idx: int, new_control: int) -> void:
	if tv._hidden:
		return
	# Mid-fight flip of the OCCUPIED sector during an active mission (e.g.
	# SWEEP / INTERCEPT streaming capital kills soften the sector) — surface it
	# immediately with a (COMBAT) chip instead of buffering for the next
	# war-advance, so the player reads why the sector changed underfoot.
	# (Flip-suppressed missions never reach here on the occupied sector — their
	# flip is deferred to resolution.)
	if sector_idx == tv._current_sector_idx and tv._mission_state == "active":
		var name := "SECTOR"
		if sector_idx >= 0 and sector_idx < WarStateManager.sectors.size():
			name = String(WarStateManager.sectors[sector_idx].sector_name).to_upper()
		_push_wartick_chip("%s -> %s (COMBAT)" % [name, _control_label(new_control)],
			_control_color(new_control))
		return
	wartick_pending_flips.append({"idx": sector_idx, "control": new_control})


func _on_war_advanced(count: int, reason: String) -> void:
	if tv._hidden:
		return
	var col := Style.C_WARN
	var reason_lbl: String = reason.to_upper() if reason != "" else "WAR"
	_push_wartick_chip("WAR ADVANCED (%s)" % reason_lbl, col)

	# Up to WARTICK_FLIP_CHIPS explicit per-sector flip chips, then "+N more".
	var flips := wartick_pending_flips
	var shown: int = mini(flips.size(), Style.WARTICK_FLIP_CHIPS)
	for i in shown:
		var f: Dictionary = flips[i]
		var idx: int = int(f["idx"])
		var name := "SECTOR"
		if idx >= 0 and idx < WarStateManager.sectors.size():
			name = String(WarStateManager.sectors[idx].sector_name).to_upper()
		var ctrl_lbl := _control_label(int(f["control"]))
		var ctrl_col := _control_color(int(f["control"]))
		_push_wartick_chip("%s -> %s" % [name, ctrl_lbl], ctrl_col)
	if flips.size() > shown:
		_push_wartick_chip("+%d MORE SECTOR CHANGES" % (flips.size() - shown), Style.C_DIM)
	wartick_pending_flips.clear()
	if SoundManager:
		SoundManager.wave_alarm()
	tv.queue_redraw()


func _push_wartick_chip(msg: String, col: Color) -> void:
	wartick_chips.append({
		"msg": msg,
		"ttl": Style.WARTICK_CHIP_LIFE,
		"life": Style.WARTICK_CHIP_LIFE,
		"col": col,
	})
	# Cap the buffer so a flood doesn't accumulate; keep the most recent.
	while wartick_chips.size() > Style.WARTICK_CHIP_MAX_VISIBLE:
		wartick_chips.remove_at(0)


func _control_label(control: int) -> String:
	match control:
		SectorData.SectorControl.FRIENDLY:  return "FRIENDLY"
		SectorData.SectorControl.CONTESTED: return "CONTESTED"
		SectorData.SectorControl.ENEMY:     return "ENEMY"
	return "UNKNOWN"


func _control_color(control: int) -> Color:
	match control:
		SectorData.SectorControl.FRIENDLY:  return Style.C_FRIENDLY
		SectorData.SectorControl.ENEMY:     return Style.C_ENEMY
	return Style.C_WARN


# War-tick chip stack — drawn below the top bar (and below the existing
# notification chips). Reuses the §11 chip chrome (slab + left stripe + text).
func _draw_wartick_chips(font: Font) -> void:
	if wartick_chips.is_empty():
		return
	var y := 102.0   # below the general-notification chip band (76..98)
	# Visible cap: show the most-recent WARTICK_CHIP_VISIBLE chips, then roll the
	# remainder into a single "+N MORE" chip so the stack can't run off-screen.
	var total: int = wartick_chips.size()
	var visible: int = mini(total, Style.WARTICK_CHIP_VISIBLE)
	var start: int = total - visible
	for ci in range(start, total):
		var chip: Dictionary = wartick_chips[ci]
		var a: float = clampf(float(chip["ttl"]) / float(chip["life"]), 0.0, 1.0)
		var col: Color = chip["col"]
		var msg: String = chip["msg"]
		_draw_chip(font, Vector2(640.0, y), msg, col, a, 12)
		y += 24.0
	if total > visible:
		var more := "+%d MORE" % (total - visible)
		_draw_chip(font, Vector2(640.0, y), more, Style.C_DIM, 1.0, 11)


# Shared chip primitive — slab + 3px left accent stripe + centred label.
# `center_x` is the chip's horizontal centre; `y` its top.
func _draw_chip(font: Font, top_center: Vector2, msg: String, col: Color,
		a: float, size: int) -> void:
	var sz := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, size)
	var w := sz.x + 30.0
	var x := top_center.x - w * 0.5
	var y := top_center.y
	tv.draw_rect(Rect2(x, y, w, 20), Color(0.039, 0.086, 0.125, 0.88 * a))
	tv.draw_rect(Rect2(x, y, w, 20), Color(col.r, col.g, col.b, a), false, 1.0)
	tv.draw_rect(Rect2(x, y, 3.0, 20), Color(col.r, col.g, col.b, a))
	tv.draw_string(font, Vector2(x + 16, y + 14), msg,
		HORIZONTAL_ALIGNMENT_LEFT, -1, size, Color(col.r, col.g, col.b, a))


func _notif(msg: String, ttl: float) -> void:
	if tv._hidden:
		return
	notif_msg = msg
	notif_ttl = ttl
	if msg.begins_with("WAVE") or msg.begins_with("UNIDENTIFIED"):
		SoundManager.wave_alarm()
	elif msg.begins_with("SCAN COMPLETE"):
		SoundManager.scan_complete()
