extends RefCounted

# Per-view selection, pointer state and hit regions shared by input and drawing.
# Gameplay changes only when input submits a command.

var drag_active       := false
var drag_screen_start := Vector2.ZERO
var drag_cam_start    := Vector2.ZERO
var minimap_dragging  := false
var held_keys: Dictionary = {}

var selected_id     := -1      # selected wing id

# HUD order-button rects (set during _draw)
var order_btn_rects: Array = []   # Array[Rect2], indexed by WingOrder
var order_btn_hover := -1

var btn_jump   := Rect2()
var jump_hover := false

# Arming a jump is local. The next click supplies a destination for CARRIER_JUMP.
var btn_insysjump := Rect2()
var insysjump_hover := false
var insysjump_armed: bool = false

var btn_strategic := Rect2()
var strategic_hover := false

var btn_shop    := Rect2()
var shop_hover  := false
var btn_drydock := Rect2()
var drydock_hover := false

var btn_resupply     := Rect2()
var resupply_hover   := false

# Inspected enemy (right-click info tooltip)
var inspect_id := -1

# §16 Order rosette — opened by right-clicking on a selected friendly wing
var rosette_open    := false
var rosette_center  := Vector2.ZERO   # screen-space anchor
var rosette_wing_id := -1
var rosette_hover   := -1             # slice index, or -1 for none
var rosette_cursor  := Vector2.ZERO   # last cursor position (screen)

# Hangar panel — docked wing rows and launch button for selected docked wing
var hangar_row_rects: Dictionary = {}   # unit_id → Rect2
var hangar_hover_id:  int        = -1
var btn_launch_wing   := Rect2()
var launch_wing_hover := false
