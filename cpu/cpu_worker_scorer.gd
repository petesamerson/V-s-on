extends RefCounted
const Model = preload("res://cpu/cpu_worker_model.gd")

var chosen_action: Dictionary = {}
var turn_deadline: int = 0
var reached_depth_limit: bool = false
var ponder_hint: Dictionary = {}
var ponder_depth_limit: int = 0
var completed_search_depth: int = 0

const CORE_CAPTURE_ENDGAME_PIECES := 3

const EYE_MOVE_ENDGAME_PIECES_LEFT := 6
const EYE_MOVE_ENDGAME_BONUS := 45.0
const EYE_RECAPTURE_BONUS := 1200.0
const EARLY_EYE_CAPTURE_LIMIT := 16

const CORE_MOVE_ENDGAME_PIECES_LEFT := 4
const CORE_MOVE_ENDGAME_BONUS := 60.0

const SCOUT_APPROACH_WEIGHT := 12.0
const SCOUT_REVEAL_WEIGHT := 180.0
const TOWER_SCOUT_MULTIPLIER := 2.5
const VISIBLE_ATTACK_WEIGHT := 1.5

const HOP_CATCH_UP_BONUS := 50.0
const MAX_HOP_CATCH_UP_BONUS := 3
const EARLY_GAME_CAPTURE_LIMIT := 4
const EARLY_HOP_MOVE_BONUS := 90.0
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

var stationary_exposure: Dictionary = {}

var capture_danger: Dictionary = {}
var reversal_origins: Dictionary = {}

var player_number: int = 2
var difficulty: int = 5

const TacticalSearch = preload("res://cpu/cpu_worker_search.gd")
const SpawnKnowledge = preload("res://cpu/cpu_worker_spawn.gd")

var spawn_knowledge = SpawnKnowledge.new()

var seen_by_player = false

var board: Model.DataBoard
var last_moved_piece: Model.DataPiece
var recent_piece_ids: Array[int] = []
var moved_piece_ids: Dictionary = {}
var rng := RandomNumberGenerator.new()

var enemy_last_seen: Dictionary = {}
var cpu_turn_count := 0
var enemy_last_seen_turn: Dictionary = {}
var observed_enemy_capture_count := 0
var last_enemy_capturer_id := -1

var cpu_slice_started_us: int = 0
var promotion_cells: Dictionary = {}
const PROMOTION_SETUP_WINDOW := 8
const URGENT_REVIVE_CAPTURE_BONUS := 650.0
var promotion_moves_remaining := -1
var pickup_eligible: Array[bool] = [false, false]
var pickup_revives := false
var revive_gain: Array[float] = [0.0, 0.0]

var prioritize_win := false

const Cancellation = preload("res://cpu/cpu_cancellation.gd")
var cancellation: Cancellation


func _cancelled() -> bool:
	return cancellation != null and cancellation.is_cancelled()

func setup(game_board: Model.DataBoard) -> void:
	print("cpu created with difficulty " + str(difficulty))
	rng.randomize()
	board = game_board


