// Default experiment: ray-traced sphere with simple PBR-ish shading.
// Edit this file only - DX12/Vulkan both auto-reload on save.
//   Drag mouse  : orbit-ish light offset (iTweakA)
//   W/A/S/D/Q/E : tweakB (exposure / roughness / metalness etc below)
#include "common.hlsl"

static const float3 ALBEDO = float3(0.85, 0.35, 0.15);

float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  float2 uv = screenUV(pos);
  float t = iTime.x;

  // camera ray
  float3 ro = float3(iTweakA.x * 2.0, iTweakA.y * 2.0 + 0.3, -4.0);
  float3 rd = normalize(float3(uv, 1.5));

  // background: gradient + grid hint
  float3 col = lerp(float3(0.05, 0.06, 0.09), float3(0.12, 0.14, 0.20), uv.y * 0.5 + 0.5);

  // sphere at origin r=1
  float b = dot(ro, rd);
  float c = dot(ro, ro) - 1.0;
  float disc = b * b - c;
  if (disc > 0.0) {
    float th = -b - sqrt(disc);
    if (th > 0.0) {
      float3 p = ro + rd * th;
      float3 n = normalize(p);
      float3 v = -rd;

      // light orbits; drag/WASD bend it
      float3 L = normalize(float3(sin(t * 0.7) * 1.5 + iTweakB.x, cos(t * 0.5) * 1.2 + iTweakB.y, 0.8));
      float3 H = normalize(L + v);
      float rough = clamp(0.35 + iTweakB.z, 0.05, 1.0);   // Q/E
      float metal = 0.65;                                  // edit freely
      float shin = pow(1.0 - rough, 2.0) * 180.0 + 8.0;
      float NdotL = max(dot(n, L), 0.0);
      float fres = pow(1.0 - max(dot(n, v), 0.0), 5.0);

      float3 F0 = lerp(float3(0.04, 0.04, 0.04), ALBEDO, metal);
      float3 F = F0 + (1.0 - F0) * fres;
      float diff = NdotL * lerp(1.0 - metal, 0.0, 1.0);
      float3 spec = F * pow(max(dot(n, H), 0.0), shin) * NdotL;
      float3 lit = ALBEDO * diff * 0.9 + spec * 2.0;
      lit += F * 0.08; // ambient reflection hint

      // tone + gamma
      lit *= 1.15;
      col = lit;
    }
  }
  // vignette
  col *= 1.0 - 0.25 * dot(uv, uv) * 0.5;
  return float4(pow(max(col, 0.0), 1.0 / 2.2), 1.0);
}

// hot reload probe
