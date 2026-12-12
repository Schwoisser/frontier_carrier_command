# War Simulation

Sector map generation and the dynamic war simulation — fleets, production, migration, casualties, and how the war advances. For carrier progression, the friendly base, and persistence see `strategic-layer.md`; for the mission catalogue see `mission-types.md`.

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

**Production debit** — `SectorData.production_debit` is a counter of upcoming ticks during which the sector skips production entirely (no points added, none spent — but `production_credit` is preserved, so a saved-up cruiser purchase isn't wiped). LOGISTIC_STRIKE success calls `WarStateManager.apply_production_debit(sector_idx, N)` before the war tick, where `N` scales with mission outcome tier (1 tick for tier 2, 2 ticks for tier 3 — see `mission-types.md` #7). Decrement happens at the top of `_produce_for_sector`. Persisted in saves (v8+).

> *Pacing dial.* `production_points = strategic_value` (no `*2` multiplier) — bump the formula to slow/speed buildup. Each strategic sector regenerates at a known rate so the player can model time-to-rebuild after a campaign.

**Migration** (`_migrate_to_front()` → `scripts/sim/FleetMigration.gd`): donor-centric pass. The rules live in that module — pure and static, taking `sectors` / `events` / `flow` as parameters and touching no autoload; `WarStateManager` keeps the containers and their lifecycle, and calls through one-line wrappers. Each non-contested sector donates at most one frigate plus (independently) at most one capital per tick to its highest-priority adjacent same-side target.

- **Frigate flow** — donor picks the best adjacent target by priority: contested neighbour > same-side border sector under heavy push > same-side border sector. A "border sector" is a same-side sector with at least one enemy or contested neighbour, so frigates now reinforce the front *before* it goes contested. Donor sends at most one frigate per tick regardless of how many qualifying neighbours it has, so a donor adjacent to both a contested target and a border sector reinforces the contested one first.
- **Capital flow** — independent of the frigate pass, the donor sends one capital per tick to its highest-priority capital target. Priority: contested neighbour (always) > same-side neighbour under heavy push (`enemy_strength ≥ 2.0 × friendly_strength` for friendly donors, mirrored for enemy donors via `CAPITAL_RELIEF_RATIO`). Cheapest available class first (destroyer before cruiser). **Carriers and support carriers never migrate** — they stay anchored at production sectors. One capital per donor per tick. Why the unconditional contested pull: without it, contested sectors only ever accumulate frigates (capital relief almost never fires when the front is near-balanced), and BATTLE missions degenerate into frigate-only slugfests.
- Only **frigates and {destroyer, cruiser}** ever flow. Contested sectors don't donate (they're consumed by the fight). Why: light units flow with pressure, and capitals migrate to where the fighting actually is — the strategic decision "where to anchor carrier production" stays load-bearing because carriers/support carriers don't move.
- **Migration ceiling** (`_migration_ceiling()`) — production caps at `garrison_cap()`, but migration would otherwise pile units onto a target unboundedly (every neighbour donating one frigate per tick, every tick). Friendly/enemy targets are capped at exactly `garrison_cap[class]`; contested targets allow `MIGRATION_OVERFLOW_FACTOR = 2 ×` so a battlefront can still bulk up beyond peacetime garrison size during an active push. Without this, contested sectors accumulate hundreds of frigates over a long campaign.

**Mission casualties** feed back via `WarStateManager.apply_mission_kills(sector_idx, killed, eval_flip := true)` (enemy losses) and `apply_friendly_losses(sector_idx, killed, eval_flip := true)` (NPC ally losses). In the persistent-hub flow these **stream continuously** to the war state — `TacticalView._flush_pending_kills` drains accumulated kills onto the occupied sector roughly every 2 s rather than batching them at mission end.

**Per-mission flip policy (Mechanism B).** Whether a streamed casualty may flip the *occupied* sector mid-fight is per-mission, gated by `TacticalView._flip_suppressed_for_mission()`:
- **Suppressed — flip deferred to resolution:** `DEFEND`, `RELIEVE`, `BATTLE`, `STRIKE`, `CARRIER_STRIKE`. While active, `_flush_pending_kills` calls the hooks with `eval_flip = false` (roster decrements, no flip) so the debrief banner and the persisted control can't disagree mid-fight. `_end_mission` runs `_settle_occupied_flip()` → one `WarStateManager.evaluate_flip_now(current_sector_idx)` from the final rosters. Abandoning by jumping out of the sector resolves the mission inline in `_begin_jump` and runs the same `_settle_occupied_flip()` before the jump, so the deferred flip is settled either way.
- **Live mid-fight flip kept:** `SWEEP`, `INTERCEPT` (and ambient sectors) — clearing the screen softening the sector is on-theme; surfaced immediately by `_on_sector_control_changed` as a `… → … (COMBAT)` war-tick chip rather than buffered for the next war-advance.

`TacticalView` increments `_enemy_killed_by_class` and `_friendly_killed_by_class` whenever a capital dies (both mapped via the same `_ENEMY_TYPE_TO_CLASS` table — unit types are shared across sides, so there is deliberately no friendly twin). Both dicts are stashed in `debrief_data` for the debrief overlay's stat rows.

> RELIEVE and BATTLE missions in particular leak friendly capital deaths back into the sector strength, so playing recklessly with an allied fleet thins your war state.

**Tick order** each war tick: `_produce_fleets` → `_migrate_to_front` → `_resolve_pressure` (flip eval) → `supply_credit` decay → `_recompute_supply_tier` → `_check_hq` → `_decay_intel_reveal`.

**Advancing the war** — every tick routes through `WarStateManager.advance_war(n, reason)` (the single sanctioned entry point; emits the `war_advanced(count, reason)` signal so the HUD can surface it). Two triggers feed it:

