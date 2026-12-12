extends Node2D

# =============================================================================
#  ArmoryScreen — the per-wing armory: weapon variants, frame mods, pilot or
#  captain perks.
#
#  RefactorPlan Phase 5.1. This was a ~700-line sub-screen living inside
#  LoadoutScreen; it is a full-page view (its own title bar, master/detail
#  panels and bottom bar) that REPLACES the loadout page rather than floating
#  over part of it, so it is a screen in its own right, not a fourth tab
#  alongside LOADOUT / SHOP / UPGRADE (those are right-panel modes).
#
#  Hosting (docs/conventions.md § Overlays). LoadoutScreen owns it: it creates
#  one child instance in _ready(), gates its own _draw / _input on is_open(),
#  and listens for `closed`. No CanvasLayer of its own — LoadoutScreen is
#  already hosted on TacticalView's overlay layer and this page is opaque and
#  full-screen, so a child Node2D inherits the right layer and transform and
#  simply paints over its parent. The instance is kept for the life of the
#  screen rather than instantiated per open: open_armory() resets every field
#  it reads, opening/closing is a per-click action (not a once-a-session one),
#  and it keeps the host from adding and freeing nodes from inside a draw pass.
#
#  Seam. This screen OWNS the whole pending edit — the snapshot taken at open,
#  the pending choices / mods / perks, the selected hardpoint, the four scroll
#  offsets and every hit-rect. It BORROWS the commander (GameManager: score,
#  wings, ownership pools, faction) and the host's command path. The target is
#  passed in as a wing index on open_armory(); nothing else crosses the seam.
#
#  Determinism. Every state write leaves through `command_sink` as an
#  ARMORY_APPLY CommandData (spec §11.5); APPLY's own affordability check is a
#  UI courtesy, and CampaignCommands.armory_apply re-validates rank_req,
#  perk_slots, variant-to-slot-class and mod ownership before mutating. Picks
#  are counted with CampaignCommands.perk_picks_used — the same helper the
#  command bills with — so the panel and the apply path cannot disagree.
# =============================================================================

const UIChrome = preload("res://scripts/ui/UIChrome.gd")
const Pal = preload("res://scripts/render/TacticalPalette.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")

# Emitted when the armory closes. `applied == true` means APPLY was pressed
# (an ARMORY_APPLY command was submitted); `false` means CANCEL / Esc / RESET-
# then-cancel, which commits nothing. The host just repaints.
signal closed(applied: bool)

# The host's command path — LoadoutScreen points this at its own _submit, which
# in turn routes through TacticalView.submit_command when hosted. With no sink
# the command is applied directly for the local commander, same as the host
# does standalone / in tests.
var command_sink: Callable = Callable()

# ---------------------------------------------------------------------------
# Palette — the same TacticalPalette tokens LoadoutScreen aliases, under the
# same local names, so the moved body is unchanged.
# ---------------------------------------------------------------------------
const C_BG        := Pal.C_BG
const C_BORDER    := Pal.C_BORDER
const C_HEADER    := Pal.C_HEADER
const C_TEXT      := Pal.C_TEXT
const C_DIM       := Pal.C_DIM_MENU
const C_ACCENT    := Pal.C_ACCENT
const C_GOOD      := Pal.C_GOOD
const C_WARN      := Pal.C_WARN
const C_DANGER    := Pal.C_DANGER
const C_UNAVAIL   := Pal.C_UNAVAIL
const C_PANEL     := Pal.C_PANEL      # base panel fill (tier 1)
const C_PANEL_HI  := Pal.C_PANEL_HI   # raised / selected fill (tier 2)
const C_INTEL     := Pal.C_INTEL      # purchase / scan / info cyan
# APPLY wears the primary-action amber — the same ladder LoadoutScreen's LAUNCH
# button uses. Duplicated here rather than referenced across files: ArmoryScreen
# is preloaded BY LoadoutScreen, so a const read back the other way would be a
# preload cycle. Keep the two in step; they are not in TacticalPalette.
const C_LCH_BDR   := Pal.C_WARN
const C_LCH_IDLE  := Color(0.14, 0.10, 0.03)
const C_LCH_HOV   := Color(0.38, 0.26, 0.06)
const C_LCH_TXT   := Color(1.00, 0.92, 0.28)

# Page geometry — the title band and bottom bar match LoadoutScreen's so the
# two pages line up when one replaces the other.
const TITLE_H     := 38.0
const BOTTOM_H    := 58.0

