// Studio raytracing scene: polished copper sphere + emerald sphere on a glossy slate floor.
// Edit this file only - DX12/Vulkan both auto-reload on save.
//   Drag mouse  : orbit camera (iTweakA)
//   W/A/S/D     : move key light (iTweakB.xy)
//   Q/E         : hero roughness (iTweakB.z)
#include "../common.hlsl"

// ---------------- scene data ----------------
static const float3 HERO_C = float3(0.0, 0.0, 0.0);
static const float HERO_R = 1.0;
static const float3 GEM_C = float3(1.72, -0.56, 0.50);
static const float GEM_R = 0.44;
static const float FLOOR_Y = -1.0;

static const float3 SUN_COLOR = float3(1.0, 0.78, 0.52) * 6.5;

struct Hit {
  float t;
  float3 p;
  float3 n;
  int mat; // 0 miss, 1 hero, 2 gem, 3 floor
};

float3 envColor(float3 d, float rough, float3 L) {
  d = normalize(d);
  float rr = saturate(rough);
  float up = d.y;
  // Deep blue studio zenith and warm twilight horizon.
  float3 zenith = float3(0.014, 0.028, 0.075);
  float3 horizon = float3(0.22, 0.22, 0.27);
  float3 ground = float3(0.012, 0.013, 0.018);
  float3 sky = lerp(horizon, zenith, pow(saturate(up), 0.50));
  float3 col = lerp(ground, sky, smoothstep(-0.16, 0.10, up));

  // Warm afterglow low on the right horizon.
  float lowGlow = exp(-pow(max(up, 0.0) * 5.0, 2.0)) * pow(saturate(0.5 + 0.5 * d.x), 2.0);
  col += float3(0.5, 0.24, 0.11) * lowGlow * lerp(0.65, 0.20, rr);

  // Cool overhead softbox.
  float top = saturate(up);
  col += float3(0.34, 0.44, 0.62) * pow(top, 5.0) * lerp(1.0, 0.35, rr) * 0.75;

  // Warm sun glow, halo and disk (blurred by roughness for glossy reflections).
  float sd = saturate(dot(d, L));
  col += float3(1.0, 0.48, 0.20) * pow(sd, lerp(24.0, 2.0, rr)) * lerp(0.55, 0.18, rr);
  float lobe = pow(sd, lerp(1800.0, 6.0, rr));
  col += SUN_COLOR * lobe * lerp(0.65, 0.10, rr);

  // Soft vertical strip light behind the subject for rim reflections.
  float strip = smoothstep(0.55, 0.15, abs(d.x + 0.55)) * smoothstep(0.05, 0.45, up)
              * smoothstep(0.95, 0.35, up);
  col += float3(0.20, 0.28, 0.42) * strip * lerp(0.7, 0.25, rr);
  return col;
}

float hitSphereT(float3 ro, float3 rd, float3 ce, float r) {
  float3 oc = ro - ce;
  float b = dot(oc, rd);
  float c = dot(oc, oc) - r * r;
  float h = b * b - c;
  if (h < 0.0) return -1.0;
  float t = -b - sqrt(h);
  return t > 0.002 ? t : -1.0;
}

float hitPlaneT(float3 ro, float3 rd) {
  if (abs(rd.y) < 1e-5) return -1.0;
  float t = (FLOOR_Y - ro.y) / rd.y;
  if (t <= 0.002) return -1.0;
  // Do not let the floor cover everything above the horizon.
  return t;
}

Hit traceScene(float3 ro, float3 rd, bool includeFloor) {
  Hit h;
  h.t = 1e9; h.p = float3(0, 0, 0); h.n = float3(0, 1, 0); h.mat = 0;
  float t = hitSphereT(ro, rd, HERO_C, HERO_R);
  if (t > 0.0 && t < h.t) {
    h.t = t; h.mat = 1; h.p = ro + rd * t; h.n = normalize(h.p - HERO_C);
  }
  t = hitSphereT(ro, rd, GEM_C, GEM_R);
  if (t > 0.0 && t < h.t) {
    h.t = t; h.mat = 2; h.p = ro + rd * t; h.n = normalize(h.p - GEM_C);
  }
  if (includeFloor) {
    t = hitPlaneT(ro, rd);
    if (t > 0.0 && t < h.t) {
      h.t = t; h.mat = 3; h.p = ro + rd * t; h.n = float3(0, 1, 0);
    }
  }
  return h;
}

