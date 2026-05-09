# Unit Behavior Improvements

Backlog of proposals for making each unit type behave more distinctively in tactical combat.

**Design pivot.** Every existing player-pressed ability hotkey (Ping [P], Dive [B], Salvo [T], Flak [F], Cloak [C], Surge [G], Long Lance [L], Siege [Y]) becomes a **passive AI behavior** triggered by context. The player commands at the operational level — orders (ESCORT/ATTACK/STRIKE/PATROL/RECALL/RECON), wing selection, target selection, loadout, and stance toggles in the inspect tooltip. Wing leaders own the timing of their signature behaviors. Reads as "trust the captain" instead of "every shot through the keyboard". Removes the cognitive load of an 8-key ability row and lets the player focus on positioning and target priority.

**Player agency surface (after the pivot):**
- Six wing orders unchanged (1–6 + right-click rosette).
- Per-wing stance toggles in inspect tooltip (e.g. `AUTO-SALVO: ON/OFF`, `AUTO-SIEGE: ON/OFF`, `HOLD GROUND: ON/OFF`). Defaults are tuned so play works without ever touching them.
- Orders gate behaviors: a Bomber on PATROL won't commit a torpedo run. STRIKE on a capital authorizes the run. RECALL aborts it.

## Cross-cutting findings

These gaps surfaced across multiple units and would benefit from one structural fix rather than per-unit patches:

- **`_engage_target` (`TacticalView.gd:3269`) is a single shared lead-pursuit path.** No airframe branches — every wing flies *through* the target with a perpendicular offset. The doc-promised `max_engage_range` (kite at torpedo distance for strike-class wings) does **not exist in code**. Bombers, Heavy Fighters, Stealth Fighters, Destroyers, and Cruisers all waste their stand-off ranges.
- **`_pick_enemy_wing_target` (`TacticalView.gd:3075`) only branches on BOMBER.** Every other airframe shares the same nearest-visible heuristic, erasing role identity in target selection.
- **Signature abilities are pure stat stamps**, not AI state changes. Dive Boost, Cloak, Salvo, Surge, Siege all leave the AI behaving identically — the rework binds each ability to an AI behavior and removes the hotkey gate.
- **Enemy capital `attack_range` (`TacticalView.gd:2741`) collapses every weapon into one scalar.** Enemy cruisers/destroyers brawl at average gun range instead of using their long-gun envelopes.

## Doc/code drift to fix alongside

- `combat.md` § Engagement geometry claims strike-class wings kite at `max(longest cannon, torpedo range)`. They don't. Implement the kiting (recommended — ties into multiple proposals below) or correct the doc.
- `wing-abilities.md` § Hotkey Summary will need to be deleted entirely once abilities go passive — replace with a "Signature Behaviors" table describing trigger conditions.

---

## Scout

**Current state:** Generic small craft outside the Active Ping hotkey [P] and RECON-order safe-distance retreat. Detect-range ring is invisible vs other wings (8% opacity for everyone). One-shot ping is the only real sensor moment.

### Proposals

1. **Passive ping triggers (replaces [P] hotkey).** Scout auto-spends a ping charge when:
   - First-contact with an enemy capital not previously seen this mission.
   - On RECON sweep arrival at a waypoint (announces "I'm here, see what's hidden").
   - When the wing is forced to retreat (`SCOUT_SAFE_DIST` breach) — paints the threat as a parting gift.
   - *Surface:* `_try_fire_scout_ping` (`TacticalView.gd:1924`) becomes an AI-internal call; remove hotkey binding. Add `_first_contact_done: Dictionary` and trigger checks in `_update_visibility` / `_move_friendly_wing` SCOUT branch.

2. **Passive datalink reveal extension.** When Scout is the only friendly with line-of-sight to an enemy, that `_last_known` entry persists ~6s instead of ~1s after going invisible. Tag as `from_scout` so the ghost blip renders brighter.
   - *Surface:* `_update_visibility` (`TacticalView.gd:775-814`); last-known prune logic.