# ---------------------------------------------------------------------------
# State — the pending edit. Snapshots capture the wing/pilot state at open;
# pending arrays are mutated by clicks. APPLY commits + bills the pending cost;
# CANCEL discards; RESET restores the snapshot without closing.
# ---------------------------------------------------------------------------
var _is_open:        bool  = false
var _wing_idx:       int   = -1
var _selected_slot:  int   = 0
# Pending state — initialized from the wing on open, mutated by clicks.
var _pending_choices: Array = []   # variant id per hardpoint
var _pending_mods:    Array = []   # mod ids on this wing
var _pending_perks:   Array = []   # perk ids on this pilot
# Snapshot — what we revert to on cancel; used to compute pending cost too.
var _snapshot_choices: Array = []
var _snapshot_mods:    Array = []
var _snapshot_perks:   Array = []
var _snapshot_picks:   int   = 0
# Hit-rects rebuilt every frame in _draw_page.
var _slot_rects:   Array      = []   # [{rect, slot_idx}]
var _var_rects:    Array      = []   # [{rect, slot_idx, variant_id}]
var _mod_rects:    Array      = []   # [{rect, mod_id, equipped, owned}]
var _perk_rects:   Array      = []   # [{rect, perk_id, equipped, rank_ok}]
var _apply_rect:   Rect2      = Rect2()
var _cancel_rect:  Rect2      = Rect2()
var _reset_rect:   Rect2      = Rect2()
var _apply_hover:  bool       = false
var _cancel_hover: bool       = false
var _reset_hover:  bool       = false
# Per-panel scroll state. `_*_rect` is the panel's viewport (what the wheel
# router hit-tests); `_*_rects` are the rows inside it.
var _slot_scroll:  float = 0.0
var _slot_max:     float = 0.0
var _slot_rect:    Rect2 = Rect2()
var _var_scroll:   float = 0.0
var _var_max:      float = 0.0
var _var_rect:     Rect2 = Rect2()
var _mod_scroll:   float = 0.0
var _mod_max:      float = 0.0
var _mod_rect:     Rect2 = Rect2()
var _perk_scroll:  float = 0.0
var _perk_max:     float = 0.0
var _perk_rect:    Rect2 = Rect2()
# Drives the APPLY button's border pulse — the host's own _pulse stayed with
# the host, so this page keeps its own copy of the same 2 rad/s ramp.
var _pulse := 0.0


func _ready() -> void:
	visible = false
	set_process_input(true)


func is_open() -> bool:
	return _is_open


func _process(delta: float) -> void:
	if not _is_open:
		return
	_pulse = fmod(_pulse + delta * 2.0, TAU)
	queue_redraw()


func _draw() -> void:
	if not _is_open:
		return
	# Opaque full-screen page — it replaces the loadout page behind it.
	draw_rect(Rect2(0, 0, 1280, 720), C_BG)
	_draw_page(ThemeDB.fallback_font)


# Route a state-mutating action through the host's command path (see
# command_sink). Without a host, apply it for the local commander directly —
# the same fallback LoadoutScreen._submit uses.
func _submit(cmd) -> void:
	if command_sink.is_valid():
		command_sink.call(cmd)
	else:
		CampaignCmds.apply(cmd, GameManager.local_peer_id, 0)


# ---------------------------------------------------------------------------
# Shared chrome — the same thin forwarders LoadoutScreen keeps, so the moved
# body still reads _draw_button / _zebra_col and the recipes stay in UIChrome.
# ---------------------------------------------------------------------------

# BUTTON — idle / hover / active(selected) / disabled; `accent` recolours the
# stroke + label hue.
func _draw_button(font: Font, rect: Rect2, label: String,
		state: int, accent: Color = C_ACCENT, hint: String = "",
		label_size: int = 13) -> void:
	UIChrome.draw_button(self, font, rect, label, state, accent, hint, label_size)


# ZEBRA ROW — alternate C_PANEL / C_PANEL_HI by index for scannable lists.
func _zebra_col(idx: int) -> Color:
	return UIChrome.zebra_col(idx)


# ===========================================================================
# Armory page — per-wing weapon variants, frame mods, pilot perks.
# ===========================================================================

func _slot_classes() -> Array:
	if _wing_idx < 0 or _wing_idx >= GameManager.wings.size():
		return []
	var w: WingData = GameManager.wings[_wing_idx]
	return CampaignCmds.slot_classes(w)


# A wing gets an ARMORY button when its hull carries at least one hardpoint —
# the Shuttle carries none. Read from the slot classes rather than a role
# whitelist so a faction hull answers for itself.
static func wing_has_hardpoints(w: WingData) -> bool:
	return not CampaignCmds.slot_classes(w).is_empty()


# One label per hardpoint, same order and length as _slot_classes().
# FactionHulls.slot_labels resolves the (faction, role) layout, so this is never short of
# the slot list (which is what used to leave "Slot N" placeholders on screen).
func _slot_labels() -> Array:
	if _wing_idx < 0 or _wing_idx >= GameManager.wings.size():
		return []
	var w: WingData = GameManager.wings[_wing_idx]
	return FactionHulls.slot_labels(int(w.faction),
		CampaignCmds.wing_type_key(w.wing_type))


func _stock_id(slot_class: String) -> String:
	return CampaignCmds.stock_variant_id(slot_class)


func _find_variant(slot_class: String, vid: String) -> Dictionary:
	return CampaignCmds.find_variant(slot_class, vid)


