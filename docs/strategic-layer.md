# Strategic Layer

Campaign-scale systems: sector map, war simulation, carrier progression, mission generation, persistence.

## Sector Map

- Procedurally generated per campaign by `SectorMapGenerator`. Syllable-combinator names.
- HQ is anchored at one end of the map, enemy origin at the opposite end.
- Sectors are connected by jump-range proximity (adjacency graph). After initial sector placement the generator runs `_ensure_connected` which bridges any disconnected components, guaranteeing a path between HQ and enemy origin exists — every campaign is solvable.
- **Campaign sizes** — Small 15–20, Medium 30–40, Large 50–60. MainMenu offers three NEW GAME buttons — SMALL (18 sectors), MEDIUM (35), LARGE (55) — wired to `GameManager.new_campaign(size, randi())` (which forwards to `WarStateManager.start_campaign`).

## War Simulation

Sector fleets are the source of truth. Each `SectorData` carries `enemy_fleet` and `friendly_fleet` dicts (`frigates / destroyers / cruisers / support_carriers / carriers`). `enemy_strength` and `friendly_strength` are *derived only* via `recompute_strength()` (weights F×1, D×2, C×4, S×5, K×6) — no code path writes the strength floats directly.

**Per-sector soft cap** (`SectorData.garrison_cap()`) — frigate-anchored fleet pyramid: 1 destroyer per 2 frigates, 1 cruiser per 3 frigates, 1 support carrier per 4 frigates.

```
f = strategic_value + 1
caps = {
	frigates:         f,
	destroyers:       f / 2,
	cruisers:         f / 3,
	support_carriers: f / 4,
	carriers:         1 if strategic_value >= 4 else 0,
}
# HQ / enemy_origin anchor sectors: +1 cruiser cap, and floor support_carrier and carrier caps to ≥1 (maxi(cap, 1))
```

**Per-tick production** (`WarStateManager._produce_fleets()`): every controlled sector — friendly OR enemy, each side producing into its own `*_fleet` dict — accumulates `strategic_value` points each tick onto a per-sector `production_credit` pool. Each buy goes to the affordable, under-cap class with the **lowest fill ratio** (`count / cap`), so points spread across classes to maintain the cap pyramid rather than saturating the cheapest tier first. Costs: `{frigates:1, destroyers:2, cruisers:4, support_carriers:5, carriers:8}`. Ties on fill ratio resolve cheapest-first via `PRODUCTION_ORDER` scan order, so a fresh sector still lays frigates before destroyers before cruisers, but never fills frigates to cap before laying its first destroyer. **Contested sectors produce nothing** — the war freezes production where it's actively contested.

**Point carryover** — unspent points roll over via `SectorData.production_credit` so classes whose cost exceeds the per-tick budget are still reachable. Without carryover, SV1 sectors could never build destroyers (cost 2, budget 1) and no sector could ever build a carrier (cost 8, max SV is 5). Credit persists across save/load and is not reset on sector flip.

