# Rendering

> **2026-12-04: ships are moving to image sprites.** See `CLAUDE.md` § Visual Style and `specs/sprite-assets.md`. **2026-12-08: wired in** — § Ship sprites and § Effect sprites below describe the sprite path. The rest of this file describes the procedural blips, which remain as the fallback for a ship without a sprite and as the way the HUD, overlays and the side-coloured parts of effects are drawn.

Procedural draw rules. The game uses **no sprites and no textures** — every blip, HUD element, and effect is composed from Godot `draw_*` calls. The aesthetic is monochrome radar: dark background, geometric blips, dashed route lines, soft glows.

The blip silhouette geometry, palette, and effect rules are specified in `SPRITES.md`. When adding or revising a blip, **mirror the geometry described there directly into `draw_*` calls** — `SPRITES.md` is the design source of truth, and rendering stays procedural. (It was once visualised by a generated SVG sprite sheet, `Frontier Carrier Command Sprites.html`; that file no longer exists, so the section numbering in `SPRITES.md` is all that remains of it.)

## Ship sprites

Every ship goes through `ShipVisuals.draw_ship(canvas, faction, unit_type, carrier_class, pos, facing, col, hull, variant, size_px)` (`scripts/render/ShipVisuals.gd`). The chain: **sprite → faction placeholder → Federation blip**.

- **Lookup.** `sprite_entry(faction, unit_type, class)` walks `key_chain` (`<faction>/<role>.png`, then carrier classes / support carrier → the faction's `carrier.png`, transport / station → the Federation's) and caches `{tex, sil, key, len, mounts}` per (unit type, faction, class) — one dictionary lookup per ship per frame after the first.
- **Size is a data table, never the texture.** `LENGTH_PX` gives each role's on-screen length in px (matched to the old blip extents, so the 24 px pick radius, the 18 px selection ring and the hull bar still fit); small craft get `SMALL_CRAFT_MUL` (2.0 — fighter 30 px); a commander carrier uses `CARRIER_LENGTH_PX[class]`. The ship fills `SPRITE_FILL` (0.88) of its square canvas. `size_px` overrides the length.
- **Zoom scaling.** `zoomed_length(unit_type, class, zoom)` / `scale_for_zoom(full, zoom)`: full table length at `cam_zoom ≥ REF_ZOOM` (0.45), linear shrink below it, held at a floor of `max(MIN_PX, full × MIN_FRAC)` (12 px, 0.32 — capped at full) so the size order survives at the widest zoom. At the default 0.16 a cruiser is ~30 px. `TacticalRenderer._unit_draw_len(u)` is the one place the game asks; the pick radius (`_unit_pick_px` = max(24, len × 0.5)), selection / focus / cloak rings, hull bar, carrier label, engine glows, ghost silhouettes, trail anchors and death explosions all follow it. Muzzle flashes and tracer glows scale by `_fx_zoom_mul` (0.5–1). Outline width and the smoke / spark detail thin out under 40 px. Render only: `cam_zoom` never feeds the sim.
- **List icons.** `ShipVisuals.draw_icon(canvas, faction, unit_type, class, pos, col, size_px)` draws `assets/sprites/icons/<faction>/<role>.png` — bolder, simplified 64 px redraws of the ship sprite (Codex, from the ship sprite as reference; `tools/sprite_process.py … 64`, `--key green` for Lyceum) — for the wing panel (26 px) and the loadout roster / shop (20 / 26 px). A role with no icon (carriers, transport, station, shuttle) falls back to `draw_ship` at that size. The carrier card in the loadout still uses the full sprite.
- **Drawing.** One textured quad (`draw_primitive`, no transform state), rotated so the image's top (the nose) points along `facing`. The canvas is switched to `TEXTURE_FILTER_LINEAR_WITH_MIPMAPS` on first use; the `.import` files have mipmaps on.
- **Side marker.** The sprite keeps its faction colours. The side colour (`col`: friend / ally / enemy, already resolved against `_local_team` by the caller) is a 1 px outline: a white silhouette of the sprite (built once from its alpha, ≤128 px) drawn at 8 offsets in `col`, under the sprite. `col.a` scales the whole ship (cloak, docked icons).
- **Variants and damage.** `"ghost"` (fog last-known contact) draws only the silhouette in the dim colour. `"stealth"` flickers in and out like the stealth blip. `"decoy"` is washed out. Below `DAMAGE_HULL` (0.5) the sprite darkens; below `SMOKE_HULL` (0.3) it smokes and sparks (fixed spots per hull key, flicker on the wall clock); at 0 it is a grey wreck under the dead-unit X.
- **Engines.** `ShipVisuals.draw_engines(...)` reads the nozzles from `assets/sprites/ships/<faction>/mounts.json` (`{"<role>": {"size", "engines": [[x, y, r]], "guns": [[x, y]]}}`, normalised to the canvas, y negative = nose) and draws `FxVisuals.draw_engine` at each, scaled by thrust (`velocity / speed`, more on a dive). Drawn after the hull from `TacticalRenderer._draw_unit_hull`, skipped below `LOW_ZOOM_GATE`. `engine_anchor` moves a sprite hull's trail start to its engines, and the trail's newest stretch takes the faction's exhaust colour before fading into the side colour.
- **Overlays on large hulls.** `_draw_unit` draws the hull first, then the hull bar (lifted clear of a large sprite via `_unit_draw_len`), status, and rings on top.
- **Render only.** The sim never reads a texture, `mounts.json` or `LENGTH_PX`; hardpoints and hit radii stay in data tables. `mounts.json` is read with `FileAccess` — an export preset must include `*.json` in its non-resource filter.

