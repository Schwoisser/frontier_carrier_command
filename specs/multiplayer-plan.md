# Multiplayer Plan — Real-Time PvP / Co-op Tactical Battles

**Status:** IMPLEMENTED. Authored 2026-06-05; all nine work packages landed 2026-10-24.
Section 6's table carries a per-package status; §10's open decisions are now closed
and recorded inline. The sections below are kept as the design record — where the
implementation diverged from the original plan, the divergence is called out in place
rather than edited away.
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
- **The strategic war model stays single-faction for v1.** `WarStateManager`'s friendly-vs-enemy sector model does **not** support N human factions without a rewrite. v1 multiplayer is a *tactical-battle* match (skirmish on one tactical map), not a shared persistent campaign. Strategic multiplayer is explicitly deferred.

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

**Out (deferred):** shared *persistent strategic campaign* multiplayer (the N-faction `WarStateManager` rewrite); save/load of multiplayer matches; matchmaking/dedicated servers (LAN/direct-IP first); spectators; reconnect-into-running-match (resync handles desync, not late join).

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

| Surface | Why it's off in a match |
|---|---|
| Travel jump points + `_begin_jump` | `_begin_jump` unloads and reloads the sector **locally** and is not on the command path, so it reassigns unit ids on one client alone. `_travel_jps` is never built, and `_can_navigate()` refuses as a second gate. |
| Friendly base / SHOP / DRYDOCK | No base spawns, so the context buttons stay dim. Loadout is resolved pre-match. |
| STRATEGIC overlay | Overlays force-pause the sim, which stops that peer driving the tick barrier and freezes the match for **everyone**. |
| Space pause | Same reason — one player pausing would freeze every client. The key is inert in a match. |
| Resupply | One `_transport_id` shared by all players, and it draws on the strategic war state. (The transport's steering was also fixed to resolve its **own** carrier via `_carrier_for`, closing the latent per-client divergence rather than merely making it unreachable.) |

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
