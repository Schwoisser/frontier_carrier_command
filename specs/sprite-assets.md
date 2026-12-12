# Sprite assets

The list of image sprites the game needs, with a description of how each one
should look. Written as a brief for an image generator (Codex). Decided
2026-12-04: ships move from procedural blips to image sprites (`CLAUDE.md`
§ Visual Style). Factions and hull names come from `specs/factions.md` and
`scripts/data/Factions.gd`.

**Status (verified against the tree 2026-12-11): groups A, C and the list icons
are delivered and wired in.**

| Group | On disk | State |
|---|---|---|
| A — roster ships (§4) | 35 / 35: `federation` 10, `cave_cats` 8, `lyceum` 9, `litany` 8 | **delivered**, every delivered size matching §2.2 |
| B — variants and neutral hulls (§5) | 0 / 21 | **not generated** |
| C — projectiles and effects (§6) | 20 / 20 | **delivered** |
| List icons (§6b) | 31 / 31 (every rostered wing role; carriers have none) | **delivered**, not in the original brief |
| D — the rest (§7) | space backdrops delivered under `assets/backgrounds/`, see `specs/backgrounds.md`; the others undecided | **partly moved out** |

Each ship faction also ships a `mounts.json` (engine nozzles and painted gun
positions, in canvas fractions — read by the renderer only, never by the sim).
The renderer draws them: `scripts/render/ShipVisuals.gd` for ships and icons,
`scripts/render/FxVisuals.gd` for effects; how they are drawn is in
`docs/rendering.md` § Ship sprites.

Group B not being generated means carrier classes and support carriers draw the
faction's carrier at their own size, and the props (transport, station, shuttle)
keep the procedural blip. A missing file is always fine: the chain falls back to
the faction placeholder (`FactionBase.draw_placeholder`), then the blip.

Mipmaps are on for every sprite (`*.png.import`, committed alongside the PNGs:
`.gitignore` re-includes `assets/sprites/**/*.import`). A new sprite needs the
same: open it once in the editor's Import dock, or set `mipmaps/generate=true`
in its `.import` file and reimport.

## 1. How to work through this list

1. Read §2 (rules for every sprite) and the faction's style block in §4.
2. Generate the faction's **anchor pair** first: its fighter and its cruiser.
   Get those two approved, then use them as the style reference for the rest of
   that faction.
3. Generate one image per row. Save it at the path in the row's **File** column
   under `assets/sprites/`.
4. Work in priority order: group A (§4), then B (§5), then C (§6), then the
   list icons (§6b). **A and C and the icons are done** — the only group left
   to generate is **B (§5)**. Group D (§7) is mostly not briefed; its one
   decided item, the space backdrops, has moved to `specs/backgrounds.md`.

Every prompt is three parts joined together: the common block (§2.1), the
faction's style block (§4.x), and the row's description.

## 2. Rules for every sprite

- **View:** straight top-down, orthographic. No perspective, no tilt, no
  three-quarter view.
- **Orientation:** nose points **up**. The game rotates the image to the ship's
  heading.
- **Framing:** one ship, centred, on a square canvas. Its longest dimension
  spans about 88 % of the canvas. Nothing is cropped.
- **Background:** transparent PNG. If the generator cannot do transparency, use
  a flat pure magenta `#FF00FF` background with no gradient and no shadow, and
  it is keyed out afterwards.
- **Lighting:** even and flat, from directly above. No cast shadow, no strong
  highlight from one side. The image is rotated in the game, so a baked light
  direction would look wrong.
- **Symmetry:** mirror-symmetric left to right, unless the row says otherwise.
- **Readable when small.** As built (`ShipVisuals.LENGTH_PX` ×
  `SMALL_CRAFT_MUL`): a fighter is about 30 px on screen, a frigate 48, a
  cruiser 84, a Super carrier 128 — and all of them shrink with the zoom past
  `REF_ZOOM = 0.45` down to a floor. Use a bold silhouette, a few large shapes
  and clear contrast. No fine greebling, no thin antennae that vanish when
  scaled down.