3. **Stand-off engagement profile.** Branch `_engage_target` for SCOUT — orbit at `0.85 × detect_range` (~850 px), well outside cannon/missile range. Cannon is last-resort defensive only.
   - *Surface:* `_engage_target` (`TacticalView.gd:3269-3294`).

4. **Visible sensor sweep arc + nebula penetration.** Brighter pulsing arc for SCOUT detect range; Scout ignores `NEBULA_SENSOR_MULT` for itself.
   - *Surface:* `_update_visibility` eff² calculation; detect-arc draw loop (`TacticalView.gd:981-984`).

5. **Hull/ordnance intel readout.** While a capital is inside Scout detect range or live ping, inspect tooltip shows extra lines (HULL %, WINCHESTER state, dock state). Other wings show only class and AI state.
   - *Surface:* Inspect tooltip builder (~`TacticalView.gd:5095-5120`).

---

## Fighter

**Current state:** The only player wing without a signature ability. Engages identically to HF/Stealth Fighter via shared `_engage_target`. Its 3.70 turn rate (second only to Stealth) is wasted in the lead-pursuit path.

### Proposals

1. **Passive Split-S evasion.** Auto-trigger 2.5s window of `turn_rate *= 2.5`, `speed_mul = 1.25`, and missile-lock break when:
   - An enemy missile homing on the wing is within ~250 px.
   - Wing is in a sustained tail-chase (an enemy small craft inside the rear arc for >1.5s and within 300 px).
   - One charge per sortie. The Hellcat survives the first volley by reflex, not by player input.
   - *Surface:* New `splits_until` field; AI trigger in `_move_friendly_wing` FIGHTER branch + projectile proximity scan in `_advance_projectiles`. No hotkey.

2. **Wingman Cover targeting.** New `_pick_enemy_wing_target` branch for FIGHTER: bias toward enemies whose `target_id` is currently a friendly Bomber, HF, Scout, or capital.
   - *Surface:* `_pick_enemy_wing_target` (`TacticalView.gd:3075`).

3. **Thach Weave pair-up.** Override `_follower_pick_target` for FIGHTER — pair craft 0+1 and 2+3, craft 4 floats. Pairs share targets and prioritize whoever's shooting their wingmate.
   - *Surface:* `_follower_pick_target` (`TacticalView.gd:3206`).

4. **Angles Fight engagement geometry.** FIGHTER vs small-craft uses tighter `_pursuit_aim_point` offset (8–30 instead of 14–55) and ~0.7× cannon-range standoff. Vs capitals, fall through.
   - *Surface:* `_engage_target` FIGHTER branch.

5. **Bingo Guns conservation.** When `ammo / max_ammo < 0.20` AND missiles spent, bias toward enemies at hull < 0.4 (finishing-blow priority); won't initiate against fresh capitals.
   - *Surface:* `_pick_enemy_wing_target` FIGHTER branch.

---

## Heavy Fighter

**Current state:** Dive Boost [B] is a player-pressed speed stamp with no AI state change. Engages with the generic lead-pursuit, never extends after a strike. Opportunity torpedo fires whenever a capital wanders into arc — wastes the single bay on first contact instead of reserving for the dive.

### Proposals

1. **Passive Dive Strike (replaces [B] hotkey).** AI auto-commits a dive run when:
   - Wing is on STRIKE (or ATTACK with a visible capital target) and outside ~700 px to the target.
   - Dive charge is available (one per sortie, refreshed on launch).
   - Target is not already inside a friendly's gun envelope (no piling on).
   - Run shape: straight line at 1.6× speed, fire H_CANNON + torpedo only inside 400 px, then auto-disengage on perpendicular extend for ~3s. The Thunderbolt picks its own moment.
   - *Surface:* `_try_fire_dive_boost` (`TacticalView.gd:1938-1950`) becomes AI-internal. New `dive_strike` branch in `_move_friendly_wing` HF section. Remove hotkey.

