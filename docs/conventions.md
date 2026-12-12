# GDScript Conventions (Godot 4.6)

Gotchas — things that fail at compile or runtime if you forget. For project anatomy and per-domain references see `CLAUDE.md`. For procedural rendering rules and the `_svg_pt` SVG-to-world mapping, see `rendering.md`.

## Drawing

- **All `draw_*` calls live in `_draw()` / `_draw_world()` overrides; trigger with `queue_redraw()`.**
  Why: Godot only flushes draw commands during the canvas redraw pass. Calling `draw_line` outside `_draw()` is a silent no-op.
- **`draw_colored_polygon(pts, color)` takes a single `Color`, not `PackedColorArray`.**
  Why: the GDScript signature accepts only `Color` — passing a `PackedColorArray` (which works in C++) yields a runtime cast error.

### Capital Sprites

- **Capital blips render at `_CAP_SPRITE_SCALE = 2.0`. Use the `_cap_radius(r)` helper for `draw_circle` radii — it pre-multiplies `r * _SVG_S * 2.0 * _CAP_SPRITE_SCALE`.**
  Why: capital blip functions pre-scale the `(fwd, perp)` basis but `draw_circle` radii bypass the basis, so manually scaling radii inline (the prior pattern) drifts when the constant changes. See `rendering.md` for the full SVG → world mapping.

## Math

- **Trig and roots have no `*f` suffix — use `sin`, `cos`, `tan`, `atan2`, `sqrt`.**
  Why: there is no `sinf` / `cosf` / `sqrtf` in GDScript. Trig functions return typed floats directly off the unsuffixed name.
- **Most other math has both forms — prefer the typed `*f` when both inputs are floats.**
  Why: `abs`/`absf`, `min`/`minf`, `max`/`maxf`, `clamp`/`clampf`, `wrap`/`wrapf`, `sign`/`signf`, `lerp`/`lerpf`, `snapped`/`snappedf` all exist. The `*f` form skips Variant boxing and reads as a clear "this is a float op". Mixed-type inputs (one int, one float) use the unsuffixed form.
- **`abs(sin(...))` returns `Variant` — wrap with `float(...)` only when the receiving slot is strictly-typed `float` and the compiler complains.**
  Why: the unsuffixed `abs()` widens its return to `Variant`, but the implicit Variant→float coercion works in untyped sites and most function arguments. Don't preemptively wrap every site; reach for `absf(...)` instead if you want a typed result up front.

## Reflection on scripts

- **A `const X = preload(...)` resolves to the CLASS, not to a `Script` object — call non-static `Script` methods through a `Script`-typed local.**
  Why: `X.get_script_method_list()` / `X.get_script_constant_map()` are parse errors ("Cannot call non-static function ... on the class ... directly. Make an instance instead."), and a parse error in a test file aborts the whole `TestRunner` at suite construction, so you get zero results rather than one red suite. Assign first: `var sc: Script = X` then `sc.get_script_constant_map()`. This bit three separate suites in one session (`TestAbstractCombat`, `TestTacticalPalette` ×2).

## Variant Pitfalls

- **`Dictionary.get()` returns `Variant` — always annotate or cast.**
  Why: untyped `var x = dict.get("key", 0)` propagates `Variant` through every assignment. Annotate: `var x: int = dict.get("key", 0)` (the default value type informs the cast).
- **Array index `[]` returns `Variant` — cast or annotate.**
  Why: same root cause as `Dictionary.get()`. Even on a typed `Array[int]`, the indexing operator drops the type. `var n: int = arr[0]`.

## Naming

- **Avoid type names that shadow Godot built-ins.**
  Why: declaring `enum Control { ... }` shadows the global `Control` class and breaks any subsequent `extends Control` or `class_name Control` in the same scope. Prefix with the domain — `SectorControl`, not `Control`. Watch for Node-hierarchy names: `Control`, `Node`, `Path`, `Object`, `RID`, `Tween`, `Window`. Value types (`Color`, `Rect2`, `Vector2`) aren't subclassed via `extends`/`class_name` so they don't collide the same way.
- **Single source of truth for canonical enums.**
  Why: e.g. `MissionData.MissionType` is *the* mission-type enum — every screen, mission generator, and save/load path imports it. Defining a parallel enum elsewhere drifts silently and corrupts saves. Each game enum has one canonical home, listed in `CLAUDE.md` § Data Classes.
