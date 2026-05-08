# Rendering

Procedural draw rules. The game uses **no sprites and no textures** — every blip, HUD element, and effect is composed from Godot `draw_*` calls. The aesthetic is monochrome radar: dark background, geometric blips, dashed route lines, soft glows.

The blip silhouette geometry, palette, and effect rules are specified in `SPRITES.md` and visualised in `Frontier Carrier Command Sprites.html` (a Claude-Design-generated SVG sprite sheet). When adding or revising a blip, **mirror the SVG geometry from that sheet directly into `draw_*` calls** — the sheet is the design source of truth, but rendering stays procedural.

## Draw Pass Layout

`TacticalView` has two override hooks:

- `_draw()` — screen-space HUD, panels, overlays. Triggered by `queue_redraw()`.
- `_draw_world()` — world-space units, projectiles, hazards, trails. Same trigger.

All `draw_*` calls live inside one of these two overrides. Calling `draw_line(...)` from `_process` or a callback is a silent no-op (the canvas isn't flushed outside the redraw pass).

**Wings render as formations, not as one blip.** A small-craft wing is 5 TUnits in `_units` sharing one `wing_idx`; each craft is drawn by the existing `_blip_<airframe>` helper at its own `position` and `facing`. No new draw helpers were added for the formation refactor — the V-wedge geometry comes purely from per-craft world positions computed in `_move_follower` (`leader.position + perp * sx - fwd * sy` using the `_FORMATION_V` offsets). Trails are per-craft as well; `_advance_projectiles` and `_update_weapons` already iterate `_units.values()`, so projectile origins and impact effects scale up automatically. The `N/M` craft count badge in the wings panel is the only new chrome.

## SVG → World Mapping (`_svg_pt`)

Blip geometry is authored in SVG with a **nose-up convention** (+y points "back" along the hull, +x is right of the nose). The renderer rotates the geometry to match the unit's `facing` and scales it to world pixels. The helper:

```gdscript
_svg_pt(sp: Vector2, fwd: Vector2, perp: Vector2, scale: float, sx: float, sy: float) -> Vector2
```

Maps an SVG point `(sx, sy)` into rotated world space around screen position `sp`. `fwd` is the unit's forward vector, `perp` is the perpendicular (right of nose). `scale` is the SVG-to-pixel ratio.

**Scale 0.5** — SVG units in the design sheet are 2× the in-game pixel size. A 40 px SVG silhouette renders as 20 px in-game. Always use `scale = 0.5` when porting geometry from the sprite sheet.

Per-airframe blip functions (`_blip_scout`, `_blip_fighter`, `_blip_frigate`, `_blip_cruiser`, etc.) live in `TacticalView.gd`. Each takes a `facing: float` parameter and walks the SVG path via repeated `_svg_pt` calls into a `PackedVector2Array`, then draws via `draw_polyline` or `draw_colored_polygon`.

## Coordinate Conventions

- **World space** — units of pixels; `WORLD_W = 7000`, `WORLD_H = 5000`. All spawn positions and unit `position` fields use world space.
- **Screen space** — viewport pixels (1280×720 logical). Convert via `w2s(world_pos) -> screen_pos` and `s2w(screen_pos) -> world_pos`.
- **Camera** — `cam_pos` is the world-space center of the viewport; `cam_zoom` scales world→screen. Both apply in `w2s` / `s2w`.
- **SVG space** — nose-up authoring convention, +x right of nose. Mapped via `_svg_pt`.

## Colors & Palette

Color constants live near the top of `TacticalView.gd` as `C_*` (e.g. `C_FRIENDLY`, `C_ENEMY`, `C_PRIMARY`, `C_DIM`, `C_HUD_BG`, `C_HUD_BDR`, `C_TRANSPORT`). The radar palette is intentionally limited — when adding a new visual element, prefer reusing an existing `C_*` over introducing a new color. New palette entries belong in `SPRITES.md` first, then mirror into `TacticalView.gd`.

## Common Pitfalls

- **`draw_colored_polygon(pts, color)` takes a single `Color`, not `PackedColorArray`.** Passing an array yields a runtime cast error in GDScript. (See also `conventions.md`.)
- **Blip geometry is rotated by `facing`, not by node `rotation`.** `TUnit` is a plain data object, not a Node2D — there's no scene-tree rotation. The `facing` float is fed into `fwd = Vector2.RIGHT.rotated(facing)`, and every `_svg_pt` call uses that.
- **Don't `queue_redraw()` inside `_draw()`.** That triggers an infinite redraw loop. Trigger from `_process`, input handlers, or signal callbacks.