Per-faction engine looks (`FxVisuals.ENGINE`):

| Faction | Exhaust |
|---|---|
| Federation | blue-white jet, long plume, slight fast flicker |
| Cave Cats | hot amber, short ragged flicker (three uneven waves) |
| Lyceum | steady violet, short plume, a soft ring drifting off each emitter |
| Litany | pale blue-white core in a gold glow, calm slow pulse |

## Effect sprites

`scripts/render/FxVisuals.gd` draws the group-C sprites in `assets/sprites/fx/`. Every function returns false (or does nothing) when its file is missing, and the caller keeps its procedural shape. **The side cue stays procedural and underneath**: projectile trails / halos and tracer lines are still `_team_color` / `_tracer_color` against `_local_team`; the sprite on top carries the faction look.

- **Faction look** comes from a `"faction"` field stamped on tracer and projectile dicts at spawn (`CombatResolution.apply_cannon_damage`, `Projectiles.spawn_projectile`). Render data: not in `compute_state_hash`, never read by the sim; readers use `.get("faction", 0)`.
- **Projectiles.** `missile` (Federation missiles), `torpedo` (Federation torpedoes), `rocket` (any Cave Cats missile / torpedo), `plasma_bolt` (bolts — Litany), `plasma_torpedo` (`look == "plasma"`). Head size `PROJ_PX` × variant `head_mul`. A launch flash shows for `PROJ_MUZZLE_TIME` (0.08 s) at the muzzle (`pos − vel·age`).
- **Tracers.** A thin side-coloured line from shooter to target, then `cannon_tracer` running along it (Cave Cats tinted amber) — or, for Lyceum (`"lighten"` beams and Lyceum cannon shots), `beam_segment` stretched muzzle → target with a glow where it lands. A muzzle flash in the faction's colour sits on the drawn sprite for the first half of the tracer's life: the hardpoint's local offset (fwd, right) as a fraction of the sim hull length (`FactionHulls.hull_length` × `_SVG_S`), times the drawn length (`ShipVisuals.hardpoint_screen`). Tracer and projectile dicts carry render-only `"src"` (shooter id) and `"hp"` (local offset) for this — not hashed, never read by the sim. When the shooter is gone the flash falls back to the world origin. Tracers without a `team` (the Cave Cats pounce streaks) stay plain lines.
- **Explosions.** `_explosions` entries play `explosion_small_1..4` or `explosion_capital_1..6` as a cross-faded flipbook (`_draw_explosion_sprite`): impacts at 16 px (missile) / 26 px (torpedo), deaths at the hull's draw length × 2 (small craft) / × 1.35 (capitals), spun by a fixed per-unit angle. Death lives were lengthened to 0.70 / 1.30 s so the frames play out.
- **Jumps.** `jump_flash` blooms under the jump-FX streaks (world-scaled) and under the F8 jump-in line (30 px).
- **Litany shield.** `_draw_shield_hit` watches each Litany unit's shield points (`fstate["sh"]`) from frame to frame; a drop lights `shield_bubble` around the hull for `SHIELD_HIT_FX` (0.35 s). Render-side only — `Litany.gd` is untouched.
- **Zoom gate.** Engines, tracers, muzzle flashes and hit flashes are skipped below `LOW_ZOOM_GATE`; projectile heads and explosions still draw.