- **Contrast against space.** The background in the game is near-black blue
  (`#080D14`). No hull is darker than a mid grey; dark hulls get a lighter rim.
- **Not in the image:** engine flame or exhaust trail, weapon fire, shield
  glow, motion blur, text, numbers, logos, insignia, UI, frame, stars. The game
  draws those itself. Engine nozzles are visible but **unlit or dimly lit**.
- **Not the side colours.** Pure green, teal and red are reserved for the
  game's friend / ally / enemy marker, which is drawn around the sprite. No
  large green, teal or red areas on any hull.
- **Style:** clean painted hard-surface science-fiction art, slightly stylised,
  crisp edges. Not pixel art, not a photo, not a line drawing.
- **Original designs only.** Do not imitate ships from any existing game, film
  or series.

### 2.1 Common prompt block

```
Top-down orthographic sprite of a single spacecraft for a 2D strategy game. Nose pointing up, centred on a square canvas, longest dimension filling about 88% of the canvas, nothing cropped. Transparent background. Flat even lighting from directly above, no cast shadow, no directional highlights. Left-right mirror symmetric. Bold readable silhouette with a few large shapes, strong contrast, no tiny details. Clean painted hard-surface sci-fi style, slightly stylised, crisp edges. Engines visible but unlit: no flame, no exhaust, no weapon fire, no glow effects, no text, no logos, no stars, no frame. No large pure green, teal or red areas. Original design.
```

### 2.2 Canvas sizes

Generate at 1024 × 1024, then deliver scaled down to:

| Class | Delivered size |
|---|---|
| Small craft (scout, fighter, heavy fighter, bomber, gunship, recon, shuttle) | 128 × 128 |
| Frigate, destroyer, transport | 256 × 256 |
| Cruiser, support carrier | 384 × 384 |
| Carrier (all classes), station | 512 × 512 |
| Projectiles | 64 × 64 |
| Effects | as listed in §6 |
| List icons (§6b) | 64 × 64 |

The size a ship has in the game comes from a data table
(`ShipVisuals.LENGTH_PX` / `CARRIER_LENGTH_PX`), never from the image (lockstep
rule: the sim never reads sprite data). The table below only tells the artist
how big the ships are next to each other, so the level of detail fits.

| Role | Length relative to a fighter |
|---|---|
| Scout | 0.8 |
| Fighter | 1 |
| Heavy fighter, recon | 1.3 |
| Bomber, gunship | 1.5 |
| Frigate | 4 |
| Destroyer | 5.5 |
| Cruiser | 7.5 |
| Support carrier | 6 |
| Carrier: Escort / Fleet / Super | 7 / 10 / 13 |
| Station | 12 |

### 2.3 File names

```
assets/sprites/ships/<faction>/<role>.png
assets/sprites/fx/<name>.png
```

`<faction>` is `federation`, `cave_cats`, `lyceum` or `litany`. `<role>` is
the lower-case role name (`fighter`, `heavy_fighter`, `carrier`, …). The pair
`<faction>/<role>` is the visual key the game looks up.

Each ship faction folder also holds a hand-written
`assets/sprites/ships/<faction>/mounts.json`: per role, its canvas `size`, its
engine nozzles `[[x, y, r], …]` and its painted gun positions `[[x, y], …]`,
all as fractions of the canvas side, origin at the canvas centre, +x to
starboard and +y toward the tail. The renderer puts engine glows and muzzle
flashes there. **Render data only** — the sim's
hardpoints live in the weapon tables and are copied across by hand (see
`specs/factions.md` §7.10). A new or replaced sprite needs its row updated.

Fallbacks, so a partial set always works (`ShipVisuals.key_chain`, then
`draw_ship`):

