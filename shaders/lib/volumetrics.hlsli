// Volumetric scattering helpers and screen-space radial god rays.
// Reusable in any HLSL renderer (DXIL / SPIR-V via DXC).
#ifndef SHADERLAB_VOLUMETRICS_HLSLI
#define SHADERLAB_VOLUMETRICS_HLSLI
#include "atmosphere.hlsli"

// Beer-Lambert transmittance through a homogeneous extinction coefficient.
float slBeerTransmittance(float sigma, float distance) {
  return exp(-max(sigma, 0.0) * max(distance, 0.0));
}

// Smooth per-pixel jitter in [0,1) for hiding raymarch banding. Stable for
// fixed frames (no frame counter needed), or add a frame index for temporal
// dithering in animation.
float slRaymarchJitter(float2 pixel, float frame = 0.0) {
  float2 p = pixel + float2(frame * 17.0, frame * 31.0);
  float3 p3 = frac(float3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return frac((p3.x + p3.y) * p3.z);
}

// Analytic single-scattering through a homogeneous medium along a ray when
// the sun visibility is constant (useful as a fast approximation or a sanity
// check for a raymarched shaft). Returns in-scattered radiance and sets T.
//   phaseCos = dot(viewDir, sunDir), sigmaS = scattering, sigmaT = extinction.
float3 slHomogeneousSingleScatter(float3 sunIrradiance, float cosTheta, float g,
                                  float sigmaS, float sigmaT, float distance, float scatterMix,
                                  out float transmittance) {
  transmittance = exp(-max(sigmaT, 0.0) * max(distance, 0.0));
  float phase = lerp(slPhaseRayleigh(cosTheta), slPhaseHG(cosTheta, g), saturate(scatterMix));
  float depth = distance;
  float tv = (sigmaT > 1e-6) ? (1.0 - transmittance) / sigmaT : depth;
  return sunIrradiance * phase * sigmaS * tv;
}

// Screen-space radial god rays from a bright source (sun) at `sunUV`.
// `occlusion` is a scalar mask: 1 = lit sky/source, 0 = occluder (or the
// inverse; the usual convention is a bright-pass where the sun is bright).
// Works in any post-process pass and is cheap for real-time use. `aspect`
// corrects the radial march for non-square viewports.
float3 slScreenSpaceGodRays(Texture2D<float> occlusion, SamplerState samp, float2 uv,
                            float2 sunUV, float aspect, int samples, float density,
                            float decay, float weight, float threshold) {
  float2 delta = (uv - sunUV) * (density / float(max(samples, 1)));
  float2 sampleUV = uv;
  float3 acc = 0;
  float illum = 1.0;
  for (int i = 0; i < samples; ++i) {
    sampleUV -= delta;
    float2 clamped = saturate(sampleUV);
    float2 offsetC = (clamped - sunUV);
    offsetC.x *= aspect;
    float o = occlusion.SampleLevel(samp, clamped, 0);
    acc += max(o - threshold, 0.0) * illum;
    illum *= decay;
  }
  return acc * (weight / float(max(samples, 1)));
}

// As above but reading a vector HDR bright-pass texture.
float3 slScreenSpaceGodRaysColor(Texture2D<float3> brightPass, SamplerState samp, float2 uv,
                                 float2 sunUV, int samples, float density, float decay,
                                 float weight, float threshold) {
  float2 delta = (uv - sunUV) * (density / float(max(samples, 1)));
  float2 sampleUV = uv;
  float3 acc = 0;
  float illum = 1.0;
  for (int i = 0; i < samples; ++i) {
    sampleUV -= delta;
    float2 clamped = saturate(sampleUV);
    float3 c = brightPass.SampleLevel(samp, clamped, 0);
    float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
    acc += c * max(luma - threshold, 0.0) * illum;
    illum *= decay;
  }
  return acc * (weight / float(max(samples, 1)));
}

#endif
