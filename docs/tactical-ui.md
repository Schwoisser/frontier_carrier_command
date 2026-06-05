# Tactical UI

Control surfaces, HUD layout, panels, and audio for the in-mission tactical view (`TacticalView.gd`). Mechanics that *generate* UI state (wing orders, hangar dock cycle, fog rules) live in `wings-overview.md`, `wing-abilities.md`, and `combat.md`.

## Pause

- **Space** toggles pause (`_paused` bool in `TacticalView`).
- While paused: all simulation stops — movement, combat, timers, dock/repair, hazard pushback.
- Camera pan and zoom remain active while Space-paused (so you can survey the map).
- Semi-transparent "— PAUSED —" overlay drawn centre-screen with a "SPACE to resume" hint.
- **Overlays also pause the sim.** Opening any overlay (see § Overlays) force-sets `_paused = true` (saving the prior pause state, restored on close) and dims the world + HUD behind a scrim (`C_BG` at 0.82 alpha, drawn last in `_draw`). This is distinct from Space-pause: while an overlay owns the screen, camera pan/zoom are *also* frozen and all world input is captured. **Esc** closes the open overlay (Space-pause behaviour is unchanged).

## World

- `WORLD_W = 19800`, `WORLD_H = 14140` — 8× the previous arena area (~2.83× linear). Sensor and weapon ranges are unchanged, so the bigger map gives more empty space to maneuver between contacts; spawn-anchor offsets (carrier corridor, BATTLE lines, hazard exclusion zone) scaled by ~2.83× to keep formation footprints proportional.
- Default camera zoom: `0.16` (`cam_zoom` initial) — scaled from `0.45` so the initial view shows roughly the same fraction of the map as before. `ZOOM_MIN = 0.045` lets the player zoom out far enough to fit the entire map in view.

## Camera Controls

| Input | Effect |
|---|---|
| WASD or arrow keys      | Pan camera (`PAN_SPEED = 480 px/s`, scaled by `1/cam_zoom` so feel stays constant) |
| Right-click on empty space + drag | Free-pan (no inertia); release reverts to standard cursor |
| Mouse wheel up          | Zoom in × 1.12 (clamp `ZOOM_MAX = 2.8`) |
| Mouse wheel down        | Zoom out × 1.12 (clamp `ZOOM_MIN = 0.045` — fits the full map at max zoom-out) |

Right-click is hit-test gated on press: over a friendly wing it opens the order rosette immediately (see `wings-overview.md` § Wing Orders); over an enemy unit it toggles the inspect tooltip; over empty space it begins a camera pan-drag.

Camera pan (held WASD/arrows and right-drag) is **suppressed while an overlay is open** — overlays freeze the sim *and* the camera (see § Overlays).

The current zoom is shown top-bar on **row 2** as `ZOOM N.Nx` (moved down from row 1 to make room for the context-button cluster — see § Tactical HUD).

## Selection

Selection is **single-unit** — there is no drag-rect, no shift-click multi-select. `_selected_id` holds the one selected unit (or `-1`).

- **Wings panel row** (left side) — left-click selects that wing (airborne or docked).
- **Map blip** — left-click on a friendly wing or carrier selects it.
- **Empty space + wing selected** — left-click queues a waypoint for the wing (sets `WingOrder.WAYPOINT`).
- **Empty space + nothing selected (or carrier selected)** — left-click queues a carrier waypoint.
- **Enemy blip + wing selected** — left-click sets that enemy as the wing's STRIKE target.
- **Right-click on a friendly wing** — opens the order rosette.
- **Right-click on an enemy or capital** — toggles the inspect tooltip (`_inspect_id`); a second right-click on the same unit closes it.
- **Right-click on empty space** — begins a camera pan-drag (`_drag_active`); does not open the rosette.
- **Esc** — closes the order rosette if open. Does not deselect the wing. (While an overlay is open, Esc instead closes the overlay and *all* world selection / camera input is captured — see § Overlays.)

## Tactical HUD (Top Bar)

Top bar is 44 px tall, two rows. The wings panel starts at `y = 44` (directly below).

- **Row 1**: mission type tag | PRIMARY target name + inline hull bar | context-button cluster (STRATEGIC · SHOP · DRYDOCK) | JUMP button | RESUPPLY panel
- **Row 2**: carrier HULL bar | FUEL bar | AMMO (munitions) bar | ZOOM readout | TIME chip | (RESUPPLY panel spans both rows). Bars sourced from `GameManager.fuel` and `GameManager.munitions`. Rocket and torpedo stores are tracked but not surfaced in the top bar; they're consumed on RTB docking via `_consume_carrier_ammo_on_dock`.

The PRIMARY target tag (mission type → target name + inline hull bar) is shown only while a designated mission is live; in an ambient sector with no designated mission the slot is blank.

