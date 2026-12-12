# Multiplayer Plan — Real-Time PvP / Co-op Tactical Battles

**Status:** IMPLEMENTED. Authored 2026-06-05; all nine work packages landed 2026-10-24.
Section 6's table carries a per-package status; §10's open decisions are now closed
and recorded inline. The sections below are kept as the design record — where the
implementation diverged from the original plan, the divergence is called out in place
rather than edited away.
**v2 (2026-12-04):** multiplayer becomes the shared multi-commander campaign — see §11. Sections 1–10 are the v1 (skirmish) record.
**Goal:** Add same-battle real-time multiplayer to the tactical layer — 1v1, 2v2, 4v4, and co-op vs AI — where each human commands their own carrier + wings in one shared tactical map. Replace the time-acceleration control with a carrier in-system jump ability.

---

## 1. Architecture decision (locked)

**Netcode model: deterministic lockstep.** Only player *commands* cross the wire; every client runs the identical simulation in tick-lock. Chosen because it matches the "remove RNG to make it easier" direction, keeps bandwidth tiny, and scales cleanly to 8 players.

- **Tick barrier with input delay.** The sim advances on a fixed timestep. A command issued on tick `N` is scheduled to execute on tick `N + INPUT_DELAY` (≈3–5 ticks) on *every* client, so all clients have it before they simulate that tick. A client that hasn't received all peers' commands for the next tick stalls (shows a "waiting for players" indicator) rather than diverging.
- **Desync guard.** Every `STATE_HASH_INTERVAL` ticks (e.g. 30) each client hashes the canonical sim state (unit positions/hull/ordnance, ordered by id) and exchanges the hash. Mismatch ⇒ a designated **host** broadcasts a full state snapshot and all clients hard-resync.
- **Not a one-way door.** All foundational work (the command layer, fixed timestep, determinism sweep, per-player state) is reused verbatim if lockstep ever proves too fragile and we fall back to host-authoritative snapshot replication. The architecture bet is hedged at the seams.

**Determinism is therefore a hard requirement**, see §3.

---

## 2. Why this is hard, and the core constraint on parallelization

The tactical sim is a single **12,595-line file** (`scripts/ui/TacticalView.gd`) with flat imperative `input → state mutation` (no command indirection) and a single global `_units` dictionary. **Eight agents cannot edit it concurrently.**

The plan is therefore two-phase:

- **Phase 0 (serial, the bottleneck):** carve the seams — a command layer, per-player state, fixed timestep, ownership fields. Done by the **implementer agent** (with at most one helper), on `main` → `feature/multiplayer` base branch. *Nothing parallel starts until Phase 0 lands.*
- **Phase 1 (8 parallel agents):** each owns disjoint new files and/or a bounded, pre-assigned function region of `TacticalView.gd`. They work in **git worktrees** and merge through the implementer in a defined order (§7).

Good news from the codebase survey: spatial/spawn RNG is *already seeded-deterministic* (`rng.seed = hash(sector_idx)`). The only non-deterministic RNG is **combat hit/damage/evasion rolls** (~12 unseeded `randf()` sites around lines 6870–7191) plus a frame-level stealth-encounter roll (line 1571) and global mission-pick rolls in `MissionGenerator`. Determinism is a *combat + mission-pick* problem, not a whole-file rewrite.

---

## 3. Determinism strategy (RNG removal)

Replace all gameplay-affecting randomness with deterministic resolution. Cosmetic-only RNG (explosion debris angles, starfield, tracer jitter) may keep a local RNG **only if it never feeds a value read by the sim**.

- **Cannon hit chance (`_apply_cannon_damage`).** Remove the `randf() < hit_chance` gate. Two acceptable deterministic replacements (pick one in Phase 0, apply consistently):
  - **(A) Damage-scaling:** fold evasion into a damage multiplier (`effective_damage = base * hit_chance`) — every shot "hits" for a reduced amount. Cleanest, fully deterministic, no RNG at all.
  - **(B) Seeded SimRandom:** a shared deterministic RNG keyed on `(tick, attacker_id, hardpoint_index)`. Preserves the binary hit/miss feel; deterministic because the key is identical on all clients.
  - **Recommendation: (A)** for cannons (removes a whole RNG class), **(B)** for discrete events that must stay binary (crit, missile dodge, PD intercept).
- **Damage roll (`_roll_damage`).** Remove `randf() * attack_power`; use the expected value `0.5 * attack_power` (or full `attack_power`, rebalanced). Deterministic.
- **Missile/torpedo evasion, ACE crit, PD-bubble intercept.** Convert to SimRandom (B) keyed on `(tick, projectile_id)` / `(tick, unit_id)`.
- **Stealth-encounter frame roll (line 1571).** Replace with a deterministic schedule seeded from match seed.
- **`MissionGenerator` global `randf()` picks.** Seed from the match seed; the host's chosen mission/match config is part of the synchronized lobby handshake, so all clients generate identically.
- **Fixed timestep.** Convert the `_process(delta)` driver to a fixed-step accumulator (`SIM_DT = 1/30` or `1/60`). Render interpolates between sim ticks; the sim only ever advances in whole `SIM_DT` steps. This is mandatory for lockstep and removes `delta` from every gameplay computation.
- **Validation:** `tests/unit/TestDeterminism.gd` — replays the same `(seed, command log)` pair twice and asserts the canonical `compute_state_hash()` matches at tick 1 / 30 / 90 / 240. Every desync source this plan worries about (wall-clock, unseeded global RNG, `randomize()`, frame counters) also varies between two runs in one process, so the replay catches the whole class; verified by reintroducing a bare `randf_range` into the wing spawn scatter, which drops the suite from 9/9 to 5/9. The suite also guards against vacuous passes: a *different* command log must diverge, the hash must advance with the sim, and units must have spawned.

  **The second half of the §7 gate** is `tests/tools/MpMatchTest.gd`, driven by
  `tests/tools/mp_match_test.sh <mode> <players>` — N real processes, a real ENet
  connection, the real lobby handshake and the real lockstep barrier, each
  printing a state hash every 30 confirmed ticks. The script diffs every client's
  log against the host's: identical for every shared tick means the match stayed
  in lockstep. All four modes verified clean (1v1 / 2 peers, 2v2 / 4, 4v4 / 6,
  coop / 3) — zero hash mismatches, zero `DESYNC` reports, zero engine errors.
  `-- join-drop` additionally exercises peer loss: the departing peer is removed
  from the barrier and the remaining peers keep simulating (verified host
  continuing from tick 562 to 3096 after a guest left).

  > **It immediately earned its keep.** The first run desynced from tick 0. Cause:
  > `_spawn_all` spawned "my fleet first, then the other players'", so the host and
  > the client handed out *different unit ids* to the same hulls — the state hash
  > diverged and every command would have landed on a different unit. Fixed by
  > spawning every player's fleet in **roster order**, one code path with no
  > "mine" special case (`_spawn_match_fleets`). The single-process replay harness
  > cannot catch this class: it is an asymmetry *between peers*, not between runs.

  **The limit, stated plainly:** the two sims run **sequentially, in one process** (TacticalView talks to the `GameManager` / `WarStateManager` singletons, so two live instances would measure their mutual interference rather than determinism). That means it cannot catch sim logic branching on per-client state that happens to be *constant* within a process — `_local_team`, `_selected_id`, `cam_zoom`. That invariant is held by construction and by review, not by the harness. `tests/tools/MpSmoke.gd` is the manual end-to-end companion.

