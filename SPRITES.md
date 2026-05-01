# Frontier Carrier Command — Sprite Descriptions

Prompt-ready visual specs for Claude Design (or any image generator). Every sprite shares one global aesthetic so the whole set reads as one game.

---

## Global Aesthetic (paste into Claude Design as the design-system base)

**Style**: top-down 2D military radar / CRT terminal. Monochrome green-on-dark with selective accent colors. No photoreal textures, no gradients, no gloss — only flat fills, hard edges, scanline noise.

**Palette**
- Background: `#0A0F1A` (near-black blue)
- Border / grid: `#243F33`
- Dim text / inactive: `#597D6E`
- Body text: `#A6E0BF`
- Accent / friendly: `#38EB7B`
- Warning: `#EBD11F`
- Danger / enemy: `#EB3838`
- Header band: `#3D6651`
- Button idle: `#10381F`, hover: `#1A6138`, border: `#38EB7B`

**Line work**: 1–2 px hard strokes. Dashed strokes (4 on / 3 off) for fog-of-war / stealth. No anti-aliasing softening — keep edges crisp.

**Type**: monospaced terminal font (e.g. Berkeley Mono, IBM Plex Mono, JetBrains Mono). All caps for labels.

**Composition rules for blips**
- Always centered on a tiny pixel-cross "origin" mark
- Heading indicated by a 1-px nose tick or facing line
- Faint detection arc (8% opacity) optional
- Trails are 4–8 fading dots behind the unit, not motion blur

---

## 1. Player Wings (friendly blips — accent green `#38EB7B`)

Each entry: name, silhouette, scale relative to a 32 px tile, distinguishing detail.

| # | Wing | Description |
|---|------|-------------|
| 1 | **Scout** | 3 px solid dot with a 6-dot fading tail. Smallest blip in the set. Reads as "fast, fragile, just a point of light." |
| 2 | **Fighter** | Small equilateral triangle, ~10 px tall, nose forward, hollow with 1 px outline. Single class — the iconic blip. |
| 3 | **Heavy Fighter** | Same triangle as Fighter but ~14 px and with two short side-wing tabs (3 px each) extending from the rear edge. |
| 4 | **Bomber** | Wide, blunt isoceles triangle ~16 px wide × 10 px tall — heavier feel, flatter nose. Filled with 30 % accent, 1 px solid border. |
| 5 | **Gunship** | Diamond ~12 px diagonal with 4 small tick marks projecting outward from each vertex. Reads as "bristling with guns." |
| 6 | **Shuttle** | Rounded square ~10 px with 2 px corner radius. No nose tick — utility, non-combat. |
| 7 | **Recon** | Plus / cross sign ~10 px, with a single dot at the center. Spindly, sensor-heavy silhouette. |
| 8 | **Frigate (escort)** | Elongated hex hull ~20 × 7 px (SVG 40 × 14), nose tick out front, central spine, two amidships hardpoint ticks projecting outboard, two engine bloom pips at stern. Lance-like, sleek but unmistakably a capital. |
| 9 | **Destroyer (escort)** | Chamfered octagonal hull ~28 × 11 px (SVG 56 × 22). Spine line, single deck divider, four turret pips arrayed in two pairs, small filled bridge square at center. Nose tick. Reads chunky and gun-heavy. |
| 10 | **Cruiser (escort)** | Long chamfered octagonal hull ~38 × 15 px (SVG 76 × 30). Bright thick spine, two deck dividers splitting the hull into three sections, six turret pips (two per section), filled bridge bar at midships. Strong nose tick. Apex friendly capital — clearly the largest non-carrier silhouette. |

**Selection ring**: any selected wing gets a 1.5 px dashed circle, ~28 px diameter, in pure `#38EB7B`, slowly rotating in animation.

**WINCHESTER state**: when ordnance dry, overlay a 1 px red `#EB3838` "X" through the silhouette and a tiny "W" tag floating above-right.

