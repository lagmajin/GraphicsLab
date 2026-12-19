// Instanced soft grain splats: one quad per sand grain, generated in the
// vertex shader from the SandGrid buffer (no per-cell instance buffer upload).
// Each grain is an irregular ellipse (seed-driven centre jitter / orientation /
// radii) with a dome normal and soft alpha falloff, drawn over the base pass.
// Grain texture (Voronoi) is sampled in material (advected) space so it
// travels with the grain.
cbuffer Params : register(b0) {
  float4 iTime;
  float4 iResolution;
  float4 iMouse;
  float4 iTweakA;
  float4 iTweakB;
  float4 iSandGrid;
};
#include "desert_light.hlsli"
StructuredBuffer<uint> SandGrid : register(t1);
#include "sand_dust.hlsli"
StructuredBuffer<uint4> InstBuf : register(t2); // sorted per-grain instances (rpos, seed/vel/occ, adv, texOff)
Texture2D SandAtlas : register(t3);
SamplerState SandSamp : register(s4);

float hashf(uint n) {
  n = (n ^ (n >> 16)) * 0x45d9f3bu;
  n = (n ^ (n >> 16)) * 0x45d9f3bu;
  return (float)((n ^ (n >> 16)) & 0xFFFFFFu) / 16777216.0;
}
float hash2i(int2 p) { return hashf((uint)(p.x * 374761393 + p.y * 668265263)); }
float vnoise(float2 p) {
  int2 i = (int2)floor(p); float2 f = frac(p);
  f = f * f * (3.0 - 2.0 * f);
  float a = hash2i(i), b = hash2i(i + int2(1, 0));
  float c = hash2i(i + int2(0, 1)), d = hash2i(i + int2(1, 1));
  return lerp(lerp(a, b, f.x), lerp(c, d, f.x), f.y);
}
void voro(float2 p, out float f1, out float f2, out float2 mr, out float idh) {
  int2 ip = (int2)floor(p);
  f1 = 8.0; f2 = 8.0; mr = float2(0, 0); idh = 0.0;
  for (int j = -1; j <= 1; ++j)
    for (int i = -1; i <= 1; ++i) {
      int2 c = ip + int2(i, j);
      float2 pt = float2(c) + float2(hash2i(c), hash2i(c + int2(57, 131)));
      float2 r = pt - p;
      float d = dot(r, r);
      if (d < f1) { f2 = f1; f1 = d; mr = r; idh = hash2i(c + int2(19, 7)); }
      else if (d < f2) { f2 = d; }
    }
}

// Animated caustic web (underwater mode only).
float caustic(float2 p, float t) {
  int2 ip = (int2)floor(p);
  float f1 = 8.0, f2 = 8.0;
  for (int j = -1; j <= 1; ++j)
    for (int i = -1; i <= 1; ++i) {
      int2 c = ip + int2(i, j);
      float h1 = hash2i(c), h2 = hash2i(c + int2(57, 131));
      float2 pt = float2(c) + 0.5 + 0.35 * float2(sin(t * 0.7 + h1 * 6.2831), cos(t * 0.6 + h2 * 6.2831));
      float2 r = pt - p;
      float d = dot(r, r);
      if (d < f1) { f2 = f1; f1 = d; }
      else if (d < f2) { f2 = d; }
    }
  float edge = sqrt(max(f2, 0.0)) - sqrt(max(f1, 0.0));
  return pow(clamp(1.0 - edge * 1.6, 0.0, 1.0), 3.0);
}

// Evaluate once per vertex, constant across both triangles. Spawn-space
// sediment layers break apart naturally as individual grains avalanche.
float4 desertMineral(uint seed, float2 spawn) {
  float warp = vnoise(spawn * float2(0.009, 0.021));
  float bed = vnoise(float2(spawn.x * 0.015, spawn.y * 0.095 + warp * 2.2));
  float iron = smoothstep(0.22, 0.84, bed);
  float3 tint = lerp(float3(1.04, 1.09, 1.16), float3(1.04, 0.88, 0.70), iron);
  float species = hashf(seed * 2654435761u + 97u);
  float quartz = smoothstep(0.84, 0.96, species);
  tint = lerp(tint, float3(1.16, 1.28, 1.48), quartz);
  if (species < 0.025 + 0.035 * iron) tint *= float3(0.43, 0.48, 0.55); // heavy minerals
  else if (species < 0.16) tint *= float3(1.10, 0.91, 0.89); // pink feldspar
  tint *= 0.91 + 0.18 * hashf(seed ^ 0x91e10da5u);
  if (iTime.z > 0) {
    // Iron-coated grains, a few heavy minerals and rare exposed facets.
    tint *= lerp(float3(0.89,0.79,0.64), float3(1.02,0.98,0.89), hashf(seed ^ 0xc59u));
    if (species < 0.11) tint *= float3(0.66,0.69,0.72);
    quartz *= smoothstep(0.948, 0.995, species);
  }
  return float4(tint, quartz);
}

