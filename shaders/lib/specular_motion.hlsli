// One deterministic pinhole path at the shutter center. The endpoint map is
// inverted against the previous map, so curved surfaces need no virtual plane.
// branch 0 follows the dominant lobe, 1 transmits, 2 reflects at first glass.
float4 pathEndpoint(SlCamera camera, float2 pixel, uint branch, out uint primaryGlass, out float3 primaryPoint) {
  primaryPoint = 0;
  primaryGlass = 0;
  float3 origin = camera.position;
  float3 dir = slCameraRay(camera, pixel, iResolution.xy);
#ifdef LAYERED_BSDF
  LayerMedia media=(LayerMedia)0;
#endif
  uint route = 17;
  [loop] for (int depth = 0; depth <= MAX_BOUNCES; ++depth) {
    Hit h = traceScene(origin, dir, frameTime(), false);
    if (depth == 0) primaryPoint = h.p;
    bool miss = h.object < 0;
    if (!miss) {
      // Adjacent triangles of the same material may share a smooth surface.
      uint id = h.object < GEN_OBJECT_COUNT ? uint(h.object) : GEN_OBJECT_COUNT + uint(h.material);
      route = hash(route ^ (id + 1) * 1973u);
      Mat m = getMaterial(h.material);
      bool glass = m.transmission > 0.01;
      bool mirror = m.metal >= 0.8;
      if (depth == 0 && branch == 2 && !glass) return float4(0,0,0,-1);
      if ((glass || mirror) && m.rough <= 0.15 && !isOceanObject(h.object)) {
        bool entering = dot(dir, h.n) < 0;
        float3 n = entering ? h.n : -h.n;
        float eta = entering ? 1.0 / m.ior : m.ior;
#ifdef LAYERED_BSDF
        if (glass) eta=layerEta(media,entering,m.ior);
#endif
        float3 nextDir = glass ? refract(dir, n, eta) : 0;
        bool reflection = !glass || dot(nextDir,nextDir) < 1e-8 ||
                          fresnelDielectric(saturate(-dot(dir,n)),eta) > 0.5;
        if (depth == 0 && glass && branch != 0) {
          if (branch == 1 && dot(nextDir,nextDir) < 1e-8) return float4(0,0,0,-2);
          reflection = branch == 2;
        }
        if (depth == 0 && glass) primaryGlass = 1 + 2*id + (entering ? 1 : 0);
#ifdef LAYERED_BSDF
        if (glass && !reflection) layerCross(media,entering,h.material);
#endif
        route = hash(route ^ (reflection ? 31u : 47u) ^ (entering ? 64u : 0u));
        dir = normalize(reflection ? reflect(dir,n) : nextDir);
        origin = h.p + MESH_RAY_EPS * dir;
        continue;
      }
    }
    if (depth == 0) return float4(0,0,0,-1); // retain ordinary optical flow
    // A sky endpoint is a direction at infinity. Keep its key disjoint.
    uint key = 1u + (route & 0x3fffffu) + (miss ? 0x400000u : 0u);
    float3 endpoint = miss ? dir : h.p;
#ifdef WIND_MOTION
    // Invert moving endpoints in rest space so the same point on a leaf
    // has the same coordinates in both frames, even behind glass.
    if (h.object >= GEN_OBJECT_COUNT && windMaterial[max(0,h.material)].x > 0) {
      GenTriangle rest = loadGenTriangle(h.object-GEN_OBJECT_COUNT);
      endpoint = rest.p0 + h.bary.x*(rest.p1-rest.p0) + h.bary.y*(rest.p2-rest.p0);
    }
#endif
    return float4(endpoint, float(key));
  }
  return float4(0,0,0,-2); // unresolved path, reject history
}
