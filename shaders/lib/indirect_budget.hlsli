// Before the path loop, reproject the previous frame's indirect RGB
// moments into an immutable score plane. No current path controls its own
// weight or stopping time. The warm-up draw supplies frame zero's pilot.
uint ibPixels() { return uint(iResolution.x)*uint(iResolution.y); }
uint ibIndex(uint2 pixel) { return pixel.x+pixel.y*uint(iResolution.x); }
uint ibScores() {
  return UW_OFFSET + UW_GRID_X*UW_GRID_Y*UW_GRID_Z + uint(iTweakA.w)*ibPixels();
}
float4 ibDecode(uint2 packed) {
  return float4(f16tof32(packed.x),f16tof32(packed.x>>16),
                f16tof32(packed.y),f16tof32(packed.y>>16));
}
uint2 ibEncode(float4 stats) {
  return f32tof16(stats.xz) | (f32tof16(stats.yw)<<16);
}

void ibPrepare(float2 pixel) {
  uint dest = ibScores()+ibIndex(uint2(pixel));
  if (iTweakB.z<0) { g_photonGrid[dest]=0; return; }
  SlCamera cam = makeSceneCamera();
  SlCamera prev = makePrevCamera();
  if (iTime.z<1) prev=cam;
  float3 rd = slCameraRay(cam,pixel,iResolution.xy);
  Hit h = traceScene(cam.position,rd,frameTime(),false);
  float2 q;
  // Neutral priority for disocclusions. A sky sample has no surface GI.
  uint4 score = uint4(h.object<0 ? 0 : 0xffffffffu,asuint(-1.0),0,0);
  if (h.object>=0 && slWorldToPixel(prev,h.p,iResolution.xy,q) &&
      all(q>=0) && all(q<iResolution.xy)) {
    float depth = length(prev.position-h.p);
    float sum = 0;
    uint taps = 0;
    [unroll] for (int j=0; j<9; ++j) {
      int2 p = int2(q) + 2*int2(j%3-1,j/3-1);
      if (any(p<0) || any(p>=int2(iResolution.xy))) continue;
      uint4 old = g_photonGrid[ibScores()+ibPixels()+ibIndex(p)];
      if (old.w != uint(h.object+1) || abs(asfloat(old.z)-depth)>=max(.03,.08*depth)) continue;
      float4 stats = ibDecode(old.xy);
      sum += stats.w;
      taps++;
      if (j==4) { score.zw=old.xy; score.y=asuint(sqrt(max(0,stats.w))); }
    }
    if (taps>=3) {
      float sd = sqrt(sum/taps);
      score.x = uint(round(4096*min(sd,8.0)));
    } else score.x = 0xffffffffu;
  }
  g_photonGrid[dest] = score;
}

// Interleave four distant pixels. Transfer only between the extrema,
// leaving uncertain or similar pixels at their requested count.
uint ibAllocate(uint id, uint average) {
  uint span = (ibPixels()+3)/4;
  uint first = (id%span + span - hash(id/span)%span)%span;
  uint low=0xffffffffu, high=0, donor=0, receiver=0;
  [unroll] for (uint k=0; k<4; ++k) {
    uint other = k*span+(first+hash(k)%span)%span;
    if (other>=ibPixels()) continue;
    uint score = g_photonGrid[ibScores()+other].x;
    if (score==0xffffffffu) continue;
    if (score<low) { low=score; donor=other; }
    if (score>high) { high=score; receiver=other; }
  }
  if (high<=low) return average;
  // For two independent estimates the optimum n is proportional to
  // standard deviation. Shrink the transfer for noisy estimates of sigma.
  uint distance = high-low;
  uint denom = high+low+64;
  uint move = (average*distance*3+denom*2)/(denom*5);
  move = min(move,min(average/2,128-average));
  if (id==donor) return average-move;
  if (id==receiver) return average+move;
  return average;
}

void ibFinish(uint id, int count, float3 mean, float m2, float depth, int object) {
  uint4 score = g_photonGrid[ibScores()+id];
  float prior = asfloat(score.y);
  float variance = max(0,m2/max(1,count-1));
  if (prior>=0 && iTweakB.z>=0) {
    float4 stats = ibDecode(score.zw);
    // Combine within-frame variance with a between-frame correction.
    float a = count==1 ? .15 : .35;
    float3 delta = mean-stats.rgb;
    variance = lerp(stats.w,variance,a)+a*(1-a)*dot(delta,delta)/3;
    mean = lerp(stats.rgb,mean,a);
  }
  g_photonGrid[ibScores()+ibPixels()+id] =
      uint4(ibEncode(float4(mean,variance)),asuint(depth),uint(object+1));
  // RGB = actual spp, reprojected standard deviation, current-frame pilot spp.
  g_photonGrid[ibScores()-ibPixels()+id] = asuint(float4(count,score.x==0xffffffffu ? 0 : float(score.x)/4096,0,-1));
}
