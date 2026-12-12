# Strategic Layer

Campaign-scale systems: carrier progression, the sector base, and persistence. For the sector map and war simulation see `war-simulation.md`; for the mission catalogue see `mission-types.md`.

## Carrier Progression

| Class | Bays | Escort slots | Attack | Defense (evasion) | Unlock |
|---|---|---|---|---|---|
| Escort Carrier | 6  | 2 | 0.45 | 0.10 | Start |
| Fleet Carrier  | 8  | 4 | 0.60 | 0.07 | 10 missions |
| Supercarrier   | 12 | 6 | 0.80 | 0.04 | 20 missions |

`attack` is a 0–1 multiplier on damage rolls. `defense` is the **evasion stat** — bigger carrier = lower value = easier to hit. The Supercarrier is the biggest target on the map; the upgrade rewards bays / escorts / attack and the trade is vulnerability. See `combat.md` for the hit-chance / damage formula.

**Upgrade threshold**: `missions_succeeded >= 10 * (carrier_class + 1)` — Escort=0 → Fleet at 10, Fleet=1 → Supercarrier at 20.

Bays house small craft (Scout / Fighter / Heavy Fighter / Bomber / Gunship / Stealth Fighter). Escort slots house capital ships (Frigate / Destroyer / Cruiser) that fly alongside the carrier and are tracked by `GameManager.carrier_escort_count()` and `WingData.ESCORT_SLOTS`.

