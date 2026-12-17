@tool
extends Control

enum Kind { EYE, TRI_ODD, TRI_EVEN, FLAKE }

const PIECES = [
	preload("res://sprites/eye_piece.png"),
	preload("res://sprites/trihex2.png"),
	preload("res://sprites/trihex2.png"),
	preload("res://sprites/Hop2.8.png"),
]

const LINEUP = [
	Kind.EYE,
	Kind.TRI_ODD,
	Kind.FLAKE,
	Kind.TRI_EVEN,
	Kind.FLAKE
]

const RANGES = [20, 6, 6, 2]

const ANGLES = [
	0.0,
	-PI / 6.0,
	PI / 6.0,
	0.0
]

const GameColors = preload("res://utils/colors.gd")

const VISION_DARKEN := 0.7
const POWER_BLEND := 0.1

const VISION_RADIUS := 2
const PIECES_PER_PLAYER := 5

const MOVE_DURATION := 0.55
const MOVE_INTERVAL_MIN := 0.8
const MOVE_INTERVAL_MAX := 2.0

const FADE_SPEED := 3.0
const ANIMATION_FPS := 30.0

const FOG_COLOR := Color("#252525")
const FOG_OUTLINE := Color("#414141")

@export_range(24.0, 100.0) var hex_radius: float = 48.0:
	set(value):
		hex_radius = value
		if is_node_ready():
			_build_board()


var tiles: Dictionary = {}
var pieces: Array[Dictionary] = []

var animation_enabled := true
var animation_timer := 0.0

var rng := RandomNumberGenerator.new()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	# Disable the previous shimmer shader.
	material = null

	rng.randomize()

	resized.connect(_build_board)

	_build_board()

	if Engine.is_editor_hint():
		set_process(false)
		return

	var settings := get_node("/root/AppSettings")

	settings.settings_changed.connect(
		_apply_animation_settings
	)

	_apply_animation_settings()


func _apply_animation_settings() -> void:
	var settings := get_node("/root/AppSettings")

	animation_enabled = (
		not settings.reduce_animation
		and not settings.low_graphics
	)

	set_process(animation_enabled)

	var fog := get_node("Fog") as ColorRect
	fog.visible = not settings.low_graphics

	var fog_material := fog.material as ShaderMaterial

	if fog_material != null:
		fog_material.set_shader_parameter(
			"reduce_animation",
			not animation_enabled
		)

	if not animation_enabled:
		for piece in pieces:
			piece.position = _cell_position(piece.cell)
			piece.moving = false

		_update_vision(true)
		queue_redraw()


func _cell_position(cell: Vector2i) -> Vector2:
	var width := sqrt(3.0) * hex_radius

	return Vector2(
		cell.x * width + (
			width * 0.5 if cell.y % 2 != 0 else 0.0
		),
		cell.y * hex_radius * 1.5
	)


func _hex_points(
	center: Vector2,
	radius: float
) -> PackedVector2Array:
	var points := PackedVector2Array()

	for i in range(6):
		var angle := deg_to_rad(60.0 * i - 30.0)

		points.append(
			center + Vector2(cos(angle), sin(angle)) * radius
		)

	return points


func _build_board() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return

	tiles.clear()
	pieces.clear()

	var width := sqrt(3.0) * hex_radius
	var row_height := hex_radius * 1.5

	var columns := ceili(size.x / width) + 2
	var rows := ceili(size.y / row_height) + 2

	var blue_candidates: Array[Vector2i] = []
	var red_candidates: Array[Vector2i] = []

	for row in range(-1, rows):
		for column in range(-1, columns):
			var cell := Vector2i(column, row)
			var center := _cell_position(cell)

			var points := _hex_points(
				center,
				hex_radius - 2.0
			)

			var outline := points.duplicate()
			outline.append(points[0])

			tiles[cell] = {
				"points": points,
				"outline": outline,
				"color": FOG_COLOR,
				"target": FOG_COLOR,
				"edge": FOG_OUTLINE,
				"target_edge": FOG_OUTLINE,
				"blue": 0,
				"red": 0
			}

			if not _inside_screen(center):
				continue

			var uv := center / size

			if uv.x < 0.40:
				blue_candidates.append(cell)

			elif uv.x > 0.60:
				red_candidates.append(cell)

	_spawn_pieces(blue_candidates, 0)
	_spawn_pieces(red_candidates, 1)

	_update_vision(true)
	queue_redraw()


