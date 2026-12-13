# Combat Units

Combat-relevant behaviour of specific units — enemy capitals, the player carrier's auto behaviors, and enemy carrier-launched wings. The damage, arc, and fog-of-war rules they run on live in `combat.md`; hull silhouettes and lineage live in `wing-abilities.md`.

## Enemy Roster

Hull silhouettes and lineage live in `wing-abilities.md` (one description per ship class; enemies fly the same hulls as the matching player capital). This section only covers what is *different* about enemy units in combat.

### Team model (single-player and multiplayer)

`TUnit.team` is the **hostility axis** and stays binary: 0 and 1 are the two
sides, and `a.team != b.team` is the whole hostility rule. Every multiplayer
mode is two-sided (1v1 / 2v2 / 4v4 are two human teams of 1 / 2 / 4; co-op is
humans on team 0 against an AI on team 1), so this is sufficient — players
*within* a side are separated by `TUnit.owner_peer_id`.

Two fields carry what `team` used to imply:

- **`owner_peer_id`** — command authority. `_apply_command` rejects a networked
  command whose issuing peer doesn't own the target unit.
- **`ai_controlled`** — who drives movement each tick. In single-player this is
  exactly the team 0 / team 1 split; in PvP a *human* carrier sits on team 1 and
  must still run the player order state machine, so the `_move_friendly` /
  `_move_enemy` dispatch keys off control, not side. The per-tick side ordering
  (team 0 then team 1) is unchanged — it is observable, so it must not drift.

**Friendly fire is off.** `CombatResolution.find_target_for_weapon` resolves `target_team` as
the attacker's opposite side, so a unit can never acquire anything on its own
side. This is existing behaviour, not an added rule, in both co-op and PvP.

**Carriers.** `_carrier_ids` maps peer → carrier unit id; `_carrier_id` remains
the *local* player's. `_carrier_for(u)` resolves a unit's own carrier for
escort, RTB, docking and hangar anchoring — without it a teammate's bomber would
escort and land on your deck. RTB rearm debits the **owner's** stores
(`GameManager.consume_resources_for`).

### Enemy Capitals

Loadouts mirror the matching player capital (see `WEAPONS_TABLE` lowercase keys `frigate / destroyer / cruiser / carrier / support_carrier`). Player-exclusive active abilities — Surge / Long Lance Salvo / Siege Mode — are not available to enemies.

Stats are at parity with the player's same-class capital (no atk/def scale-down). Asymmetry comes from later mechanics (captain perks, escort composition), not from baseline stat tiers.

**Frigate — Phantom Veil** (passive, hull-triggered, once per life). The first time an enemy frigate's hull crosses below `PHANTOM_VEIL_THRESHOLD = 0.40`, it cloaks for `PHANTOM_VEIL_DURATION = 5.0 s` and gains `PHANTOM_VEIL_SPEED_MUL = 1.4` for the duration. Reuses the existing cloak machinery (`cloak_until` / `cloak_decloak_until` / `speed_mul`), so every cloak gate already in the codebase lights up uniformly: fog of war drops the frigate from `_visible_enemy_ids`, friendly target acquisition (incl. NPC capital allies who normally bypass fog) skips it, in-flight missiles drop their lock and lose their proximity hit. Firing exposes the frigate for `CLOAK_DECLOAK_DURATION = 1.0 s` (decloak-on-fire stamp), then it re-cloaks for the rest of the duration. One use per life — `phantom_veil_used` latches `true` at first trigger; the frigate cannot veil again. Strategic implication: a frigate dropping below 40% hull becomes a momentary ghost — focus-fire to finish it before the threshold or expect a fast counter-punch from a flank as it breaks contact and reorients.

