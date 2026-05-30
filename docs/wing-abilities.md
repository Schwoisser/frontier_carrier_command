# Wing Abilities & Per-Frame Detail

Per-airframe lineage, hardpoint summary, signature ability, and strategic role for each player wing. For the roster table (stats, ordnance, slots, unlock cost) see `wings-overview.md`. For arc constants, slot classes, variants, and the damage formula see `combat.md`.

## Signature Behaviors

Signature abilities fire **passively** from the wing AI when their trigger conditions hold — there are no player hotkeys for Ping / Dive / Salvo / Flak / Cloak / Surge / Long Lance / Siege. Charges refresh on launch (small craft) or are one-per-mission (capitals don't RTB). The player commands at the operational level (orders 1–6 + rosette, target picks, waypoints) and can flip per-wing **stance toggles** in the inspect tooltip to opt out of an auto-behavior or hold fire for a planned ambush.

> In the persistent-hub model, "mission" / "sortie" means a single sector **engagement** — there's no separate mission scene boundary. Small-craft "1 / sortie" charges still reset on wing launch; capital "1 / mission" charges reset on sector entry (capitals don't RTB to relaunch).

| Wing | Behavior | Trigger (high level) | Charges | Stance toggle |
|---|---|---|---|---|
| Scout           | Active Ping         | First-contact with new capital, or RECON arrival, or forced retreat | 1 / sortie | — |
| Heavy Fighter   | Dive Strike         | STRIKE/ATTACK on visible capital, outside ~700 px, charge ready    | 1 / sortie | — |
| Bomber          | Torpedo Bombing Run | STRIKE/ATTACK on capital, in range, all torpedo tubes ready        | 1 / sortie | `AUTO-SALVO` |
| Gunship         | Flak Cloud          | ≥3 enemies inside ~500 px or inbound missile within ~250 px        | 1 / sortie | — |
| Stealth Fighter | Dagger Run          | STRIKE/ATTACK on capital + cloak charge ready                      | 1 / sortie | — |
| Frigate         | Point-Defense Surge | ≥3 enemy missiles tracking a friendly capital, or fighter swarm    | 1 / mission | — |
| Destroyer       | Long Lance Salvo    | Heavy capital target in arc + range, all 4 tubes off cooldown      | 1 / mission | `AUTO-SALVO` |
| Cruiser         | Siege Mode          | 2+ enemy capitals (or primary) in 1.4× cannon range, no asteroid   | 1 / mission | `AUTO-SIEGE` |

Per-unit triggers and stance toggles are documented in each wing's section below. Stance toggles default ON; flip via `[V]` while the wing is selected (cycles through registered stances).

**Charges are wing-level; effects fan out to every surviving craft.** Small-craft wings spawn as 5 independent TUnits, but ability charge counters live on the wing leader. The AI calls `_try_fire_*_for(leader)` from the per-airframe branch in `_move_wing`; the handler then applies the effect to every living craft of the wing in the same frame:

- **Active Ping** — single ping centred on the leader's position (not 5 pings; would obscure the map).
- **Dive Boost** — `speed_mul` / `dive_until` stamped on every craft.
- **Torpedo Salvo** / **Long Lance Salvo** / **Flak Cloud** — handler walks every craft and force-fires its hardpoints at each craft's own picked target. Total alpha matches the legacy single-blip output because per-craft `attack_power` is divided by `max_craft`.
- **Cloak** — `cloak_until` stamped on every craft; the squadron goes invisible together. Decloak-on-fire stays per-craft (one craft firing exposes only itself for 1 s).

Capital abilities (Surge / Long Lance / Siege) — capitals stay single-craft so the AI trigger fires on the unit directly. When the leader dies, `_wing_leader()` promotes the lowest-`craft_idx` survivor on the next call. Ability charges are stamped only on the originally-loaded leader; promoted craft do NOT carry a fresh charge.

## Scout Wing

