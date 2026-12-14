using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using UnityEditor;
using UnityEditor.SceneManagement;
using UnityEngine;
using UnityEngine.Rendering;
using UnityEngine.Rendering.Universal;
using UnityEngine.SceneManagement;

namespace Oddwave.SkyForge.Editor
{
    public sealed class OddwaveSkyForgeImporter : EditorWindow
    {
        const string RigName = "Oddwave_SkyForge_Rig";
        [Serializable] public sealed class Files { public string sky_beauty, ibl_sunmasked; public int width, height; }
        [Serializable] public sealed class Frame { public string up, forward; }
        [Serializable] public sealed class LightSpec
        {
            public string id, fill_mode;
            public float[] direction_to_light, color_linear;
            public float irradiance;
            public bool occluded_by_planet;
        }
        [Serializable] public sealed class Ambient { public float radiance; public float[] color_linear; }
        [Serializable] public sealed class Kit
        {
            public string schema, recipe_hash, preset_id;
            public Files files; public Frame frame; public LightSpec[] lights; public Ambient ambient;
        }
        string directory = "";
        bool physical;
        string status = "Select a folder containing the two EXRs and lighting.json.";

        [MenuItem("Tools/Oddwave Lab/Import Sky Forge Kit")]
        public static void Open() { GetWindow<OddwaveSkyForgeImporter>("Sky Forge"); }
        void OnGUI()
        {
            EditorGUILayout.LabelField("Sky Forge · calibrated orbital lighting", EditorStyles.boldLabel);
            directory = EditorGUILayout.TextField("Kit folder", directory);
            if (GUILayout.Button("Choose kit folder")) directory = EditorUtility.OpenFolderPanel("Sky Forge kit", directory, "");
            physical = EditorGUILayout.Toggle("Physical fill (1×)", physical);
            if (GUILayout.Button("Import into current scene"))
            {
                try { ImportKit(directory, physical); status = "Imported. Existing objects and materials retained."; }
                catch (Exception e) { status = e.Message; Debug.LogException(e); }
            }
            if (GUILayout.Button("Remove Sky Forge Kit")) { RemoveKit(); status = "Removed; previous lighting restored."; }
            EditorGUILayout.HelpBox(status, MessageType.Info);
        }

        static Vector3 Direction(float[] d) { return new Vector3(d[0], d[1], -d[2]).normalized; }
        static Color LinearColor(float[] c) { return new Color(c[0], c[1], c[2], 1); }
        static bool Finite(float v) { return !float.IsNaN(v) && !float.IsInfinity(v); }
        public static float ResolveFill(Kit data, bool physical)
        {
            var key = data.lights.Single(x => x.id == "key_sun");
            var fill = data.lights.Single(x => x.id == "planet_shine_fill");
            if (physical || fill.fill_mode != "cinematic") return 1;
            return !key.occluded_by_planet && key.irradiance > 0 && fill.irradiance > 0
                ? Mathf.Max(1f, Mathf.Min(key.irradiance / (6 * fill.irradiance), 28)) : 1;
        }
        public static Kit ReadKit(string folder)
        {
            var data = JsonUtility.FromJson<Kit>(File.ReadAllText(Path.Combine(folder, "lighting.json")));
            if (data == null || data.schema != "oddwave.skyforge.lighting/0.1" || data.frame == null || data.frame.up != "+Y" || data.frame.forward != "-Z")
                throw new InvalidDataException("Unsupported Sky Forge schema/frame.");
            if (data.lights == null || data.lights.Length != 2 || data.lights.Count(x => x.id == "key_sun") != 1 || data.lights.Count(x => x.id == "planet_shine_fill") != 1)
                throw new InvalidDataException("Expected key_sun and planet_shine_fill.");
            foreach (var light in data.lights)
            {
                if (!Finite(light.irradiance) || light.irradiance < 0 || light.color_linear == null || light.color_linear.Length != 3 || light.color_linear.Any(x => !Finite(x) || x < 0)
                    || light.direction_to_light == null || light.direction_to_light.Length != 3 || light.direction_to_light.Any(x => !Finite(x))
                    || Mathf.Abs(light.direction_to_light.Sum(x => x*x) - 1) > .002f)
                    throw new InvalidDataException("Invalid light radiometry/direction.");
            }
            if (data.ambient == null || !Finite(data.ambient.radiance) || data.ambient.radiance < 0 || data.ambient.color_linear == null || data.ambient.color_linear.Length != 3 || data.ambient.color_linear.Any(x => !Finite(x) || x < 0))
                throw new InvalidDataException("Invalid star ambient.");
            if (data.files == null || data.files.sky_beauty != "sky_beauty.exr" || data.files.ibl_sunmasked != "ibl_sunmasked.exr" || data.files.width != 2*data.files.height || data.files.height < 1)
                throw new InvalidDataException("Invalid kit file declaration.");
            foreach (var file in new[] { data.files.sky_beauty, data.files.ibl_sunmasked })
                if (!File.Exists(Path.Combine(folder, file))) throw new FileNotFoundException(file);
            return data;
        }