**Production debit** — `SectorData.production_debit` is a counter of upcoming ticks during which the sector skips production entirely (no points added, none spent — but `production_credit` is preserved, so a saved-up cruiser purchase isn't wiped). LOGISTIC_STRIKE success calls `WarStateManager.apply_production_debit(sector_idx, 1)` before the war tick, so the very next tick is the one stalled. Decrement happens at the top of `_produce_for_sector`. Persisted in saves (v8+).

> *Pacing dial.* `production_points = strategic_value` (no `*2` multiplier) — bump the formula to slow/speed buildup. Each strategic sector regenerates at a known rate so the player can model time-to-rebuild after a campaign.

**Migration** (`_migrate_to_front()`): donor-centric pass. Each non-contested sector donates at most one frigate plus (independently) at most one capital per tick to its highest-priority adjacent same-side target.

- **Frigate flow** — donor picks the best adjacent target by priority: contested neighbour > same-side border sector under heavy push > same-side border sector. A "border sector" is a same-side sector with at least one enemy or contested neighbour, so frigates now reinforce the front *before* it goes contested. Donor sends at most one frigate per tick regardless of how many qualifying neighbours it has, so a donor adjacent to both a contested target and a border sector reinforces the contested one first.
- **Capital relief** — independent of the frigate pass, when an adjacent same-side or contested neighbour is under heavy push (`enemy_strength ≥ 2.0 × friendly_strength` for friendly donors, mirrored for enemy donors via `CAPITAL_RELIEF_RATIO`), the donor sends one capital — cheapest available class first (destroyer before cruiser). **Carriers and support carriers never migrate** — they stay anchored at production sectors. One capital per donor per tick.
- Only **frigates and {destroyer, cruiser}** ever flow. Contested sectors don't donate (they're consumed by the fight). Why: light units flow with pressure, and capitals only come unstuck under genuine relief stress — keeping the strategic decision "where to anchor capital production" load-bearing while still allowing emergency reinforcement of a collapsing front.
- **Migration ceiling** (`_migration_ceiling()`) — production caps at `garrison_cap()`, but migration would otherwise pile units onto a target unboundedly (every neighbour donating one frigate per tick, every tick). Friendly/enemy targets are capped at exactly `garrison_cap[class]`; contested targets allow `MIGRATION_OVERFLOW_FACTOR = 2 ×` so a battlefront can still bulk up beyond peacetime garrison size during an active push. Without this, contested sectors accumulate hundreds of frigates over a long campaign.

**Mission casualties** feed back via `WarStateManager.apply_mission_kills(sector_idx, killed)` (enemy losses) and `apply_friendly_losses(sector_idx, killed)` (NPC ally losses). Both are called from `GameManager.return_to_base(hull, sector_idx, enemy_killed, friendly_killed)` *before* the war tick. `TacticalView` increments `_enemy_killed_by_class` and `_friendly_killed_by_class` whenever a capital dies (mapped via `_ENEMY_TYPE_TO_CLASS` / `_FRIENDLY_TYPE_TO_CLASS`). Both dicts are stashed in `debrief_data` for DebriefScreen's stat rows.

> RELIEVE and BATTLE missions in particular leak friendly capital deaths back into the sector strength, so playing recklessly with an allied fleet thins your war state.

**Tick order** each war tick: `_produce_fleets` → `_migrate_to_front` → `_resolve_pressure` (flip eval) → `_recompute_supply_tier` → `_check_hq`.

`apply_mission_kills` / `apply_friendly_losses` call `_evaluate_flip` directly on the affected sector before the next war tick runs. A successful mission can therefore flip a sector before the production/migration pass — read this as "damage from your mission is settled first, then the global tick".

- Ticks fire on `return_to_base()` — tick count scales with carrier hull damage. Cliffs are intentional readable thresholds:
  - 90–100% hull → 1 tick
  - 60–89% → 2 ticks
  - 30–59% → 4 ticks
  - <30% → 7 ticks
- A sector flips when one side's strength exceeds the other × `FLIP_RATIO = 1.8`. Why 1.8: a flat ratio prevents constant 50/50 churn — the attacker needs decisive overmatch to entrench gains.
- `supply_tier` is derived from sectors held; it gates replacement model quality (Obsolete / Outdated / Current) and the ESCORT_RESUPPLY mission trigger. See `WarStateManager._recompute_supply_tier()`.
- Losing the HQ sector ends the campaign.

`enemy_fleet` / `friendly_fleet` are persisted by `SaveManager`; strength floats are recomputed on load and never written.

## Carrier Progression

| Class | Bays | Escort slots | Attack | Defense (evasion) | Unlock |
|---|---|---|---|---|---|
| Escort Carrier | 6  | 2 | 0.45 | 0.10 | Start |
| Fleet Carrier  | 8  | 4 | 0.60 | 0.07 | 10 missions |
| Supercarrier   | 12 | 6 | 0.80 | 0.04 | 20 missions |

`attack` is a 0–1 multiplier on damage rolls. `defense` is the **evasion stat** — bigger carrier = lower value = easier to hit. The Supercarrier is the biggest target on the map; the upgrade rewards bays / escorts / attack and the trade is vulnerability. See `combat.md` for the hit-chance / damage formula.