---

## 2. Player Carrier Classes (large friendly blip — `#38EB7B`)

| Class | Description |
|------|-------------|
| **Escort Carrier** | Stubby filled rectangle ~36 × 22 px, with a horizontal flight-deck line cutting it in half and 4 small dock notches along the long side. Smallest of the three. |
| **Fleet Carrier** | ~50 × 28 px rectangle, flight-deck line, 6 dock notches, plus a small superstructure block protruding from one long edge. Cleaner geometry, more confident. |
| **Supercarrier** | ~64 × 34 px rectangle with double flight-deck lines (two parallel strips), 8 dock notches, and antenna tick marks rising from one corner. Reads as the apex unit. |

**Hull damage shading**: as `hull_pct` drops below 0.6, paint cracks (2–3 jagged 1 px lines) crossing the hull in `#EB3838`. Below 0.3, add small flicker dots around the silhouette suggesting venting.

---

## 3. Enemy Capital Ships (red blips — `#EB3838`)

Drawn at the same scale as their player counterparts but always in danger red, never accent green.

| Ship | Description |
|------|-------------|
| **Frigate** | Elongated dashed diamond ~20 × 9 px (SVG 40 × 18). Inner crosshair tick at center. Stealth mode: dashes flicker in/out of phase. |
| **Destroyer** | Larger solid elongated diamond ~28 × 13 px (SVG 56 × 26) with a central crosshair and two small inner pips at ±6 amidships (turret housings). |
| **Cruiser** | Long boxy rectangle ~22 × 32 px (SVG 44 × 64) — fortress feel. Two horizontal bulkhead lines split the hull into fore / mid / aft compartments; central inner crosshair; four small filled-square pips at the corners. Bold 1.6 px outer stroke. |
| **Carrier** | Large square ~32 px with a bold cross dividing it into 4 quadrants. The boss silhouette. |

**Ghost variant** (fog-of-war last-known): same shape, 45 % opacity gray `#597D6E`, with a small `?` glyph floating beside it.

---

## 4. Sector Blips (war map)

Drawn as ~20 px hex or rounded-square nodes connected by 1 px adjacency lines.

| State | Color | Detail |
|-------|-------|--------|
| **Friendly** | `#38EB7B` outline, `#0A0F1A` fill | Sector name in body green underneath |
| **Contested** | `#EBD11F` outline, faint pulse animation | Two interlocking arcs on the icon |
| **Enemy** | `#EB3838` outline, dark red fill `#3A0E0E` | Skull-tick mark in upper right |
| **HQ marker** | extra ring (2 px outer dashed ring) | Reserved for friendly capital sector |
| **Selected** | bright accent fill, 1.5 px dashed ring | Used for current mission target |

Adjacency lines: dashed `#243F33`. Active jump route highlighted in `#38EB7B`.

---

## 5. Mission Type Icons (32 × 32 badge)

Drawn as a circular badge ~32 px diameter, dark fill, 1 px accent border, glyph centered.

| Type | Glyph |
|------|-------|
| **CARRIER_STRIKE** | crossed torpedoes over a capital-square silhouette |
| **DEFEND** | shield outline with a small carrier blip behind it |
| **STRIKE** | downward arrow piercing a target reticle |
| **SWEEP** | three small triangle blips in arrow formation |
| **ESCORT_RESUPPLY** | rounded shuttle silhouette with flanking arcs |
| **INTERCEPT** | two converging arrow lines forming an X |
| **RECON** | radar cone (60° wedge) with center dot |

Threat tier corner stripe on the badge: green / yellow / orange / red for LOW / MEDIUM / HIGH / CRITICAL.

---

## 6. Effects & VFX Sprites