# Variants unlock once globally per (slot_class, variant_id) and can then be
# equipped freely on any matching slot. Pending cost = sum of unique unowned
# (and non-stock) variants referenced anywhere in pending choices.
func _pending_cost() -> int:
	return CampaignCmds.armory_cost(GameManager, _slot_classes(),
		_pending_choices)


func open_armory(idx: int) -> void:
	if idx < 0 or idx >= GameManager.wings.size():
		return
	var w: WingData = GameManager.wings[idx]
	if w.wing_type == WingData.WingType.SHUTTLE:
		return
	if not wing_has_hardpoints(w):
		return
	_wing_idx       = idx
	_is_open        = true
	_selected_slot  = 0
	_slot_scroll    = 0.0
	_var_scroll     = 0.0
	_mod_scroll     = 0.0
	_perk_scroll    = 0.0
	visible         = true

	# Snapshot — pad weapon_choices to slot count, fill missing with "".
	var classes: Array = CampaignCmds.slot_classes(w)
	var snap: Array = []
	for i in classes.size():
		var v_id := ""
		if i < w.weapon_choices.size():
			v_id = String(w.weapon_choices[i])
		snap.append(v_id)
	_snapshot_choices = snap
	_pending_choices  = snap.duplicate()
	_snapshot_mods    = w.mods.duplicate()
	_pending_mods     = w.mods.duplicate()
	if w.pilot:
		_snapshot_perks = w.pilot.perks.duplicate()
		_pending_perks  = w.pilot.perks.duplicate()
		_snapshot_picks = w.pilot.perk_picks_available
	else:
		_snapshot_perks = []
		_pending_perks  = []
		_snapshot_picks = 0
	queue_redraw()


func close_armory(apply_changes: bool) -> void:
	# The apply path re-checks the price against the commander's score and
	# unlocks newly-bought variants before equipping.
	if apply_changes and _wing_idx >= 0 \
			and _wing_idx < GameManager.wings.size():
		_submit(CommandDataScript.armory_apply(_wing_idx,
			_pending_choices, _pending_mods, _pending_perks))
	_is_open = false
	_wing_idx = -1
	_pending_choices.clear()
	_pending_mods.clear()
	_pending_perks.clear()
	_snapshot_choices.clear()
	_snapshot_mods.clear()
	_snapshot_perks.clear()
	visible = false
	queue_redraw()
	closed.emit(apply_changes)


