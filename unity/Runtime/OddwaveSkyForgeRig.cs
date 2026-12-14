using UnityEngine;
using UnityEngine.Rendering;

namespace Oddwave.SkyForge
{
    [ExecuteAlways, DisallowMultipleComponent]
    public sealed class OddwaveSkyForgeRig : MonoBehaviour, ISerializationCallbackReceiver
    {
        public Material previousSky, appliedSky;
        public Texture previousReflection;
        public DefaultReflectionMode previousReflectionMode;
        public AmbientMode previousAmbientMode;
        public Color previousAmbientSky, previousAmbientEquator, previousAmbientGround;
        public float previousAmbientIntensity, previousReflectionIntensity;
        public Light previousSun;
        public SphericalHarmonicsL2 previousProbe, appliedProbe;
        public Cubemap appliedReflection;
        public Light keySun;
        public bool armed;
        public float fillBoost;
        public string recipeHash;
        [SerializeField] float[] savedCoefficients = new float[27];
        [SerializeField] float[] appliedCoefficients = new float[27];

        public void OnBeforeSerialize()
        {
            for (int c=0;c<3;c++) for (int i=0;i<9;i++)
            { savedCoefficients[c*9+i]=previousProbe[c,i]; appliedCoefficients[c*9+i]=appliedProbe[c,i]; }
        }
        public void OnAfterDeserialize()
        {
            if (savedCoefficients == null || appliedCoefficients == null || savedCoefficients.Length != 27 || appliedCoefficients.Length != 27) return;
            for (int c=0;c<3;c++) for (int i=0;i<9;i++)
            { previousProbe[c,i]=savedCoefficients[c*9+i]; appliedProbe[c,i]=appliedCoefficients[c*9+i]; }
        }

        public void Apply()
        {
            RenderSettings.skybox = appliedSky;
            RenderSettings.defaultReflectionMode = DefaultReflectionMode.Custom;
            RenderSettings.customReflectionTexture = appliedReflection;
            RenderSettings.reflectionIntensity = 1;
            // Stock URP has no per-light specular switch. SH supplies ONLY diffuse
            // planet shine; the sun-masked cubemap supplies specular independently.
            RenderSettings.ambientMode = AmbientMode.Custom;
            RenderSettings.ambientIntensity = 1;
            RenderSettings.ambientProbe = appliedProbe;
            RenderSettings.sun = keySun;
        }

        public void Restore()
        {
            if (!armed) return;
            armed = false;
            if (RenderSettings.skybox == appliedSky) RenderSettings.skybox = previousSky;
            if (RenderSettings.customReflectionTexture == appliedReflection)
            {
                RenderSettings.customReflectionTexture = previousReflection;
                RenderSettings.defaultReflectionMode = previousReflectionMode;
                RenderSettings.reflectionIntensity = previousReflectionIntensity;
            }
            if (RenderSettings.ambientMode == AmbientMode.Custom && RenderSettings.ambientProbe.Equals(appliedProbe))
            {
                RenderSettings.ambientMode = previousAmbientMode;
                RenderSettings.ambientSkyColor = previousAmbientSky;
                RenderSettings.ambientEquatorColor = previousAmbientEquator;
                RenderSettings.ambientGroundColor = previousAmbientGround;
                RenderSettings.ambientIntensity = previousAmbientIntensity;
                RenderSettings.ambientProbe = previousProbe;
            }
            if (RenderSettings.sun == keySun) RenderSettings.sun = previousSun;
        }
        void OnEnable() { if (armed) Apply(); }
        void OnDestroy() { Restore(); }
    }
}
