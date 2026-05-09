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

## Common Pitfalls

- **`draw_colored_polygon(pts, color)` takes a single `Color`, not `PackedColorArray`.** Passing an array yields a runtime cast error in GDScript. (See also `conventions.md`.)
- **Blip geometry is rotated by `facing`, not by node `rotation`.** `TUnit` is a plain data object, not a Node2D — there's no scene-tree rotation. The `facing` float is fed into `fwd = Vector2.RIGHT.rotated(facing)`, and every `_svg_pt` call uses that.
- **Don't `queue_redraw()` inside `_draw()`.** That triggers an infinite redraw loop. Trigger from `_process`, input handlers, or signal callbacks.
