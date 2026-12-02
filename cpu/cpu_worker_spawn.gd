extends RefCounted
const Model = preload("res://cpu/cpu_worker_model.gd")

var models: Array[Dictionary] = []
var sightings: Dictionary = {}
var forecast: Dictionary = {}
var confidence: float = 1.0

func select_search_spawn(board: Model.DataBoard, player: int) -> Dictionary:
	var active: Dictionary = {}
	var best: Dictionary = {}

	for model in models:
		var center: Vector2i = model["center"]

		if board.hasCellInVision(player, center):
			model["inspected"] = true
			model["searching"] = false
			continue

		if model.get("inspected", false):
			continue

		if model.get("searching", false):
			active = model

		if best.is_empty() or float(model["weight"]) > float(best["weight"]):
			best = model

	if not active.is_empty():
		return active

	if not best.is_empty():
		best["searching"] = true

	return best

func initialize(board: Model.DataBoard, player: int) -> void:
	models.clear()
	sightings.clear()
	forecast.clear()

	var own_core: Model.DataCorePiece = null

	for node in board.player_pieces[player - 1]:
		if node is Model.DataCorePiece:
			own_core = node as Model.DataCorePiece
			break

	if own_core == null:
		return

	var centers: Array[Vector2i] = (
		board.get_possible_spawn_locations()
	)
	var own_index: int = centers.find(own_core.get_cur_pos())

	if own_index < 0:
		return

	var candidates: Array[int] = []
	var spawn_count := centers.size()

	if spawn_count == 6:
		for offset in [2, 3, 4]:
			candidates.append((own_index + offset) % spawn_count)
	elif spawn_count >= 2 and spawn_count <= 5:
		for index in range(spawn_count):
			if index != own_index:
				candidates.append(index)
	else:
		push_error("Unsupported spawn count for CPU: %d" % spawn_count)
		return

	for index in candidates:
		var center: Vector2i = centers[index]

		models.append({
			"center": center,
			"layout": _make_layout(board, center),
			"weight": 1.0 / float(candidates.size()),
		})


func _make_layout(
	board: Model.DataBoard,
	center: Vector2i
) -> Dictionary:
	var layout: Dictionary = {}

	layout[center] = "core"
	layout[center + Vector2i(-1, 0)] = "eye"
	layout[center + Vector2i(1, 0)] = "eye"

	for direction in range(6):
		var outer: Array[Vector2i] = (
			board.get_line_from_center(center, direction, 3)
		)
		layout[outer.back()] = "hop"

		var inner: Array[Vector2i] = (
			board.get_line_from_center(center, direction, 2)
		)

		layout[inner[2]] = (
			"triangle_odd"
			if direction % 2 == 0
			else "triangle_even"
		)

		var adjacent: Array[Vector2i] = (
			board.get_line_from_center(
				center, (direction + 1) % 6, 2
			)
		)

		var cross_line: Array[Vector2i] = board.hex_line(
			inner.back(),
			adjacent.back()
		)

		layout[cross_line[cross_line.size() / 2]] = "tower"

	return layout


func _kind(piece: Model.DataPiece) -> String:
	if piece is Model.DataCorePiece:
		return "core"
	if piece is Model.DataEyePiece:
		return "eye"
	if piece is Model.DataHopPiece:
		return "hop"
	if piece is Model.DataTriangleOddPiece:
		return "triangle_odd"
	if piece is Model.DataTriangleEvenPiece:
		return "triangle_even"
	if piece is Model.DataTowerRotatePiece:
		return "tower"

	return "unknown"


func observe(
	board: Model.DataBoard,
	player: int,
	level: int,
	turn_number: int
) -> void:
	forecast.clear()

	if level < 4:
		return

	var opponent: int = 2 if player == 1 else 1

	for node in board.player_pieces[opponent - 1]:
		var enemy := node as Model.DataPiece

		if enemy == null:
			continue

		var cell := enemy.get_cur_pos()

		if not board.hasCellInVision(player, cell):
			continue

		var enemy_id: int = enemy.get_instance_id()

		if not sightings.has(enemy_id):
			sightings[enemy_id] = {
				"cell": cell,
				"kind": _kind(enemy),
				"turn": turn_number,
			}

	var total_weight: float = 0.0

	for model in models:
		var weight: float = 1.0
		var layout: Dictionary = model["layout"]

		if level >= 5:
			for observation in sightings.values():
				var first_turn: int = int(observation["turn"])

				if first_turn > 5:
					continue

				var reliability: float = pow(
					0.65,
					float(first_turn - 1)
				)

				var expected_kind: String = str(
					layout.get(observation["cell"], "")
				)

				if expected_kind == str(observation["kind"]):
					var strength: float = (
						1.4 if level >= 6 else 0.8
					)
					weight *= 1.0 + strength * reliability
				else:
					weight *= 1.0 - 0.15 * reliability

		model["weight"] = weight
		total_weight += weight

	if total_weight <= 0.0:
		return

	confidence = pow(
		0.88,
		float(maxi(turn_number - 1, 0))
	)

	for model in models:
		model["weight"] = float(model["weight"]) / total_weight

		var layout: Dictionary = model["layout"]
		var probability: float = float(model["weight"])

		for cell in layout:
			if not board.cell_in_board(cell):
				continue
			if board.hasCellInVision(player, cell):
				continue

			forecast[cell] = (
				float(forecast.get(cell, 0.0))
				+ probability
			)


func vision_bonus(vision: Array[Vector2i]) -> float:
	var information: float = 0.0

	for cell in vision:
		information += float(forecast.get(cell, 0.0))

	return information * 10.0 * confidence


func _distance(a: Vector2i, b: Vector2i) -> int:
	var first := Model.DataBoard.offset_to_cube(a)
	var second := Model.DataBoard.offset_to_cube(b)

	return maxi(
		maxi(
			abs(first.x - second.x),
			abs(first.y - second.y)
		),
		abs(first.z - second.z)
	)


func score_move(
	piece: Model.DataPiece,
	old_position: Vector2i,
	destination: Vector2i,
	board: Model.DataBoard
) -> float:
	if models.is_empty():
		return 0.0

	var value: float = maxf(1.0, float(piece.piece_value))
	var cheap_scout: float = 1.0 / (1.0 + value * 0.75)

	var vision: Array[Vector2i] = piece.get_potential_vision(
		destination
	)

	var approach: float = 0.0

	for model in models:
		var center: Vector2i = model["center"]

		if board.hasCellInVision(piece.owned_player, center):
			continue

		approach += (
			float(model["weight"])
			* float(
				_distance(old_position, center)
				- _distance(destination, center)
			)
		)

	var old_exposure: float = 0.0
	var new_exposure: float = 0.0

	for cell in forecast:
		var probability: float = float(forecast[cell])

		old_exposure = maxf(
			old_exposure,
			probability * maxf(
				0.0,
				1.0 - float(_distance(old_position, cell)) / 3.0
			)
		)

		new_exposure = maxf(
			new_exposure,
			probability * maxf(
				0.0,
				1.0 - float(_distance(destination, cell)) / 3.0
			)
		)

	var reward: float = (
		vision_bonus(vision)
		+ approach * 12.0 * confidence
	) * cheap_scout

	var uncertainty_cost: float = (
		maxf(new_exposure - old_exposure, 0.0)
		* value * value
		* 3.0
		* confidence
	)

	return clampf(reward - uncertainty_cost, -120.0, 120.0)