**Context buttons** (row 1, band ~540–786). Each opens an in-tactical overlay (see § Overlays); none swap scenes.

- **STRATEGIC** (`_btn_strategic`) — always enabled. Opens the strategic-map overlay (war map + 3 mission candidates + DESIGNATE).
- **SHOP** (`_btn_shop`) — base-gated. Opens the loadout / shop / armory overlay. Enabled only when `_carrier_at_friendly_base()`; otherwise dims with a `DOCK AT BASE` hint.
- **DRYDOCK** (`_btn_drydock`) — base-gated. Opens the hull-repair overlay. Same `DOCK AT BASE` gate / hint as SHOP.

**JUMP button** (`_btn_jump`, in the 790–946 column). Enabled (accent) when the carrier is parked on a travel jump point (`_carrier_on_travel_jp() >= 0`), there's enough fuel (`GameManager.fuel >= JUMP_FUEL_COST = 0.10`), and travel is allowed (`_can_navigate()` — mission `active` or `resolved`). Label reads `[ JUMP ▶ ]  -10% FUEL` when ready; otherwise `LOW FUEL` (on a JP but fuel-starved) or `MOVE TO JUMP POINT` (not on a JP). Press to travel to the adjacent sector (departure FX + war tick — see § Jump Points & Friendly Base).

**Abandoning a mission** has no dedicated button or exit node — you simply **JUMP out** of the sector via a normal travel jump point while a designated mission is still live (`_mission_state == "active"`). `_begin_jump` resolves it as a tactical withdrawal before the sector unloads: RECON banks its tiered partial (`outcome_tier = _nodes_done()`, "RECON BANKED"); every other mission takes the `_retreated` path — a non-success outcome with a 50%-kill consolation score, plus its `_settle_occupied_flip` for flip-suppressed missions. No debrief overlay (jumping forfeits it). Post-resolution sector-to-sector travel is the same JUMP, just with no live mission to abandon.

- **RESUPPLY panel** — far right, danger-tint border, spans both rows (`_btn_resupply`, 320×44). See § Resupply.

## Overlays

