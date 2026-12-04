extends RefCounted

# Faction briefs for the screens where a faction is chosen (MainMenu,
# MatchSetup, LobbyScreen): name, tag, blurb, strengths and weaknesses, read
# from the registry (scripts/data/Factions.gd). Text only — each screen lays it
# out its own way. Reference with
# `const FactionBrief = preload("res://scripts/ui/FactionBrief.gd")`.

const Factions = preload("res://scripts/data/Factions.gd")

const RANDOM_NAME := "RANDOM"
const RANDOM_BLURB := "One of the other three factions, drawn from the campaign seed. Never your own."
# The one-line note under the lobby's host setting NetManager.ai_side_faction.
const AI_SIDE_NOTE := "Used for a side with no human player."
const STRENGTH_MARK := "+ "
const WEAKNESS_MARK := "− "
const CANDIDATE_MARK := "? "


# "FEDERATION  [FED]" — the picker / heading label of a faction.
static func title(id: int) -> String:
	return "%s  [%s]" % [Factions.display_name(id).to_upper(), Factions.tag(id)]


# The label of a picker value that may be Factions.RANDOM: "RANDOM", else the
# faction's title.
static func choice_title(choice: int) -> String:
	return title(choice) if Factions.is_valid(choice) else RANDOM_NAME


# The short form of the same value for a status line: "RANDOM", else the tag.
static func choice_tag(choice: int) -> String:
	return Factions.tag(choice) if Factions.is_valid(choice) else RANDOM_NAME


# The factions a RANDOM enemy can turn out to be: all but `exclude`.
static func random_pool(exclude: int) -> Array[int]:
	var pool: Array[int] = []
	for id: int in Factions.COUNT:
		if id != exclude:
			pool.append(id)
	return pool


# Name, blurb, strengths and weaknesses of a faction as one text block.
static func text(id: int) -> String:
	var d: Dictionary = Factions.def(id)
	var lines: PackedStringArray = [title(id), String(d["blurb"]), "STRENGTHS"]
	for s: String in (d["strengths"] as Array):
		lines.append("  " + STRENGTH_MARK + s)
	lines.append("WEAKNESSES")
	for w: String in (d["weaknesses"] as Array):
		lines.append("  " + WEAKNESS_MARK + w)
	return "\n".join(lines)


# The block shown while an enemy picker sits on RANDOM. It names the pool, not
# the result: the pick is only made from the seed when the campaign starts.
static func random_text(exclude: int) -> String:
	var lines: PackedStringArray = [RANDOM_NAME, RANDOM_BLURB, "CANDIDATES"]
	for id: int in random_pool(exclude):
		lines.append("  " + CANDIDATE_MARK + title(id))
	return "\n".join(lines)
