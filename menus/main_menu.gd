extends Control
class_name MainMenu

@onready var start_panel_container = $MainScreen/CenterContainer/StartPanelContainer
@onready var cpu_settings_screen: Control = $CpuSettingsScreen
@onready var multiplayer_settings: Control = $MutiplayerSettings
@onready var difficulty_label: Label = $CpuSettingsScreen/MarginContainer/Panel/MarginContainer/HBoxContainer/VBoxContainer/HBoxContainer/CurrentDiff

@onready var continue_game_button: Button = (
	$MainScreen/CenterContainer/StartPanelContainer/MarginContainer/VBoxContainer/ContinueGame
)

const GameColors = preload("res://utils/colors.gd")
@onready var player_color_select: OptionButton = \
	$CpuSettingsScreen/MarginContainer/Panel/MarginContainer/HBoxContainer/VBoxContainer/Player1Row/P1ColorSelect

@onready var enemy_color_select: OptionButton = \
	$CpuSettingsScreen/MarginContainer/Panel/MarginContainer/HBoxContainer/VBoxContainer/Player2Row/P2ColorSelect


const MAP_CARD_SCENE := preload("res://menus/map_card.tscn")

const MAP_CHOICES: Array[Dictionary] = [
	{"id": "classic", "name": "Classic"},
	{"id": "bridge", "name": "Bridge"},
	{"id": "tri", "name": "Tri"}
]

enum SetupMode { CPU, PASS_AND_PLAY, HOST }

var setup_mode: SetupMode = SetupMode.CPU

@onready var setup_options: VBoxContainer = (
	$CpuSettingsScreen/MarginContainer/Panel/MarginContainer/HBoxContainer/VBoxContainer
)

@onready var setup_start_button: Button = (
	$CpuSettingsScreen/MarginContainer/Panel/StartCpuGame
)


@onready var settings_layout: BoxContainer = (
	$CpuSettingsScreen/MarginContainer/Panel/MarginContainer/HBoxContainer
)

@onready var map_scroll: ScrollContainer = get_node(
	"CpuSettingsScreen/MarginContainer/Panel/"
	+ "MarginContainer/HBoxContainer/VBoxMapContainer/MapScroll"
)

@onready var map_grid: GridContainer = get_node(
	"CpuSettingsScreen/MarginContainer/Panel/"
	+ "MarginContainer/HBoxContainer/VBoxMapContainer/MapScroll/MapGrid"
)

var selected_map_id: String = "classic"
var map_button_group := ButtonGroup.new()

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	update_mobile_scale()
	cpu_settings_screen.mouse_filter = Control.MOUSE_FILTER_STOP
	cpu_settings_screen.hide()

	continue_game_button.disabled = OfflineSave.read_match().is_empty()
	continue_game_button.pressed.connect(_on_continue_game_pressed)

	NetworkManager.resume_loaded.connect(_resume_online_board)
	NetworkManager.room_created.connect(_on_room_created)
	if not NetworkManager.saved_room().is_empty():
		call_deferred("_offer_resume")
	NetworkManager.room_joined.connect(_on_room_joined)
	NetworkManager.opponent_joined.connect(_on_opponent_joined)
	NetworkManager.network_error.connect(_on_network_error)
	NetworkManager.game_message_received.connect(_on_lobby_game_message)
	NetworkManager.connection_closed.connect(_on_lobby_connection_closed)
	NetworkManager.opponent_disconnected.connect(_on_lobby_opponent_disconnected)

	for dropdown in [player_color_select, enemy_color_select]:
		dropdown.clear()
		var control_scale := 2.0 if is_mobile_browser else 1.0
		dropdown.custom_minimum_size = Vector2(100, 40) * control_scale
		var popup = dropdown.get_popup()
		popup.add_theme_font_size_override("font_size", roundi(16 * control_scale))
		popup.add_theme_constant_override("v_separation", roundi(8 * control_scale))

		for color in GameColors.PLAYER_PALETTE:
			var swatch := Image.create(
				roundi(60 * control_scale), roundi(24 * control_scale), false, Image.FORMAT_RGBA8
			)
			swatch.fill(color)

			var texture := ImageTexture.create_from_image(swatch)
			dropdown.add_icon_item(texture, "")

	player_color_select.select(GameColors.selected_color_indices[0])
	enemy_color_select.select(GameColors.selected_color_indices[1])

	player_color_select.item_selected.connect(
		_on_player_color_selected
	)
	enemy_color_select.item_selected.connect(
		_on_enemy_color_selected
	)
	get_viewport().size_changed.connect(_on_mobile_viewport_resized)

	_setup_map_cards()
	_update_settings_layout()