- `SCOUT` — speed 260, defense 0.65 (high evasion — small / fast / hard to hit), detect_range 1000 (longest sensor reach in the fleet). Twin nose L-cannons (range 230) + 1 missile rack (range 660). Ordnance 8 missiles + 16 ammo.
- **Passive Active Ping** — replaces the [P] hotkey. Three OR'd trigger gates, all consuming the wing's single `ping_charges` (first to fire wins, mission-only ledger):
  1. **First-contact with a new enemy capital** — when any enemy capital sits inside the Scout's `detect_range` (1000 px) and isn't yet in `_scout_seen_capitals`, the Scout pings, marks the capital seen, and never re-fires on it. Mission-wide ledger so multiple Scouts don't double-ping the same hull.
  2. **RECON sweep arrival** — on RECON order, the first time the Scout enters within `SCOUT_RECON_ARRIVE_DIST = 500 px` of `patrol_center`, it pings ("I'm here, see what's hidden"). Latched per-`patrol_center` (`scout_recon_pinged_for`) — reissuing RECON to a different point rearms the trigger.
  3. **Forced retreat** — on RECON order, when an enemy crosses inside `SCOUT_SAFE_DIST = 520 px` and triggers the safe-distance retreat (which now correctly applies to both `SCOUT` and `RECON` airframes), the Scout pings the threat as a parting gift.
  
  Ping spawns a `_pings` entry; every team-1 unit within `PING_RADIUS = 1500` is force-revealed for `PING_DURATION = 4.0 s`, bypassing fog and nebulas. Visualised as an expanding accent ring + faint reveal disk in `_draw_world` ahead of unit blips. Charge is wing-level (1 / sortie); resets on launch. Stance toggle `AUTO-PING` (default ON) — flip via `[V]` to hold the charge.
- **Stand-off engagement profile** — `ENGAGE_PROFILE["SCOUT"]` registers `kind: "kite"`, `kite_range: 850.0`, `break_dist: 500.0`. The Scout orbits engagement targets at 850 px (`0.85 × detect_range`), well outside its own cannons (260 px) and missile rack (660 px) — cannons fire only when something closes inside that envelope, otherwise the missile rack covers opportunity shots from outside. Under `break_dist`, the Scout banks perpendicular to break contact. Combined with the safe-distance retreat on RECON, the Scout almost never gets caught in a brawl.
- Strategic role: the eyes of the fleet (WW2 carrier scout / WC Arrow). Send it on RECON to a suspected enemy carrier sector — first-contact and arrival triggers do the rest. Pair with Stealth Fighter (Scout pings, Stealth Fighter picks off the wounded hull).

## Fighter Wing