        static OddwaveSkyForgeRig FindRig(Scene scene)
        {
            var rigs = scene.GetRootGameObjects().Select(x => x.GetComponent<OddwaveSkyForgeRig>()).Where(x => x != null).ToArray();
            if (rigs.Length > 1) throw new InvalidOperationException("Multiple Sky Forge rigs; remove duplicates explicitly.");
            return rigs.FirstOrDefault();
        }
        public static bool RemoveKit()
        {
            var scene = SceneManager.GetActiveScene();
            var rig = FindRig(scene);
            if (rig == null) return false;
            rig.Restore();
            UnityEngine.Object.DestroyImmediate(rig.gameObject);
            EditorSceneManager.MarkSceneDirty(scene);
            return true;
        }

        public static OddwaveSkyForgeRig ImportKit(string folder, bool physical = false)
        {
            if (!(GraphicsSettings.currentRenderPipeline is UniversalRenderPipelineAsset))
                throw new InvalidOperationException("Open a Unity 6 URP 17 scene before importing.");
            var data = ReadKit(folder);
            var scene = SceneManager.GetActiveScene();
            var old = FindRig(scene);
            if (scene.GetRootGameObjects().Any(x => x.name == RigName && x.GetComponent<OddwaveSkyForgeRig>() == null))
                throw new InvalidOperationException("A user object occupies the rig name.");
            // Content-addressed copies: never change the user's EXR importer settings.
            string digest;
            using (var sha = SHA256.Create())
            using (var memory = new MemoryStream())
            {
                foreach (var name in new[] { "lighting.json", "sky_beauty.exr", "ibl_sunmasked.exr" })
                { var bytes = File.ReadAllBytes(Path.Combine(folder, name)); memory.Write(bytes, 0, bytes.Length); }
                digest = BitConverter.ToString(sha.ComputeHash(memory.ToArray())).Replace("-", "").Substring(0, 20);
            }
            var target = "Assets/OddwaveSkyForgeGenerated/" + digest;
            Directory.CreateDirectory(target);
            var beauty = ImportTexture(folder, target, "sky_beauty.exr", data.files);
            var ibl = ImportTexture(folder, target, "ibl_sunmasked.exr", data.files);
            var skyPath = target + "/BeautySky.mat";
            var sky = AssetDatabase.LoadAssetAtPath<Material>(skyPath);
            if (sky == null)
            {
                var shader = Shader.Find("Skybox/Panoramic");
                if (shader == null) throw new InvalidOperationException("Skybox/Panoramic shader unavailable.");
                sky = new Material(shader); sky.SetTexture("_MainTex", beauty);
                sky.SetFloat("_Exposure", 1); sky.SetColor("_Tint", Color.gray);
                AssetDatabase.CreateAsset(sky, skyPath);
            }
            // Kit: u = atan2(x, -z)/(2*pi), with no +0.5; Direction flips Z for Unity.
            // Panoramic: u = 0.5 - atan2(local.z, local.x)/(2*pi). Its vertex rotation
            // makes this u = 0.25 + atan2(world.x, world.z)/(2*pi) + rotation/360.
            // 270 degrees cancels the quarter turn (90 put the sky half a turn away).
            // Update cached materials too, so reimport repairs kits made before this fix.
            sky.SetFloat("_Rotation", 270);
            EditorUtility.SetDirty(sky);
            var cubePath = target + "/SunmaskedGGX.asset";
            var cube = AssetDatabase.LoadAssetAtPath<Cubemap>(cubePath);
            if (cube == null) { cube = BuildCubemap(ibl); AssetDatabase.CreateAsset(cube, cubePath); }
            AssetDatabase.SaveAssets();
            // All fallible I/O and convolution completed. Commit only our subtree.
            if (old != null) RemoveKit();
            var root = new GameObject(RigName);
            var rig = root.AddComponent<OddwaveSkyForgeRig>();
            rig.previousSky = RenderSettings.skybox;
            rig.previousReflection = RenderSettings.customReflectionTexture;
            rig.previousReflectionMode = RenderSettings.defaultReflectionMode;
            rig.previousReflectionIntensity = RenderSettings.reflectionIntensity;
            rig.previousAmbientMode = RenderSettings.ambientMode;
            rig.previousAmbientSky = RenderSettings.ambientSkyColor;
            rig.previousAmbientEquator = RenderSettings.ambientEquatorColor;
            rig.previousAmbientGround = RenderSettings.ambientGroundColor;
            rig.previousAmbientIntensity = RenderSettings.ambientIntensity;
            rig.previousProbe = RenderSettings.ambientProbe;
            rig.previousSun = RenderSettings.sun != null && RenderSettings.sun.gameObject.scene == scene ? RenderSettings.sun : null;
            rig.appliedSky = sky; rig.appliedReflection = cube;
            rig.fillBoost = ResolveFill(data, physical); rig.recipeHash = data.recipe_hash;
            var sh = new SphericalHarmonicsL2();
            sh.AddAmbientLight(LinearColor(data.ambient.color_linear) * data.ambient.radiance);
            foreach (var entry in data.lights)
            {
                bool fill = entry.id == "planet_shine_fill";
                var go = new GameObject(fill ? "Planet-Shine Fill (diffuse SH)" : "Key Sun");
                go.transform.SetParent(root.transform, false);
                var direction = Direction(entry.direction_to_light);
                var up = Mathf.Abs(direction.y) > .999f ? Vector3.right : Vector3.up;
                go.transform.rotation = Quaternion.LookRotation(-direction, up);
                float energy = entry.irradiance / Mathf.PI * (fill ? rig.fillBoost : (entry.occluded_by_planet ? 0 : 1));
                if (fill)
                    sh.AddDirectionalLight(direction, LinearColor(entry.color_linear), energy);
                else
                {
                    var light = go.AddComponent<Light>(); light.type = LightType.Directional;
                    light.color = LinearColor(entry.color_linear).gamma; light.intensity = energy;
                    light.shadows = LightShadows.Soft; rig.keySun = light;
                }
            }
            var probeObject = new GameObject("Sun-masked IBL"); probeObject.transform.SetParent(root.transform, false);
            var probe = probeObject.AddComponent<ReflectionProbe>();
            probe.mode = ReflectionProbeMode.Custom; probe.customBakedTexture = cube;
            probe.size = Vector3.one * 10000; probe.boxProjection = false; probe.importance = 0;
            rig.appliedProbe = sh; rig.armed = true; rig.Apply();
            EditorSceneManager.MarkSceneDirty(scene);
            return rig;
        }

