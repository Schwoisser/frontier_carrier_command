# TODO — Unfinished Work

Running list of unfinished tasks. Grouped by what's blocking them. The big active
effort is the **multi-commander campaign** (unify SP/MP: two sides, N commanders
each, humans + bots fill slots), now merged to `main`. Plan:
`~/.claude/plans/stateless-whistling-clock.md`.

## Refactor

A four-way read-only audit (2026-12-11) is consolidated in
[RefactorPlan.md](RefactorPlan.md) — ranked, with the determinism tripwires and
test gates per step. **Phases 0 and 1 are done** — 2026-12-11/12, suite green,
golden hash baseline recorded. Phases 2-5 are unstarted; Phase 4 (splitting `TacticalView.gd`, 16,130
lines) is blocked on a golden per-tick state-hash fixture. `RosterSpawn` is
deliberately deferred until the multi-commander campaign work below lands.

## Status snapshot (multi-commander campaign)

Done + headlessly tested (all on `main`): M0 foundations, M1
match-setup (N-vs-N + bot fill), M2 multi-carrier tactical battle, M4-prep
(bot mission AI + abstract combat), M5 (NPC formations + war-map UI), M3
(strategic round loop + co-location handoff), M6a (SaveManager v11 persists the
commander registry), M6b (strategic state hash), and the real-time lockstep
strategic clock. **Full test suite green (no known failures).**

