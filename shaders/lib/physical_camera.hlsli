// Physical thin-lens camera helpers, reusable across HLSL projects.
// Scene units are meters; focal length, sensor size and aperture are in mm.
// Requires nothing besides HLSL (works with DXIL and SPIR-V via DXC).
#ifndef SHADERLAB_PHYSICAL_CAMERA_HLSLI
#define SHADERLAB_PHYSICAL_CAMERA_HLSLI

struct SlCamera {
  float3 position;          // world position (m)
  float3 target;            // look-at point (m)
  float3 up;                // world up hint
  float focalLengthMm;      // e.g. 35 mm
  float sensorHeightMm;     // e.g. 24 mm full-frame vertical
  float fNumber;            // e.g. 1.8 / 2.8; larger = deeper focus
  float focusDistance;      // along view axis (m)
  float exposureEV100;      // overall exposure
  float exposureComp;       // stops of exposure compensation
  float shutterAngle;       // degrees, 180 = half of frame interval
};

float3 slCameraForward(const SlCamera c) {
  return normalize(c.target - c.position);
}

void slCameraBasis(const SlCamera c, out float3 fwd, out float3 right, out float3 up) {
  fwd = slCameraForward(c);
  right = normalize(cross(c.up, fwd));
  up = cross(fwd, right);
}

float slVerticalFov(const SlCamera c) {
  return 2.0 * atan(0.5 * c.sensorHeightMm / max(c.focalLengthMm, 0.001));
}

// Aperture radius in scene units (meters): f / (2 N).
float slApertureRadius(const SlCamera c) {
  return 0.5 * (c.focalLengthMm / max(c.fNumber, 0.1)) * 0.001;
}

// Uniform mapping of [0,1)^2 to a unit disk (Shirley-Chiu concentric map).
float2 slSampleDisk(float2 u) {
  float2 p = u * 2.0 - 1.0;
  if (abs(p.x) < 1e-6 && abs(p.y) < 1e-6) return float2(0, 0);
  float r, theta;
  if (abs(p.x) > abs(p.y)) {
    r = p.x;
    theta = (3.14159265 * 0.25) * (p.y / p.x);
  } else {
    r = p.y;
    theta = (3.14159265 * 0.5) - (3.14159265 * 0.25) * (p.x / p.y);
  }
  return float2(cos(theta), sin(theta)) * r;
}

// Pinhole ray for a pixel coordinate in [0,resolution] (origin top-left).
float3 slCameraRay(const SlCamera c, float2 pixel, float2 resolution) {
  float3 fwd, right, up;
  slCameraBasis(c, fwd, right, up);
  float2 ndc = (pixel / max(resolution, float2(1, 1))) * 2.0 - 1.0;
  ndc.y = -ndc.y;
  float aspect = resolution.x / max(resolution.y, 1.0);
#ifdef LENS_ABERRATIONS
  // Radius normalized to the sensor diagonal; inverse mapping below.
  float2 field=ndc*float2(aspect,1);
  ndc*=1+OPT_distortion*dot(field,field)/(aspect*aspect+1);
#endif
  float halfH = 0.5 * c.sensorHeightMm;
  float halfW = halfH * aspect;
  float3 local = normalize(float3(ndc.x * halfW, ndc.y * halfH, max(c.focalLengthMm, 0.001)));
  return normalize(fwd * local.z + right * local.x + up * local.y);
}

// Inverse of slCameraRay: project a world point to pixel coordinates
// (origin top-left). Returns false when the point is behind the camera.
bool slWorldToPixel(const SlCamera c, float3 p, float2 resolution, out float2 pixel) {
  float3 fwd, right, up;
  slCameraBasis(c, fwd, right, up);
  float3 v = p - c.position;
  float z = dot(v, fwd);
  if (z <= 1e-5) { pixel = float2(-1, -1); return false; }
  float aspect = resolution.x / max(resolution.y, 1.0);
  float halfH = 0.5 * c.sensorHeightMm;
  float halfW = halfH * aspect;
  float focal = max(c.focalLengthMm, 0.001);
  float ndcX = dot(v, right) / z * focal / halfW;
  float ndcY = dot(v, up) / z * focal / halfH;
#ifdef LENS_ABERRATIONS
  float r2=dot(float2(ndcX*aspect,ndcY),float2(ndcX*aspect,ndcY))/(1+aspect*aspect);
  if(r2>(1+OPT_distortion)*(1+OPT_distortion)+1e-5) { pixel=-1; return false; }
  float scale=1;
  [unroll] for(int i=0;i<5;i++) {
    float k=OPT_distortion*r2*scale*scale;
    scale-=(scale*(1+k)-1)/(1+3*k);
  }
  ndcX*=scale;
  ndcY*=scale;
#endif
  pixel = float2((ndcX + 1.0) * 0.5 * resolution.x, (1.0 - ndcY) * 0.5 * resolution.y);
  return true;
}

// Thin-lens ray: parameters `lensU` in [0,1)^2 give a point on the aperture.
// Pixels at focusDistance stay sharp; nearer/farther points defocus with
// a bokeh disk whose size is set by focal length and f-number.
void slThinLensRay(const SlCamera c, float2 pixel, float2 resolution, float2 lensU,
                   out float3 rayOrigin, out float3 rayDir) {
  float3 fwd, right, up;
  slCameraBasis(c, fwd, right, up);
  float3 dir = slCameraRay(c, pixel, resolution);
  float cosF = max(dot(dir, fwd), 1e-4);
  float3 focusPoint = c.position + dir * (c.focusDistance / cosF);
  float2 lens = slSampleDisk(lensU) * slApertureRadius(c);
  float3 lensOffset = right * lens.x + up * lens.y;
  rayOrigin = c.position + lensOffset;
  rayDir = normalize(focusPoint - rayOrigin);
}

// Exposure scale for reflected-light metering: EV100 = log2(L * 8) and
// scale = 1 / (1.2 * 2^EV100). Multiply linear radiance by this value.
float slExposureScale(float ev100, float compensation) {
  return 1.0 / (1.2 * exp2(ev100 + compensation));
}

float slEV100FromLuminance(float luminance) {
  return log2(max(luminance, 1e-6) * 8.0);
}

// Shutter time in seconds from an angular shutter (e.g. 180 deg) and fps.
float slShutterSeconds(const SlCamera c, float fps) {
  return (c.shutterAngle / 360.0) / max(fps, 1e-3);
}

// Offset in seconds for a sample in the shutter interval.
float slShutterOffset(const SlCamera c, float fps, float u) {
  return (u - 0.5) * slShutterSeconds(c, fps);
}

#endif