2. **Dive-gated H_CANNON / torpedo.** While `speed_mul > 1.0`: H_CANNON `damage_mul *= 1.5`, `cd_max *= 0.5`; torpedo bay refuses to fire outside dive window. Locks the alpha to the dive instead of dripping it across the engagement.
   - *Surface:* `_update_weapons` HF dive-gate branch; `_roll_damage` per-attacker mult (Siege already uses this hook).

3. **Climb-Out post-dive extend.** When `dive_until` expires while engaged, force a 2s `extend_until` substate inverting the aim before reacquiring.
   - *Surface:* Dive expiry handler (`TacticalView.gd:622-625`); `_engage_target` extend branch.

4. **Punisher Tail.** Rear L-cannon damage doubles vs enemies inside its arc actively pursuing (relative velocity dot facing > 0).
   - *Surface:* `_apply_cannon_damage` flanker mult.

5. **Dive feint visual + telegraph.** Forward-cone targeting flare on chosen victim; one-shot `wave_alarm` SFX at strike commit. Readability for proposals 1–2.
   - *Surface:* `_draw_world` HF branch; `SoundManager` call inside the AI dive trigger.

---

## Bomber

**Current state:** Torpedo Salvo [T] is hotkey-only. Bomber charges through targets like a dogfighter. Salvo windowing is "fires whenever any tube is in arc" — no positional discipline. Broadside L-cannons almost never align because AI is always nose-on. Target preference is shallow (flat ×0.4 capital weight regardless of class).

### Proposals

1. **Passive Bombing Run (replaces [T] hotkey).** When holding a capital STRIKE/ATTACK target with torpedoes loaded, AI cycles APPROACH → COMMIT → EGRESS:
   - APPROACH: fly straight at the target from current bearing; no pursuit-offset.
   - COMMIT: at `0.85 × torpedo_range`, auto-fire all loaded torpedoes in one frame (the salvo). Charge consumed.
   - EGRESS: bank 120° away for 4s before re-entering APPROACH.
   - Aborts to PATROL/RECALL on order change. Ignores small-craft pursuers — turrets handle them.
   - *Surface:* New `bomber_run_phase` state on TUnit; branch in `_move_wing` STRIKE/ATTACK before `_engage_target`. `_try_fire_torpedo_salvo_for` becomes AI-internal.

2. **Auto-egress + RTB after dry salvo.** When `torpedoes <= 0` (or all torpedo CD ≥ 4s), automatically set `wing.order = WingOrder.RECALL`. Bombers without torpedoes are delivery vans — they go reload.
   - *Surface:* `_wing_is_dry` extension or `_bomber_torpedoes_spent(wing)` helper.

3. **Stagger-fire across multiple Bombers.** When 2+ Bomber wings hold the same STRIKE target, the AI auto-staggers their COMMIT phases by ~0.6–1.5s so torpedo waves arrive in sequence, not one mass dodge-roll.
   - *Surface:* `auto_salvo_at` field on TUnit; coordination check in the bombing-run phase machine.

4. **Heaviest-capital target preference.** Replace flat 0.4 capital weight with tiered: carrier ×0.20, support carrier ×0.25, cruiser ×0.35, destroyer ×0.55, frigate ×0.85, small craft ×1.0.
   - *Surface:* `_pick_enemy_wing_target` (`TacticalView.gd:3096-3097`); `_capital_class_weight(u)` helper.

5. **Broadside-pass vs light capitals.** When target is frigate/destroyer AND torpedoes are dry/cooldown, switch to beam-aspect orbit at ~250 px so both port+stbd L-cannon arcs sweep through.
   - *Surface:* `_bomber_broadside_pass(wing, target, delta)` branch in `_move_wing`; reuse `_orbit_target`.

---

## Gunship

