# Wing Abilities & Per-Frame Detail

Signature abilities, lineage, hardpoint specifics, and strategic role for each player airframe. For roster overview, ordnance, loadout selection, and armory mechanics see `wings-overview.md`.

## Scout Wing

- `SCOUT` wing type: `detect_range = 1000` — the longest sensor reach in the
  fleet. Twin nose cannons + 1 missile rack (8 missiles, 16 ammo). Fast and
  fragile (speed 260, defense 0.20).
- **Active sensor ping** — one charge per sortie (refreshed on launch). Press
  `P` while a Scout is selected to fire. Spawns a `_pings` entry centred on
  the Scout's current position; every team-1 unit within `PING_RADIUS = 1500`
  is force-revealed for `PING_DURATION = 4.0 s`, bypassing fog and nebulas.
  Visualised as an expanding accent-coloured ring + faint reveal disk drawn
  in `_draw_world` ahead of unit blips. Charge count shown in the wing
  inspect tooltip as `PING N [P]`.
- Strategic role: the eyes of the fleet (WW2 carrier scout / WC Arrow). Use
  ping over a suspected enemy carrier sector to commit a strike before they
  spot you.

## Heavy Fighter Wing

- `HEAVY_FIGHTER` wing type — Thunderbolt lineage (P-47 / WC Thunderbolt VII).
  Massive forward battery (4× wing M-cannon + 2× nose H-cannon), belly
  missile + opportunity torpedo, twin rear L-cannon turret. Tough (defense
  0.50, second only to Gunship) but slow-turning (3.0 rad/s) — not a turn
  fighter.
- **Dive Boost** — one charge per sortie (refreshed on launch). Press `B`
  while a HF is selected to fire. Sets `speed_mul = DIVE_MULT (1.6)` for
  `DIVE_DURATION = 4.0 s`; expiry is checked at the top of `_process` once
  `_mission_time` crosses `dive_until`. Visual: trail thickens by ×1.7 and
  brightens (R/G channels lifted) while the boost is active. Charge count
  shown in inspect tooltip as `DIVE N [B]` or `DIVE ACTIVE [B]`.
- Strategic role: boom-and-zoom committed strike. Cruise to engagement, dive
  in, dump alpha-strike + torpedo, dive out. Pair with Bomber for capital
  hunt or with Fighters for fleet cover.

## Bomber Wing

- `BOMBER` wing type — Broadsword lineage (Wing Commander 2). Slow torpedo
  truck. Speed 120, defense 0.55 (toughest small craft), turn_rate 2.0
  (clumsy). 10 hardpoints: 4× wing M-cannon (mass-driver array, sustained
  forward fire) + 3× torpedo bay + rear L-cannon turret + 2× side L-cannon
  turrets (port + starboard broadside). No missile rack — Bomber is a pure
  cannon-and-torpedo platform. Ordnance `[0 missiles, 56 ammo, 8 torpedoes]`.
- **Torpedo Salvo** — one charge per sortie (refreshed on launch). Press `T`
  while a Bomber is selected to fire. Force-fires every torpedo hardpoint at
  the bomber's current target, bypassing per-hardpoint cooldowns; each shot
  still consumes one torpedo from `u.torpedoes`. Aborts (no charge spent) if
  no torpedo hardpoint can find a target in arc, or if torpedoes are dry.
  With the stock 3-torpedo bay, one salvo lands ~5.4 effective damage_mul of
  capital-biased torpedoes in a single window — the Broadsword's signature
  cruiser/carrier killshot. Charge count shown in inspect tooltip as
  `SALVO N [T]`.
- Strategic role: slow brick that bites. Position early, escort with Fighters
  against interceptors, then commit a salvo run when a capital is in range.
  Side+rear turret coverage punishes flankers; the 4× M-cannon array keeps
  pressure on screen during the approach.

## Gunship Wing