func take_turn() -> void:
	if _cancelled():
		return
	if board == null or board.current_player != player_number:
		return
		# Reuse terrain calculations between workers and turns.

	_route_predecessors = board.terrain_routes.get_or_add(
		"predecessors", {}
	)

	_piece_route_distances = board.terrain_routes.get_or_add(
		"distances", {}
	)

	_spawn_view_routes = board.terrain_routes.get_or_add(
		"views", {}
	)

	var cpu_eye_count := 0
	for piece: Model.DataPiece in board.player_pieces[player_number - 1]:
		if piece is Model.DataEyePiece:
			cpu_eye_count += 1

	var opponent_eye_count := 0
	for piece: Model.DataPiece in board.player_pieces[2 - player_number]:
		if piece is Model.DataEyePiece:
			opponent_eye_count += 1

	prioritize_win = cpu_eye_count > opponent_eye_count

	cpu_slice_started_us = Time.get_ticks_usec()
	cpu_turn_count += 1

	if cpu_turn_count == 1:
		spawn_knowledge.initialize(board, player_number)

	spawn_knowledge.observe(
		board,
		player_number,
		difficulty,
		cpu_turn_count
	)

	if(difficulty < 4):
		rotate_towers_for_turn()

	rebuild_cpu_cover_cache()

	var enemy_player := 1 if player_number == 2 else 2

	var enemy_capture_count := board.player_captures[enemy_player - 1].size()

	if enemy_capture_count > observed_enemy_capture_count:
		var enemy_index := enemy_player - 1
		last_enemy_capturer_id = board.last_capture_capturer_ids[enemy_index]

		for node in board.player_pieces[enemy_index]:

			if _cancelled():
				return

			var capturer := node as Model.DataPiece
			if (
				capturer != null
				and capturer.get_instance_id() == last_enemy_capturer_id
			):
				enemy_last_seen[last_enemy_capturer_id] = capturer.get_cur_pos()
				enemy_last_seen_turn[last_enemy_capturer_id] = cpu_turn_count
				break

	# Copy before updating because this dictionary crosses the worker boundary.
	capture_danger = capture_danger.duplicate(true)

	for i in range(observed_enemy_capture_count, enemy_capture_count):
		var record: Dictionary = board.player_captures[enemy_player - 1][i]
		if record.has("cell"):
			capture_danger[record["cell"]] = cpu_turn_count

	for cell in capture_danger.keys():
		if cpu_turn_count - int(capture_danger[cell]) > 4:
			capture_danger.erase(cell)	

	observed_enemy_capture_count = enemy_capture_count

	for node in board.player_pieces[enemy_player - 1]:
		if _cancelled():
			return
		var enemy := node as Model.DataPiece
		if enemy != null and board.hasCellInVision(player_number, enemy.get_cur_pos()):
			var enemy_id := enemy.get_instance_id()
			enemy_last_seen[enemy_id] = enemy.get_cur_pos()
			enemy_last_seen_turn[enemy_id] = cpu_turn_count


	if difficulty >= 4:
		_update_stationary_exposure(enemy_player)

	board.regenerate_all_piece_moves(enemy_player, true)

	var visible_enemy_core := find_visible_core(enemy_player)

	var search_spawn: Dictionary = {}
	if difficulty >= 4:
		search_spawn = spawn_knowledge.select_search_spawn(board, player_number)

	var scout_leader: Model.DataHopPiece = null
	var leader_needs_support := false

	if not search_spawn.is_empty() and visible_enemy_core == null:
		scout_leader = _leading_flake(search_spawn["center"])
		if scout_leader != null:
			leader_needs_support = not _has_combat_vision(
				scout_leader.get_cur_pos()
			)

	var own_core := find_core(player_number)
	var core_under_attack := (
		own_core != null
		and board.is_piece_under_attack(own_core)
	)
	var core_attackers: Array[Model.DataPiece] = []

	if core_under_attack and own_core != null:
		for node in board.player_pieces[enemy_player - 1]:
			if _cancelled():
				return
			var attacker := node as Model.DataPiece
			if attacker == null:
				continue

			var attacker_moves := attacker.cur_moves
			if attacker is Model.DataTowerRotatePiece:
				attacker_moves = (attacker as Model.DataTowerRotatePiece).cur_possible_rotate_moves

			if attacker_moves.has(own_core.get_cur_pos()):
				core_attackers.append(attacker)

	var non_core_pieces_left := count_non_core_pieces()

	var fight_in_progress := false
	if not search_spawn.is_empty() and visible_enemy_core == null:
		for enemy: Model.DataPiece in board.player_pieces[enemy_player - 1]:
			var enemy_cell := enemy.get_cur_pos()
			if not board.hasCellInVision(player_number, enemy_cell):
				continue
			if is_move_threatened_by_our_side(enemy_cell):
				fight_in_progress = true
				break

		if not fight_in_progress:
			for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
				if is_move_threatened(ally.get_cur_pos()):
					fight_in_progress = true
					break
	var actions: Array[Dictionary] = []

	for node in board.player_pieces[player_number - 1]:
		if _cancelled():
			return

		var piece := node as Model.DataPiece
		if piece == null:
			continue

		var destinations: Array[Vector2i] = []
		if(piece is Model.DataCorePiece):
			destinations = (piece as Model.DataCorePiece).generate_possible_moves(piece.get_cur_pos())
		elif(piece is Model.DataTowerRotatePiece):
			destinations = (piece as Model.DataTowerRotatePiece).generate_possible_moves(piece.get_cur_pos())
		else:
			destinations = piece.generate_possible_moves(piece.get_cur_pos())

		destinations = destinations.duplicate()

		for destination in destinations:
			if _cancelled():
				return

			if (
				difficulty < 4
				and piece is Model.DataEyePiece
				and non_core_pieces_left > EYE_MOVE_ENDGAME_PIECES_LEFT
				and not is_running_away(piece, destination)
			):
				continue

			if (
				difficulty < 4
				and piece is Model.DataEyePiece
				and visible_enemy_core != null
				and visible_enemy_core.cur_moves.has(destination)
				and moves_from_position(piece, destination).has(
					visible_enemy_core.get_cur_pos()
				)
				and not board.can_enemy_recapture_after_move(
					visible_enemy_core,
					destination,
					piece
				)
			):
				continue

			var randomness_by_difficulty := [40.0, 28.0, 18.0, 10.0, 5.0]
			var randomness: float = randomness_by_difficulty[
				clampi(difficulty - 1, 0, 4)
			]
			var move_score := score_move(piece, destination, core_under_attack)
			var early_eye_move_penalty := 0.0
			if piece is Model.DataEyePiece:
				var capture_count := (
					board.player_captures[0].size()
					+ board.player_captures[1].size()
				)
				if capture_count < EARLY_EYE_CAPTURE_LIMIT:
					var target: Model.DataPiece = null
					if board.hasCellInVision(player_number, destination):
						target = board.get_enemy_piece_at_cell(destination, enemy_player)

					var safe_capture := (
						target != null
						and not is_move_threatened(destination)
					)
					if (
						not target is Model.DataEyePiece
						and not safe_capture
						and not is_running_away(piece, destination)
					):
						early_eye_move_penalty = 2500.0

			move_score -= early_eye_move_penalty
			var unprotected_danger := is_unprotected_move(piece, destination)
			var promotion_bonus := _score_promotion_position(
				piece, destination, unprotected_danger
			)
			move_score += promotion_bonus

			var urgent_denial_bonus := 0.0
			if not core_under_attack and not unprotected_danger:
				move_score += _score_revive_control(piece, destination)

				if (
					difficulty >= 4
					and pickup_revives
					and promotion_moves_remaining >= 0
					and promotion_moves_remaining <= 1
					and pickup_eligible[enemy_player - 1]
					and promotion_cells.has(destination)
					and not piece is Model.DataCorePiece
					and board.hasCellInVision(player_number, destination)
				):
					var claimant := board.get_enemy_piece_at_cell(destination, enemy_player)
					if claimant is Model.DataHopPiece:
						urgent_denial_bonus = URGENT_REVIVE_CAPTURE_BONUS

			var development_bonus := _score_opening_development(
				piece, destination, core_under_attack
			)
			move_score += development_bonus

			var reversal_penalty: float = return_move_penalty(
				piece, destination, core_under_attack
			)
			move_score -= reversal_penalty

			move_score += rng.randf_range(-randomness, randomness)
			var spawn_bonus := 0.0
			if (
				not search_spawn.is_empty()
				and visible_enemy_core == null
				and not core_under_attack
				and not unprotected_danger
			):
				spawn_bonus = _spawn_route_bonus(
					piece,
					destination,
					search_spawn["center"],
					scout_leader,
					leader_needs_support
				)
				if fight_in_progress:
					spawn_bonus *= 0.2
				move_score += spawn_bonus

			var reinforcement_bonus := 0.0
			if not core_under_attack and not unprotected_danger:
				reinforcement_bonus = _trihex_reinforcement_bonus(
					piece, destination, enemy_player
				)
				move_score += reinforcement_bonus

			actions.append({
				"piece": piece,
				"destination": destination,
				"score": move_score,
				"early_eye_move_penalty": early_eye_move_penalty,
				"development_bonus": development_bonus,
				"spawn_bonus": spawn_bonus,
				"urgent_denial_bonus": urgent_denial_bonus,
				"reinforcement_bonus": reinforcement_bonus,
				"promotion_bonus": promotion_bonus,
				"unprotected_danger": unprotected_danger,
				"reversal_penalty": reversal_penalty,
				"scout_score": score_scouting_action(
					piece,
					piece.get_cur_pos(),
					destination,
					enemy_player
				),
			})
	var validated_actions: Array[Dictionary] = []

	for action in actions:
		if _cancelled():
			return

		var candidate := action["piece"] as Model.DataPiece

		if not is_instance_valid(candidate):
			continue

		if candidate is Model.DataTriangleEvenPiece or candidate is Model.DataTriangleOddPiece:
			var legal_moves: Array[Vector2i] = (
				candidate.generate_possible_moves(
					candidate.get_cur_pos()
				).duplicate()
			)

			if not legal_moves.has(action["destination"]):
				push_warning(
					"CPU rejected an invalid triangle move: %s -> %s"
					% [
						candidate.get_cur_pos(),
						action["destination"]
					]
				)
				continue

		validated_actions.append(action)

	actions = validated_actions

	if core_under_attack:
		var emergency_actions: Array[Dictionary] = _core_emergency_actions(
			actions, own_core
		)
		if not emergency_actions.is_empty():
			actions = emergency_actions
	
	if not core_under_attack:
		var preferred_actions: Array[Dictionary] = []
		for action in actions:
			var destination: Vector2i = action["destination"]
			var is_visible_capture := (
				board.hasCellInVision(player_number, destination)
				and board.get_enemy_piece_at_cell(destination, enemy_player) != null
			)

			if not bool(action["unprotected_danger"]) or is_visible_capture:
				preferred_actions.append(action)

		if not preferred_actions.is_empty():
			actions = preferred_actions

	if difficulty >= 4 and not actions.is_empty():
		var search = TacticalSearch.new()
		search.ponder_hint = ponder_hint
		search.ponder_depth_limit = ponder_depth_limit
		search.cancellation = cancellation
		search.turn_deadline = turn_deadline
		var captures_so_far: int = (
			board.player_captures[0].size()
			+ board.player_captures[1].size()
		)

		search.early_eye_protection = 1.0 - clampf(
			float(captures_so_far) / float(EARLY_EYE_CAPTURE_LIMIT),
			0.0,
			1.0
		)
		search.memory_risk = build_memory_risk()
		search.stationary_exposure = stationary_exposure

		var material_lead: float = (
			get_material_value(player_number)
			- get_material_value(enemy_player)
		)

		search.aggression = 1.0 + clampf(
			material_lead / 10.0,
			0.0,
			1.0
		)

		if OS.is_debug_build():
			print(
				"CPU pre-search ms=",
				(Time.get_ticks_usec() - cpu_slice_started_us) / 1000.0,
				" | routes=", _route_predecessors.size(),
				" | pondering=",
				cancellation != null and cancellation.record_ponder_depth
			)

		var searched_action: Dictionary = search.choose(
			board,
			player_number,
			difficulty,
			actions,
			last_enemy_capturer_id
		)
		if not searched_action.is_empty():
			reached_depth_limit = search.reached_depth_limit
			completed_search_depth = search.completed_depth
			actions.clear()
			actions.append(searched_action)

	if core_under_attack and difficulty < 4:
		var defensive_actions: Array[Dictionary] = []

		for action in actions:
			if(_cancelled()):
				return
			var resolves_threat := action["piece"] is Model.DataCorePiece

			if (
				not resolves_threat
				and core_attackers.size() == 1
				and board.hasCellInVision(
					player_number,
					action["destination"]
				)
			):
				var target := board.get_enemy_piece_at_cell(
					action["destination"],
					enemy_player
				)
				resolves_threat = target == core_attackers[0]

			if resolves_threat:
				defensive_actions.append(action)

		if not defensive_actions.is_empty():
			actions = defensive_actions

	if actions.is_empty():
		print("CPU has no legal moves")
		return

	var safer_actions: Array[Dictionary] = []
	for action in actions:
		if _cancelled():
			return
		if not action["unprotected_danger"]:
			safer_actions.append(action)

	var mistake_turn := false
	if not core_under_attack:
		match difficulty:
			1: mistake_turn = rng.randf() < 0.50
			2: mistake_turn = rng.randf() < 0.25

	if not safer_actions.is_empty() and not mistake_turn:
		actions = safer_actions

		var setting_up_promotion := (
			promotion_moves_remaining >= 0
			and promotion_moves_remaining <= PROMOTION_SETUP_WINDOW
		)
		var has_safe_promotion := setting_up_promotion and actions.any(
			func(action: Dictionary) -> bool:
				return float(action.get("promotion_bonus", 0.0)) > 0.0
		)
		if not prioritize_win and not has_safe_promotion and should_keep_scouting(enemy_player):
			var preferred_scout_actions: Array[Dictionary] = []

			for action in actions:
				if _cancelled():
					return

				if (
					promotion_moves_remaining > PROMOTION_SETUP_WINDOW
					and float(action.get("promotion_bonus", 0.0)) > 0.0
				):
					preferred_scout_actions.append(action)
					continue	
				
				if float(action.get("development_bonus", 0.0)) > 0.0:
					preferred_scout_actions.append(action)
					continue
				if float(action.get("spawn_bonus", 0.0)) > 0.0:
					preferred_scout_actions.append(action)
					continue	
				if float(action["scout_score"]) <= 0.0:
					continue

				var candidate := action["piece"] as Model.DataPiece
				if (
					next_scout_piece_type == "hop" and candidate is Model.DataHopPiece
				) or (
					next_scout_piece_type == "tower" and candidate is Model.DataTowerRotatePiece
				):
					preferred_scout_actions.append(action)

			for action in preferred_scout_actions:
				var candidate := action["piece"] as Model.DataPiece
				if candidate is Model.DataTowerRotatePiece:
					if float(action["scout_score"]) > 0.0:
						action["score"] = float(action["score"]) + 20.0

	var best_score: float = -INF
	for action in actions:
		if _cancelled():
			return
		best_score = maxf(best_score, action["score"])

	var shortlist: Array[Dictionary] = []
	for action in actions:
		if _cancelled():
			return
		var tolerance_by_difficulty := [
			500.0, 250.0, 90.0, 25.0, 8.0, 0.0
		]
		var tolerance: float = tolerance_by_difficulty[
			clampi(difficulty - 1, 0, 5)
		]
		if action["score"] >= best_score - tolerance:
			shortlist.append(action)

	var choice: Dictionary = actions.pick_random() if mistake_turn else shortlist.pick_random()
	var chosen_piece := choice["piece"] as Model.DataPiece
	if (
		float(choice["scout_score"]) > 0.0
		and (chosen_piece is Model.DataHopPiece or chosen_piece is Model.DataTowerRotatePiece)
	):
		next_scout_piece_type = "hop" if rng.randf() < 0.5 else "tower"

	var total_captures := (
		board.player_captures[0].size()
		+ board.player_captures[1].size()
	)


	var destination: Vector2i = choice["destination"]
	var old_position := chosen_piece.get_cur_pos()


	if score_scouting_action(
		chosen_piece,
		old_position,
		destination,
		enemy_player
	) > 0.0:
		if chosen_piece is Model.DataHopPiece:
			next_scout_piece_type = "tower"
		elif chosen_piece is Model.DataTowerRotatePiece:
			next_scout_piece_type = "hop"

	recent_piece_ids.push_front(chosen_piece.get_instance_id())
	if recent_piece_ids.size() > 2:
		recent_piece_ids.pop_back()

	last_moved_piece = chosen_piece
	moved_piece_ids[chosen_piece.get_instance_id()] = true
	chosen_action = choice.duplicate()

	if chosen_piece is Model.DataTowerRotatePiece:
		var tower := chosen_piece as Model.DataTowerRotatePiece
		tower.cur_direction = int(
			choice.get("direction", tower.cur_direction)
		)

	last_enemy_capturer_id = -1

func _revive_area_coverage(cells: Array[Vector2i]) -> int:
	var coverage := 0
	for cell in cells:
		if hex_distance(cell, board.board_center) <= 3:
			coverage += 1
	return coverage

func _sentry_battery_bonus(
	sentry: Model.DataTowerRotatePiece,
	destination: Vector2i,
	direction: int
) -> float:
	var owner := sentry.owned_player
	var new_vision := sentry.get_potential_vision(destination, direction)
	var best_bonus := 0.0

	for cell: Vector2i in new_vision:
		if board.hasCellInVision(owner, cell):
			continue

		# Score the new firing lane without looking up a hidden enemy.
		if hex_distance(cell, board.board_center) > 3:
			continue

		for ally: Model.DataPiece in board.player_pieces[owner - 1]:
			if not ally is Model.DataEyePiece:
				continue

			var eye_cell := ally.get_cur_pos()
			for axis in range(6):
				var line: Array = board.get_line_from_center(
					eye_cell, axis, ally.move_range
				)
				if line.has(cell):
					best_bonus = 45.0
					return best_bonus

	return best_bonus