**Current state:** Flak Cloud [F] is hotkey-only. Has zero special-case AI — runs the same `_engage_target` as a Fighter despite all-omni hardpoints. Per-hardpoint targeting collapses all four turrets onto the same nearest enemy.

### Proposals

1. **Passive Flak Cloud (replaces [F] hotkey).** AI auto-spends Flak charge when:
   - ≥3 enemies inside ~500 px of the Gunship, or ≥1 missile inbound within ~250 px of the Gunship or its escortee.
   - Charge available, no Flak fired in last ~6s (debounce).
   - The B-17 gunner pulls the trigger on his own when the swarm closes.
   - *Surface:* `_try_fire_flak_cloud` (`TacticalView.gd:2020`) becomes AI-internal. Trigger tick in `_move_wing` GUNSHIP branch. Remove hotkey.

2. **Anchored Screen stance.** On ESCORT/PATROL with an escortable friendly (carrier, Bomber, HF, NPC capital) within ~400 px, *stop closing on enemies* — hold a slow lazy orbit at ~180 px around the protectee.
   - *Surface:* New escort-orbit branch in `_move_wing` for GUNSHIP before `_engage_target`.

3. **Distributed turret targeting.** `_find_target_for_weapon` for GUNSHIP returns nearest in-arc enemy *not already targeted by another hardpoint on this craft*. Four omni cannons → up to four threats covered.
   - *Surface:* `_find_target_for_weapon` (`TacticalView.gd:3381`); per-tick exclusion list passed from `_update_weapons`.

4. **Suppressive Fire passive.** Enemy small craft within Gunship cannon range get `turn_rate *= 0.85` while in cone of any of its hardpoints.
   - *Surface:* New per-frame pass in `_update_weapons` or `_apply_suppression()`.

5. **Flak Cloud as area denial.** Spawns a 4s flak field (added to `_hazards` as `kind: "flak"`) — projectiles passing through get hit-chance reduction; enemy small craft inside take chip damage per second.
   - *Surface:* Flak field in `_hazards`; intersection check in `_advance_projectiles`.

---

## Stealth Fighter

**Current state:** Cloak [C] is hotkey-only — purely player-pressed panic. AI never thinks about it. The single torpedo fires opportunistically whenever a capital lands in arc, wasting the alpha-strike fantasy. Post-shot 1s exposure has no AI reaction.

### Proposals

1. **Passive Dagger Run (replaces [C] hotkey).** On STRIKE/ATTACK against a capital, AI runs the full sequence:
   - Pop Cloak when charge available and target is ~1200–700 px away (approach window).
   - Run straight in (no pursuit-arc) under cloak.
   - Force-fire torpedo + missile in one frame at ~600 px.
   - Break perpendicular at full speed for `CLOAK_DECLOAK_DURATION + 1s`.
   - Re-cloak naturally if charge / duration remains; otherwise extend out of detect range.
   - *Surface:* New `_move_stealth_strike(wing, delta)` branch in `_move_wing` (`TacticalView.gd:2805`); torpedo force-fire helper modeled on `_try_fire_torpedo_salvo_for`. `_try_fire_cloak` becomes AI-internal.

2. **Capital prey selection.** `_pick_enemy_wing_target` for RECON weights `hull < 0.6` capitals heavily, capitals without nearby escort (no enemy wing within 400 px) heavily, de-weights wings entirely.
   - *Surface:* `_pick_enemy_wing_target` RECON branch.

3. **Abort on detection.** While airborne and uncloaked, if any enemy with `detect_range` covers the wing's position, divert 90° away until Cloak is back online.
   - *Surface:* Preflight check in ATTACK/STRIKE branches of `_move_wing`; reuse SCOUT-order avoidance pattern (`TacticalView.gd:2886-2894`).

4. **No turn-fighting against fighters.** If current target is enemy `is_wing` (not capital) and uncloaked, drop the target and fly toward a 1200-px-radius offset point.
   - *Surface:* Gate at top of ATTACK case in `_move_wing`.

