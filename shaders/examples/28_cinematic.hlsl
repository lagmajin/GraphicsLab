// Cinematic sunset demonstration of the reusable shader library in shaders/lib:
//   physical_camera.hlsli - thin-lens DOF, physical FOV, EV100 exposure
//   atmosphere.hlsli      - Rayleigh + Mie single scattering, sun disk, aerial perspective
//   volumetrics.hlsli     - Henyey-Greenstein phase, Beer-Lambert, jittered marching
//   bloom.hlsli           - soft prefilter + Gaussian gather (single-pass demo) and multipass kernels
//   post.hlsli            - ACES filmic tone map, sRGB transfer, vignette, dither
// Controls:
//   Drag mouse : orbit camera (iTweakA)
//   W/A/S/D    : sun azimuth / elevation (iTweakB.xy)
//   Q/E        : exposure compensation (iTweakB.z)
#include "../common.hlsl"
#include "../lib/physical_camera.hlsli"
#include "../lib/atmosphere.hlsli"
#include "../lib/volumetrics.hlsli"
#include "../lib/bloom.hlsli"
#include "../lib/post.hlsli"

// ---------------- scene ----------------
static const float3 HERO_C = float3(-0.78, 0.98, -3.05);
static const float HERO_R = 0.40;
static const float3 GEM_C = float3(0.95, 0.75, -2.85);
static const float GEM_R = 0.27;

#define N_PILLARS 8
static const float3 PILLAR_C[N_PILLARS] = {
  float3(-0.40, 2.00, 4.20), float3(1.15, 2.10, 3.80), float3(-2.90, 2.15, 5.80),
  float3(2.30, 2.15, 6.40), float3(-1.20, 2.00, 8.80), float3(4.60, 2.30, 9.50),
  float3(-2.55, 1.70, 1.20), float3(-0.42, 1.90, 1.40)
};
static const float3 PILLAR_H[N_PILLARS] = {
  float3(0.30, 2.05, 0.30), float3(0.34, 2.15, 0.32), float3(0.42, 2.20, 0.40),
  float3(0.48, 2.20, 0.45), float3(0.34, 2.05, 0.35), float3(0.70, 2.35, 0.60),
  float3(0.10, 1.75, 0.10), float3(0.13, 1.95, 0.13)
};

#define AA_SAMPLES 6
#define BLOOM_TAPS 12

SlAtmosphere makeAtmosphere() {
  SlAtmosphere a = slDefaultAtmosphere();
  a.mieScattering = 3.2e-6;
  a.mieExtinction = 3.6e-6;
  a.mieAnisotropy = 0.76;
  a.sunIntensity = 70.0;
  a.steps = 14;
  return a;
}

float3 sunDirection() {
  return normalize(float3(-0.16 + iTweakB.x * 0.30, 0.10 + iTweakB.y * 0.12, 1.0));
}

SlCamera makeCamera() {
  SlCamera c;
  float3 basePos = float3(0.0, 1.15, -6.5);
  float3 pivot = float3(0.0, 1.35, -0.5);
  float yaw = iTweakA.x * 0.45;
  float pitch = iTweakA.y * 0.22;
  float3 rel = basePos - pivot;
  float cy = cos(yaw), sy = sin(yaw);
  float cp = cos(pitch), sp = sin(pitch);
  float3 rotated = float3(rel.x * cy - rel.z * sy, rel.y, rel.x * sy + rel.z * cy);
  rotated = float3(rotated.x, rotated.y * cp - rotated.z * sp + 0.0, rotated.y * sp + rotated.z * cp);
  c.position = pivot + rotated;
  c.target = float3(0.0, 1.55, 1.0);
  c.up = float3(0, 1, 0);
  c.focalLengthMm = 38.0;
  c.sensorHeightMm = 24.0;
  c.fNumber = 1.2;
  c.focusDistance = 3.54;
  c.exposureEV100 = 3.3;
  c.exposureComp = iTweakB.z * 1.6;
  c.shutterAngle = 180.0;
  return c;
}

struct Hit {
  float t;
  float3 p;
  float3 n;
  int mat; // 0 miss, 1 copper, 2 gem, 3 ground, 10+i stone pillar
};

float hitSphere(float3 ro, float3 rd, float3 ce, float r) {
  float3 oc = ro - ce;
  float b = dot(oc, rd);
  float c = dot(oc, oc) - r * r;
  float h = b * b - c;
  if (h < 0.0) return -1.0;
  float t = -b - sqrt(h);
  return t > 0.002 ? t : -1.0;
}

