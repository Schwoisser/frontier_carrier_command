# GDScript Conventions (Godot 4.6)

Gotchas — things that fail at compile or runtime if you forget. For project anatomy and per-domain references see `CLAUDE.md`. For procedural rendering rules and the `_svg_pt` SVG-to-world mapping, see `rendering.md`.

## Drawing

- **All `draw_*` calls live in `_draw()` / `_draw_world()` overrides; trigger with `queue_redraw()`.**
  Why: Godot only flushes draw commands during the canvas redraw pass. Calling `draw_line` outside `_draw()` is a silent no-op.
- **`draw_colored_polygon(pts, color)` takes a single `Color`, not `PackedColorArray`.**
  Why: the GDScript signature accepts only `Color` — passing a `PackedColorArray` (which works in C++) yields a runtime cast error.

## Math

- **No `sinf` / `cosf` / `absf` / `lerpf` — use `sin` / `cos` / `abs` / `lerp`.**
  Why: GDScript only exposes the unsuffixed forms. The `*f` suffixed names are GDExtension/C++ symbols and won't resolve.
- **`abs(sin(...))` returns `Variant` — wrap with `float(...)`.**
  Why: `sin()` returns a typed float, but `abs()` on a `Variant` arg widens the return back to `Variant`. Without the cast, downstream typed code refuses the value.

## Variant Pitfalls

- **`Dictionary.get()` returns `Variant` — always annotate or cast.**
  Why: untyped `var x = dict.get("key", 0)` propagates `Variant` through every assignment. Annotate: `var x: int = dict.get("key", 0)` (the default value type informs the cast).
- **Array index `[]` returns `Variant` — cast or annotate.**
  Why: same root cause as `Dictionary.get()`. Even on a typed `Array[int]`, the indexing operator drops the type. `var n: int = arr[0]`.

## Naming

- **Avoid type names that shadow Godot built-ins.**
  Why: declaring `enum Control { ... }` shadows the global `Control` class and breaks any subsequent `extends Control` or `class_name Control` in the same scope. Prefix with the domain — `SectorControl`, not `Control`. Watch for: `Control`, `Node`, `Path`, `Object`, `RID`, `Tween`, `Window`, `Color`, `Rect2`.
- **Single source of truth for canonical enums.**
  Why: e.g. `MissionData.MissionType` is *the* mission-type enum — every screen, mission generator, and save/load path imports it. Defining a parallel enum elsewhere drifts silently and corrupts saves. Each game enum has one canonical home, listed in `CLAUDE.md` § Data Classes.

## Misc Built-ins

- **`Rect2` has no `.ZERO` — use `Rect2()` instead.**
  Why: most numeric types have `.ZERO` constants (`Vector2.ZERO`, `Color()` defaults to black). `Rect2.ZERO` does not exist; the default constructor produces the empty `Rect2(0, 0, 0, 0)` you want.

## Nodes & Scene Tree

- **`@onready` lookups happen *before* `_ready()`, but *after* the node enters the tree.**
  Why: `@onready var x = $Path` resolves at scene-tree entry. If the target node is added later (instantiated dynamically), `@onready` returns `null` silently. For dynamic children, look up in `_ready()` or later.
- **`@export var x: Type` requires a type annotation to appear in the inspector.**
  Why: untyped `@export var x` shows up but with no editor widget. Always annotate the type — `@export var speed: float = 1.0` — so Godot can render the right control.

## Signals (Godot 4 callable form)

- **Use `obj.signal_name.connect(callable)`, not the legacy string form.**
  Why: Godot 3's `connect("signal_name", target, "method")` is removed in 4. Connect via the signal property: `obj.died.connect(_on_died)`. Compile-time checked, auto-disconnects when the receiver frees.
- **Disconnects are automatic on `queue_free()` — but only for the receiver.**
  Why: if the *emitter* persists and the receiver was freed without `queue_free()` (e.g. `unparent_node = null`), the signal still fires into a dangling Callable. Always free via `queue_free()` so Godot can scrub connections.

## RNG

- **Use a per-call `RandomNumberGenerator` for deterministic generation; `randi()` is global and unseeded across sessions.**
  Why: campaign procedural systems (sector map, mission rolls) need reproducibility for testing and save-replay. Construct an `RNG` with an explicit `seed`, pass it down the call stack. Don't mix `randi()` and a seeded RNG in the same generator — the global state pollutes determinism.
- **`RandomNumberGenerator.new()` without `randomize()` produces the same sequence every run.**
  Why: useful for tests, surprising in production. Either call `rng.randomize()` for entropy, or seed explicitly: `rng.seed = mission_seed`.
