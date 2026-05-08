# GDScript Conventions (Godot 4.6)

- All `draw_*` calls are in `_draw()` / `_draw_world()` overrides; trigger with `queue_redraw()`
- Blip silhouettes follow the SVG geometry in `Frontier Carrier Command Sprites.html` (scale 0.5 — SVG units are 2× the in-game pixel size). Use `_svg_pt(sp, fwd, perp, scale, sx, sy)` in `TacticalView.gd` to map SVG points (nose-up convention, +x = right of nose) into rotated world space
- **No `sinf/cosf/absf/lerpf`** — use `sin/cos/abs/lerp`
- **`Dictionary.get()` returns `Variant`** — always annotate: `var x: int = dict.get("key", 0)`
- **Array index `[]` returns `Variant`** — cast or annotate explicitly
- **`abs(sin(...))` returns `Variant`** — wrap with `float(...)`
- **`draw_colored_polygon(pts, color)`** takes a single `Color`, not `PackedColorArray`
- **`Rect2` has no `.ZERO`** — use `Rect2()` instead
- `enum SectorControl` (not `Control`) to avoid shadowing Godot's built-in `Control` class
- `MissionData.MissionType` is the single source of truth for mission type enum