float hitBox(float3 ro, float3 rd, float3 c, float3 h, out float3 n) {
  float3 inv = 1.0 / rd;
  float3 t0 = (c - h - ro) * inv;
  float3 t1 = (c + h - ro) * inv;
  float3 tmin = min(t0, t1);
  float3 tmax = max(t0, t1);
  float tNear = max(max(tmin.x, tmin.y), tmin.z);
  float tFar = min(min(tmax.x, tmax.y), tmax.z);
  if (tFar < max(tNear, 0.0) || tNear <= 0.002) { n = float3(0, 1, 0); return -1.0; }
  if (tNear == tmin.x) n = float3(-sign(rd.x), 0, 0);
  else if (tNear == tmin.y) n = float3(0, -sign(rd.y), 0);
  else n = float3(0, 0, -sign(rd.z));
  return tNear;
}

float3 rippleNormal(float2 xz, float time) {
  float2 p = xz;
  float p1 = p.x * 1.9 + p.y * 1.15 + time * 0.55;
  float p2 = p.x * -1.4 + p.y * 2.35 - time * 0.35;
  float p3 = (p.x + p.y) * 4.7 + time * 0.90;
  float dx = cos(p1) * 1.045 + cos(p2) * -0.42 + cos(p3) * 0.705;
  float dz = cos(p1) * 0.6325 + cos(p2) * 0.705 + cos(p3) * 0.705;
  float strength = 0.036 / (1.0 + 0.02 * dot(p, p));
  return normalize(float3(-dx * strength, 1.0, -dz * strength));
}

Hit traceScene(float3 ro, float3 rd, bool includeGround, float time) {
  Hit h;
  h.t = 1e9; h.p = float3(0, 0, 0); h.n = float3(0, 1, 0); h.mat = 0;
  float t = hitSphere(ro, rd, HERO_C, HERO_R);
  if (t > 0.0 && t < h.t) {
    h.t = t; h.mat = 1; h.p = ro + rd * t; h.n = normalize(h.p - HERO_C);
  }
  t = hitSphere(ro, rd, GEM_C, GEM_R);
  if (t > 0.0 && t < h.t) {
    h.t = t; h.mat = 2; h.p = ro + rd * t; h.n = normalize(h.p - GEM_C);
  }
  [unroll] for (int i = 0; i < N_PILLARS; ++i) {
    float3 bn;
    t = hitBox(ro, rd, PILLAR_C[i], PILLAR_H[i], bn);
    if (t > 0.0 && t < h.t) {
      h.t = t; h.mat = 10 + i; h.p = ro + rd * t; h.n = bn;
    }
  }
  if (includeGround && rd.y < -1e-4) {
    t = (0.0 - ro.y) / rd.y;
    if (t > 0.002 && t < h.t) {
      h.t = t; h.mat = 3; h.p = ro + rd * t; h.n = rippleNormal(h.p.xz, time);
    }
  }
  return h;
}

void material(int mat, float3 p, float time, out float3 albedo, out float metal, out float rough, out float3 f0) {
  if (mat == 1) {
    albedo = float3(0.95, 0.42, 0.17);
    metal = 0.90; rough = 0.045;
  } else if (mat == 2) {
    albedo = float3(0.035, 0.33, 0.36);
    metal = 0.35; rough = 0.04;
  } else if (mat == 3) {
    albedo = float3(0.038, 0.033, 0.028); // wet dark sand
    metal = 0.0; rough = 0.055;
    float band = sin(p.x * 0.5 + p.z * 0.31 + time * 0.1) * 0.5 + 0.5;
    albedo *= 0.82 + 0.32 * band;
    rough += 0.025 * band;
  } else {
    albedo = float3(0.105, 0.098, 0.086); // weathered stone
    metal = 0.0; rough = 0.82;
    float grain = sin(p.y * 7.3 + sin(p.x * 5.1 + p.z * 4.3) * 2.0) * 0.5 + 0.5;
    float isBoxFace = (abs(p.x - round(p.x)) < 0.45) ? 1.0 : 0.0;
    albedo *= 0.72 + 0.42 * grain + 0.08 * sin(p.y * 21.0 + p.x * 3.0);
  }
  f0 = lerp(float3(0.04, 0.04, 0.04), albedo, metal);
}

