extends Node

signal room_created(code: String)
signal room_joined(code: String)
signal opponent_joined
signal game_message_received(payload: Variant, from_player: int)
signal opponent_disconnected
signal connection_closed
signal network_error(message: String)

# @export var server_url := "ws://localhost:8787"
@export var server_url := "wss://online-server.v-s-on.workers.dev"

# const ROOM_CODE_CHARACTERS := "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"


var socket := WebSocketPeer.new()
signal recovery_status(playing: bool)
signal resume_loaded(settings: Dictionary, side: int)
var RESUME_PATH := _get_resume_path()

func _get_resume_path() -> String:
	var args := OS.get_cmdline_user_args()

	if args.has("test_p1") or OS.has_feature("test_p1"):
		return "user://vision_online_v3_p1.json"

	if args.has("test_p2") or OS.has_feature("test_p2"):
		return "user://vision_online_v3_p2.json"

	if OS.has_feature("editor"):
		return ""

	return "user://vision_online_v3.json"

var seat_token := ""
var seat_number := 0
var confirmed := 0
var sent := 0
var replay_events: Array = []
var playing := false
var _hello := false
var _intent := ""
var _ticket: Dictionary = {}
var _awaiting_board := false
var _queued: Array = []

func saved_room() -> String:
	if RESUME_PATH.is_empty():
		return ""
	if not FileAccess.file_exists(RESUME_PATH):
		return ""
	var entry: Variant = JSON.parse_string(FileAccess.get_file_as_string(RESUME_PATH))
	if not entry is Dictionary:
		return ""
	var code := str(entry.get("code",""))
	if not _is_valid_room_code(code) or str(entry.get("token","")).length() != 64:
		return ""
	_ticket = entry
	return code

func resume_online() -> void:
	var code := saved_room()
	if not code.is_empty():
		_connect_to_room(code, "resume")

func _remember() -> void:
	var file := FileAccess.open(RESUME_PATH, FileAccess.WRITE)
	if file == null:
		network_error.emit("Cannot store a resume key in this browser.")
		leave_room()
		return
	file.store_string(JSON.stringify({"code":room_code, "token":seat_token}))
	file.close()

func forget_online() -> void:
	if saved_room() == room_code and _ticket.get("token") == seat_token:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(RESUME_PATH))

func dismiss_online_save() -> void:
	if RESUME_PATH.is_empty():
		return

	if FileAccess.file_exists(RESUME_PATH):
		var error := DirAccess.remove_absolute(
			ProjectSettings.globalize_path(RESUME_PATH)
		)

		if error != OK:
			push_warning("Could not remove online recovery save.")
			return

	_ticket.clear()

	print("ONLINE | Recovery save dismissed")

func _send(packet: Dictionary) -> void:
	if socket.get_ready_state() != WebSocketPeer.STATE_OPEN or socket.send_text(JSON.stringify(packet)) != OK:
		network_error.emit("Connection interrupted. Resume from the menu.")

func _set_playing(value: bool) -> void:
	if playing == value:
		return

	playing = value
	recovery_status.emit(value)

func board_loaded() -> void:
	_awaiting_board = false
	if _intent == "resume" and not playing and not _reported_closed:
		_send({"type":"ready","seq":confirmed})
	for m in _queued:
		game_message_received.emit(m.payload,int(m.from_player))
	_queued.clear()

func _load_history(message: Dictionary) -> void:
	for event in message.events:
		if int(event.seq) != confirmed + 1:
			network_error.emit("Incomplete match history.")
			return
		confirmed += 1
		replay_events.append(event)
	sent = confirmed
	if confirmed < int(message.seq):
		_send({"type":"history","after":confirmed})
	elif confirmed > 0:
		_awaiting_board = true
		var initial: Dictionary = replay_events.pop_front()
		resume_loaded.emit(initial.payload,seat_number)
	else:
		_send({"type":"ready","seq":0})
var room_code := ""
var _was_open := false
var _reported_closed := true

func create_room(code: String) -> void:
	var normalized_code := code.strip_edges()

	if not _is_valid_room_code(normalized_code):
		network_error.emit("Enter a 6-digit room code.")
		return

	_connect_to_room(normalized_code, "create")


func join_room(code: String) -> void:
	var normalized_code := code.strip_edges()

	if not _is_valid_room_code(normalized_code):
		network_error.emit("Enter a 6-digit room code.")
		return

	_connect_to_room(normalized_code, "join")


func _is_valid_room_code(code: String) -> bool:
	return code.length() == 6 and code.is_valid_int()

const ACTIVITY_ID_PATH := "user://activity_id.txt"
const ACTIVITY_INTERVAL := 60.0

var activity_request := HTTPRequest.new()
var activity_timer := Timer.new()
var activity_board: Node
var activity_id := ""


func _ready() -> void:
	activity_request.timeout = 8.0
	add_child(activity_request)

	activity_timer.wait_time = ACTIVITY_INTERVAL
	activity_timer.timeout.connect(_send_activity_ping)
	add_child(activity_timer)


func track_match(board: Node) -> void:
	activity_board = board

	if activity_id.is_empty():
		activity_id = _load_activity_id()
	if activity_id.is_empty():
		return

	_send_activity_ping()
	activity_timer.start()


func _load_activity_id() -> String:
	if FileAccess.file_exists(ACTIVITY_ID_PATH):
		var saved := FileAccess.get_file_as_string(ACTIVITY_ID_PATH).strip_edges()
		if saved.length() == 32 and saved.is_valid_hex_number(false):
			return saved.to_lower()

	var new_id := Crypto.new().generate_random_bytes(16).hex_encode()
	var file := FileAccess.open(ACTIVITY_ID_PATH, FileAccess.WRITE)
	if file == null:
		return ""

	file.store_string(new_id)
	file.close()
	return new_id


