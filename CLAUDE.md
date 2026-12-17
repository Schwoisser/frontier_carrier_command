# Frontier Carrier Command

Real-time strategy, top-down 2D. Ships are moving from procedural radar blips to image sprites (see Visual Style); HUD and effects are still procedural. Godot 4.6, GDScript.

> **Unfinished work lives in [TODO.md](TODO.md)** — the running list of pending tasks (the multi-commander campaign effort, live-verification items, open design questions). Check it before starting new work and add to it as tasks surface.

> **Solo project — commit straight to `main`. Do NOT create feature branches** (or worktree branches) unless explicitly asked. There's no review/PR flow right now, so branching just adds merge overhead and stray refs. Work on `main` directly.

## Visual Style

**The game is moving from procedural blips to image sprites** (decided 2026-12-04). Ships, stations and transports are drawn from PNG sprites under `assets/sprites/`; the asset list, file names and art brief are in `specs/sprite-assets.md`.

- **A sprite that doesn't exist yet falls back to the procedural blip**, so the game always runs with a partial set. Don't polish procedural blips any more; new ships get a simple placeholder only.
- **One draw entry point per ship**, keyed by `(faction, role)` (see `specs/factions.md` §4). Add or swap a sprite there, never at individual call sites.
- **Colour still means side.** The sprite carries its faction's own colours; the game draws the side marker (friend / ally / enemy) on top. Don't bake side colours into a sprite.
- **The sim never reads sprite data.** Hit radii, hardpoint positions, ranges and sizes come from data tables, never from a texture's size or pixels (lockstep determinism).
- **Still procedural for now:** HUD, overlays, the war map, weapon and jump effects, trails. They use the `draw_*` API until their rework is decided. Audio stays procedural.

`SPRITES.md` and `docs/rendering.md` describe the old procedural blips. They stay valid for the fallback blips and the HUD, not as the target look for ships. (The `Frontier Carrier Command Sprites.html` sprite sheet they were drawn from is gone — `SPRITES.md`, whose sections it mirrored, is now the only source.)

## Core Loop

Persistent tactical hub — **no scene chain**. The campaign boots straight into `TacticalView` (one instance per campaign, entered from MainMenu) at the HQ sector. Every strategic sector *is* its own tactical map; the carrier persists and physically travels between sectors via **travel jump points** derived from `SectorData.adjacent_indices` (`-10% FUEL` per hop). The flow is: designate a mission on the strategic overlay → fly sector-by-sector to the target → resolve the mission **in place** → debrief overlay → stay in the sector.

```
[ TacticalView hub ] ── travel JP ──> [ next sector ] ── ... ──> [ target sector: resolve in place ]
		▲ STRATEGIC / SHOP / DRYDOCK / LOADOUT / DEBRIEF overlays ▲
```

Strategic map, loadout/shop, drydock, and debrief are **in-tactical overlays** hosted on a child CanvasLayer by an overlay manager in `TacticalView.gd` (`open_overlay` / `close_overlay` / `_overlay_active`; force-pause, scrim, Esc-to-close, one at a time — `OverlayKind {NONE, STRATEGIC, SHOP, DRYDOCK, DEBRIEF}`). Context buttons STRATEGIC / SHOP / DRYDOCK / JUMP sit on the top-bar; SHOP and DRYDOCK enable only while docked at a friendly base. War ticks fire via `WarStateManager.advance_war(n, reason)` — 1 per strategic round on the real-time strategic clock (`StrategicConductor.advance_strategic_round`, driven every `STRATEGIC_TICK_INTERVAL = 600` sim ticks by `SectorSimDriver.sim_step_once`), plus `ticks_for_repair()` on drydock repair. A jump no longer ticks the war: `GameManager.tick_war_for_jump` only settles the leaving sector's casualties, moves the carrier and saves. Carrier repair is **drydock-only** (costs war ticks); wings heal and refill **free** on docking at a friendly base.

Carrier upgrade is offered as a conditional UPGRADE tab inside `LoadoutScreen` (alongside LOADOUT/SHOP) whenever `GameManager.can_upgrade_carrier()` returns true — `LoadoutScreen` is now an in-tactical overlay reached near a friendly base, not a standalone screen. The player accepts or skips the upgrade in the same loadout overlay.

