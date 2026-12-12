extends RefCounted

# ---------------------------------------------------------------------------
# TacticalPalette — the one home for the radar palette (RefactorPlan Phase 3).
#
# Reference it the way the rest of the codebase references UIChrome:
#
#     const Pal = preload("res://scripts/render/TacticalPalette.gd")
#
# and in a migrating screen keep a one-line alias so existing references
# compile untouched:  const C_ACCENT = Pal.C_ACCENT
#
# ── The rule this file was built under ─────────────────────────────────────
#
# The palette was copy-pasted into 12 files and several tokens have drifted.
# A token is promoted here with ONE canonical value only where every file that
# declares it already agrees BYTE FOR BYTE. Where files genuinely disagree the
# variants each get their own named token and a CONFLICT note saying who uses
# what and what unifying would change on screen. Nothing is silently averaged:
# picking a winner is a design call for the owner, not a cleanup.
#
# Section 1 is therefore safe to migrate a call site onto today.
# Section 2 is NOT — read the note above each token first.
#
# No draw functions live here on purpose: tests/unit/TestStaticDraw.gd
# discovers "public static func taking a CanvasItem" under scripts/render and
# scripts/ui and demands coverage for each. A consts-only file adds nothing to
# cover. Chrome that draws belongs in scripts/ui/UIChrome.gd.
# ---------------------------------------------------------------------------


# ===========================================================================
# 1. Canonical tokens — byte-identical in every file that declares them.
#    Safe to alias a call site onto with no visual change whatsoever.
# ===========================================================================

# Text ----------------------------------------------------------------------
# 10 declarations, all identical (+ PilotPortrait.C_BODY, same colour).
const C_TEXT      := Color(0.65, 0.88, 0.75)

# Structure -----------------------------------------------------------------
# 6 declarations as C_BORDER, + TacticalView.C_HUD_BDR — same colour, two
# names. Migrate TacticalView's HUD border onto C_BORDER when its turn comes.
const C_BORDER    := Color(0.14, 0.26, 0.20)
# 3 declarations (LoadoutScreen, MainMenu, UIChrome). The old solid band fill;
# the newer band motif uses C_PANEL_HI + a 3 px accent stripe instead.
const C_HEADER    := Color(0.24, 0.40, 0.32)

# Elevation -----------------------------------------------------------------
# 7 declarations each, all identical. Panel fill tiers 1 and 2.
const C_PANEL     := Color(0.039, 0.086, 0.125)
const C_PANEL_HI  := Color(0.071, 0.133, 0.184)

# Semantic ------------------------------------------------------------------
# C_ACCENT: 11 declarations, all identical, + DebriefScreen.C_SUCCESS,
# LoadoutScreen.C_GOOD and WarMapDisplay.C_FRIENDLY — same colour, 4 names.
const C_ACCENT    := Color(0.22, 0.92, 0.48)
# C_WARN: 6 declarations, all identical, + LoadoutScreen.C_LCH_BDR,
# MissionBadge.C_MED and WarMapDisplay.C_CONTESTED.
const C_WARN      := Color(0.92, 0.82, 0.12)
# C_INTEL: 4 declarations, all identical.
const C_INTEL     := Color(0.310, 0.769, 0.878)
# C_PRIMARY: 2 declarations (StrategicOverlay, TacticalView), identical.
const C_PRIMARY   := Color(1.00, 0.70, 0.10)
# Not declared as a const anywhere, but the same literal appears as
# MissionBadge.C_HIGH and twice inline in StrategicOverlay (_diff_col,
# _threat_col). Named here so the fourth copy does not get written.
const C_ALERT     := Color(0.95, 0.52, 0.12)
# LoadoutScreen.C_STEEL, plus the same literal inline in TacticalView's
# disabled-button hint.
const C_STEEL     := Color(0.23, 0.31, 0.28)

# Button ladder -------------------------------------------------------------
# 4 declarations each, all identical; only the names drift
# (C_BTN_HOV / C_BTN_HOVER, C_BTN_BDR / C_BTN_BORDER, C_BTN_TXT / C_BTN_TEXT).
# C_BTN_TEXT is also MainMenu.C_ACCENT_HOT.
const C_BTN_IDLE  := Color(0.06, 0.22, 0.14)
const C_BTN_HOVER := Color(0.10, 0.38, 0.22)
const C_BTN_BDR   := Color(0.22, 0.88, 0.48)
const C_BTN_TEXT  := Color(0.28, 1.00, 0.55)