5. **Cloaked alpha-strike commit.** AI fires the torpedo *only* while genuinely cloaked (`cloak_until > _mission_time AND cloak_decloak_until <= _mission_time`). The 1s post-shot exposure becomes the cost of the kill.
   - *Surface:* Gate inside torpedo-firing path of `_update_weapons` for RECON.

6. **(Optional) Recharging cloak.** Bump cloak charges to 2/sortie or add long mid-mission cooldown so the AI can express the dagger profile twice before RTB.
   - *Surface:* `_init_ability_charges` (~`TacticalView.gd:2630`).

---

## Frigate

**Current state:** Surge [G] is hotkey-only and reactive. Generic AI like every other small craft. Starboard blind spot is invisible to facing logic. Surge doesn't fire cannons — only the omni missile rack at activation. Phantom Veil (enemy frigate passive) just briefly hides the frigate while it continues whatever it was doing — no flank, no surprise re-emergence.

### Proposals

1. **Passive Point-Defense Surge (replaces [G] hotkey).** AI auto-Surges when:
   - ≥3 enemy missiles within 700 px tracking a friendly capital, or
   - ≥2 enemy fighters/HFs within 500 px of the Frigate.
   - One charge per mission (Crash Reload captain perk grants a second). The Frigate's PD watch officer reacts faster than the player can.
   - On activation, force-fire **every** weapon (cannons + missile rack) at any in-arc target once; RPM bonus then sustains for 5s.
   - *Surface:* `_try_fire_pd_surge` (`TacticalView.gd:2082`) becomes AI-internal. Trigger from FRIGATE branch of `_move_wing`. Remove hotkey. Extend the activation to loop all `kind == "cannon"` weapons.

2. **Picket lane ahead of slow strikers.** On ESCORT, FRIGATE computes a screening point between carrier (or nearest friendly Bomber/HF) and the nearest visible threat — slot at ~250 px forward along the threat vector instead of behind.
   - *Surface:* New ESCORT branch in `_move_wing` (`TacticalView.gd:2809-2825`) for FRIGATE.

3. **Starboard-aware facing.** Bias `_pursuit_aim_point` so the chosen `side` rotates starboard *away* from the highest-DPS visible threat. Mirror for enemy frigates (player flanking from starboard stays effective).
   - *Surface:* `_engage_target` FRIGATE branch reading weapon arc data on `unit.weapons`.

4. **Phantom Veil = flank, not flee.** When enemy Frigate's veil triggers, pick a player capital not currently engaged, plot a perpendicular re-engage point ~900 px off its starboard quarter, hard-override `_capital_ai_step` to steer toward that point at the 1.4× speed boost. When veil expires, drop into normal pursue against the new target.
   - *Surface:* New branch at top of `_capital_ai_step` (`TacticalView.gd:2683`); `veil_flank_target_id` field; trigger in `_trigger_phantom_veil` (`TacticalView.gd:3615`).

---

## Destroyer

**Current state:** Long Lance Salvo [L] is hotkey-only. 1280 px torpedo range — longest in the fleet, 1.83× longer than its main cannons — but no AI exploits it. Charges to 700 px cannon range and brawls. Per-tube `cd_max = 6.0` means non-salvo torpedoes drip over 24s, killing the alpha fantasy.

### Proposals

1. **Passive Long Lance Salvo (replaces [L] hotkey).** AI auto-fires salvo when:
   - Target is heavy capital (cruiser / carrier / support_carrier).
   - All 4 tubes off cooldown.
   - Target is in arc + range.
   - Salvo charge available (one per mission, +1 with Crash Reload captain perk).
   - Stance toggle in inspect tooltip (`AUTO-SALVO: ON/OFF`, default ON) lets the player hold fire for an ambush.
   - *Surface:* `_try_fire_torpedo_salvo_for` (`TacticalView.gd:1977`) becomes AI-internal. Trigger from `_capital_ai_step` or `_move_wing` DESTROYER branch. Remove hotkey.

