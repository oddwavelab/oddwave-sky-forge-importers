"""Sky Forge Blender 4.2 LTS / 5.2+ / 5.3+ add-on. File > Import > Oddwave Sky Forge Kit.

Default: camera beauty, glossy+transmission sun-masked IBL, diffuse analytic rig + star floor.
Alternate ibl_diffuse_and_specular: all non-camera rays use IBL, analytic fill OFF.
Contract coordinates (x,y,z) -> Blender (x,-z,y), a proper rotation.
"""
bl_info = {"name": "Oddwave Sky Forge", "author": "Oddwave Lab", "version": (0, 3, 4),
           "blender": (4, 2, 0), "category": "Import-Export"}
import json
import math
import uuid
from pathlib import Path
import bpy
from mathutils import Vector
from bpy.props import StringProperty, BoolProperty, EnumProperty

NAME = "Oddwave_SkyForge"
TAG = "oddwave_skyforge_owner"


def resolve_fill(data, physical=False):
    lights = {x["id"]: x for x in data["lights"]}
    key, fill = lights["key_sun"], lights["planet_shine_fill"]
    k = 0.0 if key["occluded_by_planet"] else float(key["irradiance"])
    f = float(fill["irradiance"])
    if physical or fill.get("fill_mode") != "cinematic":
        return 1.0
    return max(1.0, min(k / (6.0 * f), 28.0)) if k > 0 and f > 0 else 1.0


def read_kit(directory):
    directory = Path(directory).resolve()
    if not (directory / "lighting.json").is_file() and (directory / "kit" / "lighting.json").is_file():
        directory = directory / "kit"
    data = json.loads((directory / "lighting.json").read_text(encoding="utf-8-sig"))
    if data.get("schema") != "oddwave.skyforge.lighting/0.1":
        raise ValueError("Unsupported Sky Forge schema")
    if data["frame"]["up"] != "+Y" or data["frame"]["forward"] != "-Z":
        raise ValueError("Unsupported coordinate frame")
    if {x["id"] for x in data["lights"]} != {"key_sun", "planet_shine_fill"} or len(data["lights"]) != 2:
        raise ValueError("Expected exactly key_sun and planet_shine_fill")
    for light in data["lights"]:
        for value in [light["irradiance"], *light["color_linear"]]:
            if not math.isfinite(value) or value < 0:
                raise ValueError("Invalid radiometry")
        d = light["direction_to_light"]
        if len(d) != 3 or not all(math.isfinite(x) for x in d) or abs(sum(x*x for x in d)-1) > .002:
            raise ValueError("Light direction must be a finite unit vector")
    if not math.isfinite(data["ambient"]["radiance"]) or data["ambient"]["radiance"] < 0:
        raise ValueError("Invalid star ambient")
    for name in ("sky_beauty", "ibl_sunmasked"):
        if data["files"][name] != name + ".exr" or not (directory / (name + ".exr")).is_file():
            raise ValueError("Missing contract EXR: " + name)
    return directory, data


def _managed(scene):
    return [c for c in scene.collection.children if c.get(TAG)]


def _purge(token):
    # Delete ONLY unused, owned datablocks; never purge users' orphan data.
    for blocks in (bpy.data.lights, bpy.data.cameras, bpy.data.worlds, bpy.data.images):
        for item in list(blocks):
            if item.get(TAG) == token and item.users == 0:
                blocks.remove(item)


def remove_kit(scene=None):
    scene = scene or bpy.context.scene
    found = _managed(scene)
    for coll in found:
        token = coll[TAG]
        if scene.world == coll.get("applied_world"):
            scene.world = coll.get("previous_world")
        if "previous_exposure" in coll and hasattr(scene, "view_settings"):
            scene.view_settings.exposure = float(coll["previous_exposure"])
        if scene.camera and scene.camera.get(TAG) == token:
            scene.camera = None
        for obj in list(coll.objects):
            if obj.get(TAG) == token and len(obj.users_collection) == 1:
                bpy.data.objects.remove(obj, do_unlink=True)
            else:
                if obj.name not in scene.collection.objects:
                    scene.collection.objects.link(obj)
                coll.objects.unlink(obj)
        for child in list(coll.children):
            if child.name not in scene.collection.children:
                scene.collection.children.link(child)
        bpy.data.collections.remove(coll)
        _purge(token)
    return bool(found)


