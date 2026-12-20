#ifndef SKIP_CAUSTIC_PHOTONS
#error ReSTIR requires the free photon prepass
#endif

// Upper two bits identify the proposal. Lower bits are a point ID or a
// replay seed. Replay keeps barycentrics / map jitter fixed across receivers.
static const uint DI_MESH = 0x40000000u;
static const uint DI_MAP = 0x80000000u;
static const uint DI_FAMILIES = 0
#if GEN_POINT_COUNT > 0
  + 1
#endif
#ifdef HAS_MESH_LIGHTS
  + 1
#endif
#ifdef ENV_WIDTH
  + 1
#endif
;

#ifdef LIGHT_BVH_BASE
#include "light_bvh.hlsli"
#endif
#ifdef DI_RAY_COUNTS
static uint diRays = 0;
static uint diCacheReads = 0;
#endif

struct DiContext {
  Hit h;
  Mat m;
  float3 wo;
  float time, specProb;
  bool continuation;
  RayFootprint cone;
};

struct DiReservoir {
  uint id, leaf;
  float total, M, selectedTarget;
  float3 selectedValue;
#ifdef STABLE_DI
  uint fallbackId, fallbackLeaf;
  float fallbackW, fallbackTarget, winnerW;
  float3 fallbackValue;
  float3 integrated;
#endif
};

// Work in the receiver-independent proposal domain. Each family's RGB
// already includes its reciprocal proposal PDF and the original MIS weight.
float3 diValue(DiContext ctx, uint key, uint leaf, bool testVisibility) {
  Hit h = ctx.h;
  Mat m = ctx.m;
  float3 origin = h.p + .002*h.n;
  uint seed = key & 0x3fffffffu;
  float3 wi = 0, Le = 0;
  float pdf = 0, d = 0;
  int expected = -1;
#if GEN_POINT_COUNT > 0
  if (key < DI_MESH) {
    GenLight L = g_lights[key];
    float3 delta = L.position - h.p;
    d = length(delta);
    wi = delta / max(d,1e-5);
    float c = dot(h.n,wi);
    if (c <= 0 && m.leaf <= 0) return 0;
    if (testVisibility) {
      float3 start = h.p + h.n*(c<0 ? -.002 : .002);
      float3 segment = L.position-start;
#ifdef DI_RAY_COUNTS
      diRays++;
#endif
      Hit blocker = traceBounded(start,normalize(segment),ctx.time,true,-1,length(segment),0);
      if (blocker.object>=0) return 0;
    }
    float3 E = L.color * L.intensity / max(d*d,1e-4) * fogTransmittance(h.p,wi,d);
    if (c <= 0) return E * m.albedo * (1-m.metal) * m.leaf * (-c/PI_F);
    return E * evalBSDFFull(h.n,m,ctx.wo,wi) * c;
  }
#endif
#ifdef HAS_MESH_LIGHTS
  if ((key & DI_MESH) != 0) {
#ifdef LIGHT_BVH_MESH
    Hit emitter = meshPoint(g_sceneBvh[LIGHT_BVH_BASE+leaf].links.z,seed);
#else
    Hit emitter = meshProposal(seed);
#endif
    if (emitter.object < 0) return 0;
    float3 v = emitter.p-origin;
    d = length(v);
    if (d <= MESH_RAY_EPS) return 0;
    wi = v/d;
    expected = emitter.object;
    emitter.t = d;
    pdf = meshLightPdf(expected-GEN_OBJECT_COUNT,wi,d,emitter.bary);
    Le = pathEmission(emitter,wi,ctx.cone);
  }
#endif
#ifdef ENV_WIDTH
  if ((key & DI_MAP) != 0) {
    float4 cell;
    wi = mapProposal(seed,cell);
    d = VOLUME_FAR;
    pdf = cell.w;
    Le = cell.rgb;
  }
#endif
  float c = dot(h.n,wi);
  if (c <= 0 || pdf <= 0) return 0;
  if (testVisibility) {
#ifdef DI_RAY_COUNTS
    diRays++;
#endif
    if (traceScene(origin,wi,ctx.time,false).object != expected) return 0;
  }
  float mis = ctx.continuation ? powerWeight(pdf,bsdfPdf(h.n,m,ctx.wo,wi,ctx.specProb)) : 1;
  return Le * evalBSDFFull(h.n,m,ctx.wo,wi) * (c*fogTransmittance(origin,wi,d)*mis/pdf);
}

