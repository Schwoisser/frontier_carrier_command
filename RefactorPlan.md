# Refactor Plan

Consolidated from a four-way read-only audit (2026-12-11): `TacticalView.gd` sim half,
`TacticalView.gd` render half, the other large files, and a codebase-wide
hygiene/determinism sweep. Full reports are in the session scratchpad; everything
load-bearing is reproduced here.

Baseline at the time of the audit: 101 `.gd` files, ~51k lines, **all suites green**
via `tests/run_tests.sh`.

**Ordering principle:** bugs before cleanup, cleanup before moves, and inside the moves
cheap-and-safe before expensive. Every phase is independently shippable — stop anywhere.

---

## Phase 0 — Make the refactor verifiable (blocks Phase 4 entirely)

> **Status: DONE, 2026-12-12.** All four items landed; suite green (45 suites).
> The golden baseline is recorded at `tests/fixtures/determinism_golden.json`
> (3 scenarios x 28 checkpoints) and **verified to catch a 0.001 % change to
> `DAMAGE_SCALE`**, reporting the first diverging scenario and tick. Phase 4 is
> unblocked.
>
> Re-record only with `FCC_RECORD_GOLDEN=overwrite` plus `FCC_RECORD_REASON`;
> plain `=1` refuses when a fixture exists. **A red golden check means the sim
> changed — re-recording to make it green destroys the test.**
>
> What the work turned up, beyond the items themselves:
> - The old determinism scenario **inherited ambient state** (`NetManager.match_seed`
>   feeds `_sector_seed()`; `GameManager.players` decides which spawn path
>   `_spawn_all` takes, and so the unit ids). Neither is reset by `new_campaign`,
>   and four earlier suites write both — the scenario was a function of suite
>   order. Now pinned and restored explicitly.
> - The mirror drift was far worse than the audit measured, and not confined to
>   `TestFogOfWar`: `MISSILE_TTL` 1.8 vs a live 5.4, `WING_ORDNANCE` wrong in 6 of
>   10 rows, `WING_STATS` mirrored with 6 columns against a live 7, `ENEMY_STATS`
>   missing `support_carrier` entirely. Several assertions were *inverted*, not
>   just stale — the fog suite asserted the primary target is revealed for free,
>   which the real code explicitly removed; `_roll_damage` was mirrored as
>   `attack - defense` when defense is evasion and never subtracts.
> - `compute_state_hash` was missing `_mission_time`, which resets to 0 on sector
>   arrival (`:5164`) and so is NOT derivable from `_sim_tick` — two clients could
>   share a tick count and disagree about every `*_until > _mission_time` gate.
> - `stance_cursor` is per-client state living on `TUnit`, a sim object. Folding
>   it would have manufactured desyncs (it is advanced directly in `_input`,
>   outside the command it submits). Correct today; unmarked as local.


Without these, a sim extraction cannot be proven behaviour-preserving.

| # | Item | Why it blocks |
|---|---|---|
| 0.1 | **Golden-hash mode for `TestDeterminism`.** Add a `--record` path that dumps `compute_state_hash()` per tick for N seeds to a fixture, plus an assert path that compares. | `TestDeterminism` today replays the *same code* twice and compares. It proves non-determinism is absent; it cannot see an extraction that changes results *identically in both runs*. Every move in Phase 4 is otherwise unverified. |
| 0.2 | **Make `TestFogOfWar` call the real `_update_visibility`,** and stop retyping constants. Same for `TestNewFeatures.gd:175`. | Both reimplement a *mirror* of the logic over Dictionary fakes and test the mirror. The mirror has drifted twice over: it still auto-reveals `primary_id`, which the real code explicitly removed (`TacticalView.gd:2014-2016`), **and its world is 2.8× too small** — `WORLD_W` 7000 vs 19800, `WORLD_H` 5000 vs 14140, cruiser detect 320 vs 500, destroyer 420 vs 500, frigate 460 vs 620, `WING_DETECT` 500 flat vs 1000/800/500. A detection regression — the one thing this suite exists to catch — cannot fail it. Fix the pattern, not just the numbers: `const TV = preload("res://scripts/ui/TacticalView.gd")` and index `TV.ENEMY_STATS` / `TV.WING_STATS` directly; mounting the node is not required to read its constants. Same exposure, still in sync today: `TestRearm.gd:27`, `TestWeapons.gd:56`, `TestPhysics.gd:51`. Blocks ★7. |
| 0.3 | **Widen `compute_state_hash` (R4).** Fold `u.docked`, `u.order`, `u.target_id` and a quantized ammo/cooldown summary into `TacticalView.gd:12926-12969`. | A desync in cooldowns/ammo/docking is invisible until it propagates into position or hull — hundreds of ticks later, where the mismatch no longer points at the cause. Cheap integers; makes `mp_match_test.sh` fail at the tick the divergence happens. |
| 0.4 | **Static-draw smoke test.** Call every extracted static draw entry once on a scratch canvas. | What makes the render moves (P1/P3/P5) safe — those functions have zero coverage today. |

---

## Phase 1 — Bugs (independent of the refactor; land these first)

> **Status: DONE, 2026-12-11.** All 14 items below are fixed and the full suite is green
> (`tests/run_tests.sh`, 44 suites). New coverage landed with them: `TestMultiplayerSim`
> (draw/sim boundary + registry order), `TestMissionGenerator` (gate variance, side-correct
> recon, posture per campaign), `TestWeapons` (slot-label table shape, per-faction labels),
> `TestDebriefScreen` (tag is faction-independent), `TestAbstractCombat` (fields read, not
> defaulted), `TestSectorSimDriver` (step order independent of insertion order).
>
> **One assertion was re-tuned, deliberately:** `TestFactionLitany`'s "the Litany brawl does
> damage" had a `> 0.5` aggregate-hull floor tuned to the old ambient-garrison RNG stream.
> Fixing item 13 moved that stream, and the Litany-vs-Litany pairing — the one where *both*
> sides mount shields — now draws fewer torpedo hulls (plasma torps 37 → 28, capital shots
> 284 → 256) and loses 0.32 hull across the same 64 units while ~1300 bolts still fly.
> Measured both ways before touching it; no mechanical regression. The assertion now requires
> hull loss **and** that shots arrived, which is a stronger causal claim than the magnitude
> number; the other five pairings keep the `> 0.5` floor.


Ranked by severity. None of these are refactor steps — they are defects the audit found.

### 1.1 Gameplay-visible, confirmed

1. **ESCORT and RECON missions are a campaign-wide coin flip, not a per-mission roll.**
   `MissionGenerator.gd:166-167` and `:178-179` construct an RNG seeded from
   `hash([campaign_seed, "ESCORT_PICK"])` on *every* call and read it once — the seed never
   varies, so the gate returns the same float all campaign. Either every mission set tries
   ESCORT_RESUPPLY or none ever does. Fold a varying synchronized value into the key
   (`WarStateManager.war_tick_count`, `ctx.side`), or use `SimRand.chance(...)` like the rest
   of the sim. *Not a desync — every client computes the same wrong answer — but it silently
   removes 2 of the 12 mission types from half of all campaigns.*
2. **Fallback recon snapshots the wrong side's fleet.** `MissionGenerator._build_recon_for:888`
   hard-codes `s.enemy_fleet` where every other builder uses `_foe_fleet(s, ctx)`. One line.
   No test covers it; add the enemy-side case.