The carrier upgrade is offered as a conditional UPGRADE tab inside the in-tactical loadout overlay (reachable near the commander's own base — see below) whenever `GameManager.can_upgrade_carrier()` returns true. There is no standalone upgrade screen — accept or skip in the same overlay.

## Sector Base

**A sector holds the base of whichever side controls it.** `TacticalView._spawn_sector_base` reads the sector's `control` through `_side_control(side)`: `FRIENDLY` → side 0's base, `ENEMY` → side 1's base, `CONTESTED` → none. The two values `_base_pos` / `_base_side` are derived from that alone (synchronized war state, never `_local_team`), and the enum's three values are mutually exclusive, so at most one base exists in a sector. The base is **not a `TUnit`** — it mints no unit id and never enters `_units`, so it cannot perturb the spawn-order id assignment commands address units by.

Side 1's base is the exact mirror of side 0's: `BASE_EDGE_INSET = 900` px in from its own map edge, outboard of its own carrier arrival lane (`_carrier_spawn_anchor`, 1415). Each side opens the campaign with one for the same structural reason — `SectorMapGenerator` gives the enemy origin `ENEMY` control exactly as it gives HQ `FRIENDLY` — and loses it the same way, by losing every sector it holds.

A commander docks only at **its own side's** base: `_commander_at_friendly_base(pid)` compares `CampaignCmds.side_of(pid)` against `_base_side` (it used to hard-return false for any side != 0, which left an enemy-side human unable to dock, heal, refill, shop or repair for a whole campaign — `specs/multiplayer-plan.md` §11.9 hazard 7). The same gate drives `_base_service_allowed`, so all eight base-service commands work for either side. The base is **drawn only to the side that owns it** (`_base_side == _local_team`) — a render-only branch; the other side's base is inert furniture with no hull, so drawing it would promise an interaction that does not exist. In single-player the local commander is always side 0, so every one of these reads exactly as it did before.

While a carrier occupies a sector its own side controls, a base station and dock zone spawn in the tactical view, and the SHOP / DRYDOCK actions (and the loadout / UPGRADE overlay) gate on proximity to it. Docking at a base triggers free wing replenishment (`TacticalView._replenish_commander_at_base` → `GameManager.replenish_roster_at_base`, which runs on each docked commander's own roster — **fully refills lost craft regardless of supply tier**, ticks wound timers, maintains models; KIA-pilot replacement stays supply-gated, so a dead pilot at low supply still needs the paid shop slot, and the replacement pilot is minted from a `SimRandom` key so every lockstep client gets the same one); the **carrier hull is repaired only via the DRYDOCK action**, which costs war ticks (`ticks_for_repair`). There is no auto-heal on jump or mission end.

## Save System

- **Auto-save** — `SaveManager.save_game()` fires at the persistent-hub milestones: on **jump** (`tick_war_for_jump`), on **drydock** repair (`_commit_drydock`), on **mission resolution** (`apply_mission_outcome`), and on a **co-located battle result** (`apply_battle_result`). The player can also checkpoint explicitly with SAVE & QUIT on the strategic overlay (`_on_strategic_quit_to_menu`). **Shop purchases do not save** — they run through `CampaignCommands.buy_wing` / `buy_mod` as sim commands and no save call sits on that path, so a purchase persists only once the next milestone fires. The old `return_to_base` save path is part of the deprecated shim.
- **Auto-load** — explicit only. `MainMenu`'s LOAD GAME button calls `SaveManager.load_game()`. There is no auto-restore on app start; opening the game lands on MainMenu and the player chooses to start a new campaign or load.
- **Format** — JSON, `SAVE_VERSION = 12`, path `user://save.json`. v1–v6 and v8–v11 saves load leniently — missing fields fall back to sane defaults via `dict.get(key, default)`. Notable migrations: v5 saves load with `owned_variants = {}`; v6 and earlier saves have small-craft wings normalized to the fixed size of 5 on load (any wing below 5 with at least 1 surviving craft is bumped up free; wiped wings stay at 0); v7 and earlier load with `production_debit = 0` per sector; v8 and earlier load with `supply_credit = 0.0` and `intel_reveal = {}` (the ESCORT_RESUPPLY logistics nudge and per-sector intel-reveal counter introduced in v9); **v9 and earlier load with the persistent-hub fields defaulted** — `current_sector_idx` falls back to `hq_index()` (and is clamped against the loaded sector count), `designated_target_idx = -1` (dropped if out-of-range), `designated_mission_type = 0`, `drydock_in_progress = false`, `periodic_tick_elapsed = 0.0`, and `deployed_wing_indices` / `reserve_wing_indices` revert to `set_default_loadout()` if neither survives the roster-validity filter; **v10 and earlier load with an empty commander registry** (v11 added the `commanders` array + `local_peer_id`, so a legacy save runs single-player off the flat fields exactly as before — `ai_scratch` is never persisted and bot routes re-plan on load); **v11 and earlier load as the Federation on both sides** (v12 added `GameManager.faction`, `WarStateManager.side_factions`, and `faction` on every commander and wing, all defaulting to 0 — as does an id the registry doesn't know). (v7 was reserved and never shipped.)
- **Covers** — `GameManager` fields (`carrier_class`, `carrier_hull_pct`, `missions_succeeded`, `fuel`, `rockets`, `torpedoes`, `munitions`, `score`, `owned_mods`, `owned_variants`, and the v10 persistent-hub scalars `current_sector_idx`, `designated_target_idx`, `designated_mission_type`, `drydock_in_progress`); the **now-persistent** `deployed_wing_indices` / `reserve_wing_indices`; wings + pilots (incl. `weapon_choices`, `mods`, `perks`, `perk_picks_available`); all `WarStateManager` fields (incl. `supply_credit`, `intel_reveal`, and the v10 `periodic_tick_elapsed`); full sector array. NOT covered (runtime-only): the carrier's **intra-sector pixel position** — on load the carrier is placed at a sector anchor, not its last in-mission coordinates; `WarStateManager.current_sector_idx` is re-mirrored from `GameManager.current_sector_idx` via `set_current_sector`. A save landing mid-drydock loads as cancelled (`drydock_in_progress = false`) and `designated_mission` (the runtime `MissionData` object) is rebuilt rather than restored.

### Runtime-Only State (Not Persisted)

These fields exist only during a session or mission. None are written to `save.json`:

- **Per-mission ordnance** — `TUnit.missiles`, `ammo`, `torpedoes` (and `max_*` counterparts). Reset from `WING_ORDNANCE` on every spawn / hangar relaunch.
- **Per-mission perk flags** — `TUnit.perk_veteran_crew_used`, and Iron Gut's twin `WingData.mission_iron_gut_used` (it lives on the wing, not the craft, so it survives RTB + relaunch; `_ser_wing` deliberately skips it). `cannon_hit_bonus` (additive cannon accuracy bonus baked at spawn — VETERAN adds +0.15).
- **Per-mission ability cooldowns** — `dive_until`, `cloak_until`, `siege_until`, `surge_until`, scout ping charges.
- **Per-frame physics** — `velocity`, `accel`, `turn_rate` on `TUnit` (combat-only momentum).
- **Per-frame fog state** — `_visible_enemy_ids`, `_last_known`, detection arcs.
- **Per-mission hazards** — `_hazards` array (nebulas + asteroid fields).
- **Hangar / dock state** — `dock_timer`, `repair_rate`, AI state (`ai_state`, `target_id`, `strike_target_id`, target preferences).
- **Carrier intra-sector position** — the carrier's in-mission pixel coordinates. The persisted `current_sector_idx` records *which* sector the carrier is in; on load it is re-placed at a sector anchor, not its last tactical position.
- **Mission outcome tier** — `MissionData.outcome_tier`. Stamped by `_check_mission` as the objective resolves, then read by `_resolve_mission_consequences` (the legacy one-shot `_finish` is decomposed into `_evaluate_wing_reports` / `_resolve_mission_consequences` / `_resolve_mission`) so callers (debrief overlay, intel reward) can branch on bonus vs ordinary success.

If you add a new field to a TUnit or wing and it should survive a quit/reload, add it to `SaveManager`'s serialise/deserialise pair.
