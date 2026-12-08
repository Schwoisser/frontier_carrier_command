extends "res://tests/TestBase.gd"

# Ship and fx sprites (specs/sprite-assets.md, scripts/render/ShipVisuals.gd,
# scripts/render/FxVisuals.gd). Render only — nothing here touches the sim.
#
#   1. Every roster key whose PNG is delivered loads, resolves through
#      sprite_entry for its (faction, role), and has a mounts.json entry.
#   2. A key with no file falls back down its chain (carrier classes to the
#      faction carrier, props to the Federation's, then nothing → blip).
#   3. Every drawn hull has an on-screen length in the data table, and the
#      table — not the texture — decides it.
#   4. The fx set loads, and each faction's shots pick their own sprite.
#   5. Zoom scaling: full size at REF_ZOOM and closer, shrinking past it to a
#      floor that keeps the size order; a hardpoint keeps its fraction of the
#      hull on the drawn sprite at any drawn length.
#   6. Every rostered wing role of every faction has a list icon.

const Factions = preload("res://scripts/data/Factions.gd")
const ShipVisuals = preload("res://scripts/render/ShipVisuals.gd")
const FxVisuals = preload("res://scripts/render/FxVisuals.gd")

const FED: int = Factions.Id.FEDERATION
const CAT: int = Factions.Id.CAVE_CATS
const LYC: int = Factions.Id.LYCEUM
const LIT: int = Factions.Id.LITANY


func _init() -> void:
	super("ShipSprites")


func run() -> void:
	_test_roster_loads()
	_test_fallbacks()
	_test_lengths()
	_test_fx()
	_test_zoom_scaling()
	_test_hardpoint_mapping()
	_test_icons()
	_test_render_lod()


func _test_roster_loads() -> void:
	var delivered: int = 0
	for f: int in Factions.COUNT:
		var mounts: Dictionary = ShipVisuals.mounts_for(ShipVisuals.faction_slug(f))
		ok("%s has a mounts.json" % Factions.tag(f), not mounts.is_empty())
		for role_v in Factions.roles(f):
			var role: String = String(role_v)
			var key: String = "%s/%s" % [ShipVisuals.faction_slug(f), role.to_lower()]
			if not ResourceLoader.exists(ShipVisuals.texture_path(key)):
				continue
			delivered += 1
			# The commander carrier is drawn by class; class 1 is plain "carrier".
			var e: Dictionary = ShipVisuals.sprite_entry(f, role, 1)
			ok("%s loads" % key, not e.is_empty() and e["tex"] != null)
			if e.is_empty():
				continue
			eq("%s resolves to its own file" % key, e["key"], key)
			ok("%s has mounts" % key, not (e["mounts"] as Dictionary).is_empty())
			ok("%s has at least one engine mount" % key,
				not ((e["mounts"] as Dictionary).get("engines", []) as Array).is_empty())
	# All four factions' rosters were delivered (2026-12-08).
	eq("every roster key has a delivered sprite", delivered, ShipVisuals.roster_keys().size())


func _test_fallbacks() -> void:
	# Carrier classes have no file of their own yet: the faction carrier draws.
	for f: int in Factions.COUNT:
		var slug: String = ShipVisuals.faction_slug(f)
		for cls: int in [0, 2]:
			var e: Dictionary = ShipVisuals.sprite_entry(f, "CARRIER", cls)
			if ResourceLoader.exists(ShipVisuals.texture_path(
					ShipVisuals.visual_key(f, "CARRIER", cls))):
				continue
			ok("%s carrier class %d falls back to a sprite" % [slug, cls], not e.is_empty())
			if not e.is_empty():
				eq("%s carrier class %d uses the faction carrier" % [slug, cls],
					e["key"], "%s/carrier" % slug)
		var sc: Dictionary = ShipVisuals.sprite_entry(f, "support_carrier", 1)
		if not sc.is_empty():
			ok("%s support carrier resolves in its own faction" % slug,
				String(sc["key"]).begins_with(slug + "/"))
	# No transport or station sprite exists anywhere: the chain ends empty, and
	# draw_ship falls to the placeholder / blip (covered in TestFactions).
	for f: int in Factions.COUNT:
		ok("%s transport has no sprite" % Factions.tag(f),
			ShipVisuals.sprite_entry(f, "transport", 1).is_empty())
		ok("%s station has no sprite" % Factions.tag(f),
			ShipVisuals.texture_for(f, "station", 1) == null)
	# A role a faction does not field has no file of its own.
	ok("Cave Cats have no gunship sprite",
		ShipVisuals.sprite_entry(CAT, "GUNSHIP", 1).is_empty())
	ok("an unknown hull has no sprite",
		ShipVisuals.sprite_entry(FED, "no_such_hull", 1).is_empty())
	# Repeated lookups hit the cache and return the same entry.
	ok("entries are cached",
		ShipVisuals.sprite_entry(LYC, "FIGHTER", 1) == ShipVisuals.sprite_entry(LYC, "FIGHTER", 1))


