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

**Production debit** — `SectorData.production_debit` is a counter of upcoming ticks during which the sector skips production entirely (no points added, none spent — but `production_credit` is preserved, so a saved-up cruiser purchase isn't wiped). LOGISTIC_STRIKE success calls `WarStateManager.apply_production_debit(sector_idx, N)` before the war tick, where `N` scales with mission outcome tier (1 tick for tier 2, 2 ticks for tier 3 — see Mission Types #7). Decrement happens at the top of `_produce_for_sector`. Persisted in saves (v8+).

> *Pacing dial.* `production_points = strategic_value` (no `*2` multiplier) — bump the formula to slow/speed buildup. Each strategic sector regenerates at a known rate so the player can model time-to-rebuild after a campaign.

**Migration** (`_migrate_to_front()`): donor-centric pass. Each non-contested sector donates at most one frigate plus (independently) at most one capital per tick to its highest-priority adjacent same-side target.

- **Frigate flow** — donor picks the best adjacent target by priority: contested neighbour > same-side border sector under heavy push > same-side border sector. A "border sector" is a same-side sector with at least one enemy or contested neighbour, so frigates now reinforce the front *before* it goes contested. Donor sends at most one frigate per tick regardless of how many qualifying neighbours it has, so a donor adjacent to both a contested target and a border sector reinforces the contested one first.
- **Capital flow** — independent of the frigate pass, the donor sends one capital per tick to its highest-priority capital target. Priority: contested neighbour (always) > same-side neighbour under heavy push (`enemy_strength ≥ 2.0 × friendly_strength` for friendly donors, mirrored for enemy donors via `CAPITAL_RELIEF_RATIO`). Cheapest available class first (destroyer before cruiser). **Carriers and support carriers never migrate** — they stay anchored at production sectors. One capital per donor per tick. Why the unconditional contested pull: without it, contested sectors only ever accumulate frigates (capital relief almost never fires when the front is near-balanced), and BATTLE missions degenerate into frigate-only slugfests.
- Only **frigates and {destroyer, cruiser}** ever flow. Contested sectors don't donate (they're consumed by the fight). Why: light units flow with pressure, and capitals migrate to where the fighting actually is — the strategic decision "where to anchor carrier production" stays load-bearing because carriers/support carriers don't move.
- **Migration ceiling** (`_migration_ceiling()`) — production caps at `garrison_cap()`, but migration would otherwise pile units onto a target unboundedly (every neighbour donating one frigate per tick, every tick). Friendly/enemy targets are capped at exactly `garrison_cap[class]`; contested targets allow `MIGRATION_OVERFLOW_FACTOR = 2 ×` so a battlefront can still bulk up beyond peacetime garrison size during an active push. Without this, contested sectors accumulate hundreds of frigates over a long campaign.

**Mission casualties** feed back via `WarStateManager.apply_mission_kills(sector_idx, killed)` (enemy losses) and `apply_friendly_losses(sector_idx, killed)` (NPC ally losses). In the persistent-hub flow these **stream continuously** to the war state — `TacticalView._flush_pending_kills` drains accumulated kills onto the occupied sector roughly every 2 s rather than batching them at mission end. Because both hooks call `_evaluate_flip` directly on the affected sector, a mid-fight casualty stream can flip the *occupied* sector while the carrier is still fighting in it (the occupied-sector exemption only suppresses the *global* production / pressure pass — see below). `TacticalView` increments `_enemy_killed_by_class` and `_friendly_killed_by_class` whenever a capital dies (mapped via `_ENEMY_TYPE_TO_CLASS` / `_FRIENDLY_TYPE_TO_CLASS`). Both dicts are stashed in `debrief_data` for the debrief overlay's stat rows.

> RELIEVE and BATTLE missions in particular leak friendly capital deaths back into the sector strength, so playing recklessly with an allied fleet thins your war state.

**Tick order** each war tick: `_produce_fleets` → `_migrate_to_front` → `_resolve_pressure` (flip eval) → `supply_credit` decay → `_recompute_supply_tier` → `_check_hq` → `_decay_intel_reveal`.