## Autoloads

| Singleton | Purpose |
|---|---|
| `GameManager` | Global state, carrier stats, wings, scene transitions, score |
| `WarStateManager` | Dynamic war simulation, sector map, supply tier |
| `StrategicConductor` | The strategic round — bot-commander actions, occupied-sector rebuild, one `advance_war` per round |
| `MissionGenerator` | Generates `MissionData` from war state |
| `SaveManager` | JSON save/load (`user://save.json`) |
| `SoundManager` | Procedural audio via `AudioStreamGenerator` — no audio files |
| `NetManager` | ENet transport, lobby roster, team assignment, match seed (multiplayer) |
| `LockstepEngine` | Deterministic lockstep tick barrier + command sync (multiplayer) |

`SectorMapGenerator` (`scripts/autoloads/SectorMapGenerator.gd`) sits in the same folder but is **not** registered in `project.godot` — it's a `class_name`-only static helper called from `WarStateManager.start_campaign`.

## Scene / Script Map

| Scene | Script | Role |
|---|---|---|
| `Main.tscn` | `Main.gd` | State machine, fade overlay, scene swaps |
| `TacticalView.tscn` | `TacticalView.gd` | **Persistent hub** — real-time RTS combat + overlay manager (`open_overlay` / `close_overlay`); one instance per live sector. Owns shared sector state and schedules the fixed simulation step |
| *(helpers)* | `scripts/ui/tactical/*.gd` | Per-sector helpers hold a reference to the view and use the shared routines in `scripts/sim/` and `scripts/render/`. See [the tactical module map](docs/tactical-ui.md). |
| *(overlay)* | `StrategicOverlay.gd` | In-tactical strategic map / mission designation overlay |
| *(overlay)* | `DrydockOverlay.gd` | In-tactical carrier-repair overlay (repair costs war ticks via `ticks_for_repair`) |
| *(overlay)* | `LoadoutScreen.gd` | Hosted overlay — wing selection (DEPLOY/RESERVE/STANDBY), bay budget, UPGRADE tab; emits `closed(launched)` |
| *(overlay)* | `DebriefScreen.gd` | Hosted overlay — mission debrief and war update; emits `dismissed` (refit/shop lives in LoadoutScreen) |
| *(node)* | `WarMapDisplay.gd` | Reusable war map renderer (used by StrategicOverlay) |
| `LobbyScreen.tscn` | `LobbyScreen.gd` | Multiplayer pre-match lobby — host/join, mode, co-op difficulty, ready handshake |
| `MatchSetup.tscn` | `MatchSetup.gd` | Single-player multi-commander setup — map size, campaign seed, per-side bot counts, factions; builds the seat array and boots `GameManager.start_multi_commander_campaign` |

> The old scene-chain screens (`BaseScreen`, `BriefingScreen`, `JumpTransition`) were **deleted** in the dead-flow cleanup — `GameManager.State` is now `{ MENU, TACTICAL, LOBBY, MATCH_SETUP }` (LOBBY is the multiplayer pre-match screen, MATCH_SETUP the single-player multi-commander setup screen; a match loads the SAME `TACTICAL` scene, not a fork); loadout/shop/drydock/debrief are in-tactical overlays, and in-sector jumps use the `JUMP_FX_LIFE` TTL transient.

## Data Classes

| Class | File | Notes |
|---|---|---|
| `SectorData` | `scripts/data/SectorData.gd` | `enum SectorControl {FRIENDLY, CONTESTED, ENEMY}` |
| `MissionData` | `scripts/data/MissionData.gd` | `enum MissionType` is the canonical source |
| `WingData` | `scripts/data/WingData.gd` | Wing type, bay index, craft count, pilot ref |
| `PilotData` | `scripts/data/PilotData.gd` | Name, callsign, kills, XP, skill, status |

## Tests

`tests/run_tests.sh` runs every suite and exits non-zero on a failure. It
imports `res://assets` first, because `.godot/` is gitignored: on a cold
checkout the bare `godot --headless --path . res://tests/TestRunner.tscn` fails
seven suites on unloadable textures alone (the sprite and backdrop suites, and
the ones that instance `TacticalView` by cascade). `TestRunner` prints a loud
hint when it detects that state. Pass `--no-import` to skip the import once the
cache is warm.

