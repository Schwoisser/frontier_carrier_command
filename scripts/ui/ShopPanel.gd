extends RefCounted

# =============================================================================
#  ShopPanel — the SHOP right-panel mode of LoadoutScreen: the status rows,
#  the refit list, the frame-mod chips and the wing-purchase cards.
#
#  RefactorPlan Phase 5.2. This is NOT shaped like ArmoryScreen (5.1), and
#  deliberately so. The armory is a PAGE: it replaces the loadout page, owns
#  its own _draw and its own _input, and the host does nothing but gate on
#  is_open(). SHOP is one of three RIGHT-PANEL MODES (LOADOUT / SHOP /
#  UPGRADE): the title bar, the wing list, the tab strip and the bottom bar
#  stay on screen and stay live underneath it, so the host still paints the
#  page around this panel and still routes the clicks that land outside it
#  (tabs, wing rows, LAUNCH / BACK). A second Node2D with its own _draw and
#  _input would therefore split the page's paint order and its input routing
#  across two nodes for no gain, and would force a copy of the host's
#  `_draw_federation_ship` / `_draw_wing_blip` fallback (ShipVisuals.draw_icon
#  calls it back ON THE CANVAS it draws to) into this file.
#
#  So: a plain RefCounted that DRAWS ONTO the host canvas (every helper takes
#  `ci`, the way UIChrome's do) and is driven by the host — draw_panel() from
#  _draw_right_panel, handle_motion / handle_wheel / handle_click from _input.
#  The host stays the page's single canvas and its single input router.
#
#  Seam. This panel OWNS the shop's whole transient state: the three hit-rect
#  lists (buy cards, refit rows, mod rows), their hover indices and the
#  purchase-list scroll. It BORROWS the commander (GameManager: score, wings,
#  faction, carrier class, owned mods) and the host's command path. Nothing
#  else crosses: the host keeps `_shop_mode` (which tab is up) because the tab
#  strip is the host's, and the panel's geometry arrives as a Rect2 so no
#  layout constant is duplicated here.
#
#  Determinism. Every purchase leaves through `command_sink` as a SHOP_BUY_WING
#  / SHOP_BUY_MOD / SHOP_REFIT CommandData (spec §11.5). The affordability and
#  budget colouring below is UI courtesy only — CampaignCommands.buy_wing /
#  buy_mod / refit re-check price, bay budget, carrier class and ownership
#  before mutating, and CampaignCommands.available_refits is the single
#  availability rule this panel lists from.
# =============================================================================

