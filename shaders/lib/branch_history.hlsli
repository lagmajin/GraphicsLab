// One previous-frame record per pixel. Quantization affects selection only.
// R,T each occupy 32 bits: count (8), log mean (12), log stddev (12).
uint2 encodeBranchPair(float2 value) {
  return uint2(min(round(128 * log2(1 + max(value, 0))), 4095));
}
uint2 routeTags(float2 keys) {
  return uint2(keys.x > 0 ? 1 + hash(uint(max(keys.x,0))) % 65535u : 0,
               keys.y > 0 ? 1 + hash(uint(max(keys.y,0))) % 65535u : 0);
}
uint4 packBranchRecord(BranchStats a, uint glass, float depth, uint2 tags) {
  if (glass == 0 || glass > 65535 || depth > 65504) return 0;
  uint2 pair = uint2(a.count) | (encodeBranchPair(a.mean) << 8) |
               (encodeBranchPair(sqrt(branchVariance(a))) << 20);
  return uint4(pair, glass | (f32tof16(depth) << 16), tags.x | (tags.y << 16));
}

// Parallel variance merge. No current-frame path sees a record from another
// invocation in its own draw. The estimate is never recursively written back.
BranchStats joinBranches(BranchStats a, BranchStats b) {
  BranchStats result;
  result.count = a.count + b.count;
  float2 fraction = b.count / max(result.count, 1);
  float2 delta = b.mean - a.mean;
  result.mean = a.mean + fraction * delta;
  result.m2 = a.m2 + b.m2 + delta * delta * a.count * fraction;
  return result;
}

BranchStats gatherBranches(uint start, SlCamera previous, float3 p, uint glass, uint2 tags) {
  BranchStats pool = (BranchStats)0;
  float2 at;
  if (glass == 0 || glass > 65535 || !slWorldToPixel(previous,p,iResolution.xy,at)) return pool;
  if (any(at < 0) || any(at >= iResolution.xy)) return pool;
  float expected = length(previous.position - p);
  [loop] for (int y = -1; y <= 1; ++y) {
    [loop] for (int x = -1; x <= 1; ++x) {
      int2 q = int2(at) + int2(x,y);
      if (any(q < 0) || any(q >= int2(iResolution.xy))) continue;
      uint4 record = g_photonGrid[start + uint(q.y)*uint(iResolution.x) + uint(q.x)];
      if ((record.z & 65535u) != glass) continue;
      float depth = f16tof32(record.z >> 16);
      if (abs(expected - depth) > max(0.0005, expected * 0.015)) continue;
      uint2 saved = uint2(record.w & 65535u, record.w >> 16);
      BranchStats item;
      item.count = float2(record.xy & 255u) * float2(tags == saved) * float2(tags > 0);
      item.mean = exp2(float2((record.xy >> 8) & 4095u) / 128) - 1;
      float2 sd = exp2(float2(record.xy >> 20) / 128) - 1;
      item.m2 = sd*sd*max(item.count - 1, 0);
      pool = joinBranches(pool, item);
    }
  }
  return pool;
}

// Limit the equivalent prior sample size to guard against correlated pixels
// and changing highlights. A singleton cannot supply a variance.
BranchStats limitPrior(BranchStats prior) {
  float2 variance = branchVariance(prior);
  prior.count = min(6, prior.count) * float2(prior.count >= 2);
  prior.m2 = variance * max(prior.count - 1, 0);
  return prior;
}