        static Texture2D ImportTexture(string source, string target, string name, Files dimensions)
        {
            var asset = target + "/" + name;
            if (!File.Exists(asset)) File.Copy(Path.Combine(source, name), asset);
            AssetDatabase.ImportAsset(asset, ImportAssetOptions.ForceSynchronousImport);
            var importer = (TextureImporter)AssetImporter.GetAtPath(asset);
            importer.textureType = TextureImporterType.Default; importer.sRGBTexture = false;
            importer.isReadable = true; importer.mipmapEnabled = true;
            importer.textureCompression = TextureImporterCompression.Uncompressed;
            importer.maxTextureSize = 16384; importer.wrapModeU = TextureWrapMode.Repeat; importer.wrapModeV = TextureWrapMode.Clamp;
            importer.SaveAndReimport();
            var texture = AssetDatabase.LoadAssetAtPath<Texture2D>(asset);
            if (texture.width != dimensions.width || texture.height != dimensions.height) throw new InvalidDataException("EXR dimensions mismatch.");
            return texture;
        }

        static Vector3 FaceDirection(int face, float x, float y)
        {
            switch (face)
            {
                case 0: return new Vector3(1,-y,-x).normalized;
                case 1: return new Vector3(-1,-y,x).normalized;
                case 2: return new Vector3(x,1,y).normalized;
                case 3: return new Vector3(x,-1,-y).normalized;
                case 4: return new Vector3(x,-y,1).normalized;
                default: return new Vector3(-x,-y,-1).normalized;
            }
        }
        static Color Sample(Texture2D source, Vector3 d)
        {
            float u = Mathf.Repeat(Mathf.Atan2(d.x, d.z)/(2*Mathf.PI), 1);
            return source.GetPixelBilinear(u, 1-Mathf.Acos(Mathf.Clamp(d.y,-1,1))/Mathf.PI);
        }
        static Cubemap BuildCubemap(Texture2D source)
        {
            const int size = 128, samples = 64;
            var cube = new Cubemap(size, TextureFormat.RGBAHalf, true);
            for (int mip=0; mip<cube.mipmapCount; ++mip)
            {
                int n = Mathf.Max(1, size>>mip);
                // URP perceptual roughness -> mip: r*(1.7-.7*r).
                float level = (float)mip/(cube.mipmapCount-1);
                float roughness = (1.7f-Mathf.Sqrt(2.89f-2.8f*level))/1.4f;
                float a = Mathf.Max(.001f, roughness*roughness);
                for (int face=0; face<6; ++face)
                {
                    var pixels = new Color[n*n];
                    for (int y=0;y<n;++y) for (int x=0;x<n;++x)
                    {
                        var normal = FaceDirection(face, 2*(x+.5f)/n-1, 1-2*(y+.5f)/n);
                        if (mip==0) { pixels[y*n+x] = Sample(source, normal); continue; }
                        var tangent = Vector3.Cross(Mathf.Abs(normal.y)<.99f?Vector3.up:Vector3.right, normal).normalized;
                        var bitangent = Vector3.Cross(normal, tangent);
                        Color sum = Color.clear; float weight=0;
                        for (int i=0;i<samples;++i)
                        {
                            float xi=(i+.5f)/samples, phi=2*Mathf.PI*Mathf.Repeat(i*.61803398875f,1);
                            float ct=Mathf.Sqrt((1-xi)/(1+(a*a-1)*xi)), st=Mathf.Sqrt(1-ct*ct);
                            var half=tangent*(Mathf.Cos(phi)*st)+bitangent*(Mathf.Sin(phi)*st)+normal*ct;
                            var ray=(2*Vector3.Dot(normal,half)*half-normal).normalized;
                            float w=Mathf.Max(0,Vector3.Dot(normal,ray));
                            sum += Sample(source,ray)*w; weight += w;
                        }
                        pixels[y*n+x]=sum/Mathf.Max(weight,.00001f);
                    }
                    cube.SetPixels(pixels,(CubemapFace)face,mip);
                }
            }
            cube.Apply(false,false); return cube;
        }
    }
}
