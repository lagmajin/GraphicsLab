// Compare pixels across the image without a CPU readback between draws.
// Only this immutable score plane is accessed across pixel boundaries.
uint budgetScore(uint plane, uint index, uint width, uint pixels, uint average) {
  uint x = index % width;
  // Four axial taps keep a lone bright observation from taking the whole share.
  uint center = g_photonGrid[plane+index].x;
  uint sum = 4*center;
  sum += g_photonGrid[plane+index-uint(x>0)].x;
  sum += g_photonGrid[plane+index+uint(x+1<width)].x;
  sum += g_photonGrid[plane+index-(index>=width ? width : 0)].x;
  sum += g_photonGrid[plane+index+(index+width<pixels ? width : 0)].x;
  // Integer weights in [32,96] (or [32,64] near the path cap).
  return 32 + min((sum+4)/8, average > 85 ? 32u : 64u);
}

uint pixelBudget(uint plane, uint index, uint width, uint pixels, uint average, uint pilot) {
  uint span = (pixels+15)/16;
  uint first = index % span;
  uint slots = 1 + (pixels-1-first)/span;
  uint total = 0, prefix = 0, mine = 0;
  [loop] for (uint j=0; j<slots; ++j) {
    uint other = first + j*span;
    uint weight = budgetScore(plane,other,width,pixels,average);
    if (other==index) {
      prefix = total;
      mine = weight;
    }
    total += weight;
  }
  // All pixels use identical group sums. Differences of rounded cumulative
  // budgets telescope to exactly average*slots, including partial groups.
  uint spare = min(average/2, average-pilot-1);
  spare = min(spare, average > 85 ? 128-average : (128-average)/2);
  uint pool = spare*slots;
  uint bias = hash(first) % total;
  return average-spare + ((prefix+mine)*pool+bias)/total - (prefix*pool+bias)/total;
}

#ifdef TEMPORAL_PIXELS
// Reproject the central primary hit. Sky follows rotation only. Store depth
// and identity separately from pilot statistics in alternating score banks.
uint4 temporalScore(uint previous, SlCamera cam, SlCamera prevCam, float2 pixel,
                    float meanLog, float sd) {
  float3 ray = slCameraRay(cam, pixel, iResolution.xy);
  Hit hit = traceScene(cam.position, ray, frameTime(), false);
  bool sky = hit.object < 0;
  uint id = sky ? 0 : min(uint(hit.object)+1, 65535u);
  float depth = sky ? 0 : hit.t;
  float3 p = sky ? prevCam.position + ray : hit.p;
  float2 at;
  float filtered = sd;
  if (iTime.z >= 1 && id < 65535 && slWorldToPixel(prevCam,p,iResolution.xy,at)
      && all(at >= 0) && all(at < iResolution.xy)) {
    uint4 old = g_photonGrid[previous + uint(at.y)*uint(iResolution.x) + uint(at.x)];
    if ((old.z & 65535u) == id && (old.w >> 31) != 0) {
      float expected = sky ? 0 : length(prevCam.position - p);
      float dz = abs(f16tof32(old.z >> 16) - expected);
      float prior = f16tof32((old.w >> 16) & 32767u);
      float delta = abs(f16tof32(old.w & 65535u) - meanLog);
      float confidence = saturate(1 - dz / max(0.001, 0.03 * expected))
                       * saturate(1 - delta / (0.18 + min(1.0, sd + prior)));
      // Keep at least 20% fresh variance, even under perfect agreement.
      if (confidence > 0)
        filtered = sqrt(lerp(sd*sd, prior*prior, 0.8 * confidence));
    }
  }
  uint score = uint(round(64 * filtered / (filtered + 0.15)));
  return uint4(score, asuint(sd), id | (f32tof16(depth) << 16),
               f32tof16(meanLog) | (f32tof16(filtered) << 16) | 0x80000000u);
}
#endif
