extends TileMapLayer
class_name Board

@export var camera: Camera2D
@onready var capture_feed: VBoxContainer = $"../TurnLayer/CaptureFeed/MarginContainer/FeedContent/FeedEntries"
@onready var capture_feed_panel: PanelContainer = $"../TurnLayer/CaptureFeed"
@onready var turn_label: RichTextLabel = $"../TurnLayer/StatMargin/StatContainer/TurnLabel"
@onready var core_label: RichTextLabel = $"../TurnLayer/StatMargin/StatContainer/CoreLabel"
@onready var win_label: Label = $"../TurnLayer/WinLabel"
@onready var your_turn_label: Label = $"../TurnLayer/YourTurnLabel"
@onready var turn_menu = $"../TurnLayer/PlayerSwitchOverlay"
@onready var selection_panel= $"../TurnLayer/SelectionPanel"
@onready var settings_cover= $"../TurnLayer/SettingsCover"
@onready var stat_container: VBoxContainer = $"../TurnLayer/StatMargin/StatContainer"
@export var capture_texture: Texture2D

const CAPTURE_FEED_TEXTURE: Texture2D = preload("res://sprites/capturefeed.png")

var Tiles = preload("res://board/tiles.gd")
const GameColors = preload("res://utils/colors.gd")

const MAP_SCENES: Dictionary = {
	"classic": preload("res://maps/classic.tscn"),
	"bridge": preload("res://maps/bridge.tscn"),
	"tri": preload("res://maps/tri.tscn"),
}

var map_id: String = "classic"
var map_spawn_cells: Array[Vector2i] = []
var wall_cells: Dictionary = {}
var map_walls: TileMapLayer

var board_center = Vector2i(10, 10)
var board_size = 10
var board_tiles: Array[Vector2i] = []
var board_tile_lookup: Dictionary = {}

var board_effects: Node2D
var map_border: Node2D

var turn = 1
var current_player: int = 1

var play_vs_cpu: bool = false
var online_game := false
var online_disconnected: bool = false
var local_player := 1
var match_winner = 0

var game_setup_complete := false
var cpu_turn_in_progress := false
var _cpu_feedback_active: bool = false
var _cpu_feedback_timer: float = 0.0
var _cpu_feedback_dots: int = 1

var player_fills: Array[TileMapLayer] = []
var player_powered_fills: Array[TileMapLayer] = []
var player_outlines: Array[TileMapLayer] = []
var player_selected_outlines: Array[TileMapLayer] = []
var player_move_fills: Array[TileMapLayer] = []
var core_attacker_highlights: TileMapLayer

var enemy_promotion_label: Label
var enemy_promotion_timer: Timer

@export var white_fill_source_id: int
@export var white_outline_source_id: int

@export var tutorial_mode: bool = false

signal tutorial_piece_selected(piece: Piece)
signal tutorial_piece_moved(piece: Piece)
signal tutorial_turn_completed
var tutorial_revive_active := false
var tutorial_tap_filter: Callable


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	self.z_index = 0

	if tutorial_mode:
		# Preserve the tutorial's original layout.
		board_tiles = get_hexagon_tiles(board_center, board_size)
		for cell in board_tiles:
			set_cell(cell, Tiles.BLACK, Vector2i.ZERO)
	else:
		if not load_map_layout():
			return

	board_tile_lookup.clear()
	for cell in board_tiles:
		board_tile_lookup[cell] = true

	board_effects = preload("res://board/board_effects.gd").new()
	board_effects.board = self
	board_effects.name = "BoardEffects"
	add_child(board_effects)
	board_effects.z_index = 2

	map_border = preload("res://map_border.gd").new()
	map_border.board = self
	map_border.z_index = 3
	add_child(map_border)
	map_border.rebuild()

	call_deferred("spawn_all_pieces")

	get_viewport().size_changed.connect(_on_mobile_viewport_resized)

	create_player_highlight_layers(2)
	core_attacker_highlights = create_highlight_layer(
		"CoreAttackerHighlights",
		Color.WHITE
	)
	core_attacker_highlights.z_index = 3
	move_child(board_effects, get_child_count() - 1)
	instantiate_turn_menu()
	instantiate_core_menu()
	create_capture_hud()

	intialize_drawn_sprite_nodes()
	update_mobile_scale()


	capture_feed_panel.hide()

	play_vs_cpu = get_tree().root.get_meta("play_vs_cpu", false)

	online_game = get_tree().root.get_meta("online_game", false)
	local_player = int(get_tree().root.get_meta("local_player", 1))

	if tutorial_mode:
		play_vs_cpu = false
		online_game = false

	if online_game:
		NetworkManager.game_message_received.connect(_on_network_game_message)
		NetworkManager.recovery_status.connect(_on_recovery_status)
		NetworkManager.opponent_disconnected.connect(_on_opponent_disconnected)
		NetworkManager.connection_closed.connect(_on_connection_closed)
		NetworkManager.network_error.connect(_on_online_network_error)
	elif play_vs_cpu:
		intialize_cpu_player(2)

	_refresh_promotion_marker()

func _on_mobile_viewport_resized() -> void:
	update_mobile_scale()
	

var is_mobile: bool = false
var ui_scale: float = 1.0


func mobile_text_scale() -> float:
	return UITextScale.current_factor(get_viewport())

func update_mobile_scale():
	is_mobile = (
		OS.has_feature("android") \
		or OS.has_feature("ios") \
		or OS.has_feature("web_android") \
		or OS.has_feature("web_ios")
	)

	var pause_button := get_node("../TurnLayer/MarginContainer/VBoxContainer/Pause") as Button
	var scale_pause = false
	var viewport_size = get_viewport().get_visible_rect().size
	if is_mobile and (viewport_size.y > viewport_size.x):
		scale_pause = true
	var pause_side := 80.0 * (2.0 if scale_pause else 0.8)
	pause_button.expand_icon = true
	pause_button.custom_minimum_size = Vector2(pause_side, pause_side)
	pause_button.add_theme_constant_override("icon_max_width", roundi(pause_side - 16.0))
	pause_button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	
	if is_mobile:
		scale_text_tree(get_tree().current_scene, mobile_text_scale())
		resize_selection_image_to_text()
		selection_panel.pivot_offset = selection_panel.size
	else:
		selection_panel.pivot_offset = selection_panel.size
		resize_selection_image_to_text()

	ui_scale = 2.0 if (
		OS.has_feature("web_android")
		or OS.has_feature("web_ios")
	) else 1.0
	
	


func resize_selection_image_to_text() -> void:
	var margin := selection_panel.get_child(0) as MarginContainer
	var root := margin.get_child(0) as VBoxContainer
	var row := root.get_child(0) as HBoxContainer
	var text_column := row.get_node("VBoxContainer") as VBoxContainer
	var image_panel := row.get_node("PanelContainer") as PanelContainer
	var image_magin := image_panel.get_child(0) as MarginContainer
	var image_rect := image_magin.get_child(0) as TextureRect

	await get_tree().process_frame

	var side := maxf(text_column.size.y, 120.0)
	image_rect.custom_minimum_size = Vector2(side*2/3, side*2/3)

func scale_text_tree(node: Node, factor: float) -> void:
	UITextScale.apply(node, factor)

func load_map_layout() -> bool:
	var root := get_tree().root

	map_id = str(root.get_meta("selected_map", "classic"))

	if not bool(root.get_meta("online_game", false)):
		if not OfflineSave.pending_resume.is_empty():
			map_id = str(
				OfflineSave.pending_resume.get("map_id", "classic")
			)

	if not MAP_SCENES.has(map_id):
		push_error("Unknown map: %s" % map_id)
		return false

	var scene: PackedScene = MAP_SCENES[map_id]
	var layout := scene.instantiate() as PlayableMap

	if layout == null:
		push_error("Map root needs the PlayableMap script.")
		return false

	# The map scene is an authoring template.
	# Board renders its ground using the existing game logic.
	layout.hide()
	add_child(layout)

	var cells := layout.ground.get_used_cells()
	var spawn_cells := layout.get_spawn_cells()
	var center_cell := layout.get_center_cell()

	var valid := (
		not cells.is_empty()
		and spawn_cells.size() >= 2
		and spawn_cells.size() <= 6
	)

	for cell in spawn_cells:
		if not cells.has(cell) or spawn_cells.count(cell) != 1:
			valid = false

	if not valid:
		push_error("Map needs ground and two to six distinct spawns on ground.")
		layout.free()
		return false

	board_center = center_cell
	board_tiles.assign(cells)
	map_spawn_cells.assign(spawn_cells)

	clear()

	for cell in board_tiles:
		set_cell(
			cell,
			layout.ground.get_cell_source_id(cell),
			layout.ground.get_cell_atlas_coords(cell),
			layout.ground.get_cell_alternative_tile(cell)
		)

	wall_cells.clear()
	if is_instance_valid(map_walls):
		map_walls.free()
	map_walls = layout.walls
	layout.remove_child(map_walls)
	add_child(map_walls)
	map_walls.show()
	map_walls.z_index = 4
	for cell in map_walls.get_used_cells():
		wall_cells[cell] = true

	layout.free()
	return true


func can_see_cell(origin: Vector2i, target: Vector2i) -> bool:
	if not cell_in_board(target):
		return false
	for cell in hex_line(origin, target):
		if cell == origin:
			continue
		# Reveal the wall itself, but hide cells behind it.
		if cell == target:
			return true
		if wall_cells.has(cell):
			return false
	return true


func intialize_drawn_sprite_nodes():
	rotate_sprites = Node2D.new()
	rotate_sprites.z_index = 6
	add_child(rotate_sprites)

	capture_sprites = Node2D.new()
	capture_sprites.z_index = 6
	add_child(capture_sprites)

func draw_player_vision(cell: Vector2i, player_id: int) -> void:
	if not cell_in_board(cell):
		return

	var i := player_id - 1

	player_fills[i].set_cell(
		cell, white_fill_source_id, Vector2i.ZERO
	)
	player_outlines[i].set_cell(
		cell, white_outline_source_id, Vector2i.ZERO
	)


func draw_selected_vision(cell: Vector2i, player_id: int) -> void:
	if not cell_in_board(cell):
		return

	player_selected_outlines[player_id - 1].set_cell(
		cell, white_outline_source_id, Vector2i.ZERO
	)


func draw_potential_move(cell: Vector2i, player_id: int) -> void:
	if not cell_in_board(cell):
		return

	player_move_fills[player_id - 1].set_cell(
		cell, white_fill_source_id, Vector2i.ZERO
	)
	draw_selected_vision(cell, player_id)

func instantiate_turn_menu():
	# Apply the styling wrapper dynamically without changing the original variable
	turn_label.bbcode_enabled = true
	turn_label.autowrap_mode = TextServer.AUTOWRAP_WORD
	turn_label.fit_content = true

	var color_hex := GameColors.powered_color(current_player).to_html(false)
	turn_label.text = (
		"[outline_size=10][outline_color=black][b]"
		+ "[color=#%s]Player %d's Turn[/color][/b]"
		% [color_hex, current_player]
	)

	turn_menu.hide()

var cpu_player: CPUPlayer

func intialize_cpu_player(player_number: int):
	if player_number == 1:
		print("CPU Player 1")
	elif player_number == 2:
		print("CPU Player 2")
	cpu_player = CPUPlayer.new()
	cpu_player.player_number = 2
	cpu_player.difficulty = int(get_tree().root.get_meta("cpu_difficulty", 3))
	add_child(cpu_player)
	cpu_player.setup(self)

func resize_text_overlay():
	update_turn_text()
	update_core_text()


func instantiate_core_menu():
	# Apply the styling wrapper dynamically without changing the original variable
	core_label.bbcode_enabled = true
	core_label.autowrap_mode = TextServer.AUTOWRAP_WORD
	core_label.fit_content = true
	core_label.size = Vector2(400, 100)


	var raw_message = "Core Seen By 6 Pieces"
	core_label.text = "[outline_size=10][outline_color=black][b][color=white]%s[/color][/b]" % raw_message

	# core_menu.hide()

func clear_player_highlights() -> void:
	for layers in [
		player_selected_outlines,
		player_move_fills
	]:
		for layer in layers:
			layer.clear()

func redraw_selected_highlights() -> void:
	for layer in player_selected_outlines:
		layer.clear()

	for layer in player_move_fills:
		layer.clear()

	for piece in pieces_container.get_children():
		if piece is Piece and piece.selected:
			for cell in piece.cur_vision:
				draw_selected_vision(cell, piece.owned_player)

			for cell in piece.cur_moves:
				draw_potential_move(cell, piece.owned_player)


func create_player_highlight_layers(player_count: int) -> void:
	for layers in [
		player_fills,
		player_powered_fills,
		player_outlines,
		player_move_fills,
		player_selected_outlines
	]:
		for layer in layers:
			remove_child(layer)
			layer.queue_free()
		layers.clear()

	for i in range(player_count):
		var player_id := i + 1
		var dark := GameColors.player_color(player_id).darkened(0.7)
		var light := GameColors.powered_color(player_id)
		var powered_vision_color := dark.lerp(light, 0.1)

		player_fills.append(
			create_highlight_layer("VisionFill%d" % player_id, dark)
		)

		player_powered_fills.append(
			create_highlight_layer(
				"PoweredVisionFill%d" % player_id,
				powered_vision_color
			)
		)

		player_outlines.append(
			create_highlight_layer("VisionOutline%d" % player_id, dark)
		)

		player_move_fills.append(
			create_highlight_layer("MoveFill%d" % player_id, light)
		)

		player_selected_outlines.append(
			create_highlight_layer("SelectedOutline%d" % player_id, light)
		)



func create_highlight_layer(
	layer_name: String,
	color: Color
) -> TileMapLayer:
	var layer := TileMapLayer.new()
	layer.name = layer_name
	layer.tile_set = tile_set
	layer.z_index = 1
	layer.modulate = color
	add_child(layer)
	return layer

func refresh_powered_vision() -> void:
	var viewer := get_viewer_player()
	var own_index := viewer - 1
	var desired_powered: Dictionary = {}

	for piece in player_pieces[own_index]:
		if not piece.powered:
			continue

		for cell in piece.cur_vision:
			if cell_in_board(cell):
				desired_powered[cell] = true

	for i in range(player_powered_fills.size()):
		var cells: Dictionary = (
			desired_powered if i == own_index else {}
		)

		_sync_vision_layer(
			player_powered_fills[i],
			cells,
			white_fill_source_id
		)


func update_turn_text() -> void:
	_refresh_turn_label()
	update_mobile_scale()
	update_selection_panel_colors()


func _cpu_is_thinking() -> bool:
	return (
		match_winner == 0
		and not online_game
		and is_instance_valid(cpu_player)
		and current_player == cpu_player.player_number
		and cpu_player.is_thinking()
	)


func _refresh_turn_label() -> void:
	var color_hex := GameColors.powered_color(current_player).to_html(false)
	var message := "Player %d's Turn" % current_player

	if match_winner != 0:
		message = "Game Over"
	elif _cpu_is_thinking():
		message = "CPU thinking" + ".".repeat(_cpu_feedback_dots)

	turn_label.text = (
		"[outline_size=10][outline_color=black][b]"
		+ "[color=#%s]%s[/color][/b]" % [color_hex, message]
	)


func _update_cpu_feedback(delta: float) -> void:
	var thinking: bool = _cpu_is_thinking()

	if thinking != _cpu_feedback_active:
		_cpu_feedback_active = thinking
		_cpu_feedback_timer = 0.0
		_cpu_feedback_dots = 1
		_refresh_turn_label()

	if not thinking:
		return

	_cpu_feedback_timer += delta

	if _cpu_feedback_timer >= 0.4:
		_cpu_feedback_timer = fmod(_cpu_feedback_timer, 0.4)
		_cpu_feedback_dots = (_cpu_feedback_dots % 3) + 1
		_refresh_turn_label()

func display_turn_message():
	var text_timer := Timer.new()
	text_timer.wait_time = 1.0
	text_timer.one_shot = true
	text_timer.timeout.connect(_on_turn_message_timer_timeout)
	your_turn_label.text = "Your Turn"
	# your_turn_label.modulate = Color.RED
	add_child(text_timer)
	your_turn_label.visible = true
	text_timer.start()

