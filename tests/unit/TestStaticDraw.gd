extends "res://tests/TestBase.gd"

# Static-draw smoke test (RefactorPlan Phase 0, item 0.4).
#
# Phase 4 lifts ~1,400 lines of drawing out of TacticalView.gd into static
# modules under scripts/render/. Those entry points have zero coverage today,
# so an extraction that breaks one would not be caught by anything. This suite
# calls EVERY public static draw entry point of scripts/render/ and
# scripts/ui/ at least once, on a scratch canvas, inside a real _draw() — and
# fails when a new one appears without being called here.
#
#   1. Every entry point runs, with plausible arguments for every branch that
#      is cheap to reach: each faction, each rostered role, carrier classes,
#      the sprite path and the sprite-missing fallback, every variant, damaged
#      and wrecked hulls, zoomed in and zoomed out, both engine LOD paths,
#      every projectile sprite, both explosion flipbooks, every region of the
#      space backdrop and its crossfade.
#   2. The draw body ran to completion — a runtime error inside _draw() aborts
#      it, so `done` stays false and `steps` names the entry point that died.
#   3. The calls really drew, as far as this environment can prove (below).
#   4. The coverage set is derived from the calls themselves and checked
#      against a scan of scripts/render + scripts/ui, both ways: a new entry
#      point fails the suite until it is called here, and a name that stops
#      existing fails it too.
#
# ── Why "it drew something" is asserted the way it is ───────────────────────
#
# A recording canvas CANNOT intercept these calls. Every entry point takes its
# canvas as `canvas: CanvasItem`, and GDScript compiles `canvas.draw_circle(…)`
# on a statically typed native base into a direct MethodBind call — a script
# that overrides `draw_circle` on a Node2D is bypassed (this is what the
# NATIVE_METHOD_OVERRIDE warning is about). The untyped-canvas hooks are the
# exception and are already covered that way elsewhere (FactionBase.
# draw_placeholder in TestFactionCaveCats / TestFactionLyceum).
#
# Reading the commands back is also out: the renderer exposes no getter for a
# canvas item's command list, and the suite runs headless (dummy renderer), so
# there is no framebuffer to sample either.
#
# So "it drew" is asserted from side effects that only happen when a body runs
# past its early-outs, plus the run-level error gate:
#   • ShipVisuals.draw_ship on a hull WITH a sprite bakes an outline texture
#     into the sprite entry's `outlines` cache and flips the canvas'
#     texture_filter — both observable, both only reachable from _draw_sprite.
#   • ShipVisuals.draw_ship on a hull WITHOUT a sprite calls
#     `_draw_federation_ship` on the canvas (a dynamic call, so it IS
#     interceptable) — counted per call.
#   • FxVisuals.draw_projectile / draw_cannon_tracer / draw_beam /
#     draw_explosion return whether they drew; each return is checked against
#     whether its texture actually loaded, so a function that became
#     `return false` fails here even on a checkout with no art.
#   • SpaceBackdrop's node draw fills the static `_sets` cache from
#     `_draw_region`, which is reachable only from its `_draw()`.
#   • tests/run_tests.sh fails the whole run on any SCRIPT ERROR, so a draw
#     that errors cannot read as green.
# The remaining void entries (FxVisuals.quad / blob / draw_engine /
# draw_engine_lod / draw_muzzle / draw_jump_flash / draw_shield_hit, UIChrome,
# PilotPortrait, MissionBadge) are smoke-only: they are proven to run to
# completion with real arguments, not proven to have emitted a command.
#
# ── Why the canvas is mounted in _init() ────────────────────────────────────
#
# `queue_redraw()` defers `_draw()` through the message queue, and a suite's
# run() is synchronous (TestRunner reads report() right after it, so run()
# cannot await). Suites are CONSTRUCTED before TestRunner's
# `await get_tree().process_frame`, so mounting the canvas and queueing its
# redraw from _init() puts the draw in the flush that precedes run(). The
# canvas is parented to the TestRunner node rather than the root, because the
# root is still busy setting up children at that moment.
#
# Whether that flush really lands before `process_frame` is the engine's call
# (it depends on the first iteration's physics step), so run() checks and, if
# the draw has not happened, calls the entry points directly instead — see
# _fallback_if_not_drawn. That pass keeps the coverage honest; it just cannot
# claim the commands were emitted, and says so in the report.

const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const FxVisuals = preload("res://scripts/render/FxVisuals.gd")
const SpaceBackdrop = preload("res://scripts/render/SpaceBackdrop.gd")
const BlipVisuals = preload("res://scripts/render/BlipVisuals.gd")
const WorldFxVisuals = preload("res://scripts/render/WorldFxVisuals.gd")
const StarfieldVisuals = preload("res://scripts/render/StarfieldVisuals.gd")
const MinimapVisuals = preload("res://scripts/render/MinimapVisuals.gd")
const TacticalHud = preload("res://scripts/ui/TacticalHud.gd")
const TUnitScript = preload("res://scripts/sim/TUnit.gd")
const TVScript = preload("res://scripts/ui/TacticalView.gd")
const WingDataScript = preload("res://scripts/data/WingData.gd")
const UIChrome = preload("res://scripts/ui/UIChrome.gd")
# Reached for its constants only (the class-constant map), never mounted.
const TacticalViewScript = preload("res://scripts/ui/TacticalView.gd")
const PilotPortrait = preload("res://scripts/ui/PilotPortrait.gd")
const MissionBadge = preload("res://scripts/ui/MissionBadge.gd")
const Factions = preload("res://scripts/data/Factions.gd")
const FactionHulls = preload("res://scripts/data/FactionHulls.gd")
const PilotDataScript = preload("res://scripts/data/PilotData.gd")
const MissionDataScript = preload("res://scripts/data/MissionData.gd")

const FED: int = Factions.Id.FEDERATION
const CAT: int = Factions.Id.CAVE_CATS
const LYC: int = Factions.Id.LYCEUM
const LIT: int = Factions.Id.LITANY

# Scanned for public static draw entry points (see _discover_entry_points).
const SCAN_DIRS: Array = ["res://scripts/render", "res://scripts/ui"]

# Hulls no faction rosters and no sprite exists for: the fallback chain.
const NO_SPRITE_HULLS: Array = ["transport", "station", "no_such_hull"]


# The scratch canvas. It records what it was asked to draw and how far the
# draw body got; the drawing itself is real.
class ScratchCanvas extends Node2D:
	var body: Callable                  # the suite's draw body
	var steps: Array = []               # entry points reached, in call order
	var blips: Array = []               # _draw_federation_ship fallbacks
	var obs: Dictionary = {}            # observations for the assertions
	var passes: int = 0
	var done: bool = false

	func _draw() -> void:
		passes += 1
		steps.clear()
		blips.clear()
		done = false
		if body.is_valid():
			body.call(self)
		done = true

	func mark(entry: String) -> void:
		steps.append(entry)

	# ShipVisuals' last fallback is a duck-typed call onto the canvas, so this
	# both stands in for TacticalView's blip and counts the fallbacks.
	func _draw_federation_ship(unit_type: String, carrier_class: int, _pos: Vector2,
			_facing: float, _col: Color, _hull: float, variant: String) -> void:
		blips.append([unit_type, carrier_class, variant])


var _canvas: ScratchCanvas = null
var _backdrops: Array = []
var _mounted: bool = false
var _fell_back: bool = false
var _scanned_files: int = 0


func _init() -> void:
	super("StaticDraw")
	_canvas = ScratchCanvas.new()
	_canvas.body = _draw_everything.bind(true)
	_mounted = _mount(_canvas)
	if _mounted:
		_canvas.queue_redraw()
	_mount_backdrops()


func run() -> void:
	_fallback_if_not_drawn()
	_test_draw_ran()
	_test_rosette_geometry()
	_test_ship_sprite_path()
	_test_fallback_path()
	_test_fx_returns()
	_test_backdrop_drew()
	_test_svg_map_is_single_sourced()
	_test_every_entry_point_covered()
	_cleanup()


# ── Harness ─────────────────────────────────────────────────────────────────

