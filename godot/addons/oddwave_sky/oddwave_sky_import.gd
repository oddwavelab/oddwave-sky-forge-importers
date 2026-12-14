@tool
class_name OddwaveSkyImporter
extends RefCounted
## Runtime/editor-safe kit importer for CONTRACT.md oddwave.skyforge.lighting/0.1.
## import_kit(root, absolute_kit_directory, {energy_mode, fill_boost, use_physical_fill}).
## Build/validate everything first: failed imports leave the current rig/scene intact.

const SCHEMA := "oddwave.skyforge.lighting/0.1"
const RIG_NAME := "OddwaveSkyRig"
const RIG_SCRIPT = preload("oddwave_sky_rig.gd")
const SKY_SHADER = preload("oddwave_sky.gdshader")
const MODES := ["rig_diffuse_ibl_specular", "ibl_diffuse_and_specular"]


static func import_kit(scene_root: Node, kit_dir: String, options: Dictionary = {}) -> Dictionary:
	var version := Engine.get_version_info()
	if int(version.major) < 4 or (int(version.major) == 4 and int(version.minor) < 3):
		return _failure("Oddwave Sky Import requires Godot 4.3 or later.")
	if not is_instance_valid(scene_root) or not scene_root.is_inside_tree():
		return _failure("The scene root must be inside a SceneTree.")
	if bool(ProjectSettings.get_setting("rendering/lights_and_shadows/use_physical_light_units", false)):
		return _failure("Contract 0.1 uses light_energy, not physical light units. Disable physical units explicitly before import.")
	var current := scene_root.get_node_or_null(NodePath(RIG_NAME))
	if current != null and current.get_script() != RIG_SCRIPT:
		return _failure("A user node already occupies OddwaveSkyRig; it was not changed.")
	# A World3D may be shared by multiple scene roots/viewports. Do not stack rigs
	# with conflicting restoration state if called on a different root.
	var target_world := scene_root.get_viewport().find_world_3d()
	var pending: Array[Node] = [scene_root.get_tree().root]
	var rig_count := 0
	while not pending.is_empty():
		var candidate: Node = pending.pop_back()
		if candidate.get_script() == RIG_SCRIPT and candidate.get_viewport().find_world_3d() == target_world:
			if candidate.get_parent() != scene_root:
				return _failure("This World3D already has an Oddwave rig under another root; re-import/remove using that root.")
			rig_count += 1
		pending.append_array(candidate.get_children())
	if rig_count > 1:
		return _failure("Multiple managed rigs already exist under this root; remove them before importing.")
	var metadata := read_lighting(kit_dir)
	if not metadata.ok:
		return metadata
	var data: Dictionary = metadata.lighting
	var mode: String = str(options.get("energy_mode", data.energy_policy.default_mode))
	if mode not in MODES:
		return _failure("Unknown energy_mode: " + mode)
	if options.has("fill_boost") and not _nonnegative(options.fill_boost):
		return _failure("fill_boost must be finite and nonnegative.")
	if options.has("use_physical_fill") and not options.use_physical_fill is bool:
		return _failure("use_physical_fill must be a bool.")
	var fill_settings := resolve_fill(data, metadata.recipe, options)
	if not fill_settings.ok:
		return fill_settings
	var tag := str(data.recipe_hash).substr(0, 8)
	var beauty_result := load_panorama(kit_dir.path_join(data.files.sky_beauty), true, tag)
	if not beauty_result.ok:
		return beauty_result
	var ibl_result := load_panorama(kit_dir.path_join(data.files.ibl_sunmasked), true, tag)
	if not ibl_result.ok:
		return ibl_result
	var size := Vector2i(int(data.files.width), int(data.files.height))
	if beauty_result.size != size or ibl_result.size != size:
		return _failure("Both EXR dimensions must match lighting.json files.width/height.")
	var environment := make_environment(beauty_result.texture, ibl_result.texture, size)
	var ambient: Dictionary = data.ambient.godot.environment
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = _engine_color(ambient.ambient_light_color)
	environment.ambient_light_energy = float(ambient.ambient_light_energy)
	environment.ambient_light_sky_contribution = 0.0
	if mode == "ibl_diffuse_and_specular":
		environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
		environment.ambient_light_energy = 1.0
		environment.ambient_light_sky_contribution = 1.0
	environment.tonemap_exposure = float(data.recommended_view.exposure)
	var rig = RIG_SCRIPT.new()
	rig.name = RIG_NAME
	rig.set_meta("schema", SCHEMA)
	rig.set_meta("recipe_hash", data.recipe_hash)
	rig.set_meta("energy_mode", mode)
	var warnings: Array[String] = []
	if str(data.recommended_view.get("tonemapper", "ACES")) != "ACES":
		warnings.append("Godot 4.3 baseline uses ACES, not the recipe's recommended %s." % data.recommended_view.get("tonemapper"))
	for entry in data.lights:
		var spec: Dictionary = entry
		var fill: bool = spec.id == "planet_shine_fill"
		var light: Light3D = make_planet_fill(spec) if fill else make_directional_light(spec)
		# Recompute from the unboosted irradiance: never multiply exported energy twice.
		if fill:
			light.light_energy = float(spec.irradiance) / PI * float(fill_settings.boost)
		if fill and mode == "ibl_diffuse_and_specular":
			light.light_energy = 0.0
		if not fill and bool(spec.occluded_by_planet):
			light.light_energy = 0.0
		rig.add_child(light)
		if fill:
			var boost := float(fill_settings.boost)
			rig.set_meta("fill_boost", boost)
			rig.set_meta("fill_boost_source", fill_settings.source)
			if not is_equal_approx(boost, 1.0):
				warnings.append("Artistic planet-shine fill_boost = %.4f" % boost)
	var world_env := WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	# The new WorldEnvironment stays inactive until the old ones are suspended.
	rig.add_child(world_env)
	# Commit: no fallible resource I/O below this point.
	remove_rig(scene_root)
	var world := scene_root.get_viewport().find_world_3d()
	if world.camera_attributes != null:
		warnings.append("Existing world camera attributes preserved; their exposure may override the kit calibration.")
	rig.prior_world_environment = world.environment
	rig.applied_environment = environment
	scene_root.add_child(rig)
	var nodes: Array[Node] = [scene_root.get_tree().root]
	while not nodes.is_empty():
		var node: Node = nodes.pop_back()
		if node == rig:
			continue
		if node is WorldEnvironment and node.get_viewport().find_world_3d() == world:
			if node.environment != null:
				rig.saved_environment_paths.append(rig.get_path_to(node))
				rig.saved_environments.append(node.environment)
				node.environment = null
		if node is Camera3D and node.get_world_3d() == world and node.environment != null:
			warnings.append("Camera override preserved at %s; it takes precedence over the kit." % node.get_path())
		if node is Camera3D and node.get_world_3d() == world and node.attributes != null:
			warnings.append("Camera attributes preserved at %s; check its exposure for calibration." % node.get_path())
		nodes.append_array(node.get_children())
	rig.restoration_armed = true
	world_env.environment = environment
	# Preserve the host scene's nodes/resources/ownership; only own our new subtree.
	var owner_root := scene_root.owner if scene_root.owner != null else scene_root
	rig.owner = owner_root
	for child in rig.get_children():
		child.owner = owner_root
	return {"ok": true, "rig": rig, "environment": environment, "lighting": data, "warnings": warnings}