def import_kit(directory, scene=None, physical=False, energy_mode="rig_diffuse_ibl_specular"):
    scene = scene or bpy.context.scene
    if bpy.app.version < (4, 2, 0):
        raise RuntimeError("Sky Forge 1-click importer requires Blender 4.2 LTS or newer. On older versions, follow blender/RECIPE_Blender_5.3.md.")
    if bpy.app.version < (5, 2, 0):
        print("[Oddwave Sky Forge] Note: verified on Blender 5.2 LTS / 5.3+; running in Blender 4.2+ compatibility mode.")
    if energy_mode not in ("rig_diffuse_ibl_specular", "ibl_diffuse_and_specular"):
        raise ValueError("Unsupported energy mode")
    directory, data = read_kit(directory)  # all file/metadata checks before mutation
    if any(c.name == NAME and not c.get(TAG) for c in scene.collection.children):
        raise ValueError("A user collection occupies Oddwave_SkyForge")
    token = str(uuid.uuid4())
    coll = bpy.data.collections.new(NAME + "_staging")
    coll[TAG] = token
    try:
        world = bpy.data.worlds.new(NAME)
        world[TAG] = token
        if hasattr(world, "use_nodes") and not world.use_nodes:
            world.use_nodes = True
        if hasattr(world, "sun_threshold"):
            world.sun_threshold = 0.0  # never extract another sun from the world
        tree = world.node_tree
        tree.nodes.clear()
        def node(kind, name, x, y):
            n = tree.nodes.new(kind); n.name = n.label = name; n.location = (x, y)
            return n
        coord = node("ShaderNodeTexCoord", "World Direction", -1100, 0)
        separate = node("ShaderNodeSeparateXYZ", "Blender direction", -900, 0)
        tree.links.new(coord.outputs["Generated"], separate.inputs[0])
        # Blender environment u = .5 - atan2(y,x)/(2pi).
        # Map (-By,Bx,Bz) so u = atan2(Bx,By)/(2pi), as in CONTRACT.
        swap = node("ShaderNodeCombineXYZ", "Contract panorama axes", -700, 0)
        negate = node("ShaderNodeMath", "Negate Y", -800, -200)
        negate.operation = 'MULTIPLY'; negate.inputs[1].default_value = -1
        tree.links.new(separate.outputs["Y"], negate.inputs[0])
        tree.links.new(negate.outputs[0], swap.inputs["X"])
        tree.links.new(separate.outputs["X"], swap.inputs["Y"])
        tree.links.new(separate.outputs["Z"], swap.inputs["Z"])
        textures = {}
        for i, name in enumerate(("sky_beauty", "ibl_sunmasked")):
            image = bpy.data.images.load(str(directory / (name + ".exr")), check_existing=False)
            image[TAG] = token
            for cs in ("Linear Rec.709", "Linear"):
                try:
                    image.colorspace_settings.name = cs
                    break
                except TypeError:
                    continue
            if tuple(image.size) != (data["files"]["width"], data["files"]["height"]):
                raise ValueError("EXR dimensions disagree with lighting.json")
            tex = node("ShaderNodeTexEnvironment", name, -450, 300-i*260)
            tex.image = image
            tree.links.new(swap.outputs[0], tex.inputs["Vector"])
            bg = node("ShaderNodeBackground", name + " radiance", -200, 300-i*260)
            tree.links.new(tex.outputs["Color"], bg.inputs["Color"])
            textures[name] = bg
        path = node("ShaderNodeLightPath", "Ray separation", -450, -450)
        ambient = node("ShaderNodeBackground", "Star Ambient", -200, -220)
        ambient.inputs["Color"].default_value = (*data["ambient"]["color_linear"], 1)
        ambient.inputs["Strength"].default_value = data["ambient"]["radiance"]
        noncamera = textures["ibl_sunmasked"].outputs[0]
        if energy_mode == "rig_diffuse_ibl_specular":
            glossy_or_trans = node("ShaderNodeMath", "Glossy or Transmission", -200, -450)
            glossy_or_trans.operation = 'MAXIMUM'
            tree.links.new(path.outputs["Is Glossy Ray"], glossy_or_trans.inputs[0])
            tree.links.new(path.outputs["Is Transmission Ray"], glossy_or_trans.inputs[1])
            diffuse = node("ShaderNodeMixShader", "Diffuse rig / glossy+trans IBL", 40, -50)
            tree.links.new(glossy_or_trans.outputs[0], diffuse.inputs[0])
            tree.links.new(ambient.outputs[0], diffuse.inputs[1])
            tree.links.new(noncamera, diffuse.inputs[2])
            noncamera = diffuse.outputs[0]
        camera = node("ShaderNodeMixShader", "Camera beauty / sun-masked lighting", 260, 200)
        tree.links.new(path.outputs["Is Camera Ray"], camera.inputs[0])
        tree.links.new(noncamera, camera.inputs[1])
        tree.links.new(textures["sky_beauty"].outputs[0], camera.inputs[2])
        out = node("ShaderNodeOutputWorld", "World Output", 500, 200)
        tree.links.new(camera.outputs[0], out.inputs["Surface"])
        boost = resolve_fill(data, physical)
        for entry in data["lights"]:
            fill = entry["id"] == "planet_shine_fill"
            light = bpy.data.lights.new("Planet-Shine Fill" if fill else "Key Sun", "SUN")
            light[TAG] = token
            # Blender SUN strength is irradiance; Lambert BRDF divides by pi.
            light.energy = entry["irradiance"] * (boost if fill else 1.0)
            if (fill and energy_mode == "ibl_diffuse_and_specular") or (not fill and entry["occluded_by_planet"]):
                light.energy = 0
            light.color = entry["color_linear"]
            light.angle = math.radians(entry["angular_diameter_deg"] if not fill else entry["godot"]["light_angular_distance"])
            light.specular_factor = 0 if fill else 1
            if hasattr(light, "transmission_factor"):
                light.transmission_factor = 0 if fill else 1
            light.use_shadow = not fill
            obj = bpy.data.objects.new(light.name, light); obj[TAG] = token
            obj.visible_glossy = not fill
            obj.visible_transmission = not fill
            d = entry["direction_of_travel"]
            obj.rotation_euler = Vector((d[0], -d[2], d[1])).to_track_quat('-Z', 'Y').to_euler()
            coll.objects.link(obj)
        coll["applied_world"] = world
        coll["fill_boost"] = boost
        coll["energy_mode"] = energy_mode
        coll["recipe_hash"] = data["recipe_hash"]
    except Exception:
        for obj in list(coll.objects):
            bpy.data.objects.remove(obj, do_unlink=True)
        bpy.data.collections.remove(coll)
        _purge(token)
        raise
    remove_kit(scene)
    if scene.world:
        coll["previous_world"] = scene.world
    rv = data.get("recommended_view") or {}
    ev = rv.get("exposure_ev")
    if isinstance(ev, (int, float)) and math.isfinite(ev) and hasattr(scene, "view_settings"):
        coll["previous_exposure"] = float(scene.view_settings.exposure)
        scene.view_settings.exposure = float(ev)
    if scene.camera is None:
        fill_entry = next((x for x in data["lights"] if x["id"] == "planet_shine_fill"), None)
        d = (fill_entry or {}).get("direction_to_light") or [0.0, 0.0, -1.0]
        cam_data = bpy.data.cameras.new(NAME + "_Camera")
        cam_data[TAG] = token
        cam_data.lens = 28.0
        cam_obj = bpy.data.objects.new(NAME + "_Camera", cam_data)
        cam_obj[TAG] = token
        cam_obj.rotation_euler = Vector((d[0], -d[2], d[1])).normalized().to_track_quat('-Z', 'Y').to_euler()
        coll.objects.link(cam_obj)
        scene.camera = cam_obj
    scene.collection.children.link(coll)
    coll.name = NAME
    scene.world = world
    return coll