**Upgrade threshold**: `missions_succeeded >= 10 * (carrier_class + 1)` — Escort=0 → Fleet at 10, Fleet=1 → Supercarrier at 20.

Bays house small craft (Scout / Fighter / Heavy Fighter / Bomber / Gunship / Stealth Fighter). Escort slots house capital ships (Frigate / Destroyer / Cruiser) that fly alongside the carrier and are tracked by `GameManager.carrier_escort_count()` and `WingData.ESCORT_SLOTS`.

The carrier upgrade is offered as a conditional UPGRADE tab inside `LoadoutScreen` whenever `GameManager.can_upgrade_carrier()` returns true. There is no standalone upgrade screen — accept or skip in the same pre-mission flow.

## Mission Types

`MissionGenerator.generate_mission_set(count=3)` produces three candidates per briefing — the top 3 by priority order from the list below, with **distinct mission types AND distinct target sectors**. The player picks one in `BriefingScreen`. If the war state can't yield three distinct types (small/quiet maps), the briefing surfaces fewer than 3 rather than repeating a type.

1. `CARRIER_STRIKE` — enemy carrier in adjacent enemy sector
2. `DEFEND` (critical) — HQ-adjacent sector under heavy push
3. `RELIEVE` — friendly/contested sector where allied fleet (≥ 2 capitals) is outnumbered ≥ 1.5×. **Fail condition**: every NPC capital dies. Surfaced in the briefing and on the debrief screen.
4. `BATTLE` — adjacent contested sector with at least one **heavy capital** (cruiser / support carrier / carrier) on *each* side; both fleets engage. Frigate+destroyer-only contested sectors don't qualify — those compositions fall through to SWEEP / INTERCEPT / STRIKE so BATTLE always means a meaningful capital clash. Scoring weights heavy capitals × 100 over total ship count, so the capital-richest balanced sector wins selection. **Win condition**: all enemy capitals destroyed. **Fail condition**: every team-0 NPC capital dies — chip reads `FLEET BROKEN — TACTICAL WITHDRAWAL` and the carrier withdraws (mirrors the RELIEVE NPC-line failure). Carrier death is still the universal fail. Friendly NPC casualties feed the war sim but don't decide the mission outside the FLEET BROKEN trip. **Per-side spawn cap** — `TacticalView._cap_battle_fleet()` limits each side to `BATTLE_FLEET_CAP = 40` ships, preserving capitals (heaviest first) and trimming frigates to fit; sectors that have stockpiled past the cap send only their spearhead. Survivors not in the engagement stay in the sector, untouched by mission casualties.

   **Archetypes** — `_try_battle` classifies the candidate sector and stamps `MissionData.archetype` (consumed by `TacticalView._spawn_battle`):
   - `0` `MIXED_SCRAP` — fallback. Enemy line at `WORLD_W - 600`, friendly line at `x = 1900`; legacy column layout (capitals near anchor, frigates trailing rear at 200 px row spread).
   - `1` `CARRIER_DUEL` — both sides have at least one full `carrier`. Lines spread to long range (enemy at `WORLD_W * 0.85`, friendly at `WORLD_W * 0.15`) so each carrier has time to launch its hangar before the lines meet. Every enemy carrier force-launches every docked wing at t=0 via `_force_launch_enemy_hangar` (overrides the standard `ENEMY_LAUNCH_TRIGGER_RANGE` gate); the player NPC carrier (if any) runs its hangar on the normal cadence. Primary target is forced to the enemy carrier, overriding the default heaviest-capital pick.
   - `2` `CRUISER_LINE` — neither side has a carrier, but both have `cruisers ≥ 2`. Capitals stack abreast on a perpendicular line at the standard mid-range anchors (enemy `x = WORLD_W - 600`, friendly `x = 1900`); destroyers fall in 200 px ahead of the capital line, frigates push 400 px ahead as outriders. Designed for a clean broadside engagement with no carrier-launch pre-play.

   `outcome_tier` is set on the `MissionData` at resolution: `2` for ENEMY FLEET DESTROYED success, `0` for FLEET BROKEN and the universal carrier-destroyed fail.