func _on_turn_message_timer_timeout():
	your_turn_label.text = ""
	your_turn_label.visible = false

func display_winner(winner):
	if match_winner != 0:
		return

	match_winner = winner

	if online_game:
		NetworkManager.dismiss_online_save()
	if not tutorial_mode:
		var side := int(winner) - 1
		var speed_bonus := 0
		if speed_bonus_available:
			speed_bonus = maxi(
				0,
				MAX_SPEED_BONUS - player_scoring_moves[side] * SPEED_PENALTY_PER_MOVE
			)
		player_scores[side] += WIN_POINTS + speed_bonus
		_refresh_score_text()
	_refresh_turn_label()
	if not online_game and not tutorial_mode:
		OfflineSave.clear_match()
	win_label.text = "Player %d WINS!" % winner
	win_label.modulate = GameColors.powered_color(winner)
	win_label.visible = true

func update_selection_panel(selectedPiece: Piece):
	var margin_container = selection_panel.get_child(0) as MarginContainer
	var v_box_root = margin_container.get_child(0) as VBoxContainer
	var h_box = v_box_root.get_child(0) as HBoxContainer
	for child in h_box.get_children():
		if child is PanelContainer:
			var tr = child.get_child(0).get_child(0) as TextureRect
			tr.texture = selectedPiece.sprite.texture
			tr.self_modulate = selectedPiece.sprite.modulate

			# Share the material so the shimmer stays synchronized.
			tr.material = selectedPiece.sprite.material

			tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		if child is VBoxContainer:
			for label in child.get_children():
				if(label is Label):
					match label.name:
						"PieceName":
							label.text = selectedPiece.getTypeString()
						"Description":
							label.text = selectedPiece.getTypedDescription()
						"MoveRange":
							label.text = "MoveRange: " + str(selectedPiece.move_range)
						"VisionRange":
							label.text = "VisionRange: " + str(selectedPiece.vision_range)
	update_selection_panel_colors(selectedPiece.owned_player)
			
func update_selection_panel_colors(player_id: int = -1) -> void:
	if player_id < 1:
		player_id = get_viewer_player()

	var tint: Color = GameColors.player_color(player_id)
	var text_color: Color = tint.lerp(Color.WHITE, 0.55)

	var existing: StyleBox = selection_panel.get_theme_stylebox("panel")
	var panel_style: StyleBoxFlat

	if existing is StyleBoxFlat:
		panel_style = existing.duplicate() as StyleBoxFlat
	else:
		panel_style = StyleBoxFlat.new()
		panel_style.set_corner_radius_all(8)

	panel_style.bg_color = Color(tint.darkened(0.6), 0.75)
	panel_style.border_color = Color(tint, 0.8)
	panel_style.set_border_width_all(2)

	selection_panel.add_theme_stylebox_override(
		"panel", panel_style
	)

	for node in selection_panel.find_children("*", "Label", true, false):
		var label := node as Label
		label.add_theme_color_override("font_color", text_color)


func determine_winner() -> int:
	var winner = 0
	var cores: Array[CorePiece] = []
	for piece_list in player_pieces:
		for p in piece_list:
			if(p is CorePiece):
				cores.append(p as CorePiece)
		
	if(cores.size() == 1):
		return cores[0].owned_player
	
	var loser = 0
	for core in cores:
		if(core.power_count == 0):
			loser = core.owned_player
	if loser == 0:
		return 0

	winner = 2 if loser == 1 else 1
	
	return winner

func update_core_text(numberCanSeeCore: int = -1) -> void:
	if numberCanSeeCore >= 0:
		displayed_core_count = numberCanSeeCore

	_refresh_score_text()
	update_mobile_scale()


func _refresh_score_text() -> void:
	var message := "Core Seen By %d Pieces" % displayed_core_count

	if not tutorial_mode:
		var viewer := get_viewer_player()
		message += "\nScore: %d" % player_scores[viewer - 1]

	core_label.text = (
		"[outline_size=10][outline_color=black][b][color=white]%s"
		+ "[/color][/b][/outline_color][/outline_size]"
	) % message


# Called every frame. 'delta' is the elapsed time since the previous frame.
var timer := 0.0
var interval := 0.25 #seconds

var _last_frame_us: int = 0

func _process(delta: float) -> void:
	var now_us := Time.get_ticks_usec()

	if _last_frame_us > 0:
		var frame_ms := float(now_us - _last_frame_us) / 1000.0

		if frame_ms > 50.0:
			print(
				"FRAME SPIKE | ms=", snappedf(frame_ms, 0.1),
				" | thinking=", _cpu_is_thinking(),
				" | player=", current_player
			)

	_last_frame_us = now_us
	timer += delta
	if timer >= interval:
		timer = 0.0

	_refresh_revive_action_icon()
	_update_cpu_feedback(delta)
		# animate_board()

@onready var pieces_container = $Pieces
@export var piece_scene: PackedScene
@export var core_piece_scene: PackedScene
@export var eye_piece_scene: PackedScene
@export var tower_piece_scene: PackedScene
@export var hop_piece_scene: PackedScene
@export var triangle_odd_piece_scene: PackedScene
@export var triangle_even_piece_scene: PackedScene

@onready var player_pieces = [[],[]]
var player_last_moves: Array[Piece] = []
var last_capture_capturer_ids: Array[int] = [-1, -1]
var player_vision_tiles: Array[Array] = [[],[]]

var player_captures: Array[Array] = [[], []]
var capture_rows: Array[HFlowContainer] = []

func spawn_all_pieces():
	clear_all_power_lines()

	if not online_game and not tutorial_mode:
		if not OfflineSave.pending_resume.is_empty():
			var saved: Dictionary = OfflineSave.pending_resume
			OfflineSave.pending_resume = {}

			if not restore_offline_checkpoint(saved):
				push_error("The saved match could not be restored.")
				get_tree().change_scene_to_file("res://main_menu.tscn")
			return

	var locations := get_possible_spawn_locations()
	var spawn_count := locations.size()

	if spawn_count < 2 and spawn_count > 6:
		push_error("Unsupported spawn count.")
		return

	var num1: int
	var num2: int

	if tutorial_mode:
		num1 = 0
		num2 = 3
	elif online_game:
		num1 = int(get_tree().root.get_meta("online_spawn1", 0))
		num2 = int(get_tree().root.get_meta("online_spawn2", 1))
	else:
		num1 = randi_range(0, spawn_count - 1)

		if spawn_count == 6:
			# Preserve the existing non-neighboring spawn rule.
			num2 = (num1 + randi_range(2, 4)) % spawn_count
		else:
			# Choose any different spawn on maps with 2–5 positions.
			num2 = (
				num1 + randi_range(1, spawn_count - 1)
			) % spawn_count
	if (
		num1 < 0 or num1 >= spawn_count
		or num2 < 0 or num2 >= spawn_count
		or num1 == num2
	):
		push_error("Invalid player spawn indices for this map.")
		return

	spawn_player_location(locations[num1], 1)
	spawn_player_location(locations[num2], 2)

	update_all_piece_vision()
	move_camera_to_core()
	game_setup_complete = true

	if not tutorial_mode:
		score_discoveries()

	if online_game:
		if not _restore_online_actions():
			_end_disconnected_match("Saved moves do not match this version of the board.")
			return
		update_turn_text()
		_on_recovery_status(NetworkManager.playing)
		NetworkManager.board_loaded()
	update_core_power()
	board_effects.play_setup()
	save_offline_checkpoint()
	
	if is_instance_valid(cpu_player):
		cpu_player.call_deferred("start_pondering")

func get_possible_spawn_locations() -> Array[Vector2i]:
	if not tutorial_mode:
		return map_spawn_cells.duplicate()

	var locations: Array[Vector2i] = []

	for direction in range(6):
		var line: Array[Vector2i] = get_line_from_center(
			Vector2i(10, 10), direction, 6
		)
		locations.append(line.back())

	return locations

func spawn_player_location(center: Vector2i, player: int):

	var core_piece := core_piece_scene.instantiate() as CorePiece
	core_piece.owned_player = player
	player_pieces[player - 1].append(core_piece)
	pieces_container.add_child(core_piece)
	core_piece.setup(center, self)
	update_selection_panel(core_piece)
	

	var positions = [
		Vector2i(center.x-1,center.y),
		Vector2i(center.x+1,center.y)
	]
	for pos in positions:
		var piece := eye_piece_scene.instantiate() as EyePiece
		piece.owned_player = player
		piece.z_index = 4
		player_pieces[player - 1].append(piece)
		pieces_container.add_child(piece)
		piece.setup(pos, self)

	

	var hop_piece_locations: Array[Vector2i] = []
	for i in range(6):
		hop_piece_locations.append(get_line_end_from_center(center, i, 3))
	for i in range(6):
		var hop_piece := hop_piece_scene.instantiate() as HopPiece
		hop_piece.owned_player = player
		player_pieces[player - 1].append(hop_piece)
		pieces_container.add_child(hop_piece)
		hop_piece.setup(
			hop_piece_locations[i],
			self
		)

	var tri_odd_piece_locations: Array[Vector2i] = []
	for i in range(3):
		# tri_odd_piece_locations.append(get_line_end_from_center(center, i*2, 2))
		var line = get_line_from_center(center, i*2, 2)
		tri_odd_piece_locations.append(line[2])
	for i in range(3):
		var tri_odd_piece := triangle_odd_piece_scene.instantiate() as TriangleOddPiece
		tri_odd_piece.owned_player = player
		player_pieces[player - 1].append(tri_odd_piece)
		pieces_container.add_child(tri_odd_piece)
		tri_odd_piece.setup(
			tri_odd_piece_locations[i],
			self
		)

	var tri_even_piece_locations: Array[Vector2i] = []
	for i in range(3):
		var line = get_line_from_center(center, 1 + i*2, 2)
		tri_even_piece_locations.append(line[2])
		# tri_even_piece_locations.append(get_line_end_from_center(center, 1 + i*2, 2))
	for i in range(3):
		var tri_even_piece := triangle_even_piece_scene.instantiate() as TriangleEvenPiece
		tri_even_piece.owned_player = player
		player_pieces[player - 1].append(tri_even_piece)
		pieces_container.add_child(tri_even_piece)
		tri_even_piece.setup(
			tri_even_piece_locations[i],
			self
		)

	var rotate_piece_locations: Array[Vector2i] = []
	for i in range(12):
		var line = get_line_from_center(center, 1 + i*2, 2)
		# rotate_piece_locations.append(line[line.size() - 1])
		var first_axis = get_line_from_center(center, i, 2)
		var second_axis = get_line_from_center(center, (i + 1) % 6, 2)
		

		if(first_axis != null and second_axis != null):
			var connect_line = hex_line(
				first_axis[first_axis.size()-1], 
				second_axis[second_axis.size()-1]
			)
			var potential_new_move = connect_line[(connect_line.size())/2]
			rotate_piece_locations.append(potential_new_move)

	for i in rotate_piece_locations.size():
		var rotate_piece := tower_piece_scene.instantiate() as TowerRotatePiece
		rotate_piece.owned_player = player
		
		player_pieces[player - 1].append(rotate_piece)
		pieces_container.add_child(rotate_piece)
		rotate_piece.setup(
			rotate_piece_locations[i],
			self
		)
		if(i!=(rotate_piece_locations.size()-1)):
			rotate_piece.cur_direction = (5 + i)%5
		rotate_piece.update_sprite_rotation()
		rotate_piece.draw_vision_change()


signal promotion_chosen(kind: String)
signal promotion_source_chosen(piece: Piece)

const UPGRADE_TEXTURE: Texture2D = preload("res://sprites/upgrade.png")
var promotion_sources_by_cell: Dictionary = {}

const PROMOTION_TEXTURE: Texture2D = preload("res://sprites/premotion1.png")
const PROMOTION_FIRST_TURN := 40
const PROMOTION_RESPAWN_TURNS := 10

const PROMOTION_CHOICES := {
	"EyePiece.gd": "Eye",
	"HopPiece.gd": "Flake",
	"TriangleOddPiece.gd": "Trihex",
	"TriangleEvenPiece.gd": "Trihex",
	"TowerRotatePiece.gd": "Sentry",
}

var piece_images := {
	"EyePiece.gd": preload("res://sprites/eye_piece.png"),
	"HopPiece.gd": preload("res://sprites/Hop2.6.png"),
	"TriangleOddPiece.gd": preload("res://sprites/triangle_piece.png"),
	"TriangleEvenPiece.gd": preload("res://sprites/triangle_piece.png"),
	"TowerRotatePiece.gd": preload("res://sprites/tower1.png"),
}
var piece_rotations := {
	"TriangleOddPiece.gd": -30.0,
	"TriangleEvenPiece.gd": 30.0,
	"TowerRotatePiece.gd": -30.0,
}

var promotion_turns_remaining := -1
var promotion_pending := false
var revive_icons: Dictionary[Vector2i, Sprite2D] = {}
var promotion_marker: Sprite2D
var promotion_has_been_claimed := false
var promotion_countdown_label: Label
var promotion_highlight_layer: TileMapLayer

func has_lost_an_eye(owner: int) -> bool:
	# Capture history is indexed by the player who made the capture.
	var opponent_captures: Array = player_captures[2 - owner]
	for capture: Dictionary in opponent_captures:
		if capture.get("name", "") == "Eye":
			return true
	return false

func _can_revive_now(flake: Piece) -> bool:
	if not game_setup_complete or match_winner != 0 or promotion_pending:
		return false
	if not _promotion_enabled() or use_legacy_promotions:
		return false
	if promotion_turns_remaining != 0 or not is_instance_valid(flake):
		return false
	if not flake is HopPiece or flake.owned_player != current_player:
		return false
	if not has_lost_an_eye(flake.owned_player):
		return false

	var cell := flake.get_cur_pos()
	if cell != board_center and not get_surrounding_cells(board_center).has(cell):
		return false

	var reserve: Dictionary = revive_reserves[current_player - 1]
	for kind: String in PROMOTION_CHOICES:
		if kind != "HopPiece.gd" and int(reserve.get(kind, 0)) > 0:
			return true
	return false


func _refresh_revive_action_icon() -> void:
	var eligible_cells: Array[Vector2i] = []

	if (
		game_setup_complete
		and promotion_turns_remaining == 0
		and not cpu_turn_in_progress
		and not turn_menu.visible
		and not settings_cover.visible
	):
		for flake: Piece in player_pieces[current_player - 1]:
			if not _can_revive_now(flake) or not flake.can_control_piece():
				continue

			var cell := flake.get_cur_pos()
			eligible_cells.append(cell)
			if revive_icons.has(cell):
				continue

			var icon := Sprite2D.new()
			icon.texture = UPGRADE_TEXTURE
			icon.position = map_to_local(cell)
			icon.z_index = 7
			add_child(icon)
			revive_icons[cell] = icon

			var size := UPGRADE_TEXTURE.get_size()
			_animate_board_icon(icon, 40.0 / maxf(size.x, size.y))

	for cell: Vector2i in revive_icons.keys():
		if not eligible_cells.has(cell):
			var icon := revive_icons[cell]
			revive_icons.erase(cell)
			icon.hide()
			icon.queue_free()

func _promotion_enabled() -> bool:
	return not tutorial_mode or tutorial_revive_active


func _refresh_promotion_marker() -> void:
	if not _promotion_enabled():
		return

	if promotion_marker == null:
		promotion_marker = Sprite2D.new()
		promotion_marker.name = "PromotionPickup"
		promotion_marker.texture = PROMOTION_TEXTURE
		promotion_marker.position = map_to_local(board_center)
		promotion_marker.z_index = 4		


		var texture_size := PROMOTION_TEXTURE.get_size()
		var longest_side := maxf(texture_size.x, texture_size.y)
		promotion_marker.scale = Vector2.ONE * (100.0 / longest_side)
		add_child(promotion_marker)

	_refresh_promotion_display()

	if promotion_marker.material == null:
		var icon_material := ShaderMaterial.new()
		icon_material.shader = preload("res://board/promotion_icon.gdshader")
		promotion_marker.material = icon_material