func _inside_screen(pos: Vector2) -> bool:
	var margin := hex_radius * 0.75

	return (
		pos.x >= margin
		and pos.x <= size.x - margin
		and pos.y >= margin
		and pos.y <= size.y - margin
	)


func _spawn_pieces(
	candidates: Array[Vector2i],
	side: int
) -> void:
	for i in range(PIECES_PER_PLAYER):
		if candidates.is_empty():
			break

		var index := rng.randi_range(
			0,
			candidates.size() - 1
		)

		var cell := candidates[index]
		candidates.remove_at(index)

		var pos := _cell_position(cell)

		pieces.append({
			"cell": cell,
			"previous_cell": cell,
			"side": side,
			"kind": LINEUP[i % LINEUP.size()],
			"position": pos,
			"start": pos,
			"destination": pos,
			"moving": false,
			"progress": 0.0,
			"timer": rng.randf_range(0.2, 3.0)
		})


func _neighbors(cell: Vector2i) -> Array[Vector2i]:
	var offset := 1 if cell.y % 2 != 0 else -1

	return [
		cell + Vector2i(-1, 0),
		cell + Vector2i(1, 0),
		cell + Vector2i(0, -1),
		cell + Vector2i(0, 1),
		cell + Vector2i(offset, -1),
		cell + Vector2i(offset, 1)
	]


func _occupied(cell: Vector2i) -> bool:
	for piece in pieces:
		if piece.cell == cell:
			return true

		if piece.moving and piece.previous_cell == cell:
			return true

	return false

func _step(
	cell: Vector2i,
	direction: int
) -> Vector2i:
	var right := posmod(cell.y, 2)

	match direction:
		0:
			return cell + Vector2i(right, -1)
		1:
			return cell + Vector2i(1, 0)
		2:
			return cell + Vector2i(right, 1)
		3:
			return cell + Vector2i(right - 1, 1)
		4:
			return cell + Vector2i(-1, 0)
		_:
			return cell + Vector2i(right - 1, -1)


func _start_move(piece: Dictionary) -> bool:
	var candidates: Array[Vector2i] = []

	var kind: int = piece.kind

	var vision_key := (
		"blue" if piece.side == 0 else "red"
	)

	for direction in range(6):

		# Odd Trihex moves in directions 0, 2, 4.
		if kind == Kind.TRI_ODD and direction % 2 != 0:
			continue

		# Even Trihex moves in directions 1, 3, 5.
		if kind == Kind.TRI_EVEN and direction % 2 != 1:
			continue

		var cell: Vector2i = piece.cell

		for step in range(1, RANGES[kind] + 1):
			cell = _step(cell, direction)

			if not tiles.has(cell):
				break

			if not _inside_screen(_cell_position(cell)):
				break

			# Flakes must move exactly two spaces.
			if kind == Kind.FLAKE and step != 2:
				continue

			# Destination must be visible.
			if tiles[cell][vision_key] <= 0:
				continue

			# Prevent pieces from landing on each other.
			if _occupied(cell):
				continue

			candidates.append(cell)

	# Avoid repeatedly moving back and forth.
	if candidates.size() > 1:
		candidates.erase(piece.previous_cell)

	if candidates.is_empty():
		return false

	var next_cell := candidates[
		rng.randi_range(0, candidates.size() - 1)
	]

	piece.previous_cell = piece.cell
	piece.cell = next_cell

	piece.start = piece.position
	piece.destination = _cell_position(next_cell)

	piece.progress = 0.0
	piece.moving = true

	return true