static func remove_rig(scene_root: Node) -> bool:
	if not is_instance_valid(scene_root):
		return false
	# Script identity protects user nodes and still recognizes a renamed managed rig.
	for child in scene_root.get_children():
		if child.get_script() == RIG_SCRIPT:
			child.call("restore_environment")
			scene_root.remove_child(child)
			child.free()
			return true
	return false


static func make_environment(beauty: Texture2D, ibl: Texture2D, size: Vector2i) -> Environment:
	var material := ShaderMaterial.new()
	material.shader = SKY_SHADER
	material.set_shader_parameter("beauty", beauty)
	material.set_shader_parameter("ibl", ibl)
	material.set_shader_parameter("panorama_size", Vector2(size))
	var sky := Sky.new()
	sky.sky_material = material
	sky.radiance_size = Sky.RADIANCE_SIZE_1024
	# QUALITY updates every roughness layer together, unlike INCREMENTAL mode.
	sky.process_mode = Sky.PROCESS_MODE_QUALITY
	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.sky_custom_fov = 0.0
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	# AgX is not present in Godot 4.3. ACES is the fixed A/B baseline on all versions.
	environment.tonemap_mode = Environment.TONE_MAPPER_ACES
	environment.tonemap_exposure = 1.0
	environment.tonemap_white = 6.0
	environment.glow_enabled = true
	environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	environment.glow_intensity = 0.18
	environment.glow_strength = 0.8
	environment.glow_bloom = 0.0
	environment.glow_hdr_threshold = 1.5
	environment.glow_hdr_scale = 1.0
	environment.glow_hdr_luminance_cap = 12.0
	return environment


