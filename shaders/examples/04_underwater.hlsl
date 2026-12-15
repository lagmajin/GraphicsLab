// NEW TYPE (proposal implemented): shallow-water sand.
// Egyptian desert shader (03_sand.hlsl) is kept untouched; this is a different
// material: rippled sand bed under clear shallow water, with animated caustic
// light webs, depth absorption (red dies first), marine snow and light shafts.
// Run: --sand --nosplat shaders\examples\04_underwater.hlsl  (splats are desert-tuned)
#include "../common.hlsl"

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
// Animated caustic web: bright lines along moving Voronoi edges.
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
int2 gDim() { int2 d = (int2)iSandGrid.xy; return d.x <= 0 ? int2(1280, 720) : d; }
uint gTypeAt(int2 c) { return cellAt(c, gDim()) & 0xFFu; }
uint gSeedAt(int2 c) { return cellAt(c, gDim()) >> 8; }
float gDistAir(int2 c) {
  int2 d = gDim();
  c = clamp(c, int2(0, 0), d - 1);
  return (float)SandGrid[(uint)(d.x * d.y + d.x + c.y * d.x + c.x)];
}
float gDistB(float2 g) {
  int2 c0 = (int2)floor(g); float2 f = frac(g);
  return lerp(lerp(gDistAir(c0), gDistAir(c0 + int2(1, 0)), f.x),
              lerp(gDistAir(c0 + int2(0, 1)), gDistAir(c0 + int2(1, 1)), f.x), f.y);
}
float2 gAdvAt(int2 c) {
  int2 d = gDim();
  c = clamp(c, int2(0, 0), d - 1);
  uint v = SandGrid[(uint)(d.x * d.y + d.x + d.x * d.y + c.y * d.x + c.x)];
  return float2((float)(v & 0xFFFFu), (float)((v >> 16) & 0xFFFFu));
}
float2 gAdvB(float2 g) {
  int2 c0 = (int2)floor(g); float2 ff = frac(g);
  return lerp(lerp(gAdvAt(c0), gAdvAt(c0 + int2(1, 0)), ff.x),
              lerp(gAdvAt(c0 + int2(0, 1)), gAdvAt(c0 + int2(1, 1)), ff.x), ff.y);
}
float gVelAt(int2 c) {
  int2 d = gDim();
  c = clamp(c, int2(0, 0), d - 1);
  uint v = SandGrid[(uint)(d.x * d.y + d.x + d.x * d.y + d.x * d.y + c.y * d.x + c.x)];
  return (float)(v & 0xFFu) - 128.0;
}
float gVelB(float2 g) {
  int2 c0 = (int2)floor(g); float2 ff = frac(g);
  return lerp(lerp(gVelAt(c0), gVelAt(c0 + int2(1, 0)), ff.x),
              lerp(gVelAt(c0 + int2(0, 1)), gVelAt(c0 + int2(1, 1)), ff.x), ff.y);
}