func _draw_page(font: Font) -> void:
	_slot_rects.clear()
	_var_rects.clear()
	_mod_rects.clear()
	_perk_rects.clear()

	var w: WingData = GameManager.wings[_wing_idx]
	var pilot: PilotData = w.pilot

	# Title bar
	draw_rect(Rect2(0, 0, 1280, TITLE_H), C_HEADER)
	draw_string(font, Vector2(14, 23),
		"ARMORY  —  %s" % w.type_label().to_upper(),
		HORIZONTAL_ALIGNMENT_LEFT, -1, 16, C_ACCENT)
	var pilot_str := pilot.callsign if pilot else "NO PILOT"
	draw_string(font, Vector2(360, 23),
		"PILOT: %s" % pilot_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_TEXT)
	draw_string(font, Vector2(960, 23),
		"SCORE: %d PTS" % GameManager.score,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 12, C_ACCENT)
	draw_line(Vector2(0, TITLE_H), Vector2(1280, TITLE_H), C_BORDER, 1.0)

	var area_y := TITLE_H + 8.0
	var area_h := 720.0 - TITLE_H - BOTTOM_H - 16.0

	# Live pending-cost chip, top-right of the title bar.
	var pend := _pending_cost()
	if pend > 0:
		var pc_lbl := "PENDING: −%d PTS" % pend
		var pc_w: float = font.get_string_size(pc_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
		draw_string(font, Vector2(1266 - pc_w, 23), pc_lbl,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
			C_WARN if GameManager.score >= pend else C_DANGER)

	var classes := _slot_classes()
	var labels  := _slot_labels()

	# Bottom strip (FRAME MODS + PERKS) is fixed; master/detail share the
	# vertical band above it.
	var strip_h := 152.0
	var strip_y := area_y + area_h - strip_h
	var md_h := strip_y - area_y - 8.0   # height of master + detail panels

	# ── MASTER: hardpoint list (left, selectable, scrollable) ───────────
	var c1_x := 24.0
	var c1_w := 420.0
	_draw_panel(c1_x, area_y, c1_w, md_h, "HARDPOINTS")
	var c1_view_top:    float = area_y + 24.0
	var c1_view_bottom: float = area_y + md_h - 4.0
	_slot_rect = Rect2(c1_x, c1_view_top, c1_w, c1_view_bottom - c1_view_top)
	const SLOT_RH := 44.0
	var c1_content_h:   float = float(classes.size()) * SLOT_RH
	_slot_max = maxf(0.0,
		c1_content_h - (c1_view_bottom - c1_view_top - 4.0))
	_slot_scroll = clampf(_slot_scroll, 0.0, _slot_max)
	var slot_y  := c1_view_top + 4.0 - _slot_scroll
	for i in classes.size():
		var slot_class: String = classes[i]
		var pending_id: String = ""
		if i < _pending_choices.size():
			pending_id = String(_pending_choices[i])
		var resolved_id: String = pending_id if pending_id != "" \
			else _stock_id(slot_class)
		var v: Dictionary = _find_variant(slot_class, resolved_id)
		var label: String = "Slot %d" % (i + 1)
		if i < labels.size():
			label = labels[i]
		var slot_r := Rect2(c1_x + 8, slot_y, c1_w - 16, SLOT_RH - 4.0)
		if slot_r.position.y + slot_r.size.y < c1_view_top - 0.5 \
				or slot_r.position.y > c1_view_bottom + 0.5:
			slot_y += SLOT_RH
			continue
		var sel := (i == _selected_slot)
		# Active-style for selected (C_PANEL_HI + accent stripe), zebra otherwise.
		draw_rect(slot_r, C_PANEL_HI if sel else _zebra_col(i))
		var bdr: Color = C_ACCENT if sel else C_BORDER
		draw_rect(slot_r, bdr, false, 1.5 if sel else 1.0)
		if sel:
			draw_rect(Rect2(slot_r.position.x, slot_r.position.y, 4.0, slot_r.size.y),
				C_ACCENT)
		draw_string(font, Vector2(slot_r.position.x + 12, slot_r.position.y + 16),
			label.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 11,
			C_TEXT if sel else C_TEXT)
		# Sub-line: class · variant. Pending-changed variants in C_WARN.
		var v_name: String = "STOCK"
		if not v.is_empty():
			v_name = String(v["name"]).to_upper()
		var snap_id: String = ""
		if i < _snapshot_choices.size():
			snap_id = String(_snapshot_choices[i])
		var pend_diff := pending_id != snap_id
		var class_tag := slot_class.replace("_", " ")
		var sub := "%s · %s" % [class_tag, v_name]
		if pend_diff:
			sub += " (pending)"
		draw_string(font, Vector2(slot_r.position.x + 12, slot_r.position.y + 31),
			sub, HORIZONTAL_ALIGNMENT_LEFT, -1, 9,
			C_WARN if pend_diff else (C_INTEL if v_name != "STOCK" else C_DIM))
		if sel:
			draw_string(font,
				Vector2(slot_r.position.x + slot_r.size.x - 16, slot_r.position.y + 22),
				">", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_ACCENT)
		_slot_rects.append({"rect": slot_r, "slot_idx": i})
		slot_y += SLOT_RH

	# ── DETAIL: variant catalog for the selected slot (right, one scroll) ─
	var c2_x := 464.0
	var c2_w := 792.0
	var sel_class_lbl := ""
	if _selected_slot >= 0 and _selected_slot < labels.size():
		sel_class_lbl = String(labels[_selected_slot]).to_upper()
	var cat_title := "VARIANT CATALOG"
	if sel_class_lbl != "" and _selected_slot < classes.size():
		cat_title = "%s — %s" % [sel_class_lbl,
			String(classes[_selected_slot]).replace("_", " ")]
	_draw_panel(c2_x, area_y, c2_w, md_h, cat_title)
	var c2_view_top:    float = area_y + 24.0
	var c2_view_bottom: float = area_y + md_h - 4.0
	_var_rect = Rect2(c2_x, c2_view_top, c2_w, c2_view_bottom - c2_view_top)
	if _selected_slot >= 0 and _selected_slot < classes.size():
		var sel_class: String = classes[_selected_slot]
		var variants: Array = Weapons.WEAPON_VARIANTS.get(sel_class, [])
		var stock_id: String = _stock_id(sel_class)
		var pending_id_sel: String = ""
		if _selected_slot < _pending_choices.size():
			pending_id_sel = String(_pending_choices[_selected_slot])
		var resolved_id: String = pending_id_sel if pending_id_sel != "" else stock_id

		const VAR_RH := 56.0
		var c2_content_h: float = float(variants.size()) * VAR_RH
		_var_max = maxf(0.0,
			c2_content_h - (c2_view_bottom - c2_view_top - 4.0))
		_var_scroll = clampf(_var_scroll, 0.0, _var_max)
		var vy := c2_view_top + 4.0 - _var_scroll
		var vidx := 0
		for v_var in variants:
			var v: Dictionary = v_var
			var vid: String = String(v["id"])
			var equipped := vid == resolved_id
			var owned := (vid == stock_id) \
				or GameManager.is_variant_owned(sel_class, vid)
			var rect_v := Rect2(c2_x + 8, vy, c2_w - 16, VAR_RH - 4.0)
			vidx += 1
			if rect_v.position.y + rect_v.size.y < c2_view_top - 0.5 \
					or rect_v.position.y > c2_view_bottom + 0.5:
				vy += VAR_RH
				continue
			# Selected = active style; else zebra.
			draw_rect(rect_v, C_PANEL_HI if equipped else _zebra_col(vidx - 1))
			var bdr2: Color = C_ACCENT if equipped else C_BORDER
			draw_rect(rect_v, bdr2, false, 1.5 if equipped else 1.0)
			if equipped:
				draw_rect(Rect2(rect_v.position.x, rect_v.position.y, 4.0, rect_v.size.y),
					C_ACCENT)
			draw_string(font, Vector2(rect_v.position.x + 12, rect_v.position.y + 20),
				String(v["name"]).to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 12,
				C_ACCENT if equipped else C_TEXT)
			# One-line stat strip (label size).
			var stat_strs: Array = []
			var rm := float(v.get("range_mul", 1.0))
			var cm := float(v.get("cd_mul", 1.0))
			var dm := float(v.get("damage_mul", 1.0))
			if abs(rm - 1.0) > 0.001:
				stat_strs.append("RNG %+.0f%%" % ((rm - 1.0) * 100.0))
			if abs(cm - 1.0) > 0.001:
				stat_strs.append("RPM %+.0f%%" % ((1.0 / cm - 1.0) * 100.0))
			if abs(dm - 1.0) > 0.001:
				stat_strs.append("DMG %+.0f%%" % ((dm - 1.0) * 100.0))
			var bcm := float(v.get("bias_capital_mul", 1.0))
			if abs(bcm - 1.0) > 0.001:
				stat_strs.append("vsCAP %+.0f%%" % ((bcm - 1.0) * 100.0))
			var ttm := float(v.get("torpedo_turn_mul", 1.0))
			if abs(ttm - 1.0) > 0.001:
				stat_strs.append("TURN %+.0f%%" % ((ttm - 1.0) * 100.0))
			var strip := " · ".join(stat_strs) if not stat_strs.is_empty() \
				else String(v.get("desc", ""))
			draw_string(font, Vector2(rect_v.position.x + 12, rect_v.position.y + 40),
				strip, HORIZONTAL_ALIGNMENT_LEFT, int(c2_w - 200), 9, C_DIM)
			# Cost as a C_INTEL buy chip / OWNED / STOCK tag, right-aligned.
			var cost_int: int = CampaignCmds.armory_price(GameManager, int(v.get("cost", 0)))
			if cost_int == 0:
				var stk := "STOCK"
				var stk_w: float = font.get_string_size(stk,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
				draw_string(font,
					Vector2(rect_v.position.x + rect_v.size.x - 14 - stk_w,
						rect_v.position.y + 30),
					stk, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_DIM)
			elif owned:
				var own := "OWNED"
				var own_w: float = font.get_string_size(own,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
				draw_string(font,
					Vector2(rect_v.position.x + rect_v.size.x - 14 - own_w,
						rect_v.position.y + 30),
					own, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, C_GOOD)
			else:
				var afford := GameManager.score >= cost_int
				var chip := Rect2(rect_v.position.x + rect_v.size.x - 110.0,
					rect_v.position.y + (rect_v.size.y - 26.0) * 0.5, 96.0, 26.0)
				var chip_col := C_INTEL if afford else C_DANGER
				draw_rect(chip, Color(chip_col.r * 0.12, chip_col.g * 0.12,
					chip_col.b * 0.12, 1.0))
				draw_rect(chip, chip_col, false, 1.0)
				var chip_lbl := "%d PTS" % cost_int
				var cl_w: float = font.get_string_size(chip_lbl,
					HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
				draw_string(font,
					Vector2(chip.position.x + (chip.size.x - cl_w) * 0.5,
						chip.position.y + 17.0),
					chip_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, chip_col)
			_var_rects.append({
				"rect": rect_v, "slot_idx": _selected_slot,
				"variant_id": vid,
			})
			vy += VAR_RH

	# ── FIXED STRIP: FRAME MODS (left) + PILOT/CAPTAIN PERKS (right) ─────
	# No scroll: both lists fit the strip via flow rows. Scroll rects are
	# parked on the strip with max=0 so the wheel router is a harmless no-op.
	var is_cap_wing: bool = (
		_wing_idx >= 0 and _wing_idx < GameManager.wings.size()
		and (GameManager.wings[_wing_idx] as WingData).is_capital()
	)
	# Set difference, not list growth — the same helper armory_apply bills with.
	# Growth arithmetic let a rank-4 pilot with one pick swap BOTH perks (size
	# unchanged, so it looked free) and the command then rejected the payload,
	# making the edit vanish silently on APPLY.
	var picks_left := _snapshot_picks \
		- CampaignCmds.perk_picks_used(pilot, _pending_perks)
	var slots_total: int = pilot.perk_slots() if pilot else 0

	var strip_left_x := 24.0
	var strip_left_w := 600.0
	var strip_right_x := 640.0
	var strip_right_w := 616.0

	# FRAME MODS panel.
	_draw_panel(strip_left_x, strip_y, strip_left_w, strip_h,
		"FRAME MODS  (%d/%d SLOTS)" % [_pending_mods.size(),
			WingData.MAX_MOD_SLOTS])
	_mod_rect = Rect2(strip_left_x, strip_y, strip_left_w, strip_h)
	_mod_max = 0.0
	_mod_scroll = 0.0
	var mod_keys: Array = Weapons.MOD_DEFS.keys()
	# Two columns of compact mod chips inside the strip.
	var mod_cols := 2
	var mod_cw := (strip_left_w - 24.0) / float(mod_cols)
	var mod_rh := 28.0
	var mod_x0 := strip_left_x + 12.0
	var mod_y0 := strip_y + 30.0
	for mi in mod_keys.size():
		var mid_s: String = mod_keys[mi]
		var mdef: Dictionary = Weapons.MOD_DEFS[mid_s]
		var equipped := _pending_mods.has(mid_s)
		var owned := GameManager.owned_mods.has(mid_s)
		var col_i := mi % mod_cols
		var row_i := floori(float(mi) / float(mod_cols))
		var rect_m := Rect2(mod_x0 + float(col_i) * mod_cw,
			mod_y0 + float(row_i) * (mod_rh + 4.0), mod_cw - 8.0, mod_rh)
		var bg3: Color
		var bdr3: Color
		if equipped:
			bg3 = C_PANEL_HI; bdr3 = C_ACCENT
		elif owned:
			bg3 = C_PANEL; bdr3 = C_BORDER
		else:
			bg3 = C_PANEL
			bdr3 = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.4)
		draw_rect(rect_m, bg3)
		draw_rect(rect_m, bdr3, false, 1.5 if equipped else 1.0)
		if equipped:
			draw_rect(Rect2(rect_m.position.x, rect_m.position.y, 3.0, rect_m.size.y),
				C_ACCENT)
		var mname: String = String(mdef["name"]).to_upper()
		var mcol := C_ACCENT if equipped else (C_TEXT if owned else C_UNAVAIL)
		draw_string(font, Vector2(rect_m.position.x + 10, rect_m.position.y + 12),
			mname, HORIZONTAL_ALIGNMENT_LEFT, int(mod_cw - 70), 10, mcol)
		var tag_str := ""
		var tag_col := C_DIM
		if equipped:
			tag_str = "SLOTTED"; tag_col = C_ACCENT
		elif not owned:
			tag_str = "%d · SHOP" % CampaignCmds.armory_price(GameManager, int(mdef.get("cost", 0)))
			tag_col = Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.85)
		elif _pending_mods.size() < WingData.MAX_MOD_SLOTS:
			tag_str = "+ SLOT"; tag_col = C_GOOD
		else:
			tag_str = "FULL"; tag_col = C_DIM
		draw_string(font, Vector2(rect_m.position.x + 10, rect_m.position.y + 24),
			tag_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, tag_col)
		_mod_rects.append({
			"rect": rect_m, "mod_id": mid_s,
			"equipped": equipped, "owned": owned,
		})

	# PILOT / CAPTAIN PERKS panel.
	var perk_panel_label: String = "CAPTAIN PERKS" if is_cap_wing else "PILOT PERKS"
	var perk_suffix := ""
	if pilot:
		perk_suffix = "  ·  \"%s\"  %d/%d  ·  %d PICKS" % [
			pilot.callsign, _pending_perks.size(), slots_total, picks_left]
	_draw_panel(strip_right_x, strip_y, strip_right_w, strip_h,
		perk_panel_label + perk_suffix)
	_perk_rect = Rect2(strip_right_x, strip_y, strip_right_w, strip_h)
	_perk_max = 0.0
	_perk_scroll = 0.0
	var perk_catalog: Dictionary = (
		Weapons.CAPITAL_PERK_DEFS if is_cap_wing else Weapons.PERK_DEFS
	)
	var perk_keys: Array = perk_catalog.keys()
	var perk_cols := 2
	var perk_cw := (strip_right_w - 24.0) / float(perk_cols)
	var perk_rh := 28.0
	var perk_x0 := strip_right_x + 12.0
	var perk_y0 := strip_y + 30.0
	for pi in perk_keys.size():
		var pid_s: String = perk_keys[pi]
		var pdef: Dictionary = perk_catalog[pid_s]
		var equipped := _pending_perks.has(pid_s)
		var rank_req: int = int(pdef.get("rank_req", 1))
		var rank_ok := pilot != null and pilot.skill_level >= rank_req
		var col_i := pi % perk_cols
		var row_i := floori(float(pi) / float(perk_cols))
		var rect_p := Rect2(perk_x0 + float(col_i) * perk_cw,
			perk_y0 + float(row_i) * (perk_rh + 4.0), perk_cw - 8.0, perk_rh)
		var bgp: Color
		var bdrp: Color
		if equipped:
			bgp = C_PANEL_HI; bdrp = C_ACCENT
		elif rank_ok:
			bgp = C_PANEL; bdrp = C_BORDER
		else:
			bgp = C_PANEL
			bdrp = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.4)
		draw_rect(rect_p, bgp)
		draw_rect(rect_p, bdrp, false, 1.5 if equipped else 1.0)
		if equipped:
			draw_rect(Rect2(rect_p.position.x, rect_p.position.y, 3.0, rect_p.size.y),
				C_ACCENT)
		var pname: String = String(pdef["name"]).to_upper()
		var pcol := C_ACCENT if equipped else (C_TEXT if rank_ok else C_UNAVAIL)
		draw_string(font, Vector2(rect_p.position.x + 10, rect_p.position.y + 12),
			pname, HORIZONTAL_ALIGNMENT_LEFT, int(perk_cw - 80), 10, pcol)
		var ptag := ""
		var ptag_col := C_DIM
		if equipped:
			ptag = "EQUIPPED"; ptag_col = C_ACCENT
		elif not rank_ok:
			ptag = "RANK %d REQ" % rank_req
			ptag_col = Color(C_DIM.r, C_DIM.g, C_DIM.b, 0.85)
		elif picks_left > 0 and _pending_perks.size() < slots_total:
			ptag = "+ EQUIP"; ptag_col = C_GOOD
		else:
			ptag = "NO PICKS" if picks_left <= 0 else "FULL"
			ptag_col = C_WARN
		draw_string(font, Vector2(rect_p.position.x + 10, rect_p.position.y + 24),
			ptag, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, ptag_col)
		_perk_rects.append({
			"rect": rect_p, "perk_id": pid_s,
			"equipped": equipped, "rank_ok": rank_ok,
		})

	# ── Bottom bar ──────────────────────────────────────────────────────
	var by := 720.0 - BOTTOM_H
	draw_rect(Rect2(0, by, 1280, BOTTOM_H), Color(0.03, 0.05, 0.04, 0.95))
	draw_line(Vector2(0, by), Vector2(1280, by), C_BORDER, 1.0)

	# RESET — neutral.
	_reset_rect = Rect2(24, by + 8, 160, 40)
	_draw_button(font, _reset_rect, "RESET",
		1 if _reset_hover else 0, C_TEXT)

	# Live pending cost (centered).
	var cost := _pending_cost()
	var cost_str := "PENDING COST: %d PTS" % cost
	var cost_col: Color
	if cost == 0:
		cost_col = C_DIM
	elif GameManager.score >= cost:
		cost_col = C_ACCENT
	else:
		cost_col = C_DANGER
	var csz: float = font.get_string_size(cost_str,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x
	draw_string(font, Vector2(640.0 - csz * 0.5, by + 35),
		cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, cost_col)

	# CANCEL — neutral.
	_cancel_rect = Rect2(880, by + 8, 160, 40)
	_draw_button(font, _cancel_rect, "CANCEL",
		1 if _cancel_hover else 0, C_TEXT)

	# APPLY — primary action, shows the live pending cost ("APPLY −80").
	_apply_rect = Rect2(1064, by + 6, 192, 44)
	var can_apply := cost == 0 or GameManager.score >= cost
	var abg := C_LCH_HOV if (_apply_hover and can_apply) else C_LCH_IDLE
	var abdr := C_LCH_BDR if can_apply else C_BORDER
	var atxt := C_LCH_TXT if can_apply else C_DIM
	if can_apply:
		var pa: float = 0.65 + float(abs(sin(_pulse))) * 0.35
		abdr = Color(C_LCH_BDR.r, C_LCH_BDR.g, C_LCH_BDR.b, pa)
	draw_rect(_apply_rect, abg)
	draw_rect(_apply_rect, abdr, false, 1.5)
	var albl := "[ APPLY −%d ]" % cost if cost > 0 else "[ APPLY ]"
	var albl_w: float = font.get_string_size(albl,
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13).x
	draw_string(font,
		Vector2(_apply_rect.position.x \
			+ (_apply_rect.size.x - albl_w) * 0.5,
			by + 31),
		albl, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, atxt)


func _draw_panel(x: float, y: float, w: float, h: float,
		title: String) -> void:
	draw_rect(Rect2(x, y, w, h), C_PANEL)
	draw_rect(Rect2(x, y, w, h), C_BORDER, false, 1.0)
	# Header band: raised fill + left accent stripe + label, then a rule along
	# its bottom edge (this copy's own addition — the shared band has none).
	# NOTE: this inlined copy's baseline is y + 16 where the formula every other
	# band uses gives y + band_h/2 + 4 = y + 15. Preserved via baseline_pad 5.0
	# rather than normalised — see the report; same 1 px accident as
	# DrydockOverlay._draw_header_band.
	UIChrome.draw_header_band(self, ThemeDB.fallback_font, x, y, w, title,
		C_ACCENT, 22.0, 11, 12.0, 5.0, 3.0)
	draw_line(Vector2(x, y + 22), Vector2(x + w, y + 22), C_BORDER, 1.0)


func _input(event: InputEvent) -> void:
	# The host gates its own world input on is_open(); this is the other half
	# of that handshake, so exactly one of the two screens acts on an event.
	if not _is_open:
		return
	if event is InputEventMouseMotion:
		var p: Vector2 = event.position
		var prev_a := _apply_hover
		var prev_c := _cancel_hover
		var prev_r := _reset_hover
		_apply_hover  = _apply_rect.has_point(p)
		_cancel_hover = _cancel_rect.has_point(p)
		_reset_hover  = _reset_rect.has_point(p)
		if prev_a != _apply_hover or prev_c != _cancel_hover \
				or prev_r != _reset_hover:
			queue_redraw()

	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		close_armory(false)
		return

	# Scroll wheel — routed by which panel the cursor is over.
	if event is InputEventMouseButton and event.pressed \
			and (event.button_index == MOUSE_BUTTON_WHEEL_UP \
				or event.button_index == MOUSE_BUTTON_WHEEL_DOWN):
		var dir: float = -1.0 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0
		var p: Vector2 = event.position
		if _var_rect.has_point(p):
			_var_scroll = clampf(
				_var_scroll + dir * 60.0, 0.0, _var_max)
			queue_redraw()
			return
		if _slot_rect.has_point(p):
			_slot_scroll = clampf(
				_slot_scroll + dir * 44.0, 0.0, _slot_max)
			queue_redraw()
			return
		if _mod_rect.has_point(p):
			_mod_scroll = clampf(
				_mod_scroll + dir * 33.0, 0.0, _mod_max)
			queue_redraw()
			return
		if _perk_rect.has_point(p):
			_perk_scroll = clampf(
				_perk_scroll + dir * 33.0, 0.0, _perk_max)
			queue_redraw()
			return

	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		_handle_click(event.position)


func _handle_click(p: Vector2) -> void:
	# Bottom-bar buttons
	if _apply_rect.has_point(p):
		var cost := _pending_cost()
		if cost == 0 or GameManager.score >= cost:
			close_armory(true)
		return
	if _cancel_rect.has_point(p):
		close_armory(false)
		return
	if _reset_rect.has_point(p):
		_pending_choices = _snapshot_choices.duplicate()
		_pending_mods    = _snapshot_mods.duplicate()
		_pending_perks   = _snapshot_perks.duplicate()
		queue_redraw()
		return

	# Hardpoint slot rows — select
	for sr in _slot_rects:
		var entry: Dictionary = sr
		if (entry["rect"] as Rect2).has_point(p):
			_selected_slot = int(entry["slot_idx"])
			_var_scroll = 0.0
			queue_redraw()
			return

	# Variant rows — equip (bounded by score for unowned variants)
	for vr in _var_rects:
		var entry: Dictionary = vr
		if not (entry["rect"] as Rect2).has_point(p):
			continue
		var slot_idx: int = int(entry["slot_idx"])
		var variant_id: String = String(entry["variant_id"])
		var classes := _slot_classes()
		if slot_idx >= classes.size():
			return
		var slot_class: String = classes[slot_idx]
		var stock_id: String = _stock_id(slot_class)
		var owned := (variant_id == stock_id) \
			or GameManager.is_variant_owned(slot_class, variant_id)
		var prev_choice: String = String(_pending_choices[slot_idx])
		_pending_choices[slot_idx] = variant_id
		if not owned:
			var new_cost := _pending_cost()
			if GameManager.score < new_cost:
				_pending_choices[slot_idx] = prev_choice
				return
		queue_redraw()
		return

	# Mod rows — slot/unslot
	for mr in _mod_rects:
		var entry: Dictionary = mr
		if not (entry["rect"] as Rect2).has_point(p):
			continue
		var mod_id: String = String(entry["mod_id"])
		var equipped: bool = bool(entry["equipped"])
		var owned: bool    = bool(entry["owned"])
		if equipped:
			_pending_mods.erase(mod_id)
		elif owned and _pending_mods.size() < WingData.MAX_MOD_SLOTS:
			_pending_mods.append(mod_id)
		queue_redraw()
		return

	# Perk rows — slot/unslot
	if _wing_idx < 0 or _wing_idx >= GameManager.wings.size():
		return
	var pilot: PilotData = GameManager.wings[_wing_idx].pilot
	if pilot == null:
		return
	for pr in _perk_rects:
		var entry: Dictionary = pr
		if not (entry["rect"] as Rect2).has_point(p):
			continue
		var perk_id: String = String(entry["perk_id"])
		var equipped: bool = bool(entry["equipped"])
		var rank_ok: bool  = bool(entry["rank_ok"])
		if equipped:
			_pending_perks.erase(perk_id)
		elif rank_ok:
			var picks_used := CampaignCmds.perk_picks_used(
				pilot, _pending_perks)
			var picks_left := _snapshot_picks - picks_used
			# Re-adding a perk the pilot already holds is free (the command
			# bills on set difference), so it must not be blocked at 0 picks.
			if (_snapshot_perks.has(perk_id) or picks_left > 0) \
					and _pending_perks.size() < pilot.perk_slots():
				_pending_perks.append(perk_id)
		queue_redraw()
		return