func _score_revive_control(piece: Model.DataPiece, destination: Vector2i) -> float:
	if not pickup_revives or promotion_moves_remaining < 0:
		return 0.0
	if promotion_moves_remaining > PROMOTION_SETUP_WINDOW:
		return 0.0
	if piece is Model.DataCorePiece:
		return 0.0

	var owner := piece.owned_player
	var opponent := 3 - owner
	var defend_own := pickup_eligible[owner - 1]
	var deny_enemy := pickup_eligible[opponent - 1]
	if not defend_own and not deny_enemy:
		return 0.0

	var moves_before := piece.cur_moves
	if piece is Model.DataTowerRotatePiece:
		moves_before = piece.cur_possible_rotate_moves

	var moves_after := get_moves_from_position(piece, destination)
	var vision_after := piece.get_potential_vision(destination)
	var added_vision := (
		_revive_area_coverage(vision_after)
		- _revive_area_coverage(piece.cur_vision)
	)
	var added_attacks := (
		_revive_area_coverage(moves_after)
		- _revive_area_coverage(moves_before)
	)
	var score := clampf(4.0 * added_vision + 8.0 * added_attacks, -100.0, 100.0)

	for enemy: Model.DataPiece in board.player_pieces[opponent - 1]:
		var enemy_cell := enemy.get_cur_pos()
		if not board.hasCellInVision(owner, enemy_cell):
			continue

		var captures_enemy := destination == enemy_cell
		var adds_threat := moves_after.has(enemy_cell) and not moves_before.has(enemy_cell)

		# A Flake can approach from outside radius 3 if it can reach a claim tile.
		if deny_enemy and enemy is Model.DataHopPiece:
			var on_claim_tile := promotion_cells.has(enemy_cell)
			var can_enter := false
			for cell: Vector2i in promotion_cells:
				if enemy.cur_moves.has(cell):
					can_enter = true
					break

			if on_claim_tile or can_enter:
				var urgent := promotion_moves_remaining <= 1
				if captures_enemy:
					score += URGENT_REVIVE_CAPTURE_BONUS if urgent else 260.0
				elif adds_threat:
					score += 160.0 if urgent else 80.0

		# A distant spotter still matters if it can see the actual revive.
		if defend_own and captures_enemy:
			for cell: Vector2i in promotion_cells:
				if enemy.cur_vision.has(cell):
					score += 180.0
					break

	return score

func _update_stationary_exposure(enemy_player: int) -> void:
	var observed_cells: Dictionary = {}

	for enemy: Model.DataPiece in board.player_pieces[enemy_player - 1]:
		if not board.hasCellInVision(player_number, enemy.get_cur_pos()):
			continue

		for cell: Vector2i in enemy.cur_vision:
			observed_cells[cell] = true

	var next_exposure: Dictionary = {}
	for piece: Model.DataPiece in board.player_pieces[player_number - 1]:
		if piece is Model.DataCorePiece:
			continue

		var cell := piece.get_cur_pos()
		if not observed_cells.has(cell):
			continue

		var id := piece.get_instance_id()
		var previous: Dictionary = stationary_exposure.get(id, {})
		var exposed_turns := 1
		if previous.get("cell") == cell:
			exposed_turns = mini(6, int(previous.get("turns", 0)) + 1)

		next_exposure[id] = {
			"cell": cell,
			"turns": exposed_turns,
		}

	stationary_exposure = next_exposure

func _score_opening_development(
	piece: Model.DataPiece,
	destination: Vector2i,
	core_under_attack: bool
) -> float:
	if cpu_turn_count > 10 or core_under_attack or piece is Model.DataCorePiece:
		return 0.0

	var enemy_player := 3 - player_number
	if board.hasCellInVision(player_number, destination):
		if board.get_enemy_piece_at_cell(destination, enemy_player) != null:
			return 0.0

	if is_move_threatened(destination):
		return 0.0

	var formation_bonus := 0.0

	if (
		promotion_moves_remaining > PROMOTION_SETUP_WINDOW
		and pickup_eligible[player_number - 1]
	):
		if piece is Model.DataHopPiece:
			var before_distance := hex_distance(piece.get_cur_pos(), board.board_center)
			var after_distance := hex_distance(destination, board.board_center)
			var friendly_cover := count_possible_eye_cover(destination, piece)

			if _promotion_route_progress(piece, destination) > 0 and friendly_cover > 0:
				formation_bonus = 65.0
				if promotion_cells.has(destination):
					formation_bonus += 35.0
		else:
			var new_vision := piece.get_potential_vision(destination)

			for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
				if not ally is Model.DataHopPiece:
					continue

				var flake_cell := ally.get_cur_pos()
				if hex_distance(flake_cell, board.board_center) > 3:
					continue

				if new_vision.has(flake_cell) and not piece.cur_vision.has(flake_cell):
					formation_bonus = 55.0
					break

	var moves_before := piece.cur_moves
	if piece is Model.DataTowerRotatePiece:
		var tower := piece as Model.DataTowerRotatePiece
		moves_before = tower.cur_possible_rotate_moves

	var before := _development_contribution(piece, piece.get_cur_pos(), moves_before)
	if before > 0.0:
		return formation_bonus

	var moves_after := get_moves_from_position(piece, destination)
	var activity_bonus := _development_contribution(piece, destination, moves_after)
	return maxf(activity_bonus, formation_bonus)


func _development_contribution(
	piece: Model.DataPiece,
	position: Vector2i,
	moves: Array[Vector2i]
) -> float:
	var contribution := 0.0
	if hex_distance(position, board.board_center) <= 1:
		contribution = 45.0
	else:
		for cell in moves:
			if hex_distance(cell, board.board_center) <= 1:
				contribution = 45.0
				break

	for enemy: Model.DataPiece in board.player_pieces[2 - player_number]:
		var enemy_cell := enemy.get_cur_pos()
		if not moves.has(enemy_cell):
			continue
		if not board.hasCellInVision(player_number, enemy_cell):
			continue

		contribution = maxf(contribution, 85.0)

		var enemy_moves := enemy.cur_moves
		if enemy is Model.DataTowerRotatePiece:
			var tower := enemy as Model.DataTowerRotatePiece
			enemy_moves = tower.cur_possible_rotate_moves

		for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
			if ally != piece and enemy_moves.has(ally.get_cur_pos()):
				return 120.0

	return contribution

func _score_promotion_position(
	piece: Model.DataPiece,
	destination: Vector2i,
	unprotected_danger: bool
) -> float:

	if promotion_moves_remaining < 0:
		return 0.0

	var owner := piece.owned_player
	var enemy_side := 3 - owner
	var lands_in_range := promotion_cells.has(destination)

	var revive_weight := 1.0
	var enemy_revive_weight := 1.0
	if pickup_revives:
		revive_weight = revive_gain[owner - 1] / 9.0
		enemy_revive_weight = revive_gain[enemy_side - 1] / 9.0

	var denial_bonus := 0.0
	if (
		pickup_eligible[enemy_side - 1]
		and promotion_moves_remaining <= 3
		and lands_in_range
		and board.hasCellInVision(owner, destination)
	):
		var enemy := board.get_enemy_piece_at_cell(destination, enemy_side)
		if enemy is Model.DataHopPiece:
			denial_bonus = (320.0 if promotion_moves_remaining <= 2 else 180.0) * enemy_revive_weight

	if not pickup_eligible[owner - 1]:
		return 0.0 if unprotected_danger else denial_bonus

	var setup_weight := (0.6 if prioritize_win else 1.0) * revive_weight
	var claims_now := (
		promotion_moves_remaining <= 1
		and piece is Model.DataHopPiece
		and lands_in_range
	)
	var claim_bonus := 0.0

	if pickup_revives and piece is Model.DataHopPiece and lands_in_range:
		if is_move_threatened(destination):
			return -450.0 * revive_weight if claims_now else 0.0

	if claims_now:
		if unprotected_danger:
			return -450.0
		if is_move_threatened(destination):
			claim_bonus = 250.0 * revive_weight
		else:
			claim_bonus = (900.0 if prioritize_win else 1500.0) * revive_weight
	elif unprotected_danger:
		return 0.0

	if promotion_moves_remaining > PROMOTION_SETUP_WINDOW:
		if piece is Model.DataCorePiece or piece is Model.DataEyePiece:
			return 0.0

		var origin := piece.get_cur_pos()
		var before := hex_distance(origin, board.board_center)
		var after := hex_distance(destination, board.board_center)
		var progress := clampi(_promotion_route_progress(piece, destination), -2, 2)
		var weight := 12.0 if piece is Model.DataHopPiece else 6.0
		return float(progress) * weight * setup_weight

	if piece is not Model.DataHopPiece:
		return denial_bonus + _score_promotion_guard(piece, destination) * revive_weight

	if promotion_moves_remaining <= 1:
		if claims_now:
			return denial_bonus + claim_bonus

		var origin := piece.get_cur_pos()
		var distance_before := hex_distance(origin, board.board_center)
		var distance_after := hex_distance(destination, board.board_center)
		var progress := clampf(float(_promotion_route_progress(piece, destination)), 0.0, 3.0)
		return denial_bonus + 160.0 * progress * setup_weight


	var urgency := 1.0 - float(promotion_moves_remaining - 2) / 8.0
	var origin := piece.get_cur_pos()
	var score := 0.0

	if not piece is Model.DataEyePiece:
		var starts_in_range := promotion_cells.has(origin)
		var ally_in_range := false
		for ally: Model.DataPiece in board.player_pieces[piece.owned_player - 1]:
			if ally == piece or not ally is Model.DataHopPiece:
				continue
			if promotion_cells.has(ally.get_cur_pos()):
				ally_in_range = true
				break

		if not ally_in_range:
			if starts_in_range and not lands_in_range:
				score -= 140.0
			elif not starts_in_range:
				if lands_in_range:
					score += 240.0
				else:
					var progress := _promotion_route_progress(piece, destination)
					score += 100.0 * clampf(float(progress), 0.0, 3.0)


	if lands_in_range and board.hasCellInVision(piece.owned_player, destination):
		var enemy := board.get_enemy_piece_at_cell(destination, 3 - piece.owned_player)
		if enemy != null:
			score += 80.0

	return score * urgency * setup_weight + denial_bonus

func _has_revive_space(piece: Model.DataPiece, destination: Vector2i) -> bool:
	var owner := piece.owned_player
	var origin := piece.get_cur_pos()

	for direction in range(6):
		var line: Array[Vector2i] = board.get_line_from_center(destination, direction, 1)
		var cell := line.back() as Vector2i
		if not board.is_walkable_cell(cell):
			continue
		if cell == origin:
			return true
		if board.friendlyPieceExistsAtCell(owner, cell):
			continue
		if (
			board.hasCellInVision(owner, cell)
			and board.get_enemy_piece_at_cell(cell, 3 - owner) != null
		):
			continue
		return true

	return false

func _score_promotion_guard(
	piece: Model.DataPiece,
	destination: Vector2i
) -> float:
	if piece is Model.DataCorePiece:
		return 0.0

	if pickup_revives:
		var enemy_side := 3 - player_number
		var target := board.get_enemy_piece_at_cell(destination, enemy_side)
		if target == null or not board.hasCellInVision(player_number, destination):
			return 0.0

		var target_moves := target.cur_moves
		if target is Model.DataTowerRotatePiece:
			target_moves = target.cur_possible_rotate_moves

		var best_bonus := 0.0
		for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
			if not ally is Model.DataHopPiece:
				continue

			for cell: Vector2i in promotion_cells:
				var already_there := ally.get_cur_pos() == cell
				if not already_there and not ally.cur_moves.has(cell):
					continue
				if cell == destination or not target_moves.has(cell):
					continue

				var still_attacked := false
				for enemy: Model.DataPiece in board.player_pieces[enemy_side - 1]:
					if enemy == target:
						continue
					if not board.hasCellInVision(player_number, enemy.get_cur_pos()):
						continue

					var attacks := enemy.cur_moves
					if enemy is Model.DataTowerRotatePiece:
						attacks = enemy.cur_possible_rotate_moves
					if attacks.has(cell):
						still_attacked = true
						break

				if not still_attacked:
					best_bonus = maxf(best_bonus, 320.0 if already_there else 220.0)

		return best_bonus

	var stationary_hops: Array[Vector2i] = []
	for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
		if ally is Model.DataHopPiece and promotion_cells.has(ally.get_cur_pos()):
			stationary_hops.append(ally.get_cur_pos())

	if stationary_hops.is_empty():
		return 0.0

	var moves_before := piece.cur_moves
	if piece is Model.DataTowerRotatePiece:
		var tower := piece as Model.DataTowerRotatePiece
		moves_before = tower.cur_possible_rotate_moves

	var moves_after := get_moves_from_position(piece, destination)
	var score := 0.0

	for enemy: Model.DataPiece in board.player_pieces[2 - player_number]:
		var enemy_cell := enemy.get_cur_pos()
		if not board.hasCellInVision(player_number, enemy_cell):
			continue

		var enemy_moves := enemy.cur_moves
		if enemy is Model.DataTowerRotatePiece:
			var enemy_tower := enemy as Model.DataTowerRotatePiece
			enemy_moves = enemy_tower.cur_possible_rotate_moves

		for hop_cell in stationary_hops:
			if not enemy_moves.has(hop_cell):
				continue

			if destination == enemy_cell:
				score += 180.0
			else:
				var covered_before := moves_before.has(enemy_cell)
				var covered_after := moves_after.has(enemy_cell)
				if covered_after and not covered_before:
					score += 140.0
				elif covered_before and not covered_after:
					score -= 140.0
			break

	return clampf(score, -280.0, 280.0)

