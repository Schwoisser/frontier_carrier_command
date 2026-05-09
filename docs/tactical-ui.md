# Tactical UI

Control surfaces, HUD layout, panels, and audio for the in-mission tactical view (`TacticalView.gd`). Mechanics that *generate* UI state (wing orders, hangar dock cycle, fog rules) live in `wings-overview.md`, `wing-abilities.md`, and `combat.md`.

## Pause

- **Space** toggles pause (`_paused` bool in `TacticalView`).
- While paused: all simulation stops — movement, combat, timers, dock/repair, hazard pushback.
- Camera pan and zoom remain active while paused (so you can survey the map).
- Semi-transparent "— PAUSED —" overlay drawn centre-screen with a "SPACE to resume" hint.

## World

- `WORLD_W = 19800`, `WORLD_H = 14140` — 8× the previous arena area (~2.83× linear). Sensor and weapon ranges are unchanged, so the bigger map gives more empty space to maneuver between contacts; spawn-anchor offsets (carrier corridor, retreat JP, BATTLE lines, hazard exclusion zone) scaled by ~2.83× to keep formation footprints proportional.
- Default camera zoom: `0.16` (`cam_zoom` initial) — scaled from `0.45` so the initial view shows roughly the same fraction of the map as before. `ZOOM_MIN = 0.045` lets the player zoom out far enough to fit the entire map in view.

## Camera Controls

| Input | Effect |
|---|---|
| WASD or arrow keys      | Pan camera (`PAN_SPEED = 480 px/s`, scaled by `1/cam_zoom` so feel stays constant) |
| Right-click on empty space + drag | Free-pan (no inertia); release reverts to standard cursor |
| Mouse wheel up          | Zoom in × 1.12 (clamp `ZOOM_MAX = 2.8`) |
| Mouse wheel down        | Zoom out × 1.12 (clamp `ZOOM_MIN = 0.045` — fits the full map at max zoom-out) |

Right-click is hit-test gated on press: over a friendly wing it opens the order rosette immediately (see `wings-overview.md` § Wing Orders); over an enemy unit it toggles the inspect tooltip; over empty space it begins a camera pan-drag.

The current zoom is shown top-bar as `ZOOM N.Nx`.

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
- **Esc** — closes the order rosette if open. Does not deselect the wing.

## Tactical HUD (Top Bar)

Top bar is 44 px tall, two rows. The wings panel starts at `y = 44` (directly below).

- **Row 1**: mission type tag | PRIMARY target name + hull bar
- **Row 2**: carrier HULL bar | FUEL bar | AMMO (munitions) bar — sourced from `GameManager.fuel` and `GameManager.munitions`. Rocket and torpedo stores are tracked but not surfaced in the top bar; they're consumed on RTB docking via `_consume_carrier_ammo_on_dock`.
- **RETREAT button** — between resource bars and resupply panel (`_btn_retreat`, 156×36). Only enabled when the carrier is parked on the friendly exit jump point (`_carrier_in_retreat_zone()`); otherwise reads `DOCK AT EXIT JP` and is disabled. Press to end the mission as a tactical withdrawal (no objective complete, but no death).
- **RESUPPLY panel** — far right, danger-tint border, spans both rows (`_btn_resupply`, 320×44). See § Resupply.
- **ZOOM Nx** — top-bar text readout of `cam_zoom`.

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

**Dock cycle** — each craft individually computes `dock_timer = REARM_TIME + damage * REPAIR_TIME_SCALE` where `REARM_TIME = 12 s` (base ordnance reload) and `REPAIR_TIME_SCALE = 48 s` (extra per 100% damage; max ~60s total). Hull repairs linearly back to 1.0 across the dock duration (`repair_rate = damage / dock_timer`). Reserve wings start with `dock_timer = 0` (immediately launchable). **Dead craft do not respawn mid-mission** — a wing that lost 2 craft RTBs as 3, redocks, relaunches as 3 (with full hulls and full ordnance). Refilling to 5 happens between missions in `LoadoutScreen`.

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
| Sound only (no text) | jump tone on enter/exit, scan complete on RECON sweep | `SoundManager` presets (see § Audio) |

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
- `jump_tone` — jump-in / jump-out (carrier and transports)