5. `STRIKE` — enemy cruiser/support carrier in adjacent enemy sector
6. `SWEEP` — destroyer screen blocking advance (offensive — clear the pack to open a route)
7. `LOGISTIC_STRIKE` — escorted enemy supply convoy in an adjacent enemy sector (`strategic_value ≥ 2`, no active production debit). Three transports run for the jump-out point under destroyer + frigate escort. **Win**: every transport destroyed before any escapes. **Effect on success**: `WarStateManager.apply_production_debit(sector_idx, 1)` stalls the sector's production for the next war tick.
8. `ESCORT_RESUPPLY` — `supply_tier < 3`, corridor contested
9. `INTERCEPT` — enemy frigates probing friendly border (defensive — swat the probe before it reaches HQ)
10. `DEFEND` — any friendly sector losing ground
11. `RECON` — three-node sensor sweep with hunter frigates (low-intel sector)
12. Fallback `RECON` — nearest non-friendly sector

`MissionData.MissionType` is the canonical enum for this list.

`generate_mission()` (legacy single-mission path) gates ESCORT_RESUPPLY behind a 35% roll and RECON behind 30%. `generate_mission_set()` (the player-facing 3-mission briefing) ignores these gates — every priority is evaluated unconditionally.

## Save System

- **Auto-save** — `SaveManager.save_game()` is called from `GameManager.return_to_base()` after each mission's war tick.
- **Auto-load** — explicit only. `MainMenu`'s LOAD GAME button calls `SaveManager.load_game()`. There is no auto-restore on app start; opening the game lands on MainMenu and the player chooses to start a new campaign or load.
- **Format** — JSON, `SAVE_VERSION = 8`, path `user://save.json`. v1–v6 saves load leniently — missing fields fall back to sane defaults via `dict.get(key, default)`. Notable migrations: v5 saves load with `owned_variants = {}`; v6 and earlier saves have small-craft wings normalized to the fixed size of 5 on load (any wing below 5 with at least 1 surviving craft is bumped up free; wiped wings stay at 0); v7 and earlier load with `production_debit = 0` per sector. (v7 was reserved and never shipped.)
- **Covers** — `GameManager` fields (`carrier_class`, `carrier_hull_pct`, `missions_succeeded`, `fuel`, `rockets`, `torpedoes`, `munitions`, `score`, `owned_mods`, `owned_variants`); wings + pilots (incl. `weapon_choices`, `mods`, `perks`, `perk_picks_available`); all `WarStateManager` fields; full sector array. NOT covered (runtime-only): `deployed_wing_indices`, `reserve_wing_indices` — set by `LoadoutScreen` each mission, no save needed.

### Runtime-Only State (Not Persisted)

These fields exist only during a session or mission. None are written to `save.json`:

- **Per-mission ordnance** — `TUnit.missiles`, `ammo`, `torpedoes` (and `max_*` counterparts). Reset from `WING_ORDNANCE` on every spawn / hangar relaunch.
- **Per-mission perk flags** — `perk_iron_gut_used`, `perk_veteran_crew_used` (once-per-mission perks). `cannon_hit_bonus` (additive cannon accuracy bonus baked at spawn — VETERAN adds +0.15).
- **Per-mission ability cooldowns** — `dive_until`, `cloak_until`, `siege_until`, `surge_until`, scout ping charges.
- **Per-frame physics** — `velocity`, `accel`, `turn_rate` on `TUnit` (combat-only momentum).
- **Per-frame fog state** — `_visible_enemy_ids`, `_last_known`, detection arcs.
- **Per-mission hazards** — `_hazards` array (nebulas + asteroid fields).
- **Hangar / dock state** — `dock_timer`, `repair_rate`, AI state (`ai_state`, `engage_id`, target preferences).

If you add a new field to a TUnit or wing and it should survive a quit/reload, add it to `SaveManager`'s serialise/deserialise pair.
