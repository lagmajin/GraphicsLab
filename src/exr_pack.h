#pragma once

// One thread owns two consecutive pixels in each plane (DWORD stores).
// Keep marker precision for variance history. An odd tail has one pad per plane.
static constexpr char kExrPackShader[] = R"(
StructuredBuffer<uint4> source : register(t0);
RWByteAddressBuffer outputBytes : register(u0);
cbuffer Layout : register(b0) { uint pixels; uint pitch; uint variance; uint checkOffset; };
groupshared uint invalid;

uint toHalf(float v) {
  uint bits = asuint(v);
  uint a = bits & 0x7fffffffu;
  uint s = (bits >> 16) & 0x8000u;
  // Reject nonfinite input and overflow instead of silently clipping highlights.
  if (a > 0x477fe000u) return 0x7c00u;
  if (a < 0x38800000u) {
    // float spacing at 0.5 is 2^-24, exactly one half subnormal step.
    precise float rounded = 0.5f + asfloat(a);
    return s | (asuint(rounded) - 0x3f000000u);
  }
  // Round the discarded 13 mantissa bits to nearest, ties to even.
  return s | (((a + 0xfffu + ((a >> 13) & 1u)) >> 13) - 0x1c000u);
}

uint3 packPixel(uint i) {
  if (i >= pixels) return 0;
  float4 c = asfloat(source[i]);
  if (variance != 0) outputBytes.Store(3*pitch + 4*i, asuint(c.w));
  else if (c.w != 1.0f) return 0x7c00u;
  return uint3(toHalf(c.r),toHalf(c.g),toHalf(c.b));
}

[numthreads(256,1,1)]
void main(uint3 id : SV_DispatchThreadID) {
  uint pairIndex = id.x + id.y*8388608u;
  uint lane = id.x % 256;
  if (checkOffset && lane == 0) invalid = 0;
  GroupMemoryBarrierWithGroupSync();
  uint3 a = packPixel(pairIndex*2);
  uint3 b = packPixel(pairIndex*2+1);
  // Out-of-range lanes contribute zero but must still reach both barriers.
  if (checkOffset && (any((a & 0x7c00u)==0x7c00u) || any((b & 0x7c00u)==0x7c00u)))
    InterlockedOr(invalid,1u);
  GroupMemoryBarrierWithGroupSync();
  if (pairIndex*2 >= pixels) return;
  if (checkOffset && lane == 0)
    outputBytes.Store(checkOffset + 4*(pairIndex/256), invalid ? 0u : 0x48414c46u);
  uint3 data = a | (b << 16);
  outputBytes.Store(4*pairIndex,data.x);
  outputBytes.Store(pitch + 4*pairIndex,data.y);
  outputBytes.Store(2*pitch + 4*pairIndex,data.z);
}
)";
