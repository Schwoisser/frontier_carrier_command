# Frontier Carrier Command

Real-time strategy, top-down 2D. Abstract radar/blip aesthetic — fully procedural, no art assets. Godot 4.6, GDScript.

## Visual Style

All rendering via Godot `draw_*` API (no sprites, no textures). Monochrome radar aesthetic: dark background, geometric blips, dashed route lines. Do not add image assets or scene-based nodes for visuals.

The blip geometry, palette, and effect rules are specified in `SPRITES.md` and visualised in `Frontier Carrier Command Sprites.html` (a Claude-Design-generated SVG sprite sheet). When adding or revising a blip, mirror the SVG geometry from that sheet directly into `draw_*` calls — the sheet is the design source of truth, but rendering stays procedural.

## Core Loop

```
BASE → BRIEFING → LOADOUT → JUMP → TACTICAL → DEBRIEF → BASE
```

Carrier upgrade is offered as a conditional UPGRADE tab inside `LoadoutScreen` (alongside LOADOUT/SHOP) whenever `GameManager.can_upgrade_carrier()` returns true. There is no standalone upgrade screen — the player accepts or skips the upgrade in the same pre-mission screen.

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
| `BaseScreen.tscn` | `BaseScreen.gd` | War map, resources, mission accept, NEW GAME |
| `BriefingScreen.tscn` | `BriefingScreen.gd` | Sector zoom, blips, objectives, launch |
| `LoadoutScreen.tscn` | `LoadoutScreen.gd` | Wing selection (DEPLOY/RESERVE/STANDBY), bay budget |
| `JumpTransition.tscn` | `JumpTransition.gd` | 2.5 s hyperspace animation |
| `TacticalView.tscn` | `TacticalView.gd` | Real-time RTS combat (main gameplay) |
| `DebriefScreen.tscn` | `DebriefScreen.gd` | Mission debrief and war update (refit/shop lives in LoadoutScreen) |
| *(node)* | `WarMapDisplay.gd` | Reusable war map renderer (used by BaseScreen) |

## Data Classes

| Class | File | Notes |
|---|---|---|
| `SectorData` | `scripts/data/SectorData.gd` | `enum SectorControl {FRIENDLY, CONTESTED, ENEMY}` |
| `MissionData` | `scripts/data/MissionData.gd` | `enum MissionType` is the canonical source |
| `WingData` | `scripts/data/WingData.gd` | Wing type, bay index, craft count, pilot ref |
| `PilotData` | `scripts/data/PilotData.gd` | Name, callsign, kills, XP, skill, status |

## Detail Docs

Domain references are split into focused files under `docs/`. Read whichever matches the change you're making.

- @docs/strategic-layer.md — sector map, war simulation, carrier progression, mission types, save format
- @docs/wings-overview.md — wing roster table, ordnance, loadout/reserve, armory mechanics, order panel
- @docs/wing-abilities.md — per-airframe lineage, hardpoints, signature abilities, captain system, capital armory
- @docs/combat.md — enemy capital roster + carrier hangars, hardpoint/firing-arc system, movement physics, hazards, fog of war
- @docs/tactical-ui.md — pause, world dimensions, top-bar HUD, camera controls, selection, minimap, audio
- @docs/rendering.md — procedural draw rules, SVG-to-world mapping (`_svg_pt`), blip palette
- @docs/conventions.md — Godot 4.6 / GDScript gotchas
- @docs/personas.md — project-specific personas for `/persona` (RTS designer, combat/balance, AI, Godot engineer, radar HUD)