// Keep the coverage footprint and the local material coordinates in sync.
float2 grainRadii(uint seed, float occupancy) {
  float2 radii = float2(2.20 + 2.20 * hashf(seed * 31u + 5u),
                        1.60 + 1.80 * hashf(seed * 57u + 11u));
  radii *= 0.65 + 0.95 * hashf(seed * 777u + 3u);
  if (iTweakA.w > 0.5) return radii;
  if (iTime.z > 0) {
    // Preserve projected area but temper needle-like aspect ratios in air.
    float average = sqrt(radii.x * radii.y);
    radii = lerp(average.xx, radii, lerp(0.46, 1.0, occupancy));
    // Sixteen smaller grains replace nine per MPM point. Restrict
    // the coarse tail so a handful of bright grains cannot dominate.
    if (iTime.w > 0) radii *= 0.76 * min(1.0, 4.15 / average);
    return radii * lerp(0.041, 0.058, occupancy);
  }
  return radii * lerp(0.36, 0.415, occupancy);
}

// Read the same sub-cell positions and seed depth order as the draw pass.
// Nearby grains behind the receiver contribute less than those in front.
float blocker(int2 cell, uint2 dim, float2 center, float layer, float2 lightDir) {
  if (any(cell < 0) || any(cell >= int2(dim))) return 0.0;
  uint idx = cell.y * dim.x + cell.x;
  uint grain = SandGrid[idx];
  if ((grain & 255u) != 1u) return 0.0;
  uint packed = SandGrid[5u * dim.x * dim.y + dim.x + idx];
  float2 delta = float2(packed & 65535u, packed >> 16) / 16.0 - center;
  float along = dot(delta, lightDir);
  float across = abs(dot(delta, float2(-lightDir.y, lightDir.x)));
  float other = float((((grain >> 8) & 65535u) * 2654435761u) >> 16) / 65536.0;
  float overlap = smoothstep(0.0, 0.75, along) * (1.0 - smoothstep(1.1, 2.4, along));
  return overlap * (1.0 - smoothstep(0.25, 1.35, across))
       * smoothstep(-0.18, 0.18, other - layer + delta.y / 12.0);
}

// Long shadows from neighboring dunes. Only evaluate at grazing angles;
// the distance-field normal handles the local slope. Use the supported
// height profile so detached stream particles cannot cast tall stripes.
float ridgeVisibility(float2 center, uint2 dim, float3 L) {
  if (abs(L.x) < L.y * 0.7) return 1.0;
  uint base = dim.x * dim.y;
  int x = clamp(int(center.x), 0, int(dim.x) - 1);
  float h = max(center.y, float(int(SandGrid[base + x])));
  float rise = L.y / abs(L.x);
  float shade = 0.0;
  int dir = L.x < 0 ? -1 : 1;
  [unroll] for (int j = 1; j <= 10; ++j) {
    int dx = 12 * j + 3 * j * j;
    int sampleX = clamp(x + dir * dx, 0, int(dim.x) - 1);
    float blockerHeight = float(int(SandGrid[base + sampleX]));
    float clearance = blockerHeight - h - dx * rise;
    shade = max(shade, smoothstep(1.0, 12.0 + 0.12 * dx, clearance));
  }
  return 1.0 - 0.84 * shade;
}

// The profile is stored at column centers. Sample between them even
// when the probe radius varies with depth, avoiding full-cell light jumps.
float profileHeight(float x, uint2 dim) {
  float u = clamp(x - 0.5, 0.0, float(dim.x - 1));
  uint a = uint(u), b = min(a + 1u, dim.x - 1u);
  uint base = dim.x * dim.y;
  return lerp(float(int(SandGrid[base+a])), float(int(SandGrid[base+b])), frac(u));
}

struct VOut {
  float4 pos : SV_POSITION;
  float2 erel : TEXCOORD0;   // ellipse-frame coords (length 1 at grain edge)
  uint seed : TEXCOORD1;
  nointerpolation float3 shading : TEXCOORD2; // local occlusion, free fall, ridge visibility
  float2 adv : TEXCOORD3;
  float occ : TEXCOORD4;     // neighbour occupancy 0..1 (edge fade)
  float2 gridF : TEXCOORD5;  // current grid coords of this pixel (for bilinear dist)
  float vel : TEXCOORD6;     // per-grain horizontal velocity (texture advection)
  float2 texOff : TEXCOORD7;
  nointerpolation float stretch : TEXCOORD9;
  nointerpolation float2 disk : TEXCOORD10; // loose grain radius and rotation
  nointerpolation float4 mineral : TEXCOORD8; // RGB tint and quartz weight
};

