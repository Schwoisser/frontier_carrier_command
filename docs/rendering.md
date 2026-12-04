# Rendering

> **2026-12-04: ships are moving to image sprites.** See `CLAUDE.md` § Visual Style and `specs/sprite-assets.md`. Everything below describes the procedural blips, which remain as the fallback for a ship without a sprite and as the way the HUD and effects are drawn.

Procedural draw rules. The game uses **no sprites and no textures** — every blip, HUD element, and effect is composed from Godot `draw_*` calls. The aesthetic is monochrome radar: dark background, geometric blips, dashed route lines, soft glows.

The blip silhouette geometry, palette, and effect rules are specified in `SPRITES.md` and visualised in `Frontier Carrier Command Sprites.html` (a Claude-Design-generated SVG sprite sheet). When adding or revising a blip, **mirror the SVG geometry from that sheet directly into `draw_*` calls** — the sheet is the design source of truth, but rendering stays procedural.

## Draw Pass Layout

`TacticalView` overrides Godot's single `_draw()` hook. `_draw()` calls `_draw_world()` first (world-space units, projectiles, hazards, trails), then `_draw_hud()` for screen-space HUD, panels, and overlays. `_draw_world()` is a plain method, not a separate canvas/world layer. Trigger any redraw with `queue_redraw()`.