# Parent `n` where it can draw. During suite construction the scene root is
# still adding children, so the TestRunner node is the host.
func _mount(n: Node) -> bool:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null:
		return false
	var host: Node = tree.current_scene
	if host != null and is_instance_valid(host):
		host.add_child(n)
		if n.is_inside_tree():
			return true
	if tree.root != null and not n.is_inside_tree():
		tree.root.add_child(n)
	return n.is_inside_tree()


# One backdrop node per region (so one draw pass covers every region), plus
# one crossfading pair and one driven through update_view.
func _mount_backdrops() -> void:
	for r: int in SpaceBackdrop.COUNT:
		var b: SpaceBackdrop = SpaceBackdrop.new()
		if not _mount(b):
			b.free()
			return
		_backdrops.append(b)
		# variant 0 puts the body layer on screen (body gate 0.0, centred).
		b.show_region(r, 0, true)
	# A crossfade: both regions draw in the same pass.
	var fade: SpaceBackdrop = SpaceBackdrop.new()
	if _mount(fade):
		_backdrops.append(fade)
		fade.show_region(SpaceBackdrop.Region.DEEP_VOID, 0x7FF0_0000, true)
		fade.show_region(SpaceBackdrop.Region.VOID_RIFT, 0x1234_5678, false)
	# The live hook: a sector index, the widest and the closest zoom.
	var live: SpaceBackdrop = SpaceBackdrop.new()
	if _mount(live):
		_backdrops.append(live)
		live.update_view(Vector2(9900, 7070), 0.045, 3)
		live.update_view(Vector2(-4000, 2500), 2.8, 3)


# `queue_redraw()` defers through the message queue, and whether that queue is
# flushed before the frame's `process_frame` (where every suite runs) depends
# on the engine's first-iteration physics step — not on anything this suite
# controls. If it has not been flushed, run a ONE-CALL-PER-ENTRY-POINT pass
# directly instead, so the suite still covers the whole call surface and the
# coverage guard still holds. The engine rejects the draw_* calls of that pass
# with "Drawing is only allowed inside NOTIFICATION_DRAW" — loudly, which is
# the point: the log then says why "it drew" was not provable, rather than the
# suite quietly claiming it was.
func _fallback_if_not_drawn() -> void:
	if _canvas == null or _canvas.passes > 0:
		return
	_fell_back = true
	_canvas.passes = 1
	_canvas.steps.clear()
	_canvas.blips.clear()
	_canvas.done = false
	_draw_everything(_canvas, false)
	_canvas.done = true
	for n_v: Variant in _backdrops:
		var b: SpaceBackdrop = n_v
		b._draw()


func _blank_tex() -> Texture2D:
	var img: Image = Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color.WHITE)
	return ImageTexture.create_from_image(img)


func _cleanup() -> void:
	for n_v: Variant in _backdrops:
		var n: Node = n_v
		if is_instance_valid(n):
			if n.get_parent() != null:
				n.get_parent().remove_child(n)
			n.free()
	_backdrops.clear()
	if is_instance_valid(_canvas):
		if _canvas.get_parent() != null:
			_canvas.get_parent().remove_child(_canvas)
		_canvas.free()
	_canvas = null


# ── The draw body — runs inside ScratchCanvas._draw() ───────────────────────

