extends Node
class_name CPUPlayer

const CORE_CAPTURE_ENDGAME_PIECES := 3

const EYE_MOVE_ENDGAME_PIECES_LEFT := 6
const EYE_MOVE_ENDGAME_BONUS := 45.0
const EYE_RECAPTURE_BONUS := 1200.0

const CORE_MOVE_ENDGAME_PIECES_LEFT := 4
const CORE_MOVE_ENDGAME_BONUS := 60.0

const SCOUT_APPROACH_WEIGHT := 12.0
const SCOUT_REVEAL_WEIGHT := 180.0
const TOWER_SCOUT_MULTIPLIER := 2.5
const VISIBLE_ATTACK_WEIGHT := 1.5

const HOP_CATCH_UP_BONUS := 50.0
const MAX_HOP_CATCH_UP_BONUS := 3
const EARLY_GAME_CAPTURE_LIMIT := 4
const EARLY_HOP_MOVE_BONUS := 1200.0
const EARLY_HOP_SCOUT_MULTIPLIER := 7.5

var early_hop_move_count := 0
var early_tower_move_count := 0

const RECAPTURE_BONUS = 500.0
const UNGUARDED_EYE_THREAT_PENALTY := 350.0
const LOW_VALUE_EYE_CAPTURE_BONUS := 250.0

var next_scout_piece_type := "hop"

const CORE_GUARD_CAPTURE_BONUS_PER_HEX := 80.0
const MIN_EARLY_CORE_SUPPORT := 4
const CORE_SUPPORT_ENDGAME_CAPTURE_COUNT := 27

var cpu_cover_counts: Dictionary = {}
var cpu_cover_by_piece: Dictionary = {}

var capture_danger: Dictionary = {}
var recent_moves: Array[Dictionary] = []

var stationary_exposure: Dictionary = {}

@export var player_number: int = 2
@export_range(1,6) var difficulty: int = 5

const SpawnKnowledge = preload("res://cpu/cpu_spawn_knowledge.gd")
var spawn_knowledge = SpawnKnowledge.new()

var seen_by_player = false

var board: Board
var last_moved_piece: Piece
var recent_piece_ids: Array[int] = []
var moved_piece_ids: Dictionary = {}
var rng := RandomNumberGenerator.new()

var enemy_last_seen: Dictionary = {}
var cpu_turn_count := 0
var enemy_last_seen_turn: Dictionary = {}
var observed_enemy_capture_count := 0
var last_enemy_capturer_id := -1

var cpu_slice_started_us: int = 0

func setup(game_board: Board) -> void:
	print("cpu created with difficulty " + str(difficulty))
	rng.randomize()
	board = game_board

func choose_safe_revive_flake(
	preferred: Piece,
	claim_cells: Array[Vector2i]
) -> Piece:
	var job := WorkerJob.new()
	job.prepare(self)

	var model = job.engine.board
	var opponent := 3 - player_number
	model.current_player = opponent
	model.refresh_vision()
	model.regenerate_all_piece_moves(opponent, true)

	var chosen: Piece = null
	for ally: Piece in board.player_pieces[player_number - 1]:
		if not ally is HopPiece:
			continue

		var cell := ally.get_cur_pos()
		if not claim_cells.has(cell):
			continue
		if job.engine.is_move_threatened(cell):
			continue

		if chosen == null or ally == preferred:
			chosen = ally
		if ally == preferred:
			break

	model.dispose()
	return chosen

const WorkerJob = preload("res://cpu/cpu_worker_job.gd")
var _cpu_thread: Thread

const Cancellation = preload("res://cpu/cpu_cancellation.gd")

var _cancellation: Cancellation
var _search_cancelled: bool = false
var _ponder_thread: Thread
var _ponder_job: WorkerJob
var _ponder_cancellation: Cancellation
var _ponder_key: Array = []
var _ponder_active := false
var _ponder_tried_moves: Dictionary = {}
var _ponder_results: Array[Dictionary] = []
var _ponder_preparing := false
var _ponder_geometry: Dictionary = {}
var _ponder_predictions_started := 0

const MAX_PONDER_PREDICTIONS := 4

var _ponder_deadline_ms := 0
var _ponder_deepening := false
var _ponder_deepen_index := 0
var _ponder_candidates: Array[Dictionary] = []