VOut VSMain(uint vid : SV_VertexID, uint iid : SV_InstanceID) {
  VOut o;
  uint2 dim = (uint2)iSandGrid.xy;
  // True per-grain instances (sorted by sub-cell position on the CPU):
  // x = float render pos packed /16, y = seed|vel+128<<16|occ255<<24,
  // z = material (spawn) coords, w = velocity-integrated tex offset packed.
  uint4 iv = InstBuf[iid];
  bool layered = iTime.w > 0 && ((iv.y >> 16) & 255u) == 253u;
  bool mpm = layered || (iTime.z > 0 && ((iv.y >> 16) & 255u) == 254u);
  bool single = iTime.z > 0 && ((iv.y >> 16) & 255u) == 255u;
  if ((single && vid >= 6) || (mpm && vid >= 96)) {
    VOut hidden = (VOut)0;
    hidden.pos = float4(-2,-2,0,1);
    return hidden;
  }
  uint seed = iv.y & 0xFFFFu;
  // Rotate a low-discrepancy packet with the material, never screen space.
  uint child = vid / 6;
  float front = seed / 65535.0;
  float phase = hashf(seed * 11467u);
  if (iTime.z > 0) seed = seed * 43u + child;
  o.seed = seed;
  o.shading = 0.0;
  o.adv = float2((float)(iv.z & 0xFFFFu), (float)((iv.z >> 16) & 0xFFFFu));
  if (mpm) o.adv = float2(iv.z & 1023u, (iv.z >> 10) & 255u);
  o.disk = 0;
  if (single) {
    o.disk = float2(float(iv.w & 65535u) / 4096.0, float(iv.w >> 16) * (6.2831853 / 65536.0));
    // Keep material coordinates on the grain as its position crosses cells.
    o.adv = float2(1 + (seed & 255u), 1 + ((seed >> 8) & 255u));
  }
  o.mineral = iTweakA.w > 0.5 ? float4(1, 1, 1, 0) : desertMineral(seed, o.adv);
  if (iTweakA.z < -0.5) {
    float tone = 0.86 + 0.14 * hashf(seed ^ 0x51a7u);
    o.mineral = float4(tone * 0.94, tone * 0.97, tone * 1.03, 0.0);
  }
  o.occ = (float)((iv.y >> 24) & 0xFFu) / 255.0;
  o.vel = (float)((iv.y >> 16) & 0xFFu) - 128.0;
  {
    int tx = (int)(iv.w & 0xFFFFu); if (tx >= 32768) tx -= 65536;
    int ty = (int)((iv.w >> 16) & 0xFFFFu); if (ty >= 32768) ty -= 65536;
    o.texOff = float2((float)tx, (float)ty) / 16.0;
  }
  float2 corners[6] = {
    float2(-1, -1), float2(1, -1), float2(-1, 1),
    float2(1, -1), float2(1, 1), float2(-1, 1)
  };
  float2 corner = corners[vid % 6];
  o.erel = corner * 1.6;
  int rpx = (int)(iv.x & 0xFFFFu); if (rpx >= 32768) rpx -= 65536;
  int rpy = (int)((iv.x >> 16) & 0xFFFFu); if (rpy >= 32768) rpy -= 65536;
  float2 center = float2((float)rpx, (float)rpy) / 16.0;
  float2 motion = 0;
  if (mpm) {
    center = float2(iv.x & 65535u, iv.x >> 16) / 64.0;
    motion = o.texOff / 64.0;
    o.texOff = 0;
    o.vel = 0;
  }
  o.stretch = 1.0;
  if (iTweakA.w <= 0.5 && !single) {
    // Accumulated displacement plus spawn coordinates recovers the exact
    // simulation cell even when the rendered grain trails it in free fall.
    int2 cell = mpm ? int2(center) : int2(o.adv + o.texOff);
    float fall = smoothstep(0.38, 1.65, center.y - (cell.y + 0.5));
    if (mpm) {
      fall = smoothstep(0.7, 3.0, -motion.y);
    } else if (iTime.z > 0) {
      // Recover the last render displacement from SandSim's 35% approach
      // to the jittered cell center. Subtract the same persistent jitter so
      // even a long exposure leaves resting grains completely sharp.
      uint parent = iv.y & 65535u;
      uint2 bits = (parent * uint2(1111,2222) + uint2(7,13)) * 2654435761u;
      float2 jitter = (float2((bits >> 8) & 255u) / 255.0 - 0.5) * 0.6;
      motion = (float2(cell) + 0.5 + jitter - center) * (0.35 / 0.65);
      float down = max(0, -motion.y);
      // Keep the stream extended through deceleration. The airborne bit
      // only distinguishes slow takeoff from sliding at the same speed.
      float onset = (iv.y & (1u << 24)) ? 0.55 : 0.84;
      float runout = abs(center.x - (o.adv.x + 0.5));
      // A grain that left the stream can fall again off a ledge. Keep
      // its spread compact so it does not open into a second plume.
      fall = saturate((down - onset) / (3.0 - onset))
           * (1.0 - 0.90 * smoothstep(0.35, 2.2, runout));
    }
    float3 L = desertSun(iTweakB.xy);
    float2 dir = normalize(L.xy);
    float layer = float((seed * 2654435761u) >> 16) / 65536.0;
    float shade = blocker(cell + int2(0, 1), dim, center, layer, dir)
                + blocker(cell + int2(-1, 0), dim, center, layer, dir)
                + blocker(cell + int2(1, 0), dim, center, layer, dir)
                + blocker(cell + int2(-1, 1), dim, center, layer, dir)
                + blocker(cell + int2(1, 1), dim, center, layer, dir);
    if (mpm) {
      float2 cover = float2((iv.z >> 18) & 127u, iv.z >> 25) / 127.0;
      shade = lerp(cover.x, cover.y, saturate(0.5 + 0.6 * dir.x));
      if (layered) {
        shade *= 1.35 - 0.50 * front;
        o.mineral.rgb *= lerp(float3(0.68,0.72,0.78), float3(1.06,1.04,1.01), front);
      }
    }
    o.shading = float3(saturate(shade), fall, ridgeVisibility(center, dim, L));
  }
  if (single) {
    o.vel = 0;
    o.texOff = 0;
    o.shading = float3(0.25, 0.12, 0.75);
  }
  float ang = hashf(seed * 974634u + 13u) * 6.2831 + o.disk.y;
  float ca = cos(ang), sa = sin(ang);
  if (iTime.z > 0 && !single) {
    float a = child * 2.39996323 + 6.2831853 * phase + 0.24 * hashf(seed + 33u);
    // Carry loose grains along the slope at slightly different rates.
    // Rotate by traveled distance, freezing orientation when motion stops.
    float dx = -motion.x * (0.65 / 0.35);
    float slide = mpm ? 0.0 : smoothstep(0.18, 1.65, abs(dx)) * (1 - o.shading.y);
    // Avoid rotating the long axis of the falling packet into the pile.
    float spin = (center.x - o.adv.x) * (0.22 + 0.35 * hashf(seed + 5u));
    float2 flight = float2(cos(a), sin(a));
    a -= spin;
    float slip = 2.3 * slide * (hashf(seed + 47u) - 0.5);
    center += float2(-dx, -abs(dx) * 0.64) * slip;
    // Keep sliding detail near the supported surface. Relative speed
    // selects a continuous mix, leaving true airborne ejecta alone.
    float h = profileHeight(center.x, dim) + 1.0;
    float gap = clamp(center.y - h, 0.0, 4.0);
    center.y += slide * (hashf(seed + 53u) * 0.55 - 0.84 * gap);
    float radius = sqrt((child + hashf(seed + 69u)) / 36.0);
    if (mpm) radius *= 1.5;
    float2 bed = 1.02 * float2(cos(a), sin(a));
    if (mpm) {
      // Separate sub-grains progressively in flight. Use travel from
      // the source, never wall time, so pausing and seeking remain stable.
      float travel = saturate((o.adv.y - center.y) / 90.0);
      float2 drift = float2(hashf(seed + 727u), hashf(seed + 947u)) - 0.5;
      // Keep the footprint tight against the bed as the jet lands.
      float air = o.shading.y * smoothstep(0.0, 3.5, gap);
      if (layered) {
        // Oblique projection of a thin sheet. Slip is tied to travel,
        // keeping still grains fixed during pause and after settling.
        float z = 2 * front - 1;
        float run = center.x - o.adv.x;
        center.x += z * (0.65 + 1.3 * air * travel + 0.34 * sin(run * 0.23));
        center.y -= (1 - air) * (1.55 * front * front);
      }
      float2 footprint = lerp(float2(1.15, 0.94), float2(0.95, 0.95), air);
      float slope = clamp((profileHeight(center.x + 2, dim) - profileHeight(center.x - 2, dim)) * 0.25, -0.7, 0.7);
      center.y += (1 - air) * (slope * flight.x * radius - 0.22);
      center += footprint * radius * flight + drift * float2(2.2, 3.6) * travel * air;
    } else {
      center += radius * lerp(bed, flight * float2(1.8, 5.5), o.shading.y);
    }
    center.y = max(center.y, iTime.z + 0.04);
  }
  float2 radii = grainRadii(seed, o.occ);
  if (single) radii = o.disk.x * float2(1.06, 0.94);
  if (iTweakA.w > 0.5 && o.occ <= 0.5) radii *= 0.72;
  radii *= 1.0 - 0.20 * o.shading.y;
  float2 local = float2(corner.x * radii.x * 1.6, corner.y * radii.y * 1.6);
  float2 rot = float2(ca * local.x - sa * local.y, sa * local.x + ca * local.y);
  if (iTime.z > 0 && !single) {
    // Short exposure along actual travel. Project the rotated footprint
    // onto the travel direction, leaving its cross-section intact.
    float speed = length(motion);
    float2 axis = motion / max(speed, 0.001);
    // Short shutter with a bounded footprint for fast streams.
    o.stretch = 1.0 + min(0.32, 0.135 * max(0.0, speed - 0.05));
    rot += axis * dot(rot, axis) * (o.stretch - 1.0);
  }
  float2 gp = center + rot;
  o.gridF = gp;
  float2 uv = gp / float2(dim);
  if (iResolution.z > 0.0) uv = (gp - iMouse.zw) / iResolution.zw;
  o.pos = float4(uv.x * 2.0 - 1.0, uv.y * 2.0 - 1.0, 0.0, 1.0);
  return o;
}

