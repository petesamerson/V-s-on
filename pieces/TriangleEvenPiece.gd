extends Piece
class_name TriangleEvenPiece

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	pass # Replace with function body.


# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta: float) -> void:
	pass

func setup(inital_pos: Vector2i, b: TileMapLayer) -> void:
	sprite.texture = preload("res://sprites/triangle_piece.png")

	vision_range = 4
	piece_value = 5
	super.setup(inital_pos, b)

func get_potential_vision(new_pos: Vector2i) -> Array[Vector2i]:
	var visible: Array[Vector2i] = []
	for cell in board.get_centered_triangle_tiles(new_pos, vision_range, 1):
		if board.can_see_cell(new_pos, cell):
			visible.append(cell)
	return visible


func on_clicked() -> void:
	if not can_control_piece():
		return
	if(owned_player != board.current_player):
		return
	if(position == null or board == null):
		return
	if(board.current_player != owned_player):
		return
	var cell = board.local_to_map(position)  # current tile cell
	old_selected_tile_ids = []
	if(selected):
		selected = false
		update_piece_color()
		board.deselect_all_pieces([self])
	else:
		highlight_vision_range()
		generate_possible_moves(cell)
		for potential_move in cur_moves: 
			old_selected_tile_ids.append(board.get_cell_source_id(potential_move))
			if(owned_player == 2):
				board.set_cell(potential_move,Tiles.RED, Vector2i(0,0))
			else:
				board.set_cell(potential_move, Tiles.LIGHT_BLUE, Vector2i(0,0))

		selected = true
		update_piece_color()
		board.deselect_all_pieces([self])
		update_capture_on_board()

func generate_possible_moves(cur_location: Vector2i) -> Array[Vector2i]:
	cur_moves = []
	for i in range(3):
		var raw_moves = board.get_line_from_center(cur_location, 1 + i*2, move_range)
		for move in raw_moves:
			if board.move_visible_and_unoccupied(move,cur_location,self):
				cur_moves.append(move)
	return cur_moves

func getTypeString() -> String:
	return "Trihex";

func getTypedDescription() -> String:
	return "This piece can move in the 3 directions its triangle points to"