func _on_mobile_viewport_resized() -> void:
	update_mobile_scale()
	_update_settings_layout()

func _update_settings_layout() -> void:
	var window_size := get_viewport_rect().size
	var aspect_ratio := window_size.x / maxf(window_size.y, 1.0)

	# Wide: settings beside maps.
	# Tall or square: settings above maps.
	settings_layout.vertical = aspect_ratio <= 1.0

func open_game_setup(mode: SetupMode) -> void:
	setup_mode = mode
	var is_cpu := mode == SetupMode.CPU

	setup_options.get_node("CpuDifficulty").visible = is_cpu
	setup_options.get_node("HBoxContainer").visible = is_cpu

	var title := setup_options.get_node("Label") as Label
	var player_two_label := (
		setup_options.get_node("Player2Row/Label") as Label
	)

	player_two_label.text = "Player 2 / CPU" if is_cpu else "Player 2"

	match mode:
		SetupMode.CPU:
			title.text = "CPU Game Settings"
		SetupMode.PASS_AND_PLAY:
			title.text = "Pass and Play Settings"
		SetupMode.HOST:
			title.text = "Host Game Settings"

	setup_start_button.text = (
		"Continue" if mode == SetupMode.HOST else "Start Game"
	)

	multiplayer_settings.hide()
	cpu_settings_screen.show()

func _on_player_color_selected(index: int) -> void:
	GameColors.set_player_color(1, index)
	refresh_color_options()


func _on_enemy_color_selected(index: int) -> void:
	GameColors.set_player_color(2, index)
	refresh_color_options()

func refresh_color_options() -> void:
	var dropdowns: Array[OptionButton] = [
		player_color_select,
		enemy_color_select
	]

	for dropdown in dropdowns:
		for color_index in range(dropdown.item_count):
			var taken := false

			for other in dropdowns:
				if other != dropdown and other.selected == color_index:
					taken = true
					break

			dropdown.set_item_disabled(color_index, taken)


func _setup_map_cards() -> void:
	map_button_group.allow_unpress = false

	var previous_id := str(
		get_tree().root.get_meta("selected_map", "classic")
	)

	selected_map_id = "classic"

	for choice in MAP_CHOICES:
		if str(choice["id"]) == previous_id:
			selected_map_id = previous_id
			break

	for choice in MAP_CHOICES:
		var id := str(choice["id"])
		var card = MAP_CARD_SCENE.instantiate()

		card.button_group = map_button_group
		map_grid.add_child(card)

		# Reuse the same scene registry as gameplay.
		var scene: PackedScene = Board.MAP_SCENES[id]
		card.configure(str(choice["name"]), scene)

		card.pressed.connect(_on_map_card_pressed.bind(id))
		card.button_pressed = id == selected_map_id

	map_scroll.resized.connect(_update_map_columns)
	call_deferred("_update_map_columns")

func get_map_spawn_count(id: String) -> int:
	if not Board.MAP_SCENES.has(id):
		return 0

	var scene: PackedScene = Board.MAP_SCENES[id]
	var layout := scene.instantiate()
	var spawns := layout.get_node_or_null("Spawns")

	var count := 0
	if spawns != null:
		count = spawns.get_child_count()

	layout.free()
	return count


func _on_map_card_pressed(id: String) -> void:
	selected_map_id = id


func _update_map_columns() -> void:
	var available_width := maxf(map_scroll.size.x - 20.0, 1.0)
	var separation := float(
		map_grid.get_theme_constant("h_separation")
	)
	var minimum_card_width := 180.0

	var columns := maxi(
		1,
		int(floor(
			(available_width + separation)
			/ (minimum_card_width + separation)
		))
	)

	var viewport_size := get_viewport_rect().size
	var is_portrait := viewport_size.y >= viewport_size.x

	if is_portrait:
		# Two cards per row, or one when space is tight.
		columns = mini(columns, 2)

	map_grid.columns = clampi(
		columns,
		1,
		maxi(MAP_CHOICES.size(), 1)
	)