# Aliases kept so a migrating file can drop its local const without renaming
# every reference in the same commit.
const C_SUCCESS   := C_ACCENT
const C_GOOD      := C_ACCENT
const C_HUD_BDR   := C_BORDER
const C_BTN_HOV   := C_BTN_HOVER
const C_BTN_BORDER := C_BTN_BDR
const C_BTN_TXT   := C_BTN_TEXT

# Single-owner tokens, promoted so new code has one place to look. Each is
# declared in exactly one file today, so there is nothing to reconcile.
const C_ALLY        := Color(0.28, 0.76, 0.72)   # TacticalView: teammate hulls
const C_FLASH       := Color(1.00, 0.55, 0.10, 0.75)
const C_TRANSPORT   := Color(0.38, 0.72, 1.00)
const C_WP          := Color(0.20, 0.55, 0.35, 0.75)
const C_HUD_BG      := Color(0.03, 0.06, 0.05, 0.90)
const C_UNAVAIL     := Color(0.20, 0.24, 0.22)   # LoadoutScreen
const C_GALAXY_WARM := Color(0.55, 0.36, 0.16, 0.22)
const C_GALAXY_COOL := Color(0.28, 0.22, 0.46, 0.22)
const C_LANE        := Color(0.14, 0.22, 0.28, 0.55)   # WarMapDisplay


# ===========================================================================
# 2. CONFLICTS — the same token name with different values in different files.
#    DO NOT point a call site at one of these without reading the note.
#    Each variant keeps its own name so the drift stays visible in a diff.
# ===========================================================================

# ── C_DIM — three values ───────────────────────────────────────────────────
# C_DIM_MENU  (0.35, 0.52, 0.43)  DebriefScreen, DrydockOverlay, LoadoutScreen,
#                                 LobbyScreen, MainMenu, MissionBadge,
#                                 StrategicOverlay, UIChrome   (8 files)
# C_DIM_HUD   (0.32, 0.50, 0.40)  TacticalView                 (-0.02/-0.02/-0.03)
# C_DIM_MAP   (0.30, 0.45, 0.38)  WarMapDisplay                (-0.05/-0.07/-0.05)
# They form a monotone darkening ladder with no comment anywhere explaining
# it. RECOMMENDATION: unify on C_DIM_MENU. The deltas are below a JND against
# the near-black radar ground, nothing reads "deliberately darker here", and
# the two outliers are exactly the two files that were written first. Flagged,
# not done: unifying repaints secondary text on the live HUD and the war map.
const C_DIM_MENU := Color(0.35, 0.52, 0.43)
const C_DIM_HUD  := Color(0.32, 0.50, 0.40)
const C_DIM_MAP  := Color(0.30, 0.45, 0.38)
# The majority value, for new code that just wants "dim".
const C_DIM      := C_DIM_MENU

# ── C_BG — two values ──────────────────────────────────────────────────────
# (The Phase 3 measurement listed C_BG as non-conflicting. It is not.)
# C_BG        (0.04, 0.06, 0.10)  DebriefScreen, LoadoutScreen, LobbyScreen,
#                                 MainMenu, MatchSetup, MissionBadge,
#                                 PilotPortrait, UIChrome, WarMapDisplay
#                                 (+ WarMapDisplay.HEX_FILL_FRIENDLY)
# C_BG_WORLD  (0.03, 0.05, 0.08)  TacticalView
# RECOMMENDATION: keep both. TacticalView's is the live world ground that
# blips, tracers and the starfield are read against; every other user is a
# full-screen menu. A deliberately darker play field is a normal choice and
# the one case here where a separate token is clearly earned.
const C_BG       := Color(0.04, 0.06, 0.10)
const C_BG_WORLD := Color(0.03, 0.05, 0.08)
const C_BG_DEEP  := Color(0.02, 0.03, 0.06)   # MainMenu vignette, single user

# ── C_DANGER — two values ──────────────────────────────────────────────────
# C_DANGER        (0.92, 0.22, 0.22)  DebriefScreen, DrydockOverlay,
#                                     LoadoutScreen, LobbyScreen, MainMenu,
#                                     StrategicOverlay, TacticalView (7 files;
#                                     the Phase 3 measurement said 6)
#                                     + DebriefScreen.C_FAILURE,
#                                       MissionBadge.C_CRIT,
#                                       WarMapDisplay.C_ENEMY
# PilotPortrait   (0.95, 0.22, 0.22)  one file, +0.03 red only
# RECOMMENDATION: unify on C_DANGER and delete PilotPortrait's. A 3 % red lift
# on one small widget against 11 other uses of the same semantic red is drift,
# not design, and there is no comment claiming otherwise.
const C_DANGER   := Color(0.92, 0.22, 0.22)
const C_FAILURE  := C_DANGER