- **Reference a newly-added `class_name` via `const X = preload(...)`, not its bare global name.**
  Why: the editor populates `.godot/global_script_class_cache.cfg` (gitignored) on import — that cache is what makes a bare `class_name` resolvable globally. A headless / CLI run from a clean checkout may not have regenerated it yet, so a bare-name reference to a *brand-new* class can fail to resolve on a cold boot. `const Foo = preload("res://path/Foo.gd")` (or preload the `.tscn`) resolves deterministically regardless of the cache. See `TacticalView.gd`'s `StrategicOverlayScene` / `DrydockOverlayScene` preloads (the classes declare `class_name`, but `TacticalView` preloads them rather than naming them globally).

## Misc Built-ins

- **`Rect2` has no `.ZERO` — use `Rect2()` instead.**
  Why: most numeric types have `.ZERO` constants (`Vector2.ZERO`, `Color()` defaults to black). `Rect2.ZERO` does not exist; the default constructor produces the empty `Rect2(0, 0, 0, 0)` you want.

## Nodes & Scene Tree

- **`@onready` lookups happen *before* `_ready()`, but *after* the node enters the tree.**
  Why: `@onready var x = $Path` resolves at scene-tree entry. If the target node is added later (instantiated dynamically), `@onready` returns `null` silently. For dynamic children, look up in `_ready()` or later.
- **`@export var x: Type` requires a type annotation to appear in the inspector.**
  Why: untyped `@export var x` shows up but with no editor widget. Always annotate the type — `@export var speed: float = 1.0` — so Godot can render the right control.

### Overlays / CanvasLayer hosting

- **Host an existing full-screen Control/Node2D screen as an in-game overlay on a child `CanvasLayer` instead of rewriting it as procedural `draw_*`.**
  Why: a large screen (LoadoutScreen ~2200 lines, DebriefScreen, WarMapDisplay) shouldn't be re-authored as `draw_*` calls inside another scene just to surface it mid-mission. Instantiate it and parent it under a `CanvasLayer` added on open and `queue_free()`d on close (`TacticalView` uses layer 50, below Main's fade layer 100, over a dim scrim). The hosted scene keeps its own `_input` / `_draw` through the scene tree — one source of truth for that UI. See `TacticalView.open_overlay` / `close_overlay` / `_overlay_active`, hosting `StrategicOverlay.gd` / `DrydockOverlay.gd`.
- **Gate the host's world input while an overlay is active, and have the overlay signal its own exit.**
  Why: without an early `if _overlay_active(): return` in the host's `_input` (plus suppressing camera pan), clicks and hotkeys leak through to the world behind the overlay. The hosted screen should emit an exit signal (e.g. `closed(launched)` / `dismissed`) that the host connects to `close_overlay`, rather than calling a global scene-swap (`Main.go_to`) — the host owns teardown and stays the single point that resumes the sim and tears down the `CanvasLayer`.

### Autoload access

- **Reference an autoload by its GLOBAL NAME (`NetManager.is_active()`), not by path (`get_node("/root/NetManager")`).**
  Why: the path form throws `Can't use get_node() with absolute paths from outside the active scene tree` the moment the caller is detached — which the replay-determinism harness does deliberately, and which also happens during teardown. The global is resolved at parse time and always valid. `@onready var x = get_node_or_null("/root/Foo")` is fine (it only runs in-tree) and is the right shape when you genuinely need a null-guard for a build without the autoload.

## Signals (Godot 4 callable form)

- **Use `obj.signal_name.connect(callable)`, not the legacy string form.**
  Why: Godot 3's `connect("signal_name", target, "method")` is removed in 4. Connect via the signal property: `obj.died.connect(_on_died)`. Compile-time checked, auto-disconnects when the receiver frees.
- **Disconnects are automatic on `queue_free()` — but only for the receiver.**
  Why: if the *emitter* persists and the receiver was freed without `queue_free()` (e.g. `unparent_node = null`), the signal still fires into a dangling Callable. Always free via `queue_free()` so Godot can scrub connections.

## RNG

- **Use a per-call `RandomNumberGenerator` for deterministic generation; `randi()` is global and unseeded across sessions.**
  Why: campaign procedural systems (sector map, mission rolls) need reproducibility for testing and save-replay. Construct an `RNG` with an explicit `seed`, pass it down the call stack. In **deterministic generators** (sector map, mission rolls, save-replay) don't mix `randi()` / `randf()` with a seeded RNG — the global state pollutes the seed. In non-deterministic systems (combat resolution, hit rolls) the global RNG is fine and `TacticalView.gd` uses it freely.
- **`RandomNumberGenerator.new()` without `randomize()` produces the same sequence every run.**
  Why: useful for tests, surprising in production. Either call `rng.randomize()` for entropy, or seed explicitly: `rng.seed = mission_seed`.
