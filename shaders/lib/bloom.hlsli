// Physically motivated bloom helpers.
// Multipass kernels expect linear HDR radiance in float/16F targets.
// A tiny single-pass gather helper is also provided for shaders that cannot
// allocate HDR render targets.
#ifndef SHADERLAB_BLOOM_HLSLI
#define SHADERLAB_BLOOM_HLSLI

// Soft threshold (Karis): smooth knee prevents popping of bright edge pixels.
float3 slBloomPrefilter(float3 color, float threshold, float knee) {
  float br = max(color.r, max(color.g, color.b));
  float soft = clamp(br - threshold + knee, 0.0, 2.0 * knee);
  soft = soft * soft / (4.0 * knee + 1e-4);
  float contribution = max(soft, br - threshold) / max(br, 1e-4);
  return color * contribution;
}

// 13-tap downsample (Jimenez / COD style) with a 5-tap center-weighted kernel.
float3 slBloomDownsample13(Texture2D<float3> src, SamplerState samp, float2 uv, float2 texelSize) {
  float2 t = texelSize;
  float3 a = src.SampleLevel(samp, uv + t * float2(-2, -2), 0).rgb;
  float3 b = src.SampleLevel(samp, uv + t * float2( 0, -2), 0).rgb;
  float3 c = src.SampleLevel(samp, uv + t * float2( 2, -2), 0).rgb;
  float3 d = src.SampleLevel(samp, uv + t * float2(-1, -1), 0).rgb;
  float3 e = src.SampleLevel(samp, uv + t * float2( 1, -1), 0).rgb;
  float3 f = src.SampleLevel(samp, uv + t * float2(-2,  0), 0).rgb;
  float3 g = src.SampleLevel(samp, uv, 0).rgb;
  float3 h = src.SampleLevel(samp, uv + t * float2( 2,  0), 0).rgb;
  float3 i = src.SampleLevel(samp, uv + t * float2(-1,  1), 0).rgb;
  float3 j = src.SampleLevel(samp, uv + t * float2( 1,  1), 0).rgb;
  float3 k = src.SampleLevel(samp, uv + t * float2(-2,  2), 0).rgb;
  float3 l = src.SampleLevel(samp, uv + t * float2( 0,  2), 0).rgb;
  float3 m = src.SampleLevel(samp, uv + t * float2( 2,  2), 0).rgb;
  float3 result = g * 0.125;
  result += (a + c + k + m) * 0.03125;
  result += (b + f + h + l) * 0.0625;
  result += (d + e + i + j) * 0.125;
  return result;
}

// 3x3 tent upsample. Add multiple mip levels weighted by their contribution.
float3 slBloomUpsampleTent(Texture2D<float3> src, SamplerState samp, float2 uv,
                           float2 texelSize, float radius) {
  float2 t = texelSize * radius;
  float3 c = src.SampleLevel(samp, uv, 0).rgb * 4.0;
  c += src.SampleLevel(samp, uv + float2(-t.x, 0), 0).rgb * 2.0;
  c += src.SampleLevel(samp, uv + float2( t.x, 0), 0).rgb * 2.0;
  c += src.SampleLevel(samp, uv + float2(0, -t.y), 0).rgb * 2.0;
  c += src.SampleLevel(samp, uv + float2(0,  t.y), 0).rgb * 2.0;
  c += src.SampleLevel(samp, uv + float2(-t.x, -t.y), 0).rgb;
  c += src.SampleLevel(samp, uv + float2( t.x, -t.y), 0).rgb;
  c += src.SampleLevel(samp, uv + float2(-t.x,  t.y), 0).rgb;
  c += src.SampleLevel(samp, uv + float2( t.x,  t.y), 0).rgb;
  return c / 16.0;
}

// Energy-preserving additive composite: scene * exposure + bloom * strength.
float3 slBloomComposite(float3 sceneLinear, float3 bloomLinear, float intensity) {
  return sceneLinear + bloomLinear * intensity;
}

// Gaussian radial weight for a single-pass disk gather. `offset` is in pixels
// (or any consistent screen unit), `sigma` controls the glow falloff radius.
float slBloomGaussianWeight(float2 offset, float sigma) {
  float s2 = max(sigma * sigma, 1e-6);
  return exp(-dot(offset, offset) / (2.0 * s2));
}

// Normalized radial weighting for N taps (returns unnormalized weight; divide
// the accumulated weighted sum by the weight sum).
float3 slBloomGatherAdd(float3 accum, float3 color, float2 offset, float sigma) {
  float w = slBloomGaussianWeight(offset, sigma);
  return accum + slBloomPrefilter(color, 0.0, 0.0) * w;
}

#endif
