# Tactical UI

Control surfaces, HUD layout, panels, and audio for the in-mission tactical view (`TacticalView.gd`). Mechanics that *generate* UI state (wing orders, hangar dock cycle, fog rules) live in `wings-overview.md`, `wing-abilities.md`, and `combat.md`.

[TacticalView.gd](../scripts/ui/TacticalView.gd) owns each sector’s shared state and runs the simulation in `_sim_step()`. Its [per-sector helpers](../scripts/ui/tactical/) call the shared [simulation modules](../scripts/sim/) and [rendering routines](../scripts/render/).

| To trace | Start in |
|---|---|
| Input, overlay signals and command scheduling | `TacticalInput.gd`, `TacticalOverlays.gd`, then `TacticalView.submit_command()` |
| HUD layout and shared drawing | [Per-sector HUD](../scripts/ui/tactical/TacticalHud.gd) and [shared HUD routines](../scripts/ui/TacticalHud.gd) |
| Selection, pointer gestures and HUD hit regions | `TacticalUiState.gd` |
| Command ownership, orders and in-system jumps | `TacticalCommands.gd` and `InsysJump.gd` |
| Unit state, stance triggers and ability timers | `TUnit.gd`, `TacticalAbilities.gd` and `WingCombat.gd` |
| Ship stats, weapon tuning and mission timers | `UnitFactory.gd` and `TacticalBalance.gd` |
| Wing behavior, engagement and carrier launches | `TacticalMovement.gd`, `TacticalCombat.gd`, `WingCombat.gd` and `EnemyAI.gd` |
| Firing order, candidate selection and arcs | `CombatResolution.gd` |
| Projectile flight, impact rolls and losses | `Projectiles.gd`, `TacticalProjectiles.gd`, `CombatResolution.gd` and `TacticalDamage.gd` |
| Fog of war, contact memory and nearby units | `Fog.gd` and `TacticalSensors.gd` |
| Base docking, loadout changes, resupply and repairs | `TacticalLogistics.gd` |
| Objective timers, recon nodes and mission outcomes | `TacticalMissions.gd` and `MissionResolver.gd` |
| Palette, visual effects and notifications | `TacticalStyle.gd`, `TacticalEffects.gd` and `TacticalFeedback.gd` |
| F3 timing overlay and F11 performance report | `TacticalProfiler.gd` |
| Multiplayer desync checks | `TacticalStateHash.gd` |

Each sector has its own UI state, effects and notifications. Scout pings affect detection, so the simulation expires them before the visibility update. The lockstep hash takes the tick, mission clock, unit and projectile ID counters, units and projectiles as inputs.

## Pause

- **Space** toggles pause (`_paused` bool in `TacticalView`).
- While paused: all simulation stops — movement, combat, timers, dock/repair, hazard pushback.
- Camera pan and zoom remain active while Space-paused (so you can survey the map).
- Semi-transparent "— PAUSED —" overlay drawn centre-screen with a "SPACE to resume" hint.
- In single-player, overlays pause the simulation and restore its previous pause state on close. Networked matches keep running while a player has an overlay open.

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
- **Row 2**: carrier HULL bar | FUEL bar | AMMO (munitions) bar | ZOOM readout | WARP chip (Carrier In-System Jump) | (RESUPPLY panel spans both rows). Bars sourced from `GameManager.fuel` and `GameManager.munitions`. Rocket and torpedo stores are tracked but not surfaced in the top bar; they're consumed on RTB docking via `_consume_carrier_ammo_on_dock`.

The PRIMARY target tag (mission type → target name + inline hull bar) is shown only while a designated mission is live; in an ambient sector with no designated mission the slot is blank.

**Context buttons** (row 1, band ~540–786). Each opens an in-tactical overlay (see § Overlays); none swap scenes.

- **STRATEGIC** (`_btn_strategic`) — always enabled. Opens the strategic-map overlay (war map + 3 mission candidates + DESIGNATE).
- **SHOP** (`_btn_shop`) — base-gated. Opens the loadout / shop / armory overlay. Enabled only when `_carrier_at_friendly_base()`; otherwise dims with a `DOCK AT BASE` hint.
- **DRYDOCK** (`_btn_drydock`) — base-gated. Opens the hull-repair overlay. Same `DOCK AT BASE` gate / hint as SHOP.

**WARP chip** (`_btn_insysjump`, row 2 beside the ZOOM readout) — the Carrier In-System Jump. Four states, each labelled so the chip alone says what the ability is doing: `WARP READY` (accent, charged), `PICK DEST` (accent, armed and waiting for the destination click), `CHANNELING Ns` (danger tint, windup running), `WARP Ns` (dim, cooling down). This chip replaced the removed TIME-acceleration control — see § Carrier In-System Jump.