3. **Small-craft armories render `"Slot N"` placeholders.** `LoadoutScreen.ARMORY_HP_LABELS` is
   out of sync with `Weapons.WING_SLOT_CLASS` (SCOUT 2/3, FIGHTER 2/5, HEAVY_FIGHTER 4/10,
   BOMBER 3/10, GUNSHIP 4/6), and `docs/wings-overview.md` promises otherwise. It is also keyed
   by role while slot lists come per-faction from `FactionHulls.slot_classes` — structurally
   the wrong home. Add `WING_SLOT_LABEL` to `Weapons.gd` parallel to `WING_SLOT_CLASS`, delete
   the UI copy, add a table-shape test.
4. **Three of the four factions show every wing as `W` in the debrief.**
   `TacticalView.gd:10868` puts `wd.type_label()` — the *faction hull name* ("Claw",
   "Lancet", "Acolyte") — into the debrief payload as `"wing_type"`, and
   `DebriefScreen._wing_tag_letter:443` matches it against role-ish strings
   ("SCOUT", "FIGHTER", …), falling through to `"W"`. It only ever matched Federation
   names, so Cave Cats, Lyceum and Litany tag every wing `W1 W2 W3`, as does Federation
   RECON ("Stealth Fighter"). The `wr.get("tag", …)` default is not a fallback — no
   producer sets `"tag"`, so the broken branch always runs. Almost certainly regressed
   when factions landed. **Second defect in the same pair:** even for the Federation the
   debrief letters disagree with combat — `_bay_code:3757` groups (BOMBER/GUNSHIP→`C`)
   while `_wing_tag_letter` is per-type (BOMBER→`D`), so a bomber is `C3` in the hangar
   panel and `D4` in the debrief. Fix: one `TAG_LETTER` table on `WingData`, keyed on the
   `WingType` **enum** rather than any string, with `_bay_code` calling through; update
   `TestDebriefScreen.gd:110`, which hand-mirrors the broken table.
5. **A PvP player on team 1 sees an empty hangar.** `TacticalView.gd:3596`, `:3700`, `:3720`,
   `:3819/3821/3823` hard-code team `0` into `_wing_index`-keyed lookups — `0/N` craft, 0 hull,
   a docked wing that never reads READY. This is exactly the class `TestMultiplayerSim.gd`
   exists for, and it misses it. ~5 lines + a guard test.

### 1.2 Draw paths mutating sim state (desyncs waiting for the next feature)

These share one shape: a render function writes state the sim reads, and hidden instances
(`visible = false`) never run the draw pass — so the write is peer-dependent by construction.

6. **`_draw_hangar_panel:3596` promotes `craft_idx`.** It calls `_wing_leader`, which writes
   `leader.craft_idx = 0` (`:14460`). `craft_idx` selects the wing state machine → positions →
   `compute_state_hash`. Needs a non-promoting `_wing_leader_peek` for render callers (~10 lines).
7. **`_draw_mp_player_row:3402` mints commander registry entries.** `GameManager.player(pid)`
   (`GameManager.gd:140-145`) lazily inserts a fresh `PlayerState`, and the caller iterates
   `for side in [_local_team, 1 - _local_team]` — **local-team-first order, different per client
   by construction**. That registry's insertion order is a sim input (see 1.3 #8).
   `TestCampaignCommands.gd:400` already asserts "no registry entry minted" for an unknown peer;
   the render path violates it. Add `GameManager.player_or_null(pid)` and use it from render/HUD.
   Audit the other `GameManager.player(pid)` call sites while there (`TacticalView.gd:5918`).

### 1.3 Latent determinism hazards (safe today by accident)

8. **Commander spawn order is Dictionary-insertion order, never sorted.**
   `GameManager.commanders_in_sector:214-220` → `StrategicConductor._spec_for:176-215` →
   `TacticalView._spawn_battle_fleets:6169-6190`, which mints carriers in that order, so the
   order decides **unit id assignment**; `_peer_wing_offset:5920` then derives wing strides from
   it. This is the hazard `TacticalView.gd:4889-4895` documents verbatim. Every other
   order-sensitive site in the codebase sorts explicitly (`_instance_human_ids:5825`,
   `_designating_human_ids:5896`, `_sorted_bots`, both hash functions) — `_spec_for` is the one
   hole. Fix once in `commanders_in_sector` by sorting on `commander_id`.
9. **`_spawn_carrier:5942` writes `u.team = _local_team`** — a sim-state write derived from a
   render-only value, against the rule in CLAUDE.md. Safe only because `_resolve_local_team()`
   always returns 0 on the one path that reaches it. Make it explicit (`u.team = 0`, or derive
   from the commander record like `_spawn_battle_commander` does) + a `TestMultiplayerSim` assert.
10. **`SectorSimDriver._sector_order_lt:362-367` tie-breaks on `_instances.find()`** — and
   `_instances` starts with the *local* commander's sector. Ties don't fire in steady state, but
   `process_transitions()` / in-place `_load_sector` make a transient duplicate reachable, and
   `sort_custom` is an unstable introsort. Give each instance a monotonic `instance_id` at
   creation and compare that.
11. **`AbstractCombat.gd:207-208,220,261` reads commander fields with no default.**
    `Object.get()` returns `null`; `int(null)` is 0 — a drifted field resolves a bot's carrier to
    **class 0 at 0% hull** and loses the battle silently, and `resolve()` writes straight into
    `WarStateManager.apply_kills`. Type the parameter `ps: PlayerState`. Related: the
    `var wings: Array = ps.get("wings")` / `if wings != null` guard at `:220-221` is dead code —
    the annotation throws on assignment before the guard runs.

### 1.4 Variety defects (same root cause, one fix)

12. **STRIKE posture is identical in every campaign ever played.**
    `MissionGenerator.gd:478` seeds `hash(best_idx)` with no `campaign_seed` — sector 7 is
    REPAIRING in every campaign. Contrast `TacticalView._sector_seed():13529-13538`, which folds
    it in and documents exactly this reasoning. Fix: `hash([campaign_seed, best_idx])`.
13. **Eight sector-spawn RNGs are still on the pre-`_sector_seed()` key** — `:5028`, `:6575`,
    `:13668`, `:14730`, `:14834`, `:15076`, `:15292`, `:15299`, `:15499`, `:15658`. Seven other
    builders already migrated. The STRIKE fleet layout, SWEEP ambush, DEFEND waves and starfield
    in sector N are byte-identical in every campaign; `:15292`/`:15299` even reuse the same magic
    literal `11` as `_spawn_defend`, correlating two missions' streams. Fix with
    `SimRand.mix([_sector_seed(), <distinct salt>])` (11-16 taken, use 17+) — which also deletes
    nine undocumented `if _mission else <int>` magic numbers.
14. **`_load_sector:5089/:5153` force-clears `_paused`** — a manually paused player who travels
    is silently unpaused. Save/restore instead.

---

## Phase 2 — Mechanical cleanup (near-zero risk)

