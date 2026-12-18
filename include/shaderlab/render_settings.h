// CPU-side mirrors of the reusable HLSL library parameters and helpers.
// Keep these values in sync with shaders/lib/*.hlsli when uploading constants.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace sl {

constexpr float kPi = 3.14159265359f;

struct Vec3 {
  float x = 0.0f, y = 0.0f, z = 0.0f;
};

inline Vec3 operator+(Vec3 a, Vec3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
inline Vec3 operator-(Vec3 a, Vec3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
inline Vec3 operator*(Vec3 a, float s) { return {a.x * s, a.y * s, a.z * s}; }
inline float dot(Vec3 a, Vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline float length(Vec3 v) { return std::sqrt(dot(v, v)); }
inline Vec3 normalize(Vec3 v) {
  const float l = length(v);
  return l > 1e-8f ? v * (1.0f / l) : Vec3{0.0f, 0.0f, 0.0f};
}

// ---- physical_camera.hlsli ----
struct PhysicalCamera {
  Vec3 position;            // meters
  Vec3 target;              // meters
  Vec3 up{0.0f, 1.0f, 0.0f};
  float focalLengthMm = 35.0f;
  float sensorHeightMm = 24.0f;
  float fNumber = 2.8f;
  float focusDistance = 3.0f;   // meters along the view axis
  float exposureEV100 = 0.0f;
  float exposureComp = 0.0f;
  float shutterAngle = 180.0f;  // degrees
};

inline Vec3 cameraForward(const PhysicalCamera& c) { return normalize(c.target - c.position); }

inline float verticalFovRadians(const PhysicalCamera& c) {
  return 2.0f * std::atan(0.5f * c.sensorHeightMm / std::max(c.focalLengthMm, 0.001f));
}

inline float apertureRadiusMeters(const PhysicalCamera& c) {
  return 0.5f * (c.focalLengthMm / std::max(c.fNumber, 0.1f)) * 0.001f;
}

inline float exposureScale(float ev100, float compensation = 0.0f) {
  return 1.0f / (1.2f * std::exp2(ev100 + compensation));
}

inline float ev100FromLuminance(float luminance) {
  return std::log2(std::max(luminance, 1e-6f) * 8.0f);
}

inline float shutterSeconds(const PhysicalCamera& c, float fps) {
  return (c.shutterAngle / 360.0f) / std::max(fps, 1e-3f);
}

inline float shutterOffset(const PhysicalCamera& c, float fps, float u) {
  return (u - 0.5f) * shutterSeconds(c, fps);
}

// ---- atmosphere.hlsli ----
struct AtmosphereParams {
  float rayleighScaleHeight = 8000.0f;          // m
  float mieScaleHeight = 1200.0f;               // m
  Vec3 rayleighScattering{5.8e-6f, 13.5e-6f, 33.1e-6f};  // 1/m at ground
  float mieScattering = 4.0e-6f;                // 1/m
  float mieExtinction = 4.4e-6f;                // 1/m
  float mieAnisotropy = 0.76f;
  float sunIntensity = 1.0f;
  float sunMinElevation = 0.015f;
  int steps = 16;
};

inline float phaseRayleigh(float cosTheta) {
  return (3.0f / (16.0f * kPi)) * (1.0f + cosTheta * cosTheta);
}

inline float phaseHG(float cosTheta, float g) {
  const float g2 = g * g;
  const float denom = std::max(1.0f + g2 - 2.0f * g * cosTheta, 1e-5f);
  return (1.0f - g2) / (4.0f * kPi * denom * std::sqrt(denom));
}

inline Vec3 sunTransmittance(const AtmosphereParams& a, float height, Vec3 sunDir) {
  height = std::max(height, 0.0f);
  const float s = std::max(sunDir.y, a.sunMinElevation);
  const float dR = std::exp(-height / std::max(a.rayleighScaleHeight, 1.0f)) * a.rayleighScaleHeight / s;
  const float dM = std::exp(-height / std::max(a.mieScaleHeight, 1.0f)) * a.mieScaleHeight / s;
  return {
    std::exp(-(a.rayleighScattering.x * dR + a.mieExtinction * dM)),
    std::exp(-(a.rayleighScattering.y * dR + a.mieExtinction * dM)),
    std::exp(-(a.rayleighScattering.z * dR + a.mieExtinction * dM)),
  };
}

// ---- bloom.hlsli ----
struct BloomParams {
  float threshold = 1.1f;
  float knee = 0.6f;
  float intensity = 0.14f;
  float gatherSigmaPixels = 17.0f;
  int gatherTaps = 12;
};

// ---- volumetrics.hlsli ----
struct GodRayParams {
  float density = 0.9f;
  float decay = 0.94f;
  float weight = 0.1f;
  float threshold = 0.5f;
  int samples = 24;
};

}  // namespace sl
