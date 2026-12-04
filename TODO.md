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
- [ ] **Real-time strategic clock pacing.** `StrategicConductor.STRATEGIC_TICK_INTERVAL`
      (=600 sim ticks ≈ 20 s) drives bot movement + war production. Tune for feel.
      Also confirm the new "war breathes in real time even in single-player"
      behavior is wanted (the war no longer advances per-jump).
- [ ] **Co-located multi-carrier battle, live.** Spawn one carrier per commander,
      team colours (`C_ALLY`), per-team fog, side-elimination win/lose. Wired via
      `StrategicConductor.build_battle_spec` → `TacticalView.begin_battle` →
      `_spawn_battle_fleets` (remote N-carrier spawn). Covered headlessly by
      `TestCampaignBattle`; never seen in-app. Note it only triggers from
      `_spawn_all` (first boot), not when a commander arrives mid-session.
- [ ] **Battle teardown when the human LEAVES a co-located sector.** The persistent
      hub assumes ONE carrier crossing sectors; multi-carrier battles are per-sector
      events. Tearing down other commanders' carriers on jump-out is **unimplemented**.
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
- [ ] **Unit test for the in-system jump.** Only `MpSmoke` exercises it; the local
      `TestCarrierJump` was removed with the local implementation.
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

## Open design question

- [ ] **What is a multiplayer match?** The remote line made it a single tactical
      battle with no campaign behind it (`specs/multiplayer-plan.md` §8); the
      multi-commander plan wanted MP to be the shared campaign with bot fill.
      Today: MP = skirmish, the strategic clock and bot commanders run only in SP.

- [ ] **Multiple humans in DIFFERENT sectors under one lockstep sim.** The real-time
      clock makes the *strategic* layer one continuous lockstep sim, but *tactical*
      combat is per-sector. Decide: do all clients simulate the whole world while
      each renders only its own sector, or does the tactical sim run only for
      co-located clusters? Currently unresolved.

## Known issues / cleanup

- [x] ~~**Pre-existing test failure:** `TestCampaignProduction._test_migration_only_frigates`.~~
      Resolved: it was a **stale test** asserting pre-capital-flow behavior, not a code
      bug. Rewritten as `_test_migration_capital_flow_to_contested` to match the
      documented capital-flow migration (donor sends cheapest capital to a contested
      neighbour). Suite now fully green.
- [x] ~~`WarStateManager.start_campaign` does not reset `war_tick_count`.~~ Now resets
      it to 0 in `start_campaign` (determinism: bot/SimRandom keys fold on the tick).

## Docs to update

- [ ] `CLAUDE.md` + `docs/war-simulation.md` describe "war ticks fire 1 per jump" —
      now the war advances on the **real-time strategic clock**, not per jump. Update
      once the pacing is confirmed.