// Soft shadow from an emitter with angular radius k: the occluder is a sphere,
// so the penumbra width grows linearly with distance along the light ray.
float softSphereOcclusion(float3 ro, float3 rd, float3 ce, float r, float k) {
  float3 oc = ce - ro;
  float tca = dot(oc, rd);
  if (tca <= 0.0) return 0.0;
  float d2 = dot(oc, oc) - tca * tca;
  float d = sqrt(max(d2, 0.0));
  float pen = max(tca * k, 0.004);
  return 1.0 - smoothstep(r - pen, r + pen, d);
}

float softShadow(float3 p, float3 L, int selfMat) {
  float occ = 0.0;
  if (selfMat != 1) occ = max(occ, softSphereOcclusion(p, L, HERO_C, HERO_R, 0.055));
  if (selfMat != 2) occ = max(occ, softSphereOcclusion(p, L, GEM_C, GEM_R, 0.055));
  return saturate(1.0 - occ);
}

float contactAO(float3 p, float3 n, float3 ce, float r) {
  float3 d = ce - p;
  float l = length(d);
  float close = saturate(1.0 - (l - r) / (r * 1.7));
  float facing = saturate(dot(n, d / max(l, 1e-4)));
  return close * close * (0.35 + 0.65 * facing);
}

void surfaceParams(int mat, float roughTweak, out float3 albedo, out float metal, out float rough, out float3 f0) {
  if (mat == 1) {
    albedo = float3(0.95, 0.42, 0.17); // warm polished copper
    metal = 0.88;
    rough = clamp(0.06 + roughTweak, 0.03, 0.95);
  } else if (mat == 2) {
    albedo = float3(0.03, 0.31, 0.36); // deep emerald glass-ceramic
    metal = 0.35;
    rough = 0.055;
  } else {
    albedo = float3(0.022, 0.026, 0.032); // dark mirror-like slate
    metal = 0.0;
    rough = 0.045;
  }
  f0 = lerp(float3(0.04, 0.04, 0.04), albedo, metal);
  if (mat == 3) f0 = float3(0.085, 0.092, 0.104);
}

float3 directLight(float3 n, float3 v, float3 albedo, float metal, float rough, float3 f0, float3 L, float shadow) {
  float NdotL = saturate(dot(n, L));
  float NdotV = saturate(dot(n, v));
  if (NdotL <= 0.0) return float3(0, 0, 0);
  float3 H = normalize(L + v);
  float NdotH = saturate(dot(n, H));
  float HdotV = saturate(dot(H, v));
  float a = max(rough * rough, 0.0025);
  float a2 = a * a;
  float denom = NdotH * NdotH * (a2 - 1.0) + 1.0;
  float D = a2 / (3.14159265 * denom * denom);
  float k = (rough + 1.0);
  k = k * k * 0.125;
  float G = (NdotL / (NdotL * (1.0 - k) + k)) * (NdotV / (NdotV * (1.0 - k) + k));
  float3 F = f0 + (1.0 - f0) * pow(1.0 - HdotV, 5.0);
  float3 spec = F * (D * G / (4.0 * max(NdotL * NdotV, 1e-4))) * NdotL;
  float3 diff = albedo * (1.0 - metal) * NdotL * 0.31830989;
  return (diff + spec) * SUN_COLOR * shadow;
}

// Cheap non-recursive shading used by secondary reflection rays.
float3 shadeSimple(Hit h, float3 v, float3 L, float roughTweak, float3 lightGlow) {
  float3 albedo, f0; float metal, rough;
  surfaceParams(h.mat, roughTweak, albedo, metal, rough, f0);
  float NdotV = saturate(dot(h.n, v));
  float3 F = f0 + (max(float3(1.0 - rough, 1.0 - rough, 1.0 - rough), f0) - f0) * pow(1.0 - NdotV, 5.0);
  float sh = softShadow(h.p + h.n * 0.005, L, h.mat);
  float3 direct = directLight(h.n, v, albedo, metal, rough, f0, L, sh);
  float3 amb = envColor(h.n, 1.0, L) * albedo * (1.0 - metal) * 0.75;
  float3 refl = envColor(reflect(-v, h.n), rough, L);
  return direct + amb + F * refl * 1.15 + lightGlow;
}

// Roughness-blurred environment reflection for full-quality primary rays.
float3 reflectionColor(float3 ro, float3 rd, float3 L, float roughTweak, float rough, bool fromFloor) {
  Hit rh = traceScene(ro, rd, !fromFloor);
  float3 sharp;
  if (rh.mat != 0) sharp = shadeSimple(rh, -rd, L, roughTweak, float3(0, 0, 0));
  else sharp = envColor(rd, 0.0, L);
  float3 blurred = envColor(rd, max(rough, 0.05), L);
  float mixBlur = smoothstep(0.12, 0.5, rough);
  return lerp(sharp, blurred, mixBlur);
}

