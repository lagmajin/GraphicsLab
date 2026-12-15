#include "../common.hlsl"
float4 PSMain(float4 pos : SV_POSITION) : SV_TARGET {
  float2 uv = screenUV(pos);
  float t = iTime.x + iTweakB.y * 5.0;
  float wave = sin(uv.x * 6.0 + t) * sin(uv.y * 6.0 - t * 1.3);
  float ring = sin((length(uv - float2(iTweakA.x, iTweakA.y)) * 10.0) - t * 3.0);
  float3 col = 0.5 + 0.5 * float3(wave, ring * 0.7 + 0.3, wave * ring);
  col *= 0.6 + 0.4 * exp(-length(uv) * 0.7);
  return float4(col, 1.0);
}