**JUMP button** (`_btn_jump`, in the 790–946 column). Enabled (accent) when the carrier is parked on a travel jump point (`_carrier_on_travel_jp() >= 0`), there's enough fuel (`GameManager.fuel >= JUMP_FUEL_COST = 0.10`), and travel is allowed (`_can_navigate()` — mission `active` or `resolved`). Label reads `[ JUMP ▶ ]  -10% FUEL` when ready; otherwise `LOW FUEL` (on a JP but fuel-starved) or `MOVE TO JUMP POINT` (not on a JP). Press to travel to the adjacent sector (departure FX + war tick — see § Jump Points & Friendly Base).

**Abandoning a mission** has no dedicated button or exit node — you simply **JUMP out** of the sector via a normal travel jump point while a designated mission is still live (`_mission_state == "active"`). `_begin_jump` resolves it as a tactical withdrawal before the sector unloads: RECON banks its tiered partial (`outcome_tier = _nodes_done()`, "RECON BANKED"); every other mission takes the `_retreated` path — a non-success outcome with a 50%-kill consolation score, plus its `_settle_occupied_flip` for flip-suppressed missions. No debrief overlay (jumping forfeits it). Post-resolution sector-to-sector travel is the same JUMP, just with no live mission to abandon.

- **RESUPPLY panel** — far right, danger-tint border, spans both rows (`_btn_resupply`, 320×44). See § Resupply.

## Carrier In-System Jump

The carrier's tactical redeploy, and the **replacement for the removed movement
time-acceleration control** (which could not survive lockstep — every client has
to advance the sim at the same rate). The jump constants live in `TacticalBalance.gd`. Each carrier stores its channel and cooldown in `TUnit.gd`, and `InsysJump.gd` advances both before movement. See `specs/multiplayer-plan.md` §4 for the design rationale.

| | |
|---|---|
| Arm | Click the WARP chip, or press **[J]**. **Esc** disarms. |
| Commit | The next left-click on empty world space is the destination. Issued as the networked `CommandData.Kind.CARRIER_JUMP` command (built by `CommandData.carrier_jump`), so it executes on the same sim tick on every client. |
| Channel | `CARRIER_INSYS_JUMP_CHANNEL = 10 s`, **uninterruptible**. Taking fire neither pauses nor cancels it — **only the carrier's death does**. |
| Reach | `CARRIER_INSYS_JUMP_RANGE = 7000 px`. A click past the ring is **clamped onto it**, not rejected. |
| Cooldown | `CARRIER_INSYS_JUMP_COOLDOWN = 60 s`, per carrier. |
| Resolution | The carrier **and every unit the same peer owns** (wings, escorts, docked craft) teleport together, preserving formation offsets. Offsets beyond `CARRIER_INSYS_JUMP_GATHER = 900 px` collapse onto that ring, so a far-flung wing arrives *with* the fleet rather than an equal distance from the destination. Velocity and trails are cleared. |

**It is sim state, not UI state** — `TUnit.insys_jump_remaining` / `_cooldown` /
`_dest` tick in whole `SIM_DT` steps from `_sim_step` and are folded into the
lockstep state hash. Only the *armed* flag is local (each client arms its own
ability; only the issued command crosses the wire).

**Counterplay is the whole design.** The channel is telegraphed to everyone: a
charge ring that contracts as the jump nears, plus a dashed vector to the
destination, drawn for **every** channeling carrier — cyan for your own, danger
red for an enemy's, subject to fog. The only counter is killing the carrier
before the timer lands, which requires seeing it charge. While armed, the player
also sees the reach envelope and a preview marker at the clamped destination.

## Overlays

`TacticalView.open_overlay(kind, scene_or_node)` delegates to `TacticalOverlays.gd`. The manager accepts a packed scene, scene path or node. It closes the current overlay before mounting the next one on a child `CanvasLayer` at layer 50, below Main’s fade layer. Hidden sectors never display overlays.

While `_overlay_active()` is true, the screen dims and `TacticalInput` blocks world input, including camera controls. **Esc** calls `close_overlay()` to free the layer and its children. The debrief is display-only because the simulation has already resolved and cleared the mission.