func _refresh_promotion_display() -> void:
	if promotion_countdown_label == null:
		promotion_countdown_label = Label.new()
		promotion_countdown_label.name = "PromotionCountdown"
		promotion_countdown_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		promotion_countdown_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		promotion_countdown_label.add_theme_font_override(
			"font", turn_label.get_theme_font("normal_font")
		)
		promotion_countdown_label.add_theme_font_size_override("font_size", 24)
		promotion_countdown_label.add_theme_color_override(
			"font_color", Color.WHITE
		)
		promotion_countdown_label.add_theme_color_override(
			"font_outline_color", Color.BLACK
		)
		promotion_countdown_label.add_theme_constant_override("outline_size", 6)
		stat_container.add_child(promotion_countdown_label)
		stat_container.move_child(promotion_countdown_label, 1)
		UITextScale.apply(promotion_countdown_label, mobile_text_scale())
	if promotion_highlight_layer == null:
		promotion_highlight_layer = create_highlight_layer(
			"PromotionClaimTiles", Color.WHITE
		)
		promotion_highlight_layer.z_index = 3
		var wave := ShaderMaterial.new()
		wave.shader = preload("res://board/promotion_wave.gdshader")

		var center_world := to_global(map_to_local(board_center))
		var radius := 0.0
		for neighbor in get_surrounding_cells(board_center):
			var neighbor_world := to_global(map_to_local(neighbor))
			radius = maxf(radius, center_world.distance_to(neighbor_world))

		wave.set_shader_parameter("center_world", center_world)
		wave.set_shader_parameter("wave_radius", radius * 1.65)
		promotion_highlight_layer.material = wave

	var remaining := promotion_turns_remaining
	var pickup_active := remaining == 0
	var warning_active := remaining >= 1 and remaining <= 3

	promotion_countdown_label.visible = pickup_active or warning_active
	if pickup_active:
		promotion_countdown_label.text = "%s available" % _pickup_name()
	elif warning_active:
		var unit := "move" if remaining == 1 else "moves"
		var verb := "respawns" if promotion_has_been_claimed else "spawns"
		promotion_countdown_label.text = "%s %s in %d %s" % [
			_pickup_name(), verb, remaining, unit
		]

	_refresh_promotion_tiles()

func _refresh_promotion_tiles() -> void:
	if not is_instance_valid(promotion_highlight_layer):
		return

	var active := promotion_turns_remaining == 0

	var warning := promotion_turns_remaining >= 1 and promotion_turns_remaining <= 3

	promotion_highlight_layer.clear()
	promotion_highlight_layer.visible = active or warning

	var visible_core_cells: Array[Vector2i] = []
	for side in player_pieces:
		for piece: Piece in side:
			if piece is CorePiece and piece.is_visible_in_tree():
				visible_core_cells.append(piece.get_cur_pos())
	
	var viewer := get_viewer_player()
	var enemy := 3 - viewer
	var tint := Color.WHITE

	if active and not promotion_pending:
		if use_legacy_promotions:
			promotion_countdown_label.text = "Promotion available"
		elif has_lost_an_eye(viewer):
			promotion_countdown_label.text = "Revive unlocked for you"
		elif has_lost_an_eye(enemy):
			promotion_countdown_label.text = "Revive unlocked for P%d only" % enemy
		else:
			promotion_countdown_label.text = "Revive locked until you lose an Eye"

	if not use_legacy_promotions:
		if not has_lost_an_eye(viewer) and has_lost_an_eye(enemy):
			tint = Color.WHITE.lerp(GameColors.player_color(enemy), 0.25)

	promotion_highlight_layer.self_modulate = tint

	if is_instance_valid(promotion_marker):
		promotion_marker.self_modulate = tint
		promotion_marker.visible = active and not visible_core_cells.has(board_center)

	if not active and not warning:
		return

	var cells: Array[Vector2i] = [board_center]
	if active:
		cells.append_array(get_surrounding_cells(board_center))

	for cell in cells:
		if is_walkable_cell(cell) and not visible_core_cells.has(cell):
			promotion_highlight_layer.set_cell(
				cell, white_outline_source_id, Vector2i.ZERO
			)

func _choose_promotion_source(
	owner: int,
	claim_cells: Array[Vector2i],
	is_revive: bool = false
) -> Piece:
	promotion_sources_by_cell.clear()

	for piece: Piece in player_pieces[owner - 1]:
		var cell := piece.get_cur_pos()
		if not piece is HopPiece or not claim_cells.has(cell):
			continue
		promotion_sources_by_cell[cell] = piece

	if promotion_sources_by_cell.is_empty():
		return null

	var markers := Node2D.new()
	markers.z_index = 7
	add_child(markers)

	var texture_size := UPGRADE_TEXTURE.get_size()
	var marker_scale := 40.0 / maxf(texture_size.x, texture_size.y)

	for cell: Vector2i in promotion_sources_by_cell:
		var marker := Sprite2D.new()
		marker.texture = UPGRADE_TEXTURE
		marker.position = map_to_local(cell)
		markers.add_child(marker)
		_animate_board_icon(marker, marker_scale)

	var skip_button: Button = null
	if is_revive:
		promotion_countdown_label.text = "P%d: Tap a marked Flake to revive" % owner
		skip_button = Button.new()
		skip_button.text = "Skip revive"
		stat_container.add_child(skip_button)
		skip_button.pressed.connect(func() -> void:
			promotion_sources_by_cell.clear()
			promotion_source_chosen.emit(null)
		)
	else:
		promotion_countdown_label.text = "P%d: Select a Flake to promote" % owner

	promotion_countdown_label.show()

	var selected_piece: Piece = await promotion_source_chosen
	promotion_sources_by_cell.clear()
	markers.hide()
	markers.queue_free()
	if is_instance_valid(skip_button):
		skip_button.hide()
		skip_button.queue_free()

	_refresh_promotion_display()
	return selected_piece

func _resolve_promotion(moved_piece: Piece) -> Piece:
	var spawned_this_move := promotion_turns_remaining == 1

	if promotion_turns_remaining > 0:
		promotion_turns_remaining -= 1
		_refresh_promotion_marker()
		if promotion_turns_remaining > 0:
			return moved_piece

	var claim_cells := get_surrounding_cells(board_center)
	claim_cells.append(board_center)

	var moving_side := moved_piece.owned_player
	var claimants: Array[Piece] = []

	if spawned_this_move:
		for side: int in [moving_side, 3 - moving_side]:
			if side == moving_side and moved_piece is HopPiece:
				if moved_piece.get_cur_pos() in claim_cells:
					claimants.append(moved_piece)
					continue

			for piece: Piece in player_pieces[side - 1]:
				if piece is HopPiece and piece.get_cur_pos() in claim_cells:
					claimants.append(piece)
					break
	elif moved_piece is HopPiece and moved_piece.get_cur_pos() in claim_cells:
		claimants.append(moved_piece)

	if claimants.is_empty():
		return moved_piece

	# if not use_legacy_promotions:
	# 	return await _resolve_revives(claimants, claim_cells, moved_piece)

	promotion_pending = true
	promotion_has_been_claimed = true
	promotion_turns_remaining = PROMOTION_RESPAWN_TURNS
	_refresh_promotion_marker()

	var result_piece := moved_piece
	for original_claimant: Piece in claimants:
		var claimant := original_claimant
		var owner := claimant.owned_player
		var cpu_claimed := (
			is_instance_valid(cpu_player)
			and owner == cpu_player.player_number
		)

		var new_kind := "EyePiece.gd"
		if not cpu_claimed:
			var selected_flake := await _choose_promotion_source(owner, claim_cells)
			if not is_instance_valid(selected_flake):
				continue

			claimant = selected_flake
			new_kind = await _choose_promotion("HopPiece.gd", owner)

		var claimant_moved := claimant == moved_piece

		var old_id := claimant.get_instance_id()
		var was_cpu_last_move := cpu_claimed and cpu_player.last_moved_piece == claimant
		var replacement := _replace_promoted_piece(claimant, new_kind)

		if cpu_claimed:
			if was_cpu_last_move:
				cpu_player.last_moved_piece = replacement
			for record: Dictionary in cpu_player.recent_moves:
				if int(record.get("id", -1)) == old_id:
					record["id"] = replacement.get_instance_id()

		if claimant_moved:
			result_piece = replacement

	promotion_pending = false
	return result_piece

func _choose_promotion(
	current_kind: String,
	_owner: int,
	allowed_kinds: Array[String] = []
) -> String:
	var available_kinds: Array[String] = []
	for kind: String in PROMOTION_CHOICES:
		if kind != current_kind and (allowed_kinds.is_empty() or kind in allowed_kinds):
			available_kinds.append(kind)

	var picker_scale := mobile_text_scale()
	if is_mobile:
		var choice_count := available_kinds.size()
		var base_height := 32.0 + 72.0 * choice_count + 8.0 * maxi(0, choice_count - 1)
		var viewport_size := get_viewport().get_visible_rect().size
		var width_fit := (viewport_size.x - 32.0) / 240.0
		var height_fit := (viewport_size.y - 64.0) / base_height
		picker_scale = minf(picker_scale, minf(width_fit, height_fit))

	var icon_side := 48.0 * picker_scale
	var picker := Window.new()
	picker.title = "Revive a piece"
	picker.transient = true
	picker.exclusive = true
	picker.unresizable = true
	add_child(picker)

	var panel := PanelContainer.new()

	panel.add_theme_stylebox_override(
		"panel",
		StyleBoxEmpty.new()
	)

	picker.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var margin := MarginContainer.new()
	for side in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, roundi(16.0 * picker_scale))
	panel.add_child(margin)

	var choices := VBoxContainer.new()
	choices.add_theme_constant_override("separation", roundi(8.0 * picker_scale))
	margin.add_child(choices)

	for kind in available_kinds:
		var button := Button.new()
		button.tooltip_text = PROMOTION_CHOICES[kind]
		button.custom_minimum_size.y = 72.0 * picker_scale
		button.pressed.connect(promotion_chosen.emit.bind(kind))
		choices.add_child(button)

		var center := CenterContainer.new()
		center.mouse_filter = Control.MOUSE_FILTER_IGNORE
		button.add_child(center)
		center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

		var icon_frame := Control.new()
		icon_frame.custom_minimum_size = Vector2.ONE * icon_side
		icon_frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
		center.add_child(icon_frame)

		var icon := TextureRect.new()
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		icon.texture = piece_images[kind]
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon_frame.add_child(icon)
		icon.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		icon.pivot_offset = Vector2.ONE *( icon_side * 0.5)
		icon.rotation_degrees = piece_rotations.get(kind, 0.0)

	var picker_size := Vector2i(
		panel.get_combined_minimum_size().ceil()
	)

	var title_font := picker.get_theme_font("title_font", "Window")
	var title_size := picker.get_theme_font_size("title_font_size", "Window")

	var title_width := title_font.get_string_size(
		picker.title,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		title_size
	).x

	picker_size.x = maxi(
		picker_size.x,
		ceili(title_width + 120.0)
	)

	picker_size.x = maxi(
		picker_size.x,
		roundi(340 * picker_scale)
	)

	picker.popup_centered(picker_size)
	(choices.get_child(0) as Button).grab_focus()

	var chosen_kind: String = await promotion_chosen
	picker.hide()
	picker.queue_free()
	return chosen_kind


func _replace_promoted_piece(old_piece: Piece, kind: String) -> Piece:
	var scene: PackedScene = _saved_piece_scenes()[kind]
	var replacement := scene.instantiate() as Piece
	var owner := old_piece.owned_player
	var side := owner - 1
	var cell := old_piece.get_cur_pos()
	var old_id := old_piece.get_instance_id()

	replacement.owned_player = owner
	replacement.scouted_by_opponent = old_piece.scouted_by_opponent
	replacement.earned_core_threat_points = old_piece.earned_core_threat_points
	var piece_index: int = player_pieces[side].find(old_piece)
	player_pieces[side][piece_index] = replacement

	pieces_container.remove_child(old_piece)
	old_piece.queue_free()
	pieces_container.add_child(replacement)
	replacement.setup(cell, self)
	replacement.cur_vision = replacement.get_potential_vision(cell)

	if side < player_last_moves.size() and player_last_moves[side] == old_piece:
		player_last_moves[side] = replacement

	if last_capture_capturer_ids[side] == old_id:
		last_capture_capturer_ids[side] = replacement.get_instance_id()

	update_all_piece_vision()
	update_core_power()
	if owner == get_viewer_player():
		update_selection_panel(replacement)
	_show_enemy_promotion(owner)
	return replacement


var play_capture: bool = false
var enemy_captured_this_turn = false

func remove_piece(piece: Piece, captured_by: int = current_player) -> void:
	if not replaying_online and is_instance_valid(board_effects):
		board_effects.play_piece_death(piece)
	if replaying_online:
		pass
	elif cpu_player == null or current_player != cpu_player.player_number:
		play_capture = true
		queue_game_sound(PLAYER_CAPTURE_SOUND, true)
	else: 
		enemy_captured_this_turn = true

	var capturer_index := captured_by - 1

	var unlocks_revive := (
		_promotion_enabled()
		and not use_legacy_promotions
		and piece is EyePiece
		and not has_lost_an_eye(piece.owned_player)
	)

	player_captures[capturer_index].append({
		"texture": piece.sprite.texture,
		"name": piece.getTypeString(),
		"cell": piece.get_cur_pos()
	})
	add_captured_piece_icon(capturer_index, piece)

	if unlocks_revive:
		if promotion_turns_remaining < 0:
			promotion_turns_remaining = 0

		_refresh_promotion_marker()

		if not replaying_online:
			_show_revive_unlock(piece.owned_player)


	_record_revive_loss(piece)
	player_pieces[piece.owned_player - 1].erase(piece)
	pieces_container.remove_child(piece)
	piece.queue_free()

func _show_revive_unlock(owner: int) -> void:
	var notice := promotion_countdown_label.duplicate() as Label
	notice.text = "P%d lost an Eye — revive unlocked for P%d" % [owner, owner]
	notice.self_modulate = Color.WHITE
	notice.add_theme_color_override(
		"font_color", Color.WHITE.lerp(GameColors.player_color(owner), 0.35)
	)
	stat_container.add_child(notice)
	stat_container.move_child(notice, promotion_countdown_label.get_index() + 1)
	notice.show()
	get_tree().create_timer(5.0).timeout.connect(notice.queue_free)

func create_capture_hud() -> void:
	var hud := VBoxContainer.new()
	hud.name = "CapturedPiecesHUD"
	hud.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_DISABLED
	hud.add_theme_constant_override("separation", round(8 * ui_scale))
	stat_container.add_child(hud)

	for player_id in range(1, 3):

		var panel := PanelContainer.new()
		panel.name = "P%d" % player_id
		panel.custom_minimum_size = Vector2(170, 0)
		hud.add_child(panel)

		var margin := MarginContainer.new()
		margin.add_theme_constant_override("margin_left", round(8 * ui_scale))
		margin.add_theme_constant_override("margin_top",  round(8 * ui_scale))
		margin.add_theme_constant_override("margin_right", round(8 * ui_scale))
		margin.add_theme_constant_override("margin_bottom", round(8 * ui_scale))
		panel.add_child(margin)

		var column := VBoxContainer.new()
		margin.add_child(column)

		var title := Label.new()
		title.text = "P%d" % player_id
		title.modulate = GameColors.powered_color(player_id)
		column.add_child(title)

		var row := HFlowContainer.new()
		row.custom_minimum_size = Vector2(150, 0)
		row.add_theme_constant_override("h_separation",  round(4 * ui_scale))
		row.add_theme_constant_override("v_separation",  round(4 * ui_scale))
		column.add_child(row)

		capture_rows.append(row)


func add_captured_piece_icon(player_index: int, captured_piece: Piece) -> void:
	var row := capture_rows[player_index]

	var icon := TextureRect.new()
	var icon_side := 32.0 * (ui_scale)

	icon.custom_minimum_size = Vector2(icon_side, icon_side)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.texture = captured_piece.sprite.texture
	icon.modulate = captured_piece.sprite.modulate
	icon.tooltip_text = captured_piece.getTypeString()

	row.add_child(icon)