func cancel_search() -> void:
	_search_cancelled = true
	if _cancellation != null:
		_cancellation.cancel()
	if _ponder_cancellation != null:
		_ponder_cancellation.cancel()


func is_search_cancelled() -> bool:
	return _search_cancelled

func start_pondering() -> void:
	if (
		difficulty < 4
		or _search_cancelled
		or _ponder_active
		or _ponder_thread != null
		or _cpu_thread != null
		or not is_inside_tree()
		or not is_instance_valid(board)
		or not board.game_setup_complete
		or board.match_winner != 0
		or board.current_player == player_number
	):
		return

	_ponder_tried_moves.clear()
	_ponder_results.clear()
	_ponder_predictions_started = 0
	_ponder_candidates.clear()
	_ponder_deepening = false
	_ponder_deepen_index = 0

	var ponder_budget_ms := 2000

	match difficulty:
		4:
			ponder_budget_ms = 2000
		5:
			ponder_budget_ms = 5000
		6:
			ponder_budget_ms = 10000

	_ponder_deadline_ms = Time.get_ticks_msec() + ponder_budget_ms
	_ponder_active = true
	_start_ponder_preparation()


func stop_pondering() -> void:
	_ponder_active = false
	if _ponder_thread != null and _ponder_thread.is_alive():
		_ponder_cancellation.cancel()


func _process(_delta: float) -> void:
	if not _ponder_active:
		return

	if (
		_search_cancelled
		or not is_instance_valid(board)
		or board.match_winner != 0
		or board.current_player == player_number
	):
		stop_pondering()
		return

	if _ponder_thread != null:
		if _ponder_thread.is_alive():
			return
		_finish_ponder_job()

	if _ponder_active:
		_start_next_ponder_job()


func _start_ponder_preparation() -> void:
	var prepare_start := Time.get_ticks_usec()

	var job := WorkerJob.new()
	job.prepare(self)

	job.engine.board.import_geometry_cache(_ponder_geometry)

	print(
		"PROFILE | ponder preparation=",
		(Time.get_ticks_usec() - prepare_start) / 1000.0,
		" ms"
	)

	_ponder_job = job
	_ponder_preparing = true
	_ponder_cancellation = Cancellation.new()
	job.cancellation = _ponder_cancellation

	var thread := Thread.new()
	if thread.start(job.prepare_cpu_geometry, Thread.PRIORITY_LOW) != OK:
		job.engine.board.dispose()
		_ponder_job = null
		_ponder_cancellation = null
		_ponder_preparing = false
		_ponder_active = false
		return

	_ponder_thread = thread

func _start_next_ponder_job() -> void:
	var remaining_ms := (
		_ponder_deadline_ms - Time.get_ticks_msec()
	)

	if remaining_ms < 100:
		_ponder_active = false
		print("CPU ponder budget exhausted")
		return

	if _ponder_predictions_started >= MAX_PONDER_PREDICTIONS:
		_ponder_deepening = true

	var job := WorkerJob.new()

	if _ponder_deepening:
		while _ponder_deepen_index < _ponder_candidates.size():
			var saved: Dictionary = (
				_ponder_candidates[_ponder_deepen_index]["reply"]
			)

			if not bool(saved.get("reached_depth_limit", false)):
				break

			_ponder_deepen_index += 1

		if _ponder_deepen_index >= _ponder_candidates.size():
			_ponder_active = false
			print("CPU ponder completed all candidates")
			return

		var candidate: Dictionary = (
			_ponder_candidates[_ponder_deepen_index]
		)

		_ponder_deepen_index += 1

		job.replay_piece_id = candidate["piece_id"]
		job.replay_destination = candidate["to"]
		job.expected_ponder_key = candidate["position"]
		job.resume_reply = candidate["reply"]

		var candidates_left := (
			_ponder_candidates.size() - _ponder_deepen_index + 1
		)

		job.budget_override_ms = maxi(
			1,
			int(float(remaining_ms) / candidates_left)
		)

		print(
			"CPU ponder deepening candidate ",
			_ponder_deepen_index,
			" | remaining=", remaining_ms
		)

	else:
		job.prediction_attempts = _ponder_tried_moves.duplicate(true)

		var shallow_budget := 1000

		match difficulty:
			4:
				shallow_budget = 1000
			5:
				shallow_budget = 1500
			6:
				shallow_budget = 2000

		job.budget_override_ms = mini(
			remaining_ms,
			shallow_budget
		)

		job.ponder_depth_limit = 2

		print(
			"CPU ponder prediction ",
			_ponder_predictions_started + 1,
			" | remaining=", remaining_ms
		)

	job.prepare(self)
	job.ponder_deadline_ms = _ponder_deadline_ms

	job.engine.board.import_geometry_cache(_ponder_geometry)

	_ponder_cancellation = Cancellation.new()
	_ponder_cancellation.record_ponder_depth = true
	job.cancellation = _ponder_cancellation

	var thread := Thread.new()
	_ponder_job = job

	if thread.start(
		job.compute_ponder,
		Thread.PRIORITY_LOW
	) != OK:
		job.engine.board.dispose()
		_ponder_job = null
		_ponder_cancellation = null
		_ponder_active = false
		return

	_ponder_thread = thread

	if not _ponder_deepening:
		_ponder_predictions_started += 1


