# Space backdrops

The tactical view's sky: painted parallax layers, one set per **region** of
space, one region per strategic sector. Decided 2026-12-08. Code:
`scripts/render/SpaceBackdrop.gd`; draw rules: `docs/rendering.md` § Space
backdrop. The war map is not affected.

**This file supersedes the "space backgrounds" line of
`specs/sprite-assets.md` §7 (Group D).** Brief and replace backdrop art from
here, ship and effect sprites from there. All 7 regions are delivered
(`assets/backgrounds/`); `core_glow` has no `body.png` by design.

## Rules

- **Dark and quiet.** Ships, the side outline (friend green / enemy red),
  beams, tracers and the HUD have to read on top. Art is capped in
  `tools/backdrop_process.py` and dimmed again per region in
  `SpaceBackdrop.REGIONS` (`far` / `mid` / `body_mod`) — tune there first,
  repaint second.
- **Cosmetic only.** The sim never reads a region; it is not in
  `compute_state_hash`; no hazard, sensor or movement rule depends on it.
- **No fake hazards.** A backdrop must not look like something the sim has:
  no asteroids or rocks, and gas stays far dimmer than a nebula hazard (which
  keeps its dashed rim). A region says nothing about the sector's hazards.
- **No new save fields.** The region comes from data that is already saved
  and synchronized.

## Regions

| # | id (folder) | Name | Look | Body |
|---|---|---|---|---|
| 0 | `deep_void` | Deep Void | near-black, faint navy haze, thin grey-teal dust | small spiral galaxy |
| 1 | `azure_nebula` | Azure Nebula | dark blue cloud banks, cyan veils | pale ice moon |
| 2 | `ember_nebula` | Ember Nebula | maroon / rust clouds, orange filaments | dim red dwarf |
| 3 | `core_glow` | Core Glow | warm star dust, amber glow band, tan dust lanes | — |
| 4 | `ice_cluster` | Ice Cluster | cold blue-white star cluster, frost mist | blue-white giant star |
| 5 | `giant_edge` | Giant's Edge | quiet dark space, faint ring-dust band | ringed gas giant |
| 6 | `void_rift` | Void Rift | near-black with dim magenta / teal fissures | black hole |

## Which sector gets which region

`SpaceBackdrop.region_map(sectors, campaign_seed)` → one region per sector
index. Regions are **patches of the war map**:

1. Pick 7 anchor sectors: the HQ first, then each time the sector farthest
   from every anchor picked so far (lower index wins a tie).
2. The HQ anchor is always **Giant's Edge** (the home system). The other six
   anchors get the remaining regions in an order shuffled by the campaign
   seed.
3. Every sector takes the region of its nearest anchor.

A map with 7 or more sectors shows all seven regions. Inputs are the campaign
seed, sector positions (rounded to whole units, so a save round trip cannot
move a border) and the HQ flag — all saved and synchronized, so every client
and every load agrees. Inside a region, `sector_variant(idx)` shifts the
layers and places the body, so two sectors of one region differ; the body
shows in only a share of a region's sectors (`body_chance`).

## Files

`assets/backgrounds/<id>/`:

| File | What | Size |
|---|---|---|
| `far.png` | opaque seamless tile, the region's sky | 1024² RGB |
| `mid.png` | seamless gas / dust tile, brightness → alpha | 1024² RGBA |
| `body.png` | one object on a clear background (optional) | 768² RGBA |

The `.import` files are committed (see `.gitignore`). A region whose
`far.png` is missing falls back to the procedural sky.

## Making or replacing a layer

Art comes from Codex, then `tools/backdrop_process.py`:

```
codex exec --skip-git-repo-check -s workspace-write "Generate one image with your image generation tool (1024x1024, square). <prompt> Save the final image as X.png in the current directory." < /dev/null
python3 tools/backdrop_process.py far  raw/X_far.png  assets/backgrounds/<id>/far.png  [--gain G] [--max-lum L]
python3 tools/backdrop_process.py mid  raw/X_mid.png  assets/backgrounds/<id>/mid.png  [--gain G]
python3 tools/backdrop_process.py body raw/X_body.png assets/backgrounds/<id>/body.png --key green|black
godot --headless --path . --import
```

(`< /dev/null` matters: without it `codex exec` waits on stdin.)

Prompt patterns that worked:

- **far** — "Square seamless-tileable space background texture for a top-down
  2D strategy game: <the region>. Dark overall, low contrast, muted. Painterly
  sci-fi game art, no planets, no asteroids, no ships, no text, no border, no
  lens flare." The tool makes it truly seamless afterwards.
- **mid** — "Square image on a PURE BLACK background: <wisps>, feathered,
  large areas of empty black between them, no stars. Subtle. Will be used as
  an additive overlay layer in a game."
- **body, opaque (planet, moon)** — "... centred on a flat PURE BRIGHT GREEN
  (#00FF00) chroma-key background with a margin on all sides. No glow, no
  atmosphere halo, no shadow on the background" → `--key green`.
- **body, glowing (star, galaxy, black hole)** — "... glow that fades
  smoothly to black, centred on a PURE BLACK background with a wide black
  margin" → `--key black`.

Check with `godot --path . res://tests/tools/BackdropShowcase.tscn -- --out DIR`
(needs a display): every region at zoom 0.06 / 0.16 / 0.6 under a live
battle, a crossfade frame, and the procedural fallback.