func get_enemy_piece_at_cell(cell: Vector2i, player: int) -> Piece:
	for node in pieces_container.get_children():
		var piece := node as Piece

		if piece != null and piece.owned_player == player:
			var piece_cell = local_to_map(piece.position)

			if piece_cell == cell:
				return piece

	return null

var use_legacy_promotions := false
var revive_reserves: Array[Dictionary] = [{}, {}]

func _pickup_name() -> String:
	return "Promotion" if use_legacy_promotions else "Revive"

func _record_revive_loss(piece: Piece) -> void:
	if use_legacy_promotions or not _promotion_enabled():
		return

	var kind: String = piece.get_script().resource_path.get_file()
	if not PROMOTION_CHOICES.has(kind):
		return

	var reserve := revive_reserves[piece.owned_player - 1]
	reserve[kind] = int(reserve.get(kind, 0)) + 1

func _find_revive_cell(claimant: Piece) -> Variant:
	for cell in get_surrounding_cells(claimant.get_cur_pos()):
		if not is_walkable_cell(cell):
			continue
		if friendlyPieceExistsAtCell(claimant.owned_player, cell):
			continue
		if get_enemy_piece_at_cell(cell, 3 - claimant.owned_player) != null:
			continue
		return cell

	return null

func _refresh_capture_row_for_revives(owner: int) -> void:
	if use_legacy_promotions or not _promotion_enabled():
		return

	var remaining_by_name: Dictionary = {}
	for kind: String in PROMOTION_CHOICES:
		var piece_name: String = PROMOTION_CHOICES[kind]
		var count := int(revive_reserves[owner - 1].get(kind, 0))
		remaining_by_name[piece_name] = (
			int(remaining_by_name.get(piece_name, 0)) + count
		)

	var row := capture_rows[2 - owner]
	for i in range(row.get_child_count() - 1, -1, -1):
		var icon := row.get_child(i) as TextureRect
		if icon == null or not remaining_by_name.has(icon.tooltip_text):
			continue

		var count := int(remaining_by_name[icon.tooltip_text])
		icon.visible = count > 0
		if icon.visible:
			remaining_by_name[icon.tooltip_text] = count - 1
		

func _spend_move_on_revive(flake: Piece) -> bool:
	if not _can_revive_now(flake):
		return false

	if online_game and flake.owned_player != local_player:
		return false

	var origin := flake.get_cur_pos()
	var owner := flake.owned_player

	var replacement: Piece = await _apply_revive(flake)

	if not is_instance_valid(replacement):
		return false

	record_scoring_move(owner)

	if online_game:
		var kind: String = replacement.get_script().resource_path.get_file()

		NetworkManager.send_game_message({
			"action": "revive",
			"from": [origin.x, origin.y],
			"kind": kind
		})

	await end_turn(replacement, true)

	return true

func _apply_revive(flake: Piece) -> Piece:
	var owner := flake.owned_player
	var reserve: Dictionary = revive_reserves[owner - 1]
	var choices: Array[String] = []

	for kind: String in PROMOTION_CHOICES:
		if kind != "HopPiece.gd" and int(reserve.get(kind, 0)) > 0:
			choices.append(kind)

	if choices.is_empty():
		return null

	promotion_pending = true
	_refresh_revive_action_icon()

	var cpu_claimed := (
		is_instance_valid(cpu_player)
		and owner == cpu_player.player_number
	)

	var kind := choices[0]

	if not cpu_claimed and choices.size() > 1:
		kind = await _choose_promotion(
			"HopPiece.gd",
			owner,
			choices
		)

	promotion_pending = false

	if online_game and (
		online_disconnected
		or not NetworkManager.playing
	):
		_end_disconnected_match(
			"Connection interrupted during revive. Resume to synchronize."
		)
		return null

	return _commit_revive(flake, kind)


func _commit_revive(flake: Piece, kind: String) -> Piece:
	if not _can_revive_now(flake):
		return null

	if not PROMOTION_CHOICES.has(kind):
		return null

	if kind == "HopPiece.gd":
		return null

	var owner := flake.owned_player
	var reserve: Dictionary = revive_reserves[owner - 1]

	if int(reserve.get(kind, 0)) <= 0:
		return null

	promotion_pending = true

	var source_id := flake.get_instance_id()
	var replacement := _replace_promoted_piece(flake, kind)

	reserve[kind] = int(reserve[kind]) - 1

	if int(reserve[kind]) == 0:
		reserve.erase(kind)

	var cpu_claimed := (
		is_instance_valid(cpu_player)
		and owner == cpu_player.player_number
	)

	if cpu_claimed:
		cpu_player.last_moved_piece = replacement

		for record: Dictionary in cpu_player.recent_moves:
			if int(record.get("id", -1)) == source_id:
				record["id"] = replacement.get_instance_id()

	_refresh_capture_row_for_revives(owner)

	promotion_has_been_claimed = true
	promotion_turns_remaining = PROMOTION_RESPAWN_TURNS

	_refresh_promotion_marker()
	deselect_all_pieces()

	promotion_pending = false
	_refresh_revive_action_icon()

	return replacement


func _show_enemy_promotion(owner: int) -> void:
	if enemy_promotion_label == null:
		enemy_promotion_label = promotion_countdown_label.duplicate() as Label
		enemy_promotion_label.name = "EnemyPromotionNotice"
		stat_container.add_child(enemy_promotion_label)
		stat_container.move_child(enemy_promotion_label, 2)
		enemy_promotion_label.set_meta("ui_original_font_size", 24)
		UITextScale.apply(enemy_promotion_label, mobile_text_scale())

		enemy_promotion_timer = Timer.new()
		enemy_promotion_timer.one_shot = true
		add_child(enemy_promotion_timer)
		enemy_promotion_timer.timeout.connect(enemy_promotion_label.hide)

	var action := "promoted a piece" if use_legacy_promotions else "revived a piece"
	enemy_promotion_label.text = "P%d %s" % [owner, action]
	enemy_promotion_label.show()
	enemy_promotion_timer.start(8.0)

func _sync_vision_layer(
	layer: TileMapLayer,
	desired_cells: Dictionary,
	source_id: int
) -> void:
	for cell in layer.get_used_cells():
		if not desired_cells.has(cell):
			layer.erase_cell(cell)

	for cell: Vector2i in desired_cells:
		if layer.get_cell_source_id(cell) != source_id:
			layer.set_cell(
				cell,
				source_id,
				Vector2i.ZERO
			)

func update_all_piece_vision(excluded_pieces: Array[Piece] = []):
	var profile_start := Time.get_ticks_usec()
	var viewer := get_viewer_player()
	var own_index := viewer - 1
	var enemy_index := 1 - own_index

	clear_board()

	var desired_vision: Dictionary = {}

	for piece in player_pieces[own_index]:
		if not excluded_pieces.has(piece):
			for cell in piece.cur_vision:
				if cell_in_board(cell):
					desired_vision[cell] = true

			piece.update_piece_color()

		piece.visible = true

	for i in range(player_fills.size()):
		var cells: Dictionary = (
			desired_vision if i == own_index else {}
		)

		_sync_vision_layer(
			player_fills[i],
			cells,
			white_fill_source_id
		)

		_sync_vision_layer(
			player_outlines[i],
			cells,
			white_outline_source_id
		)
	for piece in player_pieces[enemy_index]:
		piece.visible = false

	for i in range(player_pieces.size()):
		player_vision_tiles[i].clear()

		for piece in player_pieces[i]:
			player_vision_tiles[i].append_array(
				piece.cur_vision
			)

	for enemy_piece in player_pieces[enemy_index]:
		var enemy_cell = enemy_piece.get_cur_pos()
		var can_see_enemy := hasCellInVision(
			viewer, enemy_cell
		)

		enemy_piece.visible = can_see_enemy

		if can_see_enemy:
			set_enemy_piece_visiblity(
				enemy_cell, true, viewer
			)
	# if cpu_player == null or current_player == 1:
	update_core_power()					
	redraw_selected_highlights()
	_refresh_promotion_tiles()
	print(
		"PROFILE | full vision=",
		(Time.get_ticks_usec() - profile_start) / 1000.0,
		" ms"
	)

func set_enemy_piece_visiblity(cell: Vector2i, visible: bool, viewer: int) -> void:
	var enemy_player := 2 if viewer == 1 else 1

	for piece in player_pieces[enemy_player - 1]:
		if cell == piece.get_cur_pos():
			piece.visible = visible

			if cpu_player != null and cpu_player.player_number == enemy_player:
				if not cpu_player.seen_by_player:
					cpu_player.seen_by_player = true
					play_discovery_sound()

func hasEnemyPieceInVision(player: int, enemy: Vector2i) -> bool:
	var enemy_player = 2 if player == 1 else 1
	for p in player_pieces[player-1]:
		if(p.cur_vision.has(enemy)):
			return true
	return false

func hasCellInVision(player: int, cell: Vector2i) -> bool:
	for p in player_pieces[player-1]:
		if(p.cur_vision.has(cell)):
			return true
	return false

var capture_sprites: Node2D


func clear_captures():
	for child in capture_sprites.get_children():
		child.queue_free()
	
func set_take_piece_sprite(enemy_loc: Vector2i) -> void:
	var icon := Sprite2D.new()
	icon.texture = capture_texture
	icon.position = map_to_local(enemy_loc)
	capture_sprites.add_child(icon)
	_animate_board_icon(icon, 1.0)

func _animate_board_icon(icon: Sprite2D, base_scale: float) -> void:
	var resting_scale := Vector2.ONE * base_scale * 0.94
	var peak_scale := Vector2.ONE * base_scale * 1.08
	icon.scale = resting_scale
	icon.modulate.a = 0.65

	var pulse := icon.create_tween()
	pulse.set_loops()
	pulse.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)

	pulse.tween_property(icon, "scale", peak_scale, 0.75)
	pulse.parallel().tween_property(icon, "modulate:a", 1.0, 0.75)
	pulse.tween_property(icon, "scale", resting_scale, 0.75)
	pulse.parallel().tween_property(icon, "modulate:a", 0.65, 0.75)

func friendlyPieceExistsAtCell(player: int, cell: Vector2i) -> bool:
	for p in player_pieces[player-1]:
		if(p.get_cur_pos() == cell):
			return true
	return false

func get_current_core() -> CorePiece:
	var current_core: CorePiece = null
	for c in player_pieces[current_player-1]:
		if(c is CorePiece and c.owned_player == current_player):
			current_core = c
	return current_core

func does_move_unpower_core(moved_piece: Piece, new_move: Vector2i) -> bool:
	var core = get_current_core()
	if core == null:
		return false
	if(moved_piece.cur_vision.has(core.get_cur_pos())):
		if(core.power_count == 1):
			if(!moved_piece.get_potential_vision(new_move).has(core.get_cur_pos())):
				return true
	return false

func does_rotate_unpower_core(piece: TowerRotatePiece, first_rotate: bool) -> bool:
	var core = get_current_core()
	if(core == null):
		return false
	var new_direction = piece.cur_direction
	if(first_rotate):
		if new_direction == 0:
			new_direction = 5
		else:
			new_direction = new_direction - 1
	else:
		new_direction = (new_direction + 1) % 6

	if(piece.cur_vision.has(core.get_cur_pos())):
		if(core.power_count == 1):
			if(!piece.get_potential_vision(piece.get_cur_pos(), new_direction).has(core.get_cur_pos())):
				return true
	return false

# func is_piece_under_attack(piece: Piece) -> bool:
# 	var is_core = piece is CorePiece
# 	var enemy_player = 2 if piece.owned_player == 1 else 1
# 	for p in player_pieces[enemy_player - 1]:
# 		var moves = p.generate_possible_moves(p.get_cur_pos())
# 		if(moves.has(piece.get_cur_pos())):
# 			# p.visible = true
# 			if is_core:
# 				p.update_piece_color()
# 				p.visible = true
# 				print("is_core visible check" + str(p.visible))
# 				print(
# 					"piece=", p.name,
# 					" local_visible=", p.visible,
# 					" visible_in_tree=", p.is_visible_in_tree(),
# 					" sprite_visible=", p.sprite.visible,
# 					" sprite_modulate=", p.sprite.modulate,
# 					" global_position=", p.global_position,
# 					" z_index=", p.z_index,
# 					"cell=", p.get_cur_pos(),
# 					" sprite_texture=", p.sprite.texture,
# 					# " global_z=", p.sprite.get_canvas_item().get_index()
# 				)
# 			return true
# 	return false

func is_piece_under_attack(piece: Piece) -> bool:
	var attacker_player := 2 if piece.owned_player == 1 else 1

	# current_player = attacker_player
	regenerate_all_piece_moves(attacker_player, true)

	var target_cell := piece.get_cur_pos()
	var attacked := false
	for attacker in player_pieces[attacker_player - 1]:
		if attacker is TowerRotatePiece:
			if (attacker as TowerRotatePiece).can_attack_cell_after_any_rotation(target_cell):
				attacked = true
				if piece is CorePiece:
					attacker.visible = true
				break
		elif attacker.cur_moves.has(target_cell):
			attacked = true
			break

	return attacked

func regenerate_all_piece_moves(
	player: int,
	is_enemy: bool = false,
	include_rotations: bool = true
):
	for p in player_pieces[player - 1]:
		if p is CorePiece:
			p.generate_possible_moves(
				p.get_cur_pos(),
				is_enemy
			)
		elif p is TowerRotatePiece:
			if include_rotations:
				p.generate_all_possible_moves_with_rotation(
					p.get_cur_pos()
				)

			p.generate_possible_moves(p.get_cur_pos())
		else:
			p.generate_possible_moves(p.get_cur_pos())
				
func is_move_threatened(move: Vector2i, player: int) -> bool:
	var enemy_player = 2 if player == 1 else 1
	for p in player_pieces[enemy_player - 1]:
		if(p is TowerRotatePiece):
			if p.cur_possible_rotate_moves.has(move):
				return true
		if p.cur_moves.has(move):
			return true
	return false

func is_walkable_cell(cell: Vector2i) -> bool:
	return cell_in_board(cell) and not wall_cells.has(cell) 
			
func move_visible_and_unoccupied(
	move: Vector2i,
	currentCell: Vector2i,
	piece: Piece
) -> bool:
	if(is_walkable_cell(move) && move != currentCell):
		if(hasCellInVision(piece.owned_player, move)):
			if(!friendlyPieceExistsAtCell(piece.owned_player,move)):
				if(!does_move_unpower_core(piece, move)):
					return true
	return false

func get_guarders(target: Piece) -> Array[Piece]:
	var guarders: Array[Piece] = []
	if target == null:
		return guarders

	var player := target.owned_player
	var enemy_player := 2 if player == 1 else 1

	for enemy_node in player_pieces[enemy_player - 1]:
		var enemy := enemy_node as Piece
		if enemy == null or not enemy.cur_moves.has(target.get_cur_pos()):
			continue

		# This enemy can legally attack the target.
		for ally_node in player_pieces[player - 1]:
			var ally := ally_node as Piece
			if ally == null or ally == target:
				continue

			# This ally can legally capture the attacker.
			if ally.cur_moves.has(enemy.get_cur_pos()) and not guarders.has(ally):
				guarders.append(ally)

	return guarders


func is_guarded(target: Piece) -> bool:
	return not get_guarders(target).is_empty()


