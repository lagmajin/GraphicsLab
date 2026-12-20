#pragma once
#include <windows.h>
#include <cstdint>
#include <vector>
#include <string>

// Keep in sync with the packet radius normalization in splat.hlsl.
inline constexpr unsigned studioGrains = 36;

// Generated scene geometry (scene_generated.bin, StructuredBuffers t5/t6).
// Records use only float4/int4 so DXIL and SPIR-V layouts are identical.
inline constexpr uint32_t kSceneTriangleStride = 160; // GenTriangleData
inline constexpr uint32_t kSceneBvhNodeStride = 48;   // GenBvhNodeData
// Caustic photon grid (RWStructuredBuffer<uint4> u7, written by the
// photon pixel shader and read by the main pass). Dims must match the
// PHOTON_GRID_* defines in the shader.
inline constexpr uint32_t kPhotonGridX = 256, kPhotonGridY = 96, kPhotonGridZ = 256;
// Fine focus grid plus a coarse underwater grid in the same buffer.
inline constexpr uint32_t kPhotonFineCells = kPhotonGridX * kPhotonGridY * kPhotonGridZ;
inline constexpr uint32_t kUnderwaterGridX = 320, kUnderwaterGridY = 96, kUnderwaterGridZ = 320;
inline constexpr uint32_t kPhotonCells = kPhotonFineCells + kUnderwaterGridX * kUnderwaterGridY * kUnderwaterGridZ;
inline constexpr uint32_t kPhotonCount = 1u << 20; // traced photons per frame

// Shared uniform block. Layout is float4-only so HLSL cbuffer packing
// matches in both DXIL and SPIR-V:
//   cbuffer Params : register(b0) { float4 iTime; float4 iResolution; float4 iMouse; float4 iTweakA; float4 iTweakB; float4 iSandGrid; };
struct Uniforms {
  float iTime;        float sandDust; float sandFloor; float mpmPlayback;
  float iResolutionX; float iResolutionY; float viewWidth; float viewHeight;
  float iMouseX;      float iMouseY;      float viewX; float viewY;
  float iTweakAX;     float iTweakAY;     float iTweakAZ; float iTweakAW;
  float iTweakBX;     float iTweakBY;     float iTweakBZ; float iTweakBW;
  float iSandGridX;   float iSandGridY;   float iSandGridZ; float iSandGridW; // xy: grid dims, zw: cone center x / peak y
};
static_assert(sizeof(Uniforms) == 96, "uniform block must be 6x float4");
inline unsigned splatVertices(const Uniforms& u) {
  return 6 * (u.sandFloor <= 0 ? 1u : u.mpmPlayback > 0 ? 16u : studioGrains);
}

struct IRenderer {
  // Optional disjoint float4 image after the photon cells in the storage buffer.
  bool inlineRays = false;
  bool adaptivePixels = false; // draw pilot and additional camera paths separately
  uint32_t historyCells = 0; // persistent GPU-only tail, excluded from clears and readback
  uint32_t linearPixels = 0; // set before init for offline sequences only
  virtual ~IRenderer() = default;
  virtual bool init(HWND hwnd, uint32_t w, uint32_t h) = 0;
  // vs/ps blobs: DXIL (.dxil) for DX12, SPIR-V (.spv) for Vulkan. Returns false on failure.
  virtual bool setShaders(const std::vector<uint8_t>& vs, const std::vector<uint8_t>& ps) = 0;
  virtual void resize(uint32_t w, uint32_t h) = 0;
  // Optional sand-grid upload (packed uint32 cells). Default: no-op.
  virtual void setSandData(const uint32_t* /*data*/, int /*w*/, int /*h*/) {}
  // Optional instanced grain-splat pass (one quad per grain). Default: none.
  virtual bool setSplatShaders(const std::vector<uint8_t>& /*vs*/, const std::vector<uint8_t>& /*ps*/, int /*cellCount*/) { return false; }
  // Headless capture: copy the last presented frame to a PNG file.
  virtual bool capturePNG(const std::string& /*path*/) { return false; }
  // Sorted per-grain instance data (uint4 x N) for the splat pass.
  virtual void setSplatInstances(const uint32_t* /*data*/, int /*count*/) {}
  // Baked grain atlas texture (pitched mip chain). Default: no-op.
  virtual bool setAtlasTexture(const uint8_t* /*data*/, int /*w*/, int /*h*/, int /*mips*/,
                               const uint32_t* /*offsets*/, const uint32_t* /*pitches*/, int /*totalBytes*/) { return false; }
  // Optional caustic photon pass: a vertex shader that traces photons and
  // accumulates them into the photon grid. Default: no-op.
  virtual bool setPhotonShaders(const std::vector<uint8_t>& /*vs*/, const std::vector<uint8_t>& /*ps*/) { return false; }
  // Optional debug readback of the photon grid (uint4 per cell) to a file.
  virtual bool dumpPhotonGrid(const std::string& /*path*/, bool /*linear*/ = false) { return false; }
  // Optional scene geometry upload (triangles in BVH leaf order + BVH nodes). Default: no-op.
  virtual bool setSceneGeometry(const uint8_t* /*triangles*/, uint32_t /*triangleCount*/,
                                const uint8_t* /*bvh*/, uint32_t /*bvhNodeCount*/) { return false; }
  virtual void draw(const Uniforms& u) = 0;
  virtual void shutdown() = 0;
};

std::string findDxc();
bool compileShader(const std::string& dxcPath, bool vulkan,
                   const std::string& hlslPath,
                   const std::string& vsOut, const std::string& psOut,
                   std::string& logOut,
                   const std::string& photonPsOut = "", bool inlineRays = false,
                   bool waveQueues = false);
