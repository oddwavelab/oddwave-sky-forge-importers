@tool
extends Node3D
## Private restoration state. Exported resources survive PackedScene save/load.
## The importer never edits the saved Environment resources themselves.

@export var saved_environment_paths: Array[NodePath] = []
@export var saved_environments: Array[Environment] = []
@export var prior_world_environment: Environment
@export var applied_environment: Environment
@export var restoration_armed: bool = false
var _world: World3D


func _enter_tree() -> void:
	_world = get_world_3d()
	# Directions in lighting.json are WORLD directions, independent of the host transform.
	top_level = true
	global_transform = Transform3D.IDENTITY


func restore_environment() -> void:
	if not restoration_armed:
		return
	restoration_armed = false
	var external_override: Environment
	if is_instance_valid(_world) and _world.environment != null and _world.environment != applied_environment:
		external_override = _world.environment
	var owned := get_node_or_null("WorldEnvironment") as WorldEnvironment
	if owned != null:
		owned.environment = null
	for i in saved_environment_paths.size():
		var previous := get_node_or_null(saved_environment_paths[i]) as WorldEnvironment
		# Preserve an environment deliberately assigned by the user after import.
		if is_instance_valid(previous) and previous.environment == null:
			previous.environment = saved_environments[i]
	if is_instance_valid(_world):
		_world.environment = external_override if external_override != null else prior_world_environment


func _exit_tree() -> void:
	# Manual deletion / removal of the rig is reversible too.
	restore_environment()