| Missing file | The game uses |
|---|---|
| any `<faction>/<role>.png` | that faction's `draw_placeholder`, and if it declines, the procedural blip |
| `carrier_escort.png`, `carrier_super.png` | that faction's `carrier.png` |
| `support_carrier.png` | that faction's `carrier.png` |
| `transport.png`, `station.png` of a faction | the Federation one |

A substituted image is **not** rescaled to match what it stands in for: every
hull is drawn at its own length from the `ShipVisuals.LENGTH_PX` /
`CARRIER_LENGTH_PX` data table (Escort / Fleet / Super = 72 / 100 / 128 px,
`support_carrier` 58, `carrier` 84), so a `carrier.png` standing in for a Super
carrier simply draws longer.

## 3. Decisions taken here (change them if you disagree)

- **Side colour is a marker drawn by the game, not a tint.** Sprites keep their
  faction's own colours. The game draws friend / ally / enemy as a ring or
  outline around the ship. The other option, grey sprites tinted green or red,
  would throw away the faction palettes.
- **Faction palettes avoid the side colours.** That is why the Litany is
  ivory, gold and blue, and the Lyceum is pearl and violet.
- **One carrier image per faction first.** The class variants (Escort, Super)
  are in group B.
- **Art style** is "clean painted hard-surface, slightly stylised". The anchor
  pair of the first faction is the moment to change it.

## 4. Group A: ships (35 sprites)

### 4.1 Federation (10)

Style block:

```
Faction style: human military fleet. Functional, angular, industrial. Flat armour plates, straight edges, chamfered corners, visible panel seams, boxy engine blocks. Hull colour mid steel grey with a slight blue tint. Accents: white stripes and markings, small orange hazard panels, dark grey recesses. Cockpit and bridge windows pale blue-white.
```

| File | Hull | Description |
|---|---|---|
| `federation/scout.png` | Scout | Very small, slim dart. Needle nose, two short stub wings near the tail, one engine. A large sensor dish or dome on the back takes a third of its length. |
| `federation/fighter.png` | Fighter | Compact arrowhead. Pointed nose, swept delta wings, twin engines side by side, a gun barrel at each wing root, bubble canopy forward of centre. The reference small craft: everything else is judged against it. |
| `federation/heavy_fighter.png` | Heavy Fighter | A bigger, broader arrowhead with a thick fuselage. Wings carry two missile pods each at the tips. Twin large engines, armoured canopy. Looks like the fighter's heavier brother. |
| `federation/bomber.png` | Bomber | Wide and blunt, wider than long. Flat rounded nose, thick straight wings, two long torpedo tubes slung under the centre line and visible past the nose. Three engines in a row. |
| `federation/gunship.png` | Gunship | Stocky diamond-shaped hull with four gun turrets, one at each corner. No real wings. Short, dense, bristling with barrels. |
| `federation/recon.png` | Stealth Fighter | Flat faceted wedge, like folded paper. No visible seams, guns or pods. Darker than the other Federation hulls (dark slate, not black) with a thin pale edge line so it still reads. Engines hidden under a notched tail. |
| `federation/frigate.png` | Frigate | Long narrow lance of a hull, six times as long as wide. Pointed prow, a raised spine along the top, one turret on each side amidships, two engines at the stern. |
| `federation/destroyer.png` | Destroyer | Chunky elongated octagon. Four turrets in two pairs, fore and aft of a square bridge block at the centre. Missile hatches in a row along each flank. Three engines. |
| `federation/cruiser.png` | Cruiser | Long, heavy, slab-sided hull in three clear sections split by two deep seams. Six turrets, two per section. A long bridge bar across the middle section. Four engines in a block. |
| `federation/carrier.png` | Carrier | Long rectangular hull dominated by a flat flight deck with a pale centre line running nose to tail. Six hangar notches along one side, a small control tower offset to the other side (the one asymmetric Federation ship). Point-defence turrets at the four corners, wide engine block at the stern. |

