// Path-traced cinematic: the 28 scene and camera, rendered with a software
// path tracer (multi-bounce direct/indirect lighting, sun-disk NEE, GGX +
// diffuse BSDF sampling, Russian roulette, atmosphere/sun-disk environment).
// This is a still-image quality mode; the realtime 28 keeps its analytic look.
#include "../common.hlsl"
#include "../lib/physical_camera.hlsli"
#include "../lib/atmosphere.hlsli"
#include "../lib/bloom.hlsli"
#include "../lib/post.hlsli"

#define SAMPLES 128
#define MAX_BOUNCES 8
#define SUN_ANGULAR_RADIUS 0.006
#define PI_F 3.14159265359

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

struct Hit {
  float t;
  float3 p;
  float3 n;
  int mat; // 0 miss, 1 copper, 2 gem, 3 ground, 10+i stone pillar
};

struct Mat {
  float3 albedo;
  float metal;
  float rough;
  float3 f0;
};

static float hash(uint x) {
  x ^= x >> 16; x *= 0x7feb352du;
  x ^= x >> 15; x *= 0x846ca68bu;
  x ^= x >> 16;
  return x;
}
float uniform01(inout uint seed) {
  seed = hash(seed);
  return float(seed >> 8) * (1.0 / 16777216.0);
}
float2 random2(inout uint seed) {
  return float2(uniform01(seed), uniform01(seed));
}

SlAtmosphere makeAtmosphere() {
  SlAtmosphere a = slDefaultAtmosphere();
  a.mieScattering = 3.2e-6;
  a.mieExtinction = 3.6e-6;
  a.mieAnisotropy = 0.76;
  a.sunIntensity = 70.0;
  a.steps = 24;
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
  rotated = float3(rotated.x, rotated.y * cp - rotated.z * sp, rotated.y * sp + rotated.z * cp);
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
    albedo = float3(0.038, 0.033, 0.028);
    metal = 0.0; rough = 0.055;
    float band = sin(p.x * 0.5 + p.z * 0.31 + time * 0.1) * 0.5 + 0.5;
    albedo *= 0.82 + 0.32 * band;
    rough += 0.025 * band;
  } else {
    albedo = float3(0.105, 0.098, 0.086);
    metal = 0.0; rough = 0.82;
    float grain = sin(p.y * 7.3 + sin(p.x * 5.1 + p.z * 4.3) * 2.0) * 0.5 + 0.5;
    albedo *= 0.72 + 0.42 * grain + 0.08 * sin(p.y * 21.0 + p.x * 3.0);
  }
  f0 = lerp(float3(0.04, 0.04, 0.04), albedo, metal);
}

Mat getMaterial(int mat, float3 p, float time) {
  Mat m;
  material(mat, p, time, m.albedo, m.metal, m.rough, m.f0);
  return m;
}

float3 F_Schlick(float3 f0, float cosH) {
  return f0 + (1.0 - f0) * pow(saturate(1.0 - cosH), 5.0);
}

float D_GGX(float3 n, float3 h, float rough) {
  float a = max(rough * rough, 1e-4);
  float a2 = a * a;
  float nh = saturate(dot(n, h));
  float d = nh * nh * (a2 - 1.0) + 1.0;
  return a2 / (PI_F * d * d);
}

float G_Schlick(float cos, float rough) {
  float k = max(rough * rough * 0.5, 0.002);
  return cos / (cos * (1.0 - k) + k);
}

float3 evalSpec(float3 n, float3 wo, float3 wi, Mat m) {
  float3 h = normalize(wo + wi);
  float noV = saturate(dot(n, wo));
  float noL = saturate(dot(n, wi));
  float nh = saturate(dot(n, h));
  float vh = saturate(dot(h, wo));
  if (noV <= 0.0 || noL <= 0.0 || nh <= 0.0) return 0;
  float D = D_GGX(n, h, m.rough);
  float G = G_Schlick(noV, m.rough) * G_Schlick(noL, m.rough);
  float3 F = F_Schlick(m.f0, vh);
  return F * (D * G / (4.0 * max(noV * noL, 1e-4)));
}

