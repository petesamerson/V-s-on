extends Node

enum Step { ZOOM, SELECT, MOVE, APPROACH, LOSS, SELECT_FLAKE, HOP, REVIVE, FIND, CAPTURE, WIN, DONE }

@onready var board: Board = $"../Board"
@onready var panel: PanelContainer = $"../TurnLayer/TutorialPanel"
@onready var instructions: Label = $"../TurnLayer/TutorialPanel/Instructions"

var current_step := Step.ZOOM
var flake: HopPiece
var target: Vector2i
var ring := Line2D.new()


func _ready() -> void:
	panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	panel.grow_vertical = Control.GROW_DIRECTION_END
	panel.offset_top = 16
	panel.offset_bottom = 16
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	instructions.mouse_filter = Control.MOUSE_FILTER_IGNORE
	instructions.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER

	get_viewport().size_changed.connect(_layout)
	_layout()

	board.tutorial_tap_filter = _allow_tap
	board.camera.connect("player_zoomed", _zoomed)
	board.tutorial_piece_selected.connect(_selected)
	board.tutorial_turn_completed.connect(_turn)

	ring.width = 5
	ring.default_color = Color.WHITE
	ring.z_index = 10
	ring.closed = true

	for i in range(48):
		ring.add_point(Vector2.RIGHT.rotated(TAU * i / 48.0) * 48.0)

	var guide := Node2D.new()
	board.add_child(guide)
	guide.add_child(ring)
	ring.hide()

	_prompt(Step.ZOOM, "Try zooming. Scroll up or spread two fingers to zoom in. Scroll down or pinch to zoom out.")


func _layout() -> void:
	var width := clampf(get_viewport().get_visible_rect().size.x * 0.56, 240.0, 540.0)
	instructions.custom_minimum_size.x = width
	panel.offset_left = -width / 2
	panel.offset_right = width / 2
	panel.reset_size()


func _prompt(step: Step, text: String) -> void:
	current_step = step
	instructions.text = text
	panel.reset_size()


func _allow_tap(cell: Vector2i) -> bool:
	match current_step:
		Step.ZOOM, Step.LOSS, Step.DONE:
			return false

		Step.SELECT_FLAKE:
			return cell == flake.get_cur_pos()

		Step.HOP:
			return cell == target

		Step.REVIVE:
			return cell == target and board.revive_icons.has(cell)

	return true


func _mark(cell: Vector2i) -> void:
	ring.position = board.map_to_local(cell)
	ring.show()


func _zoomed() -> void:
	if current_step == Step.ZOOM and board.game_setup_complete:
		_prompt(Step.SELECT, "Select one of your blue pieces. Zoom out if you need a wider view.")


func _selected(piece: Piece) -> void:
	if current_step == Step.SELECT:
		_prompt(Step.MOVE, "Tap a marked tile to move. Explore until you see a red piece.")

	elif current_step == Step.SELECT_FLAKE and piece == flake:
		_mark(target)
		_prompt(Step.HOP, "Flakes hop two tiles. Tap the white ring in the glowing center zone.")


func _lose_eye() -> void:
	var eye: EyePiece

	for piece: Piece in board.player_pieces[0]:
		if piece is EyePiece:
			eye = piece
			if not piece.moving:
				break

	if eye == null:
		_prompt(Step.WIN, "Capture the enemy core or remove all its power.")
		return

	# Allow the player to watch their first capture.
	_prompt(Step.LOSS, "Nice work! You captured your first enemy piece.")

	await get_tree().create_timer(2.0).timeout

	# Move the camera to the Eye.
	_mark(eye.get_cur_pos())

	board.camera.interrupt_auto_camera()
	board.camera.global_position = board.to_global(ring.position)
	board.camera.force_update_scroll()

	_prompt(Step.LOSS, "Now watch what happens when an enemy captures your Eye.")

	await get_tree().create_timer(2.0).timeout

	# Simulate the enemy capturing the Eye.
	board.tutorial_revive_active = true
	board._refresh_promotion_marker()

	board.remove_piece(eye, 2)
	board.update_all_piece_vision()
	board.update_core_power()
	board._refresh_promotion_marker()

	ring.hide()

	# Allow the Eye destruction animation to play.
	await get_tree().create_timer(3.0).timeout

	_prompt(Step.LOSS, "Losing your first Eye unlocks Revive. Trade a Flake for a lost piece.")

	# Give the player time to read the explanation.
	await get_tree().create_timer(3.0).timeout

	_guide_revive()



func _guide_revive() -> void:
	board._refresh_revive_action_icon()

	for piece: Piece in board.player_pieces[0]:
		if board._can_revive_now(piece):
			target = piece.get_cur_pos()
			_mark(target)
			_prompt(Step.REVIVE, "Tap the Revive icon on the circled Flake to replace it with your lost Eye.")
			return

	if _find_hop():
		_mark(flake.get_cur_pos())
		_prompt(Step.SELECT_FLAKE, "Select the Flake in the white ring. Zoom out to find it near the center.")
	else:
		_mark(board.board_center)
		_prompt(Step.APPROACH, "Move a Flake toward the white ring. The center and its six neighbors form the revive zone.")


func _find_hop() -> bool:
	var zone := board.get_surrounding_cells(board.board_center)
	zone.append(board.board_center)

	for piece: Piece in board.player_pieces[0]:
		if piece is HopPiece:
			for cell in piece.generate_possible_moves(piece.get_cur_pos()):
				if zone.has(cell) and board.get_enemy_piece_at_cell(cell, 2) == null:
					flake = piece
					target = cell
					return true

	return false


func _turn() -> void:
	if current_step in [Step.DONE, Step.LOSS]:
		return

	var winner := board.determine_winner()

	if winner != 0:
		_prompt(Step.DONE, "Tutorial complete! You won." if winner == 1 else "Your core lost power. Restart to try again.")
		board.display_winner(winner)
		return

	if current_step == Step.REVIVE:
		if not (board.get_enemy_piece_at_cell(target, 1) is EyePiece):
			return

		board.tutorial_tap_filter = Callable()
		board.tutorial_revive_active = false
		ring.hide()

		_prompt(Step.WIN, "Eye restored! Capture the enemy core or remove its power. Keep yours powered.")
		return

	if current_step in [Step.APPROACH, Step.HOP]:
		_guide_revive()
		return

	if current_step in [Step.WIN, Step.SELECT_FLAKE]:
		return

	if not board.player_captures[0].is_empty():
		_lose_eye()
		return

	for enemy: Piece in board.player_pieces[1]:
		if board.hasCellInVision(1, enemy.get_cur_pos()):
			_prompt(Step.CAPTURE, "Select a blue piece that can reach a red piece, then tap the attack icon.")
			return

	_prompt(Step.FIND, "Move your pieces to bring a red piece into view.")