float softSphereShadow(float3 ro, float3 rd, float3 ce, float r, float k) {
  float3 oc = ce - ro;
  float tca = dot(oc, rd);
  if (tca <= 0.0) return 0.0;
  float d = sqrt(max(dot(oc, oc) - tca * tca, 0.0));
  float pen = max(tca * k, 0.01);
  return 1.0 - smoothstep(r - pen, r + pen, d);
}

float sunVisibility(float3 p, float3 L, int selfMat) {
  float occ = 0.0;
  if (selfMat != 1) occ = max(occ, softSphereShadow(p, L, HERO_C, HERO_R, 0.02));
  if (selfMat != 2) occ = max(occ, softSphereShadow(p, L, GEM_C, GEM_R, 0.02));
  float vis = 1.0 - occ;
  if (vis <= 0.001) return 0.0;
  // Pillars use binary occlusion for crisp architectural shadows.
  float3 bn;
  [unroll] for (int i = 0; i < N_PILLARS; ++i) {
    float t = hitBox(p + L * 0.01, L, PILLAR_C[i], PILLAR_H[i], bn);
    if (t > 0.0) vis = 0.0;
  }
  return vis;
}

float mistVisibility(float3 p, float3 L) {
  if (sunVisibility(p, L, 0) <= 0.5) return 0.0;
  return 1.0;
}

float3 evalDirect(float3 n, float3 v, float3 albedo, float metal, float rough, float3 f0,
                  float3 L, float3 sunColor) {
  float NdotL = saturate(dot(n, L));
  float NdotV = saturate(dot(n, v));
  if (NdotL <= 0.0) return 0;
  float3 H = normalize(L + v);
  float NdotH = saturate(dot(n, H));
  float HdotV = saturate(dot(H, v));
  float a = max(rough * rough, 0.0015);
  float a2 = a * a;
  float den = NdotH * NdotH * (a2 - 1.0) + 1.0;
  float D = a2 / (SL_PI * den * den);
  float k = (rough + 1.0);
  k = k * k * 0.125;
  float G = (NdotL / (NdotL * (1.0 - k) + k)) * (NdotV / (NdotV * (1.0 - k) + k));
  float3 F = f0 + (1.0 - f0) * pow(1.0 - HdotV, 5.0);
  float3 spec = F * (D * G / (4.0 * max(NdotL * NdotV, 1e-4))) * NdotL;
  float3 diff = albedo * (1.0 - metal) * NdotL / SL_PI;
  return (diff + spec) * sunColor;
}

float3 skyOnly(SlAtmosphere a, float3 ro, float3 rd, float3 sunDir, int steps) {
  SlAtmosphere s = a; s.steps = steps;
  return slAtmosphereSky(s, ro, rd, sunDir);
}

float3 skyWithSun(SlAtmosphere a, float3 ro, float3 rd, float3 sunDir, int steps) {
  SlAtmosphere s = a; s.steps = steps;
  return slAtmosphereSky(s, ro, rd, sunDir) +
         slAtmosphereSunDisk(s, ro, rd, sunDir, 0.0052, 520.0);
}

float3 skyAmbient(SlAtmosphere a, float3 p, float3 n, float3 sunDir) {
  float3 dir = normalize(n + float3(0.0, 0.45, 0.0));
  return skyOnly(a, p + n * 0.01, dir, sunDir, 5) * 0.60 + float3(0.055, 0.085, 0.16);
}

// Non-recursive shading for reflection hits.
float3 shadeSecondary(Hit h, float3 ro, float3 rd, float3 sunDir, SlAtmosphere a, float time) {
  float3 n = h.n;
  if (h.mat == 3) n = rippleNormal(h.p.xz, time);
  float3 albedo, f0; float metal, rough;
  material(h.mat, h.p, time, albedo, metal, rough, f0);
  float3 v = -rd;
  float3 sunCol = slAtmosphereSunTransmittance(a, h.p, sunDir) * a.sunIntensity;
  float vis = sunVisibility(h.p + n * 0.005, sunDir, h.mat);
  float3 col = evalDirect(n, v, albedo, metal, rough, f0, sunDir, sunCol * vis);
  col += skyAmbient(a, h.p, n, sunDir) * albedo * (1.0 - metal);
  return col;
}