- **Strategic round** — `StrategicConductor.advance_strategic_round(n, reason)` advances **1 tick** per round, after every bot commander has taken its one strategic action and `occupied_sectors` has been rebuilt. Rounds run on the real-time strategic clock: `SectorSimDriver.sim_step_once` fires one every `StrategicConductor.STRATEGIC_TICK_INTERVAL = 600` sim ticks (~20 s at `SIM_DT = 1/30`). It is tick-counted off the driver's global tick, so every lockstep client advances the war on the same tick.
- **Drydock repair** — `_commit_drydock` advances `WarStateManager.ticks_for_repair(hull_before, hull_after)` ticks, proportional to hull restored (`REPAIR_HULL_PER_TICK = 0.15`, capped at 7). Repairing nothing costs nothing.

**A jump does not tick the war.** `GameManager.tick_war_for_jump` (called from the tactical jump act) settles any leftover casualties for the sector being left, updates `current_sector_idx`, mirrors the carrier's position into its `PlayerState`, and saves — the war itself advances on the strategic clock, so a jump only relocates the carrier (and costs fuel, charged in the tactical jump act). The function name is a leftover from the one-tick-per-jump model.

**Periodic tick — specified, not implemented.** `WarStateManager` declares `periodic_tick_enabled` (`false`), `periodic_tick_interval` (360 s) and `periodic_tick_elapsed` (persisted since save v10), and the design was an ambient `advance_war(1, "periodic")` fired every interval from `TacticalView`. **No code reads any of the three** — nothing accrues the elapsed timer, nothing flips the enable flag, and the `"periodic"` reason tag never reaches `war_advanced`. Treat the fields as a reserved hook, not a behaviour; whether to implement or delete them is still open.

The old `return_to_base` hull-cliff war-tick schedule (`ticks_for_damage`) was **removed** in the dead-flow cleanup — the persistent-hub flow advances the war only via `advance_war` (strategic round / drydock `ticks_for_repair`).

**Occupied-sector exemption** — while the carrier sits in a sector (`WarStateManager.current_sector_idx`, mirror of `GameManager.current_sector_idx`, set on jump-in), `_is_exempt(idx)` skips that sector from both `_produce_fleets` and `_resolve_pressure` — the ground the player is fighting on stays stable underfoot during the global tick. The mission-casualty hooks (`apply_mission_kills` / `apply_friendly_losses`) bypass the global pass and edit the occupied sector directly; **whether that edit also flips it mid-fight is now per-mission** (`eval_flip` arg, see Per-mission flip policy above) — kept for SWEEP/INTERCEPT, deferred to resolution for DEFEND/RELIEVE/BATTLE/STRIKE/CARRIER_STRIKE. `hq_index()` is the single-source-of-truth HQ-anchor helper.

`apply_mission_kills` / `apply_friendly_losses` edit the affected sector directly. For a non-suppressed mission a streamed casualty can flip the sector before the global production/migration pass touches it — read this as "damage from your mission is settled first, then the global tick". For a flip-suppressed mission the roster still updates immediately but the flip waits for resolution (`eval_flip = false` → `evaluate_flip_now` at `_end_mission`).

**Shared mission hooks.** Beyond the casualty path above, `WarStateManager` exposes a small set of generic edits that mission resolution code can call from `TacticalView`:

- `apply_friendly_reinforcement(sector_idx, by_class)` — adds NPC capitals to a sector's `friendly_fleet`, recomputes strength, evaluates flip. Mirror of `apply_mission_kills`.
- `apply_resupply_credit(delivered_count)` — bumps `supply_credit` by `delivered_count × 0.5` on ESCORT_RESUPPLY success; lifts the supply tier by one bracket while > 0; decays `1.0` per war tick.
- `apply_intel_reveal(sector_idx, ticks)` — sets `intel_reveal[sector_idx] = max(existing, ticks)`. Per-tick decrement at the end of the war tick; entries hitting 0 are removed. Read via `is_sector_intel_revealed(sector_idx)`.

These are the per-mission write surface for follow-up mission tweaks; `MissionData.is_critical` / `archetype` / `outcome_tier` are the per-mission read surface (set by `MissionGenerator` and mission resolution, read by spawn / debrief code).

- A sector flips when one side's strength exceeds the other × `FLIP_RATIO = 1.8`. Why 1.8: a flat ratio prevents constant 50/50 churn — the attacker needs decisive overmatch to entrench gains.
- `supply_tier` is derived from sectors held; it gates replacement model quality (Obsolete / Outdated / Current) and the ESCORT_RESUPPLY mission trigger. See `WarStateManager._recompute_supply_tier()`.
- Losing the HQ sector ends the campaign.

`enemy_fleet` / `friendly_fleet` are persisted by `SaveManager`; strength floats are recomputed on load and never written.

## Factions off-screen (multi-commander campaign)

- **`AbstractCombat` scales every class weight by the hull's `abstract_mul`** (`FactionHulls.abstract_mul`, default 1.0). Garrison classes read the side's faction (`WarStateManager.side_faction`); a commander's carrier and wings read their own. No faction sets it yet, so off-screen fights resolve exactly as all-Federation. Set it from `tests/tools/FactionDuel.gd` once bot battles measure fleets rather than carriers (`specs/factions.md` §7.10).
- **Bot commanders buy wings** through `BotCommander.shop` → `CampaignCommands.buy_wing`. `StrategicConductor._bot_shop` calls it when a bot sits in its own side's sector. The pick is greedy over the per-faction `BUY_WEIGHTS`, and the key is `SimRandom` (match seed, war tick, sector, commander), so it is deterministic.