void diOffer(inout DiReservoir r, DiContext ctx, uint id, uint leaf, float W,
             float count, float confidence, bool testVisibility, inout uint rng) {
  float3 value = diValue(ctx,id,leaf,testVisibility);
  // Positive support for samples hidden here but visible after reprojection.
#ifdef STABLE_DI
  if (!(W>0) || !isfinite(W) || !all(isfinite(value))) return;
  float target=max(1e-8,confidence*length(value));
  // A second, count-proportional draw bounds the amplification of a rare
  // winner. Use a separate random stream to preserve stratified proposals.
  if ((hash(rng ^ 0x67ebc126u)>>8)*(1.0/16777216.0)*(r.M+count)<count) {
    r.fallbackId=id; r.fallbackLeaf=leaf; r.fallbackW=W;
    r.fallbackTarget=target; r.fallbackValue=value;
  }
#else
  float target = max(1e-6,confidence*dot(value,float3(.2126,.7152,.0722)));
#endif
  float weight = target * W * count;
  r.total += weight;
  r.M += count;
  if (uniform01(rng)*r.total < weight) {
    r.id = id;
    r.leaf = leaf;
    r.selectedTarget = target;
#ifdef STABLE_DI
    r.winnerW=W;
#endif
    r.selectedValue = value;
  }
}

#ifdef STABLE_DI
void diFinalize(inout DiReservoir r, uint rng) {
  if (r.M<=0) return;
  const float mixRate=.08;
  if ((hash(rng ^ 0x18f54b97u)>>8)*(1.0/16777216.0)<mixRate) {
    r.id=r.fallbackId; r.leaf=r.fallbackLeaf; r.selectedValue=r.fallbackValue;
    r.selectedTarget=r.fallbackTarget; r.winnerW=r.fallbackW;
  }
  // Use the actual mixture probability for either draw. diWeight then
  // returns W_i / (mixRate + (1-mixRate)*target_i*W_i/mean).
  r.selectedTarget=lerp(r.selectedTarget,r.total/(r.M*r.winnerW),mixRate);
}
#endif

DiReservoir diFresh(DiContext ctx, inout uint rng, bool integrate) {
  DiReservoir r = (DiReservoir)0;
  [loop] for (uint i=0; i<RESTIR_CANDIDATES; ++i) {
    float u = (i+uniform01(rng))*DI_FAMILIES/RESTIR_CANDIDATES;
    uint family = min(uint(u),DI_FAMILIES-1);
    uint id = hash(rng ^ 0xa71231b5u) & 0x3fffffffu;
#ifdef ENV_WIDTH
    if (family == DI_FAMILIES-1) id |= DI_MAP;
#endif
    uint leaf = 0;
    float invProposal = DI_FAMILIES;
#ifdef HAS_MESH_LIGHTS
    if (family == (GEN_POINT_COUNT > 0 ? 1u : 0u)) {
      id |= DI_MESH;
#ifdef LIGHT_BVH_MESH
      float pmf;
      uint node = sampleLightTree(LIGHT_BVH_MESH,u-family,ctx.h.p,ctx.h.n,pmf);
      leaf = node-LIGHT_BVH_BASE;
      // diValue includes the original MIS density. Replace only the
      // discrete triangle PMF, retaining its conditional texture bins.
      invProposal *= g_sceneBvh[node].bmin.w / pmf;
#endif
    }
#endif
#if GEN_POINT_COUNT > 0
    if (family == 0) {
#ifdef LIGHT_BVH_POINT
      float pmf;
      uint node = sampleLightTree(LIGHT_BVH_POINT,u,ctx.h.p,ctx.h.n,pmf);
      id = g_sceneBvh[node].links.z;
      invProposal /= pmf;
#else
      id = pointIds[min(uint(u*GEN_POINT_COUNT),uint(GEN_POINT_COUNT-1))];
      invProposal *= GEN_POINT_COUNT;
#endif
    }
#endif
#ifdef STABLE_DI
    if (integrate) {
      // Integrate primary strata directly. Preserve the RNG schedule used
      // for proposal jitter and selecting spatial neighbors.
      r.integrated+=diValue(ctx,id,leaf,true)*(invProposal/RESTIR_CANDIDATES);
      uniform01(rng);
      continue;
    }
#endif
    diOffer(r,ctx,id,leaf,invProposal,1,1,false,rng);
  }
  return r;
}

float diWeight(DiReservoir r) {
  return r.total / (r.M * r.selectedTarget);
}

uint diAddress(uint2 p, uint bank) {
  uint2 size = uint2(iResolution.xy);
  return UW_OFFSET + UW_GRID_X*UW_GRID_Y*UW_GRID_Z +
         (uint(iTweakB.w)+2*bank)*size.x*size.y + 2*(p.x+p.y*size.x);
}

void diMerge(inout DiReservoir r, DiContext ctx, bool visible, int2 p, uint bank,
             float depth, float cap, inout uint rng) {
  if (any(p<0) || any(p>=int2(iResolution.xy))) return;
  uint addr = diAddress(p,bank);
  uint4 raw = g_photonGrid[addr];
  float4 sampleData = asfloat(raw);
  sampleData.z = raw.z & 255u;
  if (sampleData.z <= 0 || abs(sampleData.w-depth) > max(.025,.04*depth)) return;
  float4 surface = asfloat(g_photonGrid[addr+1]);
  if (surface.w != ctx.h.material || dot(surface.xyz,ctx.h.n)<.9) return;
  float confidence = 1;
#ifdef DI_VIS_CACHE
  // Only spatial reuse consumes the current frame's cache. Temporal
  // reprojection imports W without assuming previous visibility.
  if (bank == (uint(iTime.z)&1)) {
#ifdef STABLE_DI
    if (sampleData.y < 0) confidence = .35;
#else
    if (sampleData.y < 0) confidence = .08;
#endif
#ifdef DI_RAY_COUNTS
    diCacheReads++;
#endif
  }
#endif
  diOffer(r,ctx,raw.x,(raw.z>>8)&0x7fffffu,abs(sampleData.y),
          min(cap,sampleData.z),confidence,visible,rng);
}

