// Dry sand background, impact dust and packed crevices. Individual grains
// are drawn over this pass by splat.hlsl.
#include "../common.hlsl"
#include "../desert_light.hlsli"

uint cellAt(int2 c, int2 dim) {
  if (c.x < 0 || c.y < 0 || c.x >= dim.x || c.y >= dim.y) return 2u;
  return SandGrid[(uint)(c.y * dim.x + c.x)];
}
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
float fbm(float2 p) {
  float v = 0.0, amp = 0.55;
  for (int k = 0; k < 4; ++k) { v += amp * vnoise(p); p = p * 2.03 + 17.7; amp *= 0.5; }
  return v;
}
int2 gDim() { int2 d = (int2)iSandGrid.xy; return d.x <= 0 ? int2(1280, 720) : d; }
uint gTypeAt(int2 c) { return cellAt(c, gDim()) & 0xFFu; }
// Distance-to-air (half-cells, 0 = at air/water interface), sim-computed.
float gDistAir(int2 c) {
  int2 d = gDim();
  c = clamp(c, int2(0, 0), d - 1);
  return (float)SandGrid[(uint)(d.x * d.y + d.x + c.y * d.x + c.x)];
}
float gDistB(float2 g) {
  int2 c0 = (int2)floor(g); float2 ff = frac(g);
  return lerp(lerp(gDistAir(c0), gDistAir(c0 + int2(1, 0)), ff.x),
              lerp(gDistAir(c0 + int2(0, 1)), gDistAir(c0 + int2(1, 1)), ff.x), ff.y);
}
// SandFrame appends a 1:4 optical depth grid after the six full-size
// fields and column heights. The host leaves iTime.y zero without dust.
float dustAt(int2 p, int2 dim) {
  int2 size = dim / 4;
  p = clamp(p, int2(0, 0), size - 1);
  return asfloat(SandGrid[6 * dim.x * dim.y + dim.x + p.y * size.x + p.x]);
}

float impactDust(float2 grid, int2 dim) {
  float2 g = grid * 0.25 - 0.5;
  int2 p = int2(floor(g));
  float2 f = frac(g);
  return lerp(lerp(dustAt(p, dim), dustAt(p + int2(1, 0), dim), f.x),
              lerp(dustAt(p + int2(0, 1), dim), dustAt(p + int2(1, 1), dim), f.x), f.y);
}

// A seamless backdrop and a matte tabletop. Project the supported pile
// profile along the key direction, softening with distance from contact.
float3 studioBackdrop(float2 p, float3 L) {
  float floorY = iTime.z;
  float2 q = p - float2(iSandGrid.x * 0.5, floorY);
  float halo = exp(-dot((q + float2(38,-44)) / 100, (q + float2(38,-44)) / 100));
  float3 back = lerp(float3(0.004,0.005,0.009), float3(0.058,0.071,0.089), halo);
  float3 table = lerp(float3(0.070,0.063,0.056), float3(0.18,0.152,0.118), halo);
  float edge = 1.0 - smoothstep(-1.0, 17.0, q.y);
  if (edge > 0) {
    int2 dim = gDim();
    int base = dim.x * dim.y;
    float z = abs(q.y);
    float occlusion = 0, shadow = 0;
    // Trace back from the tabletop to the pile cross-section. Integrate
    // over a finite emitter so the shadow broadens away from its base.
    float travel = max(0.0, -q.y) / max(0.08, L.z * 0.42);
    float penumbra = 0.6 + travel * 0.16;
    [unroll] for (int j = -6; j <= 6; ++j) {
      float sx = p.x - 0.5 + travel * L.x + j * penumbra / 4.0;
      int x = clamp(int(sx), 0, dim.x - 2);
      float height = lerp(float(int(SandGrid[base+x])), float(int(SandGrid[base+x+1])), frac(sx)) + 1 - floorY;
      shadow += smoothstep(-penumbra, penumbra, height - travel * L.y)
              * saturate(height) * (7 - abs(j)) / 49.0;
    }
    shadow *= 1.0 - smoothstep(0.0, 1.6, q.y);
    [unroll] for (int k=-4; k<=4; ++k) {
      float u = clamp(p.x - 0.5 + k * (0.9 + z * 0.28), 0.0, float(dim.x-1));
      int x = min(int(u), dim.x-2);
      float h = lerp(float(int(SandGrid[base+x])), float(int(SandGrid[base+x+1])), u-x);
      occlusion += saturate((h + 1 - floorY) / 4.0) / 9.0;
    }
    table *= (1.0 - 0.72 * shadow) * (1.0 - 0.90 * occlusion * exp(-z * 0.34));
    table *= 0.92 + 0.16 * vnoise(p * float2(0.8,4.0));
  }
  return lerp(back, table, edge);
}