2. **Range-aware engagement state ("torpedo lane").** Add per-airframe `kite_range` (Destroyer ~1100) and `engage_range` (~1300). `_engage_target` closes if too far, breaks laterally if too close, parallel-pursues at the kite radius. **Single fix benefits both player wings and `_capital_ai_step` because the same flat math drives both.**
   - *Surface:* `_engage_target` (`TacticalView.gd:3269`); `_capital_ai_step` (`TacticalView.gd:2741-2765`); new const block near `WING_STATS`.

3. **Torpedo-priority targeting.** Per-`kind` branching in `_find_target_for_weapon` — torpedo path prefers heaviest in-range capital even if a frigate is closer. Cannons stay autonomous.
   - *Surface:* `_find_target_for_weapon` near `_update_weapons:3337`.

4. **Coordinated wave salvo.** When 2+ Destroyer wings within ~600 px hold the same heavy-capital target and at least two have salvo charges, the AI synchronizes their auto-salvo on the same frame. Dodged torpedoes from one wing reroll once.
   - *Surface:* Coordination check inside the auto-salvo trigger path; `wave_salvo_until` per-projectile flag in `_advance_projectiles`.

5. **Beam-on broadside maneuver.** When the only in-range threat is frigate-class (no cruiser/carrier worth saving torpedoes for), aim to put the threat ~80° off the bow so both `bias_fighter 1.4` AA broadsides come into ARC_BROAD simultaneously.
   - *Surface:* `_engage_target` frigate-target branch.

---

## Cruiser

**Current state:** Siege Mode [Y] is hotkey-only. Ignores its 880 px H-cannon range and its 1.4× Siege envelope (1232 px) — charges to 100–200 px brawling distance. Broadsides at `arc_center ±PI/2` exist but `_engage_target` always points the nose at the target. Hazards are reactive (push *after* entry).

### Proposals

