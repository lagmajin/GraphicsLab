// DX12 hybrid wavefront. Two GPU queues, with overflow traced inline.
// Plane 2 is RGB payload and the next record in the pixel's list.
// Keep each field contiguous: the resolve draw never needs the ray or cone.
// All addresses use the same uint4 units as the rest of the grid.
uint wfPixels() { return uint(iResolution.x)*uint(iResolution.y); }
uint wfImage() { return UW_OFFSET+UW_GRID_X*UW_GRID_Y*UW_GRID_Z; }
uint wfBase() {
  uint base=wfImage()+uint(iTweakB.x)*wfPixels()+uint(iTweakB.y);
#ifdef ADAPTIVE_PRODUCT
  base+=wfPixels();
#endif
#ifdef PRODUCT_TILE
  uint2 extent=(uint2(iResolution.xy)+PRODUCT_TILE-1)/PRODUCT_TILE;
  base+=extent.x*extent.y;
#endif
  return base;
}
uint wfIndex(uint2 p) { return p.x+p.y*uint(iResolution.x); }
uint wfLocal(uint2 p) { return p.x+(p.y % WAVE_ROWS)*uint(iResolution.x); }
#ifdef WAVE_PACKED_PATHS
static const uint wfPitch=WAVE_CAPACITY;
#else
static const uint wfPitch=2*WAVE_CAPACITY;
#endif
uint wfRecord(uint job) {
#ifdef WAVE_PACKED_PATHS
  // One ray cannot be both glossy and diffuse. The combined size is
  // bounded by pixels*spp, so reverse the second queue into the first.
  if (job>=WAVE_CAPACITY) job=2*WAVE_CAPACITY-1-job;
#endif
  return wfBase()+1+WAVE_ROWS*uint(iResolution.x)+job;
}

// State for one pixel invocation. The list links only jobs belonging to
// this pixel, so the final gather requires no floating-point atomics.
static uint wfHead=0;
#ifdef WAVE_QUEUE_COUNTS
static uint3 wfStats=0;
#endif

// Compact each group of active lanes with one counter reservation.
// Never discard overflow: a zero address means the caller still owns it.
uint wfReserve(bool second) {
  uint offset=0;
  uint width=WaveActiveCountBits(true);
  uint rank=WavePrefixCountBits(true);
  if (WaveIsFirstLane()) {
    if (second) InterlockedAdd(g_photonGrid[wfBase()].y,width,offset);
    else InterlockedAdd(g_photonGrid[wfBase()].x,width,offset);
  }
  uint slot=WaveReadLaneFirst(offset)+rank;
  if (slot>=WAVE_CAPACITY) {
#ifdef WAVE_QUEUE_COUNTS
    wfStats.z++;
#endif
    return 0;
  }
#ifdef WAVE_QUEUE_COUNTS
  wfStats+=second ? uint3(0,1,0) : uint3(1,0,0);
#endif
  return wfRecord(slot+(second ? WAVE_CAPACITY : 0));
}

#ifdef WAVE_SHADOWS
static bool wfPrimary=false;
static float3 wfThroughput=0;
static uint wfMesh=0, wfEnv=0;
static float3 wfMeshValue=0, wfEnvValue=0;

bool wfOffer(float3 origin, float3 wi, float time, int target, float3 estimate) {
  if (!wfPrimary) return false;
  bool env=target<0;
  uint record=wfReserve(env);
  if (!record) return false;
  g_photonGrid[record]=asuint(float4(origin,time));
  g_photonGrid[record+1*wfPitch]=uint4(asuint(wi),asuint(target));
  if (env) {
    wfEnv=record;
    wfEnvValue=wfThroughput*estimate;
  } else {
    wfMesh=record;
    wfMeshValue=wfThroughput*estimate;
  }
  return true;
}

void wfFinishSample(float3 transmittance) {
  // Link now, after aerial transmittance is known. The trace draw never
  // touches any pointer, and the CPU never has to read the queue lengths.
  if (wfMesh!=0) {
    g_photonGrid[wfMesh+2*wfPitch]=uint4(asuint(wfMeshValue*transmittance),wfHead);
    wfHead=wfMesh;
    wfMesh=0;
  }
  if (wfEnv!=0) {
    g_photonGrid[wfEnv+2*wfPitch]=uint4(asuint(wfEnvValue*transmittance),wfHead);
    wfHead=wfEnv;
    wfEnv=0;
  }
}

#else
// A non-delta surface at depth zero starts in air. Its two reflection
// proposals differ in direction but share the same continuation state.
static uint wfPending=0;
static uint wfResume=0;
static bool wfGlossy=false;