func _finish_ponder_job() -> void:
	var result: Dictionary = _ponder_thread.wait_to_finish()

	if _ponder_preparing:
		_ponder_geometry = result

	elif bool(result.get("no_prediction", false)):
		print(
			"CPU ponder exhausted predictable moves | candidates=",
			_ponder_candidates.size()
		)

		_ponder_deepening = true

		if _ponder_candidates.is_empty():
			_ponder_active = false

	elif bool(result.get("prediction_changed", false)):
		print("CPU ponder candidate changed during deepening")

	elif not _ponder_job.predicted_key.is_empty():
		_ponder_key = _ponder_job.predicted_key

		var piece_id := _ponder_job.predicted_piece_id

		if not _ponder_deepening:
			var tried_destinations: Array = (
				_ponder_tried_moves.get(piece_id, [])
			)

			tried_destinations.append(
				_ponder_job.predicted_to
			)

			_ponder_tried_moves[piece_id] = tried_destinations

		var reply := _ponder_cancellation.read_ponder_checkpoint()

		if (
			not bool(result.get("cancelled", false))
			and int(result.get("completed_search_depth", 0)) > 0
			and int(result.get("piece_id", -1)) >= 0
		):
			reply = result

		if not _ponder_deepening:
			_ponder_candidates.append({
				"position": _ponder_key,
				"piece_id": piece_id,
				"from": _ponder_job.predicted_from,
				"to": _ponder_job.predicted_to,
				"reply": reply,
			})

		if not reply.is_empty():
			var existing_index := -1

			for i in range(_ponder_results.size()):
				if _ponder_results[i]["position"] == _ponder_key:
					existing_index = i
					break

			var entry := {
				"position": _ponder_key,
				"reply": reply,
			}

			if existing_index == -1:
				_ponder_results.append(entry)
			else:
				var old_reply: Dictionary = (
					_ponder_results[existing_index]["reply"]
				)

				if int(reply["completed_search_depth"]) > int(
					old_reply["completed_search_depth"]
				):
					_ponder_results[existing_index] = entry

			print(
				"CPU ponder saved ",
				_ponder_job.predicted_from,
				" -> ",
				_ponder_job.predicted_to,
				" | depth=", reply["completed_search_depth"]
			)

		else:
			print(
				"CPU ponder incomplete ",
				_ponder_job.predicted_from,
				" -> ",
				_ponder_job.predicted_to
			)

	_ponder_preparing = false
	_ponder_thread = null
	_ponder_job = null
	_ponder_cancellation = null
	_ponder_key = []

func _debug_ponder_matches(actual_key: Array) -> void:
	var actual: Dictionary = {}

	for row: Array in actual_key.back():
		actual[row[0]] = row

	for candidate: Dictionary in _ponder_candidates:
		var id: int = candidate["piece_id"]
		var predicted: Array = candidate["position"].back()

		var positions := predicted.size() == actual.size()
		var directions := true
		var vision := true

		for row: Array in predicted:
			if not actual.has(row[0]):
				positions = false
				continue

			var live: Array = actual[row[0]]

			positions = positions and live[1] == row[1]
			directions = directions and live[2] == row[2]
			vision = vision and live[3] == row[3]

		var moved_as_expected: bool = (
			actual.has(id)
			and actual[id][1] == candidate["to"]
		)

		print(
			"CPU prediction ",
			candidate["from"], " -> ", candidate["to"],
			" | destination hit=", moved_as_expected,
			" | positions=", positions,
			" | directions=", directions,
			" | vision=", vision,
			" | exact=", candidate["position"] == actual_key
		)