float3 evalDiffuse(Mat m, float3 wo, float3 wi) {
  return m.albedo * (1.0 - m.metal) / PI_F;
}

float3 evalBSDFFull(float3 n, Mat m, float3 wo, float3 wi) {
  float3 f = evalDiffuse(m, wo, wi);
  float3 h = normalize(wo + wi);
  float noV = saturate(dot(n, wo));
  float noL = saturate(dot(n, wi));
  float nh = saturate(dot(n, h));
  float vh = saturate(dot(h, wo));
  if (noV > 0.0 && noL > 0.0 && nh > 0.0) {
    float D = D_GGX(n, h, m.rough);
    float G = G_Schlick(noV, m.rough) * G_Schlick(noL, m.rough);
    float3 F = F_Schlick(m.f0, vh);
    f += F * (D * G / (4.0 * max(noV * noL, 1e-4)));
  }
  return f;
}

bool sampleGGX(float3 n, float3 wo, float rough, inout uint seed, out float3 wi, out float pdf) {
  float a = max(rough * rough, 1e-4);
  float2 u = random2(seed);
  float phi = 2.0 * PI_F * u.x;
  float cosTheta = sqrt((1.0 - u.y) / (1.0 + (a * a - 1.0) * u.y));
  float sinTheta = sqrt(saturate(1.0 - cosTheta * cosTheta));
  float3 t = normalize(abs(n.z) < 0.999 ? cross(n, float3(0, 0, 1)) : cross(n, float3(1, 0, 0)));
  float3 b = cross(n, t);
  float3 h = normalize(t * (sinTheta * cos(phi)) + b * (sinTheta * sin(phi)) + n * cosTheta);
  wi = reflect(wo, h);
  float noH = saturate(dot(n, h));
  float voH = saturate(dot(wo, h));
  pdf = D_GGX(n, h, rough) * noH / (4.0 * max(voH, 1e-4));
  return dot(n, wi) > 0.0 && pdf > 0.0;
}

float3 sampleCosine(float3 n, inout uint seed) {
  float2 u = random2(seed);
  float r = sqrt(u.x);
  float phi = 2.0 * PI_F * u.y;
  float3 t = normalize(abs(n.z) < 0.999 ? cross(n, float3(0, 0, 1)) : cross(n, float3(1, 0, 0)));
  float3 b = cross(n, t);
  return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(saturate(1.0 - u.x)));
}

float3 skyRadiance(float3 ro, float3 rd, SlAtmosphere a, float3 sunDir) {
  return slAtmosphereSky(a, ro, rd, sunDir);
}

float3 sunDiskRadiance(float3 ro, float3 rd, SlAtmosphere a, float3 sunDir) {
  float omega = 2.0 * PI_F * (1.0 - cos(SUN_ANGULAR_RADIUS));
  return slAtmosphereSunDisk(a, ro, rd, sunDir, SUN_ANGULAR_RADIUS, 1.0 / max(omega, 1e-8));
}

float3 envRadiance(float3 ro, float3 rd, SlAtmosphere a, float3 sunDir, bool includeDisk) {
  float3 e = skyRadiance(ro, rd, a, sunDir);
  if (includeDisk) e += sunDiskRadiance(ro, rd, a, sunDir);
  return e;
}

float3 sampleSunDisk(float3 sunDir, inout uint seed) {
  float2 u = random2(seed);
  float3 t = normalize(abs(sunDir.z) < 0.999 ? cross(sunDir, float3(0, 0, 1)) : cross(sunDir, float3(1, 0, 0)));
  float3 b = cross(sunDir, t);
  float r = SUN_ANGULAR_RADIUS * sqrt(u.x);
  float phi = 2.0 * PI_F * u.y;
  return normalize(sunDir * cos(SUN_ANGULAR_RADIUS) +
                   (t * cos(phi) + b * sin(phi)) * sin(SUN_ANGULAR_RADIUS));
}

