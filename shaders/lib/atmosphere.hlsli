// Local plane-parallel single-scattering atmosphere (Rayleigh + Mie).
// Reusable in any HLSL renderer. All distances in meters and scattering
// coefficients in 1/m so the model matches scene units directly.
// Approximation: height is measured from the ground plane y=0; Earth
// curvature is replaced by a clamped sun elevation (minSunY). This is well
// suited to low-altitude scenes with view distances up to tens of km.
#ifndef SHADERLAB_ATMOSPHERE_HLSLI
#define SHADERLAB_ATMOSPHERE_HLSLI
#ifndef SL_PI
#define SL_PI 3.14159265359
#endif

struct SlAtmosphere {
  float rayleighScaleHeight; // m, Earth ~8000
  float mieScaleHeight;      // m, Earth ~1200
  float3 rayleighScattering; // 1/m at ground, Earth ~(5.8e-6, 13.5e-6, 33.1e-6)
  float mieScattering;       // 1/m
  float mieExtinction;       // 1/m (scattering + absorption)
  float mieAnisotropy;       // -1..1, ~0.76 for aerosol
  float sunIntensity;        // solar irradiance scale used for sky and direct light
  float sunMinElevation;     // clamp for optical depth near the horizon
  int steps;                 // sky integration steps (e.g. 12..24)
  // Ozone Chappuis-band absorption, modelled as a triangular layer centred at
  // ozoneCenter with half width ozoneHalfWidth. Set to 0 to disable.
  float3 ozoneAbsorption;    // 1/m at the tent peak
  float ozoneCenter;         // m, Earth ~25000
  float ozoneHalfWidth;      // m, Earth ~15000
  // Cheap isotropic multiple-scattering weight: adds an angle-averaged
  // scattering term so the horizon and twilight do not go dark. 0 disables.
  float multiScatter;
};

SlAtmosphere slDefaultAtmosphere() {
  SlAtmosphere a;
  a.rayleighScaleHeight = 8000.0;
  a.mieScaleHeight = 1200.0;
  a.rayleighScattering = float3(5.8e-6, 13.5e-6, 33.1e-6);
  a.mieScattering = 4.0e-6;
  a.mieExtinction = 4.4e-6;
  a.mieAnisotropy = 0.76;
  a.sunIntensity = 1.0;
  a.sunMinElevation = 0.015; // about 0.86 deg, stands in for curvature near the horizon
  a.steps = 16;
  a.ozoneAbsorption = float3(0.9e-6, 2.6e-6, 0.12e-6);
  a.ozoneCenter = 25000.0;
  a.ozoneHalfWidth = 15000.0;
  a.multiScatter = 0.35;
  return a;
}

float slPhaseRayleigh(float cosTheta) {
  return (3.0 / (16.0 * SL_PI)) * (1.0 + cosTheta * cosTheta);
}

// Normalized Henyey-Greenstein phase function (integral over sphere = 1).
float slPhaseHG(float cosTheta, float g) {
  float g2 = g * g;
  float denom = max(1.0 + g2 - 2.0 * g * cosTheta, 1e-5);
  return (1.0 - g2) / (4.0 * SL_PI * denom * sqrt(denom));
}

// Analytic optical depth from height `height` to the top of a plane-parallel
// exponential atmosphere along direction `dir`. Sun rays use the same helper;
// clamping dir.y keeps sunset optical depth finite.
// Triangular ozone density profile (0 outside the layer, 1 at ozoneCenter).
float slAtmosphereOzoneDensity(SlAtmosphere a, float height) {
  float hw = max(a.ozoneHalfWidth, 1.0);
  return max(0.0, 1.0 - abs(height - a.ozoneCenter) / hw);
}

// Vertical column of the ozone tent above `height` (m).
float slAtmosphereOzoneColumn(SlAtmosphere a, float height) {
  float hw = max(a.ozoneHalfWidth, 1.0);
  float top = a.ozoneCenter + hw;
  if (height <= a.ozoneCenter - hw) return hw;
  if (height >= top) return 0.0;
  float d = top - height;
  return d * d / (2.0 * hw);
}

float3 slAtmosphereOpticalDepthToTop(SlAtmosphere a, float height, float3 dir) {
  height = max(height, 0.0);
  float s = max(dir.y, a.sunMinElevation);
  float dR = exp(-height / max(a.rayleighScaleHeight, 1.0)) * a.rayleighScaleHeight / s;
  float dM = exp(-height / max(a.mieScaleHeight, 1.0)) * a.mieScaleHeight / s;
  float dO = slAtmosphereOzoneColumn(a, height) / s;
  return a.rayleighScattering * dR + (a.mieExtinction * dM).xxx + a.ozoneAbsorption * dO;
}

float3 slAtmosphereSunTransmittance(SlAtmosphere a, float3 p, float3 sunDir) {
  return exp(-slAtmosphereOpticalDepthToTop(a, max(p.y, 0.0), sunDir));
}

