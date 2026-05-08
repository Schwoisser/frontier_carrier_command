# Tactical UI

Pause behaviour, world dimensions, top-bar HUD, and audio synthesis.

## Pause

- **Space** toggles pause (`_paused` bool in `TacticalView`)
- While paused: all simulation stops (movement, combat, timers, dock/repair)
- Camera pan and zoom remain active while paused
- A semi-transparent "— PAUSED —" overlay is drawn with "SPACE to resume" hint

## Tactical Map

- World size: `WORLD_W = 7000`, `WORLD_H = 5000`
- All spawn positions use these constants; no hardcoded coordinates
- Default camera zoom: 0.45 (reduced from 0.75 to accommodate the larger arena)

## Tactical HUD

Top bar is 44 px tall (two rows):
- Row 1: mission type | PRIMARY target name + hull bar
- Row 2: carrier HULL bar | FUEL bar | AMMO (munitions) bar — all sourced from `GameManager`
- RESUPPLY button spans both rows on the far right
- Wings panel starts at y=44 (directly below the top bar)

## Audio

`SoundManager` synthesises all sounds at runtime via `AudioStreamGenerator` (44100 Hz, 50 ms buffer). No audio files. Presets: `ui_click`, `wing_order`, `combat_hit`, `success`, `failure`, `wave_alarm`, `scan_complete`, `jump_tone`.