struct VIn {
  float4 pos : SV_POSITION;
  float2 erel : TEXCOORD0;
  uint seed : TEXCOORD1;
  nointerpolation float3 shading : TEXCOORD2; // local occlusion, free fall, ridge visibility
  float2 adv : TEXCOORD3;
  float occ : TEXCOORD4;
  float2 gridF : TEXCOORD5;
  float vel : TEXCOORD6;
  float2 texOff : TEXCOORD7;
  nointerpolation float stretch : TEXCOORD9;
  nointerpolation float2 disk : TEXCOORD10; // loose grain radius and rotation
  nointerpolation float4 mineral : TEXCOORD8;
};

float distAt(int2 c, uint2 dim) {
  c = clamp(c, int2(0, 0), int2(dim) - 1);
  return (float)SandGrid[(uint)(dim.x * dim.y + dim.x + c.y * dim.x + c.x)];
}
float distBilinear(float2 g, uint2 dim) {
  int2 c0 = (int2)floor(g); float2 ff = frac(g);
  return lerp(lerp(distAt(c0, dim), distAt(c0 + int2(1, 0), dim), ff.x),
              lerp(distAt(c0 + int2(0, 1), dim), distAt(c0 + int2(1, 1), dim), ff.x), ff.y);
}
float2 advAtC(int2 c, uint2 dim) {
  c = clamp(c, int2(0, 0), int2(dim) - 1);
  uint v = SandGrid[(uint)(dim.x * dim.y + dim.x + dim.x * dim.y + c.y * dim.x + c.x)];
  return float2((float)(v & 0xFFFFu), (float)((v >> 16) & 0xFFFFu));
}
float2 advBilinear(float2 g, uint2 dim) {
  int2 c0 = (int2)floor(g); float2 ff = frac(g);
  return lerp(lerp(advAtC(c0, dim), advAtC(c0 + int2(1, 0), dim), ff.x),
              lerp(advAtC(c0 + int2(0, 1), dim), advAtC(c0 + int2(1, 1), dim), ff.x), ff.y);
}
// One persistent crystal facet per quartz grain. Broaden the specular
// lobe as the projected grain shrinks, compensating its peak for area.
// A circular light and a Gaussian slope distribution are approximations.
float quartzGlint(uint seed, float angle, float3 halfDir, float footprint) {
  float phi = angle + 6.2831853 * hashf(seed ^ 0x3ef10u);
  float slope = 0.16 + 0.66 * hashf(seed ^ 0x9b72u);
  float2 facet = slope * float2(cos(phi), sin(phi));
  float2 delta = halfDir.xy / max(halfDir.z, 0.1) - facet;
  float variance = 0.0036 + 0.006 * hashf(seed ^ 0x45fa3u);
  float filtered = variance + 0.01 * min(4.0, footprint * footprint);
  return (variance / filtered) * exp(-0.5 * dot(delta, delta) / filtered);
}