**Advancing the war** — every tick routes through `WarStateManager.advance_war(n, reason)` (the single sanctioned entry point; emits the `war_advanced(count, reason)` signal so the HUD can surface it). Three triggers feed it:

- **Jump** — `GameManager.tick_war_for_jump` (called from the tactical jump act) advances **1 tick** per sector jump, settling any leftover casualties for the sector being left first, then updating `current_sector_idx`.
- **Drydock repair** — `_commit_drydock` advances `WarStateManager.ticks_for_repair(hull_before, hull_after)` ticks, proportional to hull restored (`REPAIR_HULL_PER_TICK = 0.15`, capped at 7). Repairing nothing costs nothing.
- **Periodic** — an optional ambient timer, **OFF by default** (`periodic_tick_enabled = false`). When enabled, `TacticalView` accrues `periodic_tick_elapsed` and fires `advance_war(1, "periodic")` every `periodic_tick_interval` (default 360 s).

`ticks_for_damage(hull_pct)` (the old 90–100%→1 / 60–89%→2 / 30–59%→4 / <30%→7 hull-cliff schedule) is **retained only as a deprecated helper** for the legacy `return_to_base` shim and existing tests; nothing in the persistent-hub flow calls it.

**Occupied-sector exemption** — while the carrier sits in a sector (`WarStateManager.current_sector_idx`, mirror of `GameManager.current_sector_idx`, set on jump-in), `_is_exempt(idx)` skips that sector from both `_produce_fleets` and `_resolve_pressure` — the ground the player is fighting on stays stable underfoot during the global tick. The exemption does **not** cover the mission-casualty hooks: `apply_mission_kills` / `apply_friendly_losses` still call `_evaluate_flip` on the occupied sector directly, so it can still flip mid-fight from combat (see Mission casualties above). `hq_index()` is the single-source-of-truth HQ-anchor helper.

`apply_mission_kills` / `apply_friendly_losses` call `_evaluate_flip` directly on the affected sector. A streamed casualty can therefore flip a sector before the global production/migration pass touches it — read this as "damage from your mission is settled first, then the global tick".

**Shared mission hooks.** Beyond the casualty path above, `WarStateManager` exposes a small set of generic edits that mission resolution code can call from `TacticalView`:

- `apply_friendly_reinforcement(sector_idx, by_class)` — adds NPC capitals to a sector's `friendly_fleet`, recomputes strength, evaluates flip. Mirror of `apply_mission_kills`.
- `apply_resupply_credit(delivered_count)` — bumps `supply_credit` by `delivered_count × 0.5` on ESCORT_RESUPPLY success; lifts the supply tier by one bracket while > 0; decays `1.0` per war tick.
- `apply_intel_reveal(sector_idx, ticks)` — sets `intel_reveal[sector_idx] = max(existing, ticks)`. Per-tick decrement at the end of the war tick; entries hitting 0 are removed. Read via `is_sector_intel_revealed(sector_idx)`.

These are the per-mission write surface for follow-up mission tweaks; `MissionData.is_critical` / `archetype` / `outcome_tier` are the per-mission read surface (set by `MissionGenerator` and mission resolution, read by spawn / debrief code).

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

The carrier upgrade is offered as a conditional UPGRADE tab inside the in-tactical loadout overlay (reachable near a friendly base — see below) whenever `GameManager.can_upgrade_carrier()` returns true. There is no standalone upgrade screen — accept or skip in the same overlay.

## Friendly Base

A "base" is any **friendly-controlled sector** — `SectorData.has_friendly_base()` returns true when `control == FRIENDLY` (the HQ anchor is always one). While the carrier occupies a friendly sector, a base station and dock zone spawn in the tactical view, and the SHOP / DRYDOCK actions (and the loadout / UPGRADE overlay) gate on proximity to it. Docking at a base triggers free wing replenishment (`GameManager.replenish_wings_only` — **fully refills lost craft regardless of supply tier**, ticks wound timers, maintains models; KIA-pilot replacement stays supply-gated, so a dead pilot at low supply still needs the paid shop slot); the **carrier hull is repaired only via the DRYDOCK action**, which costs war ticks (`ticks_for_repair`). There is no auto-heal on jump or mission end.

