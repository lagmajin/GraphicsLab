#include "../common.hlsl"
// Minimal SDF raymarch: torus + sphere, soft shadow-ish AO by step count.
float sdTorus(float3 p, float2 r) {
  float2 q = float2(length(p.xz) - r.x, p.y);
  return length(q) - r.y;
}
float sdSphere(float3 p, float3 c, float r) { return length(p - c) - r; }
float mapScene(float3 p) {
  float d1 = sdTorus(p, float2(0.9, 0.35));
  float d2 = sdSphere(p, float3(1.1, -0.4, 0.2), 0.5);
  return min(d1, d2);
}
float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  float2 uv = screenUV(pos);
  float t = iTime.x;
  float2 rot = float2(iTweakA.x + t * 0.15, iTweakA.y + 0.3);
  float3 ro = float3(0, 1.2, -4.2);
  // rotate camera around Y by rot.x a bit via ray dir swizzle (cheap orbit feel)
  float ca = cos(rot.x), sa = sin(rot.x);
  ro.xz = float2(ro.x * ca - ro.z * sa, ro.x * sa + ro.z * ca);
  float3 rd = normalize(float3(uv * 1.2, 1.6));
  rd.xz = float2(rd.x * ca - rd.z * sa, rd.x * sa + rd.z * ca);

  float3 col = float3(0.06, 0.07, 0.10);
  float depth = 0.0; float hit = 0.0;
  for (int i = 0; i < 80; ++i) {
    float3 p = ro + rd * depth;
    float d = mapScene(p);
    if (d < 0.001) { hit = 1.0; break; }
    depth += d;
    if (depth > 20.0) break;
  }
  if (hit > 0.5) {
    float3 p = ro + rd * depth;
    float e = 0.002;
    float3 n = normalize(float3(
      mapScene(p + float3(e,0,0)) - mapScene(p - float3(e,0,0)),
      mapScene(p + float3(0,e,0)) - mapScene(p - float3(0,e,0)),
      mapScene(p + float3(0,0,e)) - mapScene(p - float3(0,0,e))));
    float3 L = normalize(float3(0.6, 0.8, 0.4));
    float dif = max(dot(n, L), 0.0);
    float ao = clamp(1.0 - depth * 0.08, 0.2, 1.0);
    col = float3(0.8, 0.45, 0.2) * (0.15 + dif) * ao;
    col += pow(max(dot(reflect(-L, n), -rd), 0.0), 32.0) * 0.6;
  }
  return float4(pow(max(col, 0.0), 1.0 / 2.2), 1.0);
}
