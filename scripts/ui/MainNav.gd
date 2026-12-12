extends RefCounted

# Null-guarded access to the `Main` scene root, shared by the three standalone
# screens that drive scene swaps (MainMenu, MatchSetup, LobbyScreen).
# Reference it with:
#   const MainNav = preload("res://scripts/ui/MainNav.gd")
#
# `Main` is the main-scene ROOT, not an autoload, so there is no global name to
# swap in (see docs/conventions.md § Autoload access — that rule's fix does not
# apply here). The only handle is the absolute path "/root/Main", and the bare
# `get_node()` form throws
#   Can't use get_node() with absolute paths from outside the active scene tree
# the moment the caller is detached — teardown, or a headless run that never
# mounts Main at all. `get_node_or_null()` returns null instead of throwing in
# exactly that case, which is the shape `NetManager` used before match boot and
# scene navigation were split apart.

# Swap the main scene to `state`. Returns false (and does nothing) when there is
# no live `Main` — a caller that needs to know can branch on it.
static func go_to(from: Node, state: int) -> bool:
	if from == null:
		return false
	var main: Node = from.get_node_or_null("/root/Main")
	if main == null:
		return false
	main.go_to(state)
	return true