## Mission Types

`MissionGenerator.generate_mission_set(count=3)` produces three candidates — the top 3 by priority order from the list below, with **distinct mission types AND distinct target sectors**. The player **designates** one from the strategic overlay (`GameManager.designate_mission` stores `designated_target_idx` + `designated_mission_type`), then **flies the carrier sector-by-sector** to the target via travel jump points (each jump advances the war 1 tick). On arrival the objective **resolves in place** — `TacticalView._resolve_and_show_debrief` runs the outcome logic, surfaces the debrief overlay, and the carrier **stays in the sector** afterward. There is no scene swap: no separate briefing, loadout, or debrief screens. If the war state can't yield three distinct types (small/quiet maps), the overlay surfaces fewer than 3 rather than repeating a type.

1. `CARRIER_STRIKE` — enemy carrier in adjacent enemy sector. **Jump-out timer**: the first time the primary carrier's hull crosses below `CARRIER_JUMP_THRESHOLD = 0.40`, it begins charging its hyperspace drive — a `CARRIER_JUMP_DURATION = 50 s` countdown begins (cyan ring around the hull, orange chip near top-bar). Killing the carrier inside the window scores **full success** (`outcome_tier = 2`, full score, `missions_succeeded += 1`); letting the timer expire scores **partial success** (`outcome_tier = 1`, half score, `missions_succeeded` NOT incremented — escort kills still tally, but the carrier is removed from `_enemy_killed_by_class`). **Reinforcements**: at `_mission_time = 60` and `150`, if the target sector has at least one enemy-controlled adjacent neighbour, 1 destroyer + 2 frigates jump in on the right-edge flanking corridor (`x ≈ WORLD_W - 1700`, randomised y) under aggressive AI. Wave alarm sounds + chip "REINFORCEMENTS DETECTED — [SECTOR]". Adjacency is re-checked at each scheduled time; if no enemy-controlled neighbour exists at that moment the wave is skipped silently and the schedule advances. Each wave fires at most once per mission.
2. `DEFEND` (critical) — HQ-adjacent sector under heavy push. Tagged `MissionData.is_critical = true` by `MissionGenerator._try_critical_defend`. **Spawn deltas vs standard DEFEND**: 4 waves instead of 3, station hull effectively +30% (incoming damage scaled by `1/1.3` via `TUnit.hull_damage_mul` since hull is capped at 1.0 in repair logic), 2 fixed depots (HQ approach is fortified, not sprawling), full-strength NPC garrison. The boss wave (wave 4) carries the command cruiser plus 1 extra cruiser. Wave origins are asymmetric: wave 1 jumps in from the right (enemy) edge, wave 2 from the opposite (top or bottom) flank, wave 3 is a pincer split simultaneously between the top and bottom flanks, wave 4 is single-origin. `TacticalView._setup_jump_points` registers the flank jump points only when the mission is critical-DEFEND.
3. `RELIEVE` — friendly/contested sector where allied fleet (≥ 2 capitals) is outnumbered ≥ 1.5×. **Fail condition**: every NPC capital dies. Surfaced on the strategic overlay and in the debrief overlay.

   - **Wounded-start triage** — the allied fleet is already engaged when the carrier jumps in. Most allies spawn at `randf_range(0.4, 0.85)` hull; one designated **critical ally** (`is_critical_ally = true` on the TUnit) spawns at `0.25` hull. The critical pick is the highest-class hull present (carrier > support_carrier > cruiser > destroyer > frigate); ties break first-spawned-wins. Triage RNG is seeded from `hash(target_sector_idx)` so replays of the same sector show consistent triage state but different sectors feel fresh.
   - **Survivor reinforcement** — on success (`outcome_tier = 2`), every team-0 NPC capital still alive at mission end is counted by `unit_type` and fed back into the sector's `friendly_fleet` via `WarStateManager.apply_friendly_reinforcement(sector_idx, by_class)` at resolution. Closes the strategic loop — a successful relief entrenches the sector for the next flip evaluation. On fail, `outcome_tier = 0` and no reinforcement runs.