func is_move_threatened(destination: Vector2i) -> bool:
	var enemy_player := 1 if player_number == 2 else 2
	var captured: Model.DataPiece = null

	if board.hasCellInVision(player_number, destination):
		captured = board.get_enemy_piece_at_cell(destination, enemy_player)

	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if enemy == null or enemy == captured:
			continue
		if not board.hasCellInVision(player_number, enemy.get_cur_pos()):
			continue

		var enemy_moves: Array[Vector2i] = enemy.cur_moves
		if enemy is Model.DataTowerRotatePiece:
			enemy_moves = (enemy as Model.DataTowerRotatePiece).cur_possible_rotate_moves

		if enemy_moves.has(destination):
			return true

	return false

func is_move_threatened_by_our_side(cell: Vector2i) -> bool:
	for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
		if ally.cur_moves.has(cell):
			return true
	return false

func is_unprotected_move(piece: Model.DataPiece, destination: Vector2i) -> bool:
	if not is_move_threatened(destination):
		return false

	var enemy_player := 1 if player_number == 2 else 2
	var captured: Model.DataPiece = null
	if board.hasCellInVision(player_number, destination):
		captured = board.get_enemy_piece_at_cell(destination, enemy_player)

	if (
		captured != null
		and captured.get_instance_id() == last_enemy_capturer_id
	):
		return false

	return not is_destination_guarded(piece, destination, captured)

func is_enemy_guarded_by_ally(
	attacker: Model.DataPiece,
	moving_piece: Model.DataPiece
) -> bool:
	for node in board.player_pieces[player_number - 1]:
		var ally := node as Model.DataPiece
		if ally == null or ally == moving_piece:
			continue

		var ally_moves: Array[Vector2i] = ally.cur_moves
		if ally is Model.DataTowerRotatePiece:
			ally_moves = (ally as Model.DataTowerRotatePiece).cur_possible_rotate_moves

		if ally_moves.has(attacker.get_cur_pos()):
			return true

	return false

func is_destination_guarded(
	moving_piece: Model.DataPiece,
	destination: Vector2i,
	captured: Model.DataPiece
) -> bool:
	var visible_attackers: Array[Model.DataPiece] = []

	for node in board.player_pieces[1 if player_number == 2 else 0]:
		var enemy := node as Model.DataPiece
		if enemy == null or enemy == captured:
			continue
		if not board.hasCellInVision(player_number, enemy.get_cur_pos()):
			continue

		var enemy_moves: Array[Vector2i] = enemy.cur_moves
		if enemy is Model.DataTowerRotatePiece:
			enemy_moves = (enemy as Model.DataTowerRotatePiece).cur_possible_rotate_moves

		if enemy_moves.has(destination):
			visible_attackers.append(enemy)

	if visible_attackers.is_empty():
		return false

	for attacker in visible_attackers:
		var attacker_is_guarded := false

		for node in board.player_pieces[player_number - 1]:
			var ally := node as Model.DataPiece
			if ally == null or ally == moving_piece:
				continue

			var ally_moves: Array[Vector2i] = ally.cur_moves
			if ally is Model.DataTowerRotatePiece:
				ally_moves = (ally as Model.DataTowerRotatePiece).cur_possible_rotate_moves

			if ally_moves.has(attacker.get_cur_pos()):
				attacker_is_guarded = true
				break

		if not attacker_is_guarded:
			return false

	return true

func get_moves_from_position(enemy: Model.DataPiece, position: Vector2i) -> Array[Vector2i]:
	if enemy is Model.DataTowerRotatePiece:
		var tower := enemy as Model.DataTowerRotatePiece
		var saved_direction := tower.cur_direction
		var saved_moves := tower.cur_moves.duplicate()
		var saved_rotate_moves := tower.cur_possible_rotate_moves.duplicate()

		var moves := tower.generate_all_possible_moves_with_rotation(position)

		tower.cur_direction = saved_direction
		tower.cur_moves = saved_moves
		tower.cur_possible_rotate_moves = saved_rotate_moves
		return moves

	var saved_moves := enemy.cur_moves.duplicate()
	var moves := enemy.generate_possible_moves(position)
	enemy.cur_moves = saved_moves
	return moves


func is_guarded_against_attacker(
	moving_piece: Model.DataPiece,
	attacker_position: Vector2i
) -> bool:
	for node in board.player_pieces[player_number - 1]:
		var ally := node as Model.DataPiece
		if ally == null or ally == moving_piece:
			continue

		var ally_moves: Array[Vector2i] = ally.cur_moves
		if ally is Model.DataTowerRotatePiece:
			ally_moves = (ally as Model.DataTowerRotatePiece).cur_possible_rotate_moves

		if ally_moves.has(attacker_position):
			return true

	return false