All `draw_*` calls live inside `_draw()` or its callees. Calling `draw_line(...)` from `_process` or a callback is a silent no-op (the canvas isn't flushed outside the redraw pass).

**Wings render as formations, not as one blip.** A small-craft wing is 5 TUnits in `_units` sharing one `wing_idx`; each craft is drawn by the existing `_blip_wing` dispatcher at its own `position` and `facing`. No new draw helpers were added for the formation refactor — the V-wedge geometry comes purely from per-craft world positions computed in `_move_follower` (`leader.position + perp * sx - fwd * sy` using the `_FORMATION_V` offsets). Trails are per-craft as well; `_advance_projectiles` and `_update_weapons` already iterate `_units.values()`, so projectile origins and impact effects scale up automatically. The `N/M` craft count badge in the wings panel is the only new chrome.

**Overlays draw above a scrim, not inside `_draw()`.** The persistent-tactical-hub overlays (StrategicOverlay, LoadoutScreen, DrydockOverlay, DebriefScreen) are *hosted child scenes* on a TacticalView-owned CanvasLayer (layer 50, opened via `open_overlay`) — they are full scenes with their own draw/UI, **not** procedural `draw_*` calls inside TacticalView's `_draw()`. To separate them from the live world, the last thing `_draw_hud()` does is paint a full-screen scrim when `_overlay_active()` returns true: `draw_rect(Rect2(0, 0, 1280, 720), Color(C_BG.r, C_BG.g, C_BG.b, 0.82))`. The hosted overlay node sits above this scrim and renders its opaque UI on top, so the world dims behind it.

## Starfield Background

`_draw_starfield()` runs inside `_draw_world()` immediately after the `C_BG` fill and before the radar grid. Three parallax star layers — `p = 0.15 / 0.45 / 0.75` (`_STARFIELD_PARALLAX`) — plus a mid-depth galaxy layer at `p = 0.35`. Each layer projects via `(star.pos − cam_pos * p) * cam_zoom + (HALF_W, HALF_H)` and culls offscreen points before `draw_circle`. Stars and galaxies are generated once per mission in `_generate_starfield()`, seeded from `hash(target_sector_idx)` (same convention as SWEEP / STRIKE / RELIEVE) — stable across save/load, varies by sector. Mission-only state; not persisted.

Galaxies render as 4 concentric ellipses (rising alpha, shrinking radii) with a bright core; most use a neutral `C_DIM` tint, ~25% roll a `C_GALAXY_WARM` or `C_GALAXY_COOL` accent. Below `LOW_ZOOM_GATE = 0.10` galaxies skip rendering (they collapse to noise at strategic zoom); stars stay visible at all zooms. Near-layer stars twinkle by modulating alpha against `_pulse`; twinkle is frozen while `_paused` so a paused frame reads as "stopped time". `Frontier Carrier Command Background.html` at project root is the visual mockup / source-of-truth — mirror that geometry when adjusting parameters.

## SVG → World Mapping (`_svg_pt`)

Blip geometry is authored in SVG with a **nose-up convention** (+y points "back" along the hull, +x is right of the nose). The renderer rotates the geometry to match the unit's `facing` and scales it to world pixels. The helper:

```gdscript
_svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2, sx: float, sy: float) -> Vector2
```

Maps an SVG point `(sx, sy)` (nose-up authoring convention) into rotated world space around screen position `sp`. `fwd` is the unit's forward vector, `perp` is the perpendicular (right of nose). SVG scale is baked into the function as `const _SVG_S := 0.5` — SVG units in the design sheet are 2× the in-game pixel size, so a 40 px SVG silhouette renders as 20 px in-game.

**Capital sprites render at 2×.** `_CAP_SPRITE_SCALE = 2.0` in `TacticalView.gd`. Capital blip functions (`_blip_player_carrier`, `_blip_enemy_carrier`, `_blip_support_carrier`, `_blip_cruiser`, `_blip_destroyer`, `_blip_frigate`) pre-multiply the `(fwd, perp)` basis by this constant before any `_svg_*` call — every routed point is doubled in world space, so the in-game silhouette is twice the size implied by the SVG dimensions in their headers. Capital `draw_circle` radii bypass the `_svg_pt` basis transform — use the `_cap_radius(r)` helper to convert an SVG radius into scaled pixels (it pre-multiplies by `_SVG_S * 2.0 * _CAP_SPRITE_SCALE`). `_blip_frigate` scales its `_svg_dashed_poly` `dash_on/dash_off` by `_CAP_SPRITE_SCALE` so the dart-stitch pattern stays visually proportional. When adding new capital blips, mirror this — set the basis through `_cap_basis` (which already pre-scales), use `_cap_radius` for any `draw_circle` radii, and scale dash widths manually.

Capitals have per-airframe blip functions (`_blip_player_carrier`, `_blip_enemy_carrier`, `_blip_support_carrier`, `_blip_cruiser`, `_blip_destroyer`, `_blip_frigate`). Small-craft blips are dispatched through a single `_blip_wing(sp, facing, wtype, col)` with a `match` over airframe strings (SCOUT, FIGHTER, HEAVY_FIGHTER, BOMBER, GUNSHIP, RECON/Stealth) — splitting per-airframe is a future refactor. Each helper takes a `facing: float` parameter and walks the SVG path via repeated `_svg_pt` calls into a `PackedVector2Array`, then draws via `draw_polyline` or `draw_colored_polygon`.

## Coordinate Conventions

- **World space** — units of pixels; `WORLD_W = 19800`, `WORLD_H = 14140`. All spawn positions and unit `position` fields use world space.
- **Screen space** — viewport pixels (1280×720 logical). Convert via `w2s(world_pos) -> screen_pos` and `s2w(screen_pos) -> world_pos`.
- **Camera** — `cam_pos` is the world-space center of the viewport; `cam_zoom` scales world→screen. Both apply in `w2s` / `s2w`.
- **SVG space** — nose-up authoring convention, +x right of nose. Mapped via `_svg_pt`.

## Colors & Palette

Color constants live near the top of `TacticalView.gd` as `C_*`. Full palette:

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

The radar palette is intentionally limited — when adding a new visual element, prefer reusing an existing `C_*` over introducing a new color. New palette entries belong in `SPRITES.md` first, then mirror into `TacticalView.gd`.

## Weapon FX — Variant Differentiation

Per-weapon variant visuals (cannon tracer width / projectile head + trail) are clustered into three **roles** so 30 variants don't require 30 silhouettes. Role data lives in `TacticalView.gd` (`_VARIANT_ROLE`, `_FX_HEAVY` / `_FX_LONG` / `_FX_RAPID`) — **not** in `Weapons.gd`. The combat designer's source of truth stays free of color/width concerns; visuals are a render-layer mapping.

| Role  | Look                                                 | Variants (sample) |
|-------|------------------------------------------------------|-------------------|
| HEAVY | Warm tint (blend toward `C_FLASH`), bigger head, shorter brighter trail, thicker tracer | `AP_LASER`, `PLASMA`, `FUSION`, `CLUSTER`, `PLASMA_TORP`, `PLASMA_BAT`, `HVY_PLASMA`, `CAP_CLUSTER` |
| LONG  | Brighter team hue (channels lifted), longer thinner trail, thinner sharper tracer | `RAILGUN`, `MASS_DRIVER`, `LR_MISSILE`, `LB_DUAL`, `LR_RAILGUN`, `SPINAL_MOUNT`, `CAP_LR`, `CAP_TORP_LR` |
| RAPID | Lifted toward white, smaller head, shorter trail, wider tracer (spread feel) | `GATLING`, `RAPID_TORP`, `FLAK_BURST`, `CAP_PLASMA_T` |

Stock variants (`AUTO_CANNON`, `STD_MISSILE`, `HEAVY_TORP`, etc.) carry no role entry — they render team-coloured with the legacy geometry as a baseline read.

**Cannon base tracer width** is keyed off slot class (`_CANNON_BASE_WIDTH`), so heavier mounts read thicker before any variant overlay: L_CANNON 1.0 → M 1.3 → H 1.6; CAP_LIGHT 1.4 → CAP_MED 1.8 → CAP_HEAVY 2.2. Role `width_mul` (HEAVY 1.45, LONG 0.80, RAPID 1.30) layers on top — so a Cruiser Heavy Plasma broadside lands at ~3.2 px while a Destroyer Long-Range Railgun line slugs at ~1.4 px. Enemy weapons (no `variant_id` baked) fall through to 1.0 px team-coloured tracers.

**Data plumbing** — `_apply_weapon_variants` (`TacticalView.gd`) stamps both `w["variant_id"]` and `w["slot_class"]` onto each hardpoint at wing spawn. `_spawn_projectile` propagates `variant_id` onto the projectile dict; the render path in `_draw_world` calls `_variant_fx(variant_id)` to pull the role overlay, then `_variant_tint(team_col, fx)` to recolour the base.

## Travel Jump Points & Friendly Base

The persistent-hub refactor adds two world-anchored zone draws to `_draw_world` — the travel jump points and the friendly base (faint activation ring + glyph + pulse + label, all scaled by `cam_zoom`). No new palette entries — both reuse `C_*`. (The old dedicated exit/retreat jump-zone draw was removed; abandoning a mission now goes through the travel JPs.)

**Travel jump-point blips** — one per adjacent sector, from `_travel_jps` (`{pos, neighbor_idx}`). Each draws a faint activation ring (`TRAVEL_JP_RADIUS × cam_zoom`), an 8-dash outer ring, a solid inner ring + centre dot, three forward chevrons pointing out of the sector toward the destination, and the destination sector name label. The ring/chevrons/label are tinted by the **destination** sector's control color via `_sector_control_color(neighbor_idx)` — FRIENDLY green / CONTESTED `C_WARN` amber / ENEMY `C_ENEMY` red — so the player reads the destination's allegiance before committing the jump. The JP the carrier is parked on brightens and adds a `[ JUMP READY ]` prompt.

**Objective routing highlight** — when `GameManager.designated_target_idx >= 0`, the next hop toward it (`_next_hop_toward`, falling back to direct adjacency) gets an extra `C_PRIMARY` orange ring + centred `OBJECTIVE` tag drawn on top of the destination-tinted ring. Marks which jump advances the designated mission.

**Friendly-base blip** — when `_base_pos != Vector2.ZERO`, a station glyph (hexagon ring + inner hub + four docking spokes) and a dock-zone activation ring (`DOCK_RADIUS × cam_zoom`) draw at the base. Tinted `C_ACCENT` when the carrier is in dock range (`_carrier_at_friendly_base()`), `C_DIM` otherwise. Label reads `FRIENDLY BASE`, with a `[ DOCKED — SHOP / DRYDOCK ]` prompt when docked.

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
`_update_visibility` and are identical on every peer — which is what lets the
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
| `death`     | 0.55 / 0.85 s | 1.5 / 1.7 | small-craft / capital F4/F5 layout | 0 / 6 debris |

`death` is the legacy unit-kill tier (capital vs small craft branches on `e.capital`). Impact tiers fire from `_advance_projectiles` immediately on confirmed impact — independent of whether the damage roll lands (VETERAN_CREW absorb still shows the burst; the impact happened, the damage didn't). Dodged projectiles (evasion roll succeeds) are consumed silently with no explosion.

Spawn via `_spawn_impact_explosion(pos, kind)` for impact tiers, `_spawn_explosion(unit)` for unit deaths. Both write to the shared `_explosions` array; the render branch in `_draw_world` does the dispatch.

## Jump FX

World-anchored hyperspace burst — the same TTL-dict-in-`_process`, drawn-in-`_draw_world` family as `_pings` / `_explosions`. `spawn_jump_fx(world_pos, kind)` (kind = `"arrival"` / `"departure"`) appends `{pos, ttl, life, kind}` to `_jump_fx` and plays the shared jump tone; `_decay_ttl_list(_jump_fx, delta)` ticks it each frame, `_draw_jump_fx()` renders it from `_draw_world` (offscreen entries culled via `_on_screen`).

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