| Overlay | Host | Purpose |
|---|---|---|
| STRATEGIC | `StrategicOverlay` (mounts its own `WarMapDisplay` + regenerates 3 candidates) | View the war map and sector intel; pick one of 3 mission candidates and **DESIGNATE** it (`designated` → `GameManager.designate_mission`). CLOSE / Esc dismisses with no change. No scene swap — the player then flies to the target via travel jump points. (Designation no longer routes through a BASE → BRIEFING flow; `BaseScreen` is retired by this overlay.) |
| SHOP | `LoadoutScreen.tscn` (verbatim) | Loadout (DEPLOY / RESERVE / STANDBY), buy wings, armory, carrier upgrade — reachable only at a friendly base. On LAUNCH (`closed(true)`) the live sector's player wings are reconciled to the edited loadout; BACK (`closed(false)`) cancels. Healing is *not* done here — base-docking already replenished wings. |
| DRYDOCK | `DrydockOverlay` | Repair the carrier hull. Discrete target-hull options (`DrydockOverlay.TARGETS = [0.25, 0.50, 0.75, 1.0]` — the overlay owns the list) with a live `+N TICKS` readout via `WarStateManager.ticks_for_repair(current, target)`. **Repairing costs war ticks** (the only carrier-repair path) — CONFIRM (`confirmed(target_hull)`) raises the hull and advances the war; CANCEL / Esc closes with no change. |
| DEBRIEF | `DebriefScreen.tscn` | Mission outcome + war update. The Continue button reads `[ RESUME — STILL IN SECTOR ]` and emits `dismissed`; dismissing closes the overlay and leaves the player in the live sector with the resolved mission cleared. No auto-repair — the debrief surfaces the carrier hull % and a `// REPAIR AT DRYDOCK (FRIENDLY BASE)` hint. |

## Jump Points & Friendly Base

- **Travel jump points** (`_travel_jps`, `TRAVEL_JP_RADIUS = 90`) — one per adjacent sector, rebuilt on every sector load (`_setup_travel_jps`). Each is a world ring tinted by the *destination* sector's control color (friendly green / contested amber / enemy red) with the destination name. Fly the carrier onto a JP and press JUMP (or it highlights `[ JUMP READY ]`); the next-hop JP toward the designated target gets a `C_PRIMARY` ring + `OBJECTIVE` tag. Jumping spends `JUMP_FUEL_COST` fuel and plays departure jump FX; it settles the leaving sector's casualties and saves (`GameManager.tick_war_for_jump`) but does **not** advance the war — that runs on the strategic clock.
- **Mission abandonment** uses the travel JPs too — there is no separate exit/retreat jump node (it was removed). Jumping out of a sector with a live designated mission resolves it as a withdrawal (see § Tactical HUD).
- **Sector base** — a sector spawns the dockable base station (`_base_pos`, `_base_side`, `DOCK_RADIUS = 90`) of **whichever side controls it** (`_spawn_sector_base`: `FRIENDLY` → side 0, `ENEMY` → side 1, `CONTESTED` → none; see `strategic-layer.md` § Sector Base). It is drawn only to the side that owns it. Parking within `DOCK_RADIUS` of its own side's base (`_carrier_at_friendly_base()`) docks the carrier: it heals + refills wings for free (once per dock via the `_docked_at_base` edge flag) and enables the SHOP / DRYDOCK context buttons. Carrier **hull** is repaired only via DRYDOCK (which costs war ticks). The base draws as a hexagon station glyph with a dock-zone ring; when docked it shows a `[ DOCKED — SHOP / DRYDOCK ]` prompt.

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

**Dock cycle** — each craft individually computes `dock_timer = REARM_TIME + damage * REPAIR_TIME_SCALE` where `REARM_TIME = 12 s` (base ordnance reload) and `REPAIR_TIME_SCALE = 48 s` (extra per 100% damage; max ~60s total). Hull repairs linearly back to 1.0 across the dock duration (`repair_rate = damage / dock_timer`). Reserve wings start with `dock_timer = 0` (immediately launchable). **Dead craft do not respawn mid-mission** — a wing that lost 2 craft RTBs as 3, redocks, relaunches as 3 (with full hulls and full ordnance). Refilling to full craft count happens free when the carrier docks at a friendly base (`_replenish_commander_at_base` → `GameManager.replenish_roster_at_base`, once per dock — see § Jump Points & Friendly Base), or via the REFIT rows in the SHOP overlay.

The panel also shows ability charge / cooldown state via the inspect tooltip when a wing is double-clicked or right-click-hovered (see § Inspect Tooltip).

## Order Rosette

Right-click on a friendly wing opens a 6-slice radial menu at the cursor (slice indices match `WingOrder` enum, labels arc clockwise from top: ESCORT / ATTACK / STRIKE / PATROL / RECALL / RECON). Drag onto a slice and release to issue. Esc cancels. Hotkeys 1–6 still bound and commit immediately, closing the rosette if open.

Right-click on an enemy unit opens the inspect tooltip (no rosette). Right-click on empty space starts a camera pan (`_drag_active`). The rosette opens only on a friendly-wing right-click. See `TacticalInput.handle_input()` for hit testing.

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

Bottom-right of HUD (`MM_X = 1110, MM_Y = 590, MM_W = 162, MM_H = 122`). Drawn after the world view by `MinimapVisuals.draw_minimap()` (`scripts/render/MinimapVisuals.gd`), which is handed a pre-resolved blip list — the view's `_minimap_blips` / `_minimap_jp_rings` settle fog and side colour to a plain position + colour + radius first, so the render module never reads `_local_team`. `minimap_rect()` / `minimap_to_world()` live there too, next to the forward mapping they invert; the view keeps one-line forwarders for `_input`.