func score_move(piece: Model.DataPiece, destination: Vector2i, core_under_attack: bool) -> float:
	var enemy_player := 1 if player_number == 2 else 2
	var defensive_factor := get_defensive_factor()
	var own_core := find_core(player_number)

	if own_core == null:
		return 0.0


	var total_captures := (
		board.player_captures[0].size()
		+ board.player_captures[1].size()
	)
	var game_progress: float = clampf(
		float(total_captures)
		/ float(CORE_SUPPORT_ENDGAME_CAPTURE_COUNT),
		0.0,
		1.0
	)
	var protect_eyes_early := total_captures < EARLY_EYE_CAPTURE_LIMIT

	var captured: Model.DataPiece = null
	if board.hasCellInVision(player_number, destination):
		captured = board.get_enemy_piece_at_cell(destination, enemy_player)

	var is_recapture := (
		captured != null
		and captured.get_instance_id() == last_enemy_capturer_id
	)

	var score: float = 0.0


	var captured_threatens_core := (
		captured != null
		and get_capture_moves(captured).has(own_core.get_cur_pos())
	)

	var non_core_pieces_left := count_non_core_pieces()

	if core_under_attack and captured_threatens_core:
		if piece is Model.DataCorePiece:
			if non_core_pieces_left <= CORE_CAPTURE_ENDGAME_PIECES:
				score += 1600.0
			else:
				score -= 5000.0
		else:
			score += 2000.0
	elif core_under_attack and piece is Model.DataCorePiece:
		score += 100.0

	var core_position_after: Vector2i = own_core.get_cur_pos()
	if piece is Model.DataCorePiece:
		core_position_after = destination

	var own_support_after := count_core_support(
		player_number,
		core_position_after,
		piece,
		destination
	)

	var old_position := piece.get_cur_pos()

	var core_position := own_core.get_cur_pos()
	var support_before := count_core_support(player_number, core_position)
	var is_last_core_supporter := (
		piece.cur_vision.has(core_position)
		and support_before == 1
	)

	if (
		protect_eyes_early 
		and piece is Model.DataEyePiece
		and not is_running_away(piece, destination)
	):
		var distance_from_core := hex_distance(
			old_position,
			own_core.get_cur_pos()
		)
		var destination_from_core := hex_distance(
			destination,
			own_core.get_cur_pos()
		)

		if destination_from_core > 3:
			score -= float(destination_from_core - 3) * 40.0

		if destination_from_core > distance_from_core:
			score -= float(destination_from_core - distance_from_core) * 25.0

		var cover_before := count_possible_eye_cover(old_position)

		var cover_after := count_possible_eye_cover(
			destination,
			piece,
			destination
		)

		score += float(cover_after - cover_before) * 35.0

	var new_vision: Array[Vector2i] = piece.get_potential_vision(destination)

	score += score_scouting_action(
		piece,
		old_position,
		destination,
		enemy_player
	)

	if piece is Model.DataTowerRotatePiece and not should_keep_scouting(enemy_player):
		for node in board.player_pieces[enemy_player - 1]:
			var enemy := node as Model.DataPiece
			if enemy == null:
				continue

			var enemy_cell := enemy.get_cur_pos()
			if (
				new_vision.has(enemy_cell)
				and not board.hasCellInVision(player_number, enemy_cell)
			):
				score += 100.0

	if not (piece is Model.DataEyePiece):
		for spawn_cell in board.get_possible_spawn_locations():
			if not board.hasCellInVision(player_number, spawn_cell):
				var progress := _wall_route_progress(piece,old_position, destination, spawn_cell)
				score += float(progress) * 2.0

	for last_seen_position in enemy_last_seen.values():
		if not board.hasCellInVision(player_number, last_seen_position):
			var progress := _wall_route_progress(piece, old_position, destination, last_seen_position)
			score += float(progress) * 3.0


	if (piece is Model.DataTowerRotatePiece or piece is Model.DataHopPiece):
		var vision_without_piece := {}

		for node in board.player_pieces[player_number - 1]:
			var ally := node as Model.DataPiece
			if ally == null or ally == piece:
				continue

			for cell in ally.cur_vision:
				vision_without_piece[cell] = true

		for node in board.player_pieces[enemy_player - 1]:
			var enemy := node as Model.DataPiece
			if enemy == null:
				continue

			var enemy_cell := enemy.get_cur_pos()
			if (
				new_vision.has(enemy_cell)
				and not vision_without_piece.has(enemy_cell)
			):
				score -= float(piece.piece_value) * 5.0

	if not (piece is Model.DataCorePiece):
		var cover_before := count_possible_eye_cover(old_position)
		var cover_after := count_possible_eye_cover(
			destination,
			piece,
			destination
		)

		score += float(cover_after - cover_before) * 35.0
		score *= maxf(1.0, float(piece.piece_value))

	# if core_under_attack and piece is Model.DataCorePiece:
	# 	score += 1000.0




	if captured != null:

		if piece is Model.DataCorePiece and has_non_core_capture(captured):
			score -= 1000.0

		var capture_reward := 70.0 + float(captured.piece_value) * 35.0
		var is_lower_value_capture :bool = captured.piece_value < piece.piece_value

		if is_lower_value_capture and not is_recapture:
			var value_gap: float = (
				float(piece.piece_value) - float(captured.piece_value)
			)

			# Initially discourage spending stronger units on cheaper targets.
			capture_reward *= lerpf(0.1, 0.75, game_progress)

			# Relax the extra penalty as the game progresses.
			if not captured_threatens_core:
				score -= value_gap * lerpf(70.0, 10.0, game_progress)

		score += capture_reward

		if not is_last_core_supporter:
			var distance_from_core := hex_distance(old_position, core_position)
			if distance_from_core <= 4:
				score += (
					float(5 - distance_from_core)
					* CORE_GUARD_CAPTURE_BONUS_PER_HEX
				)


		if captured is Model.DataEyePiece:
			var value_gap: float = (
				float(captured.piece_value) - float(piece.piece_value)
			)
			if value_gap > 0.0:
				var cheaper_piece_factor: float = (
					value_gap / maxf(1.0, float(captured.piece_value))
				)
				score += 500.0 * cheaper_piece_factor

		if captured.piece_value >= piece.piece_value:
			score += 200.0

		if board.can_enemy_recapture_after_move(piece, destination, captured):
			var recapture_penalty := float(piece.piece_value) * 25.0
			score -= recapture_penalty

		var has_more_valuable_capture := false

		for node in board.player_pieces[enemy_player - 1]:
			var enemy := node as Model.DataPiece
			if enemy == null or enemy == captured:
				continue

			if (
				board.hasCellInVision(player_number, enemy.get_cur_pos())
				and get_capture_moves(piece).has(enemy.get_cur_pos())
				and enemy.piece_value > captured.piece_value
			):
				has_more_valuable_capture = true
				break

		if (
			not has_more_valuable_capture
			and piece.piece_value == captured.piece_value
		):
			score += 60.0

	if captured != null and captured.piece_value <= 5:
		for ally_node in board.player_pieces[player_number - 1]:
			var ally := ally_node as Model.DataPiece
			if ally == null or ally == piece or ally is Model.DataCorePiece:
				continue

			if ally.cur_moves.has(captured.get_cur_pos()):
				score += 300.0
				break

	var visible_enemy_core := find_visible_core(enemy_player)
	if visible_enemy_core != null:
		var enemy_core_position := visible_enemy_core.get_cur_pos()

		if captured != null and captured.cur_vision.has(enemy_core_position):
			score += 30.0

		var potential_vision: Array[Vector2i] = piece.get_potential_vision(destination)
		if (
			potential_vision.has(enemy_core_position)
			and not piece.cur_vision.has(enemy_core_position)
		):
			score += 18.0

		var progress := _wall_route_progress(
			piece, piece.get_cur_pos(), destination, enemy_core_position
		)
		score += float(progress) * 2.5

	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if enemy == null or enemy == captured:
			continue

		var enemy_cell := enemy.get_cur_pos()
		if not board.hasCellInVision(player_number, enemy_cell):
			continue

		var progress := _wall_route_progress(piece, piece.get_cur_pos(), destination, enemy_cell)
		score += float(progress) * 4.0

		var potential_vision := piece.get_potential_vision(destination)
		if potential_vision.has(enemy_cell) and not piece.cur_vision.has(enemy_cell):
			score += 16.0

	var newly_seen_cells := 0
	for cell in new_vision:
		if not board.hasCellInVision(player_number, cell):
			newly_seen_cells += 1

	var scouting_factor := 1.0 / (1.0 + float(piece.piece_value) * 0.35)

	if piece is Model.DataTowerRotatePiece:
		if not is_move_threatened(destination):
			scouting_factor = 2.0
	elif piece is Model.DataHopPiece:
		if not _has_attack_support(piece, destination):
			scouting_factor = 0.0
	elif piece is Model.DataEyePiece:
		scouting_factor = 0.0

	score += float(newly_seen_cells) * 2.5 * scouting_factor

	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if enemy == null:
			continue

		var enemy_cell := enemy.get_cur_pos()
		if (
			not board.hasCellInVision(player_number, enemy_cell)
			and new_vision.has(enemy_cell)
		):
			score += 90.0 * scouting_factor

	if not piece is Model.DataCorePiece:
		for node in board.player_pieces[player_number - 1]:
			var ally := node as Model.DataPiece
			if ally == null or ally == piece or ally is Model.DataCorePiece:
				continue

			var distance_before := hex_distance(old_position, ally.get_cur_pos())
			var distance_after := hex_distance(destination, ally.get_cur_pos())

			if distance_after <= 3:
				score += 2.0

			if distance_after < distance_before and distance_after <= 5:
				score += 2.0

			for cell in new_vision:
				if ally.cur_vision.has(cell) and not piece.cur_vision.has(cell):
					score += 0.1

	for node in board.player_pieces[player_number - 1]:
		var ally := node as Model.DataPiece
		if ally == null or ally == piece:
			continue

		if board.get_guarders(ally).has(piece):
			if not new_vision.has(ally.get_cur_pos()):
				score -= 60.0
	
	# Start with four Core supporters, gradually reducing toward one.
	var desired_support: int = int(round(
		lerpf(4.0, 1.0, game_progress)
	))

	var support_shortfall: int = maxi(
		0, desired_support - own_support_after
	)

	score -= float(support_shortfall) * 1000.0

	# Never treat an unsupported Core as an acceptable tradeoff.
	if own_support_after == 0:
		score -= 100000.0

	var threatened_before := false
	var threatened_after := false

	for node in board.player_pieces[enemy_player - 1]:
		var enemy_piece := node as Model.DataPiece
		if enemy_piece == null or enemy_piece == captured:
			continue
		if not board.hasCellInVision(player_number, enemy_piece.get_cur_pos()):
			continue

		if enemy_piece.cur_moves.has(old_position):
			threatened_before = true

		var enemy_moves: Array[Vector2i] = enemy_piece.cur_moves
		if enemy_piece is Model.DataTowerRotatePiece:
			enemy_moves = (enemy_piece as Model.DataTowerRotatePiece).cur_possible_rotate_moves

		if enemy_moves.has(destination):
			threatened_after = true
			var value := float(piece.piece_value)
			var attacker_value := float(enemy_piece.piece_value)

			var loss_penalty := 300.0 + value * value * 40.0
			loss_penalty *= defensive_factor

			if value > attacker_value:
				loss_penalty += (value - attacker_value) * 120.0

			if is_enemy_guarded_by_ally(enemy_piece, piece):
				loss_penalty *= 0.7

			score -= loss_penalty
	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if enemy == null:
			continue

		var enemy_id := enemy.get_instance_id()
		if not enemy_last_seen.has(enemy_id):
			continue

		if board.hasCellInVision(player_number, enemy.get_cur_pos()):
			continue

		var last_position: Vector2i = enemy_last_seen[enemy_id]
		var age := cpu_turn_count - int(enemy_last_seen_turn.get(enemy_id, cpu_turn_count))
		if age > 4:
			continue

		var remembered_moves := get_moves_from_position(enemy, last_position)
		if not remembered_moves.has(destination):
			continue

		var confidence := pow(0.65, float(age))
		var value := float(piece.piece_value)
		var remembered_penalty := (
			(80.0 + value * value * 10.0)
			* confidence
			* defensive_factor
		)

		if is_guarded_against_attacker(piece, last_position):
			remembered_penalty *= 0.25

		score -= remembered_penalty

	if threatened_before and not threatened_after:
		score += 250.0 + float(piece.piece_value) * 100.0

	if not threatened_after:
		if (
			piece is Model.DataCorePiece
			and non_core_pieces_left <= CORE_MOVE_ENDGAME_PIECES_LEFT
			and own_support_after >= 2
		):
			score += CORE_MOVE_ENDGAME_BONUS
		elif (
			piece is Model.DataEyePiece
			and non_core_pieces_left <= EYE_MOVE_ENDGAME_PIECES_LEFT
		):
			score += EYE_MOVE_ENDGAME_BONUS

	if recent_piece_ids.has(piece.get_instance_id()):
		score -= 14.0

	var eye_forks_enabled := non_core_pieces_left <= EYE_MOVE_ENDGAME_PIECES_LEFT
	var can_score_fork := (
		not (piece is Model.DataCorePiece)
		and not threatened_after
		and (
			not (piece is Model.DataEyePiece)
			or (eye_forks_enabled and board.is_guarded(piece))
		)
	)

	if can_score_fork:
		var forks_before := count_attacked_enemies(piece, old_position)
		var forks_after := count_attacked_enemies(piece, destination)

		if forks_after >= 2 and forks_after > forks_before:
			if piece is Model.DataEyePiece:
				score += 60.0
			else:
				score += minf(
					25.0,
					float(forks_after - forks_before) * 12.0
				)


	score -= float(piece.piece_value) * 5.0

	if piece is Model.DataTowerRotatePiece and not threatened_after:
		var sentry := piece as Model.DataTowerRotatePiece
		score += clampf(
			6.0 * score_tower_rotation(sentry, new_vision, enemy_player),
			-120.0,
			120.0
		)

	if not threatened_after and should_keep_scouting(enemy_player):
		for node in board.player_pieces[enemy_player - 1]:
			var enemy := node as Model.DataPiece
			if enemy == null or enemy.is_queued_for_deletion():
				continue

			var enemy_cell := enemy.get_cur_pos()
			if (
				new_vision.has(enemy_cell)
				and not board.hasCellInVision(player_number, enemy_cell)
			):
				score += SCOUT_REVEAL_WEIGHT * enemy_protection_weight(enemy)

	if is_recapture:
		if captured is Model.DataEyePiece:
			score += EYE_RECAPTURE_BONUS * defensive_factor
		else:
			score += RECAPTURE_BONUS * defensive_factor

	var is_eye_or_triangle := (
		piece is Model.DataEyePiece
		or piece is Model.DataTriangleOddPiece
		or piece is Model.DataTriangleEvenPiece
	)

	if is_eye_or_triangle and captured == null:
		var possible_moves := moves_from_position(piece, destination)
		var threatens_enemy_eye := false

		for node in board.player_pieces[enemy_player - 1]:
			var enemy := node as Model.DataPiece
			if enemy == null or not (enemy is Model.DataEyePiece):
				continue

			var enemy_cell := enemy.get_cur_pos()
			if (
				board.hasCellInVision(player_number, enemy_cell)
				or new_vision.has(enemy_cell)
			) and possible_moves.has(enemy_cell):
				threatens_enemy_eye = true
				break

		if threatens_enemy_eye and is_unprotected_move(piece, destination):
			score -= UNGUARDED_EYE_THREAT_PENALTY

	if (
		difficulty < 4
		and total_captures < EARLY_GAME_CAPTURE_LIMIT
		and piece is Model.DataHopPiece
		and _has_attack_support(piece, destination)
	):
		var tower_lead := mini(
			maxi(0, early_tower_move_count - early_hop_move_count),
			MAX_HOP_CATCH_UP_BONUS
		)
		score += EARLY_HOP_MOVE_BONUS + float(tower_lead) * HOP_CATCH_UP_BONUS

	if difficulty >= 4 and not piece is Model.DataCorePiece:
		if not moved_piece_ids.has(piece.get_instance_id()):
			if not threatened_after and own_support_after >= MIN_EARLY_CORE_SUPPORT:
				score += 40.0
	
	if piece is Model.DataCorePiece:
		if not core_under_attack and captured == null:
			if non_core_pieces_left > CORE_MOVE_ENDGAME_PIECES_LEFT:
				score -= 600.0

				if own_support_after < support_before:
					score -= (
						float(support_before - own_support_after)
						* 200.0
					)

	var exposure_score: float = score_exposure_change(
		piece, destination
	)

	# Concealment matters less when fighting or escaping danger.
	if captured != null or core_under_attack:
		exposure_score *= 0.25

	score += exposure_score

	return score


