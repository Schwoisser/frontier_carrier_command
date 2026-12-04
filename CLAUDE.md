# Frontier Carrier Command

Real-time strategy, top-down 2D. Abstract radar/blip aesthetic — fully procedural, no art assets. Godot 4.6, GDScript.

> **Unfinished work lives in [TODO.md](TODO.md)** — the running list of pending tasks (the multi-commander campaign effort, live-verification items, open design questions). Check it before starting new work and add to it as tasks surface.

> **Solo project — commit straight to `main`. Do NOT create feature branches** (or worktree branches) unless explicitly asked. There's no review/PR flow right now, so branching just adds merge overhead and stray refs. Work on `main` directly.

## Visual Style

All rendering via Godot `draw_*` API (no sprites, no textures). Monochrome radar aesthetic: dark background, geometric blips, dashed route lines. Do not add image assets or scene-based nodes for visuals.

The blip geometry, palette, and effect rules are specified in `SPRITES.md` and visualised in `Frontier Carrier Command Sprites.html` (a Claude-Design-generated SVG sprite sheet). When adding or revising a blip, mirror the SVG geometry from that sheet directly into `draw_*` calls — the sheet is the design source of truth, but rendering stays procedural.

## Core Loop

Persistent tactical hub — **no scene chain**. The campaign boots straight into `TacticalView` (one instance per campaign, entered from MainMenu) at the HQ sector. Every strategic sector *is* its own tactical map; the carrier persists and physically travels between sectors via **travel jump points** derived from `SectorData.adjacent_indices` (`-10% FUEL` per hop). The flow is: designate a mission on the strategic overlay → fly sector-by-sector to the target → resolve the mission **in place** → debrief overlay → stay in the sector.

```
[ TacticalView hub ] ── travel JP ──> [ next sector ] ── ... ──> [ target sector: resolve in place ]
		▲ STRATEGIC / SHOP / DRYDOCK / LOADOUT / DEBRIEF overlays ▲
```

Strategic map, loadout/shop, drydock, and debrief are **in-tactical overlays** hosted on a child CanvasLayer by an overlay manager in `TacticalView.gd` (`open_overlay` / `close_overlay` / `_overlay_active`; force-pause, scrim, Esc-to-close, one at a time — `OverlayKind {NONE, STRATEGIC, SHOP, DRYDOCK, DEBRIEF}`). Context buttons STRATEGIC / SHOP / DRYDOCK / JUMP sit on the top-bar; SHOP and DRYDOCK enable only while docked at a friendly base. War ticks fire via `WarStateManager.advance_war(n, reason)` — 1 per jump, `ticks_for_repair()` on drydock repair, optional periodic (off by default). Carrier repair is **drydock-only** (costs war ticks); wings heal and refill **free** on docking at a friendly base.

Carrier upgrade is offered as a conditional UPGRADE tab inside `LoadoutScreen` (alongside LOADOUT/SHOP) whenever `GameManager.can_upgrade_carrier()` returns true — `LoadoutScreen` is now an in-tactical overlay reached near a friendly base, not a standalone screen. The player accepts or skips the upgrade in the same loadout overlay.

## Autoloads

| Singleton | Purpose |
|---|---|
| `GameManager` | Global state, carrier stats, wings, scene transitions, score |
| `WarStateManager` | Dynamic war simulation, sector map, supply tier |
| `MissionGenerator` | Generates `MissionData` from war state |
| `SectorMapGenerator` | Procedural sector map (syllable names, adjacency graph) |
| `SaveManager` | JSON save/load (`user://save.json`) |
| `SoundManager` | Procedural audio via `AudioStreamGenerator` — no audio files |

## Scene / Script Map

| Scene | Script | Role |
|---|---|---|
| `Main.tscn` | `Main.gd` | State machine, fade overlay, scene swaps |
| `TacticalView.tscn` | `TacticalView.gd` | **Persistent hub** — real-time RTS combat + overlay manager (`open_overlay` / `close_overlay`); single instance per campaign |
| *(overlay)* | `StrategicOverlay.gd` | In-tactical strategic map / mission designation overlay |
| *(overlay)* | `DrydockOverlay.gd` | In-tactical carrier-repair overlay (repair costs war ticks via `ticks_for_repair`) |
| *(overlay)* | `LoadoutScreen.gd` | Hosted overlay — wing selection (DEPLOY/RESERVE/STANDBY), bay budget, UPGRADE tab; emits `closed(launched)` |
| *(overlay)* | `DebriefScreen.gd` | Hosted overlay — mission debrief and war update; emits `dismissed` (refit/shop lives in LoadoutScreen) |
| *(node)* | `WarMapDisplay.gd` | Reusable war map renderer (used by StrategicOverlay) |

> The old scene-chain screens (`BaseScreen`, `BriefingScreen`, `JumpTransition`) were **deleted** in the dead-flow cleanup — `GameManager.State` is now just `{ MENU, TACTICAL }`; loadout/shop/drydock/debrief are in-tactical overlays, and in-sector jumps use the `JUMP_FX_LIFE` TTL transient.

## Data Classes

| Class | File | Notes |
|---|---|---|
| `SectorData` | `scripts/data/SectorData.gd` | `enum SectorControl {FRIENDLY, CONTESTED, ENEMY}` |
| `MissionData` | `scripts/data/MissionData.gd` | `enum MissionType` is the canonical source |
| `WingData` | `scripts/data/WingData.gd` | Wing type, bay index, craft count, pilot ref |
| `PilotData` | `scripts/data/PilotData.gd` | Name, callsign, kills, XP, skill, status |

## Detail Docs

Domain references are split into focused files under `docs/`. They are **not auto-loaded** — read whichever matches the change you're making before touching that area.

- `docs/war-simulation.md` — sector map generation, fleets, production, migration, casualties/flip policy, how the war advances
- `docs/mission-types.md` — the 12 mission types: generation, spawn layout, win/fail, outcome tiers
- `docs/strategic-layer.md` — carrier progression, friendly base, save format + runtime-only state
- `docs/wings-overview.md` — wing roster table, ordnance, loadout/reserve, shop, armory mechanics, wing orders
- `docs/wing-abilities.md` — signature-behavior table + small-craft airframes (Scout … Stealth Fighter)
- `docs/capital-wings.md` — player capitals (Frigate / Destroyer / Cruiser), captain system, capital armory
- `docs/combat.md` — damage formula, hardpoint/firing-arc system, variants, projectiles, movement physics, fog of war, hazards
- `docs/combat-units.md` — enemy capitals, player-carrier auto behaviors, enemy carrier-launched wings
- `docs/tactical-ui.md` — pause, world dimensions, top-bar HUD, overlays, camera, selection, minimap, audio
- `docs/rendering.md` — procedural draw rules, SVG-to-world mapping (`_svg_pt`), blip palette, FX
- `docs/personas.md` — project-specific personas for `/persona` (RTS designer, combat/balance, AI, Godot engineer, radar HUD, FX)
- @docs/conventions.md — Godot 4.6 / GDScript gotchas (always loaded)