4. `BATTLE` — adjacent contested sector with at least one **heavy capital** (cruiser / support carrier / carrier) on *each* side; both fleets engage. Frigate+destroyer-only contested sectors don't qualify — those compositions fall through to SWEEP / INTERCEPT / STRIKE so BATTLE always means a meaningful capital clash. Scoring weights heavy capitals × 100 over total ship count, so the capital-richest balanced sector wins selection. **Win condition**: all enemy capitals destroyed. **Fail condition**: every team-0 NPC capital dies — chip reads `FLEET BROKEN — TACTICAL WITHDRAWAL` and the carrier withdraws (mirrors the RELIEVE NPC-line failure). Carrier death is still the universal fail. Friendly NPC casualties feed the war sim but don't decide the mission outside the FLEET BROKEN trip. **Per-side spawn cap** — `TacticalView._cap_battle_fleet()` limits each side to `BATTLE_FLEET_CAP = 40` ships, preserving capitals (heaviest first) and trimming frigates to fit; sectors that have stockpiled past the cap send only their spearhead. Survivors not in the engagement stay in the sector, untouched by mission casualties.

   **Archetypes** — `_try_battle` classifies the candidate sector and stamps `MissionData.archetype` (consumed by `TacticalView._spawn_battle`):
   - `0` `MIXED_SCRAP` — fallback. Enemy line at `WORLD_W - 1700`, friendly line at `x = 5380`; legacy column layout (capitals near anchor, frigates trailing rear at 200 px row spread).
   - `1` `CARRIER_DUEL` — both sides have at least one full `carrier`. Lines spread to long range (enemy at `WORLD_W * 0.85`, friendly at `WORLD_W * 0.15`) so each carrier has time to launch its hangar before the lines meet. Every enemy carrier force-launches every docked wing at t=0 via `_force_launch_enemy_hangar` (overrides the standard `ENEMY_LAUNCH_TRIGGER_RANGE` gate); the player NPC carrier (if any) runs its hangar on the normal cadence. Primary target is forced to the enemy carrier, overriding the default heaviest-capital pick.
   - `2` `CRUISER_LINE` — neither side has a carrier, but both have `cruisers ≥ 2`. Capitals stack abreast on a perpendicular line at the standard mid-range anchors (enemy `x = WORLD_W - 1700`, friendly `x = 5380`); destroyers fall in 200 px ahead of the capital line, frigates push 400 px ahead as outriders. Designed for a clean broadside engagement with no carrier-launch pre-play.

   `outcome_tier` is set on the `MissionData` at resolution: `2` for ENEMY FLEET DESTROYED success, `0` for FLEET BROKEN and the universal carrier-destroyed fail.
5. `STRIKE` — enemy cruiser/support carrier in adjacent enemy sector. The primary target rolls a **posture** at briefing time, seeded deterministically from `hash(target_sector_idx)` and stored in `MissionData.archetype` (50 / 25 / 25 weights):

   - **0 ADVANCE** (default) — primary moves under standard capital AI; briefing reads as a forward push.
   - **1 REPAIRING** — primary spawns anchored (`speed = 0`) and self-repairs at `Weapons.CAP_REPAIR_RATE = 0.4` hull/s via the existing `perk_damage_control` plumbing. Escorts orbit close. Briefing tags it as "anchored, strike before repairs complete".
   - **2 WITHDRAWING** — primary spawns running for the enemy-side jump-out (`x = WORLD_W - STRIKE_JUMP_OUT_X`) at `STRIKE_WITHDRAW_SPEED_MUL = 1.2 ×` base speed (`strike_runner = true`). If it crosses the jump-out line untouched, mission **FAILS** with chip "TARGET ESCAPED" (`outcome_tier = 0`).

   **Escape threshold** — applies to all three postures. The first time the primary's hull drops below `STRIKE_ESCAPE_HULL = 0.30`, it flips to runner mode (`strike_crippled = true`, `speed_mul = 1.2`) and steers for the enemy-side jump-out. If it reaches the line: **partial success** (`outcome_tier = 1`) — 50% score, no `missions_succeeded` increment, sector kill credit excludes the primary's class, chip "TARGET CRIPPLED — ESCAPED". Outright kill (`hull <= 0`) is **full success** (`outcome_tier = 2`).

   Posture is applied only on `MissionType == STRIKE` in `_apply_strike_posture` (`TacticalView.gd`); CARRIER_STRIKE is unaffected.