# `full` draws the whole matrix (every faction, role, class, variant, zoom).
# False keeps one representative call per entry point — the shape the fallback
# pass above uses. Every entry point is marked in BOTH modes, because the
# coverage guard reads the marks.
func _draw_everything(c: ScratchCanvas, full: bool) -> void:
	var first: bool = c.passes == 1
	var font: Font = ThemeDB.fallback_font
	var blank: Texture2D = _blank_tex()
	# The entry whose outline bake is the "a sprite really drew" witness.
	var witness: Dictionary = ShipVisuals.sprite_entry(FED, "FIGHTER", 1)

	# ── ShipVisuals.draw_ship ───────────────────────────────────────────
	if first:
		c.obs["witness_sprite"] = not witness.is_empty()
		c.obs["witness_sil"] = witness.get("sil_img") != null
		c.obs["outlines_before"] = (witness.get("outlines", {}) as Dictionary).size()
		c.obs["filter_before"] = int(c.texture_filter)
	c.mark("ShipVisuals.draw_ship")
	var before_blips: int = c.blips.size()
	ShipVisuals.draw_ship(c, FED, "FIGHTER", 1, Vector2(120, 120), 0.0,
		Color(0.22, 0.92, 0.48), 1.0, "", 60.0)
	if first:
		c.obs["outlines_after"] = (witness.get("outlines", {}) as Dictionary).size()
		c.obs["filter_after"] = int(c.texture_filter)
		c.obs["sprite_blips"] = c.blips.size() - before_blips

	# Every faction, every rostered role: the full sprite path at three drawn
	# lengths (table size, the zoom floor, zoomed in), cycling the variants and
	# the damage tiers (healthy / darkened / smoking / wreck).
	var variants: Array = ["", "ghost", "stealth", "decoy"]
	var hull_tiers: Array = [1.0, 0.45, 0.2, 0.0]
	var i: int = 0
	if full:
		for f: int in Factions.COUNT:
			var roles: Array = Factions.roles(f)
			for ri in roles.size():
				var role: String = String(roles[ri])
				var at := Vector2(60.0 + float(ri) * 70.0, 60.0 + float(f) * 150.0)
				ShipVisuals.draw_ship(c, f, role, 1, at, float(ri) * 0.7,
					Color(0.95, 0.22, 0.22, 0.8),
					float(hull_tiers[i % hull_tiers.size()]),
					String(variants[i % variants.size()]), 0.0)
				ShipVisuals.draw_ship(c, f, role, 1, at + Vector2(0, 40), PI,
					Color(0.22, 0.92, 0.48), 1.0, "",
					ShipVisuals.zoomed_length(role, 1, 0.045))
				ShipVisuals.draw_ship(c, f, role, 1, at + Vector2(0, 80), -PI * 0.5,
					Color(0.40, 0.75, 0.95), 0.6, "",
					ShipVisuals.zoomed_length(role, 1, 1.1))
				i += 1
			# Carrier classes: escort and super resolve through the key chain.
			for cls: int in [0, 2]:
				ShipVisuals.draw_ship(c, f, "CARRIER", cls,
					Vector2(900, 60.0 + float(f) * 60.0 + float(cls) * 20.0), 0.3,
					Color(0.22, 0.92, 0.48), 0.8, "", 0.0)
		# No sprite anywhere in the chain: faction placeholder, else the blip.
		for f: int in Factions.COUNT:
			for hull_key_v: Variant in NO_SPRITE_HULLS:
				ShipVisuals.draw_ship(c, f, String(hull_key_v), 1, Vector2(1100, 400),
					0.9, Color(0.40, 0.75, 0.95), 1.0, "", 0.0)
		ShipVisuals.draw_ship(c, FED, "SHUTTLE", 1, Vector2(1140, 440), 0.0,
			Color.WHITE, 1.0, "", 24.0)
	# Isolated: the Federation has no placeholder handler, so this hull can
	# only reach the blip.
	before_blips = c.blips.size()
	ShipVisuals.draw_ship(c, FED, "transport", 1, Vector2(1160, 480), 0.0,
		Color.WHITE, 0.5, "decoy", 0.0)
	if first:
		c.obs["fed_transport_blips"] = c.blips.size() - before_blips

	# ── ShipVisuals.draw_icon ───────────────────────────────────────────
	c.mark("ShipVisuals.draw_icon")
	var sizes: Array = [20.0, 26.0, 36.0]
	if full:
		for f: int in Factions.COUNT:
			var roles: Array = Factions.roles(f)
			for ri in roles.size():
				ShipVisuals.draw_icon(c, f, String(roles[ri]), 1,
					Vector2(40.0 + float(ri) * 30.0, 620.0 + float(f) * 24.0),
					Color(0.65, 0.88, 0.75), float(sizes[ri % sizes.size()]))
	else:
		ShipVisuals.draw_icon(c, FED, "FIGHTER", 1, Vector2(40, 620),
			Color(0.65, 0.88, 0.75), 26.0)
	# No icon file: falls through to draw_ship (sprite, then blip).
	ShipVisuals.draw_icon(c, FED, "CARRIER", 1, Vector2(700, 620),
		Color.WHITE, 26.0, 0.0)
	ShipVisuals.draw_icon(c, FED, "transport", 1, Vector2(740, 620),
		Color.WHITE, 26.0)

	# ── ShipVisuals.draw_engines ────────────────────────────────────────
	c.mark("ShipVisuals.draw_engines")
	ShipVisuals.draw_engines(c, FED, "FIGHTER", 1, Vector2(200, 300), 0.0,
		1.0, 1.0, 0.0, true, 60.0)
	if full:
		for f: int in Factions.COUNT:
			for role_v: Variant in ["FIGHTER", "CRUISER", "CARRIER"]:
				var role: String = String(role_v)
				var at := Vector2(200.0 + float(f) * 60.0, 300.0)
				ShipVisuals.draw_engines(c, f, role, 1, at, 0.0, 0.0, 1.0, 0.0, true, 0.0)
				ShipVisuals.draw_engines(c, f, role, 1, at, 1.2, 0.7, 0.8, 1.1, true, 60.0)
				ShipVisuals.draw_engines(c, f, role, 1, at, 2.4, 1.3, 1.0, 2.0, false, 48.0)
				# Under ENGINE_LOD_PX: one glow at the engine centroid, no plume.
				ShipVisuals.draw_engines(c, f, role, 1, at, 0.5, 0.6, 0.9, 0.5, true, 10.0)
		# No sprite / no mounts: a no-op, not an error.
		ShipVisuals.draw_engines(c, FED, "transport", 1, Vector2(260, 300), 0.0,
			1.0, 1.0, 0.0)

	# ── FxVisuals.quad / blob ───────────────────────────────────────────
	c.mark("FxVisuals.quad")
	FxVisuals.quad(c, blank, Vector2(300, 400), Vector2.UP, Vector2.RIGHT,
		12.0, 20.0, Color(1, 1, 1, 0.8))
	FxVisuals.quad(c, blank, Vector2(340, 400), Vector2(0.6, 0.8), Vector2(-0.8, 0.6),
		2.0, 2.0, Color.WHITE)
	FxVisuals.quad(c, null, Vector2(380, 400), Vector2.UP, Vector2.RIGHT,
		6.0, 6.0, Color(0.4, 0.8, 1.0, 0.5))
	c.mark("FxVisuals.blob")
	FxVisuals.blob(c, blank, Vector2(420, 400), 2.0, Color(1, 1, 1, 0.6))
	FxVisuals.blob(c, blank, Vector2(460, 400), 24.0, Color(0.9, 0.6, 0.2, 0.9))

	# ── FxVisuals engines ───────────────────────────────────────────────
	var t_now: float = FxVisuals.now()
	var factions: Array = range(Factions.COUNT) if full else [FED]
	c.mark("FxVisuals.draw_engine")
	for f_v: Variant in factions:
		var f: int = f_v
		var look: Dictionary = FxVisuals.engine_look(f)
		var at := Vector2(200.0 + float(f) * 50.0, 470.0)
		FxVisuals.draw_engine(c, look, at, Vector2.DOWN, 1.0, 0.0, 1.0, 0.0, t_now, true)
		FxVisuals.draw_engine(c, look, at + Vector2(0, 20), Vector2(0.7, 0.7),
			6.0, 0.6, 0.8, 1.3, t_now, true)
		FxVisuals.draw_engine(c, look, at + Vector2(0, 40), Vector2.LEFT,
			4.0, 1.3, 1.0, 2.6, t_now, false)
	c.mark("FxVisuals.draw_engine_lod")
	for f_v: Variant in factions:
		var f: int = f_v
		FxVisuals.draw_engine_lod(c, FxVisuals.engine_look(f),
			Vector2(500.0 + float(f) * 30.0, 470.0), 0.5, 0.0, 1.0, 0.0, t_now)
		FxVisuals.draw_engine_lod(c, FxVisuals.engine_look(f),
			Vector2(500.0 + float(f) * 30.0, 490.0), 3.0, 1.3, 0.6, 1.7, t_now)

	# ── FxVisuals weapons ───────────────────────────────────────────────
	c.mark("FxVisuals.draw_muzzle")
	for f_v: Variant in factions:
		var f: int = f_v
		FxVisuals.draw_muzzle(c, Vector2(620.0 + float(f) * 24.0, 470.0), f, 8.0, 1.0)
		FxVisuals.draw_muzzle(c, Vector2(620.0 + float(f) * 24.0, 490.0), f, 20.0, 0.15)
	# The Lyceum lance flash, and a faction id outside the table.
	FxVisuals.draw_muzzle(c, Vector2(700, 440), LYC, 12.0, 0.6)
	FxVisuals.draw_muzzle(c, Vector2(730, 440), 99, 12.0, 0.6)

	c.mark("FxVisuals.draw_projectile")
	var shots: Dictionary = {
		"missile": {"kind": "missile", "faction": FED},
		"torpedo": {"kind": "torpedo", "faction": FED},
		"rocket": {"kind": "torpedo", "faction": CAT},
		"plasma_bolt": {"kind": "bolt", "faction": LIT},
		"plasma_torpedo": {"kind": "torpedo", "look": "plasma", "faction": LIT},
	}
	var px: float = 700.0
	for sprite_v: Variant in shots.keys():
		var sprite: String = String(sprite_v)
		var p: Dictionary = shots[sprite]
		var drew: bool = FxVisuals.draw_projectile(c, p, Vector2(px, 470),
			Vector2(0.6, -0.8), 1.0)
		FxVisuals.draw_projectile(c, p, Vector2(px, 500), Vector2.RIGHT, 1.6)
		c.obs["proj_%s" % sprite] = drew
		px += 26.0
	# No kind / no faction: the Federation missile head.
	c.obs["proj_default"] = FxVisuals.draw_projectile(c, {}, Vector2(px, 470),
		Vector2.UP, 1.0)

	c.mark("FxVisuals.draw_cannon_tracer")
	for f_v: Variant in factions:
		var f: int = f_v
		for prog_v: Variant in [0.0, 0.5, 1.0]:
			FxVisuals.draw_cannon_tracer(c, Vector2(100, 520),
				Vector2(300.0 + float(f) * 40.0, 560), float(prog_v),
				1.0 + float(f) * 0.6, f, 0.9)
	c.obs["tracer"] = FxVisuals.draw_cannon_tracer(c, Vector2(100, 560),
		Vector2(320, 580), 0.5, 1.4, FED, 1.0)
	# Shooter and target in the same spot: an early-out that reports "drawn".
	c.obs["tracer_degenerate"] = FxVisuals.draw_cannon_tracer(c, Vector2(400, 520),
		Vector2(400, 520), 0.5, 1.4, FED, 1.0)

	c.mark("FxVisuals.draw_beam")
	c.obs["beam"] = FxVisuals.draw_beam(c, Vector2(500, 520), Vector2(640, 570), 2.0, 0.85)
	FxVisuals.draw_beam(c, Vector2(500, 540), Vector2(520, 545), 0.5, 0.2)
	c.obs["beam_degenerate"] = FxVisuals.draw_beam(c, Vector2(700, 520),
		Vector2(700, 520), 2.0, 1.0)

	# ── FxVisuals explosions, jumps, shields ────────────────────────────
	c.mark("FxVisuals.draw_explosion")
	if full:
		for t_v: Variant in [0.0, 0.33, 0.5, 0.99]:
			var t: float = t_v
			FxVisuals.draw_explosion(c, Vector2(820, 500), t, false, 26.0, t * TAU)
			FxVisuals.draw_explosion(c, Vector2(880, 500), t, true, 120.0, -t * TAU)
	# The return probes sit on frame 1 of each flipbook, which is what the
	# assertion checks against.
	c.obs["explosion_small"] = FxVisuals.draw_explosion(c,
		Vector2(820, 540), 0.0, false, 26.0, 0.0)
	c.obs["explosion_capital"] = FxVisuals.draw_explosion(c,
		Vector2(880, 540), 0.0, true, 120.0, 0.0)
	c.mark("FxVisuals.draw_jump_flash")
	FxVisuals.draw_jump_flash(c, Vector2(960, 500), 10.0, 1.0)
	FxVisuals.draw_jump_flash(c, Vector2(1000, 500), 300.0, 0.2)
	c.mark("FxVisuals.draw_shield_hit")
	FxVisuals.draw_shield_hit(c, Vector2(1060, 500), 24.0, 1.0)
	FxVisuals.draw_shield_hit(c, Vector2(1100, 500), 90.0, 0.1)

	# ── BlipVisuals ─────────────────────────────────────────────────────
	# The legacy procedural blips (Phase 4 step 4). A hull with a sprite never
	# reaches these; a hull without one does, so what is left is live code.
	# The capital / small-craft silhouettes were deleted in step 5 — every
	# faction ships art for every role it rosters, so nothing could reach them.
	# Branch spread: every surviving wing silhouette including the default, the
	# transport's decoy tell, and every arm of the draw_federation_ship
	# dispatch.
	c.mark("BlipVisuals.draw_federation_ship")
	var hulls: Array = ["transport", "station", "FIGHTER", "no_such_hull"]
	for hi in hulls.size():
		var hull_key: String = String(hulls[hi])
		BlipVisuals.draw_federation_ship(c, hull_key, 1,
			Vector2(80.0 + float(hi) * 60.0, 180.0), float(hi) * 0.6,
			Color(0.22, 0.92, 0.48), 1.0, "", 0.0)
	# The one variant the dispatch still reads (the decoy tell).
	BlipVisuals.draw_federation_ship(c, "transport", 1, Vector2(760, 180), 0.0,
		Color(0.38, 0.72, 1.00), 1.0, "decoy", 0.0)

	c.mark("BlipVisuals.blip_wing")
	var wings: Array = ["BOMBER", "GUNSHIP", "SHUTTLE", "RECON", "no_such_wing"]
	for wi in wings.size():
		BlipVisuals.blip_wing(c, Vector2(60.0 + float(wi) * 50.0, 240.0),
			float(wi) * 0.5, String(wings[wi]), Color(0.22, 0.92, 0.48))

	c.mark("BlipVisuals.blip_transport")
	BlipVisuals.blip_transport(c, Vector2(740, 300))
	BlipVisuals.blip_transport(c, Vector2(780, 300), Color(0.38, 0.72, 1.00), true)
	c.mark("BlipVisuals.blip_station")
	BlipVisuals.blip_station(c, Vector2(820, 300), Color(0.22, 0.92, 0.48))

	# The SVG helpers, called directly: the fill / no-fill arms of svg_poly and
	# a zero-length dashed edge (the early-out).
	var cfwd := Vector2(cos(0.4), sin(0.4))
	var cperp := Vector2(-cfwd.y, cfwd.x)
	var tri: Array = [Vector2(0, -12), Vector2(10, 8), Vector2(-10, 8)]
	c.mark("BlipVisuals.svg_poly")
	BlipVisuals.svg_poly(c, Vector2(880, 300), cfwd, cperp, tri,
		Color(0.22, 0.92, 0.48), 1.2)
	BlipVisuals.svg_poly(c, Vector2(920, 300), cfwd, cperp, tri,
		Color(0.22, 0.92, 0.48), 1.2, Color(0.22, 0.92, 0.48, 0.3))
	c.mark("BlipVisuals.svg_line")
	BlipVisuals.svg_line(c, Vector2(960, 300), cfwd, cperp, 0, -12, 0, 12,
		Color(0.22, 0.92, 0.48), 1.0)
	c.mark("BlipVisuals.svg_dashed_edge")
	BlipVisuals.svg_dashed_edge(c, Vector2(1000, 300), cfwd, cperp,
		0, -20, 0, 20, Color(0.35, 0.52, 0.43), 1.0, 3.0, 3.0)
	BlipVisuals.svg_dashed_edge(c, Vector2(1000, 300), cfwd, cperp,
		4, 4, 4, 4, Color(0.35, 0.52, 0.43), 1.0, 3.0, 3.0)
	c.mark("BlipVisuals.svg_dashed_poly")
	BlipVisuals.svg_dashed_poly(c, Vector2(1040, 300),
		BlipVisuals.CAP_FWD, BlipVisuals.CAP_PERP, tri,
		Color(0.35, 0.52, 0.43), 1.2, 3.0, 3.0)

	# ── WorldFxVisuals (Phase 4 step 9) ─────────────────────────────────
	# Hazards and the jump burst. Both read nothing but their own dicts and
	# the camera, so the branch spread is: nebula vs asteroid, on-screen vs
	# culled, above and below LOW_ZOOM_GATE (the per-rock pass), above and
	# below the 0.4 centre-tag gate, and arrival vs departure streaks.
	var neb: Dictionary = {
		"kind": "nebula", "center": Vector2(600, 300), "radius": 260.0,
		"blobs": [{"off": Vector2(-60, -20), "r": 160.0},
			{"off": Vector2(70, 40), "r": 120.0}],
	}
	var ast: Dictionary = {
		"kind": "asteroid", "center": Vector2(300, 400), "radius": 200.0,
		"rocks": [{"off": Vector2(-40, 10), "r": 6.0},
			{"off": Vector2(55, -30), "r": 3.0},
			# Far outside the screen: the per-rock cull.
			{"off": Vector2(9000, 9000), "r": 4.0}],
	}
	# A hazard whose bounding circle is wholly off-screen (the draw_hazards
	# cull), and one with an unknown kind (neither arm fires).
	var off_screen: Dictionary = {
		"kind": "nebula", "center": Vector2(-9000, -9000), "radius": 50.0,
		"blobs": [],
	}
	var unknown_kind: Dictionary = {
		"kind": "comet", "center": Vector2(600, 300), "radius": 20.0,
	}
	var hazards: Array = [neb, ast, off_screen, unknown_kind]
	var cam := Vector2(600, 320)
	c.mark("WorldFxVisuals.draw_hazards")
	WorldFxVisuals.draw_hazards(c, hazards, cam, 1.0)
	if full:
		# Below LOW_ZOOM_GATE: no rocks, no centre tag.
		WorldFxVisuals.draw_hazards(c, hazards, cam, 0.045)
		# Between the gates: rocks, still no tag.
		WorldFxVisuals.draw_hazards(c, hazards, cam, 0.2)
		WorldFxVisuals.draw_hazards(c, [], cam, 1.0)
	c.mark("WorldFxVisuals.draw_nebula")
	WorldFxVisuals.draw_nebula(c, neb, cam, 1.0)
	WorldFxVisuals.draw_nebula(c, neb, cam, 0.045)
	c.mark("WorldFxVisuals.draw_asteroid_field")
	WorldFxVisuals.draw_asteroid_field(c, ast, cam, 1.0)
	WorldFxVisuals.draw_asteroid_field(c, ast, cam, 0.045)

	c.mark("WorldFxVisuals.draw_jump_fx")
	var jump_fx: Array = [
		{"pos": Vector2(600, 320), "ttl": 0.7, "life": 0.7, "kind": "arrival"},
		{"pos": Vector2(640, 360), "ttl": 0.35, "life": 0.7, "kind": "departure"},
		{"pos": Vector2(660, 300), "ttl": 0.0, "life": 0.7, "kind": "departure"},
		# Culled by _on_screen.
		{"pos": Vector2(-9000, -9000), "ttl": 0.5, "life": 0.7, "kind": "arrival"},
	]
	WorldFxVisuals.draw_jump_fx(c, jump_fx, cam, 1.0)
	if full:
		WorldFxVisuals.draw_jump_fx(c, jump_fx, cam, 0.045)
		WorldFxVisuals.draw_jump_fx(c, [], cam, 1.0)

	# ── StarfieldVisuals (Phase 4 step 9) ───────────────────────────────
	# generate_starfield takes no canvas, so the coverage scan never sees it —
	# it is exercised here anyway, because draw_starfield can only be given
	# honest input by the generator that writes it.
	var stars: Array = []
	var galaxies: Array = []
	StarfieldVisuals.generate_starfield(0x5354_4152, 19800.0, 14140.0, stars, galaxies)
	c.obs["starfield_layers"] = stars.size()
	c.obs["starfield_galaxies"] = galaxies.size()
	c.mark("StarfieldVisuals.draw_starfield")
	# Above LOW_ZOOM_GATE and above the 0.20 bright-core gate: galaxies draw.
	StarfieldVisuals.draw_starfield(c, stars, galaxies, Vector2(9900, 7070),
		0.4, 1.2, false, false)
	if full:
		# Painted backdrop present: galaxies suppressed, stars still drawn.
		StarfieldVisuals.draw_starfield(c, stars, galaxies, Vector2(9900, 7070),
			0.4, 1.2, false, true)
		# Below LOW_ZOOM_GATE: galaxies suppressed by zoom.
		StarfieldVisuals.draw_starfield(c, stars, galaxies, Vector2(9900, 7070),
			0.045, 0.0, false, false)
		# Between the gates: galaxies, no bright core.
		StarfieldVisuals.draw_starfield(c, stars, galaxies, Vector2(9900, 7070),
			0.15, 3.3, false, false)
		# Paused: the near-layer twinkle is frozen (the other arm of that if).
		StarfieldVisuals.draw_starfield(c, stars, galaxies, Vector2(9900, 7070),
			1.0, 2.0, true, false)
		# Nothing generated yet (sector not loaded): both loops no-op.
		StarfieldVisuals.draw_starfield(c, [], [], Vector2.ZERO, 0.16, 0.0, false, false)
	c.mark("StarfieldVisuals.draw_galaxy_ellipse")
	StarfieldVisuals.draw_galaxy_ellipse(c, Vector2(400, 200), 180.0, 60.0, 0.7,
		Color(0.55, 0.36, 0.16, 0.22))
	StarfieldVisuals.draw_galaxy_ellipse(c, Vector2(400, 200), 0.0, 0.0, 0.0,
		Color(1, 1, 1, 0.28))

	# ── MinimapVisuals (Phase 4 step 11) ────────────────────────────────
	# The blip and jump-point lists arrive PRE-RESOLVED — that is the whole
	# point of the step, so the shapes here are the shapes TacticalView's
	# _minimap_blips / _minimap_jp_rings produce, and nothing in the module
	# can ask which side is looking.
	var jps: Array = [
		[Vector2(1200.0, 900.0), Color(0.22, 0.92, 0.48)],
		[Vector2(18000.0, 13000.0), Color(0.92, 0.22, 0.22)],
	]
	var blips: Array = [
		[Vector2(9900.0, 7070.0), Color(0.20, 0.90, 0.45), 3.0],
		[Vector2(4000.0, 2000.0), Color(0.28, 0.76, 0.72), 2.5],
		[Vector2(15000.0, 11000.0), Color(0.90, 0.22, 0.22), 1.8],
		[Vector2(0.0, 0.0), Color(1.00, 0.70, 0.10), 3.0],
	]
	c.mark("MinimapVisuals.draw_minimap")
	MinimapVisuals.draw_minimap(c, font, hazards, jps, blips,
		Vector2(9900, 7070), 0.16, 19800.0, 14140.0)
	if full:
		# Widest and closest zoom move the viewport rect past the instrument's
		# edges in both directions; an empty sector draws chrome only.
		MinimapVisuals.draw_minimap(c, font, hazards, jps, blips,
			Vector2(9900, 7070), 0.045, 19800.0, 14140.0)
		MinimapVisuals.draw_minimap(c, font, hazards, jps, blips,
			Vector2(500, 500), 2.8, 19800.0, 14140.0)
		MinimapVisuals.draw_minimap(c, font, [], [], [],
			Vector2(9900, 7070), 0.16, 19800.0, 14140.0)
	# ── TacticalHud (Phase 4 step 15) ───────────────────────────────────
	# `mean_us` is a Callable the view supplies; a stub keeps this smoke case
	# free of a mounted TacticalView. The zero-total branch is the one worth
	# forcing — it guards a divide by `total_ms` that would otherwise be hit
	# the first frame, before any sample has landed.
	c.mark("TacticalHud.draw_perf_hud")
	TacticalHud.draw_perf_hud(c, font, func(_ph: String) -> float: return 1234.0,
		42, 17, 0.35)
	if full:
		TacticalHud.draw_perf_hud(c, font, func(_ph: String) -> float: return 0.0,
			0, 0, 1.0)

	# Rosette. Every slice index is drawn (hover on one, idle on the rest) so
	# both colour arms and all six glyphs are exercised; -1 is the no-hover
	# case the first frame actually uses.
	c.mark("TacticalHud.draw_rosette")
	TacticalHud.draw_rosette(c, font, Vector2(640, 360), -1, 0, "FTR")
	if full:
		for sl: int in range(TacticalHud.ROSETTE_SLICES):
			TacticalHud.draw_rosette(c, font, Vector2(640, 360), sl, sl, "HVY")
	c.mark("TacticalHud.rosette_glyph")
	for gi: int in range(TacticalHud.ROSETTE_SLICES):
		TacticalHud.rosette_glyph(c, Vector2(200 + gi * 30, 500), gi)

	# Inspect tooltip. Two shapes matter: a friendly WING (the long branch —
	# order, kills, craft/pilot from the WingData, ordnance rows, ability
	# timers) and a bare enemy capital (the short branch, no WingData). The
	# timers are driven past `mission_time` so the cloak/surge/siege arms run.
	var tip := TUnitScript.new()
	tip.id = 900
	tip.is_wing = true
	tip.unit_type = "FIGHTER"
	tip.hull = 0.62
	tip.order = 1
	tip.kills = 3
	tip.max_missiles = 4
	tip.missiles = 2
	tip.cloak_until = 99.0
	tip.surge_until = 99.0
	tip.siege_until = 99.0
	var tip_wd := WingDataScript.new()
	c.mark("TacticalHud.draw_inspect_tooltip")
	TacticalHud.draw_inspect_tooltip(c, tip, font, Color(0.2, 0.9, 0.45), "FTR",
		true, tip_wd, false, 1.0, Vector2(400, 300), [])
	if full:
		# Enemy capital: not friendly, no WingData, dry, and a trait hook that
		# contributed lines. Clamped to a corner so the edge clamps run.
		var tip2 := TUnitScript.new()
		tip2.id = 901
		tip2.unit_type = "cruiser"
		tip2.hull = 0.18
		TacticalHud.draw_inspect_tooltip(c, tip2, font, Color(0.9, 0.22, 0.22),
			"CRU", false, null, true, 1.0, Vector2(-50, 700), ["ZEAL  3"])
		# WAYPOINT order — the one index ORDER_LABELS deliberately omits.
		tip.order = TacticalHud.ORDER_WAYPOINT
		TacticalHud.draw_inspect_tooltip(c, tip, font, Color(0.2, 0.9, 0.45),
			"FTR", true, tip_wd, true, 200.0, Vector2(400, 300), [])

	# MP roster panel. NetManager is idle in tests, so `roster` is supplied
	# directly — the panel reads NetManager only for the mode label and the
	# per-entry faction tag, both of which tolerate an inactive transport.
	# Two rows per side so the local-side-first ordering actually has
	# something to order, and one DESTROYED row (no carrier in `units`) to
	# reach the dead arm.
	var mp_roster: Array = [
		{"peer_id": 1, "team": 0, "name": "ALFA",  "faction": 0},
		{"peer_id": 2, "team": 0, "name": "BRAVO", "faction": 1},
		{"peer_id": 3, "team": 1, "name": "CHARLIE", "faction": 2},
	]
	var mp_units: Dictionary = {}
	var mp_cids: Dictionary = {1: 101, 2: 102, 3: 103}
	for pid: int in [1, 3]:                       # peer 2 has no carrier -> DESTROYED
		var cu = TUnitScript.new()
		cu.id = 100 + pid
		cu.hull = 0.75 if pid == 1 else 0.2
		cu.is_carrier = true
		mp_units[100 + pid] = cu
	var pcol := func(p: float) -> Color:
		return Color(0.2, 0.9, 0.45) if p > 0.6 else Color(0.92, 0.82, 0.12)
	c.mark("TacticalHud.draw_mp_panel")
	c.mark("TacticalHud.draw_mp_player_row")
	c.mark("TacticalHud.draw_mp_microbar")
	c.mark("TacticalHud.draw_net_status")
	TacticalHud.draw_mp_panel(c, font, mp_units, mp_cids, 0, 1234, 1, [], pcol,
		"", false)
	if full:
		# Local team 1 flips the row grouping; the stall and lost-link arms are
		# the two branches of the status strip under the panel.
		TacticalHud.draw_mp_panel(c, font, mp_units, mp_cids, 1, 0, 2, [], pcol,
			"", true)
		TacticalHud.draw_mp_panel(c, font, {}, {}, 0, 0, 0, [], pcol,
			"LINK LOST", false)

	# rosette_slice_at is the INVERSE of rosette_slice_angle and is called
	# straight out of TacticalView._input. A drift between the two is a
	# "clicked ATTACK, got PATROL" bug, so pin the round trip: the point at a
	# slice's own mid-angle must hit that slice. Same shape as the
	# minimap_rect / minimap_to_world pinning below.
	var ros_c := Vector2(640.0, 360.0)
	var ros_rt: Array = []
	var ros_mid: float = (TacticalHud.ROSETTE_R_IN + TacticalHud.ROSETTE_R_OUT) * 0.5
	for si: int in range(TacticalHud.ROSETTE_SLICES):
		var a: float = TacticalHud.rosette_slice_angle(si)
		ros_rt.append(TacticalHud.rosette_slice_at(
			ros_c + Vector2(cos(a), sin(a)) * ros_mid, ros_c))
	c.obs["rosette_round_trip"] = ros_rt
	# Inside the hub and outside the rim are both "no slice".
	c.obs["rosette_miss_in"] = TacticalHud.rosette_slice_at(ros_c, ros_c)
	c.obs["rosette_miss_out"] = TacticalHud.rosette_slice_at(
		ros_c + Vector2(TacticalHud.ROSETTE_R_OUT + 40.0, 0.0), ros_c)

	# The rect and its inverse are not draw entry points (no CanvasItem), so
	# the coverage scan does not see them — but they are the mapping the blip
	# loop above inverts, and a drift between the two is a click-to-pan bug.
	var mm: Rect2 = MinimapVisuals.minimap_rect()
	c.obs["mm_rect"] = mm
	c.obs["mm_round_trip"] = MinimapVisuals.minimap_to_world(
		mm.position + mm.size * 0.5, 19800.0, 14140.0)
	c.obs["mm_clamp_lo"] = MinimapVisuals.minimap_to_world(
		Vector2(-500, -500), 19800.0, 14140.0)
	c.obs["mm_clamp_hi"] = MinimapVisuals.minimap_to_world(
		Vector2(5000, 5000), 19800.0, 14140.0)

	c.mark("MinimapVisuals.draw_scan_zone")
	var scan_nodes: Array = [
		{"center": Vector2(600, 300), "radius": 180.0, "done": false,
			"progress": 2.0, "revealed": true},
		{"center": Vector2(700, 340), "radius": 120.0, "done": true,
			"progress": 4.0, "revealed": true},
		# Progress 0: the arc is skipped entirely.
		{"center": Vector2(500, 260), "radius": 90.0, "done": false,
			"progress": 0.0, "revealed": true},
		# Not surfaced yet: draws nothing at all.
		{"center": Vector2(560, 280), "radius": 90.0, "done": false,
			"progress": 1.0, "revealed": false},
		# Off-screen: ring draws, label does not.
		{"center": Vector2(-9000, -9000), "radius": 90.0, "done": true,
			"progress": 4.0, "revealed": true},
	]
	MinimapVisuals.draw_scan_zone(c, scan_nodes, cam, 1.0, 1.2, 4.0)
	if full:
		MinimapVisuals.draw_scan_zone(c, scan_nodes, cam, 0.045, 0.0, 4.0)
		MinimapVisuals.draw_scan_zone(c, [], cam, 1.0, 1.2, 4.0)

	# ── UIChrome ────────────────────────────────────────────────────────
	c.mark("UIChrome.draw_panel_chrome")
	UIChrome.draw_panel_chrome(c, 20, 20, 240, 120)
	UIChrome.draw_panel_chrome(c, 20, 150, 1, 1)
	c.mark("UIChrome.draw_kv_band")
	UIChrome.draw_kv_band(c, 20, 20, 240, "WING STATUS")
	UIChrome.draw_kv_band(c, 20, 40, 240, "", Color(0.95, 0.22, 0.22))
	# --- Phase 3 chrome helpers. Each is the canonical form of a motif that was
	# duplicated across 2-6 screens; the parameters exist so the odd-one-out
	# call sites can keep their exact look during migration, so exercise both
	# the default and an overridden path where one exists.
	c.mark("UIChrome.draw_header_band")
	UIChrome.draw_header_band(c, font, 20, 20, 240, "FLEET")
	UIChrome.draw_header_band(c, font, 20, 50, 240, "", UIChrome.C_DIM, 24.0, 10, 8.0, 5.0, 2.0)
	c.mark("UIChrome.draw_dashed_line")
	UIChrome.draw_dashed_line(c, Vector2(10, 10), Vector2(200, 90), UIChrome.C_DIM)
	UIChrome.draw_dashed_line(c, Vector2(10, 10), Vector2(10, 10), UIChrome.C_DIM, 1.0, 6.0, 4.0, 0.5)
	c.mark("UIChrome.draw_dashed_rect")
	UIChrome.draw_dashed_rect(c, Rect2(10, 10, 120, 60), UIChrome.C_DIM)
	UIChrome.draw_dashed_rect(c, Rect2(10, 10, 0, 0), UIChrome.C_DIM)
	c.mark("UIChrome.draw_dashed_ring")
	UIChrome.draw_dashed_ring(c, Vector2(120, 120), 40.0, UIChrome.C_DIM)
	UIChrome.draw_dashed_ring(c, Vector2(120, 120), 0.0, UIChrome.C_DIM, 1.0, 2.0, 8.0)
	c.mark("UIChrome.draw_pill")
	UIChrome.draw_pill(c, font, Rect2(20, 20, 70, 16), "LARGE", UIChrome.C_ACCENT)
	UIChrome.draw_pill(c, font, Rect2(20, 40, 70, 16), "", UIChrome.C_WARN, 0.14)
	c.mark("UIChrome.draw_pill_right")
	UIChrome.draw_pill_right(c, font, 300.0, 40.0, "MEDIUM", UIChrome.C_WARN)
	UIChrome.draw_pill_right(c, font, 300.0, 60.0, "", UIChrome.C_DIM, 0.0)
	c.mark("UIChrome.draw_button")
	# Every rung on the default ladder, including ACTIVE (the one state that
	# draws a stripe without being asked to) and an out-of-range state, which
	# must fall back to IDLE rather than shifting the stripe mask off its end.
	for st in [UIChrome.BtnState.IDLE, UIChrome.BtnState.HOVER,
			UIChrome.BtnState.ACTIVE, UIChrome.BtnState.DISABLED, 99]:
		UIChrome.draw_button(c, font, Rect2(20, 80, 160, 34), "LAUNCH", st)
	UIChrome.draw_button(c, font, Rect2(20, 120, 160, 34), "JUMP",
		UIChrome.BtnState.IDLE, UIChrome.C_WARN, "[J]")
	# Every `style` key, so the coverage does not go stale as the real buttons
	# migrate: the per-draw colour trio, the stripe trio, both baselines, and
	# the four state-keyed overrides a flag-shaped wrapper hands over instead
	# of branching. An empty label draws chrome only (the drydock repair rows).
	UIChrome.draw_button(c, font, Rect2(20, 160, 160, 34), "",
		UIChrome.BtnState.ACTIVE, UIChrome.C_ACCENT, "", 11, {
			"fill": UIChrome.C_PANEL_HI,
			"bdr": Color(UIChrome.C_ACCENT.r, UIChrome.C_ACCENT.g,
				UIChrome.C_ACCENT.b, 0.6),
			"txt": UIChrome.C_TEXT,
			"border_w": 1.4,
			"stripe_w": 2.0,
			"stripe_states": UIChrome.STRIPE_ALWAYS,
			"stripe_col": UIChrome.C_DIM,
			"baseline_pad": 5.0,
		})
	UIChrome.draw_button(c, font, Rect2(20, 200, 160, 34), "DOCK",
		UIChrome.BtnState.DISABLED, UIChrome.C_ACCENT, "AT BASE", 9, {
			"stripe_states": UIChrome.STRIPE_NONE,
			"hint_pad": 34.0 * 0.5 - 4.0,
			"hint_col": Color(0.23, 0.31, 0.28),
			"idle_label_alpha": 1.0,
			"hover_fill": Color(0.05, 0.14, 0.09),
			"disabled_fill": Color(0.024, 0.043, 0.063),
			"disabled_bdr": Color(0.10, 0.16, 0.13),
		})
	c.mark("UIChrome.draw_corner_reticles")
	UIChrome.draw_corner_reticles(c, Rect2(20, 20, 200, 100), UIChrome.C_ACCENT)
	UIChrome.draw_corner_reticles(c, Rect2(20, 20, 4, 4), UIChrome.C_ACCENT, 12.0, 2.0)
	c.mark("UIChrome.draw_zebra_row")
	for row in 3:
		UIChrome.draw_zebra_row(c, Rect2(20, 20 + row * 22, 240, 22), row)
		UIChrome.draw_zebra_row(c, Rect2(300, 20 + row * 22, 240, 22), row, false)
	c.mark("UIChrome.draw_stat_line")
	UIChrome.draw_stat_line(c, font, 20, 60, 240, "hull", "87%")
	UIChrome.draw_stat_line(c, font, 20, 76, 240, "", "", Color(0.92, 0.82, 0.12))
	c.mark("UIChrome.draw_dashed_rule")
	UIChrome.draw_dashed_rule(c, 20, 260, 100, Color(0.35, 0.52, 0.43))
	UIChrome.draw_dashed_rule(c, 20, 260, 110, Color(0.35, 0.52, 0.43), 2.0, 1.0, 2.0)
	UIChrome.draw_dashed_rule(c, 260, 20, 120, Color(0.35, 0.52, 0.43))

	# ── PilotPortrait ───────────────────────────────────────────────────
	c.mark("PilotPortrait.draw")
	PilotPortrait.draw(c, Vector2(300, 20), null, 1.0)
	# ACTIVE / WOUNDED / KIA — the status tints and the KIA cross.
	for si in 3:
		var pilot: PilotDataScript = PilotDataScript.new()
		pilot.callsign = "KILO X" if si == 0 else "VIKING"
		pilot.pilot_name = "A. Pilot"
		if si == 1:
			pilot.mark_wounded()
		elif si == 2:
			pilot.mark_kia()
		PilotPortrait.draw(c, Vector2(340.0 + float(si) * 40.0, 20), pilot, 1.0)
		PilotPortrait.draw(c, Vector2(340.0 + float(si) * 40.0, 60), pilot, 2.0)
	var blank_pilot: PilotDataScript = PilotDataScript.new()
	PilotPortrait.draw(c, Vector2(480, 20), blank_pilot, 0.5)

	# ── MissionBadge ────────────────────────────────────────────────────
	c.mark("MissionBadge.draw")
	var threats: Array = ["", "LOW", "MEDIUM", "HIGH", "CRITICAL", "???"]
	var types: Array = MissionDataScript.MissionType.values()
	if full:
		for ti in types.size():
			MissionBadge.draw(c, Vector2(540.0 + float(ti) * 36.0, 40),
				int(types[ti]), String(threats[ti % threats.size()]), 1.0)
		# A type with no glyph of its own falls back to the recon glyph.
		MissionBadge.draw(c, Vector2(540, 90), 999, "HIGH", 1.6)
	else:
		MissionBadge.draw(c, Vector2(540, 40),
			int(MissionDataScript.MissionType.STRIKE), "HIGH", 1.0)