func _collect_pondered_turn(actual_key: Array) -> Dictionary:
	stop_pondering()

	var thread := _ponder_thread
	if thread != null:
		while thread.is_alive():
			await get_tree().process_frame
			if _ponder_thread != thread:
				return {}

		_finish_ponder_job()

	if OS.is_debug_build() and not _ponder_candidates.is_empty():
		_debug_ponder_matches(actual_key)

	var reply: Dictionary = {}
	for entry: Dictionary in _ponder_results:
		if entry["position"] == actual_key:
			reply = entry["reply"]
			break

	if not reply.is_empty():
		print(
			"CPU PONDER HIT | depth=",
			reply["completed_search_depth"],
			" | predictions=", _ponder_candidates.size(),
			" | usable=", _ponder_results.size()
		)

	elif _ponder_candidates.is_empty():
		print("CPU PONDER MISS | no predicted positions")

	elif _ponder_results.is_empty():
		print("CPU PONDER MISS | no completed search depths")

	else:
		print(
			"CPU PONDER MISS | position mismatch",
			" | predictions=", _ponder_candidates.size(),
			" | usable=", _ponder_results.size()
		)

		var fields := [
			"current player",
			"promotion countdown",
			"revive mode",
			"revive eligibility",
			"captures",
			"last capturer",
			"seen by player",
			"pieces and vision"
		]

		for entry: Dictionary in _ponder_results:
			var predicted: Array = entry["position"]
			var differences: Array[String] = []

			for i in range(mini(predicted.size(), actual_key.size())):
				if predicted[i] != actual_key[i]:
					differences.append(fields[i])

			print("Ponder mismatch fields: ", differences)

	_ponder_candidates.clear()

	_ponder_results.clear()
	_ponder_tried_moves.clear()
	return reply