**Fleet Carrier — Standoff Drift** (passive, threat-reactive). The Fleet Carrier (`unit_type == "carrier"`, the briefing's named target) moves now — `ENEMY_STATS["carrier"]` is `speed = 14, accel = 8`. While any team-0 unit sits inside `CARRIER_DRIFT_TRIGGER_RANGE = 1900 px`, `CarrierAuto.carrier_standoff_drift` orients fore toward the hull-weighted centroid of the player cluster and reverses thrust directly away from it (full speed inside `CARRIER_DRIFT_MIN_DIST = 1500 px`, half speed outside). Keeps the strongest forward gun arc on the threat axis and rotates the diagonal blind spots off it, so a wing that wants to flank has to chase the centroid and circle around. Out of trigger range the carrier falls back to the standard `EnemyAI.capital_ai_step` patrol. The Support Carrier (`unit_type == "support_carrier"`) does **not** drift — it stays a 17.6 px/s harasser on its existing patrol. Drift state is mission-only; not persisted.

**Fleet Carrier — Alpha Strike Launch** (passive, one-shot). The first time `EnemyAI.tick_enemy_hangar` trips its launch trigger on a Fleet Carrier, every ready wing in the hangar is launched in the same frame and `EnemyAI.launch_enemy_alpha_strike` stamps a shared anchor (player carrier preferred; closest team-0 unit if the carrier is gone) onto every Bomber and Heavy Fighter craft (`strike_target_id` and `target_id` both set so the override skips the standard detect-range gate in `EnemyAI.pick_enemy_wing_target`). Fighters launch alongside but keep flexible target picks (escort role). After the alpha, `parent.first_wave_fired` latches and subsequent launches drip out at `ENEMY_LAUNCH_INTERVAL = 3.0 s`. Gated to `unit_type == "carrier"` only — Support Carriers can't credibly alpha-strike with a 2F/1HF hangar and stay on the trickle. Latch is mission-only; not persisted.

### Player Carrier (Auto Behaviors)

The player carrier moves only on player waypoints, but two passive auto-behaviors fire from `CarrierAuto.move_carrier` (`scripts/sim/CarrierAuto.gd`, reached through the view's `_move_carrier` forwarder) every frame. Both are mission-only and class-agnostic (Escort / Fleet / Supercarrier all share the same triggers).

**Auto-Broadside posture** (`CarrierAuto.try_carrier_broadside`). When the carrier has no waypoint and `CarrierAuto.carrier_broadside_threat` finds a heavy enemy capital inside `BROADSIDE_TRIGGER_RANGE = 720 px` (visible via fog), the carrier rotates to put the threat on the *closer* beam — port (`-π/2`) or starboard (`+π/2`) — and stamps `broadside_until = _mission_time + BROADSIDE_RENEW_TTL (0.5 s)`, renewed each tick the threat persists. While `broadside_until > _mission_time` and the firing weapon is a beam slot (`CarrierAuto.is_broadside_slot`, `arc_center` within ~3° of ±π/2), the cannon's range is multiplied by `BROADSIDE_RANGE_MUL = 1.2`, cooldown by `BROADSIDE_CD_MUL = 0.7`, damage by `BROADSIDE_DAMAGE_MUL = 1.3`. Issuing a new waypoint, the threat dying, leaving arc, or going out of range cancels the posture (the renewal lapses). Threat priority weights heaviest-first (carrier > support_carrier > cruiser > destroyer > frigate), tied closest-first. Fore/aft slots are not buffed — only the two beam slots.

**Auto-PD-Curtain** (`CarrierAuto.try_carrier_pd_curtain`). One charge per mission (`pd_bubble_charges = 1` set in `_spawn_carrier`). Each frame `CarrierAuto.move_carrier` scans `_projectiles` for enemy missiles and torpedoes targeting the carrier within `PD_BUBBLE_TRIGGER_RANGE = 800 px`. If the count of inbound missiles ≥ `PD_BUBBLE_TRIGGER_MISSILES (4)` or torpedoes ≥ `PD_BUBBLE_TRIGGER_TORPS (1)`, a charge is consumed and `pd_bubble_until = _mission_time + PD_BUBBLE_DURATION (5 s)` is stamped. While the bubble is up, `Projectiles.advance_projectiles` evaluates every enemy missile/torpedo at the top of its tick: if the projectile sits inside `PD_BUBBLE_RADIUS = 600 px` of the carrier, it rolls `PD_BUBBLE_INTERCEPT_PCT = 0.6` to be neutralised that tick. Per-tick rolls compound — at 60 fps a projectile lingering inside the bubble has effectively no chance of completing its run. Notification chip reads `PD CURTAIN ENGAGED` on activation. Charge does not persist across save/load (mission-only).

### Enemy Carrier-Launched Wings

Carrier-class hulls (`carrier`, `support_carrier`) ship into a mission with a fixed hangar of small craft. Each wing spawns as 5 independent TUnits sharing one negative `wing_idx` (the counter `_enemy_next_wing_idx` starts at -2 and decrements per wing — keeping enemy wings out of `_finish`'s `wing_idx >= 0` filter while still letting `_wing_craft(idx, team)` group them). All craft set `team = 1`, `is_wing = true`, and `parent_id` to the parent carrier; they share player airframes (same `WING_STATS`, `WEAPONS_TABLE`, `WING_ORDNANCE`). At spawn `_new_enemy_wing` knocks attack and defense down by `ENEMY_WING_ATK_MUL = 0.85` and `ENEMY_WING_DEF_MUL = 0.95` and divides per-craft `attack_power` by `max_craft` so the 5-craft split mirrors the player and a parity wing plus a perked pilot consistently wins out.

**Composition** — bay-respecting, anchored on a 2:1:1 (Fighter : Heavy Fighter : Bomber) ratio. Bay weights: Fighter = 1, Heavy Fighter = 2, Bomber = 2.

| Parent class    | Bays | Composition (F / HF / B) | Bay total |
|-----------------|------|--------------------------|-----------|
| Carrier         | 6    | 2 / 1 / 1                | 6 |
| Support Carrier | 4    | 2 / 1 / 0                | 4 |

Roster lives in `ENEMY_HANGAR_COMPOSITION` (`TacticalView.gd`); populated in `_spawn_enemy_hangar(parent)` whenever `_new_enemy()` mints a carrier-class hull.

**Launch cadence** — `EnemyAI.tick_enemy_hangar(parent, delta)` runs each frame from `_move_enemy`. Once any team-0 unit is within `ENEMY_LAUNCH_TRIGGER_RANGE = 1500 px` of the parent, the parent launches one ready wing every `ENEMY_LAUNCH_INTERVAL = 3.0 s`. Wings start docked with a `0.4 s × slot_index` stagger so the first wave drips out instead of arriving in one burst.

**AI** — `EnemyAI.move_enemy_wing(wing, delta)` runs a small state machine on `ai_state`: `patrol` (loiter ~280 px around parent) → engage when a target lands inside `detect_range` → `rtb` when hull ≤ `ENEMY_WING_RTB_HULL = 0.30` or every weapon is dry → dock at parent for the same `REARM_TIME + REPAIR_TIME_SCALE * damage` interval as the player. Bombers prefer capital-class friendlies (player carrier, NPC capitals); fighters and heavy fighters prefer player wings, falling through to capitals.

**Pilot perks** — enemy launched wings carry tier-scaled perks driven by `WarStateManager.supply_tier` (the *player's* logistical strength, 1–4). The scaling is inverted: a winning player faces conscripts, a losing player faces seasoned veterans. Perks are rolled once per wing on a primed dummy `TUnit` template via `UnitFactory.apply_enemy_wing_perks`, then the perk flags are copied to every craft of the wing so combat hooks treat enemy and player wings uniformly. (`turn_fighter` re-applies its `turn_rate *= 1.25` on each craft because each craft seeds its own turn rate from `WING_STATS`.)

| `supply_tier` | Enemy wing perks |
|---|---|
| 4 (player winning) | none (stock) |
| 3 | 30% chance of 1 perk |
| 2 | 1 perk (guaranteed) |
| 1 (player losing) | 1 perk + 50% chance of a 2nd |

**Eligible perks** — passive combat hooks only: `ACE_PILOT`, `DEAD_EYE`, `TURN_FIGHTER`, `HUNTER`, `VETERAN`. `IRON_GUT` is excluded (per-wing once-per-mission survivability — not meaningful for enemy wings).

**Airframe filtering** — `HUNTER` is only added to the pool for `BOMBER` / `HEAVY_FIGHTER` (the wings that actually engage capitals). `DEAD_EYE` is skipped on `BOMBER` (no missile rack). The rest apply to any small craft. Sampling is without replacement from the airframe-eligible pool.

**Parent death** — wings still docked when their parent dies burn with it (`TacticalView._on_unit_killed`, the death callback `CombatResolution.apply_damage` hands off to, zeroes their hull and spawns explosions). Airborne wings with `parent_id == <dead carrier>` flip feral: they keep their target preferences and fight to the death (no RTB, no refit option).

**Rendering** — enemy small craft fly the same silhouettes as player wings; `TacticalView._draw_unit_shape` routes any `team == 1 and is_wing` unit through `ShipVisuals.draw_ship(self, unit.faction, unit.unit_type, 1, sp, unit.facing, col, ...)` — the same hull key player wings use, drawn in the danger-red palette. An airframe with no sprite falls back to `BlipVisuals.blip_wing`; no enemy-only draw path exists either way.

**Strategic feedback** — small-craft kills are mission-local: they do **not** appear in `_ENEMY_TYPE_TO_CLASS` and never decrement the sector's `enemy_fleet`. Only carrier-class (and `is_npc_capital`) kills feed the war state — and they now **stream continuously during the engagement** rather than being applied as a single batch at mission end. On each confirmed capital death the view's `_on_unit_killed` callback — where `CombatResolution.apply_damage` hands the death off — appends the one-class delta to `_pending_war_kills` (enemy) / `_pending_war_losses` (NPC ally); `_flush_pending_kills()` (a ~2 s timer, plus on jump) applies the pending deltas to the **current** sector via `WarStateManager.apply_mission_kills` / `apply_friendly_losses`. Whether a flush also flips the occupied sector mid-fight is **per-mission** (`eval_flip` arg, `TacticalView._flip_suppressed_for_mission()`): SWEEP / INTERCEPT / ambient flip live (the fleet thins in real time and can flip underfoot — surfaced as a `(COMBAT)` war-tick chip); DEFEND / RELIEVE / BATTLE / STRIKE / CARRIER_STRIKE record the roster change but defer the flip to resolution (`_settle_occupied_flip` → `evaluate_flip_now`) so the debrief banner and persisted control always agree. The war sim's `_is_exempt` keeps the global production / flip-away pass off the active sector regardless. Escaped primaries (CARRIER_STRIKE / STRIKE jump-outs) are erased, not killed, so they are never streamed; a double-count guard keeps already-streamed kills from being re-applied at mission resolution.