static func read_lighting(kit_dir: String) -> Dictionary:
	var loaded := _read_json(kit_dir.path_join("lighting.json"))
	if not loaded.ok:
		return loaded
	var error := validate_lighting(loaded.data)
	if not error.is_empty():
		return _failure(error)
	var recipe: Dictionary = {}
	var planet_center := Vector3.ZERO
	var provenance_path := kit_dir.path_join("provenance.json")
	if FileAccess.file_exists(provenance_path):
		var provenance := _read_json(provenance_path)
		if not provenance.ok:
			return provenance
		if provenance.data.get("recipe_hash") != loaded.data.recipe_hash:
			return _failure("provenance.json recipe_hash disagrees with lighting.json.")
		if not provenance.data.get("recipe", {}) is Dictionary:
			return _failure("provenance.json recipe must be an object.")
		recipe = provenance.data.get("recipe", {})
		var astro: Variant = provenance.data.get("astrophysics", {})
		if astro is Dictionary and _triple(astro.get("planet_center_direction")):
			planet_center = _vec3(astro.planet_center_direction)
			if absf(planet_center.length() - 1.0) > 0.001:
				return _failure("provenance planet_center_direction must be a unit vector.")
	return {"ok": true, "lighting": loaded.data, "recipe": recipe, "planet_center": planet_center}


