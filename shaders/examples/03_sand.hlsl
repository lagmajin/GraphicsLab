// Sand coloring v6 (production approach):
//  - Sim side computes a distance-to-air field (appended after cells+heights).
//    The shader turns it into "exposure": how much a grain sees the outside.
//    Mass shading (palette by exposure, surface-band light) is driven by that
//    continuous field, so the pile reads as ONE deposited mass.
//  - Grain identity comes from the per-particle seed transported by the sim
//    (swap moves the whole cell), NOT from screen-space noise. Texture follows
//    the grains while flowing; almost nothing swims.
// Run with --sand.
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
// Worley/Voronoi grain: irregular polygonal grains (breaks the square cell look).
// Outputs F1/F2 squared distances, vector to nearest grain centre, and its hash.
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
int2 gDim() { int2 d = (int2)iSandGrid.xy; return d.x <= 0 ? int2(1280, 720) : d; }
uint gTypeAt(int2 c) { return cellAt(c, gDim()) & 0xFFu; }
uint gSeedAt(int2 c) { return cellAt(c, gDim()) >> 8; }
int gTopH(int x) {
  int2 d = gDim();
  x = clamp(x, 0, d.x - 1);
  uint h = SandGrid[(uint)(d.x * d.y + x)];
  return h == 0xFFFFFFFFu ? -1 : (int)h;
}
float gTopSmooth(int x) {
  return ((float)gTopH(x - 2) + 2.0 * (float)gTopH(x - 1) + 3.0 * (float)gTopH(x)
        + 2.0 * (float)gTopH(x + 1) + (float)gTopH(x + 2)) / 9.0;
}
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
// Advected material coordinate transported with the grain (packed spawn x|y<<16).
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
  // Blowing sand streaming off the crest to the lee side: a soft, low-frequency
  // dust plume (replaces the old high-frequency streaks that looked like scratches).
  {
    int surfY = gTopH(cell.x);
    float above = (float)cell.y - (float)surfY;
    float crestSide = (float)cell.x - iSandGrid.z; // >0 = lee (downwind) side
    float crestD = abs(crestSide);
    float band = smoothstep(240.0, 20.0, crestD) * smoothstep(36.0, 3.0, above) * step(0.0, above)
               * lerp(0.15, 1.0, smoothstep(-20.0, 60.0, crestSide)); // elongated downwind volume
    if (band > 0.01) {
      // strongly stretched along the wind, drifting downwind: soft dust volume
      float plume = fbm(float2(crestSide * 0.006 - t * 0.55, gridF.y * 0.045));
      float dust = smoothstep(0.42, 0.85, plume) * band;
      col = lerp(col, float3(0.62, 0.47, 0.26), dust * 0.45);
    }
  }

  uint tp = gTypeAt(cell);

  if (tp == 2u) {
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
  } else if (tp == 999u) { // sand cells: base pass draws nothing (instanced splats are the sole sand layer)
    // ---------- exposure from sim distance field ----------
    // Bilinear distance field: exposure varies continuously across cell borders
    // (per-cell values were a main cause of the square-cell look).
    float distA = (gDistB(gridF) * 2.0 + gDistB(gridF + float2(2.0, 0.0)) + gDistB(gridF - float2(2.0, 0.0))
                 + gDistB(gridF + float2(0.0, 2.0)) + gDistB(gridF - float2(0.0, 2.0))) / 6.0;
    float exposure = exp(-distA * 0.028);            // 1 at interface -> 0 deep inside
    // Flowing grain? (unsupported from below) -> grid-space texture fades out,
    // seed-anchored detail (which travels with the grain) takes over. This is
    // the anti-swimming advection approximation for a CA grid.
    float flowM = (gTypeAt(cell + int2(0, -1)) != 1u && gTypeAt(cell + int2(0, -1)) != 2u) ? 1.0 : 0.0;
    // Material (advected) coordinates: grain texture sampled here travels with
    // the grain. Fallback to grid coords when uninitialized (0,0).
    float2 mCoord = gAdvAt(cell);
    bool advOk = !(mCoord.x < 0.5 && mCoord.y < 0.5);
    if (!advOk) mCoord = gridF;
    // Per-pixel material coordinate: spawn position + within-cell offset.
    // (Sampling Voronoi at the per-cell constant mCoord made every cell flat.)
    float2 mPix = advOk ? mCoord + frac(gridF) : gridF;
  mPix.x += gVelB(gridF) * flowM * 2.0; // velocity-aligned texture offset while flowing
    // Sole-layer mode: base pass ends here for sand (crevice earth only);
    // instanced splats provide all grain shading.
    {
      float3 crevColS = lerp(float3(0.05, 0.035, 0.02), float3(0.13, 0.09, 0.045), pow(exposure, 0.75));
      crevColS *= SandAtlas.Sample(SandSamp, mPix / 96.0).g * 1.35; // baked grain groove modulation
      float covS = smoothstep(0.0, 1.0, clamp((distA - 0.75) / 1.75, 0.0, 1.0));
      col = lerp(col, crevColS, covS);
    }
    if (false) {

    // smoothed surface slope (mass-global, only matters near the surface band)
    float slopeRaw = (gTopSmooth(cell.x + 6) - gTopSmooth(cell.x - 6)) * 0.0833; // wide: softens ridge seam
    float hC = lerp(gTopSmooth(cell.x), gTopSmooth(cell.x + 1), frac(gridF.x)); // bilinear: no column steps
    float depthCells = max(hC - (float)cell.y, 0.0);

    // ---------- albedo = exposure palette x seed-anchored grain ----------
    uint seed = gSeedAt(cell);
    float gh = hashf(seed * 2654435761u + 97u);                    // grain tone (moves with grain)
    float ghQ = floor(gh * 5.0) / 4.0;                             // quantized -> stable grain value
    float3 deepCol = float3(0.45, 0.27, 0.11);                     // packed interior: rich brown
    float3 surfCol = float3(0.53, 0.33, 0.16);                     // exposed surface: golden yellow
    float3 albedo = lerp(deepCol, surfCol, pow(exposure, 0.75));
    // Bilinear seed tone: continuous across cell borders (no per-cell steps).
    float ghS;
    {
      float2 ff2 = frac(gridF);
      float h00 = hashf(gSeedAt(cell) * 2654435761u + 97u);
      float h10 = hashf(gSeedAt(cell + int2(1, 0)) * 2654435761u + 97u);
      float h01 = hashf(gSeedAt(cell + int2(0, 1)) * 2654435761u + 97u);
      float h11 = hashf(gSeedAt(cell + int2(1, 1)) * 2654435761u + 97u);
      ghS = lerp(lerp(h00, h10, ff2.x), lerp(h01, h11, ff2.x), ff2.y);
    }
    albedo *= 0.94 + 0.12 * ghS;
    if (gh > 0.96) albedo *= 0.7;                                  // sparse dark mineral grains
    if (gh < 0.003) albedo = lerp(albedo, float3(0.93, 0.86, 0.70), 0.3); // rare quartz

    // (Per-cell sub-hash and cell-local crevice removed: they caused square-cell
    // borders. Grain detail now comes from continuous Voronoi splats below,
    // sampled in material space at pixel resolution.)
    float2 lc = frac(gridF);
    // continuous modulation in grid space breaks the square cell boundaries
    // (faded while flowing: grid-space texture would swim through the stream)
    albedo *= lerp(0.85 + 0.30 * fbm(mPix * 2.9), 1.0, flowM * 0.25); // advected: barely fades
    // each grain catches light on its light-facing side
    albedo *= 1.0 + dot(lc - 0.5, -L.xy) * 0.22 * exposure;
    // mineral patch tint: large, slow grey-brown patches crossing the pile
    float patchG = fbm(mPix * 0.015);
    albedo *= lerp(float3(1.0, 1.0, 1.0), float3(0.86, 0.90, 1.08), smoothstep(0.55, 0.8, patchG) * 0.8);
    // avalanche streaks down slopes (surface band only)
    float streak = vnoise(float2(mPix.x * 0.30, mPix.y * 0.045));
    albedo *= 1.0 + (streak - 0.5) * 0.30 * exposure * clamp(abs(slopeRaw), 0.0, 1.0);

    // faint deposition strata by depth below surface (slow field, no swimming issue)
    float cellPx = res.y / (float)dim.y;
    float strata = sin(depthCells * cellPx * 0.055 + fbm(mPix * 0.02) * 4.0) * 0.5 + 0.5;
    albedo *= 0.96 + 0.08 * strata;
    // heavy-mineral laminae: dark grains concentrated in thin bands following
    // the deposition surface (visible in real dune cross-sections)
    {
      float lam = sin(depthCells * cellPx * 0.30 + fbm(gridF * 0.05) * 5.0) * 0.5 + 0.5;
      float lamBand = smoothstep(0.62, 0.95, lam);
      if (gh > 0.78) albedo *= lerp(1.0, 0.55, lamBand);
    }
    // wind-ripple banding on gentle slopes / flats (not on the slip face);
    // ripPh/ripM stay in scope for the normal perturbation below.
    float ripPh = gridF.x * 1.13 + fbm(gridF * 0.03) * 7.0;
    float ripM = exposure * (1.0 - smoothstep(0.55, 0.95, abs(slopeRaw)));
    albedo *= 1.0 + sin(ripPh) * 0.16 * ripM;

    // Windward (stoss) side: slightly darker, coarser lag layer (Egyptian ergs).
    float windwardM = smoothstep(0.10, 0.50, slopeRaw) * exposure;
    albedo *= 1.0 - 0.10 * windwardM;
    // large-scale tonal patches on the windward face too (dark lag deposits)
    float stossPatch = fbm(mPix * float2(0.006, 0.010));
    albedo *= 1.0 - smoothstep(0.55, 0.85, stossPatch) * 0.20 * windwardM;
    albedo *= 1.0 + smoothstep(0.55, 0.85, 1.0 - stossPatch) * 0.10 * windwardM;
    if (gh > 0.90) albedo *= 1.0 - 0.25 * windwardM;
    // Slip face: freshly avalanched loose sand reads brighter, with grain-flow
    // tongues elongated down the fall line.
    float slipM = smoothstep(-0.45, -0.85, slopeRaw) * exposure;
    if (slipM > 0.01) {
      float2 flowUV = float2(dot(mPix, float2(0.7071, 0.7071)), dot(mPix, float2(0.7071, -0.7071)));
      float tongue = vnoise(float2(flowUV.x * 0.30, flowUV.y * 0.025));
      albedo *= 1.0 + (tongue - 0.5) * 0.38 * slipM;
      // deposit-age patches: older avalanche lobes darker/redder, fresh ones pale
      float dep = vnoise(float2(flowUV.x * 0.045, flowUV.y * 0.006));
      albedo *= lerp(float3(1.0, 1.0, 1.0), float3(0.88, 0.80, 0.72), smoothstep(0.55, 0.85, dep) * slipM * 0.45);
      // large-scale deposit-age toning across the whole slip face (smooth, low-freq)
      float dep2 = fbm(flowUV * float2(0.012, 0.003));
      albedo *= lerp(float3(1.0, 1.0, 1.0), float3(0.86, 0.78, 0.70), smoothstep(0.52, 0.85, dep2) * slipM * 1.0);
      albedo *= lerp(float3(1.0, 1.0, 1.0), float3(1.08, 1.02, 0.92), smoothstep(0.55, 0.85, 1.0 - dep2) * slipM * 0.8);
      albedo = lerp(albedo, albedo * float3(1.10, 1.03, 0.92), slipM * 0.8);
    }

    // wetness: soft neighbour count
    float wetN = 0.0;
    for (int dy = -2; dy <= 2; ++dy)
      for (int dx = -2; dx <= 2; ++dx)
        if (gTypeAt(cell + int2(dx, dy)) == 3u) wetN += 1.0;
    float wet = clamp(wetN / 10.0, 0.0, 1.0);
    albedo = lerp(albedo, albedo * float3(0.52, 0.47, 0.42), wet * 0.85);

    // ---------- normals: mass slope in surface band + per-grain orientation ----------
    float3 nSurf = normalize(float3(-slopeRaw * 2.6, 1.0, 0.30));
    // Cone-azimuth normal for the main pile: continuous across the peak
    // (azimuth rotates around the cone axis instead of flipping like a
    // heightfield slope), which removes the vertical ridge seam.
    {
      float dyPeak = iSandGrid.w - (float)cell.y;
      float Rcone = dyPeak * 1.48 + 1.0;                    // 34deg repose
      float uc = (cell.x - iSandGrid.z) / max(Rcone, 1.0);
      if (dyPeak > 0.0 && abs(uc) < 1.25) {
        float az = clamp(uc, -1.25, 1.25) * 1.25;
        float3 nCone = normalize(float3(sin(az) * 0.559, 0.829, cos(az) * 0.559)); // 34deg from vertical
        nSurf = normalize(lerp(nSurf, nCone, 0.25));
      }
    }
    // True overlapping grain splats: evaluate candidate centres from the 3x3
    // neighbouring cells (seed-jittered centres in current grid space, which
    // for settled grains coincides with material space), and shade by the
    // nearest elliptical dome. Splats cross cell borders, so shading is no
    // longer clipped to squares.
    float splat = 0.0;
    float2 srel = float2(0.0, 0.0);
    float3 nGrain = float3(0.0, 1.0, 0.0);
    {
      float bestD = 1e5;
      float idBest = 0.0;
      // 5x5 supersampled candidates: larger/rotated grains from cells up to two
      // away can overlap this pixel, giving truly irregular overlapping splats.
      for (int dy = -2; dy <= 2; ++dy)
        for (int dx = -2; dx <= 2; ++dx) {
          int2 nc = cell + int2(dx, dy);
          if (gTypeAt(nc) != 1u) continue;
          uint nseed = gSeedAt(nc);
          float2 coff = float2(hashf(nseed * 1111u + 7u), hashf(nseed * 2222u + 13u)) - 0.5;
          float2 center = float2(nc) + 0.5 + coff * 0.6;
          float ang2 = hashf(nseed * 974634u + 13u) * 6.2831;
          float ca2 = cos(ang2), sa2 = sin(ang2);
          float2 rel = gridF - center;
          float2 rr = float2(ca2 * rel.x + sa2 * rel.y, -sa2 * rel.x + ca2 * rel.y);
          float gsz = 0.75 + 0.60 * hashf(nseed * 777u + 3u); // per-grain size variation
          float ed = length(float2(rr.x * 0.85, rr.y * 1.35)) / gsz;
          if (ed < bestD) {
            bestD = ed; srel = rr;
            idBest = hashf(nseed * 40503u + 3u);
            nGrain = normalize(float3(-rr.x * 1.6, -rr.y * 2.4, 1.0));
          }
        }
      // soft wide falloff (also acts as the anti-aliasing filter for splat edges)
      splat = 1.0 - smoothstep(0.10, 0.72, bestD);
      albedo *= lerp(1.0, (0.62 + 0.38 * splat) * (0.92 + 0.16 * idBest), exposure * 0.9);
    }
    float3 n = normalize(lerp(nGrain, nSurf, exposure * 0.85));
    // ripple micro-relief: tilt the normal across each wind ripple (lee side in shade)
    n = normalize(n + float3(-cos(ripPh) * 0.60 * ripM, 0.0, 0.0));

    // ---------- mass shadow (smoothed heightfield), surface-band weighted ----------
    float shadow = 1.0;
    float rise = max(L.y, 0.05) / max(abs(L.x), 0.05);
    if (L.x < 0.0) {
      for (int s = 10; s <= 120; s += 10) {
        float hh = gTopSmooth(cell.x - s);
        float expect = (float)cell.y + (float)s * rise;
        shadow = min(shadow, 1.0 - clamp((hh - expect) * 0.030, 0.0, 0.6));
      }
    }
    shadow = lerp(1.0, shadow, 0.10 + 0.90 * exposure);

    // concave/valley AO from wide surface curvature
    float cav = max(gTopSmooth(cell.x - 11), gTopSmooth(cell.x + 11)) - hC;
    float ao = clamp(1.0 - max(cav, 0.0) * 0.010, 0.72, 1.0);

    // Irregular polygonal grains (Voronoi in grid space): tone per grain,
    // crevice AO at grain borders, dome normal per grain. This is what makes
    // it read as real sand instead of square cells at production zoom.
    {
      float f1, f2, idh; float2 mr;
      voro(mPix * 0.85, f1, f2, mr, idh);
      float edge = sqrt(max(f2, 0.0)) - sqrt(max(f1, 0.0));
      float groove = smoothstep(0.0, 0.45, edge);
      float vorFade = 1.0 - flowM * 0.25; // advected coords: only a slight fade while airborne
      albedo *= lerp(1.0, 0.78 + 0.22 * groove, (0.30 + 0.70 * exposure) * vorFade); // frosted grooves
      // desert sand mineral mix: mostly uniform quartz, sparse dark/pale/pink grains
      albedo *= lerp(1.0, 0.94 + 0.12 * idh, vorFade);
      if (idh > 0.97) albedo *= lerp(1.0, 0.55, vorFade);                 // dark heavy mineral (rare)
      else if (idh > 0.96) albedo = lerp(albedo, float3(0.93, 0.86, 0.68), 0.25 * vorFade); // pale quartz
      else if (idh > 0.90) albedo *= lerp(float3(1.0, 1.0, 1.0), float3(1.06, 0.92, 0.86), vorFade); // feldspar
      float3 nVor = normalize(float3(-mr.x * 1.35, -mr.y * 1.35, 1.0));
      n = normalize(lerp(n, nVor, (0.35 + 0.65 * exposure) * vorFade));
      // Pseudo-resolution layer: sub-cell micro grains (~0.4 cell) faked in
      // shader, so apparent grain size is finer than the sim grid itself.
      float mf1, mf2, midh; float2 mmr;
      voro(mPix * 2.3 + 19.7, mf1, mf2, mmr, midh);
      float medge = sqrt(max(mf2, 0.0)) - sqrt(max(mf1, 0.0));
      float mgroove = smoothstep(0.0, 0.35, medge);
      albedo *= lerp(1.0, (0.80 + 0.20 * mgroove) * (0.88 + 0.24 * midh), (0.55 + 0.45 * exposure) * vorFade);
      // sparse larger pebble grains (~5 cells): rare dark/pale clusters in the surface band
      float pf1, pf2; float2 pmr; float pidh;
      voro(mPix * 0.18 + 7.3, pf1, pf2, pmr, pidh);
      float pedge = sqrt(max(pf2, 0.0)) - sqrt(max(pf1, 0.0));
      float peb = smoothstep(0.93, 0.99, pidh) * smoothstep(0.05, 0.30, pedge) * exposure * vorFade;
      albedo *= lerp(1.0, 0.55, peb);
      // broad ochre patches (iron-oxide rich areas), slow field
      float ochre = fbm(mPix * 0.008 + 31.0);
      albedo *= lerp(float3(1.0, 1.0, 1.0), float3(1.10, 0.94, 0.76), smoothstep(0.58, 0.85, ochre) * 0.75);
    }

    // Falling/single grains already use the splat dome above (exposure=1);
    // strengthen its normal tilt so isolated grains read as rounded splats.
    if (flowM > 0.5) {
      n = normalize(n + float3(-srel.x * 1.2 * flowM, -srel.y * 1.8 * flowM, 0.0));
    }

    float diff = max(dot(n, L), 0.0);
    float wrap = pow(diff * 0.5 + 0.5, 1.6);
    // Hemisphere ambient: blue sky above, warm ground bounce below (shadow areas stay cool).
    float3 amb = lerp(float3(0.34, 0.22, 0.11), float3(0.32, 0.38, 0.50), n.y * 0.5 + 0.5);
    // Base pass is now mostly crevice filler: instanced splats are the primary
    // surface layer, so darken the base sand they leave visible between grains.
    float3 lit = albedo * (amb * 1.15 + float3(1.18, 1.04, 0.84) * wrap * 0.72) * ao * shadow * 0.55;
    lit += albedo * float3(0.9, 0.8, 0.65) * wet * pow(diff, 3.0) * 0.35;

    // rim on the exposed band defines the pile silhouette/slopes
    float rim = pow(clamp(1.0 - max(dot(n, float3(0, 0, 1)), 0.0), 0.0, 1.0), 2.0);
    lit += albedo * float3(1.1, 0.95, 0.7) * rim * exposure * 0.28;

    // unsupported (currently falling/sliding) grains read slightly brighter: motion cue
    float unsupported = (gTypeAt(cell + int2(0, -1)) != 1u && gTypeAt(cell + int2(0, -1)) != 2u) ? 1.0 : 0.0;
    lit *= 1.0 + unsupported * 0.10;

    // sparse glints: only grains whose seed orientation mirrors light to viewer
    float spec = pow(max(dot(reflect(-L, nGrain), float3(0, 0, 1)), 0.0), 18.0);
    float sp = hashf(seed * 2246822519u ^ (uint)(lc.x * 3.0) * 3266489917u);
    if (sp > 0.992 && exposure > 0.6) lit += float3(0.9, 0.85, 0.7) * spec * 0.7; // frosted: rare glints

    // Instanced splats are the primary sand layer now: the base pass only fills
    // the crevices between splats, so sand cells render as dark crevice earth.
    {
      float3 crevCol = lerp(float3(0.05, 0.035, 0.02), float3(0.13, 0.09, 0.045), pow(exposure, 0.75)) * (1.0 - wet * 0.3);
      float cov = smoothstep(0.0, 1.0, clamp((distA - 0.75) / 1.75, 0.0, 1.0)); // sub-cell edge from distance gradient
      col = lerp(col, crevCol, cov);
    }
    } // end if(false) dead per-cell shading (splats are the sole sand layer)
  }

  float2 vc = uv01 - 0.5;
  col *= 1.0 - 0.18 * dot(vc, vc) * 2.2;
  col += (hashf((uint)(pos.x) * 12345u ^ (uint)(pos.y + t * 60.0) * 6789u) - 0.5) * 0.012;
  return float4(pow(max(col, 0.0), 1.0 / 2.2), 1.0);
}