// Height-clamped exponential mist: sigmaT(y) = k * exp(-max(y,0)/H).
#define MIST_H 2.4
#define MIST_K 0.0243
#define MIST_S 0.018
#define MIST_FAR 95.0
#define PATH_GAIN 1.45

float mistSigmaS(float3 p) { return MIST_S * exp(-max(p.y, 0.0) / MIST_H); }
float mistSigmaT(float3 p) { return MIST_K * exp(-max(p.y, 0.0) / MIST_H); }

// Transmittance of the height fog along a ray, including the clamped floor.
float mistTransmittance(float3 p, float3 d, float tMax) {
  if (tMax <= 0.0) return 1.0;
  float y0 = max(p.y, 0.0);
  float dy = d.y;
  float k = MIST_K, H = MIST_H;
  float tau;
  if (abs(dy) < 1e-5) {
    tau = k * exp(-y0 / H) * tMax;
  } else if (dy > 0.0) {
    tau = k * exp(-y0 / H) * (H / dy) * (1.0 - exp(-dy * tMax / H));
  } else {
    float t0 = y0 / (-dy);
    if (tMax <= t0) {
      tau = k * exp(-y0 / H) * (H / (-dy)) * (exp(-dy * tMax / H) - 1.0);
    } else {
      tau = k * (H / (-dy)) * (1.0 - exp(-y0 / H)) + k * (tMax - t0);
    }
  }
  return exp(-max(tau, 0.0));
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
  float3 bn;
  [unroll] for (int i = 0; i < N_PILLARS; ++i) {
    float t = hitBox(p + L * 0.01, L, PILLAR_C[i], PILLAR_H[i], bn);
    if (t > 0.0) vis = 0.0;
  }
  return vis;
}

// Camera-ray in-scatter for the height fog. The direct sun is attenuated by
// both the air and the fog to the sample point; the ambient term is small.
float3 mediumInscatter(float3 ro, float3 rd, float3 sunDir, SlAtmosphere a, float time, float tMax,
                      float jitter, out float transmittance) {
  const int N = 28;
  float tEnd = max(tMax, 0.05);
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
    float sigS = mistSigmaS(p);
    float sigT = mistSigmaT(p);
    float3 Tview = exp(-tau - sigT * 0.5 * ds);
    float3 TsunAir = slAtmosphereSunTransmittance(a, p, sunDir);
    float TsunMist = mistTransmittance(p, sunDir, 1e5);
    float vis = sunVisibility(p, sunDir, 0);
    float3 scatter = (TsunAir * TsunMist * a.sunIntensity) * (phase * vis) + float3(0.16, 0.21, 0.32) * 0.05;
    sum += Tview * scatter * sigS * ds;
    tau += sigT * ds;
  }
  transmittance = exp(-tau);
  return sum;
}

float3 directSun(Hit h, Mat m, float3 wo, float3 sunDir, SlAtmosphere a, float time, inout uint seed, float mistT) {
  float3 n = h.n;
  if (h.mat == 3) n = rippleNormal(h.p.xz, time);
  float3 E = slAtmosphereSunTransmittance(a, h.p, sunDir) * a.sunIntensity * mistT;
  float3 acc = 0;
  [unroll] for (int i = 0; i < 4; ++i) {
    float3 L = sampleSunDisk(sunDir, seed);
    float3 p = h.p + n * 0.002;
    Hit occ = traceScene(p, L, true, time);
    if (occ.mat != 0) continue;
    float cosL = dot(n, L);
    if (cosL <= 0.0) continue;
    acc += E * evalBSDFFull(n, m, wo, L) * cosL;
  }
  return acc / 4.0;
}