func find_core(player_id: int) -> Model.DataCorePiece:
	for node in board.player_pieces[player_id - 1]:
		if node is Model.DataCorePiece:
			return node as Model.DataCorePiece
	return null

func should_keep_scouting(enemy_player: int) -> bool:
	var alive_count := 0
	var visible_count := 0

	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if enemy == null or enemy.is_queued_for_deletion():
			continue

		alive_count += 1
		if board.hasCellInVision(player_number, enemy.get_cur_pos()):
			visible_count += 1

	return alive_count > 0 and visible_count * 4 < alive_count


func enemy_protection_weight(enemy: Model.DataPiece) -> float:
	var protection := 0

	for node in board.player_pieces[enemy.owned_player - 1]:
		var ally := node as Model.DataPiece
		if ally == null or ally == enemy:
			continue

		if ally.cur_vision.has(enemy.get_cur_pos()):
			protection += 1

	return 1.0 + minf(float(protection) * 0.5, 2.0)

func score_exposure_change(
	piece: Model.DataPiece,
	destination: Vector2i
) -> float:
	var enemy_player: int = 3 - player_number
	var known_enemy_vision: Dictionary = {}
	var observer_count: int = 0

	# Only use enemy pieces the CPU can currently see.
	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if not board.hasCellInVision(
			player_number, enemy.get_cur_pos()
		):
			continue

		observer_count += 1
		for cell in enemy.cur_vision:
			known_enemy_vision[cell] = true

	# No known observers does not prove that the move is concealed.
	if observer_count == 0:
		return 0.0

	var exposed_before: bool = known_enemy_vision.has(
		piece.get_cur_pos()
	)
	var exposed_after: bool = known_enemy_vision.has(destination)

	var captures: int = (
		board.player_captures[0].size()
		+ board.player_captures[1].size()
	)
	var opening_weight: float = lerpf(
		1.0, 0.4, clampf(float(captures) / 20.0, 0.0, 1.0)
	)

	var exposure_cost: float = (
		10.0 + float(piece.piece_value) * 8.0
	)
	if piece is Model.DataCorePiece:
		exposure_cost = 160.0
	elif piece is Model.DataEyePiece:
		exposure_cost = 120.0

	exposure_cost *= opening_weight

	if exposed_after and not exposed_before:
		return -exposure_cost

	if exposed_before and not exposed_after:
		return exposure_cost * 0.25

	# Reward useful concealed exploration, rather than hiding alone.
	if not exposed_after and not piece is Model.DataCorePiece:
		var new_cells: int = 0
		for cell in piece.get_potential_vision(destination):
			if not board.hasCellInVision(player_number, cell):
				new_cells += 1

		return minf(
			float(new_cells) * 2.0
			/ maxf(1.0, float(piece.piece_value)),
			20.0
		)

	return 0.0

func score_scouting_action(
	piece: Model.DataPiece,
	old_position: Vector2i,
	destination: Vector2i,
	_enemy_player: int
) -> float:
	if piece is Model.DataCorePiece:
		return 0.0

	var vision: Array[Vector2i] = piece.get_potential_vision(
		destination
	)

	var newly_seen: int = 0

	for cell in vision:
		if not board.hasCellInVision(player_number, cell):
			newly_seen += 1

	var value: float = maxf(1.0, float(piece.piece_value))
	var cheap_scout: float = 1.0 / (1.0 + value * 0.75)

	var score: float = (
		float(newly_seen) * 2.5 * cheap_scout
	)

	if difficulty >= 4:
		score += spawn_knowledge.vision_bonus(vision) * cheap_scout

	return score



func find_visible_core(player_id: int) -> Model.DataCorePiece:
	var core := find_core(player_id)
	if core == null:
		return null

	if board.hasCellInVision(player_number, core.get_cur_pos()):
		return core
	return null


func count_core_support(
	player_id: int,
	core_position: Vector2i,
	moving_piece: Model.DataPiece = null,
	destination: Vector2i = Vector2i.ZERO,
	removed_piece: Model.DataPiece = null
) -> int:
	var count := 0

	for node in board.player_pieces[player_id - 1]:
		var piece := node as Model.DataPiece
		if piece == null or piece is Model.DataCorePiece or piece == removed_piece:
			continue

		var vision: Array[Vector2i]
		if piece == moving_piece:
			vision = piece.get_potential_vision(destination)
		else:
			vision = piece.cur_vision

		if vision.has(core_position):
			count += 1

	return count

func count_possible_eye_cover(
	eye_position: Vector2i,
	moving_piece: Model.DataPiece = null,
	_moving_destination: Vector2i = Vector2i.ZERO
) -> int:
	var count: int = int(cpu_cover_counts.get(eye_position, 0))

	if is_instance_valid(moving_piece):
		var own_coverage: Dictionary = cpu_cover_by_piece.get(
			moving_piece.get_instance_id(),
			{}
		)

		if own_coverage.has(eye_position):
			count -= 1

	return count

func get_capture_moves(piece: Model.DataPiece) -> Array[Vector2i]:
	if piece is Model.DataTowerRotatePiece:
		var tower := piece as Model.DataTowerRotatePiece
		return tower.generate_all_possible_moves_with_rotation(
			tower.get_cur_pos()
		)

	return piece.cur_moves

func has_non_core_capture(target: Model.DataPiece) -> bool:
	var enemy_cell := target.get_cur_pos()

	for node in board.player_pieces[player_number - 1]:
		var ally := node as Model.DataPiece
		if ally == null or ally is Model.DataCorePiece:
			continue

		if (
			board.hasCellInVision(player_number, enemy_cell)
			and get_capture_moves(ally).has(enemy_cell)
		):
			return true

	return false

func count_attacked_enemies(
	piece: Model.DataPiece,
	destination: Vector2i
) -> int:
	var potential_moves: Array[Vector2i] = get_moves_from_position(
		piece,
		destination
	)

	var enemy_player := 1 if player_number == 2 else 2
	var attacked := 0

	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece

		if enemy == null:
			continue

		if not board.hasCellInVision(
			player_number,
			enemy.get_cur_pos()
		):
			continue

		if potential_moves.has(enemy.get_cur_pos()):
			attacked += 1

	return attacked

func hex_distance(a: Vector2i, b: Vector2i) -> int:
	var cube_a := Model.DataBoard.offset_to_cube(a)
	var cube_b := Model.DataBoard.offset_to_cube(b)

	return maxi(
		maxi(abs(cube_a.x - cube_b.x), abs(cube_a.y - cube_b.y)),
		abs(cube_a.z - cube_b.z)
	)

var _wall_route_distances: Dictionary = {}


func _build_wall_route_distances(target: Vector2i) -> Dictionary:
	var distances: Dictionary = {}
	if not board.is_walkable_cell(target):
		return distances

	var frontier: Array[Vector2i] = [target]
	distances[target] = 0
	var read_index := 0

	while read_index < frontier.size():
		var cell := frontier[read_index]
		read_index += 1
		var next_distance := int(distances[cell]) + 1

		for direction in range(6):
			var line: Array[Vector2i] = board.get_line_from_center(
				cell, direction, 1
			)
			var neighbor: Vector2i = line.back()
			if distances.has(neighbor) or not board.is_walkable_cell(neighbor):
				continue

			distances[neighbor] = next_distance
			frontier.append(neighbor)

	return distances


var _route_predecessors: Dictionary = {}
var _piece_route_distances: Dictionary = {}


func _route_pattern(piece: Model.DataPiece) -> String:
	if piece is Model.DataHopPiece:
		return "hop"
	if piece is Model.DataTriangleOddPiece:
		return "odd"
	if piece is Model.DataTriangleEvenPiece:
		return "even"
	if piece is Model.DataTowerRotatePiece:
		return "tower"
	return "ray"


func _terrain_landings(
	origin: Vector2i, pattern: String, move_range: int
) -> Array[Vector2i]:
	var landings: Array[Vector2i] = []

	if pattern == "tower":
		for facing in range(6):
			var first: Array[Vector2i] = board.get_line_from_center(
				origin, facing, 10
			)
			var second: Array[Vector2i] = board.get_line_from_center(
				origin, (facing + 1) % 6, 10
			)

			for step in range(2, mini(first.size(), second.size()), 2):
				var cross: Array[Vector2i] = board.cached_hex_line(
					first[step], second[step]
				)
				landings.append(cross[cross.size() / 2])

		return landings

	var directions := [0, 1, 2, 3, 4, 5]
	if pattern == "odd":
		directions = [0, 2, 4]
	elif pattern == "even":
		directions = [1, 3, 5]

	for direction: int in directions:
		var line: Array[Vector2i] = board.get_line_from_center(
			origin, direction, move_range
		)

		if pattern == "hop":
			landings.append(line.back())
		else:
			for index in range(1, line.size()):
				landings.append(line[index])

	return landings

var _spawn_view_routes: Dictionary = {}


func _view_route_remaining(
	piece: Model.DataPiece,
	destination: Vector2i,
	target: Vector2i
) -> int:
	# These pieces have position-based vision and fixed movement patterns.
	# Sentry vision also depends on its facing.
	if not (
		piece is Model.DataHopPiece
		or piece is Model.DataTriangleOddPiece
		or piece is Model.DataTriangleEvenPiece
	):
		return -1

	var pattern := _route_pattern(piece)
	var profile := "%s:%d" % [pattern, piece.move_range]
	var key := "%s:%d:%d:%d" % [
		profile, piece.vision_range, target.x, target.y
	]

	if not _spawn_view_routes.has(key):
		if not _route_predecessors.has(profile):
			_route_predecessors[profile] = _build_route_predecessors(
				pattern, piece.move_range
			)
			_piece_route_distances[profile] = {}

		var predecessors: Dictionary = _route_predecessors[profile]
		var distances: Dictionary = {}
		var frontier: Array[Vector2i] = []

		for cell: Vector2i in board.board_tiles:
			if not board.is_walkable_cell(cell):
				continue
			if hex_distance(cell, target) > piece.vision_range:
				continue
			if piece.get_potential_vision(cell).has(target):
				distances[cell] = 0
				frontier.append(cell)

		var index := 0
		while index < frontier.size():
			var cell := frontier[index]
			index += 1

			for previous: Vector2i in predecessors.get(cell, []):
				if distances.has(previous):
					continue
				distances[previous] = int(distances[cell]) + 1
				frontier.append(previous)

		_spawn_view_routes[key] = distances

	var routes: Dictionary = _spawn_view_routes[key]
	var origin := piece.get_cur_pos()
	if not routes.has(destination):
		return -1

	var remaining := int(routes[destination])
	if routes.has(origin) and remaining >= int(routes[origin]):
		return -1

	return remaining

