// Scalar offsets start immediately after the traversal nodes. The binary
// stores 12 FP32 lanes per record, including the bit-cast integer lanes.
#if defined(ENV_WIDTH) || defined(HAS_EMISSION_MAPS)
float4 lightVector(uint i) {
  GenBvhNodeData record = g_sceneBvh[GEN_BVH_NODE_COUNT + i / 3];
  return i % 3 == 0 ? record.bmin : (i % 3 == 1 ? record.bmax : asfloat(record.links));
}
float lightScalar(uint i) {
  return lightVector(i / 4)[i % 4];
}
#endif

float2 sphereUV(float3 n) {
  float u = dot(n.xz,n.xz) > 0 ? frac(atan2(n.z,n.x) / (2 * PI_F) + 0.5) : 0;
  return float2(u, min(acos(clamp(n.y,-1.0,1.0)) / PI_F, 0.99999994));
}

#ifdef HAS_EMISSION_MAPS
float3 emissionTexel(int3 desc, int2 xy) {
  int start = desc.x + 3 * (xy.y * desc.y + xy.x);
  return float3(lightScalar(start), lightScalar(start+1), lightScalar(start+2));
}

float3 emissionLevel(int3 desc, float2 uv) {
#ifdef EMISSION_NEAREST
  return emissionTexel(desc, min(int2(frac(uv) * desc.yz), desc.yz - 1));
#else
  float2 p = frac(uv) * desc.yz - 0.5;
  int2 a = int2(floor(p));
  int2 b = (a + 1) % desc.yz;
  a = (a + desc.yz) % desc.yz;
  float2 f = frac(p);
  return lerp(lerp(emissionTexel(desc, a), emissionTexel(desc, int2(b.x,a.y)), f.x),
              lerp(emissionTexel(desc, int2(a.x,b.y)), emissionTexel(desc, b), f.x), f.y);
#endif
}
#endif

float3 emissionTexture(int material, float2 uv) {
#ifdef HAS_EMISSION_MAPS
  int3 desc = g_emissionMaps[material];
  if (desc.y > 0) return emissionLevel(desc, uv);
#endif
  return 1;
}

float3 emitted(int material, float2 uv) {
  GenMaterial m = g_materials[material];
  return m.emission * m.emissionStrength * emissionTexture(material, uv);
}

#ifdef HAS_EMISSION_MAPS
// Invert the same square-to-triangle transform used by sampleMeshLight.
float binDensity(int start, float2 bary) {
  float s = bary.x + bary.y;
  int2 bin = clamp(int2(4 * float2(s*s, bary.y / max(s, 1e-10))), 0, 3);
  int i = bin.y * 4 + bin.x;
  float lower = i > 0 ? lightScalar(start + i - 1) : 0;
  return 16 * (lightScalar(start + i) - lower);
}

float2 sampleBin(int start, float2 jitter, float u) {
  int i = 0;
  [unroll] for (int step = 8; step >= 1; step /= 2) {
    if (lightScalar(start + i + step - 1) <= u) i += step;
  }
  return (float2(i % 4, i / 4) + jitter) * 0.25;
}
#endif