- **Hazards** drawn first (under units): nebulas as soft blue discs (alpha 0.18), asteroid fields as warm-tan discs with a rim arc.
- **Travel jump points** drawn next: a small ring per JP tinted by the destination sector's control color.
- **Units** drawn next, only if not docked and (for enemies) the looking side's visible set includes them — fog of war respected on the minimap, resolved in `_minimap_blips` before the list crosses into the render module. Carrier dot 3 px, capital 2.5 px, small craft 1.8 px. Primary target uses the primary-target color.
- **Viewport rect** shows the world-space rectangle currently visible in the main view at the current `cam_zoom`, drawn in white at 18% alpha.
- Left-click on the minimap recenters the main view at the clicked world position; drag continues to follow the cursor.
- "MAP" label in the top-left of the minimap area in dim text.

## Notifications

In-mission feedback surfaces in three layers:

| Layer | Examples | Source |
|---|---|---|
| Top-bar text (3s fade) | `RESUPPLY COMPLETE`, `TRANSPORT DESTROYED` | `_resupply_msg` / `_resupply_msg_ttl` |
| General notification chip | wave incoming, encounter alarms, WINCHESTER ordnance dry | `_notif(msg, ttl)` → `_notif_msg` / `_notif_ttl`, drawn as the `§11 chip` in `_draw` |
| War-tick chip stack | `WAR ADVANCED (REALTIME)`, `SECTOR <name> → <control>`, `+N MORE SECTOR CHANGES` | `_wartick_chips`, fed by the `war_advanced` / `sector_control_changed` subscriptions; drawn below the general chip band (`_draw_wartick_chips`, `WARTICK_CHIP_LIFE = 4.5`, capped at `WARTICK_CHIP_MAX_VISIBLE`) |
| Sound only (no text) | jump tone on inter-sector travel, scan complete on RECON sweep | `SoundManager` presets (see § Audio) |

War-tick chips fire whenever the war advances (`advance_war`, triggered by the strategic round or a drydock repair; the chip's suffix is the uppercased `reason` tag). Per-tick sector flips are buffered (`_wartick_pending_flips`) and flushed when `war_advanced` fires: up to `WARTICK_FLIP_CHIPS = 3` explicit per-sector flip chips, then a `+N MORE` rollup.

WINCHESTER fires when `_wing_is_dry()` returns true for a wing (every hardpoint cannot fire); the wing auto-RTBs and the chip plus a red `WINCHESTER` label on the wing panel row are shown.

## Multiplayer HUD

Shown only while a networked match is live (`_mp_active()`); single-player draws
none of it. One right-edge panel in the empty column above the minimap
(`MP_PANEL_X = 1016`, `MP_PANEL_Y = 52`, width 256), so nothing existing is
de-prioritised to make room.

- **Header** — match mode (plus the AI difficulty in co-op) and the lockstep `confirmed_tick`.
- **Player rows**, grouped with **your own side first**. Each row: a side stripe using the same three-way read the blips use (`C_FRIENDLY` yours / `C_ALLY` a teammate's / `C_ENEMY`), the player name with `(YOU)`, carrier hull (read from the live TUnit — the authoritative sim value), that player's own FUEL and AMMO micro-bars, live craft count, round-trip time where ENet can report it (the host sees every client; a client only sees the server — an unknown RTT simply drops off the row), and a `DESTROYED` tag once their carrier is gone.
- **Net status line** distinguishes the two ways a networked match looks frozen — which otherwise both read as a hang:
  - `WAITING FOR PLAYERS…` once the lockstep barrier has advanced zero ticks for `LOCKSTEP_STALL_FRAMES_WARN = 12` frames (~0.2 s). Transient.
  - `<NAME> DISCONNECTED` / `CONNECTION LOST` — **sticky**, because v1 has no reconnect (`specs/multiplayer-plan.md` §8). Outranks the stall warning.

**Side colours.** `_side_color(u)` resolves a blip against `_local_team`:
`C_ENEMY` for the other side; within your own side, `C_FRIENDLY` for hulls you
own and `C_ALLY` for a teammate's — so you can tell at a glance which bombers
you can actually order. Single-player never produces the ally tint.

**Order SFX is local-only.** Under lockstep every client replays every peer's
commands, so the `wing_order` confirm and the in-system-jump tone are gated to
the issuing player. Sim state is identical either way — only the speaker differs.

**Co-op shared vision** needed no HUD work: `_visible_enemy_ids` is a per-*side*
set every friendly sensor feeds, so teammates share detection by construction.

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
