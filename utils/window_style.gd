extends Node

const MENU_FONT = preload(
	"res://fonts/ShareTechMono-Regular.ttf"
)

const CLOSE_ICON = preload(
	"res://sprites/close_icon.png"
)

const MENU_THEME = preload(
	"res://main_theme.tres"
)

var window_theme: Theme


func _ready() -> void:
	window_theme = MENU_THEME.duplicate(true) as Theme

	window_theme.default_font = MENU_FONT
	window_theme.default_font_size = 24

	_create_window_theme()
	_fix_button_spacing()

	get_tree().node_added.connect(_on_node_added)


func _create_window_theme() -> void:
	var background := StyleBoxFlat.new()

	background.bg_color = Color(
		0.0,
		0.0,
		0.0,
		0.82
	)

	background.expand_margin_top = 48.0

	window_theme.set_stylebox(
		"embedded_border",
		"Window",
		background
	)

	window_theme.set_stylebox(
		"embedded_unfocused_border",
		"Window",
		background
	)

	var panel := StyleBoxEmpty.new()

	panel.content_margin_left = 32
	panel.content_margin_right = 32
	panel.content_margin_top = 28
	panel.content_margin_bottom = 28

	window_theme.set_stylebox(
		"panel",
		"AcceptDialog",
		panel
	)

	window_theme.set_stylebox(
		"panel",
		"ConfirmationDialog",
		panel
	)

	window_theme.set_font(
		"title_font",
		"Window",
		MENU_FONT
	)

	window_theme.set_font_size(
		"title_font_size",
		"Window",
		28
	)

	window_theme.set_font(
		"font",
		"Label",
		MENU_FONT
	)

	window_theme.set_font_size(
		"font_size",
		"Label",
		24
	)

	window_theme.set_font(
		"font",
		"Button",
		MENU_FONT
	)

	window_theme.set_font_size(
		"font_size",
		"Button",
		24
	)

	window_theme.set_color(
		"title_color",
		"Window",
		Color.WHITE
	)

	var image := CLOSE_ICON.get_image()

	if image.is_compressed():
		image.decompress()

	image.resize(
		36,
		36,
		Image.INTERPOLATE_LANCZOS
	)

	var close_texture := ImageTexture.create_from_image(image)

	window_theme.set_icon(
		"close",
		"Window",
		close_texture
	)

	window_theme.set_icon(
		"close_pressed",
		"Window",
		close_texture
	)

	window_theme.set_constant(
		"title_height",
		"Window",
		48
	)

	window_theme.set_constant(
		"close_h_offset",
		"Window",
		42
	)

	window_theme.set_constant(
		"close_v_offset",
		"Window",
		42
	)

func _on_node_added(node: Node) -> void:
	if not node is Window:
		return

	if node == get_tree().root:
		return

	if node is PopupMenu:
		return

	var window := node as Window

	window.theme = window_theme
	window.transparent = true
	window.transparent_bg = true

	if window is AcceptDialog:
		var dialog := window as AcceptDialog

		_configure_dialog(dialog)

		dialog.about_to_popup.connect(
			_configure_dialog.bind(dialog)
		)



func _fix_button_spacing() -> void:
	for state in ["normal", "hover", "pressed", "focus", "disabled"]:
		var style := window_theme.get_stylebox(
			state,
			"Button"
		)

		if style == null:
			continue

		var adjusted := style.duplicate() as StyleBox

		adjusted.content_margin_left = 20.0
		adjusted.content_margin_right = 20.0
		adjusted.content_margin_top = 12.0
		adjusted.content_margin_bottom = 12.0

		window_theme.set_stylebox(
			state,
			"Button",
			adjusted
		)

	window_theme.set_constant(
		"buttons_separation",
		"AcceptDialog",
		20
	)

	window_theme.set_constant(
		"buttons_separation",
		"ConfirmationDialog",
		20
	)

	window_theme.set_constant(
		"separation",
		"HBoxContainer",
		16
	)


func _configure_dialog(dialog: AcceptDialog) -> void:
	var viewport_size := get_viewport().get_visible_rect().size

	var dialog_width := minf(
		600.0,
		viewport_size.x * 0.85
	)

	var text_width := maxf(
		100.0,
		dialog_width - 64.0
	)

	dialog.dialog_autowrap = true
	dialog.wrap_controls = true

	var label := dialog.get_label()

	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.custom_minimum_size = Vector2(text_width, 0)

	label.add_theme_constant_override(
		"line_spacing",
		6
	)

	var ok_button := dialog.get_ok_button()

	ok_button.custom_minimum_size.y = 54.0

	if dialog is ConfirmationDialog:
		var confirmation := dialog as ConfirmationDialog
		var cancel_button := confirmation.get_cancel_button()

		cancel_button.custom_minimum_size.y = 54.0

	dialog.min_size = Vector2i(
		int(dialog_width),
		150
	)

	dialog.reset_size()