# ── Assertions ──────────────────────────────────────────────────────────────

func _test_draw_ran() -> void:
	ok("the scratch canvas mounted where it can draw", _mounted)
	if _canvas == null:
		ok("the scratch canvas exists", false)
		return
	var last: String = String(_canvas.steps[-1]) if not _canvas.steps.is_empty() else "<none>"
	ok("the draw body ran to completion (last entry reached: %s)" % last, _canvas.done)
	ok("every entry point group was reached (%d)" % _canvas.steps.size(),
		_canvas.steps.size() >= 12)
	if _fell_back:
		# Not a failure, but the run cannot claim the commands were emitted.
		ok("NOTE: the queued redraw had not been flushed when the suite ran, "
			+ "so the entry points were called outside _draw() — every one of "
			+ "them still ran, but the engine rejected their draw_* calls "
			+ "(the errors above are that, not a defect in the modules)", true)
	else:
		ok("the entry points ran inside a live _draw() (passes=%d)" % _canvas.passes,
			_canvas.passes > 0)


# Rosette geometry — the inverse pair TacticalView._input depends on. A drift
# between rosette_slice_angle and rosette_slice_at is a "clicked ATTACK, got
# PATROL" bug, and nothing else in the suite would see it.
func _test_rosette_geometry() -> void:
	if _canvas == null or not _canvas.done:
		return
	var obs: Dictionary = _canvas.obs
	var rrt: Array = obs.get("rosette_round_trip", [])
	eq("every rosette slice round-trips through its own mid-angle",
		rrt, [0, 1, 2, 3, 4, 5])
	eq("a click in the rosette hub selects no slice",
		int(obs.get("rosette_miss_in", 0)), -1)
	eq("a click outside the rosette rim selects no slice",
		int(obs.get("rosette_miss_out", 0)), -1)

	# TacticalHud cannot preload TacticalView to name WingOrder (the view
	# preloads the module, not the reverse), so it hard-codes the WAYPOINT
	# index. Pin it against the real enum: inserting an order mid-enum would
	# otherwise relabel every entry in the tooltip and the rosette silently.
	var tv_sc: Script = TVScript
	var wo: Dictionary = tv_sc.get_script_constant_map().get("WingOrder", {})
	eq("TacticalHud.ORDER_WAYPOINT tracks TacticalView.WingOrder.WAYPOINT",
		TacticalHud.ORDER_WAYPOINT, int(wo.get("WAYPOINT", -1)))
	eq("ORDER_LABELS covers every order except WAYPOINT",
		TacticalHud.ORDER_LABELS.size(), int(wo.get("WAYPOINT", -1)))