static func _read_json(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return _failure("Cannot read %s: %s" % [path, error_string(FileAccess.get_open_error())])
	if file.get_length() > 1048576:
		return _failure("JSON exceeds the 1 MiB safety limit: " + path)
	var json := JSON.new()
	if json.parse(file.get_as_text()) != OK or not json.data is Dictionary:
		return _failure("Invalid JSON object: " + path)
	return {"ok": true, "data": json.data}


static func resolve_fill(data: Dictionary, recipe: Dictionary, options: Dictionary) -> Dictionary:
	var boost: Variant = 1.0
	var source := "lighting.planet_shine_fill.fill_boost"
	for spec in data.lights:
		if spec.id == "planet_shine_fill":
			boost = spec.fill_boost
	# Optional v2 artistic recommendation; old contract kits remain supported.
	if recipe.has("cinematic_fill_boost"):
		boost = recipe.cinematic_fill_boost
		source = "recipe.cinematic_fill_boost"
	if recipe.get("cinematic") is Dictionary and recipe.cinematic.has("fill_boost"):
		boost = recipe.cinematic.fill_boost
		source = "recipe.cinematic.fill_boost"
	if data.recommended_view.has("fill_boost"):
		boost = data.recommended_view.fill_boost
		source = "lighting.recommended_view.fill_boost"
	if options.has("fill_boost"):
		boost = options.fill_boost
		source = "explicit_override"
	if options.get("use_physical_fill", false):
		boost = 1.0
		source = "use_physical_fill"
	if not _nonnegative(boost):
		return _failure(source + " must be finite and nonnegative.")
	# Cinematic is an explicit artistic diffuse lift. Solve from unboosted
	# irradiance for 6:1 key:fill; retain measured colour and Physical/overrides.
	if not options.has("fill_boost") and not options.get("use_physical_fill", false):
		var key_energy := 0.0
		var fill_energy := 0.0
		var cinematic := false
		for spec in data.lights:
			if spec.id == "key_sun" and not bool(spec.occluded_by_planet):
				key_energy = float(spec.godot.light_energy)
			elif spec.id == "planet_shine_fill":
				fill_energy = float(spec.irradiance) / PI
				cinematic = spec.get("fill_mode", "") == "cinematic"
		if cinematic:
			boost = minf(key_energy / (6.0 * fill_energy), 28.0) if key_energy > 0.0 and fill_energy > 0.0 else 1.0
			source = "cinematic_diffuse_key_to_fill_6_to_1_cap_28"
	return {"ok": true, "boost": float(boost), "source": source}


static func make_directional_light(spec: Dictionary) -> DirectionalLight3D:
	var light := DirectionalLight3D.new()
	var fill: bool = spec.id == "planet_shine_fill"
	light.name = "PlanetShineFill" if fill else "KeySun"
	light.light_color = _engine_color(spec.godot.light_color)
	light.light_energy = float(spec.godot.light_energy)
	if not fill and bool(spec.occluded_by_planet):
		light.light_energy = 0.0
	light.light_specular = 0.0 if fill else 1.0
	light.light_angular_distance = float(spec.godot.light_angular_distance)
	# This directional approximation supplies broad diffuse planet bounce only.
	# A 20-degree PCSS shadow kernel produced stipple; the extended disc itself
	# remains exclusively in the sun-masked IBL, including all planet specular.
	light.shadow_enabled = false if fill else bool(spec.godot.shadow_enabled)
	light.shadow_blur = 1.0
	light.shadow_bias = 0.05
	light.shadow_normal_bias = 1.0
	light.directional_shadow_max_distance = 200.0
	var travel := _vec3(spec.direction_of_travel).normalized()
	var up := Vector3.RIGHT if absf(travel.dot(Vector3.UP)) > 0.999 else Vector3.UP
	light.basis = Basis.looking_at(travel, up)
	return light


static func make_planet_fill(spec: Dictionary) -> OmniLight3D:
	# Godot 4.3 Forward+ hardcodes directional specular_amount=1.0 in
	# scene_forward_clustered.glsl:1887, ignoring Light3D.light_specular.
	# Its omni path DOES pass specular_amount. Use a far-field diffuse source
	# rather than changing customer materials or suppressing genuine sky IBL.
	# At the 30 m harness scale direction error is <0.018 degrees. The finite
	# range cutoff is <0.000002% at the origin; inverse-distance decay is off.
	var light := OmniLight3D.new()
	light.name = "PlanetShineFill"
	light.light_color = _engine_color(spec.godot.light_color)
	light.light_energy = float(spec.godot.light_energy)
	light.light_specular = 0.0
	light.shadow_enabled = false
	light.omni_attenuation = 0.0
	light.omni_range = 10000000.0
	var direction := _vec3(spec.direction_to_light).normalized()
	light.position = direction * 100000.0
	var up := Vector3.RIGHT if absf(direction.dot(Vector3.UP)) > 0.999 else Vector3.UP
	light.basis = Basis.looking_at(-direction, up)
	light.set_meta("diffuse_only_backend", "far_field_omni_godot_directional_specular_workaround")
	return light


static func load_panorama(path: String, require_half: bool = false, cache_tag: String = "") -> Dictionary:
	if not FileAccess.file_exists(path):
		return _failure("Missing panorama: " + path)
	var image := Image.new()
	var error := image.load(path)
	if error != OK or image.is_empty():
		return _failure("Cannot decode panorama %s: %s" % [path, error_string(error)])
	if image.get_width() != 2 * image.get_height():
		return _failure("Expected a 2:1 equirectangular panorama: " + path)
	if require_half and image.get_format() not in [Image.FORMAT_RGBH, Image.FORMAT_RGBAH, Image.FORMAT_RGBF, Image.FORMAT_RGBAF, Image.FORMAT_RGBE9995]:
		return _failure("Kit panoramas must decode as HDR float images: " + path)
	if require_half:
		# Some Godot builds decode HALF EXRs to float32. Preserve the kit's HALF
		# precision on upload instead of doubling 8K texture storage unnecessarily.
		image.convert(Image.FORMAT_RGBH)
	if path.get_extension().to_lower() == "png":
		# PNG is sRGB; EXR is already linear. Both shader inputs are linear ImageTextures.
		image.convert(Image.FORMAT_RGBA8)
		# Decode to float, not back to 8-bit linear (which would crush faint stars).
		var source := image.get_data()
		var linear := PackedFloat32Array()
		linear.resize(source.size())
		var lut := PackedFloat32Array()
		lut.resize(256)
		for i in 256:
			var value := float(i) / 255.0
			lut[i] = value / 12.92 if value <= 0.04045 else pow((value + 0.055) / 1.055, 2.4)
		for i in source.size():
			linear[i] = float(source[i]) / 255.0 if i % 4 == 3 else lut[source[i]]
		image = Image.create_from_data(image.get_width(), image.get_height(), false, Image.FORMAT_RGBAF, linear.to_byte_array())
		image.convert(Image.FORMAT_RGBAH)
	var tex := ImageTexture.create_from_image(image)
	var ext_path := _external_texture_path(path, cache_tag)
	if not ext_path.is_empty():
		var dir_abs := ProjectSettings.globalize_path(ext_path.get_base_dir())
		if DirAccess.make_dir_recursive_absolute(dir_abs) == OK:
			if ResourceSaver.save(tex, ext_path, ResourceSaver.FLAG_COMPRESS) == OK:
				tex.take_over_path(ext_path)
	return {"ok": true, "texture": tex, "size": image.get_size()}


static func _external_texture_path(source_path: String, cache_tag: String) -> String:
	# Save imported ImageTextures as external binary .res files inside res:// so saving
	# the .tscn stores a tiny ExtResource reference (~5 KB) instead of embedding 400+ MB inline.
	var stem := source_path.get_file().get_basename()
	var local := ProjectSettings.localize_path(source_path)
	if local.begins_with("res://"):
		return local.get_base_dir().path_join(stem + ".res")
	var prefix := (cache_tag + "_") if not cache_tag.is_empty() else ""
	return "res://addons/oddwave_sky/imported/" + prefix + stem + ".res"


static func validate_lighting(d: Dictionary) -> String:
	if d.get("schema") != SCHEMA:
		return "Unsupported lighting schema (expected " + SCHEMA + ")."
	for key in ["generator", "units", "frame", "files", "energy_policy", "ambient", "recommended_view"]:
		if not d.get(key) is Dictionary:
			return "Missing/invalid object: " + key
	if not d.get("recipe_hash") is String or not d.get("preset_id") is String:
		return "recipe_hash and preset_id must be strings."
	if d.frame.get("up") != "+Y" or d.frame.get("forward") != "-Z":
		return "Unsupported coordinate frame."
	if d.files.get("sky_beauty") != "sky_beauty.exr" or d.files.get("ibl_sunmasked") != "ibl_sunmasked.exr":
		return "Contract 0.1 requires sky_beauty.exr and ibl_sunmasked.exr."
	if not _nonnegative(d.files.get("width")) or not _nonnegative(d.files.get("height")):
		return "Invalid panorama dimensions."
	var w := int(d.files.width)
	var h := int(d.files.height)
	if w != d.files.width or h != d.files.height or w != 2 * h or h < 1 or w > 16384:
		return "Panoramas must be integer-sized 2:1 images, width <= 16384."
	if d.energy_policy.get("default_mode") not in MODES:
		return "Unsupported energy policy."
	if not d.get("lights") is Array or d.lights.size() != 2:
		return "Expected exactly key_sun and planet_shine_fill."
	var ids: Array[String] = []
	for entry in d.lights:
		if not entry is Dictionary:
			return "Invalid light entry."
		var spec: Dictionary = entry
		var id: String = str(spec.get("id", ""))
		if id not in ["key_sun", "planet_shine_fill"] or id in ids or spec.get("type") != "directional":
			return "Duplicate/unsupported light id or type."
		ids.append(id)
		if not _triple(spec.get("direction_to_light")) or not _triple(spec.get("direction_of_travel")):
			return id + ": invalid direction."
		var to_light := _vec3(spec.direction_to_light)
		var travel := _vec3(spec.direction_of_travel)
		if absf(to_light.length() - 1.0) > 0.001 or (to_light + travel).length() > 0.001:
			return id + ": directions must be unit, opposite vectors."
		if not _triple(spec.get("color_linear"), true) or not _nonnegative(spec.get("irradiance")) or not spec.get("godot") is Dictionary:
			return id + ": invalid radiometric values."
		var g: Dictionary = spec.godot
		if g.get("node") != "DirectionalLight3D" or not _triple(g.get("light_color"), true) or not _triple(g.get("rotation_degrees")):
			return id + ": invalid Godot mapping."
		if not _nonnegative(g.get("light_energy")) or not _nonnegative(g.get("light_angular_distance")) or not g.get("shadow_enabled") is bool:
			return id + ": invalid Godot energy/angular distance/shadows."
		if g.light_angular_distance > 90.0:
			return id + ": angular distance exceeds 90 degrees."
		var expected := float(spec.irradiance) / PI
		if id == "planet_shine_fill":
			if not _nonnegative(spec.get("fill_boost")) or g.get("light_specular") != 0.0:
				return "Fill must supply fill_boost and light_specular=0."
			expected *= float(spec.fill_boost)
		else:
			if not spec.get("occluded_by_planet") is bool:
				return "Sun must declare occluded_by_planet."
			if spec.occluded_by_planet:
				expected = 0.0
		if absf(float(g.light_energy) - expected) > maxf(0.000002, expected * 0.0001):
			return id + ": energy disagrees with irradiance/pi and fill_boost."
		if (_vec3(spec.color_linear) - _vec3(g.light_color)).length() > 0.00001:
			return id + ": linear color and Godot color disagree."
	if not d.ambient.get("godot") is Dictionary or not d.ambient.godot.get("environment") is Dictionary:
		return "Missing ambient.godot.environment."
	var a: Dictionary = d.ambient.godot.environment
	if a.get("ambient_light_source") != "COLOR" or a.get("ambient_light_sky_contribution") != 0.0:
		return "Default ambient must use COLOR with zero sky contribution."
	if not _nonnegative(a.get("ambient_light_energy")) or not _triple(a.get("ambient_light_color"), true):
		return "Invalid ambient values."
	if not _nonnegative(d.ambient.get("radiance")) or not _triple(d.ambient.get("color_linear"), true):
		return "Invalid ambient radiance/color_linear."
	if absf(float(d.ambient.radiance) - float(a.ambient_light_energy)) > 0.000002 or (_vec3(d.ambient.color_linear) - _vec3(a.ambient_light_color)).length() > 0.00001:
		return "Ambient radiance/color and Godot mapping disagree."
	if not _nonnegative(d.recommended_view.get("exposure")) or d.recommended_view.exposure <= 0.0:
		return "Exposure must be positive and finite."
	return ""


static func _nonnegative(value: Variant) -> bool:
	return (value is float or value is int) and is_finite(float(value)) and float(value) >= 0.0


static func _triple(value: Variant, positive: bool = false) -> bool:
	if not value is Array or value.size() != 3:
		return false
	for x in value:
		if not (x is int or x is float) or not is_finite(float(x)) or (positive and float(x) < 0.0):
			return false
	return true


static func _vec3(a: Array) -> Vector3:
	return Vector3(float(a[0]), float(a[1]), float(a[2]))


static func _engine_color(a: Array) -> Color:
	# Light3D / Environment color properties are sRGB-facing; renderer decodes them.
	return Color(float(a[0]), float(a[1]), float(a[2])).linear_to_srgb()


static func _failure(message: String) -> Dictionary:
	return {"ok": false, "error": message}
