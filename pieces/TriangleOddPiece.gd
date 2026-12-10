extends Piece
class_name TriangleOddPiece

func _ready() -> void:
	pass

func _process(delta: float) -> void:
	pass


func setup(inital_pos: Vector2i, b: TileMapLayer):
	vision_range = 4

	sprite.texture = preload("res://sprites/triangle_piece.png")
	piece_value = 5

	super.setup(inital_pos, b)

func get_potential_vision(new_pos: Vector2i) -> Array[Vector2i]:
	var visible: Array[Vector2i] = []
	for cell in board.get_centered_triangle_tiles(new_pos, vision_range, 0):
		if board.can_see_cell(new_pos, cell):
			visible.append(cell)
	return visible

func on_clicked() -> void:
	if not can_control_piece():
		return
	if board == null or position == null:
		return
	if owned_player != board.current_player:
		return

	highlight_vision_range()

	var cell: Vector2i = board.local_to_map(position)
	print("Current cell:", cell , "selected", selected)

	if selected:
		selected = false
		board.deselect_all_pieces([self])
		update_piece_color()
		return

	old_selected_tile_ids.clear()
	generate_possible_moves(cell)

	for potential_move in cur_moves:
		old_selected_tile_ids.append(board.get_cell_source_id(potential_move))
		var highlight = Tiles.RED if owned_player == 2 else Tiles.LIGHT_BLUE
		board.set_cell(potential_move, highlight, Vector2i.ZERO)

	selected = true
	update_piece_color()
	board.deselect_all_pieces([self])
	update_capture_on_board()

func generate_possible_moves(cur_location: Vector2i) -> Array[Vector2i]:
	cur_moves = []
	for direction in range(3):
		var raw_moves = board.get_line_from_center(cur_location, direction * 2, move_range)
		for move in raw_moves:
			if board.move_visible_and_unoccupied(move,cur_location,self):
				cur_moves.append(move)
	return cur_moves

func getTypeString() -> String:
	return "Trihex";

func getTypedDescription() -> String:
	return "This piece can move in the 3 directions its triangle points to"