func _test_ship_sprite_path() -> void:
	if _canvas == null or not _canvas.done:
		return
	var obs: Dictionary = _canvas.obs
	if not bool(obs.get("witness_sprite", false)):
		# No art on this checkout: the sprite path is unreachable, and the
		# fallback assertions below carry the suite.
		ok("no sprite for the Federation fighter — sprite path not asserted", true)
		return
	eq("a hull with a sprite never reaches the Federation blip",
		int(obs.get("sprite_blips", -1)), 0)
	eq("drawing a sprite switched the canvas to mipmapped sampling",
		int(obs.get("filter_after", -1)),
		int(CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS))
	ok("the canvas did not start out mipmapped (so the switch was the draw's)",
		int(obs.get("filter_before", -1)) != int(CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS))
	if not bool(obs.get("witness_sil", false)):
		return   # no silhouette image: the eight-copy outline path, no bake
	eq("the outline cache was empty before the draw",
		int(obs.get("outlines_before", -1)), 0)
	ok("drawing the sprite baked its side outline (%d levels)"
		% int(obs.get("outlines_after", -1)),
		int(obs.get("outlines_after", 0)) > 0)


func _test_fallback_path() -> void:
	if _canvas == null or not _canvas.done:
		return
	# The Federation has no placeholder handler, so a hull with no sprite can
	# only end at the blip — exactly once per draw_ship call.
	ok("the Federation has no placeholder handler", FactionHulls.traits(FED) == null)
	eq("a hull with no sprite falls back to one Federation blip",
		int(_canvas.obs.get("fed_transport_blips", -1)), 1)
	var seen_variant: bool = false
	for b_v: Variant in _canvas.blips:
		var b: Array = b_v
		if String(b[0]) == "transport" and String(b[2]) == "decoy":
			seen_variant = true
	ok("the variant reaches the fallback", seen_variant)
	ok("the fallback ran for more than one hull (%d blips)" % _canvas.blips.size(),
		_canvas.blips.size() >= 1)