# Called every frame. 'delta' is the elapsed time since the previous frame.
func _process(delta: float) -> void:
	pass

func _on_continue_game_pressed() -> void:
	var saved := OfflineSave.read_match()
	if saved.is_empty():
		continue_game_button.disabled = true
		return

	var colors: Array = saved.get("colors", [0, 1])
	for side in range(mini(colors.size(), 2)):
		GameColors.set_player_color(side + 1, int(colors[side]))

	var cpu_data: Dictionary = saved.get("cpu", {})
	get_tree().root.set_meta("online_game", false)
	get_tree().root.set_meta(
		"play_vs_cpu",
		bool(saved.get("play_vs_cpu", false))
	)
	get_tree().root.set_meta(
		"cpu_difficulty",
		int(cpu_data.get("difficulty", 3))
	)

	OfflineSave.pending_resume = saved
	var error := get_tree().change_scene_to_file("res://base_scene.tscn")
	if error != OK:
		OfflineSave.pending_resume.clear()
		push_error("Could not open saved match: " + error_string(error))


var is_mobile_browser = false

func update_mobile_scale():
	is_mobile_browser = (
		OS.has_feature("android")
		or OS.has_feature("ios")
		or OS.has_feature("web_android")
		or OS.has_feature("web_ios")
	)
	if is_mobile_browser:
		# scale_text_tree(get_tree().current_scene, 2.0 if is_mobile_browser else 1.0)
		UITextScale.apply(self, UITextScale.current_factor(get_viewport()))
	# Size the control itself so its icon and hit area share the same bounds.
	var control_scale := 2.0 if is_mobile_browser else 1.0
	for close_button: Button in [
		$CpuSettingsScreen/MarginContainer/Panel/CloseGameSettings,
		$MutiplayerSettings/MarginContainer/Panel/CloseMultiSettings,
	]:
		var side := 54.0 * control_scale
		close_button.scale = Vector2.ONE
		close_button.expand_icon = true
		close_button.custom_minimum_size = Vector2(side, side)
		close_button.offset_left = -side
		close_button.offset_top = 0.0
		close_button.offset_right = 0.0
		close_button.offset_bottom = side
	$DiscordContainer.call_deferred("refresh_layout")

func _on_new_game_pressed() -> void:
	open_game_setup(SetupMode.CPU)


func _on_pass_and_play_pressed() -> void:
	open_game_setup(SetupMode.PASS_AND_PLAY)


func _on_host_game_pressed() -> void:
	open_game_setup(SetupMode.HOST)

func _on_quit_button_pressed() -> void:
	get_tree().quit()


func _on_settings_button_pressed() -> void:
	if get_tree().current_scene.has_node("SettingsOverlay"):
		return

	var settings := preload("res://menus/settings_menu.tscn").instantiate()
	settings.name = "SettingsOverlay"
	get_tree().current_scene.add_child(settings)



func _on_difficulty_slider_value_changed(value: float) -> void:
	var selected_difficulty := clampi(roundi(value), 1, 6)

	var difficulty_names := [
		"Very Easy",
		"Easy",
		"Normal",
		"Hard",
		"Very Hard",
		"Expert",
	]

	difficulty_label.text = difficulty_names[
		selected_difficulty - 1
	]

	get_tree().root.set_meta(
		"cpu_difficulty",
		selected_difficulty
	)

func _on_lobby_connection_closed() -> void:
	host_code_input.editable = true
	_on_network_error("Connection lost. Please create or join a room again.")


func _on_lobby_opponent_disconnected() -> void:
	NetworkManager.leave_room()
	host_code_input.editable = true
	_on_network_error("Your opponent left. Please create or join a room again.")

