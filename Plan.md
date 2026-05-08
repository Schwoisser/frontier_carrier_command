1 Instead of having many frigates the fleet composition should turn 1 destroyer for every two frigates, 1 cruiser for every 3 frigates and 1 support carrier (new type with 4 bays) for every 4
2 a little bit more damage for every ship and gunships should have a bit more ammo

a bit behind the player spawn there should be jumpoint ( make claude design make it) and when the carrier is on top of it there is the option to retreat and end the mission


  ┌─────┬──────────────────┬──────────────────────────────────────────────────────────────────┬───────────────────────────────────────────┬────────────┬─────────────────────────────────────────────────────┐     
  │  #  │       Type       │                             Trigger                              │               Win condition               │ Difficulty │                        Notes                        │     
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤     
  │ 1   │ CARRIER_STRIKE   │ Enemy carrier in adjacent enemy sector                           │ Kill primary (the carrier)                │ 5          │ Highest priority.                                   │     
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤     
  │ 2   │ DEFEND           │ HQ-adjacent sector with E/F ratio ≥ 1.2                          │ Station survives + waves cleared          │ 2–5        │ Wave-based; station you defend dies → loss.         │     
  │     │ (critical)       │                                                                  │                                           │            │                                                     │     
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤     
  │ 3   │ BATTLE           │ Adjacent contested sector with ≥2 capitals on each side          │ Kill all enemy capitals                   │ 1–5        │ Friendly NPC fleet from sector fights alongside     │     
  │     │                  │                                                                  │                                           │            │ you.                                                │
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤     
  │ 4   │ STRIKE           │ Adjacent enemy sector containing cruiser(s) or support           │ Kill primary capital                      │ 1–4        │ Anti-heavy.                                         │
  │     │                  │ carrier(s)                                                       │                                           │            │                                                     │     
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤
  │ 5   │ SWEEP            │ Adjacent enemy sector with ≥2 destroyers, no cruisers            │ All destroyers dead                       │ 2          │ Lane-clear before strike.                           │     
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤
  │ 6   │ ESCORT_RESUPPLY  │ supply_tier < 3 + contested corridor                             │ Transport reaches destination, hull > 50  │ 3          │ Gated to 35 % roll.                                 │     
  │     │                  │                                                                  │ %                                         │            │                                                     │
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤
  │ 7   │ INTERCEPT        │ Contested sector adjacent to friendly with enemy frigates        │ All enemies dead                          │ 2–6        │ Anti-frigate screen.                                │
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤     
  │ 8   │ DEFEND (general) │ Friendly sector with E/F ratio ≥ 0.6                             │ Station survives + waves cleared          │ 1–5        │ Same payload as critical defend.                    │
  ├─────┼──────────────────┼──────────────────────────────────────────────────────────────────┼───────────────────────────────────────────┼────────────┼─────────────────────────────────────────────────────┤     
  │ 9   │ RECON            │ Adjacent non-friendly sector                                     │ Scan complete                             │ 1          │ Gated to 30 % roll. Fallback if nothing else fires. │
  └─────┴──────────────────┴──────────────────────────────────────────────────────────────────┴───────────────────────────────────────────┴────────────┴─────────────────────────────────────────────────────┘     
														
  A couple of structural observations worth flagging before we dive in:                                                                                                                                            
														
  - DEFEND has two trigger tiers but one mission body — same wave/station gameplay, different flavor text and difficulty. We could split or differentiate.                                                         
  - CARRIER_STRIKE / STRIKE both reduce to "kill the primary target" — STRIKE doesn't currently force you to clear escorts or hit a secondary objective, just the one capital.
  - INTERCEPT and BATTLE both win on _all_enemies_dead — only difference is friendly NPC presence and difficulty scoring.                                                                                          
  - RECON has no in-mission challenge — _scan_done triggers on a timer; no enemy contact required.                                                                                                                 
  - SWEEP difficulty is hardcoded to 2 regardless of how many destroyers are present.




Abbility for fighter

What is the condition for sector to be contested or change owner?

Research
research missions

asymetric enemy
remove wingsize upgrade