> **Status: DONE, 2026-12-12** (`206c5ec`). Net −278 lines across 32 files, suite
> green, and the golden determinism baseline UNCHANGED — which was the real test,
> since several deletions were dead stores on sim paths (`_resupply_lost` inside
> `_check_mission`, two in spawn functions). A dead store that was not actually
> dead would have moved a hash.
>
> Corrections to this phase's own list, found by verifying rather than trusting it:
> the "27 dead functions" count was inflated (`sector_summary` was only
> *transitively* dead), it missed `replenish_wings_only` (dead only once
> `replenish_at_base` went), and the `docs/strategic-layer.md` doc-drift bullet was
> simply false — struck below.
>
> Two items were decisions rather than deletions: `PilotData.missions_flown` was
> dropped rather than wired (its only wiring point is called from both the debrief
> AND the per-sector-jump settle, so a one-liner would count every hop as a sortie),
> and the three write-only `MissionData` fields were KEPT and given a reader —
> deleting them was the more invasive option, and `LoadoutScreen._mission_tip` now
> reads them instead of its own hand-written table, taking mission-note coverage
> from 7 of 12 types to all 12.


- **Delete proven-dead code — 27 functions, verified repo-wide** (every `.gd`/`.tscn`/`.md`/
  `.sh`/`.py`/`.json`/`.uid`, both raw and comment-stripped). `TacticalView`:
  `_selected_wing_leader`, `_reset_carrier_for_arrival` (superseded by
  `_reset_commander_for_arrival`), `_orbit_target`, `_best_cannon_range`,
  `_find_targets_in_range`, `_nearest_enemy_in_range`. `GameManager`: `replenish_at_base`,
  `unlock_variant`, `available_wings`, `print_roster`, `_new_captain`. `MissionGenerator`:
  `control_for_side01`, `generate_mission_set`. `WarStateManager`: `print_war_map`,
  `sector_summary`. `PilotData`: `begin_mission`, `role_label`, `summary`. `MissionData`:
  `print_brief`, `_fleet_string`. `SpaceBackdrop`: `region_name`, `current_region`.
  `NetManager.ai_team`, `PilotPortrait.status_color`, both `_draw_kv_band` wrappers,
  `MpMatchTest._finalize`. Plus the always-true `fully_visible` branch
  (`LoadoutScreen:964/1019`), dead consts (`Weapons.TORPEDO_HIT_R`,
  `TacticalBotController._SALT_BOT` and its dead `SimRand` preload,
  `TacticalView.DRYDOCK_TARGETS`, `DebriefScreen`'s five `C_BUY_*`), two signals emitted with
  zero connections (`WarStateManager.supply_tier_changed`, `war_tick_completed`), and ten
  write-only member vars.
  ⚠ `_notification` and `_exit_tree` look unreferenced but are engine callbacks. ⚠ A plain grep
  also calls the `_blip_*` / `_svg_*` helpers dead — they are reached dynamically via
  `ShipVisuals.gd:369 canvas.call("_draw_federation_ship", …)`. Do not delete on grep evidence.
- **Four dead symbols that actively mislead — fix these for the comment, not the bytes.**
  - `scenes/BriefingScreen.tscn` — the only whole dead file in the repo, and it `ext_resource`s
    `scripts/ui/BriefingScreen.gd`, which was deleted in the dead-flow cleanup. Godot carries a
    permanently broken resource.
  - `PlayerState.gd:72-76` `jump_channel_remaining` / `jump_dest` / `jump_cooldown` — written
    only in `reset_defaults()`, read nowhere, and their comment claims they are **"included in
    the lockstep state hash"**. They are not; the live fields are on `TUnit`. The comment invites
    the next contributor to create unhashed sim state that `TestDeterminism` cannot see.
  - `GameManager.replenish_at_base()` — dead, and it sets `carrier_hull_pct = 1.0`, which
    contradicts the documented drydock-only repair rule its own comment cites. Reviving it hands
    out free hull and bypasses the war-tick cost.
  - `TacticalView._selected_wing_leader()` — dead, assigns `_selected_id` (a sim-forbidden var),
    and two live comments (`:6463`, `:14487`) describe order routing as going *through* it.
- **`PilotData.missions_flown` can never increment** — its only writer `begin_mission()` has zero
  call sites, yet the field is serialized, round-trip-tested green, and printed by `summary()`.
  Either wire it into mission start or drop it and its save keys.
- **Abandoned top-level files:** `Plan.md` (207 B, referenced by nothing, overlaps `TODO.md`) and
  `unit_improvements.md` (28 KB design proposal; most identifiers in it grep to zero). `PerfPlan.md`
  is self-referenced + used by `tests/perf/` — keep, but it too describes unimplemented work in the
  imperative.
- **Decide the three write-only `MissionData` fields.** `print_brief` being dead makes
  `recommended_wings`, `secondary_objective` and `generated_reason` write-only — ~35 lines across
  11 `MissionGenerator` builders fill fields nothing reads (`BriefingScreen` was their reader).
  Either surface them in `StrategicOverlay`'s mission card — they would make `_mission_tip`
  redundant — or delete them with the builders' assignments.
- **Doc drift (9+ items).** CLAUDE.md: `SectorMapGenerator` is listed as an autoload and is not
  one; `StrategicConductor` is a real autoload the table omits (and it owns the strategic round);
  `State` is `{MENU, TACTICAL, LOBBY, MATCH_SETUP}`, not the three documented; `MatchSetup.tscn`
  is missing from the Scene/Script Map; war ticks no longer fire 1-per-jump
  (`tick_war_for_jump` explicitly doesn't tick — the name is now a lie).
  `docs/strategic-layer.md`: `SAVE_VERSION` is **12**, not 10; shop purchases do not autosave (no
  `save_game()` call exists in `CampaignCommands`); `perk_iron_gut_used` is actually `mission_iron_gut_used`; AI state
  `engage_id` does not exist; the outcome tier is not "stamped in `_finish`" (that function was
  decomposed into three).
  More, each verified absent from `scripts/`: `docs/mission-types.md:5,61` leads with
  `generate_mission_set(count=3)`, which has zero call sites (the live path is
  `StrategicOverlay._regenerate_candidates` → `CampaignCommands.mission_candidates` →
  `generate_mission_set_for`); `docs/combat.md:171` describes an `_engage_pursuit` that holds a
  ring via the now-dead `_orbit_target` (the live one is three lines with no ring);
  `docs/tactical-ui.md:112` credits the dead `TacticalView.DRYDOCK_TARGETS` (the overlay has its
  own `TARGETS`); `docs/tactical-ui.md:185` names a `_general_notification` that is really
  `_notif()`; `docs/war-simulation.md:51` names a `_FRIENDLY_TYPE_TO_CLASS` that does not exist
  (`_ENEMY_TYPE_TO_CLASS` is deliberately used for both sides); `docs/war-simulation.md:61`
  documents a periodic war tick that is a **persisted no-op** — `periodic_tick_enabled` /
  `_interval` are read nowhere and `_elapsed` is only reset and saved, so the save format carries
  a field nothing produces; `docs/wings-overview.md:9` names a `waypoint_pos` field and a
  `_promote_wing_leader` function, neither of which exists; `docs/tactical-ui.md:80` and
  `specs/multiplayer-plan.md:97` say `CMD_CARRIER_JUMP` (no `CMD_` prefix exists anywhere);
  `TODO.md:175` misspells a test name. **`Frontier Carrier Command Sprites.html` is not in the
  repo at all**, yet `CLAUDE.md:19`, `docs/rendering.md:7`, `PilotPortrait.gd:4` and
  `MissionBadge.gd:4` cite it as a source of truth.
- **Style sweeps.** `const SUPPORTED_VERSIONS` replacing SaveManager's `ver != 1 and ver != 2 …`
  chain. 14 `emit_signal("name", …)` sites → `.emit()` (`WarStateManager` 5, `StrategicOverlay` 4,
  `DrydockOverlay` 3, `WarMapDisplay` 2). 8 unguarded `get_node("/root/Main")` calls → one
  null-guarded helper mirroring `NetManager.gd:601`. Two shadowed globals in test tooling
  (`MpPerfBench.gd:83` `CommandData`, `FactionDuel.gd:41` `Factions` → `*Script` suffix).
- **Decide the `class_name` convention.** `docs/conventions.md` presents "prefer
  `const X = preload(…)`" as a rule, but ~40 files reference `MissionData`, `WingData`,
  `SectorData`, `PilotData`, `PlayerState` … by bare global name. The genuinely recent additions
  (`Factions`, `SectorSimDriver`) *do* follow it. Either scope the rule to new classes in the doc,
  or stop presenting it as a rule. No code change either way.

---

## Phase 3 — Shared-helper consolidation (low risk, ~300 duplicated lines)

> **Status: DONE, 2026-12-12** (`b058792`, `7eeb5f4`). Both waves landed, 47 suites
> green, golden baseline unchanged. Ten UI files stopped retyping the palette;
> seven BFS copies became one; two real rendering defects fell out of the
> migration (MainMenu's unclamped dashed ring, LoadoutScreen's double-painted
> pill). `TacticalView` is migrated for `C_DIM` only — Phase 4 owns the rest of
> that file.
>
> **Wave 1 detail.** `scripts/data/SectorGraph.gd` (SEVEN BFS copies, not
> six — the plan missed both `SectorMapGenerator` ones and `TacticalView`'s),
> `GameManager.commander_views()`, and `migration_size_label` moved out of the sim
> autoload. `scripts/render/TacticalPalette.gd` + the `UIChrome` chrome helpers are
> **built but not yet migrated into** — wave 2 is the call-site sweep.
>
> **Owner decisions, 2026-12-12 — these unblock wave 2:**
> - **Palette: unify all three drifted tokens.** `C_DIM` → the 8-file menu value
>   `(0.35,0.52,0.43)`; `C_DANGER` → the 7-file `(0.92,0.22,0.22)`; `C_SELECT` →
>   TacticalView's `(1.00,1.00,0.50)`. Deltas are sub-perceptual, nothing documents
>   the outliers, and they are the two oldest files.
>   **Not drift, keep separate:** the war map deliberately uses the HUD semantic trio
>   for sector control (`C_FRIENDLY`/`C_CONTESTED`/`C_ENEMY` are byte-identical to
>   `C_ACCENT`/`C_WARN`/`C_DANGER`, all three, and `StrategicOverlay._control_color`
>   returns that trio literally). Strategic screens keep the semantic trio; tactical
>   screens keep the deeper blip trio. Exception: DebriefScreen's contested yellow is
>   a fourth value existing nowhere else → point it at `C_WARN`.
> - **`_pct_col`: the inclusive form, `>= 0.60` / `>= 0.30`, everywhere.** A value
>   sitting exactly on the healthy threshold reads healthy. This CHANGES the tactical
>   top bar and the strategic overlay at exactly 60 % and 30 % hull; the drydock
>   overlay and debrief already behave this way. `LoadoutScreen._craft_col` keeps its
>   own 0.66/0.33 ladder — a different scale over craft counts, deliberately not folded in.
> - **`UIChrome.draw_button` cannot serve any real button yet** (found migrating the
>   overlays, 2026-12-12). Five button pairs across StrategicOverlay / DrydockOverlay /
>   DebriefScreen all failed to migrate, for three structural reasons: the 3 px left
>   stripe is hard-wired to the ACTIVE state (DESIGNATE draws it in all three states,
>   RESUME draws a 2 px stripe always); border width is hard-wired (1.0, or 1.5 for
>   ACTIVE) while live buttons use 1.4, 1.5-when-picked, and 1.5-for-both-idle-and-hover;
>   and the fills are the `C_BTN_*` ladder, not the `C_PANEL` ladder, with only
>   `hover_fill` overridable. Two live buttons also pulse their BORDER ALPHA off
>   `_pulse`, which the ladder has no concept of.
>   **Before Phase 4 step 15 peels TacticalView's HUD**, extend it with
>   `(stripe_w, stripe_states, border_width, idle_fill, idle_bdr, baseline_pad)` —
>   TacticalView's `_draw_button_state` / `_draw_button_disabled` pair needs exactly
>   that same set, so doing it once serves both.
> - **Zebra striping: raise the ODD rows** (LoadoutScreen's parity). Row 0 is the
>   first row and should sit on the base fill. `stripe_odd = false` reproduces
>   DebriefScreen exactly for any call site that wants it.


- **One palette, one chrome module.** The two audits proposed overlapping homes; reconciled:
  `scripts/render/TacticalPalette.gd` holds the colour tokens (`C_*` at `TacticalView.gd:59-91`,
  `MM_*` at `:1483-1486`), and `scripts/ui/UIChrome.gd` — which already exists with 4 helpers and
  has **already drifted** from TacticalView's palette — imports it and absorbs the chrome.
  TacticalView keeps `const C_X = Pal.C_X` aliases so ~900 references compile untouched.
  Then migrate, one helper per commit: header band (×6), dashed line (×3), pill (×3), button
  ladder (×4), corner reticles (×3), `_pct_col` (×3, **with different thresholds**),
  `_control_color` (×3), dashed ring (×2), zebra (×2, **odd vs even**). The two threshold
  conflicts must be resolved deliberately, not silently.
  Measured scope: the radar palette is copy-pasted into **12 files** and three constants have
  already drifted — `C_DIM` has three different values, `C_DANGER` two, `C_FRIENDLY` two. The
  four `_pct_col` copies disagree at exactly 0.60 and 0.30 hull, so the same hull shows a
  different colour on different screens. Sector-control → colour/label has eight copies across
  three palettes; the button recipe five implementations, all claiming to follow one spec; dashed
  line/ring six copies, **one with a real defect**; carrier-class labels four tables; `SIM_DT` is
  declared three times. Folding the palette into `UIChrome` also deletes a dozen now-unused
  per-file palette consts for free.
- **`scripts/data/SectorGraph.gd`** — **six** independent BFS implementations over
  `SectorData.adjacent_indices` (`MissionGenerator`, `StrategicOverlay`, `WarMapDisplay`,
  `BotCommander`, …) collapse to one. ⚠ Two of them use **incompatible unreachable sentinels**
  (`-1` vs `9999`), which sort in opposite directions — pick one deliberately and check every
  comparison at the call sites, because this is a behaviour change, not a pure move. Guarded by
  the existing `TestMissionGenerator._test_bfs_from_friendly` and `TestBotCommander`.
- **`GameManager.commander_views()`** — `_read_commanders`/`_cmd_field` are literally
  copy-pasted between `StrategicOverlay:485` and `WarMapDisplay:569` (~50 lines).
- **Move `migration_size_label` + its `size_label` stamp out of `WarStateManager`** into the
  overlay — a sim autoload currently returns UI strings and writes them into sim data.

---

## Phase 4 — Splitting `TacticalView.gd` (16,130 lines → **11,959** today)

> **Step 1 DONE, 2026-12-12** (`e769fc0`): `TUnit` → `scripts/sim/TUnit.gd`.
> **16,327 → 15,971.** Proven inert by extract → dedent → re-indent → diff
> (identical, zero lines), not by argument. Not one of the 477 call sites
> changed. `Array[TUnit]` with a const element type — the one thing that could
> not be proven mechanically — resolves fine, so later steps can rely on it.
> **Unblocks typed signatures for steps 2-16**, which was the whole point of
> going first.
>
> Follow-up now available: `FactionBase.gd:69-71` justifies the four faction
> handlers taking units untyped by "TUnit is an inner class … naming it here
> would be a cyclic preload". `TUnit.gd` preloads nothing, so that is obsolete
> and those handlers can be typed. Separate step.
>
> Before step 15 (the HUD peel), extend `UIChrome.draw_button` — see the note
> in Phase 3; five real buttons already failed to migrate against it, and
> TacticalView's `_draw_button_state` / `_draw_button_disabled` pair needs the
> same parameter set.


### Four facts that shape every step

1. **`TUnit` (lines 366-723) references zero view members in code** — every apparent reference is
   in a doc comment. But as an *inner* class it forces every extracted module to take untyped
   unit params, which kills the typed `for u: TUnit in …` loops in the perf-instrumented hot
   paths (commit `427b729` was explicitly a sim-perf pass). Extract it first.
2. **98 members are already public API** — `_units`, `_projectiles`, `_tracers`, `ENEMY_STATS`,
   `WING_STATS`, `ENGAGE_PROFILE`, … read by the four faction files, `TacticalBotController`,
   `SectorSimDriver` and ~25 tests. **State stays on the view**; modules take `view` untyped,
   the pattern `FactionBase.gd:69-71` already documents and justifies. Be honest about what this
   buys: it converts `_units` into `view._units`. It is a **file-size and readability win, not a
   decoupling win.** Consts that move need a one-line alias left behind.
3. **Every move is byte-exact or not at all.** No tidying in the same commit as a move. The
   specific tripwires: `_steer_toward`'s float-op order; `_update_visibility`'s `_units`
   insertion-order walk (its own comment at `:2165-2172` says the order is load-bearing for
   tie-breaks); `_new_enemy`'s shared seeded RNG threaded through a fixed spawn call sequence
   (reorder a spawn call and every later `patrol_angle` shifts); the `_wcand*` scratch-buffer
   reset discipline in `_update_weapons`; bucket-ring `dy/dx` order feeding `<` tie-breaks.
4. **Forwarders that must survive by name:** `_draw_federation_ship` (duck-called from
   `ShipVisuals.gd:369`, plus 4 test doubles), `_backdrop_view` (`TestSpaceBackdrop:130-162`
   asserts it is the only backdrop mention), `_hp_index` (`TestDeterminism` reaches it as
   `view._hp_index`), `_target_score` (passed to `TacticalBotController.decide()` as `score_fn`),
   and every faction-hook entry point (`_fire_weapon`, `_spawn_bolt`, `_spawn_projectile`,
   `_is_capital_target`, `_hardpoint_world`, `_roll_damage`).

### Cross-audit conflict to resolve before step 4

**`_svg_pt` / `_SVG_S` are not render-only.** `_hardpoint_world:9557` uses them for projectile
spawn positions, which are hashed. The render plan wants them in `BlipVisuals`; the sim plan
moves `_hardpoint_world` into `CombatResolution`. Resolution: **both keep reading them from
TacticalView** (or they move to a shared `scripts/render/SvgMap.gd` that both import) — never
duplicate the constant silently. Add a guard test asserting the two agree.

### Sequence

| Step | Module | ~Lines out | Shared vars | Notes |
|---|---|---|---|---|
| 1 | `sim/TUnit.gd` | 358 | **0** | Enabler, zero risk. `const TUnit = preload(...)` works as both constructor and type annotation — **not one call site changes**. |
| 2 | `render/TacticalPalette.gd` + aliases | 70 | — | Phase 3 item; unblocks every render move. |
| 3 | `_sim_step` inline-block cleanup | 268 → ~140 | — | **No new file.** `_sim_step` *is* the tick-order contract and should stay. ~120 of its lines are inlined bodies (ability decay, DEFEND wave timer, RECON scan loop, dock/repair/scramble loops) that belong in named private methods. Zero risk if block order is preserved. Do early — it makes the other seams visible. |
| 4 | `render/BlipVisuals.gd` | 581 | **1** (`_pulse`) | Best seam in the render half. Keep `_svg_pt`/`_SVG_S` per the conflict above; keep the `_draw_federation_ship` forwarder. |
| 5 | Delete unreachable blips | **DONE 2026-12-13: 401 lines, BlipVisuals 632 → 231** | — | Two corrections found by verifying: **`svg_dashed_edge` is NOT unreachable** — `svg_dashed_poly` calls it and `TacticalView` calls that live for the fog-of-war ghost bracket, so it and `CAP_FWD`/`CAP_PERP` survive; and the list below MISSED `blip_wing`'s FRIGATE/DESTROYER/CRUISER arms, which were equally dead and without which `cap_radius`/`CAP_SPRITE_SCALE` could not go. Kept deliberately: `blip_transport`, `blip_station`, `blip_wing` SHUTTLE + default (no art for any faction) and BOMBER/GUNSHIP/RECON (art exists only for the factions that roster them, so the arm is a real missing-art fallback). Governing rule, now in conventions.md: **delete an arm when its sprite lands, not in anticipation.** Original note: All four factions ship carrier/cruiser/destroyer/frigate/scout/fighter/heavy_fighter sprites, and `key_chain:77-88` routes the escort/super/support variants to them — so the six capital blips, `_blip_wing`'s SCOUT/FIGHTER/HEAVY_FIGHTER branches, `_cap_basis`, `_cap_radius`, `_CAP_SPRITE_SCALE` and `_svg_dashed_edge` are unreachable. **Still live:** `_blip_transport`, `_blip_station`, `_blip_wing` SHUTTLE + default — no sprite exists for those. Trim `docs/rendering.md` § SVG → World and `docs/conventions.md` § Capital Sprites to match. |
| 6 | `sim/UnitFactory.gd` | 361 | **3** | 16 of 19 functions touch zero view state — the best seam in the file. `ENEMY_STATS`/`WING_STATS` need aliases. ⚠ `_apply_enemy_wing_perks` / `_roll_tier_count` consume a caller-supplied RNG **in sequence** — draw count and order are sim state. Write a ~60-line characterisation test first (weapon counts, per-slot range/cd/damage, perk booleans per airframe per faction); there is none today. |
| 7 | `ui/HudChrome.gd` | 145 | 0 | Folds `UIChrome.gd` in (Phase 3). |
| 8 | `sim/WingCombat.gd` | 906 | 8 | **Two commits**: abilities (18 funcs, 623L) then steering (10 funcs, 283L), so a hash divergence localises. Steering is the float-integration core of the whole sim. `TestPhysics.gd` is the only real guard; `_engage_kite`, `_try_bombing_run`, `_try_hf_dive_strike` and all 18 ability functions have zero coverage. |
| 9 | `render/WorldFxVisuals.gd` + `render/StarfieldVisuals.gd` | 265 | few | Pure reads of `_hazards`/`_jump_fx`/`cam_*`. Static-func form for the starfield — a child node risks draw order. |
| 10 | `sim/CarrierAuto.gd` (+ `sim/InsysJump.gd` as a freebie) | 318 | 4 / **3** | ⚠ `_broadside_buff_active` is a leaf shared with step 12. ⚠ Standoff/threat memoise on `_mission_time` float TTLs — cache warm-up tick is sim-visible, so preserve call order. `InsysJump` is the only sim cluster with a dedicated test (`TestInsysJump`). |
| 11 | `render/MinimapVisuals.gd` + scan zone | 110 | — | Have TacticalView pre-build the blip list so `_local_team` never crosses into the module. |
| 12 | `sim/Projectiles.gd`, then `sim/CombatResolution.gd` | 336 + 481 | 7 / 14 | **DONE** (`6e6b5ab`, `fc3fc87`, `4ffffd8`). The `_apply_damage` pre-split landed as `_on_unit_killed` and did drop that one function's seam to 5 members. **Correction:** `_wcand*` did NOT move with the module — static mutable state on a `RefCounted` module is shared across TacticalView instances, so the scratch buffers stayed view members and are read as `view._wcand*`. Line estimates were high (400+616 → 336+481) because the death half left `_apply_damage` first. Three purity traps cost a cycle each: a top-level `const` sitting *between* two moved functions is swept into the extraction range; `_UPPER_CASE` consts don't match the `_lower_case` member rule; and a function whose only view use is a bare `view` argument to a trait hook scans as pure. |
| 13 | `sim/Fog.gd` | 196 | 10 | **DONE** (`38e5165`). Gate 0.2 was already satisfied — `TestFogOfWar` drives the real `_update_visibility` on a mounted view. The three order hazards (erase-during-`keys()`-walk, `ei`/`fi` write order, bucket-ring tie-breaks) are preserved verbatim and written up in the module header. **The suggested `view.`-deref hoist was NOT done**: it is a performance change and cannot ride along in a move whose correctness proof is byte-identity. It belongs in `PerfPlan.md` against a profile. |
| 14 | `sim/EnemyAI.gd` | 716 | **5** but 35 calls out | **DONE** (`5d2e086`). The 244-assertion `TestEnemyAI` suite (`baa9742`) was the gate; its `_test_function_surface` pins all 18 names as view-reachable, which the forwarders satisfy. Not one function qualified as a leaf — steering reads the world. Carried over four direct `_visible_*_ids` reads verbatim rather than routing them through `_vis_set_for`: `visible_to` is a correct hand-rolled side selector, `move_follower`'s is team-guarded, and `move_enemy_wing`'s two are a latent team-1 assumption, not a live bug. See the module header. |
| 15 | `ui/TacticalHud.gd` | **1,328** (not 1,185) | **95** (not ~45) | **IN PROGRESS — 4 of 6 pieces landed** (`4c04278`, `6df2c5a`, `ffca4c1`, `9b7ca79`): perf overlay, rosette, MP panel, inspect tooltip. Remaining: wing panels, top bar — see § *Step 15, what is left* below. **Correction:** `_layout_hud()` does not exist; it is a function to WRITE, and it needs to be three. The plan's five-group ordering covers only 61 % of the HUD — it omits `_draw_hud`'s own 344-line body, which owns 6 of the 9 hit rects. |
| 16 | `MissionState` bundle → `sim/MissionSpawner.gd` | **1,380** | 36 → ~12 | **GATED, prerequisites partly landed.** `TestMissionResolve` (333 assertions) and the 16.1 reset collapse are done (`0592d2c`, `4bd9146`). **Corrections:** only **9** vars are write-once (not 28) — 21 are mutated mid-mission; the external surface is **~30** forwarding properties (not 3), and `_mission_time` / `_mission` cannot move at all; `_base_pos` is not mission state. **The golden fixture is BLIND to this step.** See § *Step 16, what is left* below. |

**Where it actually stands (2026-12-13).** Steps 1-14 are done and step 15 is
four pieces in: `TacticalView.gd` is **11,959 lines**, down from 16,130. The
original estimate of "9-10k after 1-14" was optimistic — the real figure after
14 was 12,294, because several steps moved fewer lines than projected once the
death half of `_apply_damage`, the dead blips and the swept-in constants came
out of the counts. Finishing 15 (~740 lines left) and 16 (~1,380) lands it near
**10k**, not 8k. The remaining gap to 8k is the four clusters under
*Explicitly not worth cutting* below, and cutting them is not recommended.

### Step 15, what is left

Four of six pieces are in `scripts/ui/TacticalHud.gd` (581 lines). The two that
remain are the only ones that touch the hit-rect contract, and they are
**gated** — `tests/unit/TestTacticalHud.gd` (177 assertions) pins all nine
rects for geometry *and* round trip (click the rect the draw pass produced,
assert the command or overlay). That inverts the usual risk shape: the hard
pieces are the well-covered ones.

**Entry shape is fixed and not negotiable.**
`static func draw_x(canvas: CanvasItem, …plain data…)`, never `(view, …)`.
`TestStaticDraw._discover_entry_points` finds an entry by `": CanvasItem"` in
the signature and then FAILS until a hand-written case covers it. A `(view, …)`
signature — the `scripts/sim` convention — is invisible to that scan, so taking
the view silently forfeits the only free gate this step has. It also keeps
`_local_team` from crossing into a render module (the step 11 invariant).

**15e — wing panels (~392 lines). MEDIUM-HIGH.**
`_draw_wing_panel`, `_draw_ordnance_row`, `_ability_readout`,
`_draw_hangar_panel`, `_draw_wing_cell_frame`, `_bay_code`, `_mk_suffix`,
`_order_code`, `_order_code_col`, `_draw_docked_wing_panel`.
Owns 3 of 9 rects. **Move all three panel functions in ONE commit**: the rect
*clears* live in `_draw_hud` (`_order_btn_rects` cleared there, appended in
`_draw_wing_panel`; `_btn_launch_wing` reset there, set in
`_draw_docked_wing_panel`) while the *fills* live in the panels. Splitting them
across commits severs that pairing and leaves a half-live rect.
`_hangar_row_rects` is the hard one: row *n* sits at a cursor advanced by the
previous row, so a layout pass must reproduce the whole roster prologue
byte-for-byte — the `_units.values()` insertion-order walk, the `seen_wing_idx`
dedupe, `_wing_leader_peek` (**not** `_wing_leader` — no `craft_idx`
promotion), and the `sort_custom` on `wing_idx`. Preserve the `row_count == 0`
early return: it leaves the dict **cleared and empty**, not stale.
`_draw_hangar_panel` builds the carrier row with **no hull check** while wing
rows filter on `hull > 0.0` — pinned as SUSPECT, preserve it, do not "fix" it
inside the move.

**15f — top bar, `_draw_hud`'s own body (~344 lines). HIGHEST.**
6 of 9 rects, 12 view predicates, the minimap call and the overlay scrim. Two
rects are genuine draw side effects and are why `_layout_hud()` must be three
functions, not one:
  * `_btn_insysjump` — width is `font.get_string_size(label).x + 16.0` where
    the label comes from a four-way carrier-state ladder (channeling / armed /
    cooldown / ready). **The clickable width changes with the digit count of a
    second counter.** Reordering those four branches silently moves the hit
    box; reproduce the ladder verbatim.
  * `_hangar_row_rects` — the cursor case above. `_layout_hangar_rows()` must
    *return* the ordered roster for the draw pass to consume, so the walk
    happens once; it is not a side-effect-free precompute.
The other five rects are literal constants and could be `const`.
Keep `MinimapVisuals.draw_minimap` fed by the view-side `_minimap_blips` /
`_minimap_jp_rings` builders — inlining them into the module would push
`_local_team` across the boundary step 11 drew.

**Do NOT extract, confirmed:** `_pct_col`, `_draw_hull_bar`,
`_draw_resbar_track` (all three are called from `_draw_world`); `_hull_label`
(reached from `_notif` on a sim path); `_input` / `_handle_left_click`; the 9
geometry + 9 hover members (per-view state — `SectorSimDriver` runs several
views at once, so module statics would be shared, the `_wcand*` trap again);
`_perf_begin/_end/_mean_us/_dump` (sim instrumentation).

**Pending behaviour change, its own commit:** `TacticalView._pct_col` is
EXCLUSIVE (`> 0.6` / `> 0.3`), `UIChrome.pct_col` is inclusive. Adopting the
shared one changes the top bar at exactly 60 % and 30 % hull. Never fold it
into a move whose proof is byte-identity.

### Step 16, what is left

**Landed:** `tests/unit/TestMissionResolve.gd` (333 assertions — the tickers,
escape/delivery callbacks, `_check_mission`'s outcome ladder, reset parity, and
container ALIASING) and 16.1, the collapse of the duplicated 22-assignment
reset into `_reset_mission_props()`. The three `SUSPECT` bugs are fixed
(`0592d2c`).

**Why this one cannot lean on the usual gate.** `TestDeterminism._pin_env` sets
`GameManager.current_mission = null`, so `_spawn_sector_contents` returns before
the mission dispatch and **not one of the ten builders runs in any golden
scenario**. `compute_state_hash` folds exactly one var from the cluster
(`_mission_time`); 13 others are invisible to both the determinism harness and
`mp_match_test.sh` until they eventually move a spawn — at which point the
divergence no longer points at the cause. `TestMissionSpawn` (440) and
`TestMissionResolve` (333) are the real gate.

**16.3 — the `MissionState` bundle.** Move ~24 mission-scoped fields.
**Keep on the view, with the reason in the module header:**
  * `_mission_time` — read per candidate inside per-unit target-selection loops
    in `CombatResolution`; a GDScript `get:` accessor is a real call, so routing
    it through the bundle is a profile-visible hot-path regression.
  * `_mission` — 107 reads, 69 outside the cluster. It is the mission *input*,
    not bookkeeping.
  * `_primary_id` (sim-wide, read from `WingCombat`), `_mission_state` / `_end_*`
    (lifecycle, read by three suites), `_base_pos` / `_base_side` (**not mission
    state** — friendly-base furniture), `_travel_jps` / `_jump_points` /
    `_encounter_timer` (sector furniture), `_retreated` (`_load_sector`-scoped).
  * **Return references, never `.duplicate()`**, for the five container fields.
    `_scan_nodes` is the trap: a shallow Array copy still works while a deep one
    silently breaks scanning, because `_tick_scan_nodes` and
    `_update_scan_node_reveals` write into the element Dictionaries.
    `TestMissionResolve._test_container_aliasing` is the guard.
  * Provide forwarding properties for every field `tests/` touches (~24) so
    `TestMissionSpawn._blank()` and `TestEnemyAI` keep working **unchanged** —
    rewriting the gate in the same commit as the move destroys the proof.

**16.4 — `sim/MissionSpawner.gd`, two commits**, so a hash divergence localises:
(a) the six self-contained builders (`_spawn_intercept`, `_spawn_sweep`,
`_spawn_recon`, `_spawn_logistic_strike`, `_spawn_escort` /
`_spawn_escort_resupply`) plus private helpers; (b) `_spawn_defend` + its wave
ladder, `_spawn_battle`, `_spawn_relieve`, `_spawn_enemy_fleet` /
`_apply_strike_posture`.
Three traps, all live: **`SECTOR_FLEET_CAP` is a top-level `const` sitting
between two moved functions** and will be swept into the range (the step 12
trap); `_clamp_world` and `_closest_point_on_segment` scan as pure but are
called from a fixed sequence; `_force_launch_enemy_hangar` looks like a leaf and
is not. Leave `_maybe_stealth_encounter`, `_setup_jump_points`,
`_setup_travel_jps`, `_spawn_sector_base` behind — sector furniture.

**16.5 — stop there.** A mission module cannot own mission logic: mission type
is read from `CombatResolution` (RELIEVE, STRIKE), `_on_unit_killed`
(INTERCEPT), `_move_friendly`, `_sector_seed` (every builder's RNG seed),
`_flip_suppressed_for_mission`, and three render sites. Take the var-count
reduction in `_check_mission` (22 → ~10) and `_resolve_mission_consequences`
(11 → ~5) as the win; do **not** move those functions.

**Do not do in this effort:** route `_mission_time` through the bundle; "unify"
RELIEVE onto `_lay_fleet_line`; tidy the `maxi(total / N, 1)` floors in
`_build_defend_waves` (pinned); re-record the golden fixture for any reason.


### Explicitly not worth cutting

- **Sector load/unload/travel/commander lifecycle** (22 funcs, 574L) — touches **74 of 156**
  member vars; `_unload_sector` resets ~40 of them, and that *is* its job. Revisit only after
  the member block is bundled.
- **`_check_mission` + `_resolve_mission*`** (16 funcs, 875L, 50 vars) — mission type also leaks
  *outward* into `_apply_damage` (`:8981,9011,9025`) and `_spawn_enemy_fleet` (`:6584,6618`), so
  a "mission module" could never own mission logic outright. Two cheap pre-steps stand alone:
  move the debrief-overlay tail (`:11092-11180`) to the UI half, and land `MissionState`.
- **Query helpers** (`_nearest_*`, `_wing_*`, `_team_roster`, `_unit_at` — 24 funcs, 334L) — 5-20
  line functions called from the hot loops. A module adds a `view.` hop where it costs most.
- **`_spawn_all` / spawn dispatch** (697L, 50 calls out) — it is the dispatcher; it should keep
  calling into the modules rather than becoming one.
- **`_input` / `_handle_left_click`, the overlay manager core, `_draw_world`'s entity loops.**
  The overlay manager is public API with four test callers; the entity loops read 15+ members and
  are pinned by `_perf_dump`'s hard-coded phase names.
- **`sim/RosterSpawn.gd`** (26 funcs, 493L, 14 vars) — a decent seam, but `TODO.md`'s active
  multi-commander campaign work is still moving exactly these functions. **Defer until it lands.**

---

## Phase 5 — Other files (disjoint from TacticalView; parallelisable)

> **5.1, 5.3, 5.4, 5.5, 5.6 DONE** (`b058792`, `e769fc0`). Remaining: **5.2**
> (`ShopPanel` out of LoadoutScreen, plus moving refit availability into
> `CampaignCommands.available_refits`) and **5.7** (collapse the
> `set_default_loadout` / `_assign_default_loadout` and `_build_starting_wings` /
> `generate_skirmish_roster` duplicate pairs).
>
> 5.1 result: LoadoutScreen 2,150 → 1,468, `ArmoryScreen.gd` 863. Two follow-ups
> it correctly declined because they land in other files: the generic
> panel+header+rule recipe wants to live in `UIChrome` next to
> `draw_header_band`, and the `C_LCH_*` primary-action amber (shared by LAUNCH
> and APPLY) is not in `TacticalPalette`, so it is currently duplicated across
> two screens with a comment rather than fetched across a preload cycle.


| # | Item | ~Lines | Gate |
|---|---|---|---|
| 5.1 | `ui/ArmoryScreen.gd` out of `LoadoutScreen` | ~700 | **Write armory tests first** — open/apply/cancel, pending-cost dedup, perk-pick accounting. There are none, and `TestLoadout` cannot catch a regression (it is a mirror suite). Biggest structural win outside TacticalView. |
| 5.2 | `ui/ShopPanel.gd` + move refit availability into `CampaignCommands.available_refits` | ~330 | Removes a duplicated campaign rule — `_build_refit_items` re-derives what `CampaignCommands.refit_cost` already encodes, and `_draw_wing_list` inlines a third copy of `fits()`. Residual `LoadoutScreen` ≈ 750. |
| 5.3 | `sim/FleetMigration.gd` out of `WarStateManager` | 267 | Well covered by `TestCampaignProduction` + `TestMigrationEvents`, but it is lockstep sim code — run `TestDeterminism` and `mp_match_test.sh`. |
| 5.4 | `net/MatchBoot.gd` out of `NetManager`; move `Main.go_to` out of `_enter_tactical` | ~175 | Scene navigation and sim-world construction currently live in the transport autoload. `mp_match_test.sh <mode> <players>` is the real guard. |
| 5.5 | Unify `NetManager.build_seats` and `MatchSetup.build_seats` | — | **Correction (2026-12-12): there are NOT two bot-id schemes.** Both mint `BOT_PEER_BASE + idx` from one counter numbering side 0 before side 1, and for the case both can express they produce byte-identical arrays (now pinned by a test). The real divergence: **coop skips side 0's fill**, so `BOT_PEER_BASE + 0` lands on side 1 in the lobby and side 0 in the setup screen — any unification must keep the coop skip or renumber. Also differ: human seats (every roster entry vs exactly one), fill cap (mode cap vs literal), and faction source. A correctness risk worth closing, but it changes SP and MP campaign boot at once — do it after 5.4. |
| 5.6 | `ui/ControlFactory.gd` + split `LobbyScreen._build_ui` into five builders | — | Mechanical. |
| 5.7 | Collapse `set_default_loadout`/`_assign_default_loadout` and `_build_starting_wings`/`generate_skirmish_roster` | — | Duplicate pairs, but both touch campaign boot and lockstep roster generation. Guards: `TestMatchSetup._test_distinct_rosters`, `_test_deterministic_placement`, `TestDeterminism`. |

**Deferred / probably never:** `PlayerState.MIRRORED_FIELDS` driving the five longhand
per-commander field lists (`push_local_to_state`, `pull_state_to_local`, `reset_defaults`,
`_ser_player`, `_des_player` — adding a field needs 5 edits and the compiler catches none).
Highest structural value in `GameManager`, but it trades five compile-checked field accesses for
five string lookups, on the save path *and* the lockstep mirror — and it is **blocked on a
`save_game()` → `load_game()` round-trip test, which does not exist**. Same bucket:
`net/CommanderBoot.gd` (every SP and MP campaign boots through
`start_multi_commander_campaign`, and its start-sector pick is lockstep-critical), and retiring
`TestLoadout`'s mirror style (large effort — the screen needs a headless host).

**Leave alone, confirmed cohesive:** `Weapons.gd` (pure data, zero functions),
`TacticalBotController.gd` (pure, deterministic, 26 tests), `CampaignCommands.gd` (it is the
*destination* for several extractions above), `MissionGenerator.gd`'s 12 parallel builders
(splitting loses the priority-order readability its header comment depends on), and ~70% of
`WarMapDisplay.gd` / `MainMenu.gd` (single-call-site glyph drawing).

---

## Coverage gaps, ordered by what they unblock

| Gap | Unblocks | State |
|---|---|---|
| Golden per-tick hash fixture | **every** Phase 4 sim step | **DONE** — but see the caveat below |
| `TestFogOfWar` calling real code | step 13 | **DONE** (0.2) |
| Spawn-builder characterisation (10 mission types) | step 16 | **DONE** — `TestMissionSpawn`, 440 |
| Mission-resolve / reset / aliasing | step 16 | **DONE** — `TestMissionResolve`, 333 |
| HUD hit-rect contract | step 15 | **DONE** — `TestTacticalHud`, 177 |
| `UnitFactory` characterisation (~60L) | step 6 | **DONE** |
| Enemy AI (18 functions, zero coverage) | step 14 | **DONE** — `TestEnemyAI`, 244 |
| Static-draw smoke test | steps 4, 7, 9, **15** | **DONE** — `TestStaticDraw`, 46 |
| Armory tests | 5.1 | **DONE** — `TestArmory`, 187 |
| `save_game()` → `load_game()` round trip | the field-list unification | **still open** |
| `mp_match_test.sh` actually run | `MatchBoot` / seats (5.4, 5.5) | **still open** — needs N live processes |

> **Caveat on the golden fixture, found 2026-12-13.** It is NOT a universal
> gate. `TestDeterminism._pin_env` sets `GameManager.current_mission = null`, so
> no mission runs in any of the three recorded scenarios and **none of the ten
> spawn builders executes**. `compute_state_hash` also folds only one var from
> the mission cluster. Step 16 is therefore the one Phase 4 step the fixture
> cannot verify — `TestMissionSpawn` + `TestMissionResolve` carry it instead.
> Anything that only shows up with a designated mission is outside the golden
> fixture's reach; do not treat a green fixture as coverage there.

**Zero test files at all:** `StrategicOverlay`, `WarMapDisplay`, `MainMenu`, `LobbyScreen`.
**Mirror suites that test a copy instead of the code** (and have already drifted):
`TestFogOfWar`, `TestNewFeatures:175`, `TestLoadout` (two constants drifted — missing RECON and
all capitals), `TestRearm:74` (reimplements `_draw_hangar_panel`'s status strings).

---

## What the audit found clean

Recorded so the next sweep does not redo it. **Determinism discipline is unusually good:** a
repo-wide sweep for bare `randf(`/`randi(`/`randf_range(`/`randi_range(`/`randfn(` outside
`tests/` returns exactly **one** live call — `MainMenu.gd:585`, the campaign seed draw, which is
legal. Zero `shuffle()`/`pick_random()`. No `Time.get_ticks_*`, `OS.get_*` or `Engine.get_frames`
on a sim path. No sim branch on `_selected_id` or `cam_zoom`. No `get_viewport()`/mouse/
`DisplayServer` outside `_input`/`_draw`/`_process`/`_ready`. Every `delta`-taking function in
`TacticalView` is reached only from `_sim_step`, which sets `delta := SIM_DT`. Every
`ShipVisuals.*` call sits in render/picking code — the "sim never reads sprite data" rule holds.
Dictionary-iteration order was audited consumer by consumer; the only unsorted sim consumer is
1.3 #7.

From `docs/conventions.md`: no `sinf`/`cosf`/`sqrtf`, no `Rect2.ZERO`, no legacy string-form
`connect()`, all 16 `draw_colored_polygon` sites pass a single `Color`, all 43 `@export`
declarations are typed, every canonical enum is declared exactly once, every `draw_*` is
reachable from `_draw()`. (`_cap_radius()` and the capital blips it served were deleted in step 5 — see that row.)
`.uid` files are clean in both directions. The only real TODO/FIXME in `scripts/` is
`LockstepEngine.gd:396` (snapshot resync) — cross-check it is on `TODO.md`.