func can_enemy_recapture_after_move(
	moving_piece: Piece,
	destination: Vector2i,
	captured_piece: Piece
) -> bool:
	if moving_piece == null or captured_piece == null:
		return false

	var moving_player := moving_piece.owned_player
	var enemy_player := 2 if moving_player == 1 else 1

	# Only use enemy locations the moving player currently knows about.
	var visible_enemies: Array[Piece] = []
	for node in player_pieces[enemy_player - 1]:
		var enemy := node as Piece
		if enemy == null or enemy == captured_piece:
			continue
		if hasCellInVision(moving_player, enemy.get_cur_pos()):
			visible_enemies.append(enemy)

	# Save enemy move-generation state, which regeneration will overwrite.
	var saved_states: Array[Dictionary] = []
	for node in player_pieces[enemy_player - 1]:
		var enemy := node as Piece
		if enemy == null:
			continue

		var state: Dictionary = {
			"piece": enemy,
			"moves": enemy.cur_moves.duplicate()
		}

		if enemy is TowerRotatePiece:
			var tower := enemy as TowerRotatePiece
			state["direction"] = tower.cur_direction
			state["rotate_moves"] = tower.cur_possible_rotate_moves.duplicate()
			state["cur_rotate"] = tower.cur_rotate.duplicate()
			state["rotate_map"] = tower.rotate_map.duplicate(true)

		saved_states.append(state)

	var original_position := moving_piece.position
	var original_player := current_player
	var captured_index : int = player_pieces[enemy_player - 1].find(captured_piece)

	# Simulate the capture without calling move_piece() or changing visuals.
	if captured_index >= 0:
		player_pieces[enemy_player - 1].remove_at(captured_index)

	moving_piece.position = map_to_local(destination)
	current_player = enemy_player
	regenerate_all_piece_moves(enemy_player, true)

	var can_recapture := false
	for enemy in visible_enemies:
		if enemy.cur_moves.has(destination):
			can_recapture = true
			break

	# Restore the board and move lists before returning.
	current_player = original_player
	moving_piece.position = original_position

	if captured_index >= 0:
		player_pieces[enemy_player - 1].insert(captured_index, captured_piece)

	for state in saved_states:
		var enemy := state["piece"] as Piece
		enemy.cur_moves = state["moves"]

		if enemy is TowerRotatePiece:
			var tower := enemy as TowerRotatePiece
			tower.cur_direction = state["direction"]
			tower.cur_possible_rotate_moves = state["rotate_moves"]
			tower.cur_rotate = state["cur_rotate"]
			tower.rotate_map = state["rotate_map"]

	return can_recapture

var displayed_warning_text = false

func update_core_power():

	clear_all_power_lines()
	var viewer := get_viewer_player()

	# for child in get_children():
	# 	if child is Line2D:

	# 		child.queue_free()

	var viewed_core: CorePiece = null
	for piece in player_pieces[viewer - 1]:
		if piece is CorePiece:
			viewed_core = piece as CorePiece
			break

	if viewed_core == null:
		return

	update_all_core_power_counts()
	var active_own_core_lines: Dictionary = {}

	var support_count := 0
	for piece in player_pieces[viewer - 1]:
		if piece is CorePiece:
			continue

		if piece.cur_vision.has(viewed_core.get_cur_pos()):
			var line_key := "own_core:%d:%d" % [
				viewed_core.get_instance_id(),
				piece.get_instance_id()
			]

			active_own_core_lines[line_key] = true

			set_cached_power_line(
				line_key,
				viewed_core.position,
				piece.position,
				GameColors.powered_color(viewer),
				5.0
			)

			viewed_core.update_piece_color()
			piece.powered = true
			piece.update_piece_color()
			support_count += 1
		else:
			piece.powered = false
			piece.update_piece_color()

	remove_cached_lines_except(
		"own_core:%d:" % viewed_core.get_instance_id(),
		active_own_core_lines
	)

	update_core_text(support_count)
	viewed_core.power_count = support_count

	var enemy_index := 1 - (viewer - 1)
	remove_cached_lines_with_prefix("enemy_core:")
	remove_cached_lines_with_prefix("powered_pair:%d:" % enemy_index)

	update_visible_enemy_core_highlights(viewer)
	draw_powered_piece_links()
	refresh_powered_vision()

	if game_setup_complete:
		var winner := determine_winner()
		if winner != 0:
			display_winner(winner)
			return
	
	var core_attacked := highlight_core_attackers(viewed_core)

	if core_attacked and not displayed_warning_text:
		display_core_attack()

func highlight_core_attackers(core: CorePiece) -> bool:
	core_attacker_highlights.clear()

	var enemy_player := 2 if core.owned_player == 1 else 1
	var target_cell := core.get_cur_pos()
	var attacked := false

	regenerate_all_piece_moves(enemy_player, true, false)

	for attacker in player_pieces[enemy_player - 1]:
		var threatens_core: bool = false

		if attacker is TowerRotatePiece:
			threatens_core = (
				attacker as TowerRotatePiece
			).can_attack_cell_after_any_rotation(target_cell)
		else:
			threatens_core = attacker.cur_moves.has(target_cell)

		if not threatens_core:
			continue

		if not attacked and attacker is TowerRotatePiece:
			attacker.visible = true

		attacked = true

		if attacker.is_visible_in_tree():
			core_attacker_highlights.set_cell(
				attacker.get_cur_pos(),
				white_outline_source_id,
				Vector2i.ZERO
			)

	return attacked

func draw_powered_piece_links() -> void:
	# Remove the permanent small connections.
	remove_cached_lines_with_prefix("powered_pair:")


func update_visible_enemy_core_highlights(viewer: int) -> void:
	var enemy_player := 2 if viewer == 1 else 1
	var enemy_core: CorePiece = null


	for node in player_pieces[enemy_player - 1]:
		if node is CorePiece:
			enemy_core = node as CorePiece
			if not enemy_core.visible:
				enemy_core = null
			break

	if enemy_core == null:
		remove_cached_lines_with_prefix("enemy_core:")
		return

	var core_cell := enemy_core.get_cur_pos()
	var visible_support_count := 0

	for node in player_pieces[enemy_player - 1]:
		var supporter := node as Piece
		if supporter == null or supporter is CorePiece:
			continue

		var line_key := "enemy_core:%d:%d" % [
			enemy_core.get_instance_id(),
			supporter.get_instance_id()
		]

		var supporter_visible := (
			supporter.visible
			and hasCellInVision(viewer, supporter.get_cur_pos())
		)

		if not supporter_visible:
			remove_cached_power_line(line_key)
			continue

		var supports_core := supporter.cur_vision.has(core_cell)
		supporter.powered = supports_core
		supporter.update_piece_color()

		if supports_core:
			set_cached_power_line(
				line_key,
				enemy_core.position,
				supporter.position,
				GameColors.powered_color(enemy_player),
				3.0
			)
			visible_support_count += 1
		else:
			remove_cached_power_line(line_key)

	var core_visible := (
		enemy_core.visible
		and hasCellInVision(viewer, core_cell)
	)
	enemy_core.powered = core_visible and visible_support_count > 0
	enemy_core.update_piece_color()

var cached_power_lines: Dictionary = {}
var power_line_material := ShaderMaterial.new()

func set_cached_power_line(
	key: String,
	start: Vector2,
	finish: Vector2,
	color: Color,
	width: float,
	alpha: float = 1.0
) -> void:
	var line := cached_power_lines.get(key) as Line2D

	if line == null:
		if power_line_material.shader == null:
			power_line_material.shader = preload("res://board/power_line.gdshader")

		line = Line2D.new()
		line.texture_mode = Line2D.LINE_TEXTURE_STRETCH
		line.material = power_line_material
		line.z_index = 3

		add_child(line)
		cached_power_lines[key] = line

	var line_color := color
	line_color.a = alpha

	line.points = PackedVector2Array([start, finish])
	line.width = width
	line.default_color = line_color

func remove_cached_power_line(key: String) -> void:
	var line := cached_power_lines.get(key) as Line2D
	if line != null:
		line.queue_free()
		cached_power_lines.erase(key)

func remove_cached_lines_except(prefix: String, keep: Dictionary) -> void:
	for key in cached_power_lines.keys():
		if str(key).begins_with(prefix) and not keep.has(key):
			remove_cached_power_line(key)

func remove_cached_lines_with_prefix(prefix: String) -> void:
	for key in cached_power_lines.keys():
		if str(key).begins_with(prefix):
			remove_cached_power_line(key)

func clear_all_power_lines() -> void:
	for child in get_children():
		if child is Line2D:
			remove_child(child)
			child.queue_free()

	cached_power_lines.clear()

# func update_all_core_power_counts() -> void:
# 	for player_id in [1, 2]:
# 		var core: CorePiece = null

# 		for node in player_pieces[player_id - 1]:
# 			if node is CorePiece:
# 				core = node as CorePiece
# 				break

# 		if core == null:
# 			continue

# 		var support_count := 0
# 		for node in player_pieces[player_id - 1]:
# 			var supporter := node as Piece
# 			if supporter == null or supporter == core:
# 				continue
# 			if supporter.cur_vision.has(core.get_cur_pos()):
# 				support_count += 1

# 		core.power_count = support_count

func update_all_core_power_counts() -> void:
	for player_id in [1, 2]:
		var core: CorePiece = null

		for node in player_pieces[player_id - 1]:
			if node is CorePiece:
				core = node as CorePiece
				break

		if core == null:
			continue

		var core_position := core.get_cur_pos()
		var support_count := 0

		for node in player_pieces[player_id - 1]:
			var supporter := node as Piece
			if supporter == null or supporter == core:
				continue

			supporter.powered = supporter.cur_vision.has(core_position)
			supporter.update_piece_color()

			if supporter.powered:
				support_count += 1

		core.power_count = support_count

func display_core_attack():
	var text_timer := Timer.new()
	text_timer.wait_time = 1.5
	text_timer.one_shot = true
	text_timer.timeout.connect(_on_core_attack_timer_timeout)
	queue_game_sound(CORE_ATTACK_SOUND)
	win_label.text = "Core Under Attack!"
	# win_label.modulate = Color.RED
	add_child(text_timer)
	win_label.visible = true
	displayed_warning_text = true
	text_timer.start()
	
func _on_core_attack_timer_timeout():
	win_label.text = ""
	win_label.visible = false

var rotate_sprites: Node2D

func update_rotate_map_board(rotate_map: Dictionary = {}):
	for child in rotate_sprites.get_children():
		child.queue_free()
	if(rotate_map.size() != 0):
		for key in rotate_map.keys():
			var rotate_cell = rotate_map[key]
			var source_id := get_cell_source_id(rotate_cell)
			var source := tile_set.get_source(source_id) as TileSetAtlasSource
			var sprite := Sprite2D.new()
			sprite.texture = source.get_texture()
			var world_position := map_to_local(rotate_cell)
			sprite.position = world_position
			# add_child(sprite)
			rotate_sprites.add_child(sprite)
		

func get_player_color(powered: bool = false) -> Color:
	if powered:
		return GameColors.powered_color(current_player)

	return GameColors.player_color(current_player)
# func get_player_color(powered: bool = false) -> Color:
# 	match current_player:
# 		1: 
# 			if(powered):
# 				return GameColors.PLAYER_BLUE_POWER
# 			return GameColors.PLAYER_BLUE
# 		2: 
# 			if(powered):
# 				return GameColors.PLAYER_RED_POWER
# 			return GameColors.PLAYER_RED
# 	return Color.WHITE

var played_found_sound = false


func clear_board():
	clear_player_highlights()

	for c in board_tiles:
		set_cell(c, Tiles.BLACK, Vector2i.ZERO)

	update_rotate_map_board()

func deselect_all_pieces(
	excluded_pieces: Array[Piece] = [],
	refresh_power: bool = true
):
	for p in pieces_container.get_children():
		if not excluded_pieces.has(p):
			p.selected = false

		p.update_piece_color()

	if refresh_power:
		update_core_power()

	clear_captures()
	redraw_selected_highlights()

func end_turn(movedPiece: Piece, spent_move_on_revive: bool = false) -> void:
	if online_disconnected:
		return

	var send_online_move := (
		online_game
		and current_player == local_player
		and not spent_move_on_revive
		and not replaying_online
	)

	var original_piece_id := movedPiece.get_instance_id()
	var online_origin := movedPiece.last_move_origin
	var online_destination := movedPiece.get_cur_pos()
	if tutorial_mode:
		clear_captures()
		deselect_all_pieces()
		update_all_piece_vision()
		update_core_power()
		tutorial_turn_completed.emit()
		return

	if is_instance_valid(cpu_player) and current_player != cpu_player.player_number:
		cpu_player.stop_pondering()
	clear_captures()

	if _promotion_enabled():
		if use_legacy_promotions:
			movedPiece = await _resolve_promotion(movedPiece)

		elif not spent_move_on_revive:
			if promotion_turns_remaining > 0:
				promotion_turns_remaining -= 1
				_refresh_promotion_marker()

			elif _can_revive_now(movedPiece):
				var origin := movedPiece.last_move_origin
				var started_in_region := (
					origin == board_center
					or get_surrounding_cells(board_center).has(origin)
				)

				if not started_in_region:
					var cpu_controls_flake := (
						is_instance_valid(cpu_player)
						and movedPiece.owned_player == cpu_player.player_number
					)
					var accept_revive := cpu_controls_flake

					if not cpu_controls_flake:
						promotion_pending = true
						_refresh_revive_action_icon()

						var entry_cell: Array[Vector2i] = [movedPiece.get_cur_pos()]
						var selected: Piece = await _choose_promotion_source(
							movedPiece.owned_player, entry_cell, true
						)
						accept_revive = is_instance_valid(selected)
						promotion_pending = false
					if accept_revive:
						movedPiece = await _apply_revive(movedPiece)

						if not is_instance_valid(movedPiece):
							return

	if send_online_move:
		if online_disconnected or not NetworkManager.playing:
			_end_disconnected_match(
				"Connection interrupted. Resume to synchronize."
			)
			return

		var payload := {
			"action": "move",
			"from": [
				online_origin.x,
				online_origin.y
			],
			"to": [
				online_destination.x,
				online_destination.y
			]
		}

		# The original Flake was replaced during this move.
		if movedPiece.get_instance_id() != original_piece_id:
			payload["action"] = "revive"
			payload["kind"] = movedPiece.get_script().resource_path.get_file()

		NetworkManager.send_game_message(payload)

	score_discoveries()
	score_core_threats(current_player)
	_refresh_score_text()

	_refresh_score_text()

	if not online_game:
		if is_instance_valid(cpu_player):
			save_offline_checkpoint(3 - current_player, false, movedPiece)
		else:
			save_offline_checkpoint(current_player, true, movedPiece)
	var core_found = false
	displayed_warning_text = false
	if(cpu_player == null or current_player != cpu_player.player_number):
		queue_game_sound(PLAYER_MOVE_SOUND)

		await update_move_camera(movedPiece)
		if online_disconnected:
			return
	for i in get_enemy_player_numbers():
		for p in player_pieces[i - 1]:
			if(p is CorePiece):
				core_found = true
	if(core_found):
		var potential_winner = determine_winner()
		if potential_winner == 0:
			if online_game:
				current_player = 3 - current_player
				turn_menu.hide()
				update_turn_text()
				update_all_piece_vision()
				if current_player == local_player:
					display_turn_message()
			elif cpu_player != null:
				end_turn_vs_cpu()
			else:
				turn_menu.show()
		# if(potential_winner == 0):
		# 	if(cpu_player != null):
		# 		end_turn_vs_cpu()
		# 	else:
		# 		turn_menu.show()
		else:
			display_winner(potential_winner)
	else:
		display_winner(current_player)


func get_viewer_player() -> int:
	if online_game:
		return local_player

	if cpu_player != null:
		return 3 - cpu_player.player_number

	return current_player

var enemy_turn_interrupt = false

func end_turn_vs_cpu() -> void:
	current_player = 2 if current_player == 1 else 1
	await _continue_cpu_turn()

func _cpu_turn_should_stop() -> bool:
	return (
		not is_inside_tree()
		or is_queued_for_deletion()
		or not is_instance_valid(cpu_player)
		or cpu_player.is_search_cancelled()
	)