bool wfEnqueuePath(bool glossy, float3 origin, float3 wi, float time, uint seed,
                   float3 throughput, float previousPdf, RayFootprint cone) {
  // Reserve from the appropriate counter inside a divergent branch.
  uint record=0;
#ifdef WAVE_FIFO
  // Control experiment: compact without partitioning by scattering lobe.
  record=wfReserve(false);
#else
  [branch] if (glossy) record=wfReserve(true);
  else record=wfReserve(false);
#endif
  if (record==0) return false;
  g_photonGrid[record]=asuint(float4(origin,time));
  g_photonGrid[record+1*wfPitch]=uint4(asuint(wi),seed);
  uint4 state=asuint(float4(throughput,previousPdf));
#ifdef WAVE_FIFO
  // A PDF is nonnegative. Keep the lobe in its sign bit, including +0.
  state.w=(state.w&0x7fffffffu) | (glossy ? 0x80000000u : 0u);
#endif
  g_photonGrid[record+3*wfPitch]=state;
#if WAVE_STRIDE >= 5
  g_photonGrid[record+4*wfPitch]=uint4(asuint(cone.circular),0,0);
#endif
#ifdef SURFACE_FOOTPRINT
#if WAVE_STRIDE != 8
#error Wavefront surface records require eight uint4s
#endif
  g_photonGrid[record+5*wfPitch]=asuint(float4(cone.px,cone.py.x));
  g_photonGrid[record+6*wfPitch]=asuint(float4(cone.py.yz,cone.dx.xy));
  g_photonGrid[record+7*wfPitch]=asuint(float4(cone.dx.z,cone.dy));
#endif
  wfPending=record;
  return true;
}

void wfRestore(inout float3 throughput, inout float previousPdf, inout RayFootprint cone) {
  uint4 state=g_photonGrid[wfResume+3*wfPitch];
#ifdef WAVE_FIFO
  wfGlossy=(state.w&0x80000000u)!=0;
  state.w&=0x7fffffffu;
#endif
  throughput=asfloat(state.xyz);
  previousPdf=asfloat(state.w);
#if WAVE_STRIDE >= 5
  cone.circular=asfloat(g_photonGrid[wfResume+4*wfPitch].xy);
#else
  cone.circular=0;
#endif
#ifdef SURFACE_FOOTPRINT
  float4 a=asfloat(g_photonGrid[wfResume+5*wfPitch]);
  float4 b=asfloat(g_photonGrid[wfResume+6*wfPitch]);
  float4 c=asfloat(g_photonGrid[wfResume+7*wfPitch]);
  cone.px=a.xyz;
  cone.py=float3(a.w,b.xy);
  cone.dx=float3(b.zw,c.x);
  cone.dy=c.yzw;
#endif
}

void wfFinishSample(float3 transmittance) {
  if (wfPending!=0) {
    g_photonGrid[wfPending+2*wfPitch]=uint4(asuint(transmittance),wfHead);
    wfHead=wfPending;
    wfPending=0;
  }
}

float3 wfTracePath(float3 origin, float3 wi, float time, uint seed);
#endif

void wfSave(uint2 p, uint samples) {
#ifdef WAVE_QUEUE_COUNTS
  uint4 meta=uint4(wfHead,wfStats);
#else
  uint4 meta=uint4(wfHead,samples,0,0);
#endif
  g_photonGrid[wfBase()+1+wfLocal(p)]=meta;
}

float4 PSWaveTrace(float4 pos : SV_POSITION) : SV_TARGET {
  uint2 counts=min(g_photonGrid[wfBase()].xy,uint(WAVE_CAPACITY));
  // Dense diffuse then glossy paths, or mesh then environment visibility.
  uint start=(uint(pos.y)/WAVE_ROWS)*WAVE_ROWS;
  uint stride=min(uint(WAVE_ROWS),uint(iResolution.y)-start)*uint(iResolution.x);
  [loop] for (uint i=wfLocal(uint2(pos.xy)); i<counts.x+counts.y; i+=stride) {
    uint job=i<counts.x ? i : WAVE_CAPACITY+(i-counts.x);
    uint record=wfRecord(job);
    float4 ray=asfloat(g_photonGrid[record]);
    uint4 dir=g_photonGrid[record+1*wfPitch];
#ifdef WAVE_PATHS
    wfResume=record;
    wfGlossy=i>=counts.x;
    float3 L=wfTracePath(ray.xyz,asfloat(dir.xyz),ray.w,dir.w);
    g_photonGrid[record+2*wfPitch].xyz=asuint(asfloat(g_photonGrid[record+2*wfPitch].xyz)*L);
#else
    Hit hit=traceScene(ray.xyz,asfloat(dir.xyz),ray.w,false);
    if (hit.object!=asint(dir.w)) g_photonGrid[record+2*wfPitch].xyz=0;
#endif
  }
  return 0;
}

float4 PSWaveResolve(float4 pos : SV_POSITION) : SV_TARGET {
  uint index=wfIndex(uint2(pos.xy));
  uint local=wfLocal(uint2(pos.xy));
  // The trace draw has finished; only the next band needs these counters.
  if (local==0) g_photonGrid[wfBase()]=0;
  uint4 meta=g_photonGrid[wfBase()+1+local];
  uint image=wfImage()+index;
#ifdef WAVE_QUEUE_COUNTS
  g_photonGrid[image].xyz=asuint(float3(meta.yzw));
#else
  if (meta.x==0) return 0;
  float3 sum=0;
  uint node=meta.x;
  [loop] for (uint i=0;node!=0 && i<2*meta.y;++i) {
    uint4 payload=g_photonGrid[node+2*wfPitch];
    sum+=asfloat(payload.xyz);
    node=payload.w;
  }
  g_photonGrid[image].xyz=asuint(asfloat(g_photonGrid[image].xyz)+sum/float(meta.y));
#endif
  return 0;
}