The persistent-hub refactor folds the former standalone screens (strategic map, loadout/shop, drydock, debrief) into **in-tactical overlays**. `TacticalView` is the single persistent scene; overlays are hosted on a child `CanvasLayer` (layer 50, below Main's fade layer 100) by a small overlay manager:

- `open_overlay(kind, scene_or_node)` — accepts a `PackedScene`, scene-path `String`, or an already-built `Node`. Closes any open overlay first (**one overlay at a time**), parents the hosted node under a fresh `CanvasLayer`, force-pauses the sim (saving the prior pause state), and plays `ui_click`.
- `close_overlay()` — frees the hosted node + its `CanvasLayer` and restores the pre-overlay pause state.
- `_overlay_active()` — true while `_overlay_kind != OverlayKind.NONE` (`enum OverlayKind { NONE, STRATEGIC, SHOP, DRYDOCK, DEBRIEF }`).

While an overlay is open: the world + HUD are dimmed behind a scrim; the sim is paused; camera pan/zoom and all world selection/rosette input are suppressed (`_input` swallows everything except Esc); the periodic war tick is gated off. **Esc** closes the overlay (the DEBRIEF overlay routes Esc through `_on_debrief_dismissed` so the resolved mission is cleared, not just the panel torn down).

| Overlay | Host | Purpose |
|---|---|---|
| STRATEGIC | `StrategicOverlay` (mounts its own `WarMapDisplay` + regenerates 3 candidates) | View the war map and sector intel; pick one of 3 mission candidates and **DESIGNATE** it (`designated` → `GameManager.designate_mission`). CLOSE / Esc dismisses with no change. No scene swap — the player then flies to the target via travel jump points. (Designation no longer routes through a BASE → BRIEFING flow; `BaseScreen` is retired by this overlay.) |
| SHOP | `LoadoutScreen.tscn` (verbatim) | Loadout (DEPLOY / RESERVE / STANDBY), buy wings, armory, carrier upgrade — reachable only at a friendly base. On LAUNCH (`closed(true)`) the live sector's player wings are reconciled to the edited loadout; BACK (`closed(false)`) cancels. Healing is *not* done here — base-docking already replenished wings. |
| DRYDOCK | `DrydockOverlay` | Repair the carrier hull. Discrete target-hull options (`DRYDOCK_TARGETS = [0.25, 0.50, 0.75, 1.0]`) with a live `+N TICKS` readout via `WarStateManager.ticks_for_repair(current, target)`. **Repairing costs war ticks** (the only carrier-repair path) — CONFIRM (`confirmed(target_hull)`) raises the hull and advances the war; CANCEL / Esc closes with no change. |
| DEBRIEF | `DebriefScreen.tscn` | Mission outcome + war update. The Continue button reads `[ RESUME — STILL IN SECTOR ]` and emits `dismissed`; dismissing closes the overlay and leaves the player in the live sector with the resolved mission cleared. No auto-repair — the debrief surfaces the carrier hull % and a `// REPAIR AT DRYDOCK (FRIENDLY BASE)` hint. |

## Jump Points & Friendly Base

- **Travel jump points** (`_travel_jps`, `TRAVEL_JP_RADIUS = 90`) — one per adjacent sector, rebuilt on every sector load (`_setup_travel_jps`). Each is a world ring tinted by the *destination* sector's control color (friendly green / contested amber / enemy red) with the destination name. Fly the carrier onto a JP and press JUMP (or it highlights `[ JUMP READY ]`); the next-hop JP toward the designated target gets a `C_PRIMARY` ring + `OBJECTIVE` tag. Jumping spends `JUMP_FUEL_COST` fuel, plays departure jump FX, and triggers a war tick before the destination sector loads.
- **Mission abandonment** uses the travel JPs too — there is no separate exit/retreat jump node (it was removed). Jumping out of a sector with a live designated mission resolves it as a withdrawal (see § Tactical HUD).
- **Friendly base** — sectors with `has_friendly_base()` spawn a dockable base station (`_base_pos`, `DOCK_RADIUS = 90`). Parking within `DOCK_RADIUS` of `_base_pos` (`_carrier_at_friendly_base()`) docks the carrier: it heals + refills wings for free (once per dock via the `_docked_at_base` edge flag) and enables the SHOP / DRYDOCK context buttons. Carrier **hull** is repaired only via DRYDOCK (which costs war ticks). The base draws as a hexagon station glyph with a dock-zone ring; when docked it shows a `[ DOCKED — SHOP / DRYDOCK ]` prompt.

## Resupply

- **Availability** — `_can_call_resupply()`: returns true only if (a) resupply hasn't been called yet, and (b) the mission target sector has a friendly-controlled adjacent sector. One call per mission.
- **Effect when transport docks** — `_do_resupply()` calls `GameManager.resupply()` to refill **fuel, rockets, torpedoes, and munitions to 1.0 (full)**. No score cost.
- **Flow** — pressing the button spawns a transport (`_call_resupply`) at the left edge (`x = 40`); the transport flies in toward the carrier under its own AI. The button label cycles `[ RESUPPLY ▶ ]` → `[ IN TRANSIT ]` → `[ COMPLETE ]`. If the target sector is contested, a 55% roll spawns an interceptor (frigate or destroyer) on the transport's flank — losing the transport prints `TRANSPORT DESTROYED` for 3s and burns the resupply call.
- The button does not consume score or fuel; the cost is the risk of losing the transport in a hostile corridor.

## Wings Panel (Left)

Left-side panel listing every wing — airborne and docked — with hull, status, and current order. Begins at `y = 44`. Rows aggregate per `wing_idx` (small-craft wings spawn as 5 individual TUnits in `_units` but show as one panel row). Each row:

- Wing name + craft count + pilot callsign
- HP bar — **mean hull across living craft** (green→amber→red)
- `N/M` badge — live craft count vs `WingData.max_craft` (e.g. `3/5` after 2 craft died this sortie)
- Right side:
  - **Airborne** — current order tag (ESCORT / ATTACK / STRIKE / PATROL / RECON / WAYPOINT / RTB)
  - **Docked** — rearm countdown timer or `READY` once every surviving craft has finished its dock cycle
- Click row to select the wing leader.

When a docked wing is selected, a bottom panel appears with:

- Hull and rearm progress bars (aggregated — bars track the slowest-docking surviving craft so the wing relaunches as one)
- `[LAUNCH]` button — only clickable once **every** surviving craft of the wing has `dock_timer <= 0`

**Dock cycle** — each craft individually computes `dock_timer = REARM_TIME + damage * REPAIR_TIME_SCALE` where `REARM_TIME = 12 s` (base ordnance reload) and `REPAIR_TIME_SCALE = 48 s` (extra per 100% damage; max ~60s total). Hull repairs linearly back to 1.0 across the dock duration (`repair_rate = damage / dock_timer`). Reserve wings start with `dock_timer = 0` (immediately launchable). **Dead craft do not respawn mid-mission** — a wing that lost 2 craft RTBs as 3, redocks, relaunches as 3 (with full hulls and full ordnance). Refilling to full craft count happens free when the carrier docks at a friendly base (`replenish_wings_only`, once per dock — see § Jump Points & Friendly Base), or via the REFIT rows in the SHOP overlay.

The panel also shows ability charge / cooldown state via the inspect tooltip when a wing is double-clicked or right-click-hovered (see § Inspect Tooltip).

## Order Rosette

Right-click on a friendly wing opens a 6-slice radial menu at the cursor (slice indices match `WingOrder` enum, labels arc clockwise from top: ESCORT / ATTACK / STRIKE / PATROL / RECALL / RECON). Drag onto a slice and release to issue. Esc cancels. Hotkeys 1–6 still bound and commit immediately, closing the rosette if open.

Right-click on an enemy unit opens the inspect tooltip (no rosette). Right-click on empty space starts a camera pan (`_drag_active`). The rosette opens only on a friendly-wing right-click. Hit-test logic in `TacticalView.gd:1758-1791`.

## Inspect Tooltip

Floats near the cursor / inspected unit when `_inspect_id >= 0`. Toggled by right-click on an enemy or capital (re-clicking the same unit closes it). Friendly-wing right-click opens the order rosette instead — the inspect tooltip for friendly wings appears on selection.

| Context | Shown |
|---|---|
| Friendly wing  | Name, craft count, pilot callsign + rank, hull%, current order, ordnance counters (MSL/AMMO/TORP), ability charges + hotkey (e.g. `PING 1 [P]`, `DIVE ACTIVE [B]`), perk list |
| Friendly capital | Same as wing, plus captain callsign + rank, captain perks |
| Enemy capital  | Class, hull%, current AI state |
| Enemy small craft | Class, hull%, parent carrier id (if any) |
| Hazard | Kind (nebula / asteroid field), radius, sensor multiplier (nebula only) |

## Minimap

Bottom-right of HUD (`MM_X = 1110, MM_Y = 590, MM_W = 162, MM_H = 122`). Drawn after the world view in `_draw_minimap()`.

- **Hazards** drawn first (under units): nebulas as soft blue discs (alpha 0.18), asteroid fields as warm-tan discs with a rim arc.
- **Travel jump points** drawn next: a small ring per JP tinted by the destination sector's control color.
- **Units** drawn next, only if not docked and (for enemies) `_visible_enemy_ids` includes them — fog of war respected on the minimap. Carrier dot 3 px, capital 2.5 px, small craft 1.8 px. Primary target uses the primary-target color.
- **Viewport rect** shows the world-space rectangle currently visible in the main view at the current `cam_zoom`, drawn in white at 18% alpha.
- Left-click on the minimap recenters the main view at the clicked world position; drag continues to follow the cursor.
- "MAP" label in the top-left of the minimap area in dim text.

## Notifications

In-mission feedback surfaces in three layers:

| Layer | Examples | Source |
|---|---|---|
| Top-bar text (3s fade) | `RESUPPLY COMPLETE`, `TRANSPORT DESTROYED` | `_resupply_msg` / `_resupply_msg_ttl` |
| General notification chip | wave incoming, encounter alarms, WINCHESTER ordnance dry | central `_general_notification` (`§11 chip` in `_draw`) |
| War-tick chip stack | `WAR ADVANCED (jump)`, `SECTOR <name> → <control>`, `+N MORE SECTOR CHANGES` | `_wartick_chips`, fed by the `war_advanced` / `sector_control_changed` subscriptions; drawn below the general chip band (`_draw_wartick_chips`, `WARTICK_CHIP_LIFE = 4.5`, capped at `WARTICK_CHIP_MAX_VISIBLE`) |
| Sound only (no text) | jump tone on inter-sector travel, scan complete on RECON sweep | `SoundManager` presets (see § Audio) |

War-tick chips fire whenever the war advances (`advance_war`, triggered by jump / drydock / periodic tick). Per-tick sector flips are buffered (`_wartick_pending_flips`) and flushed when `war_advanced` fires: up to `WARTICK_FLIP_CHIPS = 3` explicit per-sector flip chips, then a `+N MORE` rollup.

WINCHESTER fires when `_wing_is_dry()` returns true for a wing (every hardpoint cannot fire); the wing auto-RTBs and the chip plus a red `WINCHESTER` label on the wing panel row are shown.

## Audio

`SoundManager` synthesises all sounds at runtime via `AudioStreamGenerator` (44100 Hz, 50 ms buffer). No audio files. Presets:

- `ui_click` — generic UI confirm
- `wing_order` — order issued (rosette release, hotkey commit)
- `combat_hit` — hit registered (any cannon/missile/torpedo)
- `success` — mission objective met
- `failure` — mission failed / fail-condition trip
- `wave_alarm` — incoming hostile wave or general alert (used for encounter spawns)
- `scan_complete` — RECON sweep node cleared
- `jump_tone` — jump FX (carrier inter-sector travel — arrival / departure — and transports)