1. **Passive Siege Mode (replaces [Y] hotkey).** AI auto-Sieges when:
   - 2+ enemy capitals (or the primary mission target) inside the 1.4× Siege range.
   - Cruiser is *outside* an asteroid field.
   - Charge available (one per mission, +1 Crash Reload).
   - No friendly Cruiser within ~300 px already in Siege (don't double-anchor a kill zone).
   - Stance toggle (`AUTO-SIEGE: ON/OFF`, default ON). Stays anchored 8s as today.
   - *Surface:* `_try_fire_siege_mode` (`TacticalView.gd:2113-2142`) becomes AI-internal. Trigger from `_capital_ai_step` `attack` branch + `_move_wing` CRUISER section. Remove hotkey.

2. **Standoff Posture (player + enemy).** Compute `max_engage_range = best CAP_CANNON_HEAVY range`; outside Siege, park at `0.95 ×` that distance instead of charging. Move only to maintain range.
   - *Surface:* `_engage_target` (`TacticalView.gd:3269`) CRUISER branch; mirror in `_capital_ai_step`'s `attack` state (`TacticalView.gd:2749-2765`).

3. **Broadside Presentation (player + enemy).** Engaging a single heavy capital target inside broadside range, rotate `desired_heading` to put the target on the beam (target bearing ±π/2 from facing) — bringing 2× CAP_CANNON_MEDIUM and nearest fore heavy to bear, plus omni racks. Switch to nose-on when target leaves broadside range or a second hostile enters fore arc.
   - *Surface:* New helper called from `_engage_target` and `_capital_ai_step` `attack` branch.

4. **Bombardment Window cue.** When auto-Siege would trigger but charge unavailable / `AUTO-SIEGE: OFF`, draw a faint pulsing 1.4×-range halo on the Cruiser blip for ~3s and emit a one-time `BOMBARDMENT WINDOW` chip. No prompt-to-press — just situational awareness.
   - *Surface:* New ttl flag on TUnit; draw in `_draw_world`; `_notif()`.

5. **Hazard-aversion pathing.** Cruisers refuse to enter asteroid fields entirely — `_steer_toward` deflects desired vector around any field whose radius the path enters. Capitals only.
   - *Surface:* `_steer_toward` (`TacticalView.gd:3228`) pre-step testing destination against `_hazards`; gated by `_is_capital`.

---

## Enemy Carrier (and Support Carrier)

**Current state:** Fleet Carrier is literally a sandbag — `speed = 0.0`, `accel = 0.0`. Its 4-cannon ARC_QUARTER ring with diagonal blind spots is moot because any wing faster than 30 px/s wins the angular race. Launch cadence is one wing every 3s; the four wings fan out independently with no coordination. RTB loop creates a free refit cycle. No reactive behaviors at all.

> Enemy carriers were already passive (no hotkeys); these proposals are AI-driven by definition. Listed for parity.

### Proposals

1. **Standoff Drift (Fleet Carrier).** Bump `speed = 14`, `accel = 8`; orient strongest arc (fore) toward densest player-unit cluster (centroid weighted by hull). Drift away from any cluster within `attack_range × 1.2`. Always denies diagonal blind spots.
   - *Surface:* New branch in `_capital_ai_step` (`TacticalView.gd:2683`) keyed on `ENEMY_HANGAR_COMPOSITION.has(unit_type)`; `ENEMY_STATS["carrier"]` speed/accel bump.

2. **Alpha Strike Launch (Fleet Carrier).** First time the trigger fires, launch *all* ready wings simultaneously and stamp shared `strike_target_id` (player carrier) on every bomber/HF; fighters get `escort_id` pointing at the bombers. After alpha, fall back to the 3s trickle.
   - *Surface:* `_tick_enemy_hangar` (`TacticalView.gd:2978`) + `first_wave_fired` flag; new `_launch_enemy_strike_package(parent)`; `_pick_enemy_wing_target` honours `strike_target_id`.

3. **Panic Launch (Fleet Carrier).** When `hull < 0.4`, override launch interval to 0.5s and zero `dock_timer` for rearming wings. Optional one-shot Phantom-Veil-style cloak/speed pulse on the carrier itself for 5s.
   - *Surface:* `_tick_enemy_hangar` low-hull branch; `panic_launch_used` flag.

4. **Recall Defender.** When any team-0 unit enters `attack_range × 1.4`, the nearest 1–2 airborne enemy wings flip `ai_state = "rtb_defend"` — target the threat near the carrier until dead or at 30% hull. Stay airborne, not docking.
   - *Surface:* `_move_enemy_wing` (`TacticalView.gd:3039`) defender check; `_pick_enemy_wing_target` accepts override.

5. **Decloak Tripwire.** When a player unit decloaks within 2200 px of the carrier (transition `cloak_until <= _mission_time`), launch one ready Fighter wing with `ai_state = "intercept"` aimed at the decloak position.
   - *Surface:* Cloak-expiry path; `_tick_enemy_hangar` queued tripwire flag.

6. **Refit Penalty.** Docked enemy wings take 50% damage from cannon/torpedo hits on the carrier (splash). Forces the player to weigh the "wait it out" exploit.
   - *Surface:* `_apply_damage` (`TacticalView.gd:3594`) — existing hangar hook.

### Differentiating Fleet vs Support Carrier

The two should feel **role-distinct, not stat-tier-distinct**:

- **Fleet Carrier** = **fortress.** Apply 1, 2, 3. Briefing's named target — turn, threaten, bite back when cornered. Whole arsenal lights up.
- **Support Carrier** = **harasser.** Skip 2/3 (not a headline boss). Lean into existing mobility (speed 17.6) with proposal 4 + longer patrol leash. Smaller hangar (2F/1HF, no bomber) means it can't credibly alpha-strike anyway — let it stay screen-and-fade.

---

## Player Carrier

**Current state:** Movement is dumb pivoting toward the next waypoint. Four cannons at ARC_QUARTER leave four ~30° dead diagonals. The only player input is RETREAT (gated to exit JP). Auto-scramble on hull damage exists (`_scramble_ready_wings`, `TacticalView.gd:2407-2416`) — already passive. Dock cycle is parallel and free. Class progression is stat-only — no behavior unlocks.

### Proposals

All carrier behaviors are AI-driven. Player influence is via waypoints, RECALL on individual wings, and one stance toggle (`HOLD GROUND: ON/OFF`) on the carrier inspect tooltip.

1. **Auto-Broadside posture.** When the carrier is stationary (no waypoint, or `HOLD GROUND: ON`) AND a high-DPS enemy capital is in port or starboard arc, the carrier rotates to align its best-armed flank to the threat and stays there. While anchored with the threat in broadside arc, port+stbd cannons get `range_mul 1.2`, `cd_mul 0.7`, `damage_mul 1.3`. Cancels when the threat dies, leaves arc, or the player issues a new waypoint.
   - *Surface:* `_move_carrier` (`TacticalView.gd:2778`) — when no waypoint, choose best-arc heading instead of holding facing. Bombardment buff in `_update_weapons` keyed off `carrier.broadside_until`.
   - *Class scaling:* All tiers; Supercarrier unlocks a second pair of broadside cannons.

2. **Auto-Crash-Rearm.** When ≥3 wings are docked and at least two have `dock_timer > 8s` AND any enemy capital is within 1500 px of the carrier, the bosun calls battle stations: every docked wing's `dock_timer` cuts in half; next launches spawn with +30% speed for 4s. Once per mission. Costs 0.10 fuel automatically.
   - *Surface:* Dock-tick at `TacticalView.gd:712-716`; speed buff stamped at `_launch_wing:2419`. Trigger check in `_move_carrier`.
   - *Class scaling:* Escort 1 charge; Fleet 1 charge + retains 50% missiles on rearm; Super 2 charges.

3. **Auto-PD-Curtain.** When ≥4 enemy missiles or ≥1 enemy torpedo are tracking the carrier and within 800 px, the carrier auto-deploys a 600 px PD bubble for 5s. Incoming missiles/torpedoes inside the bubble roll 60% intercept per `_advance_projectiles` tick. Once per mission.
   - *Surface:* `_pd_bubble` state mirroring `_pings`; intercept check in `_advance_projectiles`. Trigger scan in carrier tick.
   - *Class scaling:* Bubble radius 450 / 600 / 800.

4. **Manual Bay Priority Queue (one of the few player-facing toggles).** When N wings RTB simultaneously, only `bays/2` dock at full speed; the rest queue at `dock_timer * 1.5`. Player drag-reorders wing panel rows to prioritize. Not an ability — passive bookkeeping that turns the dock cycle into a triage choice rather than free parallel rearm.
   - *Surface:* `dock_queue_priority: int` on TUnit; modify dock-tick scaling at `TacticalView.gd:712-716`; wings panel drag-handle in `_draw_wings_panel`.
   - *Class scaling:* Concurrent slots = `bays / 2` (Escort 3, Fleet 4, Super 6).

5. **Auto-Sensor-Burst.** Carrier auto-pings (radius 2200, duration 6s) when:
   - The carrier's last airborne Scout dies, AND
   - Any team-0 unit is within 2000 px of an unrevealed enemy capital (likely ambush conditions).
   - Reuses `_pings` machinery. Once per mission. The XO compensates when the eyes go dark.
   - *Surface:* `_pings` insertion from carrier tick.
   - *Class scaling:* Locked behind Fleet upgrade — gives the upgrade a *behavior* unlock, not stat creep. Super: 2 charges + auto-fires once when carrier hull crosses 50%.