float3 shadePrimary(Hit h, float3 ro, float3 rd, float3 sunDir, SlAtmosphere a, float time) {
  float3 n = h.n;
  if (h.mat == 3) n = rippleNormal(h.p.xz, time);
  float3 albedo, f0; float metal, rough;
  material(h.mat, h.p, time, albedo, metal, rough, f0);
  float3 v = -rd;
  float3 sunCol = slAtmosphereSunTransmittance(a, h.p, sunDir) * a.sunIntensity;
  float vis = sunVisibility(h.p + n * 0.005, sunDir, h.mat);
  float3 col = evalDirect(n, v, albedo, metal, rough, f0, sunDir, sunCol * vis);
  float NdotV = saturate(dot(n, v));
  if (h.mat == 1 || h.mat == 2) {
    col += skyAmbient(a, h.p, n, sunDir) * albedo * (1.0 - metal) * 0.8;
    float3 F = f0 + (max(float3(1.0 - rough, 1.0 - rough, 1.0 - rough), f0) - f0) * pow(1.0 - NdotV, 5.0);
    float3 R = reflect(rd, n);
    Hit rh = traceScene(h.p + n * 0.005, R, true, time);
    float3 refl;
    if (rh.mat != 0) refl = shadeSecondary(rh, h.p, R, sunDir, a, time);
    else refl = skyWithSun(a, h.p, R, sunDir, 7);
    col += F * refl;
  } else if (h.mat == 3) {
    // Wet salt flat: Fresnel reflection of sky and pillars through ripples.
    float3 F = f0 + (max(float3(1.0 - rough, 1.0 - rough, 1.0 - rough), f0) - f0) * pow(1.0 - NdotV, 5.0);
    float3 R = reflect(rd, n);
    Hit rh = traceScene(h.p + n * 0.005, R, false, time);
    float3 refl;
    if (rh.mat != 0) refl = shadeSecondary(rh, h.p, R, sunDir, a, time);
    else refl = skyWithSun(a, h.p, R, sunDir, 6);
    float shadowAO = lerp(0.45, 1.0, vis);
    col += F * refl * shadowAO;
    col += skyAmbient(a, h.p, n, sunDir) * albedo * 0.35;
  } else {
    // Stone: cool sky fill, contact darkening near the ground.
    float3 amb = skyAmbient(a, h.p, n, sunDir);
    float ao = 0.32 + 0.68 * smoothstep(0.0, 1.4, h.p.y);
    col += amb * albedo * ao;
  }
  return col;
}

// Local low-lying mist: analytic exponential density, quadratic sample spacing
// concentrates steps near the camera where the shafts are detailed.
float3 integrateMist(SlAtmosphere a, float3 ro, float3 rd, float3 sunDir, float tMax,
                     float jitter, out float transmittance) {
  const int N = 26;
  float tEnd = clamp(tMax, 0.05, 95.0);
  float cosT = dot(rd, sunDir);
  float phase = lerp(slPhaseHG(cosT, 0.58), slPhaseRayleigh(cosT), 0.18);
  float3 sum = 0;
  float tau = 0;
  [loop] for (int i = 0; i < N; ++i) {
    float u0 = (float(i) + jitter) / float(N);
    float u1 = (float(i) + 1.0 + jitter) / float(N);
    float t0 = tEnd * u0 * u0;
    float t1 = tEnd * u1 * u1;
    float tm = 0.5 * (t0 + t1);
    float ds = max(t1 - t0, 1e-4);
    float3 p = ro + rd * tm;
    float h = max(p.y, 0.0);
    float d = exp(-h / 2.4);
    float sigS = 0.018 * d;
    float sigT = sigS * 1.35;
    float3 Tview = exp(-tau - sigT * 0.5 * ds);
    float vis = mistVisibility(p, sunDir);
    float3 Tsun = slAtmosphereSunTransmittance(a, p, sunDir);
    float3 scatter = (Tsun * a.sunIntensity) * (phase * vis) + float3(0.16, 0.21, 0.32) * 0.05;
    sum += Tview * scatter * sigS * ds;
    tau += sigT * ds;
  }
  transmittance = exp(-tau);
  return sum;
}

