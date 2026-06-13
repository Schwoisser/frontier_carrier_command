extends Node

# ---------------------------------------------------------------------------
# Scene paths
# ---------------------------------------------------------------------------
# Persistent-tactical-hub flow: only MENU and TACTICAL are real scene swaps.
# Loadout / shop / drydock / debrief are in-tactical overlays on a CanvasLayer
# hosted by TacticalView, not go_to() states. (The old BASE / BRIEFING / JUMP
# scene-chain screens were removed in the dead-flow cleanup.)
const SCENE_MENU     := "res://scenes/MainMenu.tscn"
const SCENE_TACTICAL := "res://scenes/TacticalView.tscn"
# Multiplayer pre-match lobby (Agent #1). Reached via go_to(State.LOBBY) from
# MainMenu's MULTIPLAYER entry. The match itself loads SCENE_TACTICAL.
const SCENE_LOBBY    := "res://scenes/LobbyScreen.tscn"
# Single-player multi-commander match setup (campaign / skirmish). Picks map size,
# seed, and per-side bot counts, then boots straight into SCENE_TACTICAL.
const SCENE_MATCH_SETUP := "res://scenes/MatchSetup.tscn"

# Fade durations
const FADE_OUT := 0.12
const FADE_IN  := 0.18

var _current_screen: Node = null

# Full-screen black fade overlay
var _fade_layer: CanvasLayer = null
var _fade_rect:  ColorRect   = null


func _ready() -> void:
	GameManager.state = GameManager.State.MENU

	# Build fade overlay (sits above all game content)
	_fade_layer = CanvasLayer.new()
	_fade_layer.layer = 100
	add_child(_fade_layer)

	_fade_rect = ColorRect.new()
	_fade_rect.color = Color(0.0, 0.0, 0.0, 0.0)
	_fade_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_fade_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fade_layer.add_child(_fade_rect)

	_load_screen(SCENE_MENU)


# Call this whenever the game state changes to swap the visible screen.
func go_to(new_state: GameManager.State) -> void:
	GameManager.state = new_state
	var tw := create_tween()
	tw.tween_property(_fade_rect, "color:a", 1.0, FADE_OUT)
	tw.tween_callback(_finish_go_to.bind(new_state))
	tw.tween_property(_fade_rect, "color:a", 0.0, FADE_IN)


func _finish_go_to(new_state: GameManager.State) -> void:
	match new_state:
		GameManager.State.MENU:        _load_screen(SCENE_MENU)
		GameManager.State.TACTICAL:    _load_screen(SCENE_TACTICAL)
		GameManager.State.LOBBY:       _load_screen(SCENE_LOBBY)
		GameManager.State.MATCH_SETUP: _load_screen(SCENE_MATCH_SETUP)


func _load_screen(path: String) -> void:
	if _current_screen:
		_current_screen.queue_free()
		_current_screen = null

	var packed: PackedScene = load(path)
	if packed == null:
		push_error("[Main] Could not load scene: " + path)
		return

	_current_screen = packed.instantiate()
	add_child(_current_screen)
