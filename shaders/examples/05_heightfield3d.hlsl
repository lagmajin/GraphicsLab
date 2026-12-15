// NEW TYPE: perspective 3D heightfield dune (replaces the side-view cross-section).
// The sim's 1D column-top profile is extruded into a 3D surface: the crest
// meanders and tapers with depth, sun shading comes from the true surface
// normal (plus baked-atlas micro normals), and a short shadow march toward
// the sun casts the crest shadow onto the slip face - the light/shadow split
// of the reference photo, as geometry instead of profile bands.
// Egyptian desert (03) and underwater (04) shaders are kept untouched.
// Run: --sand shaders\examples\05_heightfield3d.hlsl  (splats auto-disabled)
#include "../common.hlsl"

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

// Analytic Voronoi dome field (per-grain domes anchored to the surface).
void voro(float2 p, out float f1, out float f2, out float2 mr, out float idh) {
  int2 ip = (int2)floor(p);
  f1 = 8.0; f2 = 8.0; mr = float2(0.0, 0.0); idh = 0.0;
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

// Column-top heights uploaded as SandGrid[W*H + x] (0xFFFFFFFF = empty column).
int topAt(int x) {
  int W = (int)iSandGrid.x;
  if (W <= 0) W = 1280;
  x = clamp(x, 0, W - 1);
  uint h = SandGrid[(uint)((int)iSandGrid.x * (int)iSandGrid.y + x)];
  return h == 0xFFFFFFFFu ? 0 : (int)h;
}
float topSmoothAt(int x) {
  // 5-tap binomial: removes column-to-column teeth on the crest silhouette
  // and most of the sim floor's short-wavelength ripple.
  return ((float)topAt(x - 2) + 2.0 * (float)topAt(x - 1) + 3.0 * (float)topAt(x)
        + 2.0 * (float)topAt(x + 1) + (float)topAt(x + 2)) / 9.0;
}
float topWideAt(int x) {
  // Second smoothing pass (radius ~5 cells): removes stamp scallops that
  // otherwise show as teeth along the crest silhouette.
  return (topSmoothAt(x - 7) + 2.0 * topSmoothAt(x) + topSmoothAt(x + 7)) * 0.25;
}
float topAtF(float gx) {
  int W = (int)iSandGrid.x;
  if (W <= 0) W = 1280;
  gx = clamp(gx, 4.0, (float)W - 5.001);
  int i = (int)floor(gx);
  return lerp(topWideAt(i), topWideAt(i + 1), frac(gx));
}

// World coords are in grid cells: x centred (-640..640), y up, z away from camera.
float surfHFromProfile(float2 xz, float h) {
  float gz = xz.y;
  float ground = 149.0; // flat floor height (112 * 1280/960 cells)
  float rise = smoothstep(-650.0, -150.0, gz) * exp(-max(gz - 150.0, 0.0) / 700.0);
  // Damp the near-ground excess: the sim floor's ~9-cell ripple would
  // otherwise shade as strong contour stripes across the flats in 3D.
  float excess = h - ground;
  float damp = lerp(0.06, 1.0, smoothstep(2.0, 14.0, excess));
  float hh = ground + excess * rise * damp;
  hh += excess * rise * 0.03 * sin(gz * 0.006 + 1.3); // crest height varies along depth
  // Distant western massif: fills the top-left sky with a far dune ridge.
  float bgd = (xz.x + 480.0) / 300.0;
  hh += 300.0 * exp(-bgd * bgd) * smoothstep(300.0, 1400.0, gz);
  return hh;
}
float surfHSmooth(float2 xz) {
  float gz = xz.y;
  float meander = sin(gz * 0.004) * 55.0 + sin(gz * 0.013 + 1.7) * 6.0;
  return surfHFromProfile(xz, topAtF(xz.x + 640.0 + meander));
}
float surfHShadow(float2 xz) {
  // Extra-wide profile smoothing for occlusion only: crest scallops in the
  // visible surface would otherwise leak speckled light patches onto the
  // shadow face.
  float gz = xz.y;
  float meander = sin(gz * 0.004) * 55.0 + sin(gz * 0.013 + 1.7) * 6.0;
  int gx = (int)floor(xz.x + 640.0 + meander);
  float h = (topWideAt(gx - 12) + 2.0 * topWideAt(gx) + topWideAt(gx + 12)) * 0.25;
  return surfHFromProfile(xz, h);
}
float surfH(float2 xz) {
  // Fine surface roughness + per-grain dome displacement (geometry, not just
  // shading): Voronoi domes at ~4.5-cell pitch with per-grain heights give
  // true close-range silhouettes/grooves in the raymarch and normals. The
  // shadow march tests against surfHSmooth to avoid speckled light leaks.
  float2 warp = float2(vnoise(xz * 0.035), vnoise(xz * 0.035 + 17.0)) - 0.5;
  // Multi-scale jittered elliptical domes: two dominant pitches blended by
  // a smooth regional mask, per-grain elliptical squash/rotation and height
  // from the grain hash - irregular sizes/heights without domain folding.
  float dmask = smoothstep(0.35, 0.65, vnoise(xz * 0.009 + 11.0));
  float df1, df2, didh;
  float2 dmr;
  voro(xz / 6.0 + warp * 0.5, df1, df2, dmr, didh);
  float lf1, lf2, lidh;
  float2 lmr;
  voro(xz / 11.0 + warp * 0.35, lf1, lf2, lmr, lidh);
  float gang = (didh - 0.5) * 1.2;
  float gca = cos(gang), gsa = sin(gang);
  float2 rotM = float2(gca * dmr.x - gsa * dmr.y, gsa * dmr.x + gca * dmr.y);
  float rM = length(rotM * float2(1.0, 0.65 + 0.6 * frac(didh * 13.7)));
  float profM = max(1.0 - rM * rM * 1.6, 0.0);
  profM = pow(profM, 0.7 + 0.9 * frac(didh * 5.3)); // per-grain dome sharpness
  float hM = (0.4 + 1.3 * didh) * profM;
  float gangL = (lidh - 0.5) * 1.2;
  float gcaL = cos(gangL), gsaL = sin(gangL);
  float2 rotL = float2(gcaL * lmr.x - gsaL * lmr.y, gsaL * lmr.x + gcaL * lmr.y);
  float rL = length(rotL * float2(1.0, 0.7 + 0.5 * frac(lidh * 7.3)));
  float profL = max(1.0 - rL * rL * 1.6, 0.0);
  profL = pow(profL, 0.7 + 0.8 * frac(lidh * 9.1));
  float hL = (0.5 + 1.2 * lidh) * profL;
  float domeHgt = lerp(hL * 1.25, hM, dmask);
  return surfHSmooth(xz) + (vnoise(xz * 0.021) - 0.5) * 0.4 + (vnoise(xz * 0.09 + 31.0) - 0.5) * 0.1 + domeHgt * 0.85;
}

float3 surfNormal(float2 xz) {
  float e = 1.8;
  float hx = surfH(xz + float2(e, 0.0)) - surfH(xz - float2(e, 0.0));
  float hz = surfH(xz + float2(0.0, e)) - surfH(xz - float2(0.0, e));
  return normalize(float3(-hx / (2.0 * e), 1.0, -hz / (2.0 * e)));
}

// March toward the sun with soft occlusion: 1 = lit, ~0.25 = deep in shadow.
float sunShadow(float3 p, float3 n, float3 L) {
  float3 q = p + n * 14.0;
  float s = 4.0;
  float occ = 0.0;
  for (int i = 0; i < 14; ++i) {
    float3 sp = q + L * s;
    float pen = (surfHShadow(sp.xz) - 3.0) - sp.y; // penetration depth below occluder
    occ = max(occ, pen);
    s += 5.0 + s * 0.35;
  }
  return clamp(1.0 - occ * 0.06, 0.25, 1.0);
}

// Wind-blown sand plume along the crest: a dust band hugging the ridge
// line, leaning lee (east) with height and streaked by animated noise.
float crestXAt(float gz) {
  float meander = sin(gz * 0.004) * 55.0 + sin(gz * 0.013 + 1.7) * 6.0;
  return (iSandGrid.z - 640.0) - meander;
}
float plumeAt(float3 p) {
  float above = max(p.y - surfHSmooth(p.xz), 0.0);
  float leeD = (p.x - above * 1.4) - crestXAt(p.z);
  float band = (leeD > 0.0 ? exp(-leeD / 18.0) : exp(leeD / 8.0)) * exp(-above / 38.0) * smoothstep(-18.0, 6.0, leeD) * (1.0 + 0.6 * exp(-abs(leeD) / 6.0)); // lee side only, bright crest core
  // Directional lee streams: noise stretched along the wind axis (mostly +x,
  // slightly +z) and advected fast along it, instead of isotropic blobs.
  float2 wuv = float2(dot(p.xz, float2(0.94, 0.34)), dot(p.xz, float2(-0.34, 0.94)));
  float streak = vnoise(float2(wuv.x * 4.2 - iTime.x * 2.2, wuv.y * 22.0));
  float streak2 = vnoise(float2(wuv.x * 16.0 - iTime.x * 3.4, wuv.y * 64.0 + 7.0));
  return band * (0.15 + 1.5 * streak) * (0.70 + 0.30 * streak2);
}

float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  float2 ndc = screenUV(pos); // y-up, unit = half viewport height
  float3 L = normalize(float3(-0.62, 0.38, 0.28)); // sun: behind-left, above crest

  // Camera: eye over the flat foreground, looking slightly down at the ridge.
  float3 ro = float3(520.0, 445.0, -1550.0);
  float3 target = float3(-40.0, -190.0, 350.0);
  float3 fw = normalize(target - ro);
  float3 right = normalize(cross(fw, float3(0.0, 1.0, 0.0)));
  float3 up = cross(right, fw);
  float3 rd = normalize(fw + (right * ndc.x + up * ndc.y) * 0.42);

  float3 col;
  // Raymarch the heightfield (growing steps + binary refinement).
  // Also track the closest surface approach for the crest plume glow.
  float t = 40.0, tMax = 4200.0, prevT = t, hitT = -1.0;
  float minDiff = 1e9;
  float3 minP = ro;
  for (int i = 0; i < 340; ++i) {
    float3 p = ro + rd * t;
    float d = p.y - surfH(p.xz);
    if (d > 0.0 && d < minDiff) { minDiff = d; minP = p; }
    if (d < 0.0) { hitT = t; break; }
    prevT = t;
    t += 3.0 + t * 0.007;
    if (t > tMax) break;
  }
  if (hitT > 0.0) {
    float lo = prevT, hi = hitT;
    for (int j = 0; j < 9; ++j) {
      float mid = 0.5 * (lo + hi);
      float3 mp = ro + rd * mid;
      if (mp.y - surfH(mp.xz) < 0.0) hi = mid; else lo = mid;
    }
    float3 p = ro + rd * hi;
    float3 n = surfNormal(p.xz);

    // Baked grain atlas in world space (same scale everywhere on the surface).
    // Positive mip bias at close range: pre-blur so magnified grains do not
    // read as camouflage blotches in the foreground.
    float mipBias = clamp(1.2 - hi * 0.0012, 0.0, 1.2);
    float4 atlas = SandAtlas.SampleBias(SandSamp, p.xz / 128.0, mipBias);
    float slope = clamp(1.0 - n.y, 0.0, 1.0);
    float3 deepCol = float3(0.44, 0.27, 0.135);
    float3 surfCol = float3(0.52, 0.33, 0.19);
    float3 albedo = lerp(surfCol, deepCol, smoothstep(0.05, 0.45, slope));
    float distFade = clamp(hi / 650.0, 0.25, 1.0); // foreground: fade albedo contrast (blotch suppression)
    float domeNear = clamp(1.0 - (hi - 250.0) / 500.0, 0.35, 1.0); // groove AO defines domes up close
    albedo *= lerp(1.0, 0.92 + 0.16 * atlas.r, distFade) * lerp(1.0, 0.78 + 0.44 * atlas.g, domeNear);
    // wind ripples on gentle slopes (world-space, static)
    float rip = sin(p.x * 0.35 + vnoise(p.xz * 0.015) * 9.0);
    albedo *= 1.0 + rip * 0.015 * (1.0 - smoothstep(0.15, 0.4, slope));
    // Geometry-anchored per-grain domes: analytic Voronoi domes in world xz,
    // tilted along the surface tangent frame (T upslope-x, B along-z).
    // Domain warp + per-grain hash height variation + a second finer scale
    // break the regular grid; groove widths vary irregularly. Atlas still
    // supplies albedo tone (mip-bias suppressed).
    float domeAmt = clamp(900.0 / hi, 0.25, 1.0);
    float2 warp = float2(vnoise(p.xz * 0.035), vnoise(p.xz * 0.035 + 17.0)) - 0.5;
    // Multi-scale irregular domes: two dominant grain scales blended by a
    // smooth regional mask (no domain folding), per-grain elliptical squash
    // and rotation from the grain hash, plus a fine detail scale.
    float dmask = smoothstep(0.35, 0.65, vnoise(p.xz * 0.009 + 11.0));
    float df1, df2, didh;
    float2 dmr;
    voro(p.xz / 2.2 + warp * 0.8, df1, df2, dmr, didh);
    float lf1, lf2, lidh;
    float2 lmr;
    voro(p.xz / 3.6 + warp * 0.5, lf1, lf2, lmr, lidh);
    float gf1, gf2, gidh;
    float2 gmr;
    voro(p.xz / 0.9 + warp * 1.3, gf1, gf2, gmr, gidh);
    float3 gT = normalize(cross(float3(0.0, 0.0, 1.0), n));
    float3 gB = cross(n, gT);
    // per-grain elliptical squash + rotation of the main dome tilt
    float gang = (didh - 0.5) * 1.4;
    float gca = cos(gang), gsa = sin(gang);
    float2 tiltE = float2(-dmr.x * (0.8 + 0.5 * didh), -dmr.y * (1.3 - 0.5 * didh));
    tiltE = float2(gca * tiltE.x - gsa * tiltE.y, gsa * tiltE.x + gca * tiltE.y);
    float2 tiltL = float2(-lmr.x * (0.7 + 0.6 * lidh), -lmr.y * (1.2 - 0.4 * lidh));
    float2 tiltM = lerp(tiltL, tiltE, dmask);
    float domeH = 0.45 + 1.3 * lerp(lidh, didh, dmask); // per-grain height/tilt variation
    n = normalize(n + (gT * tiltM.x + gB * tiltM.y) * 0.45 * domeAmt * domeH * (1.0 - slope * 0.5)
                    + (gT * (-gmr.x) + gB * (-gmr.y)) * 0.12 * domeAmt * (1.0 - slope * 0.5));
    float dedge = sqrt(max(df2, 0.0)) - sqrt(max(df1, 0.0));
    float ledge = sqrt(max(lf2, 0.0)) - sqrt(max(lf1, 0.0));
    float gwidth = 0.5 * (0.45 + 1.1 * vnoise(p.xz * 0.07 + 3.0)) * lerp(1.5, 0.85, dmask); // irregular groove widths, wider on large grains
    albedo *= 1.0 - (1.0 - smoothstep(0.0, gwidth, lerp(ledge, dedge, dmask))) * 0.36 * domeAmt; // groove shadow between domes
    albedo *= (0.90 + 0.20 * didh * domeAmt) * lerp(1.0, 0.72, smoothstep(0.90, 0.98, didh) * domeAmt); // per-grain tone + rare dark mineral grains

    float diff = max(dot(n, L), 0.0);
    float wrap = pow(diff * 0.5 + 0.5, 1.6);
    float3 amb = lerp(float3(0.30, 0.24, 0.16), float3(0.33, 0.39, 0.44), n.y * 0.5 + 0.5);
    float sh = lerp(0.45, 1.0, sunShadow(p, n, L));
    float3 lit = albedo * (amb * 1.25 + float3(1.18, 1.04, 0.84) * wrap * 1.30 * sh);
    // distance haze toward the horizon
    float fog = 1.0 - exp(-max(hi - 250.0, 0.0) * 0.00035);
    col = lerp(lit, float3(0.72, 0.73, 0.70), fog * 0.65);
    // blowing-sand veil hugging the crest on the surface
    float pl = plumeAt(p + float3(0.0, 4.0, 0.0));
    col = lerp(col, float3(0.85, 0.78, 0.62), clamp(pl * 0.44, 0.0, 0.48));
  } else {
    // Sky: zenith-to-horizon gradient + sun glow + haze band.
    float h01 = clamp(rd.y * 1.6 + 0.12, 0.0, 1.0);
    col = lerp(float3(0.74, 0.76, 0.74), float3(0.32, 0.50, 0.70), pow(h01, 0.7));
    col += float3(1.0, 0.95, 0.85) * pow(max(dot(rd, L), 0.0), 220.0) * 1.4;
    col += float3(0.9, 0.85, 0.7) * pow(max(dot(rd, L), 0.0), 6.0) * 0.12;
    // plume glow where the ray grazed the crest (silhouette dust)
    float pl2 = exp(-max(minDiff, 0.0) / 20.0) * plumeAt(minP);
    col = lerp(col, float3(0.85, 0.78, 0.62), clamp(pl2 * 0.58, 0.0, 0.58));
  }
  return float4(pow(max(col, 0.0), 1.0 / 2.2), 1.0);
}
