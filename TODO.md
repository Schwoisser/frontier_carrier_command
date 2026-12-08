# TODO — Unfinished Work

Running list of unfinished tasks. Grouped by what's blocking them. The big active
effort is the **multi-commander campaign** (unify SP/MP: two sides, N commanders
each, humans + bots fill slots), now merged to `main`. Plan:
`~/.claude/plans/stateless-whistling-clock.md`.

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
- [ ] **Side-1 humans have no base.** Only side 0 has a friendly base, so an enemy-side
      human in a campaign match gets no SHOP / DRYDOCK / repair / free refill. Needs an
      enemy-side base (spec §11.9 item 7).
- [ ] **Combat SimRandom keys correlate across sectors** (spec §11.9 item 5). Not a
      desync. Fold the sector in when a single-player sequence change is acceptable.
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
- [ ] **Bot carriers dive into the enemy carrier, so faction balance can't be
      measured yet.** Every faction duel is a carrier-vs-carrier race decided
      in 50–90 s (LYC > LIT > FED > CAT). The fleets barely fight, and wings on
      ATTACK idle when no enemy is visible. Fix the carrier standoff in
      `TacticalBotController`, then re-run the duel and tune the hulls and
      `abstract_mul`. See `specs/factions.md` §7.10 for the order of work and
      the bot score question.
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

## Known issues / cleanup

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
      war map). `SpaceBackdrop.region_name()` exists if wanted.
- [ ] **Layers are static.** No slow drift of the gas layer and no twinkle in
      the painted stars; the procedural star layers on top still twinkle.
- [ ] **Region mix is uniform**: six regions shuffled over the anchors, HQ
      always Giant's Edge. No weighting by control or strategic value.
- [ ] **One art set per region.** Sectors of a region differ only by layer
      offset and body placement. A second `far` / `body` per region would help.
- [ ] **Old mockup** `Frontier Carrier Command Background.html` describes the
      procedural galaxies, now only the fallback.

## Docs to update

- [ ] `CLAUDE.md` + `docs/war-simulation.md` describe "war ticks fire 1 per jump" —
      now the war advances on the **real-time strategic clock**, not per jump. Update
      once the pacing is confirmed.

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

## TacticalView split leftovers (2026-12-08)

TacticalView.gd was split 16.2k → 5.7k lines into `scripts/ui/tactical/` helpers
(commits aea7d47, a2aaf7e, 1495985, fabe633). Pure move + forwarders; what stayed:

- [ ] **Abilities / passives** (`_stance_on` … `_gunship_protectee`, ~600 lines) still on
      the view, between the old Input and Spawn sections. Sim logic, wants its own helper.
- [ ] **Overlay manager, base services, loadout overlay, jump FX, war-tick chips** sit
      after `TacticalHazards`' old range; not combat, never moved.
- [ ] **Bot-controller interface** (`_bot_*`, `_run_bot_controllers`) left in place on
      purpose (bound via `Callable(self, ...)`, tests call it). Revisit with the bot AI work.
- [ ] **Forwarder pruning:** 31 of 119 one-line forwarders removed (17 had only test
      callers, now calling the helper directly, e.g. `v._tc_combat._apply_damage(...)`;
      14 had no caller left). 88 remain, none test-only:
      44 are called by `TacticalView` itself, 36 by other scripts through `tv.` / `view.`
      (the helpers and `scripts/sim`), 6 are bound by name in `SectorSimDriver`
      (`Callable(view, "...")`), `_draw_federation_ship` is called by name from
      `ShipVisuals`, and `_input` is the Godot virtual. Removing more means changing
      game code: point each caller at the helper, group by group.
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