### 4.2 Cave Cats (8)

Style block:

```
Faction style: predator clans from a lightless cave world. Lean, hooked, organic-angular shapes: slim spines, long scythe wings swept back, curved blade claws at the front that hook inward. Hulls look carved and forged, not assembled from plates. Hull colour weathered basalt grey, mid-dark with a lighter worn rim. Accents: bone-white claw blades and ridges, warm amber lights in slit-shaped windows, dull bronze bands. No round disc hulls.
```

| File | Hull | Description |
|---|---|---|
| `cave_cats/scout.png` | Whisker | Tiny and very thin. A needle body with two long, fine, swept-back fins like whiskers. One amber slit window, one engine. |
| `cave_cats/fighter.png` | Claw | Slim spine with two scythe wings swept sharply back. Each wing ends at the front in a curved bone-white blade that hooks inward, so the nose looks like an open paw. Twin small engines. |
| `cave_cats/heavy_fighter.png` | Fang | A heavier Claw with one long central bone-white ram blade as the nose, flanked by two shorter hooked blades. Thick shoulders where the wings join. Three engines. |
| `cave_cats/bomber.png` | Maul | Broad, heavy and hunched. Two thick forearms reach forward left and right of a short body, each ending in a blunt rocket-pod block with a honeycomb of tube openings. Looks like a paw about to strike. |
| `cave_cats/frigate.png` | Prowler | Long lean hull with a low profile. Narrow hooked prow, two swept-back blade fins amidships, a ridge of bone-white vertebrae along the spine. Two gun slits on each flank. |
| `cave_cats/destroyer.png` | Ravager | Wide-shouldered forward-heavy hull. Two massive forward gun arms curve inward like pincers around an open gap at the bow. Narrow waist, flared stern with four engines. |
| `cave_cats/cruiser.png` | Pride Ship | Long heavy hull shaped like a blade laid flat. Rows of gun ports along both flanks for broadsides, with bronze bands between them. A crest of three bone-white blades rises from the bow. Wide stern. |
| `cave_cats/carrier.png` | Den Ship | A hollowed crescent: two long arms curve forward around an open launch cave in the middle, lit amber from inside. Heavy guns on the arm tips, thick armoured back, five engines along the stern. |

### 4.3 Lyceum (9)

Style block:

```
Faction style: frail scholars with the most advanced technology. Precise, delicate, geometric: rings, circles, thin struts, open centres you can see through. Smooth seamless surfaces with no rivets or plates. Hull colour pearl white to pale silver. Accents: violet glass lenses and emitters, thin dark graphite lines, small pale gold fittings. Ships look like scientific instruments.
```

| File | Hull | Description |
|---|---|---|
| `lyceum/scout.png` | Lens | A single ring with a violet glass disc in the middle, like a monocle. Two short thin struts trail behind to a tiny engine. |
| `lyceum/fighter.png` | Prism | A slim triangular frame, open in the centre, with a violet emitter crystal at the nose and a thin ring around the tail engine. |
| `lyceum/heavy_fighter.png` | Lancet | One long thin lance barrel as the whole centre line, ending in a violet emitter. Two small rings sit on either side of the tail like a tuning mechanism. Longer and narrower than any other small craft. |
| `lyceum/gunship.png` | Mirror | A wide curved dish facing forward, like a shallow bowl seen from above, with a row of small violet emitters along its front rim. Short body and one engine behind it. Wider than long. |
| `lyceum/recon.png` | Null | A thin open ring with almost nothing inside: a small dark graphite core held by three hair-thin struts. The palest and emptiest Lyceum shape. |
| `lyceum/frigate.png` | Monitor | A slender central rod with three rings of decreasing size threaded along it, largest at the stern. Small violet point-defence emitters spaced around each ring. |
| `lyceum/destroyer.png` | Theorem | A long central beam barrel running the full length of the ship, held inside two large rings fore and aft joined by four thin struts. Violet emitter at the bow. |
| `lyceum/cruiser.png` | Proof | A very long siege lance: a thick barrel with a large violet lens at the bow, five rings along its length growing wider toward the stern, and a round engine housing at the back. The longest and thinnest capital in the game. |
| `lyceum/carrier.png` | Archive | A great open ring, like a wheel, with a slim central hull through the middle held by six spokes. Hangar openings on the inner face of the ring. A large sensor dish at the bow. Elegant and lightly armed. |