func _continue_cpu_turn() -> void:
	if _cpu_turn_should_stop():
		return
	if current_player == cpu_player.player_number:
		update_turn_text()
		cpu_turn_in_progress = true

		await get_tree().process_frame	
		if _cpu_turn_should_stop():
			cpu_turn_in_progress = false
			return

		await cpu_player.take_turn()
		if _cpu_turn_should_stop():
			cpu_turn_in_progress = false
			return

		# Retry once using a fresh snapshot if no move was completed.
		if match_winner == 0 and current_player == cpu_player.player_number:
			push_warning("CPU did not complete its turn; retrying once.")
			await get_tree().process_frame
			if _cpu_turn_should_stop():
				cpu_turn_in_progress = false
				return
			enemy_captured_this_turn = false
			await cpu_player.take_turn()
			if _cpu_turn_should_stop():
				cpu_turn_in_progress = false
				return

		# If normal selection still failed, use the live legal fallback.
		if match_winner == 0 and current_player == cpu_player.player_number:
			await cpu_player.recover_turn()
			if _cpu_turn_should_stop():
				cpu_turn_in_progress = false
				return

		cpu_turn_in_progress = (
			current_player == cpu_player.player_number
		)

		if enemy_captured_this_turn:
			queue_game_sound(ENEMY_CAPTURE_SOUND, true)
			enemy_captured_this_turn = false
		elif cpu_player.seen_by_player:
			queue_game_sound(ENEMY_MOVE_SOUND, false)

		if player_last_moves.size() < 2:
			if(cpu_player.last_moved_piece != null):
				player_last_moves.append(cpu_player.last_moved_piece)
		else:
			if(cpu_player.last_moved_piece != null):
				player_last_moves[1] = cpu_player.last_moved_piece
	else:
		update_all_piece_vision()
		turn_menu.hide()
		cpu_player.call_deferred("start_pondering")
		var camera_sequence: int = camera.begin_auto_camera_sequence()
		update_turn_text()

		# First show the CPU move, if it is visible.
		var enemy_move: Piece = cpu_player.last_moved_piece
		if (
			enemy_move != null
			and is_instance_valid(enemy_move)
			and hasCellInVision(current_player, enemy_move.get_cur_pos())
		):
			await camera.zoom_to_global_position(
				enemy_move.global_position,
				camera.zoom.x,
				camera_sequence
			)

		# Then show this player's last move, or their core.
		var own_index := current_player - 1
		if own_index < player_last_moves.size():
			var own_move: Piece = player_last_moves[own_index]
			if is_instance_valid(own_move):
				await camera.zoom_to_global_position(
					own_move.global_position,
					camera.zoom.x,
					camera_sequence
				)
			else:
				await move_camera_to_core(camera_sequence)
				if _cpu_turn_should_stop():
					cpu_turn_in_progress = false
					return
		else:
			await move_camera_to_core(camera_sequence)
			if _cpu_turn_should_stop():
				cpu_turn_in_progress = false
				return
		display_turn_message()

func update_move_camera(movedPiece: Piece):
	update_all_piece_vision()
	var camera_sequence: int = camera.begin_auto_camera_sequence()

	if online_game:
		if movedPiece.owned_player == local_player or movedPiece.visible:
			camera.zoom_to_global_position(
				movedPiece.global_position,
				camera.zoom.x,
				camera_sequence
			)
	elif movedPiece.owned_player == current_player:
		await camera.zoom_to_global_position(
			movedPiece.global_position,
			camera.zoom.x,
			camera_sequence
		)
	elif player_last_moves.size() == player_pieces.size():
		var enemy_player = 2 if current_player == 1 else 1
		await camera.zoom_to_global_position(
			player_last_moves[enemy_player - 1].global_position,
			camera.zoom.x,
			camera_sequence
		)

	if player_last_moves.size() < 2:
		player_last_moves.append(movedPiece)
	else:
		player_last_moves[current_player - 1] = movedPiece


func get_enemy_player_numbers():
	var enemy_players: Array[int] = []
	for i in range(player_pieces.size()) :
		if(i+1) != current_player:
			enemy_players.append((i + 1))
	return enemy_players


func add_capture_feed_entry(capturing_piece: Piece, captured_piece: Piece) -> void:

	var entry := HBoxContainer.new()
	var player_color := GameColors.player_color(
		capturing_piece.owned_player
	)

	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = player_color.darkened(0.65)
	panel_style.bg_color.a = 0.5
	panel_style.set_corner_radius_all(8)
	capture_feed_panel.add_theme_stylebox_override("panel", panel_style)

	entry.add_theme_constant_override("separation", round(8 * ui_scale))

	for i in range(2):
		var piece: Piece = capturing_piece if i == 0 else captured_piece

		var icon := TextureRect.new()
		var icon_side := 48.0 * ui_scale
		icon.custom_minimum_size = Vector2(icon_side, icon_side)
		icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		icon.texture = piece.sprite.texture
		icon.modulate = piece.sprite.modulate
		entry.add_child(icon)

		if i == 0:
			var capture_icon := TextureRect.new()
			var capture_side := 36.0 * ui_scale
			capture_icon.pivot_offset = Vector2(capture_side / 2.0, capture_side / 2.0)
			# capture_icon.scale.x = -1.0
			capture_icon.flip_h = true
			capture_icon.custom_minimum_size = Vector2(capture_side, capture_side)
			capture_icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			capture_icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			capture_icon.texture = CAPTURE_FEED_TEXTURE
			entry.add_child(capture_icon)

	capture_feed.add_child(entry)
	resize_capture_feed_panel()
	capture_feed_panel.show()

	await get_tree().create_timer(2.5).timeout

	if is_instance_valid(entry):
		capture_feed.remove_child(entry)
		entry.queue_free()

		if capture_feed.get_child_count() == 0:
			capture_feed_panel.hide()
		else:
			resize_capture_feed_panel()

func resize_capture_feed_panel() -> void:
	var content_size := capture_feed.get_combined_minimum_size()
	var padding := Vector2(20.0, 20.0) # 10px margin on each side

	capture_feed_panel.offset_right = content_size.x + padding.x

	var panel_height := content_size.y + padding.y
	capture_feed_panel.offset_top = -panel_height / 2.0
	capture_feed_panel.offset_bottom = panel_height / 2.0

func screen_to_board_cell(screen_position: Vector2) -> Vector2i:
	var local_position := (
		get_global_transform_with_canvas().affine_inverse()
		* screen_position
	)
	return local_to_map(local_position)

func handle_touch_tap(screen_position: Vector2) -> void:
	if not game_setup_complete:
		return
	if online_game and not NetworkManager.playing:
		return
	if online_disconnected or match_winner != 0:
		return
	if settings_cover.visible or turn_menu.visible:
		return
	if get_tree().current_scene.has_node("SettingsOverlay"):
		return

	if promotion_pending:
		var target_cell := screen_to_board_cell(screen_position)
		var target := promotion_sources_by_cell.get(target_cell) as Piece
		if is_instance_valid(target):
			promotion_sources_by_cell.clear()
			promotion_source_chosen.emit(target)
		return
	
	var revive_cell := screen_to_board_cell(screen_position)
	if tutorial_mode and tutorial_tap_filter.is_valid():
		if not tutorial_tap_filter.call(revive_cell):
			return

	var icon := revive_icons.get(revive_cell) as Sprite2D
	if is_instance_valid(icon) and icon.is_visible_in_tree():
		var icon_point := icon.make_canvas_position_local(screen_position)
		if icon.get_rect().has_point(icon_point):
			for flake: Piece in player_pieces[current_player - 1]:
				if not _can_revive_now(flake) or not flake.can_control_piece():
					continue
				if flake.get_cur_pos() == revive_cell:
					await _spend_move_on_revive(flake)
					return


	# Reuse the existing click logic only after confirming a tap.
	var click := InputEventMouseButton.new()
	click.position = screen_position
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true

	for group in player_pieces:
		for piece: Piece in group:
			if piece.selected and piece.can_control_piece():
				piece.handle_board_click(click)
				return

	# Nothing selected: select a friendly piece or inspect a visible enemy.
	var cell := screen_to_board_cell(screen_position)

	for group in player_pieces:
		for piece: Piece in group:
			if piece.get_cur_pos() != cell or not piece.visible:
				continue

			if piece.inspect_enemy_piece():
				return

			if not piece.can_control_piece():
				return

			piece.on_clicked()
			piece.armed = true
			update_selection_panel(piece)

			if tutorial_mode and piece.selected:
				tutorial_piece_selected.emit(piece)

			return

var cur_ani_x = 0
var cur_ani_y = 0
var x_ani = true
var ani_index = 0
var ani_offset = 0
func animate_board():
	var cur_range = (cur_ani_x + 1)*2
	if(cur_range == 0):
		cur_range = 2
	for i in range(cur_range):
		set_cell(Vector2i(cur_ani_x - ani_offset,cur_ani_y), 12, Vector2i(0,0))
		if(cur_ani_y % 2 == 1):
			ani_offset += 1
		cur_ani_y += 1
	cur_ani_y = 0
	ani_offset = 0 
	cur_ani_x += 1

func cell_in_board(cell: Vector2i) -> bool:
	if board_tile_lookup.is_empty():
		return cell in board_tiles

	return board_tile_lookup.has(cell)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:

		var local = to_local(
			camera.get_global_mouse_position() - position
		)
		var cell = local_to_map(local)

		var tile_pos = map_to_local(Vector2i(3, 4))



func draw_hex_around(center: Vector2i) :
	var curTile = 0
	if(current_player == 1):
		curTile = 11		
	else:
		curTile = 9
	
	if(center.y % 2 ==  0): 
		set_cell(
			Vector2i(center.x - 1, center.y), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x , center.y - 1), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x + 1 , center.y - 1), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x + 1 , center.y + 1), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x , center.y + 1), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x + 1 , center.y), 
			curTile,
			Vector2i(0,0)
		)
	else:
		set_cell(
			Vector2i(center.x - 1, center.y - 1), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x , center.y - 1), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x + 1 , center.y), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x - 1 , center.y ), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x , center.y + 1), 
			curTile,
			Vector2i(0,0)
		)
		set_cell(
			Vector2i(center.x - 1 , center.y + 1), 
			curTile,
			Vector2i(0,0)
		)

func get_line_end_from_center(center: Vector2i, direction, length: int):
	#clockwise
	var center_even = center.y % 2 == 0
	match direction:
		0: 
			var offset = 0
			if(center_even):
				offset = 1
			offset = offset + length / 2 
			return Vector2i(center.x + offset, center.y - length)	
		1: 
			return Vector2i(center.x + length, center.y)
		2: 
			var offset = 0
			if(center_even):
				offset = 1
			offset = offset + length / 2 
			return Vector2i(center.x + offset, center.y + length)
		3: 
			var offset = 1
			if(center_even):
				offset = 0
			offset = offset + length / 2 
			return Vector2i(center.x - offset, center.y + length)
		4:
			return Vector2i(center.x - length, center.y)
		5: 
			var offset = 1
			if(center_even):
				offset = 0
			offset = offset + length / 2 
			return Vector2i(center.x - offset, center.y - length)


func get_line_from_center(center: Vector2i, direction: int, length: int):
	#clockwise
	var center_even = center.y % 2 == 0
	match direction:
		0: 
			var offset = 0
			if(center_even):
				offset = 1
				if(length % 2 == 0):
					offset = offset - 1
			offset = offset + length / 2 
			return hex_line(center, Vector2i(center.x + offset, center.y - length))	
		1: 
			return hex_line(center, Vector2i(center.x + length, center.y))
		2: 
			var offset = 0
			if(center_even):
				offset = 1
				if(length % 2 == 0):
					offset = offset - 1
			offset = offset + length / 2 
			return hex_line(center, Vector2i(center.x + offset, center.y + length))
		3: 
			var offset = 1
			if(center_even):
				offset = 0
			else:
				if(length % 2 == 0):
					offset = offset - 1
			offset = offset + length / 2 
			return hex_line(center,Vector2i(center.x - offset, center.y + length))
		4:
			return hex_line(center,Vector2i(center.x - length, center.y))
		5: 
			var offset = 1
			if(center_even):
				offset = 0
			else:
				if(length % 2 == 0):
					offset = offset - 1
			offset = offset + length / 2 
			return hex_line(center,Vector2i(center.x - offset, center.y - length))


func draw_line_from_center(center: Vector2i,direction: int, length: int, color: int):
	var cells = get_line_from_center(center, direction, length)
	for cell in cells:
		set_cell(cell, color, Vector2i(0,0))
	#clockwise
	# var center_even = center.y % 2 == 0
	# match direction:
	# 	0: 
	# 		var offset = 0
	# 		if(center_even):
	# 			offset = 1
	# 		offset = offset + length / 2 
	# 		draw_hex_tile_line(center, Vector2i(center.x + offset, center.y - length), color)
	# 	1: 
	# 		draw_hex_tile_line(center, Vector2i(center.x + length, center.y), color)
	# 	2: 
	# 		var offset = 0
	# 		if(center_even):
	# 			offset = 1
	# 		offset = offset + length / 2 
	# 		draw_hex_tile_line(center, Vector2i(center.x + offset, center.y + length), color)
	# 	3: 
	# 		var offset = 1
	# 		if(center_even):
	# 			offset = 0
	# 		offset = offset + length / 2 
	# 		draw_hex_tile_line(center, Vector2i(center.x - offset, center.y + length), color)
	# 	4:
	# 		draw_hex_tile_line(center, Vector2i(center.x - length, center.y), color)
	# 	5: 
	# 		var offset = 1
	# 		if(center_even):
	# 			offset = 0
	# 		offset = offset + length / 2 
	# 		draw_hex_tile_line(center, Vector2i(center.x - offset, center.y - length), color)
			

		
func draw_horz_line(center: Vector2i):
	var line_color_id = 3
	for i in range(5):
		set_cell(Vector2i(center.x + i, center.y), line_color_id, Vector2i(0,0))
		set_cell(Vector2i(center.x - i, center.y), line_color_id, Vector2i(0,0))

func draw_back_dia_line(center: Vector2i):
	var line_color_id = 8
	var offset_pos = 0
	if (center.y) % 2 == 0:
		offset_pos = 1
	
	var offset_neg = 1
	if (center.y) % 2 == 0:
		offset_neg = 0

	for i in range(1,6):
		set_cell(Vector2i(center.x + offset_pos, center.y + i), line_color_id, Vector2i(0,0))
		set_cell(Vector2i(center.x - offset_neg, center.y - i), line_color_id, Vector2i(0,0))
		if (center.y + i) % 2 == 0:
			offset_pos += 1
		if (center.y + i) % 2 == 1:
			offset_neg += 1
		
func draw_forward_dia_line(center: Vector2i):
	var line_color_id = 12
	var offset_pos = 0
	if (center.y) % 2 == 0:
		offset_pos = 1
	
	var offset_neg = 1
	if (center.y) % 2 == 0:
		offset_neg = 0

	for i in range(1,6):
		set_cell(Vector2i(center.x - offset_neg, center.y + i), line_color_id, Vector2i(0,0))
		set_cell(Vector2i(center.x + offset_pos, center.y - i), line_color_id, Vector2i(0,0))
		if (center.y + i) % 2 == 0:
			offset_pos += 1
		if (center.y + i) % 2 == 1:
			offset_neg += 1

func draw_vision_range(center: Vector2i, vision_range: int, color: int):
	var hex_color_id = color
	var offset_pos = 0
	if (center.y) % 2 == 0:
		offset_pos = 1
	
	var offset_neg = 1
	if (center.y) % 2 == 0:
		offset_neg = 0

	var minXTop = 10
	var minXBottom= 10

	for i in range(1,vision_range + 1):

		# set_cell(Vector2i(center.x - offset_neg, center.y + i), 6, Vector2i(0,0))
		# set_cell(Vector2i(center.x + offset_pos, center.y + i), 6, Vector2i(0,0))

		#below
		draw_hex_tile_line(
			Vector2i(center.x - offset_neg, center.y + i), 
			Vector2i(center.x + offset_pos, center.y + i),
			hex_color_id
		)

		# above
		draw_hex_tile_line(
			Vector2i(center.x + offset_pos, center.y - i),	
			Vector2i(center.x - offset_neg, center.y - i),
			hex_color_id
		)

		var temp_color = 7
		draw_hex_tile_line(
			Vector2i(center.x - offset_neg, center.y + i), 
			Vector2i(center.x - i, center.y),
			temp_color
		)
		draw_hex_tile_line(
			Vector2i(center.x - offset_neg, center.y - i), 
			Vector2i(center.x - i, center.y),
			temp_color
		)

		draw_hex_tile_line(
			Vector2i(center.x + offset_pos, center.y + i), 
			Vector2i(center.x + i, center.y),
			temp_color
		)
		draw_hex_tile_line(
			Vector2i(center.x + offset_pos, center.y - i), 
			Vector2i(center.x + i, center.y),
			temp_color
		)

		set_cell(Vector2i(center.x + i, center.y), hex_color_id, Vector2i(0,0))
		set_cell(Vector2i(center.x - i, center.y), hex_color_id, Vector2i(0,0))

		if (center.y + i) % 2 == 0:
			offset_pos += 1
		if (center.y + i) % 2 == 1:
			offset_neg += 1