6. `SWEEP` — destroyer screen blocking advance (offensive — clear the pack to open a route). **Hazard-anchored ambush variant** — when at least one nebula spawns in the mission, a 50% deterministic roll (seeded from `target_sector_idx`, so the same sector always rolls the same variant) relocates every destroyer into the nebula closest to map centre. Ambushers spawn with `ai_state == "ambush"`, orbit the cloud at a fraction of its radius, and only flip aggressive once a friendly enters their fog-compressed detect range (`NEBULA_SENSOR_MULT × detect_range`). Frigates stay outside as visible outriders. **Lane-opening intel reward** — full SWEEP success calls `WarStateManager.apply_intel_reveal(target_sector_idx, 2)` and sets `MissionData.outcome_tier = 2`. While intel is active (decays by 1 per war tick), the strategic overlay substitutes the sector's live `enemy_fleet` for the captured `enemy_fleet_snapshot` and renders an `[ INTEL: REVEALED ]` tag plus an `ENEMY INTEL · LIVE` panel header. Runtime-only — `intel_reveal` is not persisted across save/load.
7. `LOGISTIC_STRIKE` — escorted enemy supply convoy in an adjacent enemy sector (`strategic_value ≥ 2`, no active production debit). Three transports run for the jump-out point under destroyer + frigate escort. **Mission ends** as soon as every transport is gone — destroyed *or* any transport reaches the jump-out point (no kill-them-all gate). The number of *real* (non-decoy) transports destroyed drives a tiered outcome ladder, written back as `MissionData.outcome_tier`:

   | Destroyed | `outcome_tier` | Production debit | Score | `missions_succeeded` |
   |---|---|---|---|---|
   | 3 (all)  | 3 | `apply_production_debit(idx, 2)` | full + 20% bonus | +1 |
   | 2        | 2 | `apply_production_debit(idx, 1)` | full reward      | +1 |
   | 1        | 1 | none                              | half reward      | — |
   | 0        | 0 | none                              | none             | — |

   **Convoy composition** is driven by `MissionData.archetype`, set in `MissionGenerator._try_logistic_strike` from the target sector's `strategic_value`:

   - `archetype = 0` (SV2)   — 3× plain transports.
   - `archetype = 1` (SV3-4) — 1× HEAVY (2× hull, 0.7× speed) + 1× PLAIN + 1× FAST (1.4× speed).
   - `archetype = 2` (SV5+)  — 1× HEAVY + 1× ARMED (rear L_CANNON for tail-chasers, ordnance "none") + 1× DECOY (visually identical to PLAIN, but `is_decoy = true` — killing it does NOT count toward the tier ladder).

   Each spawned transport carries a `variant` string tag (`PLAIN` / `HEAVY` / `FAST` / `ARMED` / `DECOY`) surfaced in the inspect tooltip.