- `FIGHTER` — speed 175, defense 0.50 (mid evasion), detect 500. Hellcat / WC Hornet lineage. 5 hardpoints: 2× wing L-cannon (range 260) + 2× inner M-cannon (range 300) + belly missile (range 690). Ordnance 6 missiles + 48 ammo. Workhorse dogfighter — fast turning (3.7 rad/s), pure forward fire.
- **Passive Split-S evasion** — wing-level reflex. Two trigger gates: (A) inbound enemy missile homing on any craft of the wing inside `FIGHTER_SPLITS_MISSILE_RADIUS = 250 px`, or (B) sustained tail-chase — an enemy small craft has held any craft inside its rear arc (90° half-cone) and inside `FIGHTER_SPLITS_TAIL_RANGE = 300 px` for ≥ `FIGHTER_SPLITS_TAIL_S = 1.5 s` (the wing-level `fighter_tail_timer` accumulates and resets when the chaser breaks off). On fire, every craft of the wing gets `speed_mul = FIGHTER_SPLITS_SPEED_MUL = 1.25` and `turn_rate × FIGHTER_SPLITS_TURN_MUL = 2.5×` for `FIGHTER_SPLITS_DURATION = 2.5 s`, and any missile tracking the wing **drops its lock** for the duration (handled via `_missile_lock_broken` — same gate cloak uses, so existing homing/impact paths light up uniformly). The Hellcat survives the first volley by reflex, not by player input. Charge is wing-level (1 / sortie); resets on launch and on enemy hangar relaunch. Stance toggle `AUTO-SPLITS` (default ON) — flip via `[V]` to suppress and save the charge for a planned break.
- **Wingman Cover targeting** — `_target_score` FIGHTER arm scores enemy wings whose current `target_id` is a friendly Bomber, Heavy Fighter, Scout, or capital at ×0.225 vs the default ×0.5 (so an enemy interceptor on a Bomber's tail is preferred ~2.2× over an idle interceptor of equal range). Capitals fall through at ×1.0. Hellcats peel off to whoever is shooting their wingmate without the player retargeting.
- Strategic role: dogfighter and strike escort. Pair with Bomber/HF on capital runs — Wingman Cover routes the flight onto whoever is gunning for the Bomber, and Split-S handles the inevitable missile cone when an interceptor commits. Pair with Frigate on carrier defence.

## Heavy Fighter Wing

- `HEAVY_FIGHTER` — speed 145, defense 0.40 (less evasive than a Fighter — bigger silhouette), turn 3.0. Thunderbolt lineage (P-47 / WC Thunderbolt VII). Massive forward battery: 4× wing M-cannon (range 300) + 2× nose H-cannon (range 350, `bias_capital 1.4`), belly missile (range 720), opportunity torpedo (range 780, `damage_mul 1.8`, `bias_capital 1.6`), twin rear L-cannon turret (range 240, 180° rear arc).
- The single torpedo is **opportunity ordnance** — fires under normal weapon AI whenever the HF holds an in-arc capital target with the bay loaded. No dedicated player button; the passive Dive Strike is the signature.
- **Passive Dive Strike** — replaces the [B] hotkey. Three-phase per-craft state machine driven from `_engage_target`:
  1. **APPROACH** — when the HF is engaging a visible capital outside `HF_DIVE_TRIGGER_RANGE = 700 px` and the leader holds a dive charge, the AI auto-fires `_try_fire_dive_boost_for(leader)` (stamps `speed_mul = DIVE_MULT (1.6)` and `dive_until = _mission_time + DIVE_DURATION (4.0 s)` on every craft) and latches `hf_dive_armed = true` per craft. Inside trigger range, the dive is suppressed and the HF falls through to standard pursuit — no dive piles on a target the wing can already reach.
  2. **DIVE** — `speed_mul > 1.0`. The HF flies a straight line at the target; weapons fire under normal arc rules and the H_CANNON / opportunity torpedo land during the run. Visual: trail thickens by ×1.7 and brightens (R/G channels lifted).
  3. **EXTEND** — the frame `dive_until` expires while still engaged, the latched `hf_dive_armed` rolls into `extend_until = _mission_time + HF_EXTEND_DURATION (2.0 s)` with `extend_dir` banked perpendicular off the engagement vector (split by `wing_idx` parity so a 5-craft flight peels onto opposite climb-out sides). The HF flies the perpendicular climb-out and *suppresses targeting* — separating the alpha-strike from the messy follow-on. After EXTEND, the cycle returns to APPROACH (no fresh charge — the HF won't dive again this sortie).
- Charge is wing-level (1 / sortie); resets on launch and on enemy hangar relaunch.
- Strategic role: boom-and-zoom committed strike. Cruise to engagement, the AI dives in, dumps alpha-strike + torpedo, banks out into the climb-out, then re-engages with cannons. Pair with Bomber for capital hunt or with Fighters for fleet cover.

## Bomber Wing

- `BOMBER` — speed 120, defense 0.30 (low evasion — big slow target), turn 2.0 (clumsy). Broadsword lineage (Wing Commander 2). 10 hardpoints: 4× wing M-cannon (range 300, mass-driver array) + 3× torpedo bay (range 780, `damage_mul 1.8`, `bias_capital 1.6`) + rear L-cannon turret (range 240) + 2× side L-cannon turrets (port + starboard broadside, range 240). No missile rack — Bomber is pure cannon-and-torpedo. Ordnance 0 missiles + 56 ammo + 8 torpedoes.
- **Torpedo Bombing Run** — passive AI. With AUTO-SALVO on (default), an engaged bomber flies straight at its capital target (APPROACH phase); when range closes inside `BOMBER_COMMIT_RANGE_FRAC = 0.85 ×` torpedo range (~660 px), it auto-fires the full torpedo salvo (every torpedo hardpoint, cooldowns bypassed; each shot still drains one from `u.torpedoes`) and immediately enters EGRESS — banks 120° off the engagement vector and extends for `BOMBER_EGRESS_DURATION = 4.0 s` before re-entering APPROACH for the next pass. With the stock 3-bay loadout, one salvo lands ~5.4 effective `damage_mul` of capital-biased torpedoes — the Broadsword's signature cruiser/carrier killshot. Charge is wing-level (1 / sortie); resets on launch and on enemy hangar relaunch. Toggle AUTO-SALVO off via `[V]` to suppress auto-fire (e.g. holding torpedoes for a planned ambush) — the bomber will still pursue but won't commit until re-armed.
- **Tiered capital preference** — when engaging under ATTACK or its own target picker, the bomber scores capital classes by weight (lower = more attractive): carrier 0.20, support_carrier 0.25, cruiser 0.35, destroyer 0.55, frigate 0.85, small craft 1.0. Distance × weight chooses the target, so the bomber routes around frigate screens to commit on a cruiser when both are in fog-cleared range.
- Strategic role: slow brick that bites. Position early, escort with Fighters against interceptors, then commit a bombing run when a capital is in range. Side+rear turret coverage punishes flankers; the 4× M-cannon array keeps pressure on screen during the approach and the egress banks the bomber clear of return fire before re-engaging.

## Gunship Wing

- `GUNSHIP` — speed 100 (slowest small craft), defense 0.32 (low evasion — slow and broad), turn 2.2. Flying Fortress lineage (B-17 / TBF Avenger turret philosophy, with a WC Sabre nod). Pure omni platform: every hardpoint is all-arc. 6 hardpoints: 4× M-cannon corner turrets (FL/FR/RL/RR, omni, range 260) + 2× omni missile racks (range 660). Ordnance 8 missiles + 64 ammo. No fixed forward arc — Gunship doesn't aim, it projects.
- **Passive Flak Cloud** — replaces the [F] hotkey. AI auto-fires when either saturation gate trips: (A) at least `GUNSHIP_FLAK_ENEMY_THRESHOLD = 3` visible enemies sit within `GUNSHIP_FLAK_ENEMY_RADIUS = 500 px` of the gunship, or (B) at least one enemy missile is tracking inside `GUNSHIP_FLAK_MISSILE_RADIUS = 250 px` of the gunship *or its current protectee*. The B-17 gunner pulls his own trigger when the swarm closes. On fire, every cannon and missile hardpoint force-fires at any in-range enemy in any quadrant (cooldowns skipped, ordnance still drains via `_fire_weapon`). Trigger ticks every frame on the wing leader inside `_move_wing` (order-agnostic — fires on ESCORT idle, PATROL, or in the middle of an engage). Charge is wing-level (1 / sortie); resets on launch. Stance toggle `AUTO-FLAK` (default ON) — flip via `[V]` to suppress (e.g. holding the cloud for a planned ambush at point-blank).
- **Anchored Screen** — on ESCORT order with a protectee inside `GUNSHIP_SCREEN_RADIUS = 400 px`, the gunship abandons pursuit and orbits the protectee at `GUNSHIP_SCREEN_ORBIT_RADIUS = 180 px`. Eligible protectees: player carrier, NPC capital, Bomber wing, Heavy Fighter wing — anything slow enough to need a 360° picket. The omni cannons project from the orbit arc regardless of orientation, so the gunship doesn't trade screen for cannon. Falls through to standard pursuit when no protectee is in range. Without protectee + with threat near the carrier → engages the threat normally; without protectee + no threat → slot trail behind the carrier (legacy escort).
- Strategic role: 360° defensive screen for the carrier and the slow strike ships (Bomber, HF on cruise). Park it on ESCORT with bombers committing on a capital lane and the gunship will both orbit them and pop Flak Cloud the moment the swarm closes — no keystrokes required. Pair with Bomber for the capital lane (Bomber kills the cruiser, Gunship eats the screening fighters) or with the carrier on ESCORT for late-mission survivability.

## Stealth Fighter Wing

- `RECON` wing type, display name "Stealth Fighter" — speed 270, defense 0.60 (high evasion — small / fast / hard to hit, on top of the 4 s Cloak), detect_range 800 (between Fighter 500 and Scout 1000), turn 4.20 (snappy). Excalibur lineage (Wing Commander 3 cloaked Confed flagship). 4 hardpoints: 2× nose L-cannon (range 260) + 1 missile rack (range 660) + **1 torpedo bay** (range 780, `damage_mul 1.8`, `bias_capital 1.6`). Ordnance 4 missiles + 24 ammo + 1 torpedo. The single torpedo is the bite — fires on its normal cooldown under standard weapon AI, no dedicated salvo button.
- **Passive Dagger Run** — replaces the [C] hotkey. While engaging a capital target inside the range band `STEALTH_CLOAK_TRIGGER_MIN = 700 px` … `STEALTH_CLOAK_TRIGGER_MAX = 1200 px` (the approach window where cloak buys the most — close enough to commit, far enough to still need the cover), the AI auto-fires `_try_stealth_dagger_cloak(wing, target)` on the leader. Sets `cloak_until = _mission_time + CLOAK_DURATION (4.0 s)` on every craft of the wing. While cloaked, the wing is skipped by enemy target acquisition (`_find_target_for_weapon`, `_pick_enemy_wing_target`) and any in-flight missiles drop their lock (fly straight) and lose their proximity hit. **Firing decloaks for 1 s per craft, then re-cloaks** — alpha-strikes briefly expose the firing hull while the rest of the squadron stays dark. Cloak ends naturally when `cloak_until` is reached. Charge is wing-level (1 / sortie); resets on launch. Stance toggle `AUTO-CLOAK` (default ON) — flip via `[V]` to suppress the auto-cloak (e.g. holding the charge for a planned ambush at point-blank); the wing still pursues but won't pop cloak passively. Visual: blip + trail dim with a soft pulse, faint cloak ring around the hull; the post-shot 1 s window drops the dim.
- **Capital prey selection** — RECON-arm in `_target_score` deprioritises wings (×6.0) and other small craft (×3.0), and gives a ×0.5 bonus to capitals already below 60% hull. Squadron auto-converges on stragglers (damaged destroyer, isolated cruiser, supply carrier out of escort) instead of getting drawn into dogfights its single torpedo can't exploit.
- Strategic role: lone-wolf infiltrator. Pair with Scout for target identification (Scout's Ping reveals the enemy fleet, Stealth Fighter picks off the weakest hull); the AI handles the cloak commit and re-engage cycle.

## Frigate Wing (Player Capital)

- `FRIGATE` — speed 92, defense 0.25 (low evasion — small capital but still a much bigger silhouette than a fighter), detect 620, turn 0.90. Fletcher-class destroyer / WC Venture-class corvette lineage. Light hull — dies first by design. 4 hardpoints, all `bias_fighter ≥ 1.3` (it's the AA picket, not a capital killer):
  - Fore cannon (range 620, 30° arc)
  - Aft cannon (range 560, 30° arc)
  - Port AA sponson (range 560, 45° beam)
  - Omni AA missile rack (range 660)
- Starboard remains a deliberate weak hole; flank from the right and you can hurt it. The same hole exists on enemy frigates, so player wings can exploit it symmetrically.
- **Picket lane (ESCORT)** — when escorting the carrier with no immediate threat in `ESCORT_THREAT_RANGE`, the Frigate slots `FRIGATE_PICKET_DISTANCE = 280 px` ahead of the carrier on the nearest-visible-enemy vector (falls back to carrier facing if nothing is visible) instead of trailing behind. The AA screen meets the threat before it reaches the slow strikers and the carrier.
- **Passive Point-Defense Surge** — replaces the [G] hotkey. Two saturation triggers, OR'd:
  - Missile saturation — at least `FRIGATE_SURGE_MISSILE_THRESHOLD = 3` enemy missiles tracking *any* friendly capital sit within `FRIGATE_SURGE_MISSILE_RADIUS = 700 px` of the frigate (interceptable distance).
  - Fighter swarm — at least `FRIGATE_SURGE_FIGHTER_THRESHOLD = 2` enemy fighters or HFs sit within `FRIGATE_SURGE_FIGHTER_RADIUS = 500 px`.
  On trigger, the AI fires `_try_fire_pd_surge_for(frigate)` (sets `surge_until = _mission_time + CAP_SURGE_DURATION (5.0 s)`). While active, every weapon cooldown is multiplied by `CAP_SURGE_CD_MUL = 0.4` (≈2.5× RPM); the omni missile rack force-fires at any in-range target on activation. Standard 75% cannon hit chance still applies — Surge accelerates fire rate, doesn't bypass accuracy. Charge is once-per-mission; +1 with the Crash Reload captain perk. Toggle AUTO-SURGE off via `[V]` to hold the charge for a hand-picked moment.
- Strategic role: anti-fighter screen for the carrier and slow strikers (Bomber, HF on cruise). The picket lane positions the Frigate ahead of the carrier, the AI surges automatically when missiles or fighters saturate the screen. Pair with Destroyer for full anti-wing/anti-capital coverage.

## Destroyer Wing (Player Capital)

- `DESTROYER` — speed 72 (frigate is the fastest capital, destroyer second), defense 0.15 (low evasion — large capital, easy to hit), detect 500, turn 0.55. Shimakaze-class super-destroyer / Kilrathi Ralari lineage. 8 hardpoints:
  - Fore + aft medium cannon (range 700, 30° arc)
  - Port + starboard light AA cannon (range 580, 45° arc, `bias_fighter 1.4`)
  - 4× forward torpedo tube (range 1280 — longest reach in the fleet, 30° arc, `damage_mul 1.6`, `bias_capital 1.6`, `cd 6.0`)
- Torpedoes fire on a 6 s base cooldown — the Long Lance Salvo is what makes the alpha land at once.
- **Torpedo lane standoff** — passive engagement profile. The destroyer kites at 1100 px (just inside its 1280 px torpedo range), breaks out perpendicular under 600 px to escape cannon brawl distance, and closes back in over 1.1× kite range. Keeps the torpedo bays in the firing envelope without giving up stand-off.
- **Passive Long Lance Salvo** — replaces the [L] hotkey. Routes through the shared `_try_fire_torpedo_salvo_for(leader)` handler (same one Bomber uses). The AI auto-fires when:
  - Target is a heavy capital (cruiser / carrier / support_carrier — frigates and destroyers don't deserve a 4-tube salvo).
  - All 4 tubes are off cooldown (the alpha lands on one frame, not as a drip across 24 s).
  - At least one tube has the target in arc + range.
  - Salvo charge is available; AUTO-SALVO stance is on (default ON; flip via `[V]` to hold the charge for an ambush).
  Capitals' torpedo hardpoints have `ordnance: "none"` so the salvo doesn't deplete a stores counter; the auto-fire is purely cooldown-skipping. Charge is once-per-mission; +1 with the Crash Reload captain perk.
- Strategic role: long-range capital killer. Cruise just beyond an enemy cruiser's gun range; the AI commits the salvo when a heavy capital lands inside arc + range, then the medium battery finishes the wreck. Pair with Frigate (screens the destroyer from enemy fighter wings while it sets up the torpedo run); pair with Cruiser (Cruiser tanks while the destroyer flanks). Vulnerable to small craft from the front-quarter blind spots — keep your fighters near it on contested approaches.

## Cruiser Wing (Player Capital)

- `CRUISER` — speed 32 (slowest in the fleet — deliberate, anchored doctrine), defense 0.08 (very low evasion — biggest player capital, easy to hit; toughness comes from hull, not defense), detect 500, turn 0.35 (sluggish). Plunkett-class avenger / Iowa-class battleship lineage. Forward arc dominates; turn beam-on to bring broadsides into play. 7 hardpoints:
  - 3× fore heavy cannon (range 880, 30° arc, `bias_capital 1.2–1.3`, `cd 1.1`) — the centerline bow turret hits hardest
  - Port + starboard medium broadside (range 700, 45° arc)
  - 2× omni capital missile rack (range 780, `bias_capital 1.3`, `damage_mul 1.10`)
- **Standoff Posture** — passive engagement profile. The cruiser kites at `0.95 ×` its longest cannon range (~836 px) instead of charging into brawling distance. Outside the kite ring it closes; inside `break_dist = 460 px` it backs off perpendicular. Holds the cruiser inside its siege envelope (1.4× = 1232 px) so the auto-siege trigger can find capital density.
- **Passive Siege Mode** — replaces the [Y] hotkey. Each frame, the cruiser counts visible capital targets (and the primary mission target) inside its siege envelope (`max_weapon_range × CAP_SIEGE_RANGE_MUL = 1232 px`); when the count reaches `CRUISER_SIEGE_TARGET_THRESHOLD = 2`, the AI auto-fires `_try_fire_siege_mode_for(cruiser)` (sets `siege_until = _mission_time + CAP_SIEGE_DURATION (8.0 s)`). While active the cruiser is **anchored** — `_steer_toward` skips both rotation and translation; every weapon's range is scaled by `CAP_SIEGE_RANGE_MUL = 1.4`, damage by `CAP_SIEGE_DAMAGE_MUL = 1.5`, and fresh cooldowns by `CAP_SIEGE_CD_MUL = 0.6`. **Siege cannot be activated while the cruiser is inside an asteroid field** — `_apply_hazard_pushback` would otherwise drift the anchored hull and break the promise; an aborted call does not consume the charge. Charge is once-per-mission (capitals don't RTB); +1 with the Crash Reload captain perk. Toggle AUTO-SIEGE off via `[V]` to suppress the auto-fire and hold the charge for a hand-picked moment.
- Strategic role: heavy gunline anchor. Stage on the approach to a defended sector; the AI kites into firing range and commits siege when the enemy capital pack lands inside the extended envelope. The 8 s window is enough to land 6–8 main-battery volleys with the CD multiplier; pair with Frigate (AA screen) and Destroyer (long-lance alpha-strike) so the cruiser doesn't get swarmed during its anchored window.

## Captain System (Player Capitals)

Capital wings (`FRIGATE` / `DESTROYER` / `CRUISER`) get a **captain** — managed identically to a fighter pilot. The same `PilotData` class serves both, gated by `is_captain: bool`:

- Captains use a naval rank ladder (Ensign / Lieutenant / Lt. Commander / Commander / Captain) instead of pilot ranks (Rookie → Ace).
- Captain callsigns draw from a separate naval-themed pool (`_CAPTAIN_CALLSIGNS` in `GameManager.gd`).
- Replacement captain costs `COST_CAPTAIN_REPLACE = 200` pts (vs 80 for a pilot) — senior officers don't come cheap.
- Captains earn XP, rank up, and pick perks via the same `perk_picks_available` system as pilots.
- Captain perk slots follow the same ladder: 1 slot below rank 4, 2 slots at rank 4+ (`PilotData.perk_slots()`).

**Captain perks** live in `Weapons.CAPITAL_PERK_DEFS` (separate pool from `PERK_DEFS`). The armory perk panel routes by `wing.is_capital()`:

- **Damage Control** (rank 1) — wing self-repairs at `+CAP_REPAIR_RATE = 0.4` hull/sec while airborne, no carrier dependency. Independent of the player carrier's repair bubble.
- **Gunnery Officer** (rank 1) — +10% cannon damage.
- **Sensor Officer** (rank 1) — +25% detect range.
- **Crash Reload** (rank 3) — +1 charge to the airframe's signature ability (Surge / Long Lance / Siege). One perk works on any capital.
- **Veteran Crew** (rank 4) — first hit each mission deals 0 damage. Rank-4 lifesaver. (Distinct from the pilot **Veteran** perk, which gives +15% cannon hit chance — different name pool.)
- **Steady Hand** (rank 5) — +20% range on all weapons.

Applied at spawn in `_apply_capital_perks(u, wd)` (TacticalView.gd). Mirrors `_apply_wing_perks` plumbing — flags or stat tweaks baked onto the TUnit so combat hooks don't re-read GameManager every frame.

## Capital Armory

Capital wings have full armory access in `LoadoutScreen` — same `[ARMORY]` button as small craft. Slot classes used by capitals (defined in `Weapons.WEAPON_VARIANTS`):

- **CAP_CANNON_LIGHT** — Frigate mounts (3 variants: AA Repeater stock, Long-Barrel Dual, Flak Burst)
- **CAP_CANNON_MEDIUM** — Destroyer mounts (Mark IV stock, Long-Range Railgun, Plasma Battery)
- **CAP_CANNON_HEAVY** — Cruiser mounts (Mark VI stock, Spinal Mount, Heavy Plasma)
- **CAP_MISSILE** — capital missile racks (Capital Missile stock, Long-Range, Capital Cluster)
- **CAP_TORPEDO_LR** — capital long-range torpedoes (Capital Torpedo stock, Extended-Range, Plasma Torpedo)

Per-airframe slot mapping in `WING_SLOT_CLASS`:

- `FRIGATE`   — 3× CAP_CANNON_LIGHT + 1× CAP_MISSILE
- `DESTROYER` — 2× CAP_CANNON_MEDIUM + 2× CAP_CANNON_LIGHT + 4× CAP_TORPEDO_LR
- `CRUISER`   — 3× CAP_CANNON_HEAVY + 2× CAP_CANNON_MEDIUM + 2× CAP_MISSILE

Variants are applied in `_apply_weapon_variants` (TacticalView.gd) — the existing path keys off `unit_type` and walks `WING_SLOT_CLASS`, so capitals plug in without new code. Frame mods (`MOD_DEFS`) are also slottable on capitals via the same shared path.