func _test_lengths() -> void:
	for f: int in Factions.COUNT:
		for role_v in Factions.roles(f):
			var role: String = String(role_v)
			if role == "CARRIER":
				continue
			ok("%s has a length entry" % role,
				ShipVisuals.LENGTH_PX.has(role.to_lower()))
	for npc: String in ["carrier", "support_carrier", "cruiser", "destroyer",
			"frigate", "transport", "station", "shuttle"]:
		ok("%s has a length entry" % npc, ShipVisuals.LENGTH_PX.has(npc))
	approx("escort carrier length", ShipVisuals.length_px("CARRIER", 0),
		float(ShipVisuals.CARRIER_LENGTH_PX[0]))
	approx("super carrier length", ShipVisuals.length_px("CARRIER", 2),
		float(ShipVisuals.CARRIER_LENGTH_PX[2]))
	ok("capitals are drawn longer than small craft",
		ShipVisuals.length_px("frigate") > ShipVisuals.length_px("BOMBER"))
	ok("a cruiser outranks a destroyer",
		ShipVisuals.length_px("cruiser") > ShipVisuals.length_px("destroyer"))
	# The table decides, not the texture: a Lyceum and a Federation fighter
	# are the same length on screen whatever their PNGs measure.
	approx("length does not depend on the faction's texture",
		float(ShipVisuals.sprite_entry(LYC, "FIGHTER", 1)["len"]),
		float(ShipVisuals.sprite_entry(FED, "FIGHTER", 1)["len"]))


func _test_fx() -> void:
	for n: String in ["engine_glow", "cannon_tracer", "beam_segment", "missile",
			"torpedo", "rocket", "plasma_bolt", "plasma_torpedo", "jump_flash",
			"shield_bubble"]:
		ok("fx %s loads" % n, FxVisuals.tex(n) != null)
	for i in FxVisuals.EXPLOSION_SMALL_FRAMES:
		ok("small explosion frame %d" % (i + 1),
			FxVisuals.tex("explosion_small_%d" % (i + 1)) != null)
	for i in FxVisuals.EXPLOSION_CAPITAL_FRAMES:
		ok("capital explosion frame %d" % (i + 1),
			FxVisuals.tex("explosion_capital_%d" % (i + 1)) != null)
	ok("a missing fx is null, not an error", FxVisuals.tex("no_such_fx") == null)

	eq("Federation missile", FxVisuals.projectile_sprite(
		{"kind": "missile", "faction": FED}), "missile")
	eq("Federation torpedo", FxVisuals.projectile_sprite(
		{"kind": "torpedo", "faction": FED}), "torpedo")
	eq("Cave Cats rocket", FxVisuals.projectile_sprite(
		{"kind": "torpedo", "faction": CAT}), "rocket")
	eq("Litany bolt", FxVisuals.projectile_sprite(
		{"kind": "bolt", "faction": LIT}), "plasma_bolt")
	eq("Litany plasma torpedo", FxVisuals.projectile_sprite(
		{"kind": "torpedo", "look": "plasma", "faction": LIT}), "plasma_torpedo")
	eq("a projectile without a faction reads as the Federation's",
		FxVisuals.projectile_sprite({"kind": "missile"}), "missile")
	for f: int in Factions.COUNT:
		ok("%s has an engine look" % Factions.tag(f),
			FxVisuals.ENGINE.has(f))