func take_turn() -> void:
	if _search_cancelled or not is_inside_tree():
		return
	if not is_instance_valid(board) or board.current_player != player_number:
		return
	if _cpu_thread != null:
		return
	if (
		board._promotion_enabled()
		and not board.use_legacy_promotions
		and board.promotion_turns_remaining == 0
	):
		var preferred: Piece = null
		for ally: Piece in board.player_pieces[player_number - 1]:
			if board._can_revive_now(ally):
				preferred = ally
				break

		if preferred != null:
			var claim_cells := board.get_surrounding_cells(board.board_center)
			claim_cells.append(board.board_center)
			var safe_flake := choose_safe_revive_flake(preferred, claim_cells)

			if safe_flake != null:
				if await board._spend_move_on_revive(safe_flake):
					return

	var job := WorkerJob.new()
	job.prepare(self)

	match job.engine.difficulty:
		4:
			job.budget_override_ms = 1500
		5:
			job.budget_override_ms = 3000
		6:
			job.budget_override_ms = 5500

	var pondered := await _collect_pondered_turn(job.position_key())

	if _search_cancelled or not is_inside_tree():
		job.engine.board.dispose()
		return

	var prepared_geometry := _ponder_geometry

	var result: Dictionary
	if bool(pondered.get("reached_depth_limit", false)):
		print("CPU ponder hit")
		result = pondered
		job.engine.board.dispose()
	else:
		var prepared_entries: int = job.engine.board.import_geometry_cache(prepared_geometry)
		if prepared_entries > 0:
			print("CPU preparation reused ", prepared_entries, " geometry entries")
		job.engine.ponder_hint = pondered
		result = await _run_turn_worker(job)
		if result.is_empty():
			return

	if (
		_search_cancelled
		or not is_inside_tree()
		or bool(result.get("cancelled", false))
	):
		return

	if not is_instance_valid(board) or board.current_player != player_number:
		return

	var chosen: Piece = _find_live_cpu_piece(int(result.get("piece_id", -1)))
	if not is_instance_valid(chosen):
		push_warning("CPU worker returned no move.")
		return
	if chosen.get_cur_pos() != Vector2i(result["from"]):
		push_warning("CPU result discarded because the board changed.")
		return

	# All scene changes and animation calls stay on the main thread.
	for rotation: Dictionary in result["rotations"]:
		var tower := _find_live_cpu_piece(int(rotation["id"])) as TowerRotatePiece
		if not is_instance_valid(tower) or tower.get_cur_pos() != Vector2i(rotation["from"]):
			push_warning("CPU result discarded because a tower changed.")
			return
	for rotation: Dictionary in result["rotations"]:
		var tower := _find_live_cpu_piece(int(rotation["id"])) as TowerRotatePiece
		tower.cur_direction = int(rotation["direction"])
		tower.cur_vision = tower.get_potential_vision(tower.get_cur_pos(), tower.cur_direction)
		tower.update_sprite_rotation()

	var vision_start := Time.get_ticks_usec()

	board.update_all_core_power_counts()

	if not result["rotations"].is_empty():
		board.update_all_piece_vision()

	print(
		"PROFILE | rotation vision=",
		(Time.get_ticks_usec() - vision_start) / 1000.0,
		" ms"
	)

	var destination: Vector2i = result["destination"]
	var legal_moves: Array[Vector2i] = chosen.generate_possible_moves(chosen.get_cur_pos()).duplicate()
	if not legal_moves.has(destination):
		push_error("CPU worker move rejected as illegal: %s -> %s" % [chosen.get_cur_pos(), destination])
		return

	var memory: Dictionary = result["memory"]
	for field in memory:
		set(field, memory[field])
	var knowledge: Dictionary = result["knowledge"]
	spawn_knowledge.models.assign(knowledge["models"])
	spawn_knowledge.sightings = knowledge["sightings"]
	spawn_knowledge.forecast = knowledge["forecast"]
	spawn_knowledge.confidence = float(knowledge["confidence"])
	rng.state = int(result["rng_state"])
	last_enemy_capturer_id = -1
	last_moved_piece = chosen
	print("CPU worker finished in ", result["elapsed_ms"], " ms")

	recent_moves.push_front({
		"id": chosen.get_instance_id(),
		"from": chosen.get_cur_pos(),
		"to": destination,
	})

	if recent_moves.size() > 2:
		recent_moves.pop_back()

	var move_start := Time.get_ticks_usec()

	chosen.move_piece(destination)

	var vision_update_start := Time.get_ticks_usec()

	if chosen is CorePiece or chosen is HopPiece:
		chosen.draw_vision_change()
	else:
		chosen.cur_vision = chosen.get_potential_vision(
			chosen.get_cur_pos()
		)

		if chosen is TowerRotatePiece:
			var moved_tower := chosen as TowerRotatePiece
			moved_tower.update_sprite_rotation()

	board.update_all_core_power_counts()

	var end_turn_start := Time.get_ticks_usec()

	await board.end_turn(chosen)

	print(
		"PROFILE | move=",
		(vision_update_start - move_start) / 1000.0,
		" | piece vision=",
		(end_turn_start - vision_update_start) / 1000.0,
		" | end turn=",
		(Time.get_ticks_usec() - end_turn_start) / 1000.0,
		" ms"
	)

func _run_turn_worker(job: WorkerJob) -> Dictionary:
	_cancellation = Cancellation.new()
	job.cancellation = _cancellation

	var thread := Thread.new()
	_cpu_thread = thread

	var start_error := thread.start(
		job.compute,
		Thread.PRIORITY_LOW
	)
	if start_error != OK:
		job.engine.board.dispose()
		_cpu_thread = null
		_cancellation = null
		push_error("Could not start CPU worker: %s" % error_string(start_error))
		return {}

	while thread.is_alive():
		await get_tree().process_frame
		if _cpu_thread != thread:
			return {}
	var result: Dictionary = thread.wait_to_finish()

	_ponder_geometry = job.engine.board.export_geometry_cache()

	_cpu_thread = null
	_cancellation = null
	return result


func _find_live_cpu_piece(id: int) -> Piece:
	for node in board.player_pieces[player_number - 1]:
		var piece := node as Piece
		if is_instance_valid(piece) and piece.get_instance_id() == id:
			return piece
	return null

func _exit_tree() -> void:
	cancel_search()
	if _ponder_thread != null and _ponder_thread.is_started():
		_ponder_thread.wait_to_finish()
	_ponder_thread = null
	_ponder_job = null
	_ponder_cancellation = null
	_ponder_key.clear()

	if _cpu_thread != null and _cpu_thread.is_started():
		_cpu_thread.wait_to_finish()

	_cpu_thread = null
	_cancellation = null