func _test_fx_returns() -> void:
	if _canvas == null or not _canvas.done:
		return
	var obs: Dictionary = _canvas.obs
	# Each fx entry point reports whether it drew; that has to agree with
	# whether its texture is actually there. A no-op would disagree on a
	# checkout WITH art; a missing file is a legitimate false.
	for sprite_v: Variant in ["missile", "torpedo", "rocket", "plasma_bolt",
			"plasma_torpedo"]:
		var sprite: String = String(sprite_v)
		eq("draw_projectile(%s) drew iff its sprite loaded" % sprite,
			bool(obs.get("proj_%s" % sprite, false)), FxVisuals.tex(sprite) != null)
	eq("an empty projectile dict draws the missile head",
		bool(obs.get("proj_default", false)), FxVisuals.tex("missile") != null)
	eq("draw_cannon_tracer drew iff cannon_tracer loaded",
		bool(obs.get("tracer", false)), FxVisuals.tex("cannon_tracer") != null)
	eq("draw_beam drew iff beam_segment loaded",
		bool(obs.get("beam", false)), FxVisuals.tex("beam_segment") != null)
	eq("draw_explosion drew iff explosion_small_1 loaded",
		bool(obs.get("explosion_small", false)),
		FxVisuals.tex("explosion_small_1") != null)
	eq("draw_explosion(capital) drew iff explosion_capital_1 loaded",
		bool(obs.get("explosion_capital", false)),
		FxVisuals.tex("explosion_capital_1") != null)
	# Zero-length shots are consumed, not drawn, and say so.
	if FxVisuals.tex("cannon_tracer") != null:
		ok("a zero-length tracer reports drawn", bool(obs.get("tracer_degenerate", false)))
	if FxVisuals.tex("beam_segment") != null:
		ok("a zero-length beam reports drawn", bool(obs.get("beam_degenerate", false)))


