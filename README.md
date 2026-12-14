# Oddwave Sky Forge Importers (Blender, Unity 6, Godot 4)

Free MIT-licensed scene-lighting importers for **[Oddwave Sky Forge](https://oddwavelab.com/forge/)**, the free, zero-login browser 8K space HDRI and orbital skybox generator (0% generative AI, commercial use allowed).

## Why Two EXRs?
Standard space HDRIs bake a bright Sun disc into the reflection map. When you add a real Sun lamp for crisp shadows, metallic hulls get a double-sun specular reflection bug. Sky Forge exports a paired **two-EXR kit** (`sky_beauty.exr` + `sky_ibl_sunmasked.exr` + `lighting.json`) so your engine gets one crisp directional Sun highlight and realistic planet-shine fill.

- **Launch Sky Forge (Free in Browser):** https://oddwavelab.com/forge/
- **5-Minute Space Lighting Guide:** https://oddwavelab.com/forge/guide/
- **Free Online 32-Bit EXR Viewer (Zero Upload):** https://oddwavelab.com/tools/exr-viewer/
- **Spacescape Alternative Comparison (2027):** https://oddwavelab.com/guides/spacescape-alternative-browser-8k-exr/

## Included Importers (MIT License)
- **`blender/oddwave_sky_import_blender.py`**: 1-click Cycles & EEVEE setup for Blender 4.2 LTS, 5.2 LTS, and 5.3+
- **`unity/`**: Unity 6 URP 17 Render Graph Editor importer + Runtime lighting rig (`OddwaveSkyForgeImporter.cs`, `OddwaveSkyForgeRig.cs`)
- **`godot/addons/oddwave_sky/`**: Godot 4.3+ / 4.4 Editor plugin & sky shader (`oddwave_sky.gdshader`)

## Companion Oddwave Lab Tools (0% Generative AI)
- [Signal Forge v1.2](https://oddwavelab.com/tools/signal-forge/): Free browser procedural sci-fi UI/HUD synth
- [Oddwave Orbit](https://oddwavelab.com/tools/orbit/): Procedural 3D planets & fulldome add-on for Blender 5.2/5.3
- [Hardline](https://oddwavelab.com/tools/hardline/): 1-click sci-fi hard-surface & game PBR bake add-on for Blender
- [Full 0% AI Provenance Matrix](https://oddwavelab.com/provenance/)

## License
MIT License. Free for commercial games, films, VFX, and educational projects.