- **Cross-platform / cross-build bit-identity is NOT guaranteed** and was never in scope. `SimRandom` hashes integers (reproducible per build) but float accumulation in the sim is not pinned across architectures. Same-build matches only — which is the LAN/direct-IP target.

**Known non-deterministic sites surfaced by the Phase-0 review (Agent #3 must clear these):**
- `_assign_order` rolls global `randf()` for `patrol_angle` on PATROL/RECON orders (TacticalView ~10021/10026). It is now reachable *through the command path* (`SET_ORDER`), so a replayed remote order desyncs `patrol_angle` across clients. Replace with `SimRandom` keyed on `(_sim_tick, unit.id)`.
- `_apply_command` reaches `SoundManager` side-effects (`wing_order`, resupply/launch SFX) — applying a *remote* peer's command would play the local "you issued an order" cue. **Agent #8 (UI):** gate command-issued SFX to the local peer only; sim-state is unaffected (Low, not a desync).
- `_sim_tick` is a local free-running counter until **Agent #2**'s LockstepEngine takes over tick advancement (barrier-gated, discards no time). Until then it must not be treated as a synchronized clock.

**Residual non-deterministic gameplay RNG — CLEARED (Agents #5 / #7).** The sweep's hand-off list, and what was actually found and fixed:

- **Agent #5 (spawn/teams):** wing spawn / sector-reload re-form / relaunch scatter; resupply transport entry lane; the entire interceptor roll (fire/no-fire, class, offset, and its `rng.randomize()`); `_setup_jump_points` count; ESCORT-resupply intercept-frigate count; DEFEND wave flank flip + origin y-jitter.
- **Agent #7 (AI):** enemy hangar-launch craft scatter; `_maybe_stealth_encounter` JP pick / count / offsets including its `rng.randomize()`.
- **Wider than the list.** The note above claimed every `*_rng` in the `_spawn_*` mission builders was already seeded from `hash(target_sector_idx)`. Six of them were not — `_spawn_hazards`, `_spawn_intercept`, `_spawn_sweep`, `_spawn_recon`, `_spawn_escort` and `_spawn_carrier_strike_reinforcement` all called `rng.randomize()`. They now seed from `_sector_rng(salt)` / `_sector_seed()` (sector index + match seed + a per-builder salt), so every peer lays the identical battlefield and a replay of the same sector is stable.
- **What deliberately keeps a local RNG:** the two explosion-debris sites (`_spawn_impact_explosion`, `_spawn_explosion`). Cosmetic only — the values never feed a sim read.

As of this pass there is **no bare `randf()` / `randi()` / `randf_range()` / `randi_range()` / `rng.randomize()` left on any gameplay path** in `TacticalView.gd` or `MissionGenerator.gd`. `tests/unit/TestDeterminism.gd` is the regression guard (see below).

---

## 4. In-system jump ability (replaces time acceleration)

**Rip out entirely:** `_time_scale_idx`, `_TIME_STEPS`, `_time_scale()`, the `[T]` key handler (line 3262), the time-scale HUD chip (line ~4031), and `move_delta = delta * _time_scale()` (movement now uses plain `SIM_DT`).

**New ability — Carrier In-System Jump:**
- **Input:** player selects the ability, then clicks a destination on the tactical map (issued as a `CMD_CARRIER_JUMP{dest}` command — networked, so it executes deterministically on all clients).
- **Channel:** a fixed **10 s uninterruptible** windup (`CARRIER_INSYS_JUMP_CHANNEL = 10.0`). Taking fire does **not** pause or cancel it — **only the carrier's death cancels** the jump (locked decision). Channel time is measured in sim ticks, not wall-clock.
- **Resolution:** on completion, teleport the carrier **and all of that player's wings/escorts** to the chosen destination (preserve relative formation offsets around the new carrier position). Reuse `spawn_jump_fx(pos, "departure")` at origin and `("arrival")` at destination.
- **Counterplay / readability:** while channeling, draw a cyan charge ring around the carrier + a countdown chip (mirror the existing `CARRIER_JUMP` ring/chip visuals) — **visible to enemies**, so the only counter is to kill the carrier before the timer ends.
- **Cooldown:** one charge with a cooldown (e.g. 60 s) so it's a deliberate redeploy, not spam. Tunable.
- **Constraint:** ability state (channel progress, cooldown) is **sim state** (deterministic, included in the state hash), not local UI state.

---

## 5. Per-player / team state model

Today `GameManager` is a singleton holding *the* player (one carrier, one fuel pool, one wing roster, one score). Multiplayer needs N of these.

- Introduce a **`PlayerState`** container (carrier_class, hull, fuel/ordnance, wings, score, owned_mods/variants, deployed/reserve indices, jump cooldown) keyed by `peer_id` / team slot. `GameManager` becomes the registry of `PlayerState`s + match config; existing single-player call sites resolve to the local player's `PlayerState`.
- Add to `TUnit`: **`owner_peer_id: int`** and **`team: int`**. Ownership gates *command authority* ("can this peer order this unit?"); team gates *targeting/fog/friendly-fire*.

  > **As built — the team axis stayed binary.** The plan said "widen to N teams: 0..3 for 4v4". That reading of 4v4 was wrong: `NetManager.MODE_TEAMS` makes every mode **two-sided** (1v1/2v2/4v4 = two teams of 1/2/4; co-op = humans on team 0 vs the AI on team 1). So `team` keeps its existing 0/1 meaning as the **hostility axis**, and players *within* a side are distinguished by `owner_peer_id`. This turned a ~122-call-site rewrite into an additive change, and it is why single-player behaviour is unchanged rather than merely "believed unchanged".
  >
  > Two consequences fall out of keeping binary teams, both implemented:
  > - **Control, not side, picks the state machine.** A *human* carrier sits on team 1 in PvP and must run the player order AI, so `TUnit.ai_controlled` gates the `_move_friendly` / `_move_enemy` dispatch. The per-tick side ordering (team 0 then team 1) is preserved exactly, because it is observable.
  > - **`wing_idx` is offset per peer** by `PEER_WING_STRIDE = 64`. It keys `_wing_index` per side, so two teammates both holding roster wings 0..3 would otherwise collide. `TUnit.roster_idx` is the un-offset index used to resolve the `WingData` back out of the *owning* player's roster (`_wing_data_for`). Single-player is slot 0 → stride 0 → `wing_idx == roster_idx`.
- **Three questions, three helpers.** `team == 0` used to answer three different questions at once. They are now separate, because in PvP they diverge: `_is_local_unit` ("mine to command and list in my panels"), `_is_friendly_view` ("on my side"), `_fog_hidden` ("hidden from my side"). `_local_team` feeds the latter two. **`_local_team` is rendering / fog / HUD only — the sim must never branch on it**, or clients diverge. This is the one determinism rule the replay harness cannot check for you.
- **N carriers.** `_carrier_ids` maps peer → carrier unit id; `_carrier_id` stays the *local* carrier so every HUD / camera / overlay call site is untouched. `_carrier_for(u)` resolves a unit's **own** carrier — without it a teammate's bomber escorts, relaunches off, and docks on your deck.
- **Fog of war per team** (`_update_visibility`): visibility is computed **per side**, not per client — `_visible_enemy_ids` is "what team 0 sees of team 1" and `_visible_friendly_ids` is the mirror. Both already existed and are identical on every client, which is what makes them safe for the *sim* to read (targeting) as well as the view. A team-1 client renders through `_vis_set_for(_local_team)`, not by touching `_visible_enemy_ids` directly. Co-op shared vision needed no work: every friendly sensor feeds the same per-side set by construction.
- **Win/lose:** team elimination (all of a team's carriers destroyed) or HQ capture if the strategic layer is in scope (out of scope for v1 — see §8).
- **The strategic war model stays single-faction for v1.** `WarStateManager`'s friendly-vs-enemy sector model does **not** support N human factions without a rewrite. v1 multiplayer is a *tactical-battle* match (skirmish on one tactical map), not a shared persistent campaign. Strategic multiplayer is explicitly deferred. *(Superseded for v2 — §11.)*

---

## 6. The eight work packages

Each package lists **owned surface** (files / function regions), **scope**, and **depends-on**. Regions are disjoint by design; shared files note their bounded function set. Everything depends on Phase 0.

All nine packages are **landed**. Status is noted per row; where a package's
delivered shape differs from the scope written here, the difference is described
in the row.

| # | Package | Owned surface | Scope |
|---|---------|---------------|-------|
| **0** | ✅ **Foundational seams** *(implementer, serial)* | `TacticalView.gd` (cross-cutting), new `CommandData.gd` | Command layer (`_apply_command(cmd)` dispatcher; route ALL input mutations through it), fixed-timestep accumulator, `owner_peer_id`/`team` on TUnit, `PlayerState` skeleton, section anchors so Phase-1 agents have stable region markers. **Blocks everything.** |
| **1** | ✅ **Netcode transport + lobby** | NEW: `NetManager.gd` (autoload), `LobbyScreen.tscn/.gd`; small edits to `Main.gd` (add `LOBBY` state) | ENet host/join, peer lifecycle, team assignment, match-mode select (1v1/2v2/4v4/coop+difficulty), match seed, ready handshake → start. Connection-lost handling. |
| **2** | ✅ **Lockstep tick engine + command sync** | NEW: `LockstepEngine.gd`; the Phase-0 fixed-step hook in `TacticalView._process` | Tick barrier, input-delay command scheduling, `@rpc` command broadcast/receive, command (de)serialization, stall-on-missing-input, state-hash exchange + host-snapshot resync. |
| **3** | ✅ **Determinism sweep** | `TacticalView.gd` combat regions (`_update_weapons` 6663–6732, firing/hit 6733–7000, `_advance_projectiles` 7001–7400), stealth roll (1571); `MissionGenerator.gd` picks | Implement §3: remove combat RNG (strategy A/B), seed mission picks, deterministic stealth schedule. NEW: `SimRandom.gd` helper. Owns the determinism test harness with the tester. |
| **4** | ✅ **Per-player / team state** | `GameManager.gd`, TUnit ownership fields (consumes Phase-0), `_update_visibility` (1661–1795) | Implement §5: `PlayerState` registry, command-authority checks, per-team fog. |
| **5** | ✅ **Multiple carriers + teams + spawn + win/lose** | `TacticalView.gd` spawn regions (`_spawn_all` 4117, carrier spawn 4593–4623), `_draw_unit` team-color routing, new win-condition check in `_process` mission block | N team-based carrier spawn positions, team palette (extend `C_*`), friendly-fire policy, team-elimination victory. |
| **6** | ✅ **In-system jump ability** | `TacticalView.gd` time-accel sites (694–698, 1653, 2481–2487, 3262, 4031–4033) + `_move_carrier` (5404–5441) + new jump ability region; HUD button | Implement §4: remove time-accel, add jump command + 10s channel state machine + fleet teleport + FX + ring/chip HUD. |
| **7** | ✅ **AI for co-op vs AI** | `TacticalView.gd` enemy AI regions (`_capital_ai_step` 5144–5274, enemy wing AI 5941–6240, enemy hangar 5737–5850) | Make enemy AI deterministic (consumes §3). Co-op: AI commands the enemy team; difficulty scaling. AI decisions are deterministic so all clients compute them identically (no AI-command broadcast needed). |
| **8** | ✅ **Multiplayer UI / HUD** | `TacticalView.gd` `_draw_hud` MP additions (2407–2720), new net-status overlay | Team rosters, per-player resource bars, latency/lockstep-stall indicator, co-op shared-vision blips for teammates, connection-lost UI, lobby polish. |

**Conflict-avoidance rules for Phase 1:**
- Agents **3, 5, 6, 7, 8** all touch `TacticalView.gd`. Their function regions are disjoint (see table), but the implementer must integrate in the order in §7 and resolve the inevitable adjacent-line conflicts.
- Each agent works in an **`isolation: "worktree"`** so abandoned attempts auto-discard and branches stay independent.
- Agents **1 and 2** are almost entirely new files — lowest conflict risk, can start the instant Phase 0 lands.

---

## 7. Integration & merge order (implementer agent)

The implementer owns Phase 0, then collects Phase-1 branches in **dependency order** (each merged + the project run/smoke-tested before the next):

1. **Phase 0** → `feature/multiplayer` (base).
2. **#4 per-player state** (everything reads ownership/team).
3. **#3 determinism sweep** (lockstep depends on it).
4. **#2 lockstep engine** + **#1 netcode/lobby** (the transport).
5. **#5 carriers/teams/spawn** + **#6 jump ability** (gameplay features).
6. **#7 AI** (co-op).
7. **#8 UI/HUD** (last — depends on all gameplay state existing).

At each step: run the determinism harness (§3) and a 2-client local smoke test. A merge that breaks the state-hash equality is rejected until fixed.

---

## 8. Scope boundaries (v1)

**In:** tactical-battle skirmish multiplayer (1v1/2v2/4v4/coop-vs-AI) on a single tactical map; deterministic lockstep; jump ability; team/ownership; lobby.

**Out (deferred):** shared *persistent strategic campaign* multiplayer — **now decided for v2, see §11** (no N-faction rewrite needed: the two-sided multi-commander campaign carries it); save/load of multiplayer matches; matchmaking/dedicated servers (LAN/direct-IP first); spectators; reconnect-into-running-match (resync handles desync, not late join).

---

## 8b. As built — where the implementation diverged from this plan

Four notable divergences, each already described in place above but collected
here so a reader of the original plan isn't misled:

1. **Teams stayed binary (§5).** Every mode is two-sided, so `team` 0/1 remains the hostility axis and `owner_peer_id` separates players within a side. `TUnit.ai_controlled` carries the "who drives this" distinction the plan expected `team` to carry.
2. **Determinism went all-SimRandom (§3).** Strategy A (damage-scaling) was dropped; the binary hit/miss read is load-bearing for combat feedback.
3. **The determinism sweep was larger than scoped (§3).** Six mission builders called `rng.randomize()` despite the Phase-0 note saying all `*_rng` instances were already sector-seeded.
4. **Per-player rosters are generated, not synced.** `GameManager.generate_skirmish_roster(seed, slot)` mints every player's fleet deterministically from the shared match seed, so no roster crosses the wire. Pilot skill is pinned to `SKIRMISH_PILOT_SKILL = 3`: `_skill_mult` spans 0.33×–1.67×, so an unpinned roll would decide a PvP match on a seed draw before the first shot. Campaign roster generation is untouched.

**Campaign surfaces suppressed in a match.** A networked match is one tactical
battle on one map, so the persistent-hub furniture is switched off rather than
left half-working — several of these were desyncs, not just dead UI:

> **v2 note:** this table is the *skirmish* rule now. Every gate below reads
> `_mp_skirmish()` (match **and** `NetManager` kind SKIRMISH), not `_mp_active()`,
> so a campaign match keeps the furniture — see §11.5 for the v2 row-by-row rule.
> Only the Space-pause row is still gated on `_mp_active()` and so applies to
> both kinds.

| Surface | Why it's off in a match |
|---|---|
| Travel jump points + `_begin_jump` | *Original reason:* `_begin_jump` unloaded and reloaded the sector **locally**, off the command path, reassigning unit ids on one client alone. **v2 (WP2):** `_begin_jump` is now only a validator that submits `TRAVEL_JUMP` (§11.4), and the sector swap it used to do is `_travel_in_place`, run by the driver. A skirmish still builds no `_travel_jps` (`_spawn_sector_contents` gates on `_mp_skirmish()`) and `_can_navigate()` refuses as a second gate. |
| Friendly base / SHOP / DRYDOCK | No base spawns in a skirmish (same `_mp_skirmish()` gate in `_spawn_sector_contents`), so the context buttons stay dim. Loadout is resolved pre-match. A campaign match **does** spawn it — §11.9 hazard 7. |
| STRATEGIC overlay | *Original reason:* overlays force-paused the sim, which stopped that peer driving the tick barrier and froze the match for **everyone**. **v2:** `_overlay_pauses_sim()` is `not _mp_active()`, so no overlay pauses any match; the STRATEGIC button is simply inert in a skirmish (`if not _mp_skirmish()` in `_input`) because there is no strategic layer to show. |
| Space pause | Still the original reason, and still `_mp_active()`: one player pausing would freeze every client, so the key is inert in **both** match kinds. |
| Resupply | It draws on the strategic war state; `_can_call_resupply` returns false under `_mp_skirmish()`. (Runs are now per commander, see §11.5.) (The transport's steering was also fixed to resolve its **own** carrier via `_carrier_for`, closing the latent per-client divergence rather than merely making it unreachable.) |

`_process` additionally refuses to honour `_paused` / `_overlay_active` while
the lockstep engine is live — a backstop so no future overlay can strand the
barrier by accident.

**Known gaps, deliberately left (all pre-existing scope boundaries from §8):**

- **Desync resync is still a stub.** `LockstepEngine._request_resync()` logs and warns; the host-snapshot hard-resync is not implemented. A detected desync surfaces loudly but does not self-heal.
- **A dropped peer ends the match** rather than vote-pausing. The barrier drops the peer so it cannot deadlock, and the HUD shows a sticky `DISCONNECTED` / `CONNECTION LOST` banner.
- **No save/load of a networked match, no spectators, no late join, no reconnect.**
- **Mid-match shop / drydock / loadout overlays are outside the command path.** A skirmish resolves loadout pre-match; the overlays are campaign surfaces.

## 9. Risk & MR-slicing note

This is, by nature, the opposite of a clean small slice — it's a large mixed change touching combat math, state model, and netcode. Per the team's MR rules it must **not** land as one PR into `dev`:

- Each work package = its own branch/PR into the long-lived **`feature/multiplayer`** integration branch (not `dev`), reviewed at integration-branch (cheap) rigor.
- **High-risk, mandatory human review** (one-way-door / data-shape / correctness-critical): **#0 seams**, **#3 determinism sweep**, **#2 lockstep engine**, **#4 state model**. Run `/code-review` (and `/security-review` on the netcode RPC surface) before the human looks.
- **Medium (one human + AI pre-review):** #5, #6, #7.
- **Low (AI review + self-merge):** #8 UI, lobby polish.
- The `feature/multiplayer` → `dev` → `main` promotion is where release-grade scrutiny belongs, on the assembled whole — not on each parallel slice.

---

## 10. Decisions still open (confirm before Phase 1)

All five are now **closed**. Recorded here as the decision log:

- **Determinism strategy A vs B** — **B (SimRandom) everywhere**, not the recommended A/B split. The binary hit/miss feel turned out to be load-bearing for how combat reads (a miss draws an overshoot tracer; damage-scaling would have silently deleted that tell), and once `SimRandom` existed, keying the cannon gate on `(tick, attacker, hardpoint, defender)` cost nothing extra. Per-purpose salts (`_SALT_CANNON_HIT`, `_SALT_CANNON_DMG`, …) keep rolls that share a key tuple from correlating.
- **Sim tick rate** — `SIM_DT = 1/30`, as recommended.
- **Transport** — LAN / direct-IP ENet, as recommended. No relay / NAT punch.
- **Jump cooldown / range** — `CARRIER_INSYS_JUMP_COOLDOWN = 60 s`, `CARRIER_INSYS_JUMP_RANGE = 7000 px`. A click past the ring is **clamped onto it**, not rejected — an ability that silently eats an order is worse than one that does the sensible nearby thing.
- **Friendly fire** — **OFF**, in both co-op and PvP. Targeting only ever picks the opposing side (`_find_target_for_weapon` resolves `target_team` as the attacker's opposite), so this is the existing behaviour rather than an added rule. Revisit only with a deliberate design reason; turning it on means auditing every auto-fire trigger.

---

## 11. v2 — campaign multiplayer (decided 2026-12-04)

**Decision.** A multiplayer match is the **shared multi-commander campaign** (humans + bot
commanders on two sides, travelling the war map, real-time strategic clock), not a one-off
skirmish. This reverses the v1 scope boundary in §8 and the "strategic war model stays
single-faction" bullet in §5. The two-sided `WarStateManager` is kept: the multi-commander
campaign already runs N commanders per side on it, so no N-faction rewrite is needed.

### 11.1 Humans in different sectors: every client simulates every live sector

Each strategic sector is its own tactical map, so two humans can be fighting in different
places at once. **Chosen: every client runs every *live* sector in lockstep and renders only
the one holding its own carrier.**

- A sector is **live** while at least one human commander's carrier is in it. Live sectors run
  the full tactical sim.
- Every other sector keeps today's campaign behaviour: bots there resolve off-screen through
  `StrategicConductor` / `AbstractCombat`, which is already deterministic.
- The number of live sectors is therefore at most the number of humans (≤ 8).

**Rejected alternatives:**

| Option | Why not |
|---|---|
| Keep humans together (shared route / follow-the-leader / one battle at a time, as Total War co-op does) | Total War can do it because its campaign is turn-based. Ours runs on a real-time clock, and tying fleets together stops it being a campaign. |
| Host simulates sectors with a single human; clients receive streamed state | A second netcode model next to lockstep: state streaming at 30 Hz, a host round trip on every command, a mid-battle handoff whenever a second human enters or leaves, and the replay/state-hash checks no longer cover those sectors. Planetary Annihilation is server-authoritative, but for the *whole* game on a purpose-built engine. No precedent mixes the two per sector. |

**Precedent:** lockstep with the whole world on every client is the standard RTS model
(StarCraft, Age of Empires, Supreme Commander), and Sins of a Solar Empire runs many star
systems in real time on every client. This is the closest analog to what we are building.

### 11.2 Sim structure: one tactical-sim host per live sector

Today `TacticalView` is one node holding one sector (`_units`, projectiles, fog sets, mission
state), and travel swaps it in place (`_unload_sector` → `_load_sector`). v2 needs K of these
at once.

- **First cut: one `TacticalView` instance per live sector.** Only the local player's instance
  is visible and takes input; the others run headless (hidden, no input, no camera). This is
  how the test suites already drive the sim (mounted with `set_process(false)`, stepped via
  `sim_step_once`), so stepping an instance from outside is proven.
- **Later, if profiling or the local-only leaks demand it:** extract the sim state out of
  `TacticalView` into a per-sector sim object and keep a single view.
- **Hidden instances must not produce local feedback.** Notifications, sounds, camera moves and
  overlays in a hidden instance must stay silent. Most of these are already gated on
  `u.id == _carrier_id` / `_is_local_unit`; audit the rest.
- **Unit ids are per instance.** Anything that crosses sectors (state hash, kill ledgers,
  `BattleResult`) keys on `(sector_idx, unit id)`.

### 11.3 Tick order (one lockstep tick)

A single driver, not `TacticalView._sim_step`, owns the global order so every client agrees:

1. Apply this tick's confirmed commands, routed to the instance that owns the unit, or to the
   strategic layer for strategic commands.
2. Step each live sector instance once, in **ascending `sector_idx`**.
3. If `tick % StrategicConductor.STRATEGIC_TICK_INTERVAL == 0`, advance one strategic round.
   This happens **once per tick**. Today the call lives inside `TacticalView._sim_step` behind
   `not _mp_active()`; it moves to the driver.
4. Process sector transitions queued this tick (§11.4) in a fixed order.

The state hash (§1 desync guard) becomes `StrategicConductor.compute_strategic_hash()` folded
with each live instance's `compute_state_hash`, in sector order.

### 11.4 Sector transitions are lockstep commands

This is why v1 suppressed travel in a match: `_begin_jump` unloads and reloads the sector on
one client only (§8b). In v2 every transition goes through the command path and runs on
every client on the same tick.

- **Travel jump.** A new `CommandData` kind, `TRAVEL_JUMP(carrier, dest_sector)`, replaces the
  local `_begin_jump` path in a match.
- **Human enters a sector.**
  - If the sector isn't live: create its instance, spawn the sector from its deterministic
    seed plus the current war state, and add every commander already there (bots included),
    via `BattleSpec`.
  - If the sector is already live: add the arriving carrier and wings to the running instance
    without touching what's there. This is the mid-session-arrival path.
- **Bot commander enters a live sector.** It joins that instance the same way. A bot moving
  between non-live sectors stays abstract.
- **Human leaves a sector.** Remove the carrier and its owned units, and write hull, wings and
  pilots back to its `PlayerState`. If no human is left, the sector stops being live: settle it
  into the war state through `BattleResult`, hand any unresolved fight to `AbstractCombat`,
  and free the instance. This also closes the single-player TODO "battle teardown when the
  human leaves a co-located sector".
- **Arrival spawn positions** come only from synced state (jump point, sector seed, SimRandom
  keyed on tick and owner id), never from a client-local roll.

### 11.5 Campaign surfaces in a match (revisiting §8b's table)

| Surface | v2 rule |
|---|---|
| Travel jump points | On — through `TRAVEL_JUMP` (§11.4). |
| STRATEGIC overlay | On, but **non-pausing** in a match. Mission designation becomes a command. |
| Friendly base / SHOP / DRYDOCK / LOADOUT | On, non-pausing. Every mutation (purchase, repair, loadout change, upgrade) becomes a command, re-gated at apply time on the issuer's own dock (`_base_service_allowed`). Repair costs war ticks, which is a shared resource, so it must be synced. **Both sides** — a sector holds the base of whichever side controls it (§11.9 hazard 7, closed 2026-12-12). |
| Space pause | Stays inert in a match: one player pausing would freeze everyone. |
| Resupply transport | Per carrier, not one shared `_transport_id`. **Done (2026-12-04):** `_resupply_runs` holds one owner-stamped run per commander; the transport docks with its caller's carrier and refills that commander. WP4a: on in a campaign match, off in a skirmish (`_mp_skirmish()`); allowed from a sector the caller's side holds. |
| Kill streaming | Already on the sim tick (`_war_flush_timer` inside `_sim_step`). In v2 every live instance flushes into the shared war state, which stays deterministic because instances step in sector order (§11.3). |

### 11.6 Performance budget

At 4v4 scale one tactical sector costs about 14 ms per sim tick (see the `perf(mp)` commits),
against a 33 ms tick at `SIM_DT = 1/30`. The worst case is several humans in several busy
sectors at once.

- **Measure first.** Add a profiling run with 2 and 4 live sectors.
- **If it doesn't fit,** there are deterministic levers: stagger expensive subsystems across
  sectors (e.g. visibility every other tick per sector), or cap live sectors.
- **Never base LOD on "which sector I am looking at".** That is client-local and desyncs.

### 11.7 Work packages (order)

1. **Driver + multi-instance host.** Step K `TacticalView` instances in sector order and move
   the strategic round to the driver. Single-player keeps K = 1, so behaviour is unchanged.
   Guard with the existing determinism harness extended to two instances.
2. **Transitions as commands** (§11.4): `TRAVEL_JUMP`, enter/leave, mid-session arrival,
   teardown into `BattleResult`.
3. **Campaign surfaces as commands** (§11.5).
4. **Lobby → campaign boot.** Seats from the lobby feed
   `GameManager.start_multi_commander_campaign(sector_count, seed, seats)`, with bots filling
   empty slots. Lift the `not _mp_active()` gates on the strategic clock and bot commanders.
   **WP4a done (2026-12-04):** the lobby has a KIND picker (CAMPAIGN default, SKIRMISH =
   v1 unchanged) and a BOTS/SIDE picker. The host finalizes seats
   (`NetManager.build_seats`: humans in roster order, then bot fill per side; coop keeps
   side 0 human-only) and ships `(seed, roster, kind, seats)` in `_begin_match`; every client
   runs `NetManager.boot_match_state` → `start_multi_commander_campaign`. The root view boots
   its local commander's sector from `build_sector_spec` and `_boot_campaign_instances`
   spawns every other human's sector, so each sector boots identically whether it is root or
   hidden. Campaign surfaces gate on `_mp_skirmish()` (match AND skirmish kind) instead of
   `_mp_active()`; Space pause, the MP panel and overlay pausing stay on `_mp_active()`.
   Guard: `TestCampaignMatch` (two simulated clients) and
   `mp_match_test.sh campaign 2`. **WP4b (host save / resume) is next;** until then no
   client writes a campaign save in a match.
5. **State hash over strategic + all live sectors; profiling run.** Then `mp_match_test.sh`
   extended to a campaign run where peers split into different sectors.
   **Hash part done:** `SectorSimDriver.compute_state_hash()` folds
   `StrategicConductor.compute_strategic_hash()` (only while `_strategic_live()`) with each
   instance's `(_current_sector_idx, compute_state_hash())` in sector order.
   **Split-sector harness part done:** `MpMatchTest._plan_travel` makes the host travel at
   `TRAVEL_AT_TICK` to the first neighbour no human holds, so a second instance spawns
   mid-match on every client, and `_report` checks `instance_count() >= _expect_instances`.
   **Still open:** the profiling run with 2 and 4 live sectors (§11.6). `tests/perf/MpPerfBench.gd`
   measures a match at 4v4 scale but stands up a single `TacticalView`, so there are no
   numbers for K > 1 instances per tick.

### 11.8 Decisions (2026-12-04)

- **Skirmish mode: kept, not the default.** The lobby defaults to campaign; the v1
  single-battle skirmish stays as a selectable mode.
- **Host save: in, as its own step after the lobby boot works (WP4b).** Only the host writes
  the campaign save; clients never save campaign state. Resume = the host loads the save in
  the lobby and the same number of humans rejoin before start; seats map to saved commanders
  by seat order, not by ENet peer id (peer ids change every session).
- **Late join / reconnect: out for now** (overkill). A dropped peer still ends the match; the
  host save is the recovery path.
- **Desync resync:** still a stub; out for now, same reason.

### 11.9 Corrections and hazards found building WP1 + WP3 (2026-12-04)

**Spec corrections (as built):**
- **Driver:** `scripts/sim/SectorSimDriver.gd`, owned by the first `TacticalView`, which becomes
  the host. Hidden instances are tree siblings. `LockstepEngine` is unchanged; the driver
  exposes the same surface as a view.
- **Command routing:** unit ids are per instance, so a command has to name its sector.
  **Done in WP2:** `CommandData.sector_idx` (wire field `"q"`, default `-1`) is stamped by
  `TacticalView.submit_command` with the issuing view's `_current_sector_idx`, and
  `SectorSimDriver._route` sends the command to `instance_for_sector(cmd.sector_idx)` —
  dropping it when that sector is no longer live. The old "match `cmd.peer_id` against each
  instance's `_carrier_ids`" rule survives only as the `sector_idx < 0` fallback (tests and
  hand-built commands); with one live instance the route is that instance either way.
- **Strategic round timing:** it runs at the *end* of the tick (after every instance steps), one
  tick later than the old in-`_sim_step` call.
- **Strategic hash:** folded into the combined hash only while the strategic layer is live, so
  leftover campaign state doesn't raise false desyncs in a skirmish.
- **Sector identity:** co-location and battle specs key on the instance's own
  `_current_sector_idx`, not `GameManager.current_sector_idx`.
- **Spawning a hidden instance:** `spawn_instance(sector, spec)` must always get a `BattleSpec`.
  With `null` it spawns a copy of the local fleet and shares `WingData` with the host (tests
  only).

**Hazards found while building WP1 + WP3.** Status as of 2026-12-12: 1, 2, 3, 4, 6, 7 and 8
are closed; 5 is a deliberate design call, not a bug. **Nothing on this list is open.**
Hazard 7's last sub-item (side 1 has no base) closed 2026-12-12; hazards 1–3 closed
2026-12-04 — see the note after the list.
1. ~~**Mission resolution is local-player and UI-driven.**~~ `_resolve_mission_consequences` and
   `GameManager.apply_mission_outcome` credit the local player and save; debrief *dismissal*
   (a local click) changes sim state. Needs a command or a UI-independent auto-resolve.
2. ~~**`GameManager.designated_mission` is the local player's.**~~ `_ready` / `_load_sector` adopt
   it, so clients would give one sector different missions. Bind missions per commander. WP3
   keeps only `(sector, type)` for a remote commander.
3. ~~**`_carrier_id` is per-client but some sim logic keys on it:**~~ CARRIER DESTROYED →
   `_end_mission`, scramble on hull loss, resupply, jump notif/camera. In a bot-only instance it
   points at a bot. Must become owner-relative.
4. ~~**Feedback outside the driver window isn't muted.**~~ **Closed (WP2).** Every call site of
   `spawn_jump_fx` now sits inside a function the driver invokes through `_run_feedback_safe`:
   `_travel_in_place` (and `_load_sector`, which only it calls), `depart_commander`,
   `admit_traveler`, `place_traveler` and `settle_and_release` are each wrapped in
   `SectorSimDriver.process_transitions` / `_travel`; `_resolve_insys_jump` hangs off
   `_tick_insys_jumps` inside `_sim_step`, and `_sync_co_located_battle` is wrapped in
   `sim_step_once`. `_run_feedback_safe` mutes `SoundManager` for the duration when the view is
   hidden; the `_jump_fx` entry itself is harmless because a hidden instance has
   `visible = false` (`set_hidden_instance`) and never draws.
5. **SimRandom keys collide across instances** (same tick, per-instance unit ids), so rolls in
   different sectors correlate. Not a desync. Folding `sector_idx` into keys fixes it but
   changes single-player sequences. **Deliberately partial — the split as it stands:**

   *Fold in the sector (no cross-instance correlation):*
   - the stealth-encounter frame roll — `mix([_sim_tick, _SALT_STEALTH_ENC, _current_sector_idx])`;
   - the base-dock replenish roll — `mix([_SALT_BASE_DOCK, match_seed, campaign_seed,
     _current_sector_idx, _sim_tick, pid])`;
   - everything keyed on `_sector_seed()`, which folds `_SALT_MISSION_BUILD`,
     `NetManager.match_seed`, `WarStateManager.campaign_seed`, the mission's target sector and
     `_current_sector_idx`: the stealth-encounter jump-point pick, wing spawn scatter, ambient
     jump points, ambient and mission enemy fleets, the resupply lane, DEFEND waves and every
     mission builder (SWEEP ambush, DEFEND / BATTLE / RELIEVE / ESCORT_RESUPPLY /
     LOGISTIC_STRIKE layouts, RELIEVE triage) and the starfield.

   *Deliberately do not (correlation, not a desync — changing them would shift every
   single-player and determinism-harness sequence):*
   - the per-shot combat keys, `mix([_sim_tick, attacker.id, hp_index, defender.id])` plus the
     `_SALT_CANNON_HIT` / `_SALT_CANNON_DMG` / `_SALT_CANNON_MISS` / `_SALT_ACE_CRIT` salts;
   - the projectile keys, `mix([_sim_tick, pid, target.id])` plus `_SALT_PROJ_EVADE` /
     `_SALT_PROJ_DMG`, and the PD-bubble intercept `mix([_sim_tick, pid, pdc.id,
     _SALT_PD_INTERCEPT])`;
   - `_SALT_PATROL_ANGLE` (`mix([_sim_tick, unit.id, …])`) and the enemy-hangar launch
     scatter `mix([_SALT_ENEMY_LAUNCH, _sim_tick, c.id])`.
6. ~~**`_strategic_live()` reads the overlay state (client-local).**~~ **Closed (WP4a):** in a
   match it returns `NetManager.is_campaign()` and never reads the overlay; single-player
   keeps the overlay check (overlays still pause SP).
7. ~~**Campaign surfaces in a match.**~~ **Closed (WP4a), except the side-1 base:**
   - The friendly base spawns in a campaign match (the furniture gate is skirmish-only).
     Docking is per commander (`_docked_at_base` is pid-keyed; `_commander_at_friendly_base`)
     and the free heal/refill runs for every human in the instance, with a
     SimRandom-keyed pilot roll (`GameManager.replenish_roster_at_base(roster, key)`)
     instead of `randomize()`.
   - `SaveManager.save_game()` is a no-op in a match (host save is WP4b).
   - `DRYDOCK_REPAIR`, `LOADOUT_COMMIT` and every campaign command except
     `DESIGNATE_MISSION` re-check the issuer's dock in `_apply_command`
     (`_base_service_allowed`).
   - `WarStateManager._is_exempt` ignores the client-local `current_sector_idx` in a match;
     only the synced `occupied_sectors` exempt.
   - Resupply is side-aware: a commander may call it from a sector its own side holds.
   - ~~**Side 1 has no base.**~~ **Closed (2026-12-12) — a sector holds the base of whichever
     side controls it.** Before: `_spawn_friendly_base` placed one only where
     `SectorData.has_friendly_base()` (`control == FRIENDLY`) and `_commander_at_friendly_base`
     returned false outright when `CampaignCmds.side_of(pid) != 0`, so a side-1 human could fly,
     fight, travel (`TRAVEL_JUMP`), designate missions and call resupply, but never dock —
     `_base_service_allowed` silently dropped all eight of `SHOP_BUY_WING`, `SHOP_BUY_MOD`,
     `SHOP_REFIT`, `ARMORY_APPLY`, `LOADOUT_SET_WING`, `LOADOUT_COMMIT`, `CARRIER_UPGRADE`,
     `DRYDOCK_REPAIR`, and its roster and hull could only degrade over a match.

     As fixed, with the three decisions called out because each had alternatives:
     - **Spawn rule: mirror the control enum, nothing else.** `_spawn_sector_base` maps
       `control` through `_side_control(side)` — `FRIENDLY` → side 0, `ENEMY` → side 1,
       `CONTESTED` → neither. `SectorControl` is absolute rather than viewer-relative and its
       values are mutually exclusive, so at most one base exists in a sector and the rule needs
       no "does a side-1 commander exist" condition (which would have made sim state depend on
       roster composition). Side 1 opens the campaign with a base for the same structural
       reason side 0 does: `SectorMapGenerator` gives the enemy origin `ENEMY` control exactly
       as it gives HQ `FRIENDLY`.
     - **Still not a unit.** The base was never a `TUnit` and still is not: it is `_base_pos`
       plus the new `_base_side`, derived from the sector index and that sector's control value
       and nothing else. It mints no id and never enters `_units`, so the "where in the spawn
       sequence is it minted" hazard — real for anything that *does* take an id, see
       `_spawn_match_fleets` — does not arise. Keeping it that way was the cheapest way to
       guarantee identical id assignment on every client.
     - **Gates are side-relative, not side-0-special-cased.** `_commander_at_friendly_base(pid)`
       compares `side_of(pid)` against `_base_side`, so one code path serves both sides;
       `_base_service_allowed`, the free dock replenish and the SHOP / DRYDOCK buttons all
       inherit it. `CampaignCommands` needed no change: its eight mutators were already pure
       functions of the issuing commander's own state.

     Rendering draws the base only to the side that owns it (`_base_side == _local_team`, a
     render-only branch). The other side's base is inert furniture with no hull, so drawing it
     would promise an interaction that does not exist. **Single-player is unchanged**: the lone
     commander is side 0, so every gate answers exactly as before, and the side-1 base that now
     exists in `ENEMY` sectors is never drawn, never docked at, and reads no RNG.
     Guards: `TestCampaignCommands._test_base_is_side_relative` and
     `_test_base_services_reach_an_enemy_side_commander`.
8. ~~**`mp_match_test.sh` can fail spuriously**~~ **Closed (WP4a):** it compares only the
   common prefix of the hash logs.

**How hazards 1–3 were closed:**
- **Per-commander missions.** `PlayerState.designated_mission` (runtime-only) keeps the full
  `MissionData` for remote commanders; the local designation is mirrored into the registry.
  **Pick rule:** an instance adopts the designation of the lowest-owner-id *human* commander
  who is in the sector and whose designation targets it (`_adopt_designated_mission`). That
  commander is `_mission_owner`. Without one, the owner is the lowest-id human in the instance;
  a bot-only instance has no owner and credits no one.
- **UI-independent resolution.** The end timer in `_sim_step` calls `_resolve_mission()`, which
  credits the owner (`GameManager.credit_mission_for`), records each human participant's hull
  (`apply_mission_outcome(hull, debrief, pid)`; only the local pid saves), and clears the owner's
  designation. The debrief overlay is display-only; dismissal just closes it. Hidden instances
  resolve the same way without an overlay. Team-elimination and battle outcomes are the owner's
  side, so every client agrees on `_mission_state`; only the banner colour is local.
- **Owner-relative carrier logic.** CARRIER DESTROYED, CARRIER_STRIKE reinforcement anchoring,
  DEFEND contact, RECON seeding and `_carrier_for`'s fallback use the owner's carrier. Scramble
  and resupply act per commander. `_carrier_id` remains for camera, HUD, notifs and input.