func _update_vision(instant: bool = false) -> void:
	# Reset vision counts.
	for tile in tiles.values():
		tile.blue = 0
		tile.red = 0

	# Generate vision around each piece.
	for piece in pieces:
		var visited: Dictionary = {}
		var frontier: Array[Vector2i] = [piece.cell]

		visited[piece.cell] = true

		for depth in range(VISION_RADIUS):
			var next_frontier: Array[Vector2i] = []

			for cell in frontier:
				for neighbor in _neighbors(cell):
					if visited.has(neighbor):
						continue

					if not tiles.has(neighbor):
						continue

					visited[neighbor] = true
					next_frontier.append(neighbor)

			frontier = next_frontier

		for cell in visited:
			if piece.side == 0:
				tiles[cell].blue += 1
			else:
				tiles[cell].red += 1

	# Assign new tile colors.
	for tile in tiles.values():
		var blue: int = tile.blue
		var red: int = tile.red

		if blue == 0 and red == 0:
			tile.target = FOG_COLOR
			tile.target_edge = FOG_OUTLINE

		else:
			var side := 0 if blue >= red else 1

			var team: Color = GameColors.PLAYER_PALETTE[side]
			var powered: Color = GameColors.POWERED_PALETTE[side]

			var normal := team.darkened(VISION_DARKEN)

			# Overlapping friendly vision creates
			# decorative powered tiles.
			if maxi(blue, red) >= 2:
				tile.target = normal.lerp(
					powered,
					POWER_BLEND
				)
			else:
				tile.target = normal

			tile.target_edge = normal.lerp(team, 0.32)

		if instant:
			tile.color = tile.target
			tile.edge = tile.target_edge


func _process(delta: float) -> void:
	if Engine.is_editor_hint():
		return

	animation_timer += delta

	if animation_timer < 1.0 / ANIMATION_FPS:
		return

	var dt := minf(animation_timer, 0.1)
	animation_timer = 0.0

	var vision_changed := false
	var needs_redraw := false

	for piece in pieces:
		if piece.moving:
			piece.progress = minf(
				piece.progress + dt / MOVE_DURATION,
				1.0
			)

			var t: float = piece.progress

			# Smooth acceleration and deceleration.
			t = t * t * (3.0 - 2.0 * t)

			var start: Vector2 = piece.start
			var destination: Vector2 = piece.destination

			piece.position = start.lerp(destination, t)

			needs_redraw = true

			if piece.progress >= 1.0:
				piece.position = destination
				piece.moving = false

				piece.timer = rng.randf_range(
					MOVE_INTERVAL_MIN,
					MOVE_INTERVAL_MAX
				)

		else:
			piece.timer -= dt

			if piece.timer <= 0.0:
				if _start_move(piece):
					vision_changed = true
				else:
					piece.timer = 0.5

	if vision_changed:
		_update_vision()

	# Gradually fade between vision states.
	var weight := 1.0 - exp(-FADE_SPEED * dt)

	for tile in tiles.values():
		var current: Color = tile.color
		var target: Color = tile.target

		var edge: Color = tile.edge
		var target_edge: Color = tile.target_edge

		if (
			current.is_equal_approx(target)
			and edge.is_equal_approx(target_edge)
		):
			continue

		tile.color = current.lerp(target, weight)
		tile.edge = edge.lerp(target_edge, weight)

		needs_redraw = true

	if needs_redraw:
		queue_redraw()

func _draw() -> void:
	# Draw the board.
	for tile in tiles.values():
		draw_colored_polygon(
			tile.points,
			tile.color
		)

		draw_polyline(
			tile.outline,
			tile.edge,
			1.0,
			true
		)

	# Draw the pieces.
	for piece in pieces:
		var kind: int = piece.kind

		var piece_size := Vector2.ONE * hex_radius * 1.1

		var rect := Rect2(
			-piece_size * 0.5,
			piece_size
		)

		draw_set_transform(
			piece.position,
			ANGLES[kind]
		)

		draw_texture_rect(
			PIECES[kind],
			rect,
			false,
			GameColors.PIECE_PALETTE[piece.side]
		)

	# Reset drawing transformation.
	draw_set_transform(Vector2.ZERO, 0.0)