// Sky radiance for a ray escaping upward. `sunDir` points from the scene
// toward the sun. Returns only in-scattered sky light (no sun disk).
float3 slAtmosphereSky(SlAtmosphere a, float3 ro, float3 rd, float3 sunDir) {
  int steps = clamp(a.steps, 4, 64);
  float h0 = max(ro.y, 0.0);
  float hTop = 9.0 * max(a.rayleighScaleHeight, a.mieScaleHeight);
  float tMax;
  if (rd.y > 1e-4) tMax = max((hTop - h0) / rd.y, 1.0);
  else tMax = 60000.0;
  tMax = min(tMax, 90000.0);
  float ds = tMax / float(steps);
  float c = dot(normalize(rd), sunDir);
  float pR = slPhaseRayleigh(c);
  float pM = slPhaseHG(c, a.mieAnisotropy);
  float3 sum = 0;
  float3 tauView = 0;
  for (int i = 0; i < steps; ++i) {
    float t = (float(i) + 0.5) * ds;
    float3 p = ro + rd * t;
    float h = max(p.y, 0.0);
    float dR = exp(-h / max(a.rayleighScaleHeight, 1.0));
    float dM = exp(-h / max(a.mieScaleHeight, 1.0));
    float dO = slAtmosphereOzoneDensity(a, h);
    float3 ext = a.rayleighScattering * dR + (a.mieExtinction * dM).xxx + a.ozoneAbsorption * dO;
    float3 Tview = exp(-tauView - ext * (ds * 0.5));
    float3 Tsun = slAtmosphereSunTransmittance(a, p, sunDir);
    float3 scat = (pR * a.rayleighScattering * dR + pM * a.mieScattering * dM) * Tsun;
    // Isotropic multiple-scattering approximation: broad, angle-averaged
    // re-scattering of sunlight that lifts the horizon and twilight.
    if (a.multiScatter > 0.0) {
      float3 sigS = a.rayleighScattering * dR + (a.mieScattering * dM).xxx;
      scat += sigS * (a.multiScatter / (4.0 * SL_PI)) * Tsun;
    }
    sum += scat * Tview * ds;
    tauView += ext * ds;
  }
  return sum * a.sunIntensity;
}

// Aerial perspective along a view ray of finite length (e.g. to a surface).
// outTransmittance receives exp(-optical depth) to apply to the surface color.
float3 slAtmosphereAerial(SlAtmosphere a, float3 ro, float3 rd, float3 sunDir, float tHit,
                          out float3 outTransmittance) {
  int steps = clamp(a.steps / 2, 3, 32);
  float tEnd = max(tHit, 1e-3);
  float ds = tEnd / float(steps);
  float c = dot(normalize(rd), sunDir);
  float pR = slPhaseRayleigh(c);
  float pM = slPhaseHG(c, a.mieAnisotropy);
  float3 sum = 0;
  float3 tauView = 0;
  for (int i = 0; i < steps; ++i) {
    float t = (float(i) + 0.5) * ds;
    float3 p = ro + rd * t;
    float h = max(p.y, 0.0);
    float dR = exp(-h / max(a.rayleighScaleHeight, 1.0));
    float dM = exp(-h / max(a.mieScaleHeight, 1.0));
    float dO = slAtmosphereOzoneDensity(a, h);
    float3 ext = a.rayleighScattering * dR + (a.mieExtinction * dM).xxx + a.ozoneAbsorption * dO;
    float3 Tview = exp(-tauView - ext * (ds * 0.5));
    float3 Tsun = slAtmosphereSunTransmittance(a, p, sunDir);
    float3 scat = (pR * a.rayleighScattering * dR + pM * a.mieScattering * dM) * Tsun;
    if (a.multiScatter > 0.0) {
      float3 sigS = a.rayleighScattering * dR + (a.mieScattering * dM).xxx;
      scat += sigS * (a.multiScatter / (4.0 * SL_PI)) * Tsun;
    }
    sum += scat * Tview * ds;
    tauView += ext * ds;
  }
  outTransmittance = exp(-tauView);
  return sum * a.sunIntensity;
}

// Sun disk radiance (atmospheric transmittance * angular boost). Use a
// separate function so reflections/aerial haze do not pay for a bright disk
// unless they need it. `angularRadius` is in radians (~0.00465 for the real sun).
float3 slAtmosphereSunDisk(SlAtmosphere a, float3 ro, float3 rd, float3 sunDir,
                           float angularRadius, float radianceBoost) {
  float cosR = cos(angularRadius);
  float edge = cosR + 0.00008;
  float c = dot(normalize(rd), sunDir);
  float disc = smoothstep(cosR, edge, c);
  if (disc <= 0.0) return 0;
  float3 T = slAtmosphereSunTransmittance(a, ro, sunDir);
  return T * a.sunIntensity * radianceBoost * disc;
}

#endif