float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  int2 dim = gDim();
  float2 res = iResolution.xy;
  float2 uv01 = pos.xy / res;
  float2 gridF = float2(uv01.x * dim.x, (1.0 - uv01.y) * dim.y);
  if (iResolution.z > 0.0) {
    gridF = iMouse.zw + float2(uv01.x, 1.0 - uv01.y) * iResolution.zw;
    uv01 = float2(gridF.x / dim.x, 1.0 - gridF.y / dim.y);
  }
  int2 cell = (int2)floor(gridF);
  float t = iTime.x;

  float3 L = desertSun(iTweakB.xy);
  float lowSun = lowSunWeight(L);
  float3 zenith = lerp(float3(0.20, 0.36, 0.58), float3(0.095, 0.14, 0.29), lowSun);
  float3 haze = lerp(float3(0.62, 0.48, 0.29), float3(1.0, 0.37, 0.105), lowSun);
  float3 col = lerp(zenith, haze, pow(uv01.y, lerp(1.35, 0.90, lowSun)));
  // Map the projected direction to the visible sky, keeping the halo circular.
  float2 sunUV = float2(0.5 + 0.495 * L.x / length(L.xz), 0.80 - 0.745 * L.y);
  float2 sd = (uv01 - sunUV) * float2(res.x / res.y, 1.0);
  float r2 = dot(sd, sd);
  float3 glow = lerp(float3(1.0, 0.85, 0.58), float3(1.0, 0.50, 0.16), lowSun);
  col += glow * (0.54 * exp(-r2 * 1250.0) + (0.08 + 0.25 * lowSun) * exp(-r2 * 24.0));
  if (iTime.z > 0) col = studioBackdrop(gridF,L);
  // Light is scattered where falling grains actually struck the surface.
  // Break up the plume with two scales of wind-advected noise.
  if (iTime.y > 0.0) {
    float tau = impactDust(gridF, dim);
    if (tau > 0.001) {
      float2 drift = gridF - float2(23.0, 9.0) * t;
      float density = tau * (0.48 + fbm(drift * float2(0.07, 0.10)));
      float3 fines = lerp(float3(0.92, 0.70, 0.43), float3(1.0, 0.51, 0.19), lowSun);
      col = lerp(col, fines, (iTime.z > 0 ? 0.24 : 0.64) * (1.0 - exp(-density * 1.5)));
    }
  }

  uint tp = gTypeAt(cell);

  if (tp == 2u && cell.y >= iTime.z) {
    int bs = 27;
    int2 bc = int2(cell.x / bs, cell.y / bs);
    int2 bl = int2(cell.x % bs, cell.y % bs);
    float bh = hash2i(bc * 7 + 3);
    float mortar = (bl.x == 0 || bl.y == 0) ? 0.5 : 1.0;
    float bevel = 0.0;
    if (gTypeAt(cell + int2(0, 1)) == 0u) bevel += 0.5;
    if (gTypeAt(cell + int2(-1, 0)) == 0u) bevel += 0.25;
    if (gTypeAt(cell + int2(0, -1)) == 0u) bevel -= 0.15;
    if (gTypeAt(cell + int2(1, 0)) == 0u) bevel -= 0.1;
    float stoneN = fbm(float2(pos.xy) * 0.06);
    float3 wallCol = lerp(float3(0.075, 0.075, 0.085), float3(0.17, 0.17, 0.19), bh);
    wallCol *= (0.6 + 0.8 * stoneN) * mortar;
    col = wallCol + bevel * 0.16;
  } else if (tp == 3u) {
    int depth = 0;
    for (int y = cell.y + 1; y < dim.y && depth < 48; ++y) {
      if (gTypeAt(int2(cell.x, y)) != 3u) break;
      depth++;
    }
    float surf = (gTypeAt(cell + int2(0, 1)) != 3u) ? 1.0 : 0.0;
    float ca = fbm(gridF * 0.22 + float2(t * 0.55, t * 0.18));
    col = lerp(float3(0.10, 0.34, 0.44), float3(0.015, 0.10, 0.18), clamp((float)depth * 0.07, 0.0, 1.0));
    col += pow(max(ca - 0.25, 0.0), 2.0) * 0.35 * (1.0 - clamp((float)depth * 0.05, 0.0, 0.8));
    if (surf > 0.5) {
      float wave = vnoise(float2(gridF.x * 0.6 - t * 2.2, 3.7));
      col += float3(0.35, 0.45, 0.45) * smoothstep(0.55, 0.95, wave) * 0.7 + 0.12;
    }
  } else if (tp == 1u || (iTime.z > 0 && tp == 0u)) {
    // Shade cracks over packed sand without filling the gaps in free fall.
    float depth = gDistB(gridF - 0.5);
    float packedWeight = smoothstep(2.0, 6.0, depth);
    float3 earth = lerp(float3(0.092, 0.051, 0.027), float3(0.21, 0.135, 0.071), exp(-depth * 0.032));
    if (iTime.z > 0) {
      // The interpolated distance already falls to zero in air.
      // A separate binary cell mask cuts moving squares into the silhouette.
      float compact = smoothstep(0.8, 3.8, depth);
      packedWeight = max(compact, packedWeight);
      earth = float3(0.091,0.055,0.029) * (0.84 + 0.32 * vnoise(gridF * 5));
    }
    col = lerp(col, earth, packedWeight);
  }

  // The collider uses the same centre and radius as the MPM grid solve.
  if (iTime.w > 1 && gridF.y >= iTime.z) {
    float radius = iTime.w - 1;
    float2 delta = gridF - float2(dim.x*0.5, iTime.z);
    float edge = radius - length(delta);
    float2 normal = delta / max(length(delta), 0.001);
    float key = saturate(dot(normal, normalize(L.xy)));
    float bevel = exp2(-abs(edge)*1.8);
    float3 slate = float3(0.060,0.071,0.082) * (0.62 + 0.48*key + 0.13*vnoise(gridF*3));
    slate += bevel*(0.025 + 0.24*key);
    slate *= 0.45 + 0.55*smoothstep(0, 4, delta.y);
    col = lerp(col, slate, smoothstep(-0.16,0.16,edge));
  }
  float2 vc = (iTime.z > 0 ? pos.xy / res : uv01) - 0.5;
  col *= 1.0 - 0.18 * dot(vc, vc) * 2.2;
  col += (hashf((uint)(pos.x) * 12345u ^ (uint)pos.y * 6789u) - 0.5) * (iTime.z > 0 ? 0.0016 : 0.012);
  return float4(pow(max(col, 0.0), 1.0 / 2.2), 1.0);
}
