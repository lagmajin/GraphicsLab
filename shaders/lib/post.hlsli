// Shared post-processing helpers: filmic tone mapping, exposure, display
// transfer, vignette and dithering. Works in DXIL and SPIR-V.
#ifndef SHADERLAB_POST_HLSLI
#define SHADERLAB_POST_HLSLI

// Narkowicz ACES filmic approximation. Input is linear scene radiance.
float3 slACESFilmic(float3 x) {
  const float a = 2.51, b = 0.03, c = 2.43, d = 0.59, e = 0.14;
  return saturate((x * (a * x + b)) / (x * (c * x + d) + e));
}

float3 slExposeAndToneMap(float3 linearRadiance, float exposureScale) {
  return slACESFilmic(linearRadiance * exposureScale);
}

// Simple camera white balance: multiply linear RGB by a tint (e.g. warm
// 1.05,1.0,0.9 or cool 0.93,1.0,1.12) before exposure.
float3 slWhiteBalance(float3 linearColor, float3 tint) {
  return linearColor * tint;
}

// Accurate sRGB display transfer (IEC 61966-2-1).
float3 slLinearToSRGB(float3 c) {
  c = saturate(c);
  float3 lo = c * 12.92;
  float3 hi = 1.055 * pow(c, 1.0 / 2.4) - 0.055;
  return lerp(lo, hi, step(0.0031308, c));
}

float3 slSRGBToLinear(float3 c) {
  c = saturate(c);
  float3 lo = c / 12.92;
  float3 hi = pow((c + 0.055) / 1.055, 2.4);
  return lerp(lo, hi, step(0.04045, c));
}

float slVignette(float2 ndc, float strength) {
  float r2 = dot(ndc, ndc);
  return 1.0 - strength * r2;
}

// Interleaved gradient noise (Jimenez) in [0,1) for stable temporal dithering.
float slInterleavedGradientNoise(float2 pixel) {
  float3 magic = float3(0.06711056, 0.00583715, 52.9829189);
  return frac(magic.z * frac(dot(pixel, magic.xy)));
}

float3 slDitherOutput(float3 srgb, float2 pixel, float amplitude = 1.0 / 255.0) {
  float n = slInterleavedGradientNoise(pixel) - 0.5;
  return saturate(srgb + n * amplitude);
}

#endif
