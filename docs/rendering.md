# Rendering

Procedural draw rules. The game uses **no sprites and no textures** — every blip, HUD element, and effect is composed from Godot `draw_*` calls. The aesthetic is monochrome radar: dark background, geometric blips, dashed route lines, soft glows.

The blip silhouette geometry, palette, and effect rules are specified in `SPRITES.md` and visualised in `Frontier Carrier Command Sprites.html` (a Claude-Design-generated SVG sprite sheet). When adding or revising a blip, **mirror the SVG geometry from that sheet directly into `draw_*` calls** — the sheet is the design source of truth, but rendering stays procedural.

## Draw Pass Layout

`TacticalView` overrides Godot's single `_draw()` hook. `_draw()` calls `_draw_world()` first (world-space units, projectiles, hazards, trails), then `_draw_hud()` for screen-space HUD, panels, and overlays. `_draw_world()` is a plain method, not a separate canvas/world layer. Trigger any redraw with `queue_redraw()`.

All `draw_*` calls live inside `_draw()` or its callees. Calling `draw_line(...)` from `_process` or a callback is a silent no-op (the canvas isn't flushed outside the redraw pass).

**Wings render as formations, not as one blip.** A small-craft wing is 5 TUnits in `_units` sharing one `wing_idx`; each craft is drawn by the existing `_blip_wing` dispatcher at its own `position` and `facing`. No new draw helpers were added for the formation refactor — the V-wedge geometry comes purely from per-craft world positions computed in `_move_follower` (`leader.position + perp * sx - fwd * sy` using the `_FORMATION_V` offsets). Trails are per-craft as well; `_advance_projectiles` and `_update_weapons` already iterate `_units.values()`, so projectile origins and impact effects scale up automatically. The `N/M` craft count badge in the wings panel is the only new chrome.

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
- `C_ACCENT` — interactive / highlight green (RETREAT, scan rings)
- `C_WARN` — warning amber (rearm timers, mid-hull)
- `C_DANGER` — danger red (low hull, primary target tag, transport-lost message)
- `C_SELECT` — selection ring yellow
- `C_WP` — waypoint marker green
- `C_HUD_BG` — HUD panel fill
- `C_HUD_BDR` — HUD panel border
- `C_PRIMARY` — primary mission target accent (orange)
- `C_FLASH` — explosion / impact flash (warm orange)
- `C_TRANSPORT` — resupply transport blue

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

## Projectile Impact Explosions

Three explosion tiers, dispatched in `_draw_world` on `e.kind`:

| Kind        | Life   | Scale | Rings              | Debris |
|-------------|--------|-------|--------------------|--------|
| `missile`   | 0.30 s | 0.85  | 1 (amber + cream core) | none |
| `torpedo`   | 0.50 s | 1.10  | 2 (warn + amber + cream core) | 3 short arcs |
| `death`     | 0.55 / 0.85 s | 1.5 / 1.7 | small-craft / capital F4/F5 layout | 0 / 6 debris |

`death` is the legacy unit-kill tier (capital vs small craft branches on `e.capital`). Impact tiers fire from `_advance_projectiles` immediately on confirmed impact — independent of whether the damage roll lands (VETERAN_CREW absorb still shows the burst; the impact happened, the damage didn't). Dodged projectiles (evasion roll succeeds) are consumed silently with no explosion.

Spawn via `_spawn_impact_explosion(pos, kind)` for impact tiers, `_spawn_explosion(unit)` for unit deaths. Both write to the shared `_explosions` array; the render branch in `_draw_world` does the dispatch.

## Common Pitfalls

- **`draw_colored_polygon(pts, color)` takes a single `Color`, not `PackedColorArray`.** Passing an array yields a runtime cast error in GDScript. (See also `conventions.md`.)
- **Blip geometry is rotated by `facing`, not by node `rotation`.** `TUnit` is a plain data object, not a Node2D — there's no scene-tree rotation. The `facing` float is fed into `fwd = Vector2.RIGHT.rotated(facing)`, and every `_svg_pt` call uses that.
- **Don't `queue_redraw()` inside `_draw()`.** That triggers an infinite redraw loop. Trigger from `_process`, input handlers, or signal callbacks.