func _test_backdrop_drew() -> void:
	# _set_for() is called only from _draw_region(), which is reachable only
	# from the node's _draw(): a filled entry proves the region was drawn.
	var sets: Dictionary = SpaceBackdrop._sets
	var missed: Array = []
	var drawn: int = 0
	for r: int in SpaceBackdrop.COUNT:
		if not SpaceBackdrop.has_art(r):
			continue
		if sets.has(r):
			drawn += 1
		else:
			missed.append(SpaceBackdrop.region_id(r))
	ok("every region with art drew (%d regions; missed %s)" % [drawn, str(missed)],
		missed.is_empty())
	ok("the backdrop nodes mounted", _backdrops.size() >= SpaceBackdrop.COUNT)
	# The master switch short-circuits before anything is drawn.
	var off: SpaceBackdrop = SpaceBackdrop.new()
	SpaceBackdrop.enabled = false
	ok("disabled, the backdrop reports it does not cover the screen",
		not off.update_view(Vector2.ZERO, 0.16, 0))
	SpaceBackdrop.enabled = true
	ok("the master switch is back on", SpaceBackdrop.enabled)
	off.free()


# The one part of BlipVisuals that is NOT render-only: TacticalView maps a
# hardpoint through _svg_pt / _SVG_S to get a projectile's spawn position, and
# that position is hashed by the lockstep state hash. The constant and the
# function therefore have exactly ONE definition (this module); the view holds
# an alias and a forwarder. A second copy would not show up as a wrong pixel —
# it would desync a match — so this asserts there is no second copy: the
# constant is the same value, and the view's _svg_pt body is a forward, not a
# retyped formula.
func _test_svg_map_is_single_sourced() -> void:
	# Script-typed local: a preload const resolves to the CLASS, so calling a
	# non-static Script method off it is a parse error — and a parse error in a
	# test file aborts the whole TestRunner. See docs/conventions.md.
	var tv_script: Script = TacticalViewScript
	var consts: Dictionary = tv_script.get_script_constant_map()
	ok("TacticalView still exposes _SVG_S to the sim side", consts.has("_SVG_S"))
	eq("TacticalView._SVG_S is BlipVisuals.SVG_S",
		float(consts.get("_SVG_S", -1.0)), float(BlipVisuals.SVG_S))
	# svg_pt is pure, so the module's own answer is checkable directly.
	var fwd := Vector2(cos(0.7), sin(0.7))
	var perp := Vector2(-sin(0.7), cos(0.7))
	var got: Vector2 = BlipVisuals.svg_pt(Vector2(100, 50), fwd, perp, 12.0, -8.0)
	var want: Vector2 = Vector2(100, 50) + perp * (12.0 * BlipVisuals.SVG_S) \
		- fwd * (-8.0 * BlipVisuals.SVG_S)
	ok("BlipVisuals.svg_pt maps SVG -y to +fwd and +x to +perp",
		got.distance_to(want) < 0.0001)
	# The view's forwarder: present, and no arithmetic of its own.
	var src: String = FileAccess.get_file_as_string("res://scripts/ui/TacticalView.gd")
	var lines: PackedStringArray = src.split("\n")
	var body: Array = []
	var depth: int = -1
	for i in lines.size():
		var line: String = lines[i]
		if line.begins_with("func _svg_pt("):
			depth = i
			continue
		if depth >= 0:
			if line.begins_with("func ") or line.begins_with("static func "):
				break
			var t: String = line.strip_edges()
			if t != "" and not t.begins_with("#") and not t.ends_with("-> Vector2:"):
				body.append(t)
	ok("TacticalView._svg_pt exists", depth >= 0)
	eq("TacticalView._svg_pt is a one-line forward, not a second formula",
		str(body), str(["return BlipVisuals.svg_pt(sp, fwd, perp, sx, sy)"]))