// Cheap bright source for the single-pass bloom gather.
float3 bloomSource(float3 ro, float3 rd, float3 sunDir, SlAtmosphere a, float time) {
  Hit h = traceScene(ro, rd, true, time);
  if (h.mat == 0) {
    float3 Tsun = slAtmosphereSunTransmittance(a, ro, sunDir);
    float3 sunCol = Tsun * a.sunIntensity;
    float c = dot(rd, sunDir);
    float disc = smoothstep(cos(0.006), cos(0.006) + 0.0001, c);
    float halo = pow(saturate(c), 140.0);
    return sunCol * (disc * 520.0 + halo * 2.8);
  }
  float3 n = h.n;
  if (h.mat == 3) n = rippleNormal(h.p.xz, time);
  float3 albedo, f0; float metal, rough;
  material(h.mat, h.p, time, albedo, metal, rough, f0);
  float3 sunCol = slAtmosphereSunTransmittance(a, h.p, sunDir) * a.sunIntensity;
  float vis = sunVisibility(h.p + n * 0.005, sunDir, h.mat);
  // Only direct light matters for bright-pass energy.
  return evalDirect(n, -rd, albedo, metal, rough, f0, sunDir, sunCol * vis);
}

float3 bloomGather(const SlCamera cam, float3 sunDir, SlAtmosphere a, float2 pixel, float2 res, float time) {
  float3 acc = 0;
  float wsum = 0;
  [loop] for (int i = 0; i < BLOOM_TAPS; ++i) {
    float u = (float(i) + 0.5) / float(BLOOM_TAPS);
    float ang = float(i) * 2.39996323 + 0.7;
    float radius = 42.0 * sqrt(u);
    float2 off = float2(cos(ang), sin(ang)) * radius;
    float w = slBloomGaussianWeight(off, 17.0) + 0.18 * slBloomGaussianWeight(off, 40.0);
    float3 dir = slCameraRay(cam, pixel + off, res);
    float3 src = bloomSource(cam.position, dir, sunDir, a, time);
    acc += slBloomPrefilter(src, 1.1, 0.6) * w;
    wsum += w;
  }
  return acc / max(wsum, 1e-4);
}

float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  float time = iTime.x;
  SlCamera cam = makeCamera();
  SlAtmosphere atmo = makeAtmosphere();
  float3 sunDir = sunDirection();

  // 2x2-style R2 sample sequence: spatial AA + uniform thin-lens disk.
  float3 hdr = 0;
  [loop] for (int s = 0; s < AA_SAMPLES; ++s) {
    float2 seq = frac(float2(0.5, 0.5) + float(s) * float2(0.754877666, 0.569840291));
    float2 lensU = frac(float2(0.5, 0.5) + float(s) * float2(0.438579, 0.221311) + 0.37);
    float2 aa = (frac(float2(0.5, 0.5) + float(s) * float2(0.618033989, 0.381966011) + 0.61) - 0.5);
    float2 pixel = pos.xy + aa;
    float3 ro, rd;
    slThinLensRay(cam, pixel, iResolution.xy, lensU, ro, rd);

    Hit h = traceScene(ro, rd, true, time);
    float3 surface;
    float tHit;
    if (h.mat == 0) {
      surface = skyWithSun(atmo, ro, rd, sunDir, atmo.steps);
      tHit = 95.0;
    } else {
      surface = shadePrimary(h, ro, rd, sunDir, atmo, time);
      tHit = h.t;
      if (h.mat == 3 && h.t > 20.0) {
        SlAtmosphere aerialA = atmo; aerialA.steps = 16;
        float3 T;
        float3 inscatter = slAtmosphereAerial(aerialA, ro, rd, sunDir, h.t, T);
        surface = surface * T + inscatter;
      }
    }
    float mistT;
    float mist = 0;
    float jitter = slRaymarchJitter(pixel, 0.0);
    float3 mistSum = integrateMist(atmo, ro, rd, sunDir, tHit, jitter, mistT);
    float3 radiance = surface * mistT + mistSum;
    hdr += radiance;
  }
  hdr /= float(AA_SAMPLES);

  float3 bloom = bloomGather(cam, sunDir, atmo, pos.xy, iResolution.xy, time);
  hdr = slBloomComposite(hdr, bloom, 0.14);
  hdr = slWhiteBalance(hdr, float3(0.93, 1.0, 1.12));

  float exposure = slExposureScale(cam.exposureEV100, cam.exposureComp);
  float3 ldr = slExposeAndToneMap(hdr, exposure);
  float3 srgb = slLinearToSRGB(ldr);
  float2 ndc = (pos.xy / iResolution.xy) * 2.0 - 1.0;
  srgb *= slVignette(ndc, 0.16);
  srgb = slDitherOutput(srgb, pos.xy);
  return float4(srgb, 1.0);
}