func _test_zoom_scaling() -> void:
	var cr: float = ShipVisuals.length_px("cruiser")
	approx("a fighter is twice its old 15 px blip", ShipVisuals.length_px("FIGHTER"), 30.0)
	approx("full size at REF_ZOOM",
		ShipVisuals.zoomed_length("cruiser", 1, ShipVisuals.REF_ZOOM), cr)
	approx("no growth past REF_ZOOM",
		ShipVisuals.zoomed_length("cruiser", 1, 2.0), cr)
	approx("half size at half REF_ZOOM",
		ShipVisuals.zoomed_length("cruiser", 1, ShipVisuals.REF_ZOOM * 0.5), cr * 0.5)
	approx("the floor holds at the widest zoom",
		ShipVisuals.zoomed_length("cruiser", 1, 0.01), cr * ShipVisuals.MIN_FRAC)
	ok("small craft never draw under MIN_PX",
		ShipVisuals.zoomed_length("SCOUT", 1, 0.01) >= ShipVisuals.MIN_PX - 0.001)
	ok("the floor keeps a super carrier above a cruiser",
		ShipVisuals.zoomed_length("CARRIER", 2, 0.045)
			> ShipVisuals.zoomed_length("cruiser", 1, 0.045))
	ok("the floor keeps a cruiser above a fighter",
		ShipVisuals.zoomed_length("cruiser", 1, 0.045)
			> ShipVisuals.zoomed_length("FIGHTER", 1, 0.045))
	ok("capitals shrink at the default zoom (0.16)",
		ShipVisuals.zoomed_length("cruiser", 1, 0.16) < cr * 0.5)


func _test_hardpoint_mapping() -> void:
	# A gun 40% of the hull forward and 10% to starboard, on a nose-up hull.
	var sim_len: float = 50.0
	var local := Vector2(0.4, 0.1) * sim_len
	for drawn: float in [84.0, 30.0]:
		var at: Vector2 = ShipVisuals.hardpoint_screen(Vector2(100, 100), -PI * 0.5,
			local, sim_len, drawn)
		approx("forward offset keeps its fraction at %d px" % int(drawn),
			100.0 - at.y, 0.4 * drawn)
		approx("starboard offset keeps its fraction at %d px" % int(drawn),
			at.x - 100.0, 0.1 * drawn)
	ok("no sim length: the hull centre",
		ShipVisuals.hardpoint_screen(Vector2(5, 5), 0.0, local, 0.0, 30.0) == Vector2(5, 5))


func _test_icons() -> void:
	for f: int in Factions.COUNT:
		for role_v in Factions.roles(f):
			var role: String = String(role_v)
			if role == "CARRIER":
				continue
			var key: String = "%s/%s" % [ShipVisuals.faction_slug(f), role.to_lower()]
			if not ResourceLoader.exists(ShipVisuals.texture_path(key)):
				continue   # no ship sprite yet → no icon either
			var e: Dictionary = ShipVisuals.icon_entry(f, role, 1)
			ok("%s has a list icon" % key, not e.is_empty())
			if not e.is_empty():
				eq("%s icon resolves to its own key" % key, String(e["key"]), key)


# 7. Render LOD caches (perf): the engine centroid cached in the entry matches
#    the mounts, the trail anchor reads it, the outline bake grows the
#    silhouette, and the outline level tracks the drawn size.
func _test_render_lod() -> void:
	var e: Dictionary = ShipVisuals.sprite_entry(FED, "FIGHTER", 1)
	if e.is_empty():
		return
	var engines: Array = (e["mounts"] as Dictionary).get("engines", [])
	eq("engine count cached", int(e["eng_n"]), engines.size())
	if not engines.is_empty():
		var sy: float = 0.0
		for n_v: Variant in engines:
			sy += float((n_v as Array)[1])
		approx("engine centroid cached", (e["eng_c"] as Vector2).y, sy / engines.size())
		var p: Vector2 = ShipVisuals.engine_anchor(FED, "FIGHTER", 1, Vector2(50, 50), 0.0, 30.0)
		ok("anchor sits aft of the centre", p.x < 50.0)
		ok("entry anchor == engine_anchor",
			ShipVisuals.entry_engine_anchor(e, Vector2(50, 50), 0.0, 30.0) == p)
	ok("thinner outline on a bigger drawn canvas",
		ShipVisuals.outline_level(1.0, 140.0, 128) < ShipVisuals.outline_level(1.0, 20.0, 128))
	var img: Image = e.get("sil_img")
	if img == null:
		return   # no image to bake from: the eight-copy outline path runs
	var ol: Texture2D = ShipVisuals.outline_texture(e, 2)
	ok("outline bakes", ol != null)
	if ol != null:
		ok("outline cached", ShipVisuals.outline_texture(e, 2) == ol)
		var oi: Image = ol.get_image()
		var n_sil: int = 0
		var n_ol: int = 0
		for y in range(0, img.get_height(), 2):
			for x in range(0, img.get_width(), 2):
				if img.get_pixel(x, y).a > 0.5:
					n_sil += 1
				if oi.get_pixel(x, y).a > 0.5:
					n_ol += 1
		ok("outline is wider than the silhouette", n_ol > n_sil)
