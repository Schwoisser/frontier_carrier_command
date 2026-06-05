# Multiplayer Plan — Real-Time PvP / Co-op Tactical Battles

**Status:** Design spec (pre-implementation). Authored 2026-06-05.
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
- **Validation:** a debug "run two local sims from the same seed + command log, assert identical state hash at tick K" harness (tester agent) is the determinism regression test.

**Known non-deterministic sites surfaced by the Phase-0 review (Agent #3 must clear these):**
- `_assign_order` rolls global `randf()` for `patrol_angle` on PATROL/RECON orders (TacticalView ~10021/10026). It is now reachable *through the command path* (`SET_ORDER`), so a replayed remote order desyncs `patrol_angle` across clients. Replace with `SimRandom` keyed on `(_sim_tick, unit.id)`.
- `_apply_command` reaches `SoundManager` side-effects (`wing_order`, resupply/launch SFX) — applying a *remote* peer's command would play the local "you issued an order" cue. **Agent #8 (UI):** gate command-issued SFX to the local peer only; sim-state is unaffected (Low, not a desync).
- `_sim_tick` is a local free-running counter until **Agent #2**'s LockstepEngine takes over tick advancement (barrier-gated, discards no time). Until then it must not be treated as a synchronized clock.

**Residual non-deterministic gameplay RNG outside Agent #3's region (found during the #3 sweep — the OWNING agent must convert these to SimRandom or they WILL desync):**
- **Agent #5 (spawn/teams):** player wing reconcile/launch spawn-position scatter (`TacticalView` ~4651/4752/4827); resupply transport spawn-y + interceptor spawn/type/offset (~9932/9963-9967, and a `rng.randomize()` at ~9969 that makes the interceptor fully non-deterministic); `_setup_jump_points` count `randi_range(2,3)` (~10349); ESCORT-resupply intercept-frigate count `randi_range(2,3)` (~12190); DEFEND wave-2 flank flip + wave-origin y-jitter (~12527/12533).
- **Agent #7 (AI):** enemy hangar-launch craft position scatter (`TacticalView` ~5939-5940); `_maybe_stealth_encounter` JP pick/count/offsets (~12583/12587) including a `rng.randomize()` at ~12584.
- Every `*_rng` seeded from `hash(target_sector_idx)` (starfield, hazards, `_spawn_*` mission builders, RELIEVE triage) is ALREADY deterministic — leave those. Only the bare-global and `randomize()` sites above are the risk.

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
- Add to `TUnit`: **`owner_peer_id: int`** and **`team: int`** (today `team` is binary 0/1 — widen to N teams: 0..3 for 4v4, with team-vs-team hostility). Ownership gates *command authority* ("can this peer order this unit?"); team gates *targeting/fog/friendly-fire*.
- **Fog of war per team** (`_update_visibility`): each client computes visibility for *its* team (co-op = shared team vision). The visibility set is local/derived, not networked.
- **Win/lose:** team elimination (all of a team's carriers destroyed) or HQ capture if the strategic layer is in scope (out of scope for v1 — see §8).
- **The strategic war model stays single-faction for v1.** `WarStateManager`'s friendly-vs-enemy sector model does **not** support N human factions without a rewrite. v1 multiplayer is a *tactical-battle* match (skirmish on one tactical map), not a shared persistent campaign. Strategic multiplayer is explicitly deferred.

---

## 6. The eight work packages

Each package lists **owned surface** (files / function regions), **scope**, and **depends-on**. Regions are disjoint by design; shared files note their bounded function set. Everything depends on Phase 0.

| # | Package | Owned surface | Scope |
|---|---------|---------------|-------|
| **0** | **Foundational seams** *(implementer, serial)* | `TacticalView.gd` (cross-cutting), new `CommandData.gd` | Command layer (`_apply_command(cmd)` dispatcher; route ALL input mutations through it), fixed-timestep accumulator, `owner_peer_id`/`team` on TUnit, `PlayerState` skeleton, section anchors so Phase-1 agents have stable region markers. **Blocks everything.** |
| **1** | **Netcode transport + lobby** | NEW: `NetManager.gd` (autoload), `LobbyScreen.tscn/.gd`; small edits to `Main.gd` (add `LOBBY` state) | ENet host/join, peer lifecycle, team assignment, match-mode select (1v1/2v2/4v4/coop+difficulty), match seed, ready handshake → start. Connection-lost handling. |
| **2** | **Lockstep tick engine + command sync** | NEW: `LockstepEngine.gd`; the Phase-0 fixed-step hook in `TacticalView._process` | Tick barrier, input-delay command scheduling, `@rpc` command broadcast/receive, command (de)serialization, stall-on-missing-input, state-hash exchange + host-snapshot resync. |
| **3** | **Determinism sweep** | `TacticalView.gd` combat regions (`_update_weapons` 6663–6732, firing/hit 6733–7000, `_advance_projectiles` 7001–7400), stealth roll (1571); `MissionGenerator.gd` picks | Implement §3: remove combat RNG (strategy A/B), seed mission picks, deterministic stealth schedule. NEW: `SimRandom.gd` helper. Owns the determinism test harness with the tester. |
| **4** | **Per-player / team state** | `GameManager.gd`, TUnit ownership fields (consumes Phase-0), `_update_visibility` (1661–1795) | Implement §5: `PlayerState` registry, command-authority checks, per-team fog. |
| **5** | **Multiple carriers + teams + spawn + win/lose** | `TacticalView.gd` spawn regions (`_spawn_all` 4117, carrier spawn 4593–4623), `_draw_unit` team-color routing, new win-condition check in `_process` mission block | N team-based carrier spawn positions, team palette (extend `C_*`), friendly-fire policy, team-elimination victory. |
| **6** | **In-system jump ability** | `TacticalView.gd` time-accel sites (694–698, 1653, 2481–2487, 3262, 4031–4033) + `_move_carrier` (5404–5441) + new jump ability region; HUD button | Implement §4: remove time-accel, add jump command + 10s channel state machine + fleet teleport + FX + ring/chip HUD. |
| **7** | **AI for co-op vs AI** | `TacticalView.gd` enemy AI regions (`_capital_ai_step` 5144–5274, enemy wing AI 5941–6240, enemy hangar 5737–5850) | Make enemy AI deterministic (consumes §3). Co-op: AI commands the enemy team; difficulty scaling. AI decisions are deterministic so all clients compute them identically (no AI-command broadcast needed). |
| **8** | **Multiplayer UI / HUD** | `TacticalView.gd` `_draw_hud` MP additions (2407–2720), new net-status overlay | Team rosters, per-player resource bars, latency/lockstep-stall indicator, co-op shared-vision blips for teammates, connection-lost UI, lobby polish. |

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

## 9. Risk & MR-slicing note

This is, by nature, the opposite of a clean small slice — it's a large mixed change touching combat math, state model, and netcode. Per the team's MR rules it must **not** land as one PR into `dev`:

- Each work package = its own branch/PR into the long-lived **`feature/multiplayer`** integration branch (not `dev`), reviewed at integration-branch (cheap) rigor.
- **High-risk, mandatory human review** (one-way-door / data-shape / correctness-critical): **#0 seams**, **#3 determinism sweep**, **#2 lockstep engine**, **#4 state model**. Run `/code-review` (and `/security-review` on the netcode RPC surface) before the human looks.
- **Medium (one human + AI pre-review):** #5, #6, #7.
- **Low (AI review + self-merge):** #8 UI, lobby polish.
- The `feature/multiplayer` → `dev` → `main` promotion is where release-grade scrutiny belongs, on the assembled whole — not on each parallel slice.

---

## 10. Decisions still open (confirm before Phase 1)

- **Determinism strategy A vs B** for cannons (§3) — recommend A (damage-scaling) for cannons, B (SimRandom) for discrete events.
- **Sim tick rate** — `SIM_DT = 1/30` (cheaper, more input delay tolerance) vs `1/60` (snappier). Recommend 1/30 for an RTS.
- **Transport** — LAN/direct-IP (ENet) for v1; relay/NAT punch later.
- **Jump cooldown duration** and whether the destination must be within a max range.
- **Friendly-fire** on/off in co-op and PvP teams.