const UIChrome = preload("res://scripts/ui/UIChrome.gd")
const Pal = preload("res://scripts/render/TacticalPalette.gd")
const CampaignCmds = preload("res://scripts/net/CampaignCommands.gd")
const CommandDataScript = preload("res://scripts/net/CommandData.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const Weapons = preload("res://scripts/data/Weapons.gd")

# The host's command path — LoadoutScreen points this at its own _submit, which
# routes through TacticalView.submit_command when hosted. With no sink the
# command is applied directly for the local commander, the same fallback the
# host and the armory use.
var command_sink: Callable = Callable()

# ---------------------------------------------------------------------------
# Palette — the same TacticalPalette tokens LoadoutScreen aliases, under the
# same local names, so the moved body is unchanged.
# ---------------------------------------------------------------------------
const C_BORDER    := Pal.C_BORDER
const C_TEXT      := Pal.C_TEXT
const C_DIM       := Pal.C_DIM_MENU
const C_ACCENT    := Pal.C_ACCENT
const C_GOOD      := Pal.C_GOOD
const C_WARN      := Pal.C_WARN
const C_DANGER    := Pal.C_DANGER
const C_UNAVAIL   := Pal.C_UNAVAIL
const C_INTEL     := Pal.C_INTEL      # purchase / scan / info cyan

# One-line role blurb per purchasable wing type. Shop copy — it exists only
# for the purchase card, so it moved out of LoadoutScreen with the cards.
const WING_ROLE: Dictionary = {
	WingData.WingType.SCOUT:         "Sensor scout · reveals stealth",
	WingData.WingType.FIGHTER:       "Anti-fighter · missiles",
	WingData.WingType.HEAVY_FIGHTER: "Dual role · strike+escort",
	WingData.WingType.BOMBER:        "Anti-capital · torpedoes",
	WingData.WingType.GUNSHIP:       "Suppression · area denial",
	WingData.WingType.RECON:         "Stealth strike · cloaked deep-strike infiltrator",
	WingData.WingType.FRIGATE:       "Escort capital · anti-fighter screen",
	WingData.WingType.DESTROYER:     "Escort capital · anti-wing firepower",
	WingData.WingType.CRUISER:       "Heavy escort · fleet carrier only",
}

# ---------------------------------------------------------------------------
# State — hit-rects rebuilt every draw_panel, their hover indices, and the
# purchase list's scroll. All transient: nothing here is sim state.
# ---------------------------------------------------------------------------
var _buy_btn_rects: Dictionary = {}   # WingData.WingType (int) → Rect2
var _buy_hover:    int         = -1
# Refit (per-wing upgrade) rows — [{rect: Rect2, item: Dictionary}], where
# `item` is one CampaignCommands.available_refits entry.
var _refit_btn_rects: Array = []
var _refit_hover:    int    = -1
# Frame mod buy rows — [{rect: Rect2, mod_id: String, cost: int}]
var _mod_btn_rects: Array = []
var _mod_hover:    int    = -1
# Scroll state of the PURCHASE WINGS list. `_shop_visible_rect` is the
# viewport the wheel router hit-tests; the rows live inside it.
var _shop_scroll:       float = 0.0
var _shop_max_scroll:   float = 0.0
var _shop_visible_rect: Rect2 = Rect2()


# ---------------------------------------------------------------------------
# Host-driven input. The host owns the page's _input; these three are the shop
# gestures it forwards. Each returns true when the host should repaint.
# ---------------------------------------------------------------------------

# Re-hover the three row lists. Called on every motion event, shop tab up or
# not: the rects outlive a tab switch and only the shop's own draw reads them.
func handle_motion(p: Vector2) -> bool:
	var prev_buy   := _buy_hover
	var prev_refit := _refit_hover
	var prev_mod   := _mod_hover
	_buy_hover = -1
	for wtype: int in _buy_btn_rects:
		if (_buy_btn_rects[wtype] as Rect2).has_point(p):
			_buy_hover = wtype
			break
	_refit_hover = -1
	for ri in _refit_btn_rects.size():
		if ((_refit_btn_rects[ri] as Dictionary)["rect"] as Rect2).has_point(p):
			_refit_hover = ri
			break
	_mod_hover = -1
	for mi in _mod_btn_rects.size():
		if ((_mod_btn_rects[mi] as Dictionary)["rect"] as Rect2).has_point(p):
			_mod_hover = mi
			break
	return prev_buy != _buy_hover or prev_refit != _refit_hover \
		or prev_mod != _mod_hover


# Wheel over the PURCHASE WINGS viewport — one row per step. True when the
# event was consumed (the host then stops routing it, so the wing list behind
# does not scroll too).
func handle_wheel(button_index: int, p: Vector2) -> bool:
	if not _shop_visible_rect.has_point(p):
		return false
	if button_index == MOUSE_BUTTON_WHEEL_UP:
		_shop_scroll = maxf(0.0, _shop_scroll - SHOP_ROW_H)
		return true
	if button_index == MOUSE_BUTTON_WHEEL_DOWN:
		_shop_scroll = minf(_shop_max_scroll, _shop_scroll + SHOP_ROW_H)
		return true
	return false


# Left click inside the shop panel. Returns true when a command was submitted.
func handle_click(p: Vector2) -> bool:
	# Refit rows take priority — they sit above the wing-purchase scroll area.
	for ri in _refit_btn_rects.size():
		var entry: Dictionary = _refit_btn_rects[ri]
		if (entry["rect"] as Rect2).has_point(p):
			var item: Dictionary = entry["item"]
			_submit(CommandDataScript.shop_refit(
				int(item["wing_idx"]), String(item["kind"])))
			return true
	# Frame mod buy rows
	for mi in _mod_btn_rects.size():
		var mentry: Dictionary = _mod_btn_rects[mi]
		if not (mentry["rect"] as Rect2).has_point(p):
			continue
		# Ownership / price are checked by the apply path.
		_submit(CommandDataScript.shop_buy_mod(String(mentry["mod_id"])))
		return true
	for wtype: int in _buy_btn_rects:
		if not (_buy_btn_rects[wtype] as Rect2).has_point(p):
			continue
		# Price / bay budget are checked by the apply path.
		_submit(CommandDataScript.shop_buy_wing(wtype))
		return true
	return false


# Route a state-mutating action through the host's command path (see
# command_sink). Without a host, apply it for the local commander directly.
func _submit(cmd) -> void:
	if command_sink.is_valid():
		command_sink.call(cmd)
	else:
		CampaignCmds.apply(cmd, GameManager.local_peer_id, 0)


# ---------------------------------------------------------------------------
# Draw. `rect` is the panel's content area — below the host's tab strip, down
# to the panel's bottom edge — so this file holds no page-layout constant.
# ---------------------------------------------------------------------------

# Purchase-card pitch. Also the wheel's scroll step, so a wheel click always
# lands the list on a row boundary (handle_wheel).
const SHOP_ROW_H := 72.0


func draw_panel(ci: CanvasItem, font: Font, rect: Rect2) -> void:
	var rx: float = rect.position.x
	var ry: float = rect.position.y
	var panel_w: float = rect.size.x
	var panel_bottom: float = rect.end.y
	_buy_btn_rects.clear()
	_refit_btn_rects.clear()
	_mod_btn_rects.clear()
	var bays_total    := GameManager.carrier_bay_count()
	var bays_free     := bays_total - CampaignCmds.bays_used(GameManager)
	var escorts_total := GameManager.carrier_escort_count()
	var escorts_free  := escorts_total - CampaignCmds.escorts_used(GameManager)

	# Header band + status zebra rows (score / free bays / free escorts).
	UIChrome.draw_header_band(ci, font, rx + 6, ry, panel_w - 12, "WING SHOP")
	ry += 24.0
	UIChrome.draw_zebra_row(ci, Rect2(rx + 6, ry, panel_w - 12, 16.0), 0)
	_kv_row(ci, font, rx + 6, ry, panel_w - 12, "SCORE",
		"%d PTS" % GameManager.score, C_ACCENT)
	ry += 16.0
	UIChrome.draw_zebra_row(ci, Rect2(rx + 6, ry, panel_w - 12, 16.0), 1)
	_kv_row(ci, font, rx + 6, ry, panel_w - 12, "FREE BAYS",
		"%d / %d" % [bays_free, bays_total],
		C_WARN if bays_free == 0 else C_TEXT)
	ry += 16.0
	UIChrome.draw_zebra_row(ci, Rect2(rx + 6, ry, panel_w - 12, 16.0), 2)
	_kv_row(ci, font, rx + 6, ry, panel_w - 12, "FREE ESCORTS",
		"%d / %d" % [escorts_free, escorts_total],
		C_WARN if escorts_free == 0 else C_TEXT)
	ry += 22.0

	# REFIT & UPGRADES — per-wing maintenance buys (refill, model, +cap, pilot)
	UIChrome.draw_header_band(ci, font, rx + 6, ry, panel_w - 12, "REFIT & UPGRADES")
	ry += 24.0
	# The availability rule is CampaignCommands' (RefactorPlan 5.2) — the same
	# (wing, kind) pairs refit_cost prices and `refit` accepts. Only the row
	# label is ours.
	var refit_items: Array = CampaignCmds.available_refits(GameManager)
	const REFIT_ROW_H := 26.0
	const REFIT_MAX_ROWS := 6
	if refit_items.is_empty():
		ci.draw_string(font, Vector2(rx + 12, ry + 14),
			"// NO UPGRADES AVAILABLE", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
		ry += 22.0
	else:
		var shown: int = mini(refit_items.size(), REFIT_MAX_ROWS)
		for i in shown:
			var item: Dictionary = refit_items[i]
			var cost: int  = item["cost"]
			var afford     := GameManager.score >= cost
			var hovered    := _refit_hover == i
			var rrow := Rect2(rx + 6, ry, panel_w - 12, REFIT_ROW_H - 2)
			var rbg: Color
			var rbdr: Color
			if hovered and afford:
				rbg  = Color(0.10, 0.38, 0.22, 0.22); rbdr = C_ACCENT
			elif afford:
				rbg  = Color(0.04, 0.08, 0.06, 0.85); rbdr = C_BORDER
			else:
				rbg  = Color(0.03, 0.05, 0.04, 0.7)
				rbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.35)
			ci.draw_rect(rrow, rbg)
			ci.draw_rect(rrow, rbdr, false, 0.8)
			if hovered and afford:
				ci.draw_rect(Rect2(rrow.position.x, rrow.position.y, 2.0, rrow.size.y),
					C_ACCENT)
			var ttxt := C_TEXT if afford else C_DIM
			ci.draw_string(font, Vector2(rx + 12, ry + 16),
				_refit_label(item), HORIZONTAL_ALIGNMENT_LEFT,
				int(panel_w - 110), 10, ttxt)
			var cost_str := "%d" % cost
			var cost_col := C_ACCENT if afford else C_DIM
			var cs_size := font.get_string_size(cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
			ci.draw_string(font, Vector2(rx + panel_w - 38 - cs_size.x, ry + 17),
				cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, cost_col)
			ci.draw_string(font, Vector2(rx + panel_w - 36, ry + 17),
				"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
			_refit_btn_rects.append({"rect": rrow, "item": item})
			ry += REFIT_ROW_H
		if refit_items.size() > shown:
			ci.draw_string(font, Vector2(rx + 12, ry + 12),
				"// +%d more" % (refit_items.size() - shown),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)
			ry += 14.0
		ry += 6.0

	# FRAME MODS — bought once into GameManager.owned_mods, then slotted in
	# the per-wing armory.
	UIChrome.draw_header_band(ci, font, rx + 6, ry, panel_w - 12, "FRAME MODS")
	ry += 24.0
	const MOD_ROW_H := 24.0
	var mod_keys: Array = Weapons.MOD_DEFS.keys()
	for mi in mod_keys.size():
		var mid: String = mod_keys[mi]
		var mdef: Dictionary = Weapons.MOD_DEFS[mid]
		var mcost: int = CampaignCmds.armory_price(GameManager, int(mdef.get("cost", 0)))
		var owned := GameManager.owned_mods.has(mid)
		var afford := GameManager.score >= mcost
		var hovered := _mod_hover == mi
		var mrow := Rect2(rx + 6, ry, panel_w - 12, MOD_ROW_H - 2)
		var mbg: Color
		var mbdr: Color
		if owned:
			mbg = Color(0.04, 0.12, 0.06, 0.7); mbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.6)
		elif hovered and afford:
			mbg = Color(0.10, 0.38, 0.22, 0.22); mbdr = C_ACCENT
		elif afford:
			mbg = Color(0.04, 0.08, 0.06, 0.85); mbdr = C_BORDER
		else:
			mbg = Color(0.03, 0.05, 0.04, 0.7)
			mbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.35)
		ci.draw_rect(mrow, mbg)
		ci.draw_rect(mrow, mbdr, false, 0.8)
		if hovered and afford and not owned:
			ci.draw_rect(Rect2(mrow.position.x, mrow.position.y, 2.0, mrow.size.y),
				C_ACCENT)
		var ttxt := C_TEXT if (afford or owned) else C_DIM
		if owned:
			ttxt = C_DIM
		ci.draw_string(font, Vector2(rx + 12, ry + 10),
			String(mdef["name"]).to_upper(),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 10, ttxt)
		ci.draw_string(font, Vector2(rx + 12, ry + 21),
			String(mdef.get("desc", "")),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		if owned:
			var owned_lbl := "OWNED"
			var ow_w: float = font.get_string_size(owned_lbl,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 10).x
			ci.draw_string(font, Vector2(rx + panel_w - 18 - ow_w, ry + 16),
				owned_lbl, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_GOOD)
		else:
			var cost_str := "%d" % mcost
			var cost_col := C_ACCENT if afford else C_DIM
			var cs_size := font.get_string_size(cost_str,
				HORIZONTAL_ALIGNMENT_LEFT, -1, 11)
			ci.draw_string(font, Vector2(rx + panel_w - 38 - cs_size.x, ry + 16),
				cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, cost_col)
			ci.draw_string(font, Vector2(rx + panel_w - 36, ry + 16),
				"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		_mod_btn_rects.append({"rect": mrow, "mod_id": mid, "cost": mcost})
		ry += MOD_ROW_H
	ry += 6.0

	# PURCHASE WINGS header — separates refit list from new-wing cards
	UIChrome.draw_header_band(ci, font, rx + 6, ry, panel_w - 12, "PURCHASE WINGS")
	ry += 24.0

	# Visible scroll viewport spans from here down to the panel bottom edge.
	var view_top:     float = ry
	var view_h:       float = panel_bottom - view_top
	_shop_visible_rect = Rect2(rx, view_top, panel_w, view_h)

	# The shop offers only the roles the local commander's faction rosters.
	var shop_faction: int = GameManager.faction
	var shop_types: Array = CampaignCmds.shop_wing_types(shop_faction)
	var content_h: float = SHOP_ROW_H * float(shop_types.size())
	# Snap max scroll to a row boundary so the bottom row lands flush at the
	# bottom of the viewport when scrolled all the way down.
	var visible_rows: int = int(floor(view_h / SHOP_ROW_H))
	var hidden_rows:  int = maxi(0, shop_types.size() - visible_rows)
	_shop_max_scroll = float(hidden_rows) * SHOP_ROW_H
	_shop_scroll = clampf(_shop_scroll, 0.0, _shop_max_scroll)

	# One row per wing type, offset by scroll
	var row_idx := 0
	for wtype: int in shop_types:
		var row_y: float = view_top + float(row_idx) * SHOP_ROW_H - _shop_scroll
		row_idx += 1

		var cost: int  = CampaignCmds.wing_cost(shop_faction, wtype)
		var is_cap     := WingData.ESCORT_SLOTS.has(wtype)
		var slots: int = WingData.ESCORT_SLOTS.get(wtype, 0) if is_cap \
			else WingData.BAY_SLOTS.get(wtype, 1)
		var min_class: int = CampaignCmds.WING_MIN_CLASS.get(wtype, 0)
		var class_ok   := int(GameManager.carrier_class) >= min_class
		var can_afford := GameManager.score >= cost
		var has_bays   := (escorts_free >= slots) if is_cap else (bays_free >= slots)
		var can_buy    := can_afford and has_bays and class_ok

		# Only render rows fully inside the viewport. Scroll step is one row,
		# so partial rows never appear.
		if row_y < view_top - 0.5 or row_y + SHOP_ROW_H - 4.0 > panel_bottom + 0.5:
			continue

		var row := Rect2(rx + 6, row_y, panel_w - 12, SHOP_ROW_H - 4)
		var is_hov := _buy_hover == wtype

		# shop-item card chrome — subtle by default, accent on hover when buyable
		var rbg: Color
		var rbdr: Color
		if is_hov and can_buy:
			rbg  = Color(0.10, 0.38, 0.22, 0.22)
			rbdr = C_ACCENT
		elif can_buy:
			rbg  = Color(0.04, 0.08, 0.06, 0.85)
			rbdr = C_BORDER
		else:
			rbg  = Color(0.03, 0.05, 0.04, 0.7)
			rbdr = Color(C_BORDER.r, C_BORDER.g, C_BORDER.b, 0.35)
		ci.draw_rect(row, rbg)
		ci.draw_rect(row, rbdr, false, 0.8)
		# left accent stripe when hovered+buyable
		if is_hov and can_buy:
			ci.draw_rect(Rect2(row.position.x, row.position.y, 2.0, row.size.y), C_ACCENT)

		# Ship icon
		var icon_col := C_ACCENT if can_buy else C_UNAVAIL
		ShipVisuals.draw_icon(ci, shop_faction, CampaignCmds.wing_type_key(wtype), 1,
			Vector2(rx + 22, row_y + SHOP_ROW_H * 0.5 - 2), icon_col, 26.0)

		# Name + role
		var txt_col := C_TEXT if can_buy else C_UNAVAIL
		var wname: String = Factions.hull_name(shop_faction, CampaignCmds.wing_type_key(wtype))
		ci.draw_string(font, Vector2(rx + 40, row_y + 18),
			wname.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 12, txt_col)
		ci.draw_string(font, Vector2(rx + 40, row_y + 32),
			WING_ROLE.get(wtype, ""),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)
		var slot_unit := "ESCORT" if is_cap else "BAY"
		ci.draw_string(font, Vector2(rx + 40, row_y + 46),
			"%d %s%s" % [slots, slot_unit, "S" if slots > 1 else ""],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 8, C_DIM)

		# Cost — right-aligned, hero numeric (size 22), colour-coded by
		# affordability; the BUY button / gating reason sit in the slot below.
		var cost_col := C_DANGER if not can_afford else (C_WARN if not has_bays else C_ACCENT)
		var cost_str := "%d" % cost
		var cost_size := font.get_string_size(cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 22)
		ci.draw_string(font, Vector2(rx + panel_w - 28 - cost_size.x, row_y + 30),
			cost_str, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, cost_col)
		ci.draw_string(font, Vector2(rx + panel_w - 26, row_y + 30),
			"PTS", HORIZONTAL_ALIGNMENT_LEFT, -1, 9, C_DIM)

		# BUY button slot — affordable: C_INTEL transaction button; gated rows
		# render the FULL-SIZE reason in the same slot.
		var slot := Rect2(rx + panel_w - 168.0, row_y + SHOP_ROW_H - 30.0, 154.0, 22.0)
		if can_buy:
			_buy_btn_rects[wtype] = row
			var buy_state: int = 1 if is_hov else 0
			UIChrome.draw_button(ci, font, slot, "[ BUY ]", buy_state, C_INTEL, "", 11)
		else:
			var reason := ""
			var reason_col := C_WARN
			if not class_ok:
				reason = "REQUIRES FLEET CARRIER"; reason_col = C_WARN
			elif not has_bays and can_afford:
				reason = "NO ESCORT SPACE" if is_cap else "NO BAY SPACE"
				reason_col = C_WARN
			else:
				reason = "%d PTS SHORT" % (cost - GameManager.score)
				reason_col = C_DANGER
			# Render as a static disabled-state slab carrying its reason.
			ci.draw_rect(slot, Color(reason_col.r * 0.12, reason_col.g * 0.12,
				reason_col.b * 0.12, 1.0))
			ci.draw_rect(slot, Color(reason_col.r, reason_col.g, reason_col.b, 0.55),
				false, 1.0)
			var rsz := font.get_string_size(reason, HORIZONTAL_ALIGNMENT_LEFT, -1, 10)
			ci.draw_string(font,
				Vector2(slot.position.x + (slot.size.x - rsz.x) * 0.5,
					slot.position.y + 15.0),
				reason, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, reason_col)

	# Scrollbar indicator
	if _shop_max_scroll > 0.0:
		var sb_x: float = rx + panel_w - 5.0
		var sb_track_h: float = view_h
		ci.draw_rect(Rect2(sb_x, view_top, 3.0, sb_track_h), Color(0.06, 0.10, 0.07))
		var thumb_h: float = maxf(20.0, sb_track_h * (view_h / content_h))
		var thumb_y: float = view_top + (sb_track_h - thumb_h) * (_shop_scroll / _shop_max_scroll)
		ci.draw_rect(Rect2(sb_x, thumb_y, 3.0, thumb_h), C_ACCENT)

# Row label for one CampaignCommands.available_refits entry. Presentation only
# — the rule and the price are the command module's; this is the sentence the
# player reads.
func _refit_label(item: Dictionary) -> String:
	var w: WingData = GameManager.wings[int(item["wing_idx"])]
	match String(item["kind"]):
		CampaignCmds.REFIT_REFILL:
			return "[%s] Refill %d->%d craft" % [
				w.type_label(), w.craft_count, w.max_craft]
		CampaignCmds.REFIT_MODEL:
			var to_lbl: String = "Current" if w.model_variant == 1 else "Outdated"
			return "[%s] Model: %s -> %s" % [
				w.type_label(), w.model_label(), to_lbl]
		CampaignCmds.REFIT_PILOT:
			var role_lbl: String = "captain" if w.is_capital() else "pilot"
			return "[%s] Assign replacement %s" % [w.type_label(), role_lbl]
	return w.type_label()


# kv-row per SPRITES.md §14 — dim key on left, body value on right of width w.
# The host draws the same row in its LOADOUT panel; the shared home for the
# recipe is UIChrome, which this pass does not touch.
func _kv_row(ci: CanvasItem, font: Font, x: float, y: float, w: float,
		key: String, value: String, v_col: Color = C_TEXT) -> void:
	ci.draw_string(font, Vector2(x + 12, y + 13),
		key.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_DIM)
	var v_w := font.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
	ci.draw_string(font, Vector2(x + w - v_w - 12, y + 13),
		value, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, v_col)