### 4.4 Litany (8)

Style block:

```
Faction style: a theocratic host. Tall, solemn, architectural shapes like a cathedral seen from above: pointed arches, paired spires, long tuning-fork prongs, ribbed vaults. Strongly symmetric, heavy and thick. Hull colour ivory to warm sandstone. Accents: gold ribs and trim, deep lapis blue inlay panels and windows, small pale blue-white lights. No purple.
```

| File | Hull | Description |
|---|---|---|
| `litany/scout.png` | Votary | A small teardrop hull with a single gold ring halo around its middle. One engine. Simple and plain. |
| `litany/fighter.png` | Acolyte | A short thick hull shaped like a pointed arch, open at the front like a small tuning fork. Plain ivory with one gold band. Looks cheap and sturdy. |
| `litany/heavy_fighter.png` | Penitent | A heavier tuning fork: two long thick prongs with a lapis blue plasma emitter set deep in the gap between them. Ribbed gold shoulders, twin engines. |
| `litany/bomber.png` | Censer | A round, heavy, bell-shaped body with a wide mouth at the front holding one large lapis blue plasma chamber. Three short gold fins around the stern, like a hanging incense burner seen from above. |
| `litany/frigate.png` | Verger | A narrow hull with one tall pointed spire at the bow and a row of gold ribs along each flank. Two plasma emitters set between the ribs. |
| `litany/destroyer.png` | Deacon | Two parallel hulls joined by three arched bridges, with a battery of four lapis blue plasma emitters in the gap between them. Thick stern. |
| `litany/cruiser.png` | Basilica | A massive cross-shaped hull like a cathedral floor plan: long nave, short transepts, a round domed apse at the stern. Twin spires at the bow, gold ribs along the nave, lapis blue windows along both sides. The broadest and heaviest cruiser in the game. |
| `litany/carrier.png` | Reliquary | A vast vaulted hull, widest at the middle, with a row of arched hangar doors along each flank and a large gold-ribbed dome at the centre. Twin tuning-fork prongs at the bow. The heaviest ship in the game. |

## 5. Group B: variants and neutral hulls (21 sprites)

Each uses its faction's style block from §4.

| File | Description |
|---|---|
| `<faction>/carrier_escort.png` (×4) | The faction's carrier, shorter and simpler: about two thirds of the length, fewer hangar openings, fewer turrets. |
| `<faction>/carrier_super.png` (×4) | The faction's carrier, longer and grander: a second flight deck or a second row of hangars, more turrets, one extra feature that marks it as the flagship (Federation: sensor mast; Cave Cats: a third central arm; Lyceum: a second outer ring; Litany: a second dome). |
| `<faction>/support_carrier.png` (×4) | A small hangar ship in the faction's style: a short hull with one hangar opening at the stern and two turrets. Reads as a little carrier, not a flagship. |
| `<faction>/transport.png` (×4) | An unarmed freighter in the faction's style: a small cockpit or bridge at the bow, a long row of four cargo containers behind it, one engine block. Plain and slow-looking. |
| `<faction>/station.png` (×4) | A base, not a ship: no nose and no engines, and it looks the same from every side. Federation: a hexagonal hub with six docking arms. Cave Cats: a hollowed asteroid ringed with blade spires, amber-lit cave mouths. Lyceum: three concentric rings around a violet core. Litany: a round domed sanctuary with eight radial spires. |
| `federation/shuttle.png` | A small boxy utility craft: rounded rectangular body, stubby fins, one engine, no weapons. |