class ODDWAVE_OT_import(bpy.types.Operator):
    bl_idname = "oddwave.import_skyforge"
    bl_label = "Import Sky Forge Kit"
    bl_options = {'REGISTER', 'UNDO'}
    directory: StringProperty(subtype='DIR_PATH')
    physical: BoolProperty(name="Physical planet-shine (1x)", default=False)
    energy_mode: EnumProperty(
        name="Lighting mode",
        items=[
            ("rig_diffuse_ibl_specular", "Analytic diffuse + IBL glossy/glass", "Default: crisp Sun + planet-shine fill, IBL for glossy & glass"),
            ("ibl_diffuse_and_specular", "Full IBL (non-camera rays)", "All non-camera rays use sun-masked IBL; analytic fill OFF"),
        ],
        default="rig_diffuse_ibl_specular",
    )
    def execute(self, context):
        try:
            coll = import_kit(self.directory, context.scene, self.physical, self.energy_mode)
        except Exception as exc:
            self.report({'ERROR'}, str(exc)); return {'CANCELLED'}
        self.report({'INFO'}, f"Imported Oddwave Sky Forge kit into '{coll.name}'")
        return {'FINISHED'}
    def invoke(self, context, event):
        context.window_manager.fileselect_add(self); return {'RUNNING_MODAL'}


class ODDWAVE_OT_remove(bpy.types.Operator):
    bl_idname = "oddwave.remove_skyforge"
    bl_label = "Remove Sky Forge Kit"
    bl_options = {'REGISTER', 'UNDO'}
    def execute(self, context):
        remove_kit(context.scene); return {'FINISHED'}


def oddwave_skyforge_import_menu(self, context):
    self.layout.operator(ODDWAVE_OT_import.bl_idname, text="Oddwave Sky Forge Kit")
    self.layout.operator(ODDWAVE_OT_remove.bl_idname)


def _clear_menu_handlers():
    for fn in list(bpy.types.TOPBAR_MT_file_import._dyn_ui_initialize()):
        if getattr(fn, "__name__", "") in ("oddwave_skyforge_import_menu", "menu") and getattr(fn, "__module__", "") == __name__:
            try:
                bpy.types.TOPBAR_MT_file_import.remove(fn)
            except ValueError:
                pass


def register():
    bpy.utils.register_class(ODDWAVE_OT_import)
    bpy.utils.register_class(ODDWAVE_OT_remove)
    _clear_menu_handlers()
    bpy.types.TOPBAR_MT_file_import.append(oddwave_skyforge_import_menu)


def unregister():
    _clear_menu_handlers()
    for cls in (ODDWAVE_OT_remove, ODDWAVE_OT_import):
        try:
            bpy.utils.unregister_class(cls)
        except RuntimeError:
            pass


if __name__ == "__main__":
    try:
        unregister()
    except Exception:
        pass
    register()