func _on_start_cpu_game_pressed() -> void:
	if setup_mode == SetupMode.HOST:
		cpu_settings_screen.hide()
		multiplayer_settings.show()
		join_host_container.hide()
		join_code_container.hide()
		host_code_container.show()
		return

	var is_cpu := setup_mode == SetupMode.CPU

	if is_cpu:
		var slider := setup_options.get_node(
			"HBoxContainer/Difficulty Slider"
		) as HSlider
		_on_difficulty_slider_value_changed(slider.value)

	var root := get_tree().root
	root.set_meta("play_vs_cpu", is_cpu)
	root.set_meta("online_game", false)
	root.set_meta("selected_map", selected_map_id)

	get_tree().change_scene_to_file("res://base_scene.tscn")


func scale_text_tree(node: Node, factor: float) -> void:
	if node is Control:
		var control := node as Control
		var size_names: Array[String] = []

		if node is RichTextLabel:
			size_names = [
				"normal_font_size",
				"bold_font_size",
				"italics_font_size",
				"bold_italics_font_size",
				"mono_font_size"
			]
		elif node is Label or node is Button \
		or node is LineEdit or node is TextEdit:
			size_names = ["font_size"]

		for size_name in size_names:
			var meta_name := "menu_base_" + size_name

			if not control.has_meta(meta_name):
				control.set_meta(
					meta_name,
					control.get_theme_font_size(size_name)
				)

			var base_size: int = control.get_meta(meta_name)
			control.add_theme_font_size_override(
				size_name,
				roundi(base_size * factor)
			)

	for child in node.get_children():
		scale_text_tree(child, factor)

var resume_dialog: ConfirmationDialog

func _offer_resume() -> void:
	if is_instance_valid(resume_dialog):
		return

	var code := NetworkManager.saved_room()

	if code.is_empty():
		return

	resume_dialog = ConfirmationDialog.new()

	resume_dialog.title = "Resume Online Game?"
	resume_dialog.dialog_text = (
		"An unfinished online game was found.\n\n"
		+ "Room: " + code
		+ "\n\nWould you like to reconnect?"
	)

	resume_dialog.ok_button_text = "Resume"
	resume_dialog.cancel_button_text = "Later"

	add_child(resume_dialog)

	resume_dialog.confirmed.connect(
		NetworkManager.resume_online
	)

	resume_dialog.close_requested.connect(
		NetworkManager.dismiss_online_save
	)

	resume_dialog.popup_centered()

func _resume_online_board(settings: Dictionary, side: int) -> void:
	var chosen := str(settings.get("map_id",""))
	var count := get_map_spawn_count(chosen)
	var a := int(settings.spawn1)
	var b := int(settings.spawn2)
	if count < 2 or a < 0 or b < 0 or a >= count or b >= count or a == b:
		NetworkManager.leave_room()
		_on_network_error("Saved map is unavailable.")
		return
	for i in range(2):
		GameColors.set_player_color(i+1,int(settings.colors[i]))
	_start_online_game(side,a,b,chosen)

func _on_online_play_pressed() -> void:
	multiplayer_settings.visible = true


@onready var join_code_input: LineEdit = $"MutiplayerSettings/MarginContainer/Panel/JoinCode/VBoxContainer/MarginContainer/JoinCodeEdit"
@onready var join_host_container: MarginContainer = $"MutiplayerSettings/MarginContainer/Panel/JoinHost"
@onready var join_code_container: MarginContainer = $"MutiplayerSettings/MarginContainer/Panel/JoinCode"
@onready var host_code_container: MarginContainer = $"MutiplayerSettings/MarginContainer/Panel/HostCode"

@onready var host_code_input: LineEdit = $"MutiplayerSettings/MarginContainer/Panel/HostCode/VBoxContainer/MarginContainer/HostCodeEdit"
@onready var host_status_label: Label = $"MutiplayerSettings/MarginContainer/Panel/HostCode/VBoxContainer/Label2"
@onready var join_status_label: Label = $"MutiplayerSettings/MarginContainer/Panel/JoinCode/VBoxContainer/Label2"


func _on_join_game_pressed() -> void:
	join_host_container.visible = false
	join_code_container.visible = true
	pass # Replace with function body.


func _on_join_room_pressed() -> void:
	join_status_label.text = "Connecting..."
	NetworkManager.join_room(join_code_input.text)


func _on_start_host_pressed() -> void:
	host_status_label.text = "Creating room..."
	NetworkManager.create_room(host_code_input.text)