float3 shadeSurface(Hit h, float3 ro, float3 rd, float3 L, float roughTweak) {
  float3 v = -rd;
  float3 albedo, f0; float metal, rough;
  surfaceParams(h.mat, roughTweak, albedo, metal, rough, f0);
  float NdotV = saturate(dot(h.n, v));
  float3 F = f0 + (max(float3(1.0 - rough, 1.0 - rough, 1.0 - rough), f0) - f0) * pow(1.0 - NdotV, 5.0);
  float ao = 1.0;
  if (h.mat == 3) {
    float occA = contactAO(h.p, h.n, HERO_C, HERO_R);
    float occB = contactAO(h.p, h.n, GEM_C, GEM_R);
    ao = saturate(1.0 - 0.72 * occA - 0.55 * occB);
    // Broad, smooth tonal variation across the stone (no fine stripes).
    float band = sin(h.p.x * 0.55 + h.p.z * 0.35) * 0.5 + 0.5;
    rough = clamp(rough + 0.018 * band, 0.035, 0.2);
    albedo *= 0.9 + 0.2 * band;
  }
  float sh = softShadow(h.p + h.n * 0.005, L, h.mat);
  float3 col = directLight(h.n, v, albedo, metal, rough, f0, L, sh);

  // Hemisphere ambient from the studio environment.
  float3 ambDir = h.n + float3(0.0, 0.35, 0.0);
  float3 amb = envColor(normalize(ambDir), 1.0, L) * albedo * (1.0 - metal) * 0.85;
  col += amb * ao;

  // Glossy reflection of the other objects and the sky.
  float3 R = reflect(rd, h.n);
  float3 refl = reflectionColor(h.p + h.n * 0.005, R, L, roughTweak, rough, h.mat == 3);
  col += F * refl * lerp(0.55, 1.0, ao);
  return col;
}

float3 traceRadiance(float3 ro, float3 rd, float3 L, float roughTweak) {
  Hit h = traceScene(ro, rd, true);
  if (h.mat == 0) {
    float3 sky = envColor(rd, 0.0, L);
    // Slight warm/cool split in the visible backdrop.
    return sky;
  }
  return shadeSurface(h, ro, rd, L, roughTweak);
}

float3 acesTone(float3 x) {
  x *= 0.95;
  const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
  return saturate((x * (a * x + b)) / (x * (c * x + d) + e));
}

float hash12(float2 p) {
  float3 p3 = frac(float3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return frac((p3.x + p3.y) * p3.z);
}

float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  float t = iTime.x;
  float3 ta = float3(0.28, -0.08, 0.22);
  float yaw = -0.28 + iTweakA.x * 1.15;
  float pitch = 0.17 + iTweakA.y * 0.55;
  float dist = 5.3;
  float3 ro = ta + float3(sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch)) * dist;

  // Slow light motion keeps the scene alive while paused captures stay fixed.
  float3 L = normalize(float3(0.62 + iTweakB.x * 0.75 + 0.22 * sin(t * 0.43),
                              0.64 + iTweakB.y * 0.55 + 0.05 * sin(t * 0.27),
                             -0.38 + 0.14 * cos(t * 0.31)));
  float roughTweak = clamp(iTweakB.z, -0.5, 1.0);

  float3 fwd = normalize(ta - ro);
  float3 right = normalize(cross(float3(0, 1, 0), fwd));
  float3 up = cross(fwd, right);

  // 2x2 rotated-grid supersampling for clean silhouettes and glossy highlights.
  static const float2 jitter[4] = {
    float2(-0.375, -0.125), float2(0.125, -0.375),
    float2( 0.375,  0.125), float2(-0.125, 0.375)
  };
  float3 col = float3(0, 0, 0);
  [unroll] for (int s = 0; s < 4; ++s) {
    float2 pixel = pos.xy + jitter[s];
    float2 uv = (2.0 * pixel - iResolution.xy) / max(iResolution.y, 1.0);
    uv.y = -uv.y;
    float3 rd = normalize(fwd * 2.15 + right * uv.x + up * uv.y);
    col += traceRadiance(ro, rd, L, roughTweak);
  }
  col *= 0.25;

  // Filmic tone mapping and display gamma.
  col = acesTone(col);
  col = pow(max(col, 0.0), 1.0 / 2.2);

  // Gentle vignette and dither against gradient banding.
  float2 vuv = (2.0 * pos.xy - iResolution.xy) / max(iResolution.y, 1.0);
  col *= 1.0 - 0.16 * dot(vuv, vuv);
  col += (hash12(pos.xy) - 0.5) / 255.0;
  return float4(saturate(col), 1.0);
}