**2026-12-04 merge with the Oct multiplayer line (Agents #5–#8).** Both lines had
built N carriers, carrier in-system jump and AI opponents separately; the newer
(remote) implementations won. Kept from remote: the N-carrier registry
(`_carrier_ids`, per-peer wing offsets, team elimination), the jump (WARP button,
time acceleration removed), co-op AI + lobby difficulty, MP HUD, determinism
harness, perf. Dropped from the local line: M2's own multi-carrier spawn, the
local `CARRIER_JUMP` implementation, and the lobby bots-per-team stepper / MP
seat boot (`NetManager` seats). The campaign's co-located battle
(`begin_battle(BattleSpec)` → `BattleResult`) and the bot-commander pass were
re-ported onto the remote spawn path (`_spawn_battle_fleets`); guarded by
`TestCampaignBattle`.

---

## Needs live verification (built, but never run in-app / multi-client)

- [ ] **MP match, live with humans.** Headless N-process runs pass
      (`tests/tools/mp_match_test.sh` 1v1 / 2v2 / coop → LOCKSTEP OK, 2026-12-04);
      never played in-app across machines.
- [ ] **Campaign MP match, live (WP4a).** Headless: `mp_match_test.sh campaign 2` and
      `TestCampaignMatch`. On two machines check that the lobby KIND/BOTS sync to the
      joiner, both humans' sectors run, travel between sectors, base-dock refill, SHOP /
      DRYDOCK / STRATEGIC don't pause the match, no `save.json` is written, and strategic
      rounds stay in sync (no DESYNC across a 20 s round).
- [ ] **Real-time strategic clock pacing.** `StrategicConductor.STRATEGIC_TICK_INTERVAL`
      (=600 sim ticks ≈ 20 s) drives bot movement + war production. Tune for feel.
      Also confirm the new "war breathes in real time even in single-player"
      behavior is wanted (the war no longer advances per-jump).
- [ ] **Co-located multi-carrier battle, live.** Spawn one carrier per commander,
      team colours (`C_ALLY`), per-team fog, side-elimination win/lose. Wired via
      `StrategicConductor.build_battle_spec` → `TacticalView.begin_battle` →
      `_spawn_battle_fleets` (remote N-carrier spawn). Covered headlessly by
      `TestCampaignBattle`; never seen in-app. Triggers at first boot (`_spawn_all`)
      AND mid-session via `TacticalView._sync_co_located_battle()` — after each
      real-time strategic round (bot moved in) and at the end of `_load_sector`
      (human travelled in). Arrivals join a running battle; with none running, a
      battle starts only if both sides field a live commander carrier. Arrivals
      drop in at their side's edge anchor, probed along Y to stay ≥ 900 px from
      any carrier. Open: an arriving battle supersedes a live designated mission
      (mission objectives pause, battle end resolves it) — confirm in play.
- [x] ~~**Battle teardown when the human LEAVES a co-located sector.**~~ Done in WP2
      (2026-12-04): the in-place jump settles the bots left behind with one
      BattleResult and drops their units (`_release_other_commanders`), a sector
      the last human leaves is settled and released (`settle_and_release`), both
      reset `_battle_roster` / `_battle_active`, and `_end_battle` no longer
      re-reports the already-streamed kill ledgers. (Test: TestSectorTransitions.)
- [ ] **State-hash exchange across 2 clients** — tactical `compute_state_hash` +
      strategic `StrategicConductor.compute_strategic_hash` at round boundaries.

## Not yet built

- [x] ~~**Tactical bot controller (M4 cont.) — FIRST SLICE.**~~ Built:
      `scripts/sim/TacticalBotController.gd` (deterministic, pure) flies bot-owned
      carriers via `CommandData` applied through `_apply_command` in `_sim_step`
      (SET_ORDER ATTACK / LAUNCH_WING reserves / coarse carrier waypoint to enemy
      centroid). Still TODO (M4 full): the `_move_wing` owner-dispatch refactor,
      sophisticated target selection, evasion. Needs **live** co-located-battle
      verification. (Test: TestTacticalBotController 15/15.)
- [x] ~~**Carrier in-system jump.**~~ Remote implementation (Agent #6, WARP button,
      replaces time acceleration) kept; the local one was dropped in the merge.
- [x] ~~**Unit test for the in-system jump.**~~ `TestInsysJump` (63 asserts).
- [x] ~~**Bot commanders can't jump.**~~ `TacticalBotController` now issues
      `CARRIER_JUMP` when the enemy centroid is ≥ `JUMP_MIN_DIST` (4000) away and the
      drive is charged, landing `JUMP_STANDOFF` (2500) short. Approach only — no
      retreat jump yet. Thresholds are first guesses; tune live. The co-op AI
      opponent (remote, MP) is a separate path and still doesn't jump.
- [ ] **AbstractCombat balance parity.** Tune so off-screen outcomes ≈ tactical
      outcomes for the same matchup, or the campaign tilts by whether a human was
      present. `scripts/net/AbstractCombat.gd` tuning constants are first-pass guesses.
- [x] ~~**Enemy-side mission reward hooks (write surface).**~~ Built:
      `WarStateManager.apply_reinforcement(idx, side, by_class)` side-aware primitive
      + `apply_enemy_reinforcement` wrapper (apply_friendly_reinforcement now a side-0
      wrapper). No enemy mirror for `apply_resupply_credit` / `apply_intel_reveal`
      (player-facing supply tier + fog reveal — no enemy consumer). **Consumer wiring
      still pending:** the abstract bot path (`_resolve_bot_abstract`) reinforces for
      *neither* side today, so there's no friendly call site to mirror yet — wire
      `apply_enemy_reinforcement` in when enemy bots get tactical mission-reward
      resolution. (Test: TestWarStateManager 51/51.)

- [ ] **Campaign MP, WP4b + WP5 (spec §11.7).** WP1–WP3 and WP4a (lobby → campaign
      boot, CAMPAIGN/SKIRMISH kind, bot fill, campaign gates lifted, §11.9 hazards 6–8
      closed) landed 2026-12-04. Next: WP4b host save / resume (no client saves in a
      match until then), then WP5 profiling with 2 and 4 live sectors.
- [x] ~~**Side-1 humans have no base.**~~ Done 2026-12-12: a sector holds the base of
      whichever side controls it (`_spawn_sector_base`: FRIENDLY → side 0, ENEMY →
      side 1, CONTESTED → neither), and `_commander_at_friendly_base` compares the
      issuer's side against `_base_side` instead of hard-returning false for side 1.
      Spec §11.9 hazard 7 is closed; nothing on that hazard list is open now.
- [ ] **Combat SimRandom keys correlate across sectors** (spec §11.9 item 5). Not a
      desync. Fold the sector in when a single-player sequence change is acceptable.
- [ ] **Six sim-path reads of `_visible_enemy_ids` are hard-coded to side 0.** The
      RECON safe-distance retreat (`_move_wing`), the three scout-ping triggers and
      two other ability paths (`TacticalView.gd` ~4169 / 4197 / 4394 / 4499 / 4584 /
      7431) iterate `_visible_enemy_ids` directly instead of `_vis_set_for(u.team)`,
      so a side-1 human's wings consult *side 0's* visibility set — they would flee,
      ping and acquire off what the other side can see. Exactly the team-0-vs-ownership
      class `TestMultiplayerSim` guards, invisible in single-player and consistent
      across clients (so the lockstep harnesses stay green). The fix is mechanical but
      it is a sim change: it will move every single-player sequence that passes through
      those branches, so it needs the golden fixture re-recorded deliberately.
      Found 2026-12-12 while making the base side-relative.
- [x] ~~**Shop wing-buy skips the class gate.**~~ Not reachable: the only gated wing
      (CRUISER, 3 escort slots) can't fit an Escort carrier (2 slots), so bay room
      refuses it first. `buy_wing` now checks `WING_MIN_CLASS` anyway (one rule shared
      with the shop row), in case slot counts change.
- [x] ~~**`mp_match_test.sh` end-of-run race.**~~ Compares the common prefix of the
      hash logs now.

- [ ] **Four factions (spec `specs/factions.md`).** Federation (today's fleet), Cave
      Cats, Lyceum, Litany — each with its own hulls and traits, playable in SP and MP.
      Done 2026-12-04: contract, F0a (sim foundation: `FactionHulls`, trait hooks,
      `ShipVisuals` draw entry point, save v12) and F0b (faction pickers in the main
      menu, match setup and lobby; host-only AI SIDE FACTION). 2026-12-05: F1–F3
      committed (`842a7e5`); 2026-12-06 combined tree verified and reviewed.
      2026-12-07: fix pass reviewed, verified (suite + 9 lockstep matches) and
      committed. State and the steps left are in
      `specs/factions.md` §7. 2026-12-08: F4 built, not committed: duel tool
      `tests/tools/FactionDuel.gd`, `abstract_mul` weights (all still 1.0), bot
      purchases, and a fix for bots never ordering ATTACK. No balance tuning
      was done (§7.10).
- [x] ~~**Bot carriers dive into the enemy carrier**~~ Closed 2026-12-12. The
      standoff rewrite is live on HEAD and the outcome signature changed with
      it: losers now retain 2–15 % of fleet value (was ~86 %, i.e. carrier-only
      deaths) and battles run 88–247 s (was 50–90 s). It no longer contaminates
      duel results.
- [ ] **The faction duel measures `BUY_WEIGHTS`, not the factions.** Re-ran
      2026-12-12, 540 battles, both argument orders, 48 per pairing. Per
      faction: LYC 96.5 / LIT 70.1 / FED 27.1 / CAT 6.2 — strictly transitive,
      reproducing the `427b729` baseline (the `88b4a22` RNG-key changes moved
      nothing). But `BotCommander.next_purchase` is a deterministic greedy pick
      over a hand-authored constant (`want / (1 + owned)`, ties by `WING_COSTS`
      order, no RNG), so **for a given budget every faction buys the identical
      fleet in every battle on every seed**; across seeds only the map and a
      start offset vary. Two-way control proves the confound dominates:
      changing every map shifts the result ≤ 4 points, while changing the
      budget (3000 / 5000 / 9000) takes LYC from 50 % → 100 % → 96 % and flips
      LYC-LIT from 0 % to 100 %. **Do not tune a hull from this table** — it
      would be tuning to a purchase-AI artefact. Make the fleet an explicit
      variable (`--fleet`, or sweep budgets and report a matrix of matrices),
      then run role-matched mirrors to isolate the per-hull numbers.
      Full report: scratchpad `balance_duels.md`.
- [ ] **"Equal cost" inverts at high budgets.** At `--budget 9000` the Super
      carrier's 12 bays / 6 escorts bind before the budget does, so FED/CAT/LIT
      stop at ~6400 points while LYC spends 8820: the `cost_mul` ×1.4 faction
      fields ~35 % MORE value on a nominally equal budget. Compounded by the
      `cost_mul` carrier gap above — `WING_COSTS` has no CARRIER entry, so both
      carriers are issued free and Lyceum pays its surcharge on wings and
      nothing on the strongest unit on the field.
- [ ] **Monitor's intercept numbers have never executed.** 520 px / 0.5 s / 65 %
      (`specs/factions.md` §7.4) ran **zero times in 540 battles** — the bot
      never buys a Monitor at the default budget. Mirror's 320 / 0.8 / 55 % is
      suspect #1 for the Lyceum result, by its correlation with the budget-3000
      collapse. Archive's 1610 px sensors are exonerated.
- [ ] **Faction pickers never seen on screen.** Built headless. Check the main-menu
      faction panels, the match-setup row and the lobby column for overlap. The lobby
      connection row measured about 1412 px in a 1280 px window (already so before
      factions), so its right-hand controls are probably cut off.
- [ ] **Other commanders' carrier class is drawn as the local one.** `_draw_unit`
      passes `GameManager.carrier_class` for every commander carrier (older than
      factions; matters once carrier sprites differ by class).

- [ ] **Sprite rework (spec `specs/sprite-assets.md`).** Ships move from procedural
      blips to PNG sprites under `assets/sprites/`. Asset list + art brief written
      2026-12-04 (35 ship sprites in group A, 21 variants / neutral hulls in B,
      projectiles and effects in C). Nothing generated yet. Needs: the texture draw
      step in `ShipVisuals.draw_ship` (key lookup and fallbacks exist), the game-drawn side marker, a
      data table for draw sizes, and a brief for group D (backgrounds, HUD, icons).

## Open design question

- [x] ~~**What is a multiplayer match?**~~ **Decided 2026-12-04: MP works like the
      campaign** — the shared multi-commander campaign with bot fill, not a one-off
      skirmish. Built in WP4a: the lobby defaults to CAMPAIGN; SKIRMISH keeps the v1
      single-map match.
      Spec: `specs/multiplayer-plan.md` §11 (work packages in §11.7).

- [x] ~~**Multiple humans in DIFFERENT sectors under one lockstep sim.**~~ Decided
      2026-12-04: every client simulates every *live* sector (one with a human in it)
      and renders its own; host-streamed sectors rejected. Spec §11.1–11.2.
- [x] ~~**Campaign-MP open decisions** (spec §11.8).~~ Decided 2026-12-04: skirmish
      stays as a lobby mode but campaign is the default; host-only save, built after the
      lobby boot (WP4b), resume by seat order; late join / reconnect and real resync out
      for now.

## Idea backlog (folded in from Plan.md, 2026-12-12)

Raw design ideas, none scoped or decided. `Plan.md` held these and was
referenced by nothing; kept here so `TODO.md` stays the single pending-work
list CLAUDE.md says it is.

- [ ] Sound effects in tactical.
- [ ] What is the condition for a sector to become contested or change owner?
      (`docs/war-simulation.md` documents the current rule — this is a design
      question about whether it is the right one.)
- [ ] Signature ranges and radar.
- [ ] Asteroid rework.
- [ ] Research, and research missions.
- [ ] Asymmetric enemy.
- [ ] Remove the wing-size upgrade.

## Known issues / cleanup

- [x] ~~**DECIDED 2026-12-12 — mirror a friendly base for side 1.**~~ Done
      2026-12-12. Rule: a sector holds the base of **whichever side controls it** —
      `_spawn_sector_base` maps `control` through `_side_control(side)` (FRIENDLY →
      side 0, ENEMY → side 1, CONTESTED → neither), the exact mirror of the old
      friendly-only rule, and side 1 opens the campaign with one because the generator
      gives the enemy origin ENEMY control exactly as it gives HQ FRIENDLY. The gates
      became side-relative (`side_of(pid) == _base_side`), so all eight base-service
      commands now reach an enemy-side commander at its own base.
      One correction to the scoping note above: **the base is not a spawned unit** —
      `_spawn_friendly_base` only ever set `_base_pos`, minting no id and never
      touching `_units`, so there was no spawn-order id hazard to manage. It is still
      not a unit; `_base_pos` / `_base_side` derive from the sector index and that
      sector's control value alone. Single-player is unchanged (the lone commander is
      side 0); the new side-1 base in ENEMY sectors is never drawn — the base draws
      only to the side that owns it, since the other side's has no hull to shoot.

- [ ] **Four `PilotData` skill-bonus functions have no production callers:**
      `accuracy_bonus()`, `evasion_bonus()`, `formation_bonus()`,
      `ammo_efficiency()` — referenced only by `TestPilotData`. This is unwired
      pilot-skill *design surface*, not an oversight, so it was left alone in
      the Phase 2 dead-code sweep: either wire pilot skill into those four
      effects or drop the concept deliberately. `WingData.summary()` is in the
      same bucket — it lost its last production caller when `print_roster` was
      deleted and now survives only through `TestWingData`.
- [ ] **`StrategicOverlay` has no pulse animation.** `_pulse` was advanced every
      `_process` and read nowhere, so it was deleted — but every sibling screen
      reads its own (`DebriefScreen` pulses the RESUME border, `DrydockOverlay`,
      `LoadoutScreen` in six places, `WarMapDisplay` in seven), and this overlay
      has the matching structure: a primary-action `_btn_designate` with the same
      enabled/hover colour ladder as RESUME, minus the animated alpha. Restoring
      parity means giving it RESUME's `0.65 + abs(sin(_pulse)) * 0.35` border
      alpha. Its `_process` still calls `queue_redraw()` unconditionally every
      frame while animating nothing — free to delete if the pulse is not restored.
      Found 2026-12-12.
- [ ] **`NetManager.TEAM_AI` is now an orphaned const** — `ai_team()` was its only
      code reader and was deleted as dead; it survives in two explanatory
      comments. Keep it as documentation of the AI seat id, or remove it.

- [x] ~~**DECIDED 2026-12-12 — raise `SCOUT_SAFE_DIST` above 620.**~~ Done
      2026-12-12: 520 → **700**. The value is bracketed by two live tables rather
      than picked freely — above the longest enemy sensor (the frigate picket's 620,
      and enemy detect range *is* aggro range) and below the retreating airframe's own
      (RECON's 800), because the retreat only fires on enemies in the side's visibility
      set, so a standoff at or past its own detect range would make the wing flee
      contacts it cannot see and never observe anything. The margin is weighted toward
      the sensor ceiling: 100 px of headroom there is a hard functional requirement,
      the 80 px over the picket a soft buffer (a frigate closes at 92 px/s against a
      270 px/s scout re-evaluating every sim tick). The broken pin lived in
      `TestNewFeatures`, not `TestFogOfWar`; both are now derived from the tables —
      `TestFogOfWar._test_scout_standoff_clears_every_sensor` asserts the full bracket.

- [ ] **`stance_cursor` is per-client state on a sim object.** `TUnit.stance_cursor`
      is advanced directly in `_input` (`TacticalView.gd:4061`), outside the
      `STANCE_TOGGLE` command submitted on the line above. Correct today — the
      command carries the resolved key, not the cursor — but a per-client field on
      `TUnit` is the same shape as the draw-path writes fixed in `c03b85a`, and
      nothing marks it as local. It is deliberately excluded from
      `compute_state_hash`; folding it would report desyncs on a healthy match.

- [ ] **The ESCORT / RECON dispatch gates sit on a dead path.** `88b4a22` fixed them
      (they re-seeded from a constant key and so were one coin flip per campaign
      rather than a per-mission roll) and the fix is correct, but the commit message
      overstates its effect: `_dispatch_roll` is reachable only through
      `MissionGenerator.generate_mission()` → `generate_mission_for()`, whose sole
      caller is `TacticalView.gd:1671`, guarded by `WarStateManager.sectors.is_empty()`
      — and `generate_mission()` returns `null` in exactly that case. Live campaign
      candidates come from `generate_mission_set_for` (`CampaignCommands.mission_candidates`,
      `BotCommander`), which never evaluates the gates. So no campaign actually gained
      ESCORT_RESUPPLY or RECON from that fix. Decide whether to route the gates into
      `generate_mission_set_for` (making them real) or delete the legacy single-mission
      path along with the already-dead `generate_mission_set`.
      Found 2026-12-12 by the determinism review of `88b4a22`.

- [ ] **No battle credits score to any commander.** `TacticalView._build_commander_outcome`
      sets `co.score_delta = 0` unconditionally (`:10351`), and `GameManager` applies it
      verbatim (`ps.score += int(co.score_delta)`, `:547`); `AbstractCombat.resolve` returns
      no per-commander block at all. So on BOTH battle paths — co-located tactical battle and
      off-screen abstract resolution — a commander's score never moves. Mission completion
      still credits via `_credit_mission_owner`, so this is battle-specific. Consequence: bot
      purchasing is driven only by each bot's seed score, which makes any faction-balance
      reading off bot fleets suspect. Found 2026-12-12 by the spec-reconciliation pass; see
      `specs/factions.md` §7.10 item 4.
- [ ] **`FactionHulls.cost_mul` does not apply to the CARRIER role**, though
      `specs/factions.md` §7.4 says it does. `FactionHulls.cost` has exactly two call sites
      (`wing_cost` and the per-craft refill) and `upgrade_carrier` costs no score at all.
      `hull_mul` does apply. Decide whether the spec or the code is right.

- [x] ~~**Battle-end tests write the real save.**~~ Resolved: `SaveManager.save_path`
      (defaults to `SAVE_PATH` = `user://save.json`) is the path every save / load /
      delete uses; `tests/TestRunner.gd` points it at `user://test_save.json` for the
      whole run and deletes that file at the end. The manual tools (`MpSmoke`,
      `MpMatchTest`) don't redirect it — they don't call the save paths today, but a
      future tool that resolves a battle or jumps sectors should set it too.
      `FactionDuel` resolves battles and does redirect it, to
      `user://faction_duel_save.json`.

- [x] ~~**Pre-existing test failure:** `TestCampaignProduction._test_migration_only_frigates`.~~
      Resolved: it was a **stale test** asserting pre-capital-flow behavior, not a code
      bug. Rewritten as `_test_migration_capital_flow_to_contested` to match the
      documented capital-flow migration (donor sends cheapest capital to a contested
      neighbour). Suite now fully green.
- [x] ~~`WarStateManager.start_campaign` does not reset `war_tick_count`.~~ Now resets
      it to 0 in `start_campaign` (determinism: bot/SimRandom keys fold on the tick).

## Sprite rework leftovers (2026-12-08)

Ship and fx sprites are wired in (`docs/rendering.md` § Ship sprites / § Effect
sprites). Still open:

- [ ] **Group B sprites** (`specs/sprite-assets.md` §5): carrier class variants
      (escort / super), support carriers, transport, station, shuttle. Until then
      carrier classes and support carriers draw the faction carrier at their own
      size and the props keep the procedural blip.
- [ ] **Sizes and zoom curve — Milan to judge in play.** Small craft are 2.0×
      their old blip (fighter 30 px); ships shrink below `REF_ZOOM` 0.45 to a
      floor of max(12 px, 32 %) (`ShipVisuals`). Tune the three constants by feel.
- [ ] **Muzzle flashes follow the sim hardpoints**, mapped onto the sprite by hull
      fraction. They only land on the painted guns if the sim hardpoint tables
      match `mounts.json` "guns" (still unread by the render).
- [ ] **Ghost brackets and "LAST KNOWN" labels** are a fixed 32 px and stack up at
      low zoom now that the ships shrink; scale or thin them out.
- [ ] **Icons for carriers / props.** `assets/sprites/icons/` covers every
      non-carrier roster role; carriers, transport, station and shuttle fall back
      to the full sprite in lists.
- [ ] **Export preset**: `mounts.json` is loaded with `FileAccess`; when an export
      preset is added, include `*.json` in its non-resource filter.
- [ ] **Live check in the editor build**: only seen through
      `tests/tools/SpriteShowcase.tscn` screenshots so far.

## Space backdrop leftovers (2026-12-08)

Painted region backdrops are in (`specs/backgrounds.md`, `docs/rendering.md`
§ Space backdrop). Open:

- [ ] **Brightness — Milan to judge in play.** Per-region dimming is
      `SpaceBackdrop.REGIONS` (`far` / `mid` / `body_mod`). Only checked on
      `tests/tools/BackdropShowcase.tscn` screenshots, not in a real session.
- [ ] **Region is not shown anywhere in the UI** (no name on the top bar or the
      war map). the label is `SpaceBackdrop.REGIONS[i]["name"]` (the `region_name()` accessor was removed as dead in the Phase 2 sweep).
- [ ] **Layers are static.** No slow drift of the gas layer and no twinkle in
      the painted stars; the procedural star layers on top still twinkle.
- [ ] **Region mix is uniform**: six regions shuffled over the anchors, HQ
      always Giant's Edge. No weighting by control or strategic value.
- [ ] **One art set per region.** Sectors of a region differ only by layer
      offset and body placement. A second `far` / `body` per region would help.
- [ ] **Old mockup** `Frontier Carrier Command Background.html` describes the
      procedural galaxies, now only the fallback.

## Docs to update

- [x] ~~`CLAUDE.md` + `docs/war-simulation.md` describe "war ticks fire 1 per jump"~~
      Done 2026-12-12. The same claim had spread to `mission-types.md` and
      `tactical-ui.md`; all four now describe the real-time strategic clock
      (`StrategicConductor.advance_strategic_round`, every
      `STRATEGIC_TICK_INTERVAL = 600` sim ticks). `tick_war_for_jump` is now a
      misnomer — it settles casualties, moves the carrier and saves, but never
      calls `advance_war`. Renaming it is still open. Pacing confirmation is a
      separate item above, untouched by this.

## Bot AI / balance follow-ups (2026-12-08)

> **In progress at session end (2026-12-08):** two agents were running when the session was saved.
> - *Bot AI follow-up* (items 2–5 below): had uncommitted, unverified edits in `scripts/sim/TacticalBotController.gd`, `scripts/ui/TacticalView.gd`, `docs/combat-units.md`, `tests/unit/TestTacticalBotController.gd`, `tests/unit/TestMultiplayerSim.gd`. Next session: review `git diff`, finish, run the full suite + `mp_match_test.sh 1v1 2` + coop, then the duel, then commit.
> - *Wing balance pass* (goal: every pairing 35–65 %; start by nerfing Lyceum strike craft, buffing Cave Cats): had only run baseline duels, no balance edits yet. Restart it after the bot follow-up is committed. Baseline per faction after 427b729: LYC 100 %, LIT 67 %, FED 33 %, CAT 0 %.

- **Re-run the faction duel once the bot-AI follow-up and the wing-balance pass have both landed.** The two ran in parallel (progress over prerequisites), so balance was tuned against bot behaviour that was still changing.
- Bot movement (carrier standoff, rally point, jump) must use last-known enemy positions only, with search behaviour when there are no contacts (decided 2026-12-08). Target picking already respects fog.
- Cornered bot carrier: slide the retreat along the world edge instead of clamping (decided 2026-12-08).
- Player ATTACK ignores enemy-player capitals (case-sensitive type check); treat them like NPC capitals (decided 2026-12-08). Check `_wing_ready_to_launch` (team vs owner) for 2v2.
- `docs/combat-units.md` does not yet describe the new bot standoff / wing targeting.
- Perf leftovers: minimap redraw throttle not done; `_on_screen` hardcodes a 1280x720 viewport; PD carrier walk via `_carrier_ids` skipped (insertion-order tie-breaks).

## Found by the step 15 / 16 test gates (2026-12-13)

Pinned as observed in `tests/unit/TestMissionResolve.gd` and
`tests/unit/TestTacticalHud.gd` (grep `SUSPECT`). Pinning them means the
refactor preserves the behaviour rather than silently "fixing" it; each needs
a deliberate decision.

- **Enemy pings reveal RECON nodes.** `_pings` entries carry a `team` (set by
  `WingCombat`), but `_update_scan_node_reveals` only distance-tests
  `ping["pos"]` — so a **team-1** Scout's Active Ping surfaces RECON nodes for
  team 0. Every other reveal trigger is team-gated. Likely a one-word fix, but
  it changes RECON difficulty in PvP.
- **Dangling `_primary_id` after the last escape.** `_logistic_transport_escape`
  and `_intercept_frigate_escape` clear `is_primary_target`, then look for a
  successor; with none eligible they leave `_primary_id` pointing at the id they
  just erased from `_units`. Harmless today (neither mission reads it), but
  `_resupply_transport_delivered` resets its twin `_escort_id` to `-1` in the
  identical case — the three callbacks disagree with each other.
- **`_resupply_transport_delivered` doesn't manage `is_primary_target`** at all,
  unlike its logistic twin: it neither clears the flag on the departing hull nor
  sets it on the new spearhead.
- **Three cluster fields are reset by NEITHER teardown path:**
  `_mission_engaged_time`, `_relieve_relief_reached`, `_intercept_forward_kills`.
  They are zeroed only in `_load_sector`. Resolving a mission in place and
  designating another in the SAME sector therefore inherits the previous
  mission's contact latch and forward-kill tally — and `_finish` gates the
  INTERCEPT tier-3 reinforcement bonus on `_intercept_forward_kills`.
- **A destroyed carrier keeps a clickable hangar row.** `_draw_hangar_panel`
  builds the carrier row from `_units[_carrier_id]` with no hull check, while
  wing rows are filtered on `hull > 0.0`.
- **Order buttons bypass leader resolution.** The handler submits
  `set_order(_selected_id, i)` directly rather than via `_resolve_to_leader_peek`
  as the rosette path does. Harmless for single-craft wings; inconsistent.

## Refactor follow-ups (2026-12-13)

- `TestStaticDraw._discover_entry_points` only finds
  `static func f(canvas: CanvasItem, …)`. Any new `TacticalHud` entry must use
  that shape, or it gets no auto-coverage at all.
- `RefactorPlan.md` step 15 prescribes a `_layout_hud()` split — **no such
  function exists**; it is one to write, and it needs to be three
  (`_layout_topbar`, `_layout_hangar_rows` returning the ordered roster,
  `_layout_selection_panel`), because two rects are genuine draw side effects:
  `_btn_insysjump`'s width is font-measured from a four-way state ladder, and
  `_hangar_row_rects` rides a cursor advanced by the previous row.
- `scripts/ui/tactical/TacticalHud.gd → _pct_col` is EXCLUSIVE (`> 0.6` / `> 0.3`); `UIChrome.pct_col` is
  inclusive. Adopting the shared one changes the top bar at exactly 60 % and
  30 % hull — a behaviour change that needs its own commit, never folded into a
  move whose proof is byte-identity.

## Tactical integration

- [x] Move abilities, overlays, base services, jump effects, notifications and player wing steering into dedicated helpers. See [the tactical module map](docs/tactical-ui.md).
- [x] Extend the multiplayer draw-path check to follow the per-sector helpers.
- [ ] Keep the bot callbacks on the view while the controller binds them by name. Review the remaining forwarding methods alongside their simulation and test callers.
- [x] **Exit leak** "3 ObjectDB instances leaked / 1 resources still in use" at the end of
      the test suite. A test bug: one `TestLockstepEngine` test never freed its engine
      node (the node, its script and the script's native-class ref made the three).
- [x] **`mp_match_test.sh 2v2 4` is flaky:** harness, not lockstep. Each process loaded
      the tactical scene inside the match-start handler; on a busy machine that blocked
      it past ENet's 5 s timeout, a guest dropped the host and never ticked, the rest
      stalled at tick 3. Fixed in `MpMatchTest.gd` (scene loaded before connecting, ENet
      timeouts relaxed, fps capped, run timed from the first confirmed tick).
- [ ] **Match start blocks the network for the length of the scene load** in the real
      game too (`Main._load_screen` loads `TacticalView` on the main thread after the fade). Only
      matters if a player's load takes over ~5 s (ENet's timeout); not seen outside the
      loaded test machine. Options: threaded load in the lobby, or a longer ENet timeout.