## 6. Group C: projectiles and effects

Same rules as §2, with two changes: these **do glow**, and they are not tied to
a faction style block. Projectiles point nose up.

| File | Size | Description |
|---|---|---|
| `fx/missile.png` | 64 × 64 | Thin white missile with small tail fins and an orange band. No flame. |
| `fx/torpedo.png` | 64 × 64 | Thick blunt grey torpedo with a pale blue glowing tip. No flame. |
| `fx/rocket.png` | 64 × 64 | Short stubby unguided rocket, dull bronze with a bone-white tip (Cave Cats). |
| `fx/plasma_bolt.png` | 64 × 64 | An elongated teardrop of lapis blue plasma with a white-hot core, tail fading downward (Litany guns). |
| `fx/plasma_torpedo.png` | 64 × 64 | A larger, rounder ball of the same plasma with a gold-white core (Censer). |
| `fx/beam_segment.png` | 64 × 256 | A straight vertical violet-white beam that tiles end to end: bright white core, soft violet edge, identical at top and bottom edge (Lyceum lances). |
| `fx/cannon_tracer.png` | 16 × 64 | A short bright yellow-white streak (Federation and Cave Cats guns). |
| `fx/shield_bubble.png` | 256 × 256 | A circular translucent shell seen from above: faint pale blue hexagon pattern, brighter at the rim, nearly clear in the middle (Litany aegis). |
| `fx/explosion_small_1.png` … `_4.png` | 128 × 128 | Four frames of a small explosion: white flash, orange fireball, breaking up, grey smoke wisps. |
| `fx/explosion_capital_1.png` … `_6.png` | 512 × 512 | Six frames of a large explosion with debris: flash, expanding fireball, secondary bursts, debris flying out, fading embers, smoke. |
| `fx/jump_flash.png` | 256 × 256 | A round burst of white-blue light with thin radial streaks. |
| `fx/engine_glow.png` | 64 × 64 | A soft round blue-white glow that fades to nothing. The game places it on engine nozzles and tints it per faction. |

## 6b. List icons (delivered; not in the original brief)

A second, simplified image per **rostered wing role**, for the 20–36 px rows in
the wing panel, shop and loadout. Added with the sprite pass (`fd157df`), after
§1–§6 were written.

```
assets/sprites/icons/<faction>/<role>.png     64 × 64
```

Same `<faction>/<role>` key as the ships, so `ShipVisuals.draw_icon` can look
one up with the same chain; it falls back to the full ship sprite, then
`draw_ship`'s own chain. Carriers have no icon (they are not a wing). On disk:
`federation` 9, `cave_cats` 7, `lyceum` 8, `litany` 7 = 31 — every
`Factions.roles(f)` entry except `CARRIER`. `TestShipSprites._test_icons`
asserts each one resolves through `ShipVisuals.icon_entry` to its own key.

Rules as §2, with three changes: the canvas is 64 × 64, the ship fills more of
it, and detail is cut hard — at 24 px only the silhouette and one or two large
shapes survive.

## 7. Group D: the rest

| Item | State |
|---|---|
| Space backgrounds (star field, nebulae) | **Decided and delivered 2026-12-08** — moved out of this spec into `specs/backgrounds.md`: 7 regions of painted parallax layers (`far` / `mid` / optional `body`) under `assets/backgrounds/<id>/`, drawn by `scripts/render/SpaceBackdrop.gd`, with the procedural starfield as the fallback. All 7 region folders are on disk. Do not brief backgrounds from this file. |
| HUD frames, buttons and panels | not decided; still procedural |
| War-map nodes and mission icons | not decided; still procedural |
| Pilot and captain portraits | not decided; none exist |
| Title art | not decided; none exists |

Each remaining item needs a decision on the overall look of the screen first.
Add it here when that is decided.