# ── C_SELECT / C_SELECTED — two values, two names ──────────────────────────
# (Also missing from the Phase 3 measurement.)
# TacticalView.C_SELECT    (1.00, 1.00, 0.50)
# WarMapDisplay.C_SELECTED (1.00, 1.00, 0.55)
# RECOMMENDATION: unify on C_SELECT. Same role (selection yellow), 5 % blue
# apart, different spelling of the same word -- a copy-paste that was retyped.
const C_SELECT   := Color(1.00, 1.00, 0.50)

# ── C_GRID — two values, but NOT the same thing ────────────────────────────
# TacticalView.C_GRID (0.07, 0.11, 0.09, 0.30) is the world radar grid and
# carries alpha; MainMenu.C_GRID (0.08, 0.15, 0.12) is the opaque menu
# backdrop grid and has a C_GRID_FAINT partner. RECOMMENDATION: leave alone,
# rename MainMenu's to C_MENU_GRID when that file migrates. Two tokens that
# happen to share a name, not one token that drifted.
const C_GRID        := Color(0.07, 0.11, 0.09, 0.30)
const C_MENU_GRID   := Color(0.08, 0.15, 0.12)
const C_MENU_GRID_F := Color(0.05, 0.10, 0.08)


# ===========================================================================
# 3. Sector-control trios.
#
# "Sector control -> colour" has FIVE implementations across three different
# colour sets. They sort into two coherent families, and the split looks
# deliberate rather than accidental:
#
#   STRATEGIC (the war map and the strategic overlay) uses the SEMANTIC trio
#   -- accent green / warn amber / danger red, the same three colours the
#   buttons and gauges use. StrategicOverlay._control_color literally returns
#   C_ACCENT / C_WARN / C_DANGER; WarMapDisplay declares C_FRIENDLY /
#   C_CONTESTED / C_ENEMY whose values are byte-identical to those same three.
#   That answers the open question about TacticalView.C_ACCENT ==
#   WarMapDisplay.C_FRIENDLY: it is NOT a drifted C_FRIENDLY. The war map
#   deliberately paints sectors in the HUD semantic trio, all three of them,
#   and C_FRIENDLY is just the local name for accent green on that screen.
#
#   TACTICAL (the live world and the debrief) uses a separate, slightly
#   deeper BLIP trio -- the colours hulls are drawn in. TacticalView and
#   DebriefScreen agree exactly on friendly (0.20,0.90,0.45) and enemy
#   (0.90,0.22,0.22).
#
# The one real orphan is CONTESTED: TacticalView has no contested blip colour
# and substitutes C_WARN, while DebriefScreen declares its own
# (0.90, 0.80, 0.10) -- a fourth yellow that exists nowhere else.
# RECOMMENDATION: keep the two families, and point DebriefScreen's contested
# at CTRL_TACTICAL's (= C_WARN) so the tactical trio has three members
# instead of two-and-a-half.
# ===========================================================================

const C_FRIENDLY_BLIP  := Color(0.20, 0.90, 0.45)   # TacticalView, DebriefScreen
const C_ENEMY_BLIP     := Color(0.90, 0.22, 0.22)   # TacticalView, DebriefScreen
const C_CONTESTED_ORPHAN := Color(0.90, 0.80, 0.10) # DebriefScreen only

# Indexed by SectorData.SectorControl {FRIENDLY, CONTESTED, ENEMY}. Left
# untyped so the const expression stays trivially valid; read an element into
# an annotated local (`var c: Color = Pal.CTRL_TACTICAL[i]`) per
# docs/conventions.md, or go through UIChrome.control_color().
const CTRL_STRATEGIC := [C_ACCENT, C_WARN, C_DANGER]
const CTRL_TACTICAL  := [C_FRIENDLY_BLIP, C_WARN, C_ENEMY_BLIP]

# Map fills (WarMapDisplay only; no conflict, listed for completeness).
const HEX_FILL_FRIENDLY  := Color(0.04, 0.06, 0.10)
const HEX_FILL_CONTESTED := Color(0.10, 0.10, 0.04)
const HEX_FILL_ENEMY     := Color(0.23, 0.06, 0.06)
const HEX_FILL_HQ        := Color(0.22, 0.92, 0.48, 0.10)


# ===========================================================================
# 4. Minimap rect (TacticalView MM_* block). Layout, not colour, but the
#    Phase 3 plan parks it here so the HUD module and TacticalView read one
#    source once the minimap draw is peeled off (Phase 4 step 11).
# ===========================================================================

const MM_X := 1110.0
const MM_Y :=  590.0
const MM_W :=  162.0
const MM_H :=  122.0