#Gets one of the 6 triangles that make up a hexagon, based on the direction and radius
func get_triangle_tiles_from_center(center: Vector2i, hex_radius: int, direction: int):

	var triangle_tiles: Array[Vector2i] = []

	var offset_pos = 0
	if (center.y) % 2 == 0:
		offset_pos = 1
	
	var offset_neg = 1
	if (center.y) % 2 == 0:
		offset_neg = 0

	for i in range(1,hex_radius + 1):
		match direction:
			0:
				triangle_tiles.append_array(
					hex_line(
						Vector2i(center.x + offset_pos, center.y - i), 
						Vector2i(center.x + i, center.y),
					)
				)
			1:
				triangle_tiles.append_array(
					hex_line(
						Vector2i(center.x + offset_pos, center.y + i), 
						Vector2i(center.x + i, center.y),
					)
				)
			2:
				# below
				triangle_tiles.append_array(
					hex_line(
						Vector2i(center.x - offset_neg, center.y + i), 
						Vector2i(center.x + offset_pos, center.y + i),
					)
				)
			3:
				triangle_tiles.append_array(
					hex_line(
						Vector2i(center.x - offset_neg, center.y + i), 
						Vector2i(center.x - i, center.y),
					)
				)
			4:
				triangle_tiles.append_array(
					hex_line(
						Vector2i(center.x - offset_neg, center.y - i), 
						Vector2i(center.x - i, center.y),
					)
				)
			5:
				# above
				triangle_tiles.append_array(
					hex_line(
						Vector2i(center.x + offset_pos, center.y - i),	
						Vector2i(center.x - offset_neg, center.y - i),
					)
				)

	


		if(direction == 0 or direction == 1): 
			triangle_tiles.append(Vector2i(center.x + i, center.y))

		if(direction == 3 or direction == 4): 
			triangle_tiles.append(Vector2i(center.x - i, center.y))

		if (center.y + i) % 2 == 0:
			offset_pos += 1
		# if (center.y + i) % 2 == 1:
		# 	offset_neg += 1
		if posmod(center.y + i, 2) == 1:
			offset_neg += 1
		
	triangle_tiles.append(center)
	return triangle_tiles

#triangle that expands from center with a radius
func get_centered_triangle_tiles(
	center: Vector2i,
	hex_radius: int,
	direction: int
) -> Array[Vector2i]:
	var triangle_tiles: Array[Vector2i] = []
	var center_cube := offset_to_cube(center)
	var flip_triangle := direction % 2 != 0

	for cell: Vector2i in get_hexagon_tiles(center, hex_radius):
		var delta := offset_to_cube(cell) - center_cube
		if flip_triangle:
			delta = -delta

		# Each inequality clips one side of the triangle.
		if (
			delta.x - delta.y <= hex_radius
			and delta.y - delta.z <= hex_radius
			and delta.z - delta.x <= hex_radius
		):
			triangle_tiles.append(cell)

	return triangle_tiles

func get_hexagon_tiles(center: Vector2i, hex_radius: int):
	var offset_pos = 0
	if (center.y) % 2 == 0:
		offset_pos = 1
	
	var offset_neg = 1
	if (center.y) % 2 == 0:
		offset_neg = 0

	var hexagon_tiles: Array[Vector2i] = []

	for i in range(1,hex_radius + 1):

		#below
		hexagon_tiles.append_array(
			hex_line(
				Vector2i(center.x - offset_neg, center.y + i), 
				Vector2i(center.x + offset_pos, center.y + i),
			)
		)

		# above
		hexagon_tiles.append_array(
			hex_line(
				Vector2i(center.x + offset_pos, center.y - i),	
				Vector2i(center.x - offset_neg, center.y - i),
			)
		)

		var temp_color = 7
		hexagon_tiles.append_array(
			hex_line(
				Vector2i(center.x - offset_neg, center.y + i), 
				Vector2i(center.x - i, center.y),
			)
		)
	
		hexagon_tiles.append_array(
			hex_line(
				Vector2i(center.x - offset_neg, center.y - i), 
				Vector2i(center.x - i, center.y),
			)
		)

		hexagon_tiles.append_array(
			hex_line(
				Vector2i(center.x + offset_pos, center.y + i), 
				Vector2i(center.x + i, center.y),
			)
		)

		hexagon_tiles.append_array(
			hex_line(
				Vector2i(center.x + offset_pos, center.y - i), 
				Vector2i(center.x + i, center.y),
			)
		)


		hexagon_tiles.append(Vector2i(center.x + i, center.y))
		hexagon_tiles.append(Vector2i(center.x - i, center.y))

		if (center.y + i) % 2 == 0:
			offset_pos += 1
		if posmod(center.y + i, 2) == 1:
			offset_neg += 1
		
	hexagon_tiles.append(center)
	return hexagon_tiles



func draw_hex_tile_line(a: Vector2i, b: Vector2i, tile_id: int) -> void:
	var cells = hex_line(a, b)
	for pos in cells:
		set_cell(pos, tile_id, Vector2i(0,0))


static func offset_to_cube(offset: Vector2i) -> Vector3i:
	var col = offset.x
	var row = offset.y

	# even-r conversion
	var x = col - ((row + (row & 1)) / 2)
	var z = row
	var y = -x - z

	return Vector3i(x, y, z)


# ------------------------------------------------
# Cube → Offset
# ------------------------------------------------
static func cube_to_offset(c: Vector3i) -> Vector2i:
	var x = c.x
	var z = c.z

	# even-r conversion
	var col = x + ((z + (z & 1)) / 2)
	var row = z

	return Vector2i(col, row)


# ------------------------------------------------
# Cube interpolation
# ------------------------------------------------
static func cube_lerp(a: Vector3, b: Vector3, t: float) -> Vector3:
	return a.lerp(b, t)


# ------------------------------------------------
# Cube rounding
# ------------------------------------------------
static func cube_round(c: Vector3) -> Vector3i:
	var rx = round(c.x)
	var ry = round(c.y)
	var rz = round(c.z)

	var dx = abs(rx - c.x)
	var dy = abs(ry - c.y)
	var dz = abs(rz - c.z)

	if dx > dy and dx > dz:
		rx = -ry - rz
	elif dy > dz:
		ry = -rx - rz
	else:
		rz = -rx - ry

	return Vector3i(rx, ry, rz)


# ------------------------------------------------
# Hex line generation (cube interpolation)
# ------------------------------------------------
static func hex_line(a: Vector2i, b: Vector2i) -> Array[Vector2i]:
	var results: Array[Vector2i] = []
	if(a.y == b.y):
		for i in range(abs(a.x - b.x) + 1):
			if(a.x > b.x):
				results.append(Vector2i(a.x - i, a.y))			
			else:
				results.append(Vector2i(a.x + i, a.y))
		return results

	var ac = offset_to_cube(a)
	var bc = offset_to_cube(b)

	var dist = max(abs(ac.x - bc.x), abs(ac.y - bc.y), abs(ac.z - bc.z))


	for i in range(dist + 1):
		var t = i / float(dist)
		var c = cube_round(cube_lerp(ac, bc, t))
		results.append(cube_to_offset(c))

	return results

func move_camera_to_core(camera_sequence: int = -1) -> void:
	var core := get_current_core()

	if not is_instance_valid(core):
		return

	update_selection_panel(core)

	await camera.zoom_to_global_position(
		core.global_position,
		0.6,
		camera_sequence
	)

func _on_next_pressed() -> void:
	var enemy_eye = false
	for p in pieces_container.get_children():
		if(p is EyePiece and p.owned_player != current_player):
			enemy_eye = true

	current_player = 2 if current_player == 1 else 1
	update_all_piece_vision()
	turn_menu.hide()
	save_offline_checkpoint()
	var camera_sequence: int = camera.begin_auto_camera_sequence()
	
	

	if player_last_moves.size() > 1:
		var enemy_index := 1 if current_player == 1 else 0
		var enemy_move: Piece = player_last_moves[enemy_index]
		if (
			is_instance_valid(enemy_move)
			and hasCellInVision(current_player, enemy_move.get_cur_pos())
		):
			await camera.zoom_to_global_position(
				enemy_move.global_position,
				camera.zoom.x,
				camera_sequence
			)

	# Return to this player's last move, or their core if they have not moved yet.
	var own_index := current_player - 1
	if own_index < player_last_moves.size():
		var own_move: Piece = player_last_moves[own_index]
		if is_instance_valid(own_move):
			await camera.zoom_to_global_position(
				own_move.global_position,
				camera.zoom.x,
				camera_sequence
			)
		else:
			await move_camera_to_core(camera_sequence)
	else:
		await move_camera_to_core(camera_sequence)

	update_turn_text()
	display_turn_message()


func save_offline_checkpoint(
	saved_player: int = -1,
	handoff_pending: bool = false,
	moved_piece: Piece = null
) -> void:
	if online_game or tutorial_mode or not game_setup_complete:
		return

	update_all_core_power_counts()
	if determine_winner() != 0:
		OfflineSave.clear_match()
		return

	var pieces: Array[Dictionary] = []
	for group in player_pieces:
		for piece: Piece in group:
			pieces.append({
				"id": piece.get_instance_id(),
				"kind": piece.get_script().resource_path.get_file(),
				"player": piece.owned_player,
				"cell": piece.get_cur_pos(),
				"scouted_by_opponent": piece.scouted_by_opponent,
				"earned_core_threat_points": piece.earned_core_threat_points,
				"direction": (
					piece.cur_direction
					if piece is TowerRotatePiece
					else 0
				),
			})

	var captures: Array = [[], []]
	for side in range(2):
		for record: Dictionary in player_captures[side]:
			var texture := record.get("texture") as Texture2D
			captures[side].append({
				"name": record.get("name", ""),
				"cell": record.get("cell", Vector2i.ZERO),
				"texture_path": texture.resource_path if texture != null else "",
			})

	var last_moves: Array[int] = [-1, -1]
	for side in range(mini(player_last_moves.size(), 2)):
		if is_instance_valid(player_last_moves[side]):
			last_moves[side] = player_last_moves[side].get_instance_id()

	if is_instance_valid(moved_piece):
		last_moves[moved_piece.owned_player - 1] = moved_piece.get_instance_id()

	var data: Dictionary = {
		"pieces": pieces,
		"captures": captures,
		"current_player": current_player if saved_player < 0 else saved_player,
		"turn": turn,
		"promotion_turns_remaining": promotion_turns_remaining,
		"promotion_has_been_claimed": promotion_has_been_claimed,
		"player_scores": player_scores.duplicate(),
		"player_scoring_moves": player_scoring_moves.duplicate(),
		"speed_bonus_available": speed_bonus_available,
		"use_legacy_promotions": use_legacy_promotions,
		"revive_reserves": revive_reserves.duplicate(true),
		"handoff_pending": handoff_pending,
		"play_vs_cpu": play_vs_cpu,
		"colors": GameColors.selected_color_indices.duplicate(),
		"map_id": map_id,
		"last_moves": last_moves,
		"last_capturers": last_capture_capturer_ids.duplicate(),
		"camera_position": camera.global_position,
		"camera_zoom": camera.zoom,
		"cpu": (
			cpu_player.export_save_state()
			if is_instance_valid(cpu_player)
			else {}
		),
	}

	var error = OfflineSave.write_match(data)
	if error != OK:
		push_error("Could not save offline match: " + error_string(error))
	
func _saved_piece_scenes() -> Dictionary:
	return {
		"Piece.gd": piece_scene,
		"CorePiece.gd": core_piece_scene,
		"EyePiece.gd": eye_piece_scene,
		"TowerRotatePiece.gd": tower_piece_scene,
		"HopPiece.gd": hop_piece_scene,
		"TriangleOddPiece.gd": triangle_odd_piece_scene,
		"TriangleEvenPiece.gd": triangle_even_piece_scene,
	}


func restore_offline_checkpoint(data: Dictionary) -> bool:
	var scenes := _saved_piece_scenes()
	var records: Array = data.get("pieces", [])
	var captures: Array = data.get("captures", [])

	if records.is_empty() or captures.size() != 2:
		return false
	if int(data.get("current_player", 0)) not in [1, 2]:
		return false

	# Validate before replacing any pieces.
	for record in records:
		if not record is Dictionary:
			return false
		if not scenes.has(record.get("kind", "")):
			return false
		if scenes[record["kind"]] == null:
			return false
		if int(record.get("player", 0)) not in [1, 2]:
			return false
		if not record.get("cell") is Vector2i:
			return false
		if not cell_in_board(record["cell"]):
			return false
		if not record.has("id"):
			return false
		if int(record.get("direction", -1)) not in range(6):
			return false

	for group in captures:
		if not group is Array:
			return false
		for record in group:
			if not record is Dictionary:
				return false
			var path := str(record.get("texture_path", ""))
			if not path.is_empty():
				if not path.begins_with("res://sprites/"):
					return false
				if not ResourceLoader.exists(path, "Texture2D"):
					return false

	game_setup_complete = false
	current_player = int(data["current_player"])
	turn = int(data.get("turn", 1))

	player_scores.assign(data.get("player_scores", [0, 0]))
	player_scoring_moves.assign(data.get("player_scoring_moves", [0, 0]))
	speed_bonus_available = bool(data.get("speed_bonus_available", false))

	promotion_turns_remaining = maxi(
		0,
		int(data.get("promotion_turns_remaining", PROMOTION_FIRST_TURN - 1))
	)
	promotion_has_been_claimed = bool(data.get("promotion_has_been_claimed", false))
	use_legacy_promotions = bool(data.get("use_legacy_promotions", true))
	revive_reserves = [{}, {}]

	var saved_reserves: Variant = data.get("revive_reserves", [])
	if saved_reserves is Array and saved_reserves.size() == 2:
		for side in range(2):
			if saved_reserves[side] is Dictionary:
				for kind: String in PROMOTION_CHOICES:
					var count := int(saved_reserves[side].get(kind, 0))
					if count > 0:
						revive_reserves[side][kind] = count


	for child in pieces_container.get_children():
		pieces_container.remove_child(child)
		child.queue_free()

	player_pieces = [[], []]
	var piece_map: Dictionary = {}
	var id_map: Dictionary = {}

	for record: Dictionary in records:
		var scene: PackedScene = scenes[record["kind"]]
		var piece := scene.instantiate() as Piece
		piece.owned_player = int(record["player"])
		piece.scouted_by_opponent = bool(record.get("scouted_by_opponent", false))
		piece.earned_core_threat_points = bool(record.get("earned_core_threat_points", false))
		player_pieces[piece.owned_player - 1].append(piece)
		pieces_container.add_child(piece)
		piece.setup(record["cell"], self)

		if piece is TowerRotatePiece:
			piece.cur_direction = int(record["direction"])
			piece.update_sprite_rotation()

		if piece is CorePiece:
			piece.cur_vision.clear()
		else:
			piece.cur_vision = piece.get_potential_vision(piece.get_cur_pos())

		var saved_id := int(record["id"])
		piece_map[saved_id] = piece
		id_map[saved_id] = piece.get_instance_id()

	player_last_moves.clear()
	for saved_id in data.get("last_moves", [-1, -1]):
		player_last_moves.append(piece_map.get(int(saved_id)) as Piece)

	last_capture_capturer_ids.clear()
	for saved_id in data.get("last_capturers", [-1, -1]):
		last_capture_capturer_ids.append(
			int(id_map.get(int(saved_id), -1))
		)

	player_captures = [[], []]
	for side in range(2):
		for child in capture_rows[side].get_children():
			capture_rows[side].remove_child(child)
			child.queue_free()

		for record: Dictionary in captures[side]:
			var path := str(record.get("texture_path", ""))
			var texture: Texture2D = null
			if not path.is_empty():
				texture = load(path) as Texture2D

			player_captures[side].append({
				"name": record.get("name", ""),
				"cell": record.get("cell", Vector2i.ZERO),
				"texture": texture,
			})

			var icon := TextureRect.new()
			icon.texture = texture
			icon.custom_minimum_size = Vector2.ONE * 32.0 * ui_scale
			icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			icon.modulate = GameColors.player_color(2 - side)
			icon.tooltip_text = str(record.get("name", ""))
			capture_rows[side].add_child(icon)

	if not use_legacy_promotions:
		if not has_lost_an_eye(1) and not has_lost_an_eye(2):
			promotion_turns_remaining = -1
		elif not promotion_has_been_claimed:
			promotion_turns_remaining = 0

	_refresh_promotion_marker()
	_refresh_capture_row_for_revives(1)
	_refresh_capture_row_for_revives(2)

	if is_instance_valid(cpu_player):
		cpu_player.import_save_state(data["cpu"], id_map, piece_map)

	update_all_piece_vision()
	update_all_core_power_counts()
	game_setup_complete = true
	NetworkManager.track_match(self)
	if not data.has("player_scores"):
		score_discoveries()

	update_core_power()
	update_turn_text()

	var core := get_current_core()
	if is_instance_valid(core):
		update_selection_panel(core)

	turn_menu.visible = (
		not play_vs_cpu
		and bool(data.get("handoff_pending", false))
	)
	settings_cover.hide()

	camera.interrupt_auto_camera()
	camera.global_position = data.get(
		"camera_position",
		board_center
	)
	var saved_zoom: Vector2 = data.get("camera_zoom", Vector2.ONE)
	camera.zoom = Vector2.ONE * clampf(saved_zoom.x, 0.4, 2.0)
	camera.rebuild_map_bounds()
	camera.force_update_scroll()
	board_effects.start_resumed_game()

	if is_instance_valid(cpu_player):
		if current_player == cpu_player.player_number:
			cpu_turn_in_progress = true
			call_deferred("_continue_cpu_turn")
		else:
			cpu_player.call_deferred("start_pondering")

	return true