func _on_room_created(code: String) -> void:
	host_code_input.text = code
	host_code_input.editable = false
	host_status_label.text = "Room created. Share this code and wait for your opponent."


func _on_room_joined(_code: String) -> void:
	join_status_label.text = "Joined room. Waiting for host to start..."

func _on_opponent_joined() -> void:
	var count := get_map_spawn_count(selected_map_id)

	if count < 2 or count > 6:
		host_status_label.text = "This map needs 2–6 spawn markers."
		return

	var spawn1 := randi_range(0, count - 1)
	var spawn2: int

	if count == 6:
		# Preserve the existing non-neighboring spawn rule.
		spawn2 = (spawn1 + randi_range(2, 4)) % count
	else:
		spawn2 = (spawn1 + randi_range(1, count - 1)) % count

	NetworkManager.send_game_message({
		"action": "start_game",
		"map_id": selected_map_id,
		"colors": GameColors.selected_color_indices.duplicate(),
		"spawn1": spawn1,
		"spawn2": spawn2,
	})

	_start_online_game(1, spawn1, spawn2, selected_map_id)

func _on_network_error(message: String) -> void:
	if not host_code_container.visible and not join_code_container.visible:
		var notice := AcceptDialog.new()
		notice.dialog_text = message
		add_child(notice)
		notice.popup_centered()
		return
	if host_code_container.visible:
		host_status_label.text = message
	elif join_code_container.visible:
		join_status_label.text = message


func _start_online_game(
	local_player: int,
	spawn1: int,
	spawn2: int,
	chosen_map: String
) -> void:
	var root := get_tree().root
	root.set_meta("play_vs_cpu", false)
	root.set_meta("online_game", true)
	root.set_meta("local_player", local_player)
	root.set_meta("online_spawn1", spawn1)
	root.set_meta("online_spawn2", spawn2)
	root.set_meta("selected_map", chosen_map)

	get_tree().change_scene_to_file("res://base_scene.tscn")

func _on_lobby_game_message(
	payload: Variant,
	from_player: int
) -> void:
	if from_player != 1 or typeof(payload) != TYPE_DICTIONARY:
		return
	if payload.get("action") != "start_game":
		return

	var chosen_map := str(payload.get("map_id", ""))
	var count := get_map_spawn_count(chosen_map)
	var spawn1 := int(payload.get("spawn1", -1))
	var spawn2 := int(payload.get("spawn2", -1))
	var colors: Variant = payload.get("colors", [])

	if (
		count < 2 or count > 6
		or spawn1 < 0 or spawn1 >= count
		or spawn2 < 0 or spawn2 >= count
		or spawn1 == spawn2
	):
		join_status_label.text = "Host sent invalid map settings."
		return

	if typeof(colors) != TYPE_ARRAY:
		join_status_label.text = "Host sent invalid player colors."
		return

	if colors.size() != 2:
		join_status_label.text = "Host sent invalid player colors."
		return

	var color1 := int(colors[0])
	var color2 := int(colors[1])
	var palette_size := GameColors.PLAYER_PALETTE.size()

	if (
		color1 < 0 or color1 >= palette_size
		or color2 < 0 or color2 >= palette_size
		or color1 == color2
	):
		join_status_label.text = "Host sent invalid player colors."
		return

	GameColors.set_player_color(1, color1)
	GameColors.set_player_color(2, color2)

	_start_online_game(2, spawn1, spawn2, chosen_map)

func _on_close_game_settings_pressed() -> void:
	cpu_settings_screen.hide()

	if setup_mode == SetupMode.HOST:
		multiplayer_settings.show()
		join_host_container.show()
		join_code_container.hide()
		host_code_container.hide()	


func _on_close_multi_settings_pressed() -> void:
	NetworkManager.leave_room()
	host_code_input.editable = true
	multiplayer_settings.hide()

func _on_how_to_play_pressed() -> void:
	get_tree().change_scene_to_file("res://tutorial.tscn")


func _on_discord_button_pressed() -> void:
	var error := OS.shell_open("https://discord.gg/fTdXtZEfdt")

	if error != OK:
		push_warning("Could not open Discord: " + error_string(error))