func _has_attack_support(piece: Model.DataPiece, cell: Vector2i) -> bool:
	for ally: Model.DataPiece in board.player_pieces[piece.owned_player - 1]:
		if ally == piece or ally is Model.DataCorePiece:
			continue
		if ally.cur_moves.has(cell):
			return true

	return false

func _has_combat_vision(cell: Vector2i) -> bool:
	for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
		if (
			ally is Model.DataTriangleOddPiece
			or ally is Model.DataTriangleEvenPiece
			or ally is Model.DataTowerRotatePiece
		):
			if ally.cur_vision.has(cell):
				return true
	return false


func _leading_flake(target: Vector2i) -> Model.DataHopPiece:
	var leader: Model.DataHopPiece = null
	var best_distance := 1_000_000

	for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
		var flake := ally as Model.DataHopPiece
		if flake == null:
			continue

		var distance := hex_distance(flake.get_cur_pos(), target)
		if distance < best_distance:
			best_distance = distance
			leader = flake

	return leader

func _spawn_route_bonus(
	piece: Model.DataPiece,
	destination: Vector2i,
	target: Vector2i,
	leader: Model.DataHopPiece,
	leader_needs_support: bool
) -> float:
	if piece is Model.DataHopPiece:
		if not _has_attack_support(piece, destination):
			return 0.0
	var remaining := _view_route_remaining(piece, destination, target)
	var bonus := 0.0

	if remaining >= 0:
		if piece is Model.DataHopPiece:
			if remaining == 0:
				bonus = 150.0
			elif _has_combat_vision(destination):
				bonus = 90.0
			elif piece == leader and leader_needs_support:
				bonus = 20.0
			else:
				# Let a cheap scout take the first step beyond friendly vision.
				bonus = 65.0
		else:
			bonus = 105.0 if remaining == 0 else 45.0

	var is_trihex := (
		piece is Model.DataTriangleOddPiece
		or piece is Model.DataTriangleEvenPiece
	)
	var center := board.board_center
	var center_visible := board.hasCellInVision(player_number, center)
	var center_remaining := -1

	if not center_visible:
		center_remaining = _view_route_remaining(piece, destination, center)
		if center_remaining >= 0:
			if piece is Model.DataHopPiece:
				if remaining == 0 or center_remaining == 0:
					bonus = maxf(bonus, 135.0)
				elif piece != leader or not leader_needs_support:
					bonus = maxf(bonus, 95.0)
			elif is_trihex:
				bonus = maxf(bonus, 85.0 if center_remaining == 0 else 55.0)

	if is_trihex and leader_needs_support and leader != null:
		var escort_remaining := _view_route_remaining(
			piece, destination, leader.get_cur_pos()
		)
		if escort_remaining == 0:
			# This move actually brings the scout into friendly combat vision.
			bonus = maxf(bonus, 110.0)
		elif escort_remaining > 0 and (remaining >= 0 or center_remaining >= 0):
			# A setup move earns escort credit when it also advances an objective.
			bonus = maxf(bonus, 75.0)

	return bonus

func _build_route_predecessors(pattern: String, move_range: int) -> Dictionary:
	var predecessors: Dictionary = {}

	for origin: Vector2i in board.board_tiles:
		if not board.is_walkable_cell(origin):
			continue

		for landing: Vector2i in _terrain_landings(origin, pattern, move_range):
			if landing == origin or not board.is_walkable_cell(landing):
				continue

			if pattern == "odd" or pattern == "even":
				if hex_distance(origin, landing) > 3:
					continue
				if not board.can_see_cell(origin, landing):
					continue

			# Record where a piece can move FROM to reach this landing.
			# This preserves the Triangles' directional movement.
			if not predecessors.has(landing):
				predecessors[landing] = []
			predecessors[landing].append(origin)

	return predecessors


func _build_piece_route_distances(
	target: Vector2i, predecessors: Dictionary
) -> Dictionary:
	var distances: Dictionary = {}
	if not board.is_walkable_cell(target):
		return distances

	var frontier: Array[Vector2i] = [target]
	distances[target] = 0
	var read_index := 0

	while read_index < frontier.size():
		var cell := frontier[read_index]
		read_index += 1
		var next_distance := int(distances[cell]) + 1

		for previous: Vector2i in predecessors.get(cell, []):
			if distances.has(previous):
				continue
			distances[previous] = next_distance
			frontier.append(previous)

	return distances


func _wall_route_progress(
	piece: Model.DataPiece,
	origin: Vector2i,
	destination: Vector2i,
	target: Vector2i
) -> int:
	var pattern := _route_pattern(piece)
	if board.wall_cells.is_empty() and pattern != "odd" and pattern != "even":
		return hex_distance(origin, target) - hex_distance(destination, target)

	var profile := "%s:%d" % [pattern, piece.move_range]

	if not _route_predecessors.has(profile):
		_route_predecessors[profile] = _build_route_predecessors(
			pattern, piece.move_range
		)
		_piece_route_distances[profile] = {}

	var routes: Dictionary = _piece_route_distances[profile]
	if not routes.has(target):
		routes[target] = _build_piece_route_distances(
			target, _route_predecessors[profile]
		)

	var distances: Dictionary = routes[target]
	if not distances.has(origin) or not distances.has(destination):
		return 0

	return int(distances[origin]) - int(distances[destination])

func _trihex_reinforcement_bonus(
	piece: Model.DataPiece,
	destination: Vector2i,
	enemy_player: int
) -> float:
	if not (
		piece is Model.DataTriangleOddPiece
		or piece is Model.DataTriangleEvenPiece
	):
		return 0.0

	var origin := piece.get_cur_pos()
	var engaged_targets: Array[Vector2i] = []

	for enemy: Model.DataPiece in board.player_pieces[enemy_player - 1]:
		var target := enemy.get_cur_pos()
		if not board.hasCellInVision(player_number, target):
			continue

		# This Trihex can already participate in a visible fight.
		if piece.cur_moves.has(target):
			return 0.0

		var enemy_moves := enemy.cur_moves
		if enemy is Model.DataTowerRotatePiece:
			enemy_moves = (enemy as Model.DataTowerRotatePiece).cur_possible_rotate_moves

		for ally: Model.DataPiece in board.player_pieces[player_number - 1]:
			if ally == piece:
				continue
			if enemy_moves.has(ally.get_cur_pos()) or ally.cur_moves.has(target):
				engaged_targets.append(target)
				break

	for target in engaged_targets:
		if _wall_route_progress(piece, origin, destination, target) > 0:
			return 10.0

	return 0.0

func rotate_towers_for_turn() -> void:
	var enemy_player := 1 if player_number == 2 else 2

	for node in board.player_pieces[player_number - 1]:
		if _cancelled():
			return
		var tower := node as Model.DataTowerRotatePiece
		if tower == null:
			continue

		tower.clear_rotate_maps()
		tower.generate_possible_moves(tower.get_cur_pos())

		var best_key := ""
		var best_score: float = 0.0

		for key in ["pivot1", "pivot2"]:
			var pivot: Vector2i = tower.rotate_map[key]
			if not board.cell_in_board(pivot):
				continue

			var new_direction := tower.cur_direction
			if key == "pivot1":
				new_direction = posmod(tower.cur_direction - 1, 6)
			else:
				new_direction = posmod(tower.cur_direction + 1, 6)

			var new_vision := tower.get_potential_vision(
				tower.get_cur_pos(),
				new_direction
			)
			if not _tower_rotation_preserves_support(tower, new_direction):
				continue

			var score := score_tower_rotation(
				tower, new_vision, enemy_player
			)
			score += _tower_rotation_tactical_bonus(
				tower, new_direction
			)
			if score > best_score:
				best_score = score
				best_key = key

		if best_key != "":
			if best_key == "pivot1":
				tower.cur_direction = posmod(tower.cur_direction - 1, 6)
			else:
				tower.cur_direction = posmod(tower.cur_direction + 1, 6)

			tower.cur_vision = tower.get_potential_vision(
				tower.get_cur_pos(),
				tower.cur_direction
			)
			board.refresh_vision()
			remember_enemies_in_vision(tower.cur_vision)

func remember_enemies_in_vision(visible_cells: Array[Vector2i]) -> void:
	var enemy_player := 1 if player_number == 2 else 2

	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if enemy == null:
			continue

		var enemy_position := enemy.get_cur_pos()
		if visible_cells.has(enemy_position):
			var enemy_id := enemy.get_instance_id()
			enemy_last_seen[enemy_id] = enemy_position
			enemy_last_seen_turn[enemy_id] = cpu_turn_count



func _tower_rotation_preserves_support(
	tower: Model.DataTowerRotatePiece,
	new_direction: int
) -> bool:
	var old_direction: int = tower.cur_direction
	var core := find_core(player_number)

	var new_vision: Array[Vector2i] = tower.get_potential_vision(
		tower.get_cur_pos(), new_direction
	)

	# Allow this tower to stop supporting the core if at least
	# two other supporters remain.
	if core != null:
		var core_cell: Vector2i = core.get_cur_pos()
		var support_before: int = count_core_support(
			player_number, core_cell
		)
		var support_after: int = support_before

		if tower.cur_vision.has(core_cell):
			support_after -= 1
		if new_vision.has(core_cell):
			support_after += 1

		var required_support: int = mini(2, support_before)
		required_support = maxi(1, required_support)

		if support_after < required_support:
			return false

	# Record allies this tower currently guards.
	board.regenerate_all_piece_moves(1, true)
	board.regenerate_all_piece_moves(2, true)

	var guarded_allies: Array[Model.DataPiece] = []
	for node in board.player_pieces[player_number - 1]:
		var ally := node as Model.DataPiece
		if ally == tower:
			continue
		if board.get_guarders(ally).has(tower):
			guarded_allies.append(ally)

	# Check the candidate orientation using the same guard rules.
	tower.cur_direction = new_direction
	tower.cur_vision = new_vision
	board.refresh_vision()
	board.regenerate_all_piece_moves(1, true)
	board.regenerate_all_piece_moves(2, true)

	var preserves_guards: bool = true
	for ally in guarded_allies:
		if board.get_guarders(ally).is_empty():
			preserves_guards = false
			break

	# Restore the original orientation and calculated state.
	tower.cur_direction = old_direction
	board.refresh_vision()
	board.regenerate_all_piece_moves(1, true)
	board.regenerate_all_piece_moves(2, true)

	return preserves_guards