| Effect | Description |
|--------|-------------|
| **Missile trail** | 6-dot fading line, dot size 1 → 0.5 px, color shifts accent → dim |
| **Torpedo trail** | thicker 2 px solid line, slightly wavering, accent green |
| **Hit flash** | 4-pointed burst, 12 px, 2 frames: bright accent, then dim |
| **Explosion (small)** | concentric 3-ring expansion, 8 → 18 → 28 px, white-yellow core, fades over 0.4 s |
| **Explosion (capital)** | 5-ring expansion, peaks 60 px, debris dots ejected outward |
| **Detection arc** | thin 8 % opacity green arc, 360°, sized to unit's `detect_range` |
| **Last-known marker** | gray `?` glyph + faded ghost outline (see §3) |
| **Jump-in flash** | white vertical 2 px line stretching to fullscreen height for 6 frames, then collapses |
| **Hyperspace tunnel** | radial streak field — ~80 receding 1 px lines, accent green, 2.5 s |
| **Pause overlay** | full-screen `#0A0F1A` at 60 % opacity, "— PAUSED —" centered in `#38EB7B` |

---

## 7. HUD & UI Elements

| Element | Description |
|---------|-------------|
| **Top bar (44 px)** | Two-row terminal strip. Row 1: mission type + primary target with hull bar. Row 2: HULL / FUEL / AMMO bars (each ~120 px wide, 8 px tall). Far right: red-outlined `[ RESUPPLY ]` button spanning both rows. |
| **Wing roster row** | 200 × 32 px panel: 16 px wing blip, "B3 Fighter MkII", HP bar (60 × 5 px), order tag right-aligned. Click target. |
| **Bay budget pill** | small rounded-rect "BAYS 5/8" — fills with green ticks for used slots. |
| **Section header band** | full-width header, 16 px tall, `#3D6651` fill, 10 px label in `#38EB7B`, all caps. |
| **Key-value row** | `KEY:` in `#597D6E`, value right-aligned in semantic color. 18 px line height. |
| **Resource bar** | label + 170 × 9 px bar, color = green > 60 %, yellow > 30 %, red below. Trailing "%" in dim. |
| **Button (idle)** | `#10381F` fill, `#38EB7B` 1 px border, label `[ ACTION ]` in `#48FF8C`. |
| **Button (hover)** | `#1A6138` fill, same border, label brighter. |
| **Button (danger)** | dark `#1F0707` fill, red `#993333` border, red text — used for NEW GAME, RESUPPLY. |
| **Scrollbar (shop)** | 3 px wide track in `#10261A`, thumb in accent green sized proportionally. |

---

## 8. Pilot Portrait Glyphs (optional flavor)

If you want a small avatar slot per pilot in the wing roster: 16 × 16 px monogram badge — 1 px square, callsign initials in body green, status color border (green = available, yellow = wounded, red = KIA). No faces, no photos — purely typographic, in line with the radar style.

---

## 9. Title / Marketing Composite

A single hero composite that pulls everything together — useful for Steam capsule, README header, or splash screen:

**Scene**: a dark radar-grid background. A friendly Fleet Carrier silhouette in the lower third, surrounded by a flight of 6 small triangle wings in arrow formation. Two enemy red squares in the upper right with a dashed jump line connecting them. A faint sector hex overlay covers the whole frame. Overlay text "FRONTIER CARRIER COMMAND" in monospaced uppercase, accent green, with subtitle "REAL-TIME CARRIER WARFARE" in dim.

---

## How to use these with Claude Design

1. Paste the **Global Aesthetic** block as a Claude Design design-system entry — color tokens + type + line-weight rules become reusable.
2. Generate units in groups of 3–4 for consistency (e.g. all light fighters together; all enemy capitals together).
3. Always include the phrase "top-down 2D radar blip, 1 px hard strokes, monospace label" in the prompt — it keeps the model from drifting into illustrated 3/4-view spaceships.
4. Export as flat PNG with transparent background, then import into the Godot project as `icon` or `marketing` assets only. The actual in-game rendering remains procedural per `CLAUDE.md`.