var replaying_online := false
var waiting_online: AcceptDialog

func _on_recovery_status(active: bool) -> void:
	if not game_setup_complete or online_disconnected or match_winner != 0:
		return
	if active:
		if is_instance_valid(waiting_online):
			waiting_online.hide()
		return
	deselect_all_pieces()
	if not is_instance_valid(waiting_online):
		waiting_online = AcceptDialog.new()
		waiting_online.title = "Game paused"
		waiting_online.dialog_text = "Waiting for your opponent to reconnect.\n You can also return to the menu and resume later."
		waiting_online.ok_button_text = "Return to Menu"
		waiting_online.exclusive = true
		add_child(waiting_online)
		waiting_online.confirmed.connect(_return_from_disconnected_match)
		waiting_online.close_requested.connect(_return_from_disconnected_match)
	if not waiting_online.visible:
		waiting_online.popup_centered()

func _restore_online_actions() -> bool:
	replaying_online = true
	for event in NetworkManager.replay_events:
		if not _restore_action(event):
			replaying_online = false
			return false
	NetworkManager.replay_events.clear()
	replaying_online = false
	update_all_piece_vision()
	_refresh_score_text()
	update_all_core_power_counts()
	var winner := determine_winner()
	if winner != 0:
		display_winner(winner)
	return true

func _restore_action(event: Dictionary) -> bool:
	var owner := int(event.from_player)

	if owner != current_player:
		return false

	var p: Dictionary = event.payload

	if p.action == "rotate":
		var origin := Vector2i(
			int(p.from[0]),
			int(p.from[1])
		)

		var piece := get_enemy_piece_at_cell(origin, owner)

		if not piece is TowerRotatePiece:
			return false

		var tower := piece as TowerRotatePiece

		tower.cur_direction = int(p.direction)
		tower.update_sprite_rotation()
		tower.draw_vision_change()

		update_all_piece_vision()
		return true

	if p.action != "move" and p.action != "revive":
		return false

	var result := _apply_online_action(p, owner)

	if not is_instance_valid(result):
		return false

	score_discoveries()
	score_core_threats(current_player)

	if player_last_moves.size() < 2:
		player_last_moves.append(result)
	else:
		player_last_moves[current_player - 1] = result

	current_player = 3 - current_player

	update_all_piece_vision()
	update_all_core_power_counts()

	return true


func _apply_online_action(
	payload: Dictionary,
	owner: int
) -> Piece:
	if owner != current_player:
		return null

	var origin_data: Variant = payload.get("from", [])

	if not origin_data is Array or origin_data.size() != 2:
		return null

	var origin := Vector2i(
		int(origin_data[0]),
		int(origin_data[1])
	)

	if not cell_in_board(origin):
		return null

	var piece := get_enemy_piece_at_cell(origin, owner)

	if not is_instance_valid(piece):
		return null

	var action := str(payload.get("action", ""))

	if action != "move" and action != "revive":
		return null

	var is_revive := action == "revive"
	var has_movement := payload.has("to")

	if not has_movement and not is_revive:
		return null

	var kind := str(payload.get("kind", ""))

	if is_revive:
		if not piece is HopPiece:
			return null

		if not has_lost_an_eye(owner):
			return null

		if promotion_turns_remaining != 0:
			return null

		if not PROMOTION_CHOICES.has(kind):
			return null

		if kind == "HopPiece.gd":
			return null

		var reserve: Dictionary = revive_reserves[owner - 1]

		if int(reserve.get(kind, 0)) <= 0:
			return null

	if has_movement:
		var target_data: Variant = payload.get("to", [])

		if not target_data is Array or target_data.size() != 2:
			return null

		var target := Vector2i(
			int(target_data[0]),
			int(target_data[1])
		)

		if not cell_in_board(target):
			return null

		if not is_walkable_cell(target):
			return null

		if friendlyPieceExistsAtCell(owner, target):
			return null

		if is_revive:
			var zone := get_surrounding_cells(board_center)
			zone.append(board_center)

			if zone.has(origin):
				return null

			if not zone.has(target):
				return null

			var flake := piece as HopPiece

			if not flake.generate_possible_moves(origin).has(target):
				return null

		piece.move_piece(target)
		piece.draw_vision_change()

	else:
		if not _can_revive_now(piece):
			return null

		record_scoring_move(owner)

	if is_revive:
		return _commit_revive(piece, kind)

	if promotion_turns_remaining > 0:
		promotion_turns_remaining -= 1
		_refresh_promotion_marker()

	return piece

func _on_network_game_message(
	payload: Variant,
	from_player: int
) -> void:
	if online_disconnected:
		return

	if not online_game or not payload is Dictionary:
		return

	if from_player == local_player:
		return

	if from_player != current_player:
		_end_disconnected_match(
			"Move arrived during a turn transition. Resume to synchronize."
		)
		return

	match payload.get("action", ""):
		"move", "revive":
			var result := _apply_online_action(
				payload,
				from_player
			)

			if not is_instance_valid(result):
				_end_disconnected_match(
					"Invalid online move or revive. Resume to synchronize."
				)
				return

			# The revive and cooldown were already processed.
			await end_turn(result, true)

		"rotate":
			var from_data: Variant = payload.get("from", [])

			if not from_data is Array or from_data.size() != 2:
				return

			var from_cell := Vector2i(
				int(from_data[0]),
				int(from_data[1])
			)

			if not cell_in_board(from_cell):
				return

			var piece := get_enemy_piece_at_cell(
				from_cell,
				from_player
			)

			if not piece is TowerRotatePiece:
				return

			var direction := int(payload.get("direction", -1))

			if direction < 0 or direction > 5:
				return

			var tower := piece as TowerRotatePiece

			tower.cur_direction = direction
			tower.update_sprite_rotation()
			tower.draw_vision_change()

func _on_opponent_disconnected() -> void:
	_end_disconnected_match( 
		"Your opponent left the match.\nYou win!",
		true
	)


func _on_connection_closed() -> void:
	_end_disconnected_match(
		"Connection lost. Return to the menu and resume the online game."
	)


func _on_online_network_error(message: String) -> void:
	_end_disconnected_match(
		"An online connection error occurred:\n" + message
	)


func _end_disconnected_match(
	message: String,
	opponent_left: bool = false
) -> void:
	if not online_game or online_disconnected:
		return

	online_disconnected = true

	if is_instance_valid(waiting_online):
		waiting_online.hide()
		waiting_online.queue_free()
		waiting_online = null

	camera.interrupt_auto_camera()
	deselect_all_pieces()
	clear_captures()
	NetworkManager.leave_room()

	# Preserve an existing result if the match already finished.
	if match_winner != 0:
		return

	var title := "Match Disconnected"

	if opponent_left:
		display_winner(local_player)
		title = "You Win!"
		win_label.text = "You Win!\nOpponent left the match."

	call_deferred("_show_disconnect_dialog", message, title)


func _show_disconnect_dialog(
	message: String,
	title: String = "Match Disconnected"
) -> void:
	if not is_inside_tree():
		return

	var dialog := AcceptDialog.new()
	dialog.title = title
	dialog.dialog_text = message
	dialog.ok_button_text = "Return to Main Menu"
	dialog.exclusive = true
	add_child(dialog)

	dialog.confirmed.connect(_return_from_disconnected_match)
	dialog.close_requested.connect(_return_from_disconnected_match)
	dialog.popup_centered()

func _return_from_disconnected_match() -> void:
	NetworkManager.leave_room()
	get_tree().call_deferred(
		"change_scene_to_file",
		"res://menus/main_menu.tscn"
	)

func _on_stay_button_pressed() -> void:
	update_turn_text()
	update_all_piece_vision()
	turn_menu.hide()
	save_offline_checkpoint()

const CAPTURE_POINTS_PER_VALUE := 10
const UPSET_POINTS_PER_VALUE := 5
const CORE_THREAT_POINTS := 25
const DISCOVERY_POINTS := 2
const WIN_POINTS := 250
const MAX_SPEED_BONUS := 200
const SPEED_PENALTY_PER_MOVE := 5

var player_scores: Array[int] = [0, 0]
var player_scoring_moves: Array[int] = [0, 0]
var speed_bonus_available := true
var displayed_core_count := 0


func record_scoring_move(owner: int) -> void:
	if game_setup_complete and not tutorial_mode:
		player_scoring_moves[owner - 1] += 1


func score_capture(attacker: Piece, victim: Piece) -> void:
	if tutorial_mode or not game_setup_complete:
		return

	var captured_value := int(victim.piece_value)
	var value_difference := maxi(0, captured_value - int(attacker.piece_value))
	var points := captured_value * CAPTURE_POINTS_PER_VALUE
	points += value_difference * UPSET_POINTS_PER_VALUE
	player_scores[attacker.owned_player - 1] += points
	_refresh_score_text()


func score_discoveries(award_points: bool = true) -> void:
	for owner in [1, 2]:
		var opponent := 3 - int(owner)
		for enemy: Piece in player_pieces[opponent - 1]:
			if enemy.scouted_by_opponent:
				continue
			if hasCellInVision(owner, enemy.get_cur_pos()):
				enemy.scouted_by_opponent = true
				if award_points:
					player_scores[owner - 1] += DISCOVERY_POINTS


func score_core_threats(owner: int) -> void:
	var enemy_core: CorePiece = null
	for enemy: Piece in player_pieces[2 - owner]:
		if enemy is CorePiece:
			enemy_core = enemy as CorePiece
			break

	if enemy_core == null:
		return

	var target := enemy_core.get_cur_pos()
	if not hasCellInVision(owner, target):
		return

	# Use the same attack rules as highlight_core_attackers().
	regenerate_all_piece_moves(owner, true, false)
	for attacker: Piece in player_pieces[owner - 1]:
		if attacker.earned_core_threat_points:
			continue

		var threatens := attacker.cur_moves.has(target)
		if attacker is TowerRotatePiece:
			threatens = (attacker as TowerRotatePiece).can_attack_cell_after_any_rotation(target)

		if threatens:
			attacker.earned_core_threat_points = true
			player_scores[owner - 1] += CORE_THREAT_POINTS

@onready var music_player: AudioStreamPlayer2D = $"../AudioStreamPlayer2D"
@onready var game_sounds: AudioStreamPlayer =$"../GameSounds"

const PLAYER_MOVE_SOUND = preload("res://audio/firsttake.wav")
const PLAYER_CAPTURE_SOUND = preload("res://audio/Capture2.wav")
const CORE_ATTACK_SOUND = preload("res://audio/core_attack.wav")
const ENEMY_MOVE_SOUND = preload("res://audio/EnemyMove.wav")
const ENEMY_SPOTTED_SOUND = preload("res://audio/Capture1.wav")
const ENEMY_CAPTURE_SOUND = preload("res://audio/enemy_capture.wav")


var sound_queue: Array[AudioStream] = []

func play_discovery_sound() -> void:
	var discovery := AudioStreamPlayer.new()
	discovery.stream = ENEMY_SPOTTED_SOUND
	discovery.bus = game_sounds.bus
	discovery.volume_db = game_sounds.volume_db
	add_child(discovery)
	discovery.finished.connect(discovery.queue_free)
	discovery.play()

func queue_game_sound(sound: AudioStream, clearQueue: bool = false) -> void:
	if sound == CORE_ATTACK_SOUND:
		# Core warnings immediately replace pending and playing move effects.
		sound_queue.clear()
		game_sounds.stop()
		game_sounds.stream = sound
		game_sounds.play()
		if not game_sounds.finished.is_connected(_play_next_sound):
			game_sounds.finished.connect(_play_next_sound)
		return

	if clearQueue:
		# Preserve any core warning waiting in the queue.
		sound_queue = sound_queue.filter(
			func(queued: AudioStream) -> bool:
				return queued == CORE_ATTACK_SOUND
		)

		# Let a core warning finish before playing other effects.
		if not (
			game_sounds.playing
			and game_sounds.stream == CORE_ATTACK_SOUND
		):
			game_sounds.stop()

	sound_queue.append(sound)

	if not game_sounds.finished.is_connected(_play_next_sound):
		game_sounds.finished.connect(_play_next_sound)

	if not game_sounds.playing:
		_play_next_sound()	

func _play_next_sound() -> void:
	if sound_queue.is_empty():
		return
	game_sounds.stop()
	game_sounds.stream = sound_queue.pop_front()
	game_sounds.play()


func _on_pause_pressed() -> void:
	update_pause_match_info()
	settings_cover.visible = true

func update_pause_match_info() -> void:
	var info := settings_cover.get_node(
		"PausePanel/MarginContainer/VBoxContainer/MatchInfo"
	) as Label

	var map_name := map_id.capitalize()
	var mode_text := "Pass and Play"

	if tutorial_mode:
		map_name = "Tutorial"
		mode_text = "Tutorial"
	elif online_game:
		mode_text = "Online Multiplayer"
	elif is_instance_valid(cpu_player):
		var difficulty_names := [
			"Very Easy",
			"Easy",
			"Normal",
			"Hard",
			"Very Hard",
			"Expert",
		]

		var index := clampi(
			cpu_player.difficulty - 1,
			0,
			difficulty_names.size() - 1
		)

		mode_text = "CPU: " + difficulty_names[index]

	info.text = "Map: %s\n%s" % [map_name, mode_text]	

func _on_continue_pressed() -> void:
	settings_cover.visible = false

# func _on_check_button_toggled(toggled_on: bool) -> void:
# 	if toggled_on:
# 		music_player.play()
# 	else:
# 		music_player.stop()

func _on_settings_pressed() -> void:
	if get_tree().current_scene.has_node("SettingsOverlay"):
		return

	var settings := preload("res://menus/settings_menu.tscn").instantiate()
	settings.name = "SettingsOverlay"
	get_tree().current_scene.add_child(settings)


func _on_quit_pressed() -> void:
	if online_game:
		online_disconnected = true
		NetworkManager.leave_room()

	if is_instance_valid(cpu_player):
		cpu_player.cancel_search()

	camera.interrupt_auto_camera()
	get_tree().change_scene_to_file("res://menus/main_menu.tscn")


const CORE_CAPTURE_ENDGAME_PIECES := 3