8. `ESCORT_RESUPPLY` — `supply_tier < 3`, corridor contested. Three friendly transports run in column (220 px spacing) toward the destination. Mission ends when every transport is either delivered or destroyed. **Tiered outcome** (`MissionData.outcome_tier`, 0–3 = delivered count) drives both `WarStateManager.apply_resupply_credit(N)` and the score: 3 delivered → full score + 20% bonus + `missions_succeeded++`; 2 → full score + `missions_succeeded++`; 1 → half score, no `missions_succeeded` increment, mission flagged failure; 0 → no credit, fail screen. `apply_resupply_credit(N)` adds `N × 0.5` to `supply_credit`; while `supply_credit > 0` the supply tier is lifted by one bracket (capped at 4) and the credit decays by `1.0` per war tick. **Hazard ambush** — RNG seeded from `hash(target_sector_idx)`; for each nebula in `_hazards` a 50% roll spawns an enemy frigate at the nebula edge nearest the convoy route, patrolling inside the cloud at halved detect_range until the convoy enters its perception. A single destroyer anchors the route midpoint; 2–3 frigates hold at the destination as the final block. If the mission rolls no nebulas, the spawn falls back to a static block layout.
9. `INTERCEPT` — enemy frigates probing friendly border (defensive — swat the probe before it reaches HQ). Generator only fires on contested sectors with **frigates and zero destroyers** — destroyer-bearing contested sectors fall through to SWEEP, sharpening the SWEEP/INTERCEPT identity split. **Spawn**: every probe spawns at the right edge with `ai_state = "probe"` and a left-edge waypoint biased toward the friendly border sector (the friendly-controlled neighbour of the target sector, closest to HQ). **Probe AI**: steer toward the waypoint and ignore the carrier; if a friendly enters `detect_range` the frigate flips aggressive (`_make_aggressive`) and engages. A probe that crosses within `INTERCEPT_ESCAPE_DIST = 100 px` of the waypoint **escapes** — it despawns and increments `_intercept_escaped`. **Outcome tier** (resolved once every probe is dead or escaped): tier 3 (clean sweep, zero escapes), tier 1 (some leaked, partial success), tier 0 (≥ half escaped, failure). **War-state feedback** at `_finish`: each escape leaks `apply_friendly_losses(border_sector, {frigates: N})` onto the border sector (intel handed to the enemy thins the screen), and a tier-3 clean clear instead awards `apply_friendly_reinforcement(border_sector, {frigates: 1})` — a recon screen scrambling in time. INTERCEPT is the only mission that *adds* friendly fleet to the strategic map.
10. `DEFEND` (standard) — any friendly sector losing ground. `is_critical = false`. Three waves from the right edge (legacy behaviour), 2–3 randomised depots, station at stock hull, NPC garrison thinned to ~70% of the sector's friendly fleet snapshot (sector is being lost — fewer survivors are still fighting). Wave 3 carries the command cruiser boss target.
11. `RECON` — three-node sensor sweep with hunter frigates (low-intel sector). Nodes spawn **hidden** — only the node closest to the carrier is revealed at mission start; the other two surface when any of: (a) any friendly unit physically enters the node's 200 px scan radius (touch reveal — flying through it counts); (b) a friendly sensor lead with `detect_range > 700` (Scout 1000 / Stealth Fighter 800) crosses within its detect arc of the node; (c) an Active Ping ring [P] catches the node within `PING_RADIUS = 1500`. Reveal is permanent. Once revealed, scanning still requires the existing 4 s hold of a friendly wing inside the 200 px scan radius. Outcome is **tiered** by node count (`MissionData.outcome_tier`): mission auto-ends at tier 3, tiers 1/2 resolve when the player RTBs at the friendly exit jump point and presses RETREAT.
	- **tier 3 (3/3 nodes)** — full success, score `100 × difficulty × 1.2`, `missions_succeeded += 1`, `WarStateManager.mark_scanned(sector)` AND `apply_intel_reveal(sector, 3)` (3 war ticks of live fleet-composition intel).
	- **tier 2 (2/3 nodes)** — success, score `100 × difficulty`, `missions_succeeded += 1`, `mark_scanned` only (no live intel reveal).
	- **tier 1 (1/3 nodes)** — partial credit, score `(100 × difficulty) / 2`, no `missions_succeeded` increment, `apply_intel_reveal(sector, 1)` (1 war tick of live intel) but no permanent unlock.
	- **tier 0 (0/3)** — fail, no score.
12. Fallback `RECON` — nearest non-friendly sector. Same hidden-node and tiered-reward rules as #11.

`MissionData.MissionType` is the canonical enum for this list.

`generate_mission()` (legacy single-mission path) gates ESCORT_RESUPPLY behind a 35% roll and RECON behind 30%. `generate_mission_set()` (the player-facing 3-mission strategic overlay) ignores these gates — every priority is evaluated unconditionally.

## Save System

