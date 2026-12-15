// Common uniforms for ShaderLab. Same source compiles to DXIL (DX12) and SPIR-V (Vulkan).
cbuffer Params : register(b0) {
  float4 iTime;       // x: seconds, y: dust active, z: studio floor height or zero
  float4 iResolution; // xy: viewport pixels, zw: optional dry-sand view size in cells
  float4 iMouse;      // xy: 0..1 (origin bottom-left), zw: dry-sand view origin (cells)
  float4 iTweakA;     // xyz: mouse drag offset (dx, dy, 0)
  float4 iTweakB;     // xyz: WASD/QE hold values, w: 1=paused
  float4 iSandGrid;   // xy: sand grid dims, zw: crest position
};

// Sand grid (only bound/populated in --sand mode): packed uint32 per cell.
// bits 0..7 type (0 empty 1 sand 2 wall 3 water), bits 8.. seed per grain.
StructuredBuffer<uint> SandGrid : register(t1);
Texture2D SandAtlas : register(t3);
SamplerState SandSamp : register(s4);

// Fullscreen triangle from SV_VertexID (no vertex buffer needed)
float4 VSMain(uint vid : SV_VertexID) : SV_POSITION {
  float2 p = float2((vid << 1) & 2, vid & 2);
  return float4(p * 2.0 - 1.0, 0.0, 1.0);
}

float2 screenUV(float4 pos) { // PS SV_POSITION is pixel coords (origin top-left in both APIs)
  float2 uv = (2.0 * pos.xy - iResolution.xy) / max(iResolution.y, 1.0);
  uv.y = -uv.y; // Y-up for both DX12 and Vulkan backends
  return uv;
}