void diPrepass(float2 pixel) {
  SlCamera cam = makeSceneCamera();
  float3 rd = slCameraRay(cam,pixel,iResolution.xy);
  float pitch = cam.sensorHeightMm / (max(cam.focalLengthMm,.001)*iResolution.y);
  Hit h = traceBounded(cam.position,rd,frameTime(),false,-1,1e9,pitch);
  uint frame = uint(iTime.z);
  uint addr = diAddress(uint2(pixel),frame&1);
  if (h.object < 0) {
    g_photonGrid[addr] = 0;
    return;
  }
  uint rng = hash(addr ^ hash(frame+RESEARCH_SEED+71u));
  DiContext ctx = (DiContext)0;
  ctx.h = h;
  ctx.m = getMaterial(h.material);
  ctx.wo = -rd;
  ctx.time = frameTime();
  // Unfiltered proxy only. Destination shading reevaluates the actual MIS and footprint.
  DiReservoir r = diFresh(ctx,rng,false);
  if (frame > 0) {
    SlCamera prev = makePrevCamera();
    float2 q;
    if (slWorldToPixel(prev,h.p,iResolution.xy,q))
      diMerge(r,ctx,false,int2(floor(q)),(frame&1)^1,length(prev.position-h.p),4*RESTIR_CANDIDATES,rng);
  }
#ifdef STABLE_DI
  diFinalize(r,rng);
#endif
  float W = diWeight(r);
  // M <= (1 + 4) * 32. Store a relative leaf index alongside it.
  uint packed = uint(r.M) | (r.leaf << 8);
#ifdef DI_VIS_CACHE
  if (all(diValue(ctx,r.id,r.leaf,true)<=0)) W = -W;
#ifdef DI_RAY_COUNTS
  packed |= (diRays << 31);
#endif
#endif
  g_photonGrid[addr] = uint4(r.id,asuint(W),packed,asuint(h.t));
  g_photonGrid[addr+1] = asuint(float4(h.n,h.material));
}

float3 diLighting(Hit h, Mat m, float3 wo, float time, uint rng, int2 pixel,
                  float specProb, bool continuation, RayFootprint cone) {
  DiContext ctx;
  ctx.h = h; ctx.m = m; ctx.wo = wo; ctx.time = time;
  ctx.specProb = specProb; ctx.continuation = continuation; ctx.cone = cone;
  DiReservoir r = diFresh(ctx,rng,pixel.x>=0);
  if (pixel.x>=0) {
    // Keep fresh and reused estimates separate in cache mode. This avoids
    // trusting the cache for fresh samples and traces at most two winners.
#ifdef DI_VIS_CACHE
    const bool visible = false;
#ifdef STABLE_DI
    float3 freshValue = r.integrated;
#else
    float3 freshValue = diValue(ctx,r.id,r.leaf,true)*diWeight(r);
#endif
    r = (DiReservoir)0;
#elif defined(RESTIR_VISIBILITY)
    const bool visible = true;
    DiReservoir fresh = r;
    r = (DiReservoir)0;
    diOffer(r,ctx,fresh.id,fresh.leaf,diWeight(fresh),fresh.M,1,true,rng);
#else
    const bool visible = false;
#endif
    uint bank = uint(iTime.z)&1;
    float depth = length(makeSceneCamera().position-h.p);
    diMerge(r,ctx,visible,pixel,bank,depth,RESTIR_CANDIDATES,rng);
    [loop] for (int k=0; k<3; ++k) {
      int2 offset = int2(random2(rng)*9)-4;
      diMerge(r,ctx,visible,pixel+offset,bank,depth,RESTIR_CANDIDATES,rng);
    }
#ifdef DI_VIS_CACHE
    if (r.M == 0) return freshValue;
#ifdef STABLE_DI
    diFinalize(r,rng);
#endif
    float3 reusedValue = diValue(ctx,r.id,r.leaf,true)*diWeight(r);
#ifdef STABLE_DI
    return lerp(freshValue,reusedValue,.25*r.M/(RESTIR_CANDIDATES+r.M));
#else
    return lerp(freshValue,reusedValue,r.M/(RESTIR_CANDIDATES+r.M));
#endif
#else
    if (visible) return r.selectedValue*diWeight(r);
#endif
  }
  return diValue(ctx,r.id,r.leaf,true)*diWeight(r);
}