func _send_activity_ping() -> void:
	if not is_instance_valid(activity_board):
		activity_timer.stop()
		return
	if not activity_board.is_inside_tree():
		activity_timer.stop()
		return
	if int(activity_board.get("match_winner")) != 0:
		activity_timer.stop()
		return
	if not DisplayServer.window_is_focused():
		return
	if activity_request.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return

	var url := server_url.replace("wss://", "https://").replace("ws://", "http://")
	activity_request.request(
		url.trim_suffix("/") + "/activity/ping",
		PackedStringArray(["Content-Type: text/plain"]),
		HTTPClient.METHOD_POST,
		activity_id
	)

func send_game_message(payload: Dictionary) -> void:
	if socket.get_ready_state() != WebSocketPeer.STATE_OPEN:
		network_error.emit("Not connected to a room.")
		return

	if not playing:
		network_error.emit("Game paused. Resume from the menu.")
		return
	if payload.get("action") == "start_game":
		_awaiting_board = true
	sent += 1
	_send({"type":"game_message","seq":sent,"payload":payload})


func _process(_delta: float) -> void:
	socket.poll()

	if socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_was_open = true
		if not _hello and not _reported_closed:
			_hello = true
			_send({"type":"hello","token":seat_token})
		while (
			not _reported_closed
			and socket.get_ready_state() == WebSocketPeer.STATE_OPEN
			and socket.get_available_packet_count() > 0
		):
			var packet := socket.get_packet()
			var parsed: Variant = JSON.parse_string(packet.get_string_from_utf8())

			if typeof(parsed) != TYPE_DICTIONARY:
				network_error.emit("Received an invalid message from the server.")
				continue

			_handle_server_message(parsed)


	elif socket.get_ready_state() == WebSocketPeer.STATE_CLOSED:
		set_process(false)

		if _reported_closed:
			return

		_reported_closed = true

		print(
			"ONLINE | Disconnected",
			" | Player: ", seat_number,
			" | Code: ", socket.get_close_code(),
			" | Reason: ", socket.get_close_reason()
		)

		playing = false
		if _was_open:
			connection_closed.emit()
		else:
			network_error.emit(
				"Could not join that room. Check the code and try again."
			)

func _connect_to_room(code: String, action: String) -> void:
	if OS.has_feature("editor"):
		if action == "create":
			RESUME_PATH = "user://vision_online_v3_p1.json"

		elif action == "join":
			RESUME_PATH = "user://vision_online_v3_p2.json"

	print("ONLINE | Recovery file: ", RESUME_PATH)
	socket = WebSocketPeer.new()
	room_code = code
	_was_open = false
	_reported_closed = false

	_intent = action
	_hello = false
	playing = false
	confirmed = 0
	sent = 0
	replay_events.clear()
	_queued.clear()
	_awaiting_board = false
	seat_token = str(_ticket.get("token","")) if action == "resume" else Crypto.new().generate_random_bytes(32).hex_encode()
	var url := "%s/recover/%s/%s" % [server_url.trim_suffix("/"), code, action]
	var error := socket.connect_to_url(url)

	if error != OK:
		_reported_closed = true
		network_error.emit("Could not start the connection.")
		return

	set_process(true)

func leave_room() -> void:
	playing = false
	_awaiting_board = false
	_queued.clear()
	# An intentional departure should not trigger an error message.
	_reported_closed = true
	room_code = ""

	if socket.get_ready_state() != WebSocketPeer.STATE_CLOSED:
		socket.close(1000, "Player left")
		set_process(true)

func _handle_server_message(message: Dictionary) -> void:
	match message.get("type",""):
		"welcome":
			seat_number = int(message.player)

			print(
				"ONLINE | Room: ", room_code,
				" | Player: ", seat_number,
				" | Action: ", _intent,
				" | Save: ", RESUME_PATH
			)
			if _intent == "resume":
				_send({"type":"history","after":0})
				return
			_remember()
			if _reported_closed:
				return
			if seat_number == 1:
				room_created.emit(room_code)
			else:
				room_joined.emit(room_code)
			_send({"type":"ready","seq":0})
		"history":
			_load_history(message)
		"paused", "waiting":
			_set_playing(false)
		"both_ready":
			if int(message.seq) != confirmed:
				network_error.emit("State changed. Reconnect to sync.")
				return
			_set_playing(true)
			if confirmed == 0 and seat_number == 1:
				opponent_joined.emit()
		"ack":
			if int(message.seq) == confirmed + 1:
				confirmed += 1
				if confirmed == sent and is_instance_valid(activity_board) and int(activity_board.get("match_winner")) != 0:
					forget_online()
		"game_message":
			if int(message.seq) != confirmed + 1 or sent != confirmed:
				network_error.emit("Out of sync. Resume from the menu.")
				return
			confirmed += 1
			sent = confirmed
			if message.payload.get("action") == "start_game":
				_awaiting_board = true
			elif _awaiting_board:
				_queued.append(message)
				return
			game_message_received.emit(message.payload,int(message.from_player))
		"error":
			network_error.emit(str(message.get("message","Room unavailable.")))


# func _make_room_code() -> String:
# 	var code := ""

# 	for _index in range(6):
# 		var character_index := _random.randi_range(
# 			0,
# 			ROOM_CODE_CHARACTERS.length() - 1
# 		)
# 		code += ROOM_CODE_CHARACTERS.substr(character_index, 1)

# 	return code