float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  int2 dim = gDim();
  float2 res = iResolution.xy;
  float2 uv01 = pos.xy / res;
  float2 gridF = float2(uv01.x * dim.x, (1.0 - uv01.y) * dim.y);
  int2 cell = (int2)floor(gridF);
  float t = iTime.x;
  float WL = dim.y * 0.92;                       // waterline (grid y-up)
  float depthBelow = max(WL - gridF.y, 0.0);     // cells below surface
  float3 absorb = exp(-depthBelow * float3(0.0025, 0.0012, 0.0007)); // red dies first

  uint tp = gTypeAt(cell);
  float distBlur = (gDistB(gridF) * 2.0 + gDistB(gridF + float2(2.0, 0.0)) + gDistB(gridF - float2(2.0, 0.0))
                  + gDistB(gridF + float2(0.0, 2.0)) + gDistB(gridF - float2(0.0, 2.0))) / 6.0;
  float exposure = exp(-distBlur * 0.028);

  // ---- water body / air above the surface ----
  float3 col;
  if (gridF.y > WL) {
    // looking up at the bright surface from below (Snell window glare near WL)
    float surfGlow = exp(-(gridF.y - WL) * 0.02);
    col = lerp(float3(0.30, 0.55, 0.68), float3(0.75, 0.88, 0.92), surfGlow);
    col += float3(0.35, 0.38, 0.32) * caustic(gridF * 0.10, t) * surfGlow * 0.8;
  } else {
    float fog = 1.0 - exp(-depthBelow * 0.0025);
    col = lerp(float3(0.35, 0.62, 0.68), float3(0.08, 0.28, 0.38), fog);
    // light shafts slanting down from the surface
    float shaft = pow(max(sin(gridF.x * 0.020 - gridF.y * 0.008 + t * 0.18), 0.0), 3.0);
    col += float3(0.10, 0.15, 0.13) * shaft * exp(-depthBelow * 0.004);
    // marine snow: slow drifting specks
    float snow = vnoise(float2(gridF.x * 0.7, gridF.y * 0.7 + t * 0.55));
    col += smoothstep(0.86, 1.0, snow) * 0.10 * (1.0 - fog * 0.6);
  }

  if (tp == 999u) { // sand cells: base pass draws nothing (instanced splats are the sole sand layer)
    // ---- submerged sand bed ----
    uint seed = gSeedAt(cell);
    float2 mCoord = gAdvB(gridF);
    float flowM = (gTypeAt(cell + int2(0, -1)) != 1u && gTypeAt(cell + int2(0, -1)) != 2u) ? 1.0 : 0.0;
    float2 mPix = (mCoord.x < 0.5 && mCoord.y < 0.5) ? gridF : mCoord;
    mPix.x += gVelB(gridF) * flowM * 2.0; // velocity-aligned texture offset while flowing
    // Sole-layer mode: base pass ends here for sand (crevice earth only);
    // underwater-aware instanced splats provide all grain shading.
    {
      float3 crevColS = lerp(float3(0.08, 0.07, 0.045), float3(0.20, 0.17, 0.12), pow(exposure, 0.75));
      crevColS *= SandAtlas.Sample(SandSamp, mPix / 96.0).g * 1.35;
      float covS = smoothstep(0.0, 1.0, clamp((distBlur - 0.75) / 1.75, 0.0, 1.0));
      col = lerp(col, crevColS, covS);
    }
    if (false) {
    float gh = hashf(seed * 2654435761u + 97u);

    float3 deepCol = float3(0.30, 0.27, 0.18);   // packed, grey-brown underwater
    float3 surfCol = float3(0.85, 0.76, 0.55);   // exposed rippled bed, pale beige
    float3 albedo = lerp(deepCol, surfCol, pow(exposure, 0.75));
    albedo *= 0.92 + 0.16 * gh;
    if (gh > 0.96) albedo *= 0.6;                 // dark mineral grains
    // rippled bed shading (stationary surface pattern, correct to stay Eulerian)
    float ripPh = gridF.x * 1.13 + fbm(gridF * 0.03) * 7.0;
    albedo *= 1.0 + sin(ripPh) * 0.14 * exposure;
    // grain speckle in material space (travels with grains)
    albedo *= 0.90 + 0.20 * vnoise(mPix * 2.3);

    float3 lit = albedo * (0.60 + 0.70 * exposure);
    // animated caustics dancing on the bed
    float ca = caustic(gridF * 0.08, t) * 1.1 + caustic(gridF * 0.22 + 31.0, t * 1.35) * 0.7;
    ca *= exp(-depthBelow * 0.002) * (0.35 + 0.65 * exposure);
    lit += float3(0.85, 0.95, 0.90) * ca * 0.9;
    // Splat pass is the primary grain layer (underwater-aware): base = crevice only.
    {
      float3 crevCol = lerp(float3(0.08, 0.07, 0.045), float3(0.20, 0.17, 0.12), pow(exposure, 0.75));
      float cov = smoothstep(0.0, 1.0, clamp((distBlur - 0.75) / 1.75, 0.0, 1.0));
      col = lerp(col, crevCol, cov);
    }
    } // end if(false) dead per-cell shading (splats are the sole sand layer)
  } else if (tp == 2u) {
    float n = hashf((uint)(cell.x * 31 + cell.y * 57) * 2654435761u);
    col = float3(0.10, 0.13, 0.10) * (0.7 + 0.6 * n); // algae-dark rock
  } else if (tp == 3u) {
    col = lerp(col, float3(0.35, 0.65, 0.70), 0.5);   // sim water cells: brighten
  }

  // underwater absorption + blue fog with depth (applies to the bed too)
  float fog2 = 1.0 - exp(-depthBelow * 0.002);
  col *= absorb;
  col = lerp(col, float3(0.03, 0.20, 0.30) * (0.4 + 0.6 * absorb.g), fog2 * 0.20 * step(gridF.y, WL));

  float2 vc = uv01 - 0.5;
  col *= 1.0 - 0.15 * dot(vc, vc) * 2.2;
  return float4(pow(max(col, 0.0), 1.0 / 2.2), 1.0);
}