func _tower_rotation_tactical_bonus(
	tower: Model.DataTowerRotatePiece,
	new_direction: int
) -> float:
	if difficulty < 4:
		return 0.0

	# Use part of the existing turn budget, not extra thinking time.
	var now: int = Time.get_ticks_msec()
	if turn_deadline <= now:
		return 0.0

	var probe = TacticalSearch.new()
	probe.cancellation = cancellation
	probe.cpu_player = player_number
	probe.enemy_player = 3 - player_number
	probe.deadline = mini(turn_deadline, now + 25)

	# Normal visibility only: hidden enemies are not copied.
	probe._build_simulation(board)

	var copy := probe.clones.get(
		tower.get_instance_id()
	) as Model.DataTowerRotatePiece

	if copy == null:
		probe.simulation.dispose()
		return 0.0

	var threats_before: int = probe._core_threat_count(player_number)
	var tactics_before: float = probe._tactical_score()

	if probe.timed_out:
		probe.simulation.dispose()
		return 0.0

	copy.cur_direction = new_direction
	probe._refresh()

	var threats_after: int = probe._core_threat_count(player_number)
	var tactics_after: float = probe._tactical_score()

	var timed_out: bool = probe.timed_out
	probe.simulation.dispose()

	if timed_out:
		return 0.0

	# Do not rotate into additional known core threats.
	if threats_after > threats_before:
		return -100000.0

	return (
		float(threats_before - threats_after) * 1200.0
		+ (tactics_after - tactics_before) * 0.35
	)


func score_tower_rotation(
	tower: Model.DataTowerRotatePiece,
	new_vision: Array[Vector2i],
	_enemy_player: int
) -> float:
	var other_vision: Dictionary = {}

	for node in board.player_pieces[player_number - 1]:
		var ally := node as Model.DataPiece

		if ally == null or ally == tower:
			continue

		for cell in ally.cur_vision:
			other_vision[cell] = true

	var old_unique := 0.0
	var new_unique := 0.0

	for cell in tower.cur_vision:
		if board.cell_in_board(cell) and not other_vision.has(cell):
			old_unique += 2.0 if hex_distance(cell, board.board_center) <= 2 else 1.0

	for cell in new_vision:
		if board.cell_in_board(cell) and not other_vision.has(cell):
			new_unique += 2.0 if hex_distance(cell, board.board_center) <= 2 else 1.0

	var score := new_unique - old_unique

	if difficulty >= 4:
		score += (
			spawn_knowledge.vision_bonus(new_vision)
			- spawn_knowledge.vision_bonus(tower.cur_vision)
		)

	return score


func has_visible_enemy_piece(enemy_player: int) -> bool:
	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		if enemy != null and board.hasCellInVision(
			player_number,
			enemy.get_cur_pos()
		):
			return true

	return false

func has_visible_attacker(piece: Model.DataPiece) -> bool:
	var enemy_player := 1 if player_number == 2 else 2
	var target_cell := piece.get_cur_pos()

	for node in board.player_pieces[enemy_player - 1]:
		var enemy_piece := node as Model.DataPiece
		if enemy_piece == null:
			continue

		if not board.hasCellInVision(player_number, enemy_piece.get_cur_pos()):
			continue

		if enemy_piece.cur_vision.has(target_cell):
			return true

	return false

func count_non_core_pieces() -> int:
	var count := 0

	for node in board.player_pieces[player_number - 1]:
		var piece := node as Model.DataPiece
		if piece != null and not (piece is Model.DataCorePiece):
			count += 1

	return count

func get_material_value(player_id: int) -> float:
	var total := 0.0

	for node in board.player_pieces[player_id - 1]:
		var piece := node as Model.DataPiece
		if piece == null or piece.is_queued_for_deletion():
			continue
		total += float(piece.piece_value)

	return total


func get_defensive_factor() -> float:
	var enemy_player := 1 if player_number == 2 else 2
	var deficit := (
		get_material_value(enemy_player)
		- get_material_value(player_number)
	)

	return 1.0 + minf(maxf(deficit, 0.0) / 20.0, 2.0)

func is_running_away(piece: Model.DataPiece, destination: Vector2i) -> bool:
	var current_position := piece.get_cur_pos()

	return (
		is_move_threatened(current_position)
		and not is_move_threatened(destination)
	)


func moves_from_position(piece: Model.DataPiece, position: Vector2i) -> Array[Vector2i]:
	var original_moves := piece.cur_moves.duplicate()

	if piece is Model.DataTowerRotatePiece:
		var tower := piece as Model.DataTowerRotatePiece
		var original_rotate_moves := tower.cur_possible_rotate_moves.duplicate()
		var moves := tower.generate_all_possible_moves_with_rotation(position)
		tower.cur_possible_rotate_moves = original_rotate_moves
		return moves

	var moves := piece.generate_possible_moves(position)
	piece.cur_moves = original_moves
	return moves

func rebuild_cpu_cover_cache() -> void:
	cpu_cover_counts.clear()
	cpu_cover_by_piece.clear()

	for node in board.player_pieces[player_number - 1]:
		if _cancelled():
			return

		var piece := node as Model.DataPiece
		if not is_instance_valid(piece) or piece is Model.DataCorePiece:
			continue

		var covered: Dictionary = {}

		if piece is Model.DataTowerRotatePiece:
			var tower := piece as Model.DataTowerRotatePiece

			for direction in range(6):
				for cell in tower.get_potential_vision(
					tower.get_cur_pos(),
					direction
				):
					covered[cell] = true
		else:
			for cell in piece.cur_vision:
				covered[cell] = true

		cpu_cover_by_piece[piece.get_instance_id()] = covered

		for cell in covered:
			cpu_cover_counts[cell] = (
				int(cpu_cover_counts.get(cell, 0)) + 1
			)

func _yield_cpu_frame() -> void:
	pass

func _core_emergency_actions(
	actions: Array[Dictionary],
	own_core: Model.DataCorePiece
) -> Array[Dictionary]:
	var opponent: int = 3 - player_number
	var winning_captures: Array[Dictionary] = []

	for action in actions:
		if _cancelled():
			return []
		var destination: Vector2i = action["destination"]
		if board.hasCellInVision(player_number, destination):
			var target := board.get_enemy_piece_at_cell(
				destination, opponent
			)
			if target is Model.DataCorePiece:
				winning_captures.append(action)

	if not winning_captures.is_empty():
		return winning_captures

	# Preserve the existing emergency simulation's information policy.
	var defense = TacticalSearch.new()
	defense.cancellation = cancellation
	defense.cpu_player = player_number
	defense.enemy_player = opponent
	defense._build_simulation(board, true)

	var safe_responses: Array[Dictionary] = []

	for action in actions:
		if _cancelled():
			break
		var original_piece := action["piece"] as Model.DataPiece
		var copied_piece := defense.clones.get(
			original_piece.get_instance_id()
		) as Model.DataPiece

		if copied_piece == null:
			continue

		var simulated: Dictionary = {
			"piece": copied_piece,
			"destination": action["destination"],
		}

		if action.has("direction"):
			simulated["direction"] = action["direction"]

		var undo: Dictionary = defense._push(simulated)

		var copied_core: Model.DataCorePiece = defense._core(
			player_number
		)

		var safe: bool = false

		if copied_core != null and copied_core.power_count > 0:
			defense.simulation.current_player = player_number
			defense.simulation.regenerate_all_piece_moves(
				player_number, true
			)
			defense.simulation.current_player = opponent

			safe = not defense.simulation.is_piece_under_attack(
				copied_core
			)

		defense._pop(simulated, undo)

		if safe:
			safe_responses.append(action)

	defense.simulation.dispose()
	return safe_responses


var _flake_promotion_distances: Dictionary = {}


func _build_flake_promotion_distances(hop_range: int) -> Dictionary:
	var distances: Dictionary = {}
	var frontier: Array[Vector2i] = []

	for cell: Vector2i in promotion_cells:
		if board.is_walkable_cell(cell):
			distances[cell] = 0
			frontier.append(cell)

	var read_index := 0
	while read_index < frontier.size():
		var cell := frontier[read_index]
		read_index += 1
		var next_distance := int(distances[cell]) + 1

		for direction in range(6):
			var line: Array[Vector2i] = board.get_line_from_center(
				cell, direction, hop_range
			)
			var landing: Vector2i = line.back()
			if distances.has(landing) or not board.is_walkable_cell(landing):
				continue

			distances[landing] = next_distance
			frontier.append(landing)

	return distances

func _promotion_route_progress(
	piece: Model.DataPiece, destination: Vector2i
) -> int:
	var origin := piece.get_cur_pos()
	if not piece is Model.DataHopPiece:
		return hex_distance(origin, board.board_center) \
			- hex_distance(destination, board.board_center)

	var hop_range := piece.move_range
	if not _flake_promotion_distances.has(hop_range):
		_flake_promotion_distances[hop_range] = \
			_build_flake_promotion_distances(hop_range)

	var distances: Dictionary = _flake_promotion_distances[hop_range]
	if not distances.has(origin) or not distances.has(destination):
		return 0

	return int(distances[origin]) - int(distances[destination])

func build_memory_risk() -> Dictionary:
	var risk: Dictionary = {}
	var enemy_player: int = 3 - player_number

	for node in board.player_pieces[enemy_player - 1]:
		var enemy := node as Model.DataPiece
		var id: int = enemy.get_instance_id()

		if not enemy_last_seen.has(id):
			continue
		if board.hasCellInVision(player_number, enemy.get_cur_pos()):
			continue

		var age: int = cpu_turn_count - int(
			enemy_last_seen_turn.get(id, cpu_turn_count)
		)
		if age > 4:
			continue

		var origin: Vector2i = enemy_last_seen[id]

		# Seeing this cell empty invalidates the exact old position.
		if board.hasCellInVision(player_number, origin):
			continue

		var strength: float = 0.65 * pow(0.75, float(age))
		var cells: Array[Vector2i] = []
		var directions: Array[int] = [0, 1, 2, 3, 4, 5]

		if enemy is Model.DataTriangleEvenPiece:
			directions = [1, 3, 5]
		elif enemy is Model.DataTriangleOddPiece:
			directions = [0, 2, 4]

		if enemy is Model.DataTowerRotatePiece:
			# Tower rotation makes the remembered direction uncertain.
			cells.assign(
				board.get_hexagon_tiles(origin, enemy.move_range)
			)
			strength *= 0.5
		else:
			for direction in directions:
				var line: Array[Vector2i] = board.get_line_from_center(
					origin, direction, enemy.move_range
				)

				if enemy is Model.DataHopPiece:
					if not line.is_empty():
						cells.append(line.back())
				else:
					cells.append_array(line)

		cells.append(origin)

		for cell in cells:
			if board.cell_in_board(cell):
				risk[cell] = maxf(
					float(risk.get(cell, 0.0)),
					strength
				)

	# Capture evidence supplements memory without adding duplicate penalties.
	for origin in capture_danger:
		var age: int = cpu_turn_count - int(capture_danger[origin])
		var strength: float = 0.45 * pow(0.75, float(age))

		for cell in board.get_hexagon_tiles(origin, 2):
			if not board.cell_in_board(cell):
				continue

			risk[cell] = maxf(
				float(risk.get(cell, 0.0)),
				strength
			)

	return risk

func return_move_penalty(
	piece: Model.DataPiece,
	destination: Vector2i,
	core_under_attack: bool
) -> float:
	var id: int = piece.get_instance_id()

	if not reversal_origins.has(id):
		return 0.0
	if destination != reversal_origins[id]:
		return 0.0

	# Do not discourage emergency defenses or escaping an attack.
	if core_under_attack or is_running_away(piece, destination):
		return 0.0

	var opponent: int = 3 - player_number
	if board.hasCellInVision(player_number, destination):
		if board.get_enemy_piece_at_cell(destination, opponent) != null:
			return 0.0

	return 30.0