## Detail Docs

Domain references are split into focused files under `docs/`. They are **not auto-loaded** — read whichever matches the change you're making before touching that area.

- `docs/war-simulation.md` — sector map generation, fleets, production, migration, casualties/flip policy, how the war advances
- `docs/mission-types.md` — the 12 mission types: generation, spawn layout, win/fail, outcome tiers
- `docs/strategic-layer.md` — carrier progression, friendly base, save format + runtime-only state
- `docs/wings-overview.md` — wing roster table, ordnance, loadout/reserve, shop, armory mechanics, wing orders
- `docs/wing-abilities.md` — signature-behavior table + small-craft airframes (Scout … Stealth Fighter)
- `docs/capital-wings.md` — player capitals (Frigate / Destroyer / Cruiser), captain system, capital armory
- `docs/combat.md` — damage formula, hardpoint/firing-arc system, variants, projectiles, movement physics, determinism (lockstep RNG), fog of war, hazards
- `docs/combat-units.md` — team/ownership model, enemy capitals, player-carrier auto behaviors, enemy carrier-launched wings
- `docs/tactical-ui.md` — pause, world dimensions, top-bar HUD, overlays, camera, selection, minimap, audio
- `docs/rendering.md` — procedural draw rules, SVG-to-world mapping (`_svg_pt`), blip palette, FX
- `docs/personas.md` — project-specific personas for `/persona` (RTS designer, combat/balance, AI, Godot engineer, radar HUD, FX)
- `specs/multiplayer-plan.md` — multiplayer: deterministic lockstep, team/ownership model, carrier in-system jump, co-op AI, what is deliberately out of scope
- @docs/conventions.md — Godot 4.6 / GDScript gotchas (always loaded)

## Multiplayer

Same-battle real-time multiplayer on the tactical layer — 1v1 / 2v2 / 4v4 /
co-op-vs-AI, LAN / direct-IP. **`specs/multiplayer-plan.md` is the source of
truth**; the short version for anyone touching the sim:

- **Deterministic lockstep.** Only player *commands* cross the wire. Every
  client runs the identical sim in tick-lock, so **any gameplay value derived
  from unsynchronized state desyncs the match**. Never introduce a bare
  `randf()` / `randi()` / `rng.randomize()` on a gameplay path — route it
  through `SimRandom` with a key built from already-synchronized state (sim
  tick, unit ids, the match seed). Cosmetic-only values may keep a local RNG if
  they never feed a sim read.
- **Everything that mutates sim state is a `CommandData`** routed through
  `TacticalView.submit_command()` → `_apply_command()`. Camera, selection,
  inspect and hover are local and stay direct in `_input`.
- **The sim advances only in whole `SIM_DT = 1/30` steps** via `_sim_step()`.
- **`_local_team` is rendering / fog / HUD only — the sim must never branch on
  it.** Same for `_selected_id` and `cam_zoom`. This is the one determinism rule
  the replay harness cannot check for you.
- **`team` is binary** (two sides, the hostility axis); `owner_peer_id` is
  command authority and `ai_controlled` picks the movement state machine.
- **`team == 0` almost always means something more specific.** Before writing
  it, decide which of the three you mean, because single-player can't tell them
  apart but PvP can: `not u.ai_controlled` ("player-commanded" — every passive
  ability gate), `_is_friendly_view(u)` ("on my side" — colour, hit-tests),
  `_is_local_unit(u)` ("mine to command" — panels, hotkeys). Side-indexed sim
  data is read through `_vis_set_for(team)` / `_last_known_for(team)`, never by
  touching `_visible_enemy_ids` directly.
- **Guards:** `tests/unit/TestDeterminism.gd` (replay the same seed + command
  log twice, compare state hashes) and `tests/unit/TestLockstepEngine.gd`.
  `tests/unit/TestMultiplayerSim.gd` guards the team-0-vs-ownership confusions
  above. `tests/tools/MpSmoke.gd` is a manual single-player end-to-end run, and
  `tests/tools/mp_match_test.sh <mode> <players>` launches a real N-process
  ENet match and diffs every client's state-hash log against the host's.
