@tool
extends EditorPlugin
const Importer = preload("oddwave_sky_import.gd")
var chooser: EditorFileDialog
var status: AcceptDialog

func _enter_tree() -> void:
	chooser = EditorFileDialog.new()
	chooser.file_mode = EditorFileDialog.FILE_MODE_OPEN_DIR
	chooser.access = EditorFileDialog.ACCESS_FILESYSTEM
	chooser.title = "Select Sky Forge kit folder"
	get_editor_interface().get_base_control().add_child(chooser)
	chooser.dir_selected.connect(_import)
	status = AcceptDialog.new()
	get_editor_interface().get_base_control().add_child(status)
	add_tool_menu_item("Import Sky Forge Kit", _choose)
	add_tool_menu_item("Remove Sky Forge Kit", _remove)

func _exit_tree() -> void:
	remove_tool_menu_item("Import Sky Forge Kit")
	remove_tool_menu_item("Remove Sky Forge Kit")
	chooser.queue_free()
	status.queue_free()

func _choose() -> void:
	chooser.popup_centered_ratio(0.7)

func _import(directory: String) -> void:
	var result := Importer.import_kit(get_editor_interface().get_edited_scene_root(), directory)
	if result.ok:
		get_editor_interface().mark_scene_as_unsaved()
	status.dialog_text = "Sky Forge imported. Remove restores the previous environment." if result.ok else result.error
	status.popup_centered()

func _remove() -> void:
	if Importer.remove_rig(get_editor_interface().get_edited_scene_root()):
		get_editor_interface().mark_scene_as_unsaved()