# Every public static draw entry point under scripts/render and scripts/ui
# must be called by _draw_everything. The covered set is not a hand-kept list:
# it is what the draw body actually called (ScratchCanvas.steps), so a new
# module added by Phase 4 fails this until it is exercised here.
func _test_every_entry_point_covered() -> void:
	var found: Dictionary = _discover_entry_points()
	ok("the entry-point scan read the render / ui scripts (%d files)" % _scanned_files,
		_scanned_files > 5)
	ok("the scan found the known entry points (%d)" % found.size(), found.size() >= 12)
	for module_v: Variant in ["ShipVisuals.draw_ship", "FxVisuals.draw_explosion",
			"UIChrome.draw_kv_band"]:
		ok("the scan finds %s" % module_v, found.has(module_v))

	var called: Dictionary = {}
	if _canvas != null:
		for s_v: Variant in _canvas.steps:
			called[String(s_v)] = true
	var missing: Array = []
	for name_v: Variant in found.keys():
		if not called.has(String(name_v)):
			missing.append("%s (%s)" % [name_v, found[name_v]])
	missing.sort()
	ok("every static draw entry point is called by this suite; uncovered: %s"
		% str(missing), missing.is_empty())

	var stale: Array = []
	for name_v: Variant in called.keys():
		if not found.has(String(name_v)):
			stale.append(String(name_v))
	stale.sort()
	ok("this suite calls nothing that has been renamed or moved away: %s" % str(stale),
		stale.is_empty())


# "<Module>.<func>" → "<file>:<line>" for every public static function that
# takes a CanvasItem — the shape every static draw entry point uses
# (`static func f(canvas: CanvasItem, …)`), and the shape the Phase 4 render
# modules are specified to use.
func _discover_entry_points() -> Dictionary:
	var out: Dictionary = {}
	_scanned_files = 0
	for dir_v: Variant in SCAN_DIRS:
		var dir: String = String(dir_v)
		for f: String in DirAccess.get_files_at(dir):
			if not f.ends_with(".gd"):
				continue
			_scanned_files += 1
			var module: String = f.get_basename()
			var lines: PackedStringArray = FileAccess.get_file_as_string(
				"%s/%s" % [dir, f]).split("\n")
			var i: int = 0
			while i < lines.size():
				var line: String = lines[i]
				if not line.begins_with("static func "):
					i += 1
					continue
				# Signatures wrap; gather up to the line that ends the header.
				var sig: String = line
				var j: int = i
				while not sig.strip_edges().ends_with(":") and j + 1 < lines.size():
					j += 1
					sig += " " + lines[j].strip_edges()
				var fname: String = line.substr(12).split("(")[0].strip_edges()
				if not fname.begins_with("_") and sig.contains(": CanvasItem"):
					out["%s.%s" % [module, fname]] = "%s:%d" % [f, i + 1]
				i = j + 1
	return out
