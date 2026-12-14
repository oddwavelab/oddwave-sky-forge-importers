# Godot 4.3+ install: Oddwave Sky Forge plugin

1. Copy this ZIP's `godot/addons/` folder into your Godot project root, so you get
   `res://addons/oddwave_sky/plugin.cfg`.
2. Project → Project Settings → **Plugins** → tick **Enable** next to "Oddwave Sky Forge".
3. Open the scene you want to light, then **Project → Tools → Import Sky Forge Kit** and select the folder containing
   `lighting.json` (in the Io Orbit sample kit that is the `kit/` subfolder; in a custom 4K/8K export that is the extracted root folder).
   The sky, sun-masked reflections, key Sun and planet-shine fill are added under one node.
4. **Project → Tools → Remove Sky Forge Kit** restores the scene's previous environment.

Code instead of the menu:
```gdscript
const SkyImport = preload("res://addons/oddwave_sky/oddwave_sky_import.gd")
func _ready() -> void:
    var result := SkyImport.import_kit(self, "<absolute path to the folder containing lighting.json>")
    if not result.ok: push_error(result.error)
```