- `GUNSHIP` wing type — Flying Fortress lineage (B-17 / TBF Avenger turret
  philosophy, with a WC Sabre nod). Pure omni platform: every hardpoint is
  all-arc. Speed 100 (slowest small craft), defense 0.62 (toughest small
  craft, edges Bomber's 0.55), turn_rate 2.2. 6 hardpoints: 4× M-cannon
  corner turrets (FL/FR/RL/RR) + 2× omni missile racks. Ordnance
  `[8 missiles, 64 ammo, 0 torpedoes]`. No fixed forward arc — Gunship
  doesn't aim, it projects.
- **Flak Cloud** — one charge per sortie (refreshed on launch). Press `F`
  while a Gunship is selected to fire. Force-fires every cannon and missile
  hardpoint at any in-range enemy in any quadrant, bypassing per-hp
  cooldowns; ordnance still drains via `_fire_weapon`. Aborts (no charge
  spent) if no hardpoint finds a target. Charge count shown in inspect
  tooltip as `FLAK N [F]`.
- Strategic role: 360° defensive screen for the carrier and the slow strike
  ships (Bomber, HF on cruise). Pop Flak Cloud when an interceptor swarm
  closes — six simultaneous hits in any direction wipes a wing-row in one
  beat. Pair with Bomber for the capital lane (Bomber kills the cruiser,
  Gunship eats the screening fighters) or with the carrier on ESCORT for
  late-mission survivability.

## Stealth Fighter Wing

- `RECON` wing type (display name "Stealth Fighter") — Excalibur lineage
  (Wing Commander 3 cloaked Confed flagship). Speed 270, defense 0.25 (light),
  detect_range 800 (between Fighter 500 and Scout 1000), turn_rate 4.20
  (snappy). 4 hardpoints: 2× nose L-cannon (fore narrow) + 1 missile rack +
  **1 torpedo bay** (`damage_mul 1.8`, `bias_capital 1.6`). Ordnance
  `[4 missiles, 24 ammo, 1 torpedo]` — the single torpedo is the bite.
- **Cloak [C]** — one charge per sortie (refreshed on launch). Press `C` while
  a Stealth Fighter is selected to fire. Sets `cloak_until = _mission_time +
  CLOAK_DURATION (4.0 s)`. While active the wing is skipped by enemy target
  acquisition (`_find_target_for_weapon`, `_pick_enemy_wing_target`) and any
  in-flight missiles drop their lock (fly straight) and lose their proximity
  hit. Weapons still fire through cloak — the player can decloak naturally
  by burning the duration on a torpedo run. Visual: blip + trail dim with a
  soft pulse, faint cloak ring around the hull. Charge count shown in inspect
  tooltip as `CLOAK N [C]` or `CLOAK ACTIVE [C]`.
- Strategic role: lone-wolf infiltrator. Find a straggler (isolated cruiser,
  damaged destroyer, supply carrier out of escort), pop Cloak to close to
  torpedo range, salvo the torpedo + missile, and break contact before the
  cloak burns out. Pair with Scout for target identification (Scout's Ping
  reveals the enemy fleet, Stealth Fighter picks off the weakest hull).

## Frigate Wing (Player Capital)

- `FRIGATE` wing type — Fletcher-class destroyer / WC Venture-class corvette
  lineage. Fast picket, anti-fighter screen, 1 escort slot, 700 pts. Speed
  115, defense 0.38 (light — dies first by design), detect_range 620, turn
  0.90 (snappier than Destroyer/Cruiser). 4 hardpoints: fore cannon (30°),
  aft cannon (30°), port AA sponson (45° beam), and an **omni AA missile
  rack** — all with `bias_fighter` ≥ 1.3 so it's bad at killing capitals
  (that's Destroyer/Cruiser's job). Starboard remains a deliberate weak
  hole; flank from the right and you can hurt it.
- **Point-Defense Surge [G]** — one charge per mission (capitals don't RTB).
  Press `G` while a Frigate is selected to fire. Sets `surge_until =
  _mission_time + CAP_SURGE_DURATION (5.0 s)`. While active every weapon
  cooldown is multiplied by `CAP_SURGE_CD_MUL = 0.4` (≈2.5× RPM); the omni
  missile rack also force-fires at any in-range target on activation. Charge
  count shown in inspect tooltip as `SURGE N [G]` or `SURGE ACTIVE [G]`.
- Strategic role: anti-fighter screen for the carrier and slow strikers
  (Bomber, HF on cruise). Pop Surge when an enemy fighter wing closes on
  your bombers, or to swat an inbound missile salvo. Pair with Destroyer for
  full anti-wing/anti-capital coverage; the Frigate clears interceptors,
  the Destroyer kills capital escorts.

## Destroyer Wing (Player Capital)

- `DESTROYER` wing type — Shimakaze-class super-destroyer / Kilrathi Ralari
  lineage. Long-range torpedo platform, 2 escort slots, 1100 pts. Speed 90
  (faster than the rest of the capital line — destroyers are the fastest
  WW2 carriers' escorts), defense 0.58, detect 500, turn 0.55. 8 hardpoints:
  fore + aft medium cannon (`CAP_CANNON_MEDIUM`, 30° arc, range 175), port
  + starboard light AA cannon (`CAP_CANNON_LIGHT`, 45° arc, `bias_fighter
  1.4`, range 145), and **4× forward torpedo tube** (`CAP_TORPEDO_LR`, 30°
  arc, `damage_mul 1.6`, `bias_capital 1.6`, range 320 — longest reach in
  the fleet). Torpedoes fire on a 6 s base cooldown — the Long Lance Salvo
  is what makes the alpha land at once.
- **Long Lance Salvo [T]** — one charge per mission (capitals don't RTB).
  Press `T` while a Destroyer is selected to fire. Routes through the
  shared `_try_fire_torpedo_salvo()` (same handler the Bomber uses for its
  Salvo); each unit_type has its own gating, so the [T] keybind dispatches
  by selected wing. Force-fires every torpedo tube at the destroyer's
  current target, bypassing per-tube cooldowns. Capitals' torpedo
  hardpoints have `ordnance: "none"` so the salvo doesn't deplete a stores
  counter; it's purely cooldown-skipping. Charge count shown in inspect
  tooltip as `SALVO N [T]`.
- Strategic role: long-range capital killer. Cruise just beyond an enemy
  cruiser's gun range, salvo the torpedoes for one shattering alpha, then
  let the medium battery finish the wreck. Pair with Frigate (Frigate
  screens the destroyer from enemy fighter wings while it sets up the
  torpedo run); pair with Cruiser (Cruiser tanks while the destroyer
  flanks). Vulnerable to small craft from the front-quarter blind spots —
  keep your fighters near it on contested approaches.

## Cruiser Wing (Player Capital)

- `CRUISER` wing type — Plunkett-class avenger / Iowa-class battleship
  lineage. Heavy bombardment platform, 3 escort slots, 2000 pts (Fleet
  Carrier or higher). Speed 40 (slowest in the fleet — deliberate, anchored
  doctrine), defense 0.82 (toughest hull), detect 500, turn 0.35 (sluggish).
  7 hardpoints: 3× fore heavy cannon (`CAP_CANNON_HEAVY`, 30° arc, range
  220, `bias_capital 1.2–1.3` — the centerline bow turret hits hardest),
  port + starboard medium broadside (`CAP_CANNON_MEDIUM`, 45° arc, range
  175), and 2× omni capital missile rack (`CAP_MISSILE`, range 260,
  `bias_capital 1.3`). Forward arc dominates; turn beam-on to bring
  broadsides into play.
- **Siege Mode [Y]** — one charge per mission (capitals don't RTB). Press
  `Y` while a Cruiser is selected to fire. Sets `siege_until = _mission_time
  + CAP_SIEGE_DURATION (8.0 s)`. While active the cruiser is **anchored** —
  `_steer_toward` skips both rotation and translation; every weapon's range
  is scaled by `CAP_SIEGE_RANGE_MUL = 1.4`, damage by
  `CAP_SIEGE_DAMAGE_MUL = 1.5`, and fresh cooldowns by `CAP_SIEGE_CD_MUL =
  0.6`. Risk-reward — commit positionally for an 8 s bombardment window
  during which the cruiser can't reposition or turn beam-on. Charge count
  shown in inspect tooltip as `SIEGE N [Y]` or `SIEGE ACTIVE [Y]`.
- Strategic role: heavy gunline anchor. Stage on the approach to a defended
  sector, kite into firing range, then drop Siege when the enemy capital
  pack lands inside the extended range envelope. The 8 s window is enough
  to land 6–8 main-battery volleys with the CD multiplier; pair with
  Frigate (AA screen) and Destroyer (long-lance alpha-strike) so the
  cruiser doesn't get swarmed during its anchored window.

## Captain System (Player Capitals)

Capital wings (`FRIGATE` / `DESTROYER` / `CRUISER`) get a **captain** —
managed identically to a fighter pilot. The same `PilotData` class serves
both, gated by `is_captain: bool`:
- Captains use a naval rank ladder (Ensign / Lieutenant / Lt. Commander /
  Commander / Captain) instead of pilot ranks (Rookie → Ace).
- Captain callsigns draw from a separate naval-themed pool
  (`_CAPTAIN_CALLSIGNS` in `GameManager.gd`).
- Replacement captain costs `COST_CAPTAIN_REPLACE = 200` pts (vs 80 for a
  pilot) — senior officers don't come cheap.
- Captains earn XP, rank up, and pick perks via the same
  `perk_picks_available` system as pilots.

**Captain perks** live in `Weapons.CAPITAL_PERK_DEFS` (separate pool from
`PERK_DEFS`). The armory perk panel routes by `wing.is_capital()`:
- **Damage Control** (rank 1) — +`CAP_REPAIR_RATE = 0.4` hull/sec while ≤
  `CAP_REPAIR_RANGE = 600` of the carrier
- **Gunnery Officer** (rank 1) — +10% cannon damage
- **Sensor Officer** (rank 1) — +25% detect range
- **Crash Reload** (rank 3) — +1 Point-Defense Surge charge
- **Veteran Crew** (rank 4) — first hit each mission deals 0 damage
- **Steady Hand** (rank 5) — +20% range on all weapons

Applied at spawn in `_apply_capital_perks(u, wd)` (TacticalView.gd). Mirrors
`_apply_wing_perks` plumbing — flags or stat tweaks baked onto the TUnit so
combat hooks don't re-read GameManager every frame.

## Capital Armory

The `[ARMORY]` button now appears on capital wing rows in `LoadoutScreen`,
not just small craft. New slot classes in `Weapons.WEAPON_VARIANTS`:
- **CAP_CANNON_LIGHT** — Frigate mounts (3 variants: AA Repeater stock,
  Long-Barrel Dual, Flak Burst)
- **CAP_CANNON_MEDIUM** — Destroyer mounts (Mark IV stock, Long-Range
  Railgun, Plasma Battery)
- **CAP_CANNON_HEAVY** — Cruiser mounts (Mark VI stock, Spinal Mount, Heavy
  Plasma)
- **CAP_MISSILE** — capital missile racks (Capital Missile stock, Long-
  Range, Capital Cluster)
- **CAP_TORPEDO_LR** — capital long-range torpedoes (Capital Torpedo stock,
  Extended-Range, Plasma Torpedo)

`WING_SLOT_CLASS` in `Weapons.gd` declares per-airframe slot mapping:
- `FRIGATE`   — 3× CAP_CANNON_LIGHT + 1× CAP_MISSILE
- `DESTROYER` — 2× CAP_CANNON_MEDIUM + 2× CAP_CANNON_LIGHT + 4× CAP_TORPEDO_LR
- `CRUISER`   — 3× CAP_CANNON_HEAVY + 2× CAP_CANNON_MEDIUM + 2× CAP_MISSILE

Variants are applied in `_apply_weapon_variants` (TacticalView.gd) — the
existing path already keys off `unit_type` and walks `WING_SLOT_CLASS`, so
capitals plug in without new code. Frame mods (`MOD_DEFS`) are also
slottable on capitals via the same shared path.