func recover_turn() -> bool:
	if not is_instance_valid(board):
		return false
	if board.current_player != player_number:
		return false
	if _cpu_thread != null:
		return false

	board.update_all_core_power_counts()
	board.update_all_piece_vision()
	last_moved_piece = null

	# Emergency recovery: use a move validated by the live rules.
	for node in board.player_pieces[player_number - 1]:
		var piece := node as Piece
		if not is_instance_valid(piece):
			continue
		if piece.is_queued_for_deletion():
			continue

		var moves: Array[Vector2i] = (
			piece.generate_possible_moves(
				piece.get_cur_pos()
			).duplicate()
		)
		if moves.is_empty():
			continue

		last_moved_piece = piece
		push_warning("CPU recovery: executing a live legal move.")
		piece.move_piece(moves[0])
		piece.draw_vision_change()
		await board.end_turn(piece)
		return true

	push_error("CPU recovery found no legal moves.")
	return false


const SAVE_MEMORY_FIELDS: Array[String] = [
	"early_hop_move_count",
	"early_tower_move_count",
	"next_scout_piece_type",
	"seen_by_player",
	"cpu_turn_count",
	"observed_enemy_capture_count",
	"capture_danger",
]

const SAVE_ID_DICTIONARIES: Array[String] = [
	"moved_piece_ids",
	"enemy_last_seen",
	"enemy_last_seen_turn",
	"stationary_exposure",
]


func export_save_state() -> Dictionary:
	var data: Dictionary = {}

	for field in SAVE_MEMORY_FIELDS:
		data[field] = get(field)

	for field in SAVE_ID_DICTIONARIES:
		data[field] = get(field)

	data["difficulty"] = difficulty
	data["recent_moves"] = recent_moves
	data["recent_piece_ids"] = recent_piece_ids
	data["last_enemy_capturer_id"] = last_enemy_capturer_id
	data["last_moved_piece_id"] = (
		last_moved_piece.get_instance_id()
		if is_instance_valid(last_moved_piece)
		else -1
	)
	data["rng_seed"] = rng.seed
	data["rng_state"] = rng.state
	data["knowledge"] = {
		"models": spawn_knowledge.models,
		"sightings": spawn_knowledge.sightings,
		"forecast": spawn_knowledge.forecast,
		"confidence": spawn_knowledge.confidence,
	}

	return data.duplicate(true)


func import_save_state(
	data: Dictionary,
	id_map: Dictionary,
	piece_map: Dictionary
) -> void:
	for field in SAVE_MEMORY_FIELDS:
		if data.has(field):
			set(field, data[field])

	for field in SAVE_ID_DICTIONARIES:
		set(field, _remap_saved_dictionary(data.get(field, {}), id_map))

	recent_moves.clear()
	for saved_move in data.get("recent_moves", []):
		var record: Dictionary = saved_move.duplicate(true)
		record["id"] = _remap_saved_id(int(record["id"]), id_map)
		recent_moves.append(record)

	recent_piece_ids.clear()
	for saved_id in data.get("recent_piece_ids", []):
		recent_piece_ids.append(_remap_saved_id(int(saved_id), id_map))

	last_enemy_capturer_id = _remap_saved_id(
		int(data.get("last_enemy_capturer_id", -1)),
		id_map
	)
	last_moved_piece = piece_map.get(
		int(data.get("last_moved_piece_id", -1))
	) as Piece

	difficulty = clampi(int(data.get("difficulty", 3)), 1, 6)
	rng.seed = int(data.get("rng_seed", rng.seed))
	rng.state = int(data.get("rng_state", rng.state))

	var knowledge: Dictionary = data.get("knowledge", {})
	spawn_knowledge.models.assign(knowledge.get("models", []))
	spawn_knowledge.sightings = _remap_saved_dictionary(
		knowledge.get("sightings", {}),
		id_map
	)
	spawn_knowledge.forecast = knowledge.get("forecast", {})
	spawn_knowledge.confidence = float(knowledge.get("confidence", 1.0))


func _remap_saved_id(saved_id: int, id_map: Dictionary) -> int:
	# Captured pieces retain distinct, non-live IDs in memory.
	return int(id_map.get(saved_id, -absi(saved_id)))


func _remap_saved_dictionary(
	values: Dictionary,
	id_map: Dictionary
) -> Dictionary:
	var result: Dictionary = {}
	for saved_id in values:
		result[_remap_saved_id(int(saved_id), id_map)] = values[saved_id]
	return result

func is_thinking() -> bool:
	return _cpu_thread != null