- **Auto-save** — `SaveManager.save_game()` fires at the persistent-hub milestones: on **jump** (`tick_war_for_jump`), on **drydock** repair (`_commit_drydock`), on **shop purchase**, and on **mission resolution** (`apply_mission_outcome`). The old `return_to_base` save path is part of the deprecated shim.
- **Auto-load** — explicit only. `MainMenu`'s LOAD GAME button calls `SaveManager.load_game()`. There is no auto-restore on app start; opening the game lands on MainMenu and the player chooses to start a new campaign or load.
- **Format** — JSON, `SAVE_VERSION = 10`, path `user://save.json`. v1–v6, v8, and v9 saves load leniently — missing fields fall back to sane defaults via `dict.get(key, default)`. Notable migrations: v5 saves load with `owned_variants = {}`; v6 and earlier saves have small-craft wings normalized to the fixed size of 5 on load (any wing below 5 with at least 1 surviving craft is bumped up free; wiped wings stay at 0); v7 and earlier load with `production_debit = 0` per sector; v8 and earlier load with `supply_credit = 0.0` and `intel_reveal = {}` (the ESCORT_RESUPPLY logistics nudge and per-sector intel-reveal counter introduced in v9); **v9 and earlier load with the persistent-hub fields defaulted** — `current_sector_idx` falls back to `hq_index()` (and is clamped against the loaded sector count), `designated_target_idx = -1` (dropped if out-of-range), `designated_mission_type = 0`, `drydock_in_progress = false`, `periodic_tick_elapsed = 0.0`, and `deployed_wing_indices` / `reserve_wing_indices` revert to `set_default_loadout()` if neither survives the roster-validity filter. (v7 was reserved and never shipped.)
- **Covers** — `GameManager` fields (`carrier_class`, `carrier_hull_pct`, `missions_succeeded`, `fuel`, `rockets`, `torpedoes`, `munitions`, `score`, `owned_mods`, `owned_variants`, and the v10 persistent-hub scalars `current_sector_idx`, `designated_target_idx`, `designated_mission_type`, `drydock_in_progress`); the **now-persistent** `deployed_wing_indices` / `reserve_wing_indices`; wings + pilots (incl. `weapon_choices`, `mods`, `perks`, `perk_picks_available`); all `WarStateManager` fields (incl. `supply_credit`, `intel_reveal`, and the v10 `periodic_tick_elapsed`); full sector array. NOT covered (runtime-only): the carrier's **intra-sector pixel position** — on load the carrier is placed at a sector anchor, not its last in-mission coordinates; `WarStateManager.current_sector_idx` is re-mirrored from `GameManager.current_sector_idx` via `set_current_sector`. A save landing mid-drydock loads as cancelled (`drydock_in_progress = false`) and `designated_mission` (the runtime `MissionData` object) is rebuilt rather than restored.

### Runtime-Only State (Not Persisted)

These fields exist only during a session or mission. None are written to `save.json`:

- **Per-mission ordnance** — `TUnit.missiles`, `ammo`, `torpedoes` (and `max_*` counterparts). Reset from `WING_ORDNANCE` on every spawn / hangar relaunch.
- **Per-mission perk flags** — `perk_iron_gut_used`, `perk_veteran_crew_used` (once-per-mission perks). `cannon_hit_bonus` (additive cannon accuracy bonus baked at spawn — VETERAN adds +0.15).
- **Per-mission ability cooldowns** — `dive_until`, `cloak_until`, `siege_until`, `surge_until`, scout ping charges.
- **Per-frame physics** — `velocity`, `accel`, `turn_rate` on `TUnit` (combat-only momentum).
- **Per-frame fog state** — `_visible_enemy_ids`, `_last_known`, detection arcs.
- **Per-mission hazards** — `_hazards` array (nebulas + asteroid fields).
- **Hangar / dock state** — `dock_timer`, `repair_rate`, AI state (`ai_state`, `engage_id`, target preferences).
- **Carrier intra-sector position** — the carrier's in-mission pixel coordinates. The persisted `current_sector_idx` records *which* sector the carrier is in; on load it is re-placed at a sector anchor, not its last tactical position.
- **Mission outcome tier** — `MissionData.outcome_tier`. Stamped on completion in `_finish` so callers (debrief overlay, intel reward) can branch on bonus vs ordinary success.

If you add a new field to a TUnit or wing and it should survive a quit/reload, add it to `SaveManager`'s serialise/deserialise pair.