float4 PSMain(VIn i) : SV_TARGET {
  float footprint = max(length(ddx(i.erel)), length(ddy(i.erel)));
  float d = length(i.erel);
  bool dry = iTweakA.w <= 0.5;
  bool snow = iTweakA.z < -0.5;
  if (dry) {
    // A shallow three-sided distortion in local space follows grain rotation.
    float2 u = i.erel / max(d, 1e-4);
    d *= 1.0 + 0.105 * u.x * (u.x * u.x - 3.0 * u.y * u.y);
  }
  float fw = max(fwidth(d), 1e-4);
  float covAA = clamp((1.02 - d) / fw * 0.5 + 0.5, 0.0, 1.0); // analytic coverage AA at disc edge
  float alpha = (1.0 - smoothstep(0.40, 1.25, d)) * covAA * lerp(0.80, 1.0, i.occ); // reversed-edge smoothstep was backend-dependent
  if (dry) alpha = saturate(0.5 + (1.0 - d) / fw);
  // Fade elongated footprints toward their ends and reduce their
  // contribution so longer streaks do not artificially brighten the feed.
  alpha *= lerp(1.0, 1.0 - 0.47 * d * d, saturate(i.stretch - 1.0)) * rsqrt(0.5 + 0.5 * i.stretch);
  if (alpha < 0.02) discard;

  uint2 dim = (uint2)iSandGrid.xy;
  // Blurred distance field (5-tap, radius 2 cells): removes contour banding
  // from the integer chamfer steps in the sim-side distance field.
  float distA = (distBilinear(i.gridF, dim) * 2.0
               + distBilinear(i.gridF + float2(2.0, 0.0), dim)
               + distBilinear(i.gridF - float2(2.0, 0.0), dim)
               + distBilinear(i.gridF + float2(0.0, 2.0), dim)
               + distBilinear(i.gridF - float2(0.0, 2.0), dim)) / 6.0;
  float exposure = exp(-distA * 0.028);

  float2 radii = grainRadii(i.seed, i.occ) * (1.0 - 0.20 * i.shading.y);
  if (i.disk.x > 0) radii = i.disk.x * float2(1.06, 0.94);
  float ang = hashf(i.seed * 974634u + 13u) * 6.2831 + i.disk.y;
  float ca = cos(ang), sa = sin(ang);
  float2 woff = float2(ca * i.erel.x * radii.x - sa * i.erel.y * radii.y,
                       sa * i.erel.x * radii.x + ca * i.erel.y * radii.y);
  float3 n = normalize(float3(-woff.x * 1.6, -woff.y * 1.6, 1.0));

  if (dry) {
    // The short axis of an ellipsoid has the steeper normal gradient.
    float2 grad = i.erel * min(radii.x, radii.y) / radii;
    n = normalize(float3(ca * grad.x - sa * grad.y, sa * grad.x + ca * grad.y, 0.82));
  }

  float uwMode = iTweakA.w; // set by host from shader selection (1 = underwater)
  float3 deepCol = uwMode > 0.5 ? float3(0.30, 0.27, 0.18) : float3(0.43, 0.28, 0.16);
  float3 surfCol = uwMode > 0.5 ? float3(0.85, 0.76, 0.55) : float3(0.53, 0.365, 0.225);
  if (snow) { deepCol = float3(0.52, 0.60, 0.72); surfCol = float3(0.86, 0.91, 0.97); }
  float3 albedo = lerp(deepCol, surfCol, pow(exposure, 0.75));

  // Material-space grain texture from THIS grain's advected (spawn) coords.
  // (Previously bilinearly interpolated across neighbours, which compressed/
  // blurred the texture on travelled dune grains while floor grains - whose
  // adv equals their position - stayed sharp: inconsistent grain scale.)
  float groove = 1.0;
  float2 advBase = (i.adv.x < 0.5 && i.adv.y < 0.5) ? i.gridF : i.adv;
  float2 mPix = advBase + i.erel * radii;
  mPix.x += i.vel * (1.0 - i.occ) * 2.0; // velocity-aligned texture offset for flowing grains
  mPix += i.texOff * 0.5; // velocity-integrated texture offset (accumulated in sim)
  // Baked grain atlas (albedo tone + groove AO + dome normal), sampled with
  // hardware mipmapping in material space: photographic grain detail that
  // travels with the grain, replacing per-cell tone terms.
  {
    // Keep the normal map fixed on each dry grain as it slides and falls.
    float2 grainUV = i.adv + i.erel * radii + float2(i.seed & 63u, i.seed >> 6);
    if (iTime.z > 0) grainUV *= 2.15;
    float4 atlas = SandAtlas.Sample(SandSamp, (dry ? grainUV : mPix) / 96.0);
    float tone = (0.78 + 0.45 * atlas.r) * (0.66 + 0.50 * atlas.g);
    if (snow) tone = (0.90 + 0.18 * atlas.r) * (0.86 + 0.22 * atlas.g);
    albedo *= tone;
    float3 nAtlas = normalize(float3((atlas.b * 2.0 - 1.0) * 1.4, (atlas.a * 2.0 - 1.0) * 1.4, 0.60));
    groove = snow ? saturate((atlas.g - 0.55) / 0.45) : saturate((atlas.g - 0.62) / 0.38);
    if (dry) {
      // Rotate local microfacets with the grain and vary their roughness.
      float2 facet = float2(ca * nAtlas.x - sa * nAtlas.y, sa * nAtlas.x + ca * nAtlas.y);
      float roughness = lerp(0.28, 0.49, hashf(i.seed ^ 0x53a29u));
      if (iTime.z > 0) roughness += 0.19;
      n = normalize(lerp(n, float3(facet, nAtlas.z), roughness));
    } else {
      n = normalize(lerp(n, nAtlas, 0.80 * (0.35 + 0.65 * exposure)));
    }
  }

  // Face-scale patterns now live in the splat layer (it is the primary surface):
  // slip-face grain-flow tongues (lee of crest) and wind ripples (windward).
  if (!snow) {
    float cxp = i.gridF.x;
    float2 flowUV = float2(dot(mPix, float2(0.7071, 0.7071)), dot(mPix, float2(0.7071, -0.7071)));
    float surface = exposure * (1.0 - i.shading.y);
    float slipM = smoothstep(iSandGrid.z, iSandGrid.z + 60.0, cxp) * surface;
    float tongue = vnoise(float2(flowUV.x * 0.30, flowUV.y * 0.025));
    albedo *= 1.0 + (tongue - 0.5) * 0.35 * slipM;
    float dep2 = vnoise(float2(flowUV.x * 0.045, flowUV.y * 0.006));
    albedo *= lerp(float3(1.0, 1.0, 1.0), float3(0.86, 0.78, 0.70), smoothstep(0.52, 0.85, dep2) * slipM * 0.8);
    float ripM = (1.0 - smoothstep(iSandGrid.z - 60.0, iSandGrid.z, cxp)) * surface;
    float phase = mPix.x * 1.13 + vnoise(mPix * 0.03) * 7.0;
    if (uwMode > 0.5) {
      albedo *= 1.0 + sin(phase) * 0.13 * ripM;
    } else {
      // Tilt the grain normal across wind ripples. Keep detached grains round.
      float relief = ripM * smoothstep(0.25, 0.75, i.occ);
      n = normalize(n + float3(-0.32 * cos(phase), 0, 0) * relief);
    }
    // wind streaks: elongated along-wind tonal bands on flats / windward face
    float wstreak = vnoise(float2(mPix.x * 0.02, mPix.y * 0.35));
    albedo *= 1.0 + (wstreak - 0.5) * 0.18 * (1.0 - slipM) * surface;
  }

  float3 L = normalize(float3(-0.36 + iTweakB.x, 0.86 + iTweakB.y, 0.36));
  if (uwMode <= 0.5) L = desertSun(iTweakB.xy);
  float diff = max(dot(n, L), 0.0);
  float wrap = pow(diff * 0.5 + 0.5, 1.6);
  float3 amb = lerp(float3(0.34, 0.22, 0.11), float3(0.32, 0.38, 0.50), n.y * 0.5 + 0.5);
  float3 lit;
  if (uwMode <= 0.5) {
    albedo *= i.mineral.rgb;

    // Only settled grains inherit the dune normal. Keep airborne grains
    // independent of the height field directly below them.
    // Sample the distance field inside the pile. A column maximum would
    // let a single falling grain cast a stripe down the entire dune.
    // Chamfer distances are stored in half cells.
    float depth = distA * 0.5;
    float radius = 14.0 + min(depth * 0.72, 128.0);
    float2 probe = i.gridF - float2(0, radius * 0.65);
    float2 dx = float2(radius, 0);
    float left = distBilinear(probe - dx, dim) * 0.5;
    float right = distBilinear(probe + dx, dim) * 0.5;
    float slope = clamp((right - left) / (2.0 * radius), -1.0, 1.0);
    float settled = smoothstep(0.25, 0.75, i.occ) * (1.0 - i.shading.y);
    float band = settled * exp(-depth * 0.006);
    float3 face = normalize(float3(-1.35 * slope, 1.0, 0.0));
    float sun = lerp(0.49, saturate(dot(face, L)), band);
    // Estimate how much sky the two sides of a hollow block together.
    float center = distBilinear(probe, dim) * 0.5;
    float hollow = saturate((min(left, right) - center) / radius);
    float sky = lerp(0.32, 1.0, exp(-depth * 0.012)) * (1.0 - 0.65 * hollow * band);
    float3 bounce = float3(0.255, 0.155, 0.10) * (1.0 - 0.45 * n.y);
    float3 skylight = float3(0.22, 0.315, 0.48) * (0.70 + 0.30 * n.y) * sky;
    // Longer atmospheric path at grazing angles warms the key light.
    float lowSun = lowSunWeight(L);
    float3 sunlight = lerp(float3(1.20, 1.05, 0.82), float3(1.55, 0.69, 0.26), lowSun);
    skylight *= lerp(float3(1, 1, 1), float3(0.60, 0.62, 0.82), lowSun);
    if (snow) {
      bounce = float3(0.20, 0.24, 0.30) * (1.0 - 0.45 * n.y);
      skylight = float3(0.30, 0.38, 0.52) * (0.70 + 0.30 * n.y) * sky;
      sunlight = lerp(float3(1.10, 1.14, 1.22), float3(1.30, 1.02, 0.78), lowSun);
    }
    // Occlude the key and quartz highlight together, retaining sky fill.
    float visibility = 1.0 - i.shading.x * (0.46 + 0.20 * i.shading.y);
    // Dense strands get less direct light than isolated grains. Sample the
    // continuous distance field so the transition survives cell crossings.
    float streamCore = smoothstep(0.5, 5.0, depth);
    float airborneSun = lerp(0.84, 0.35, streamCore);
    float ridge = lerp(1.0, i.shading.z, max(band, i.shading.y));
    sun = lerp(sun, airborneSun, i.shading.y) * visibility * ridge;
    float3 direct = sunlight * wrap * sun * (1.0 - 0.45 * hollow * band);
    // Approximate contact darkening where packed rims meet atlas grooves.
    float rim = smoothstep(0.50, 1.04, d);
    float contact = settled * (0.33 * rim + 0.25 * (1.0 - groove));
    // Warm diffuse fill in packed layers approximates light scattered by
    // adjacent grains. Leave the deepest crevices and loose grains unfilled.
    float3 scatter = float3(0.19, 0.135, 0.085) * settled * (1.0 - rim) * groove;
    lit = albedo * ((bounce + skylight + scatter) * (1.0 - contact)
                    + direct * 1.49 * (1.0 - 0.45 * contact));

    // Broad frosted highlights with a tighter lobe on pale quartz.
    float3 H = normalize(L + float3(0, 0, 1));
    float nh = saturate(dot(n, H));
    float frost = 0.035 * pow(nh, 14.0) + i.mineral.a * 1.15 * pow(nh, 72.0);
    lit += sunlight * 0.85 * frost * exposure * sun * (1.0 - contact);
    if (iTime.z > 0) {
      // A tabletop key, cool fill and thin backlight on exposed facets.
      // Short probes follow a small heap even when its base is close to air.
      // Widen the slope filter toward the base to roll the highlight
      // across the pile instead of splitting it into two flat triangles.
      float x = i.gridF.x;
      float height = (profileHeight(x - 2.0, dim) + 2 * profileHeight(x, dim)
                    + profileHeight(x + 2.0, dim)) * 0.25 + 1 - iTime.z;
      float span = clamp(10 + 0.92 * (height - i.gridF.y + iTime.z), 10, 46);
      float gradient = 0;
      [unroll] for (int tap=1; tap<=4; ++tap) {
        float dx = span * (tap + 0.5) / 4.5;
        gradient += (profileHeight(x+dx, dim) - profileHeight(x-dx, dim)) / (8.0 * dx);
      }
      // A vertical column has two discontinuities in its height profile.
      // Blend distance-field side normals in where the profile is steep.
      if (iTime.w == 0.5) {
        float side = 0;
        [unroll] for (int j=1; j<=4; ++j) {
          float2 stepX = float2(j*3,0);
          side += (distBilinear(i.gridF+stepX, dim) - distBilinear(i.gridF-stepX, dim)) / (12.0*j);
        }
        gradient = lerp(clamp(gradient,-0.8,0.8), 0.43*side, smoothstep(5,24,height));
      }
      float3 bed = normalize(float3(-gradient, 0.83, 0.45 + span * 0.014));
      float key = lerp(saturate(dot(bed,L)), 0.80, i.shading.y);
      float packing = saturate(i.occ * 1.45) * (1.0 - i.shading.y);
      // Projected neighbor cover attenuates the key. Contact is strongest
      // in grooves on the shaded side of a grain, fading below a pixel.
      float cover = i.shading.x;
      float detail = 1.0 / (1.0 + footprint * footprint);
      float recess = saturate(1.0 - groove);
      float seam = detail * (0.38 * rim + 0.48 * recess) * (1.0 - 0.6 * diff);
      float occlusion = exp2(-1.10 * cover) * (1.0 - seam * (0.35 + 0.65 * packing));
      float3 fill = float3(0.14,0.18,0.25) + float3(0.13,0.075,0.031) * (1.0 - n.y);
      float3 keyColor = float3(1.40,1.26,1.10);
      if (snow) {
        fill = float3(0.18,0.22,0.30) + float3(0.06,0.08,0.12) * (1.0 - n.y);
        keyColor = float3(1.22,1.28,1.38);
      }
      float back = pow(saturate(dot(n, normalize(float3(-L.x,0.55,0.12)))), 5.0);
      // Approximate shallow multiple scattering. Optical path grows at
      // grazing angles. Shorter wavelengths decay faster through the bed.
      // The distance field also sees the underside of the table. Use
      // overhead thickness to keep the base out of the thin surface layer.
      float overburden = max(0, height + iTime.z - i.gridF.y);
      float path = max(depth, 0.55 * overburden) / max(0.32, key);
      float penetration = exp2(-0.065 * path);
      key *= lerp(1.0, 0.62 + 0.59 * penetration, packing);
      float3 through = exp2(-path * (snow ? float3(0.10,0.14,0.22) : float3(0.17,0.29,0.46)));
      float3 diffuse = albedo * (fill * (1 - 0.25 * packing)
                       + keyColor * key * ridge * (0.21 + 1.25 * diff) * occlusion);
      float3 scatterColor = snow ? lerp(albedo, float3(0.58,0.68,0.82), 0.55)
                                 : lerp(albedo, float3(0.44,0.287,0.151), 0.74);
      float3 indirect = scatterColor * (fill + keyColor * key * (0.52 + 0.27 * through))
                      * (1 - 0.27 * seam) * lerp(0.55, 1.0, ridge);
      lit = lerp(diffuse, indirect, packing * (0.38 + 0.34 * cover));
      float quartz = saturate(i.mineral.a);
      float translucency = (0.06 + 0.23 * quartz) * (1.0 - diff) * (1.0 - 0.55 * seam);
      lit += albedo * through * keyColor * key * ridge * translucency * (1 - 0.5 * cover);
      lit += (keyColor * 0.45 * frost * key * ridge + float3(0.30,0.25,0.19) * back) * exposure * occlusion;
      lit *= lerp(1.0, 0.74, i.shading.y);
      if (i.mineral.a > 0.0) {
        float glint = quartzGlint(i.seed, ang, H, footprint);
        float mask = exposure * key * ridge * occlusion * (1 - rim) / i.stretch;
        lit += float3(1.0, 0.96, 0.86) * 1.45 * i.mineral.a * glint * mask;
      }
      if (iTime.w > 0) {
        float wet = saturate(iTweakA.z);
        lit *= lerp(float3(1,1,1), float3(0.55,0.48,0.42), wet);
        lit += wet * keyColor * pow(nh, 42.0) * 0.36 * exposure * key * occlusion;
      }
      if (iTime.w > 0 && iTime.y > 0) {
        // Dust also passes in front of the visible surface. Attenuate
        // the foreground contribution inside tightly packed regions.
        float tau = impactDust(i.gridF, int2(dim));
        float veil = (1 - exp(-tau * 0.60)) * exp2(-depth * 0.42);
        lit = lerp(lit, snow ? float3(0.82,0.88,0.95) : float3(0.55,0.36,0.19), 0.38 * veil);
      }
      lit *= 0.49 + 0.51 * smoothstep(0.0, 4.0, i.gridF.y - iTime.z);
    }
    // Compress bright facets without clipping their hue.
    float peak = max(lit.r, max(lit.g, lit.b));
    float excess = max(peak - 0.78, 0.0);
    lit *= (peak - excess + excess / (1.0 + excess / 0.22)) / max(peak, 1e-5);
  } else {
    lit = albedo * (amb * 1.15 + float3(1.18, 1.04, 0.84) * wrap * 0.72);
    float cy = i.gridF.y;
    float depthBelow = max(dim.y * 0.92 - cy, 0.0);
    float ca2 = caustic(mPix * 0.08, iTime.x) * 1.1 + caustic(mPix * 0.22 + 31.0, iTime.x * 1.35) * 0.7;
    ca2 *= exp(-depthBelow * 0.002) * (0.35 + 0.65 * exposure);
    // Caustics dance on the bed, not on grains falling through the water
    // column (isolated splats have low occupancy) - prevents white blowout.
    lit += float3(0.85, 0.95, 0.90) * min(ca2, 0.7) * 0.8 * (0.15 + 0.85 * i.occ);
    float3 absorb = exp(-depthBelow * float3(0.0025, 0.0012, 0.0007));
    lit *= absorb;
    float fog2 = 1.0 - exp(-depthBelow * 0.002);
    lit = lerp(lit, float3(0.03, 0.20, 0.30) * (0.4 + 0.6 * absorb.g), fog2 * 0.20);
  }
  return float4(pow(max(lit, 0.0), 1.0 / 2.2), alpha);
}