float3 pathTrace(float3 ro, float3 rd, SlAtmosphere a, float3 sunDir, float time, inout uint seed, out float firstT) {
  float3 throughput = 1;
  float3 radiance = 0;
  firstT = 1e9;
  [loop] for (int bounce = 0; bounce <= MAX_BOUNCES; ++bounce) {
    Hit h = traceScene(ro, rd, true, time);
    // Fog between the ray origin and this hit (or the far plane for a miss).
    throughput *= mistTransmittance(ro, rd, (h.mat == 0 ? MIST_FAR : h.t));
    if (h.mat == 0) {
      radiance += throughput * envRadiance(ro, rd, a, sunDir, bounce == 0);
      break;
    }
    if (bounce == 0) firstT = h.t;
    float3 n = h.n;
    if (h.mat == 3) n = rippleNormal(h.p.xz, time);
    Mat m = getMaterial(h.mat, h.p, time);
    float3 wo = -rd;

    // Direct sun (next event estimation) with a small disk for soft shadows,
    // attenuated by the fog between the surface and the sun.
    radiance += throughput * directSun(h, m, wo, sunDir, a, time, seed,
                                      mistTransmittance(h.p, sunDir, 1e5));

    // BSDF sampling: diffuse cosine vs GGX, with a heuristic branch split.
    float3 wi; float pdfDir; float3 f;
    float specProb = saturate(0.35 + 0.65 * m.metal);
    float branch = uniform01(seed);
    if (branch < specProb) {
      if (!sampleGGX(n, wo, m.rough, seed, wi, pdfDir)) break;
      f = evalSpec(n, wo, wi, m);
      pdfDir *= specProb;
    } else {
      wi = sampleCosine(n, seed);
      f = evalDiffuse(m, wo, wi);
      pdfDir = saturate(dot(n, wi)) / PI_F * (1.0 - specProb);
    }
    float cosO = dot(n, wi);
    if (cosO <= 0.0 || pdfDir <= 0.0) break;
    throughput *= f * cosO / pdfDir;

    // Russian roulette after the second bounce.
    if (bounce > 1) {
      float q = clamp(max(throughput.x, max(throughput.y, throughput.z)), 0.05, 1.0);
      if (uniform01(seed) >= q) break;
      throughput /= q;
    }
    ro = h.p + n * 0.002;
    rd = wi;
  }
  return radiance;
}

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
  Mat m = getMaterial(h.mat, h.p, time);
  float3 wo = -rd;
  float3 sunCol = slAtmosphereSunTransmittance(a, h.p, sunDir) * a.sunIntensity;
  Hit occ = traceScene(h.p + n * 0.002, sunDir, true, time);
  if (occ.mat != 0) return 0;
  return evalBSDFFull(n, m, wo, sunDir) * sunCol;
}

float3 bloomGather(const SlCamera cam, float3 sunDir, SlAtmosphere a, float2 pixel, float2 res, float time) {
  float3 acc = 0;
  float wsum = 0;
  [loop] for (int i = 0; i < 12; ++i) {
    float u = (float(i) + 0.5) / float(12);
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

  float3 hdr = 0;
  [loop] for (int s = 0; s < SAMPLES; ++s) {
    uint seed = hash(asuint(pos.x) * 1973u + asuint(pos.y) * 9277u + uint(s) * 26699u + 0x9e3779b9u);
    float2 jitter = random2(seed) - 0.5;
    float2 pixel = pos.xy + jitter;
    float2 lensU = random2(seed);
    float3 ro, rd;
    slThinLensRay(cam, pixel, iResolution.xy, lensU, ro, rd);

    uint pathSeed = hash(seed ^ 0xa5a5a5a5u);
    float firstT;
    float3 surface = pathTrace(ro, rd, atmo, sunDir, time, pathSeed, firstT);
    float mistT;
    float3 mistSum = mediumInscatter(ro, rd, sunDir, atmo, time, min(firstT, MIST_FAR), uniform01(seed), mistT);
    hdr += surface + mistSum;
  }
  hdr /= float(SAMPLES);
  hdr *= PATH_GAIN;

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