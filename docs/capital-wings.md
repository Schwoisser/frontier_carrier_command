# Capital Wings

Per-airframe lineage, hardpoint summary, signature ability, and strategic role for the player's capital escorts (Frigate / Destroyer / Cruiser), plus the captain system and capital armory. For the Signature Behaviors overview table (charges, stance toggles, fan-out rules) see `wing-abilities.md`. For arc constants, slot classes, variants, and the damage formula see `combat.md`.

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
  On trigger, the AI fires `WingCombat.try_fire_pd_surge_for(frigate)` (sets `surge_until = _mission_time + CAP_SURGE_DURATION (5.0 s)`). While active, every weapon cooldown is multiplied by `CAP_SURGE_CD_MUL = 0.4` (≈2.5× RPM); the omni missile rack force-fires at any in-range target on activation. Standard 75% cannon hit chance still applies — Surge accelerates fire rate, doesn't bypass accuracy. Charge is once-per-mission; +1 with the Crash Reload captain perk. Toggle AUTO-SURGE off via `[V]` to hold the charge for a hand-picked moment.
- Strategic role: anti-fighter screen for the carrier and slow strikers (Bomber, HF on cruise). The picket lane positions the Frigate ahead of the carrier, the AI surges automatically when missiles or fighters saturate the screen. Pair with Destroyer for full anti-wing/anti-capital coverage.

## Destroyer Wing (Player Capital)

- `DESTROYER` — speed 72 (frigate is the fastest capital, destroyer second), defense 0.15 (low evasion — large capital, easy to hit), detect 500, turn 0.55. Shimakaze-class super-destroyer / Kilrathi Ralari lineage. 8 hardpoints:
  - Fore + aft medium cannon (range 700, 30° arc)
  - Port + starboard light AA cannon (range 580, 45° arc, `bias_fighter 1.4`)
  - 4× forward torpedo tube (range 1280 — longest reach in the fleet, 30° arc, `damage_mul 1.6`, `bias_capital 1.6`, `cd 6.0`)
- Torpedoes fire on a 6 s base cooldown — the Long Lance Salvo is what makes the alpha land at once.
- **Torpedo lane standoff** — passive engagement profile. The destroyer kites at 1100 px (just inside its 1280 px torpedo range), breaks out perpendicular under 600 px to escape cannon brawl distance, and closes back in over 1.1× kite range. Keeps the torpedo bays in the firing envelope without giving up stand-off.
- **Passive Long Lance Salvo** — replaces the [L] hotkey. Routes through the shared `WingCombat.try_fire_torpedo_salvo_for(leader)` handler (same one Bomber uses). The AI auto-fires when:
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
- **Passive Siege Mode** — replaces the [Y] hotkey. Each frame, the cruiser counts visible capital targets (and the primary mission target) inside its siege envelope (`max_weapon_range × CAP_SIEGE_RANGE_MUL = 1232 px`); when the count reaches `CRUISER_SIEGE_TARGET_THRESHOLD = 2`, the AI auto-fires `WingCombat.try_fire_siege_mode_for(cruiser)` (sets `siege_until = _mission_time + CAP_SIEGE_DURATION (8.0 s)`). While active the cruiser is **anchored** — `WingCombat.steer_toward` skips both rotation and translation; every weapon's range is scaled by `CAP_SIEGE_RANGE_MUL = 1.4`, damage by `CAP_SIEGE_DAMAGE_MUL = 1.5`, and fresh cooldowns by `CAP_SIEGE_CD_MUL = 0.6`. **Siege cannot be activated while the cruiser is inside an asteroid field** — `_apply_hazard_pushback` would otherwise drift the anchored hull and break the promise; an aborted call does not consume the charge. Charge is once-per-mission (capitals don't RTB); +1 with the Crash Reload captain perk. Toggle AUTO-SIEGE off via `[V]` to suppress the auto-fire and hold the charge for a hand-picked moment.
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

Applied at spawn in `UnitFactory.apply_capital_perks(u, wd)` (`scripts/sim/UnitFactory.gd`). Mirrors `UnitFactory.apply_wing_perks` plumbing — flags or stat tweaks baked onto the TUnit so combat hooks don't re-read GameManager every frame.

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

Variants are applied in `UnitFactory.apply_weapon_variants` (`scripts/sim/UnitFactory.gd`) — the existing path keys off `unit_type` and walks `WING_SLOT_CLASS`, so capitals plug in without new code. Frame mods (`MOD_DEFS`) are also slottable on capitals via the same shared path.