`tests/tools/SpriteShowcase.tscn` (needs a display) saves a roster parade, an icon-size parade and live battles between faction pairs at four zooms (0.06, 0.16, 0.45, 1.1) plus the list icons at 20 / 26 / 36 px — the quickest way to eyeball a new sprite. `tests/unit/TestShipSprites.gd` checks every delivered roster file loads with mounts, the fallbacks, the size table, the fx set, the zoom curve, the hardpoint mapping and that every roster role with a sprite has an icon.

## Draw Pass Layout

`TacticalView` overrides Godot's single `_draw()` hook. `_draw()` calls `_draw_world()` first (world-space units, projectiles, hazards, trails), then `_draw_hud()` for screen-space HUD, panels, and overlays. `_draw_world()` is a plain method, not a separate canvas/world layer. Trigger any redraw with `queue_redraw()`.

All `draw_*` calls live inside `_draw()` or its callees. Calling `draw_line(...)` from `_process` or a callback is a silent no-op (the canvas isn't flushed outside the redraw pass).

**Wings render as formations, not as one blip.** A small-craft wing is 5 TUnits in `_units` sharing one `wing_idx`; each craft is drawn by `ShipVisuals.draw_ship` at its own `position` and `facing` (falling back to the `BlipVisuals.blip_wing` dispatcher only for an airframe with no sprite). No new draw helpers were added for the formation refactor — the V-wedge geometry comes purely from per-craft world positions computed in `EnemyAI.move_follower` (`leader.position + perp * sx - fwd * sy` using the `_FORMATION_V` offsets). Trails are per-craft as well; `Projectiles.advance_projectiles` and `CombatResolution.update_weapons` already iterate `_units.values()`, so projectile origins and impact effects scale up automatically. The `N/M` craft count badge in the wings panel is the only new chrome.

**Overlays draw above a scrim, not inside `_draw()`.** The persistent-tactical-hub overlays (StrategicOverlay, LoadoutScreen, DrydockOverlay, DebriefScreen) are *hosted child scenes* on a TacticalView-owned CanvasLayer (layer 50, opened via `open_overlay`) — they are full scenes with their own draw/UI, **not** procedural `draw_*` calls inside TacticalView's `_draw()`. To separate them from the live world, the last thing `_draw_hud()` does is paint a full-screen scrim when `_overlay_active()` returns true: `draw_rect(Rect2(0, 0, 1280, 720), Color(C_BG.r, C_BG.g, C_BG.b, 0.82))`. The hosted overlay node sits above this scrim and renders its opaque UI on top, so the world dims behind it.

## Space backdrop

The sky behind the play field is painted art in parallax layers, one set per **region** of space (`scripts/render/SpaceBackdrop.gd`, region list and art pipeline in `specs/backgrounds.md`). Seven regions: Deep Void, Azure Nebula, Ember Nebula, Core Glow, Ice Cluster, Giant's Edge, Void Rift.

- **A child node behind `TacticalView`.** `SpaceBackdrop` is a `Node2D` with `show_behind_parent` and its own `texture_repeat` (repeat is per canvas item; on `TacticalView` it would bleed sprite edges). `TacticalView._backdrop_view()` creates it on the first draw and calls `update_view(cam_pos, cam_zoom, _current_sector_idx)` once per frame from the background pass. It returns true when the backdrop covers the screen; `TacticalView` then skips its `C_BG` fill and the procedural galaxies. The procedural star layers (§ Starfield Background) always draw on top.
- **Layers** (`LAYER_FAR` / `LAYER_BODY` / `LAYER_MID`): `far.png` opaque tile, optional `body.png` (planet, star, galaxy), `mid.png` gas / dust tile with alpha. One quad each — 3 textured draws, 6 during a crossfade.
- **Parallax.** Each layer has `pan` (layer px per world px of camera travel at `REF_ZOOM` 0.16; the play field moves 0.16) and a `zoom` exponent: the layer scales by `(cam_zoom / REF_ZOOM) ^ zoom` about the screen centre. Far 0.012 / 0.10, body 0.020 / 0.18, mid 0.034 / 0.30 — so from the widest zoom (0.045) to the closest (2.8) the far layer only scales 0.88–1.33× and every layer stays slower than the play field. Tiles are always magnified (1.5 / 1.9 px per texel at `REF_ZOOM`), so no mipmaps and no shimmer.
- **Region per sector.** `region_map(sectors, campaign_seed)`: farthest-point anchor sectors starting at the HQ, nearest anchor wins, HQ patch is always Giant's Edge, the rest shuffled by the seed (`specs/backgrounds.md`). `sector_variant(idx)` offsets the tiles and places the body. No save field.
- **Sector change.** A new `_current_sector_idx` crossfades to the new region over `FADE_TIME` (0.9 s, wall clock, runs while paused).
- **Redraw on change only.** The node keeps its draw commands; `update_view` queues a redraw only when the camera, zoom, sector or fade changed. Textures are loaded once into a static cache. No per-frame allocation.
- **Fallback.** A region without `far.png` (or `SpaceBackdrop.enabled = false`) returns false and the old flat fill + galaxies draw.
- **Dimming** is per region in `SpaceBackdrop.REGIONS` (`far`, `mid`, `body_mod`). Keep it dark: outlines, beams and HUD text must read on top.
- **Render only.** The region is never read by the sim, is not in `compute_state_hash`, and says nothing about the sector's hazards. `tests/unit/TestSpaceBackdrop.gd` checks the mapping and that only the background hook names the backdrop.

`tests/tools/BackdropShowcase.tscn` (needs a display) saves every region at three zooms under a live battle, a crossfade frame and the procedural fallback.

## Starfield Background

`StarfieldVisuals.draw_starfield()` runs inside `_draw_world()` immediately after the `C_BG` fill and before the radar grid. Three parallax star layers — `p = 0.15 / 0.45 / 0.75` (`_STARFIELD_PARALLAX`) — plus a mid-depth galaxy layer at `p = 0.35`. Each layer projects via `(star.pos − cam_pos * p) * cam_zoom + (HALF_W, HALF_H)` and culls offscreen points before `draw_circle`. Stars and galaxies are generated once per mission in `StarfieldVisuals.generate_starfield()`, seeded from `hash(target_sector_idx)` (same convention as SWEEP / STRIKE / RELIEVE) — stable across save/load, varies by sector. Mission-only state; not persisted.

Galaxies render as 4 concentric ellipses (rising alpha, shrinking radii) with a bright core; most use a neutral `C_DIM` tint, ~25% roll a `C_GALAXY_WARM` or `C_GALAXY_COOL` accent. Below `LOW_ZOOM_GATE = 0.10` galaxies skip rendering (they collapse to noise at strategic zoom); stars stay visible at all zooms. Near-layer stars twinkle by modulating alpha against `_pulse`; twinkle is frozen while `_paused` so a paused frame reads as "stopped time". `Frontier Carrier Command Background.html` at project root is the visual mockup / source-of-truth — mirror that geometry when adjusting parameters.

## SVG → World Mapping (`svg_pt`)

Blip geometry is authored in SVG with a **nose-up convention** (+y points "back" along the hull, +x is right of the nose). The renderer rotates the geometry to match the unit's `facing` and scales it to world pixels. The helper lives in `scripts/render/BlipVisuals.gd`:

```gdscript
BlipVisuals.svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2, sx: float, sy: float) -> Vector2
```

Maps an SVG point `(sx, sy)` (nose-up authoring convention) into rotated world space around screen position `sp`. `fwd` is the unit's forward vector, `perp` is the perpendicular (right of nose). SVG scale is baked in as `const SVG_S := 0.5` — SVG units in the design sheet are 2× the in-game pixel size, so a 40 px SVG silhouette renders as 20 px in-game.

**`svg_pt` / `SVG_S` have exactly one definition.** `Projectiles.hardpoint_world` (reached through the view's `_hardpoint_world` forwarder) maps a hardpoint's hull-local offset through them to get a projectile's spawn position, and that position is hashed by the lockstep state hash — so `TacticalView` holds only the `_SVG_S` alias and a one-line `_svg_pt` forwarder, never a second copy. `tests/unit/TestStaticDraw.gd` asserts the alias and the forwarder still agree with `BlipVisuals`.

**What is left of the blips.** Ships are drawn from sprites (`ShipVisuals.draw_ship`); a procedural blip only runs when no sprite and no faction placeholder exists for a `(faction, role)`. Every faction now ships art for every role it rosters, and `ShipVisuals.key_chain` routes `carrier_escort` / `carrier_super` / `support_carrier` onto `<faction>/carrier.png`, so the capital blips (`blip_player_carrier`, `blip_enemy_carrier`, `blip_support_carrier`, `blip_cruiser`, `blip_destroyer`, `blip_frigate`), the small-craft arms of `blip_wing` that have art (SCOUT / FIGHTER / HEAVY_FIGHTER / FRIGATE / DESTROYER / CRUISER), and the capital-scale helpers `cap_basis` / `cap_radius` / `CAP_SPRITE_SCALE` were **deleted** (RefactorPlan Phase 4 step 5). Do not reintroduce them; a new look goes in `ShipVisuals`.

What survives in `BlipVisuals`, and why:

| Entry point | Reachable because |
|---|---|
| `blip_transport` | no `transport.png` for any faction |
| `blip_station` | no `station.png` for any faction |
| `blip_wing` — SHUTTLE | no `shuttle.png` for any faction |
| `blip_wing` — BOMBER / GUNSHIP / RECON | art exists only for the factions that roster them |
| `blip_wing` — `_` catch-all | a 5 px circle for any unknown hull key |
| `svg_poly` / `svg_line` / `svg_pt` | the above are built from them |
| `svg_dashed_edge` / `svg_dashed_poly` / `CAP_FWD` / `CAP_PERP` | `TacticalView._draw_world` strokes the fog-of-war ghost's dashed tracking diamond with them |

`blip_wing(canvas, sp, facing, wtype, col)` dispatches with a `match` over airframe strings; each arm walks the SVG path via repeated `svg_pt` calls and draws with `draw_polyline` / `draw_colored_polygon`. When a sprite lands for one of the surviving hulls, delete that arm then — not before: a hull with missing art still has to draw as something.

## Coordinate Conventions

- **World space** — units of pixels; `WORLD_W = 19800`, `WORLD_H = 14140`. All spawn positions and unit `position` fields use world space.
- **Screen space** — viewport pixels (1280×720 logical). Convert via `w2s(world_pos) -> screen_pos` and `s2w(screen_pos) -> world_pos`.
- **Camera** — `cam_pos` is the world-space center of the viewport; `cam_zoom` scales world→screen. Both apply in `w2s` / `s2w`.
- **SVG space** — nose-up authoring convention, +x right of nose. Mapped via `_svg_pt`.

## Colors & Palette

Color constants live near the top of `TacticalStyle.gd` as `C_*`. Full palette:

- `C_BG` — viewport background (deep blue-black)
- `C_GRID` — world grid lines
- `C_FRIENDLY` — friendly blip green
- `C_ENEMY` — enemy blip red
- `C_TEXT` — primary HUD text
- `C_DIM` — secondary / faded HUD text
- `C_ACCENT` — interactive / highlight green (JUMP affordance, scan rings)
- `C_WARN` — warning amber (rearm timers, mid-hull)
- `C_DANGER` — danger red (low hull, primary target tag, transport-lost message)
- `C_SELECT` — selection ring yellow
- `C_WP` — waypoint marker green
- `C_HUD_BG` — HUD panel fill
- `C_HUD_BDR` — HUD panel border
- `C_PRIMARY` — primary mission target accent (orange)
- `C_FLASH` — explosion / impact flash (warm orange)
- `C_TRANSPORT` — resupply transport blue
- `C_ALLY` — a **teammate's** hulls in a multiplayer match: same side as the local player, but owned by another peer and therefore not yours to order. A cooler green than `C_FRIENDLY` — close enough to read as "with me", separate enough to read as "not mine". Never appears in single-player.

The radar palette is intentionally limited — when adding a new visual element, prefer reusing an existing `C_*` over introducing a new color. New palette entries belong in `SPRITES.md` first, then mirror into `TacticalStyle.gd`.

## Weapon FX — Variant Differentiation

Per-weapon variant visuals (cannon tracer width / projectile head + trail) are clustered into three **roles** so 30 variants don't require 30 silhouettes. Role data lives in `TacticalStyle.gd` (`_VARIANT_ROLE`, `_FX_HEAVY` / `_FX_LONG` / `_FX_RAPID`) — **not** in `Weapons.gd`. The combat designer's source of truth stays free of color/width concerns; visuals are a render-layer mapping.

| Role  | Look                                                 | Variants (sample) |
|-------|------------------------------------------------------|-------------------|
| HEAVY | Warm tint (blend toward `C_FLASH`), bigger head, shorter brighter trail, thicker tracer | `AP_LASER`, `PLASMA`, `FUSION`, `CLUSTER`, `PLASMA_TORP`, `PLASMA_BAT`, `HVY_PLASMA`, `CAP_CLUSTER` |
| LONG  | Brighter team hue (channels lifted), longer thinner trail, thinner sharper tracer | `RAILGUN`, `MASS_DRIVER`, `LR_MISSILE`, `LB_DUAL`, `LR_RAILGUN`, `SPINAL_MOUNT`, `CAP_LR`, `CAP_TORP_LR` |
| RAPID | Lifted toward white, smaller head, shorter trail, wider tracer (spread feel) | `GATLING`, `RAPID_TORP`, `FLAK_BURST`, `CAP_PLASMA_T` |

Stock variants (`AUTO_CANNON`, `STD_MISSILE`, `HEAVY_TORP`, etc.) carry no role entry — they render team-coloured with the legacy geometry as a baseline read.

**Cannon base tracer width** is keyed off slot class (`_CANNON_BASE_WIDTH`), so heavier mounts read thicker before any variant overlay: L_CANNON 1.0 → M 1.3 → H 1.6; CAP_LIGHT 1.4 → CAP_MED 1.8 → CAP_HEAVY 2.2. Role `width_mul` (HEAVY 1.45, LONG 0.80, RAPID 1.30) layers on top — so a Cruiser Heavy Plasma broadside lands at ~3.2 px while a Destroyer Long-Range Railgun line slugs at ~1.4 px. Enemy weapons (no `variant_id` baked) fall through to 1.0 px team-coloured tracers.

**Data plumbing** — `UnitFactory.apply_weapon_variants` (`scripts/sim/UnitFactory.gd`) stamps both `w["variant_id"]` and `w["slot_class"]` onto each hardpoint at wing spawn. `Projectiles.spawn_projectile` propagates `variant_id` onto the projectile dict; the render path in `_draw_world` calls `_variant_fx(variant_id)` to pull the role overlay, then `_variant_tint(team_col, fx)` to recolour the base.

## Travel Jump Points & Friendly Base

The persistent-hub refactor adds two world-anchored zone draws to `_draw_world` — the travel jump points and the friendly base (faint activation ring + glyph + pulse + label, all scaled by `cam_zoom`). No new palette entries — both reuse `C_*`. (The old dedicated exit/retreat jump-zone draw was removed; abandoning a mission now goes through the travel JPs.)

**Travel jump-point blips** — one per adjacent sector, from `_travel_jps` (`{pos, neighbor_idx}`). Each draws a faint activation ring (`TRAVEL_JP_RADIUS × cam_zoom`), an 8-dash outer ring, a solid inner ring + centre dot, three forward chevrons pointing out of the sector toward the destination, and the destination sector name label. The ring/chevrons/label are tinted by the **destination** sector's control color via `_sector_control_color(neighbor_idx)` — FRIENDLY green / CONTESTED `C_WARN` amber / ENEMY `C_ENEMY` red — so the player reads the destination's allegiance before committing the jump. The JP the carrier is parked on brightens and adds a `[ JUMP READY ]` prompt.

**Objective routing highlight** — when `GameManager.designated_target_idx >= 0`, the next hop toward it (`_next_hop_toward`, falling back to direct adjacency) gets an extra `C_PRIMARY` orange ring + centred `OBJECTIVE` tag drawn on top of the destination-tinted ring. Marks which jump advances the designated mission.

**Base blip** — when `_base_pos != Vector2.ZERO` **and the base is the viewer's own** (`_base_side == _local_team`; a sector holds the base of whichever side controls it, and the other side's is inert furniture with no hull, so it is not drawn), a station glyph (hexagon ring + inner hub + four docking spokes) and a dock-zone activation ring (`DOCK_RADIUS × cam_zoom`) draw at the base. Tinted `C_ACCENT` when the carrier is in dock range (`_carrier_at_friendly_base()`), `C_DIM` otherwise. Label reads `FRIENDLY BASE`, with a `[ DOCKED — SHOP / DRYDOCK ]` prompt when docked.

## Multiplayer Blip Colour

`_draw_unit` routes every blip through `_side_color(u)`, which resolves against
`_local_team` (the side the local player is on — 0 in single-player):

| Condition | Colour |
|---|---|
| `u.team != _local_team` | `C_ENEMY` |
| same side, owned by another peer | `C_ALLY` |
| same side, yours (or single-player) | `C_FRIENDLY` |

Fog is likewise side-relative: `_fog_hidden(u)` reads `_vis_set_for(_local_team)`
rather than touching `_visible_enemy_ids` directly, because a client on team 1
sees through the mirrored set. Both sets are computed every tick in
`Fog.update_visibility` and are identical on every peer — which is what lets the
*sim* read them for targeting as well.

## Carrier In-System Jump FX

Drawn in `_draw_world` just before the scan zones. Two layers:

- **Channel telegraph** — for **every** channeling carrier, friend or foe (fog
  permitting; `C_ACCENT` for your own, `C_ENEMY` otherwise): a charge ring that
  **contracts** as the jump nears (`70 + 150 × remaining_frac`, px × `cam_zoom`),
  a half-radius inner ring, a dashed vector to the destination, and a marker ring
  at the destination. The telegraph is the mechanic — the channel is
  uninterruptible, so the only counter is killing the carrier before it lands,
  and that requires seeing it charge.
- **Armed preview** (local only) — the full `CARRIER_INSYS_JUMP_RANGE` reach
  envelope around your carrier, plus a dashed line and marker at the
  cursor-clamped destination, so the player sees the envelope before committing.

Uses the `_draw_dashed_line(a, b, col, width, dash_on, dash_off)` screen-space
primitive (dash lengths are in screen px, so the stitch stays legible at any
zoom) — the generic primitive for "projected / not-yet-real" geometry.

## Projectile Impact Explosions

Three explosion tiers, dispatched in `_draw_world` on `e.kind`:

| Kind        | Life   | Scale | Rings              | Debris |
|-------------|--------|-------|--------------------|--------|
| `missile`   | 0.30 s | 0.85  | 1 (amber + cream core) | none |
| `torpedo`   | 0.50 s | 1.10  | 2 (warn + amber + cream core) | 3 short arcs |
| `death`     | 0.70 / 1.30 s | 1.5 / 1.7 | small-craft / capital F4/F5 layout | 0 / 6 debris |

With the explosion sprites present, all three tiers draw the sprite flipbook instead of the rings (§ Effect sprites); the rings are the fallback.

`death` is the legacy unit-kill tier (capital vs small craft branches on `e.capital`). Impact tiers fire from `Projectiles.advance_projectiles` immediately on confirmed impact — independent of whether the damage roll lands (VETERAN_CREW absorb still shows the burst; the impact happened, the damage didn't). Dodged projectiles (evasion roll succeeds) are consumed silently with no explosion.

Spawn via `_spawn_impact_explosion(pos, kind)` for impact tiers, `_spawn_explosion(unit)` for unit deaths. Both write to the shared `_explosions` array; the render branch in `_draw_world` does the dispatch.

## Jump FX

World-anchored hyperspace burst — the same TTL-dict-in-`_process`, drawn-in-`_draw_world` family as `_pings` / `_explosions`. `spawn_jump_fx(world_pos, kind)` (kind = `"arrival"` / `"departure"`) appends `{pos, ttl, life, kind}` to `_jump_fx` and plays the shared jump tone; `_decay_ttl_list(_jump_fx, delta)` ticks it each frame, `WorldFxVisuals.draw_jump_fx()` renders it from `_draw_world` (offscreen entries culled via `_on_screen`).

- **Triggers** — departure fires in `_begin_jump` at the carrier's current position before the sector unloads; arrival fires in `_load_sector` at the drop-in point (replaces the legacy thin jump-in flash — the richer burst reads as a real jump).
- **Life** — `JUMP_FX_LIFE = 0.7 s`. Alpha is driven by `ttl / life` (1→0); `prog = 1 - t` drives the streak expansion.
- **Primitive** — 24 radial streaks (`draw_line`) + an expanding `draw_arc` ring + a white `draw_circle` core flash. Streaks mirror JumpTransition's streak field. Tinted `C_ACCENT` (ring/core lift to white) — no new palette entry.
- **Arrival vs departure** — departure streaks fly *outward* from the centre as `prog` rises; arrival streaks rush *inward*, collapsing onto the drop point.
- **Camera / pause** — all radii (streak length, ring, core) are pre-multiplied by `cam_zoom` so the burst stays world-scaled at any zoom. Tick is gated on the standard `_process` decay path, so a paused frame holds the burst frozen.

## War-Tick Chips

`_wartick_chips` are TTL dicts (`{msg, ttl, life, col}`) on the same decay path as the notification chip, reusing that chip's box style (`draw_rect` fill + border + left accent line + label). They stack centred below the top bar at `y = 102` (just under the general-notification band at `76..98`), drawn in screen space by `_draw_wartick_chips(font)` from `_draw_hud`. When the war advances, a `WAR ADVANCED (reason)` chip plus up to `WARTICK_FLIP_CHIPS` per-sector flip chips (and a `+N MORE SECTOR CHANGES` overflow chip) are pushed; each flip chip is tinted by the new control color via `_control_color`. Mission-only; not persisted.

## War-Map Overlay (`WarMapDisplay`)

The reusable war-map renderer now draws a distinct "YOU ARE HERE" marker (double concentric ring + spokes) at the carrier's current sector, and roots the active BFS jump route at the current sector → designated target (falling back to HQ when the current sector is unset).

## Common Pitfalls

- **`draw_colored_polygon(pts, color)` takes a single `Color`, not `PackedColorArray`.** Passing an array yields a runtime cast error in GDScript. (See also `conventions.md`.)
- **Blip geometry is rotated by `facing`, not by node `rotation`.** `TUnit` is a plain data object, not a Node2D — there's no scene-tree rotation. The `facing` float is fed into `fwd = Vector2.RIGHT.rotated(facing)`, and every `_svg_pt` call uses that.
- **Don't `queue_redraw()` inside `_draw()`.** That triggers an infinite redraw loop. Trigger from `_process`, input handlers, or signal callbacks.
