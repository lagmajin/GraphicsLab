// Direct-light proposals for the generic integrator. All competing PDFs
// are expressed per steradian at the same offset ray origin.
#ifdef WAVE_PROPOSALS
#ifdef WAVE_PROPOSAL_COUNTS
// R first proposals, G successful exchanges, B independent fallbacks.
// Count before any receiver-specific rejection (e.g. below the horizon).
static uint3 proposalWork=0;
#endif
// Each participating lane supplies its own first sample. XOR is a
// permutation, so different k never alias for a given receiver. Recheck
// activity inside the divergent loop and never shuffle an inactive lane.
uint productDonor(uint k, out bool available) {
  uint lane=WaveGetLaneIndex();
  // High lane bits first to avoid sharing a sample with the nearest pixels.
  uint width=WaveGetLaneCount();
  uint high=reversebits(k)>>(32u-uint(firstbithigh(width)));
  uint other=lane^high^(high>>1);
  uint4 live=WaveActiveBallot(true);
  available=k<(1u<<uint(firstbithigh(width))) && other<width && (live[other>>5] & (1u<<(other&31u)))!=0;
#ifdef WAVE_PROPOSAL_COUNTS
  proposalWork+=available ? uint3(0,1,0) : uint3(0,0,1);
#endif
  return available ? other : lane;
}
#endif

#ifdef HAS_MESH_LIGHTS
float meshLightPdf(int index, float3 wi, float distance, float2 bary) {
  GenTriangleData t = g_sceneTriangles[index];
  float3 ng = cross(t.p1.xyz - t.p0.xyz, t.p2.xyz - t.p0.xyz);
  float c = abs(dot(ng, wi)); // existing emitters radiate on both sides
  if (c <= 0) return 0;
  float density = asfloat(t.material.z);
#ifdef HAS_EMISSION_MAPS
  if (t.material.w > 0) density *= binDensity(t.material.w-1, bary);
#endif
  return density * distance * distance * length(ng) / c;
}

// Replay a proposal from its seed without tracing a visibility ray.
Hit meshPoint(int lo, uint seed) {
  Hit emitter = (Hit)0;
  emitter.object = -1;
  if (lo >= GEN_TRIANGLE_COUNT) return emitter;
  GenTriangle tri = loadGenTriangle(lo);
  float2 r = random2(seed);
#ifdef HAS_EMISSION_MAPS
  int offset = g_sceneTriangles[lo].material.w;
  if (offset > 0) r = sampleBin(offset-1, r, uniform01(seed));
#endif
  float t = sqrt(r.x);
  emitter.object = GEN_OBJECT_COUNT + lo;
  emitter.material = tri.material;
  emitter.bary = t * float2(1-r.y,r.y);
  emitter.p = lerp(tri.p0, lerp(tri.p1, tri.p2, r.y), t);
  emitter.uv = lerp(tri.uv0, lerp(tri.uv1, tri.uv2, r.y), t);
  return emitter;
}

Hit meshProposal(uint seed) {
  float u = uniform01(seed);
  int lo = 0, hi = GEN_TRIANGLE_COUNT;
  [loop] while (lo < hi) {
    int mid = (lo + hi) / 2;
    if (asfloat(g_sceneTriangles[mid].material.y) <= u) lo = mid + 1;
    else hi = mid;
  }
  return meshPoint(lo,seed);
}

float3 sampleMeshLight(float3 origin, float3 n, float3 wo, Mat m, float specProb,
                       float time, uint seed, bool continuation, RayFootprint cone) {
#ifdef PRODUCT_CANDIDATES
  ProductSample r=(ProductSample)0;
  uint rng=hash(seed ^ 0xf3b497a1u);
  float spread=1;
#ifdef MESH_PRODUCT_DIVERSITY
  spread=.8+.2*MESH_PRODUCT_DIVERSITY;
#endif
  uint count=productBudget(m,1,spread);
#ifdef WAVE_PROPOSALS
  Hit localEmitter=meshProposal(hash(seed));
#ifdef WAVE_PROPOSAL_COUNTS
  proposalWork.x++;
#endif
#endif
  [loop] for (int k=0;k<count;++k) {
#ifdef WAVE_PROPOSALS
    Hit emitter=localEmitter;
    if (k!=0) {
      bool available;
      uint src=productDonor(k,available);
      emitter.object=WaveReadLaneAt(localEmitter.object,src);
      emitter.material=WaveReadLaneAt(localEmitter.material,src);
      emitter.p=WaveReadLaneAt(localEmitter.p,src);
      emitter.bary=WaveReadLaneAt(localEmitter.bary,src);
      emitter.uv=WaveReadLaneAt(localEmitter.uv,src);
      [branch] if (!available) emitter=meshProposal(hash(seed ^ (uint(k)*0x9e3779b9u)));
    }
#else
    Hit emitter=meshProposal(hash(seed ^ (uint(k)*0x9e3779b9u)));
#endif
    if (emitter.object<0) continue;
    float3 delta=emitter.p-origin;
    float d=length(delta);
    if (d<=MESH_RAY_EPS) continue;
    float3 wi=delta/d;
    float cosine=dot(n,wi);
    if (cosine<=0) continue;
    float pdf=meshLightPdf(emitter.object-GEN_OBJECT_COUNT,wi,d,emitter.bary);
    if (pdf<=0) continue;
    float mis=continuation ? powerWeight(pdf,bsdfPdf(n,m,wo,wi,specProb)) : 1;
    emitter.t=d;
    float3 value=pathEmission(emitter,wi,cone)*evalBSDFFull(n,m,wo,wi)*
                 (cosine*fogTransmittance(origin,wi,d)*mis/pdf);
    offerProduct(r,wi,value,emitter.object,rng,k);
  }
  productObserve(1,r.firstWeight);
  if (r.selected<=0) return 0;
#ifdef WAVE_SHADOWS
  if (wfOffer(origin,r.wi,time,r.object,productEstimate(r,count))) return 0;
#endif
  Hit visible=traceScene(origin,r.wi,time,false);
  if (visible.object!=r.object) return 0;
  return productEstimate(r,count);
#else
  Hit proposal = meshProposal(seed);
  if (proposal.object < 0) return 0;
  int lo = proposal.object - GEN_OBJECT_COUNT;
  float3 p = proposal.p;
  float3 v = p - origin;
  float d = length(v);
  if (d <= MESH_RAY_EPS) return 0;
  float3 wi = v / d;
  float cosine = dot(n, wi);
  if (cosine <= 0) return 0;
  Hit hit = traceScene(origin, wi, time, false);
  if (hit.object != GEN_OBJECT_COUNT + lo) return 0;
  float pdf = meshLightPdf(lo, wi, d, hit.bary);
  if (pdf <= 0) return 0;
  float weight = continuation ? powerWeight(pdf, bsdfPdf(n, m, wo, wi, specProb)) : 1;
  return pathEmission(hit, wi, cone) * evalBSDFFull(n, m, wo, wi) *
         (cosine * fogTransmittance(origin, wi, d) * weight / pdf);
#endif
}
#endif

#ifdef SAMPLE_ENVIRONMENT
#ifdef ENV_WIDTH
// Contiguous float4 RGB/PDF followed by column CDFs and one row CDF.
float4 envCell(int x, int y) {
  return lightVector(y * ENV_WIDTH + x);
}
float4 mapLookup(float3 wi) {
  float u = frac(atan2(wi.z, wi.x) / (2 * PI_F) + 0.5);
  float v = acos(clamp(wi.y, -1.0, 1.0)) / PI_F;
  return envCell(min(int(u * ENV_WIDTH), ENV_WIDTH-1),
                 min(int(v * ENV_HEIGHT), ENV_HEIGHT-1));
}
int envBin(float u, int row) {
  int lo = 0, hi = row < 0 ? ENV_HEIGHT : ENV_WIDTH;
  [loop] while (lo < hi) {
    int mid = (lo + hi) / 2;
    float cdf;
    [branch] if (row < 0) cdf = lightScalar(5 * ENV_WIDTH * ENV_HEIGHT + mid);
    else cdf = lightScalar(4 * ENV_WIDTH * ENV_HEIGHT + row * ENV_WIDTH + mid);
    if (cdf <= u) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}
#endif

float environmentPdf(float3 wi, float3 sunDir) {
#ifdef ENV_WIDTH
  return mapLookup(wi).w;
#else
  // Wide support plus a cone around the solar aureole. The solar disk
  // itself already has a separate direct-light estimator.
  return 0.5 / (4 * PI_F) + (dot(wi, sunDir) >= 0.98 ? 0.5 / (2 * PI_F * 0.02) : 0);
#endif
}

#ifdef ENV_WIDTH
float3 mapProposal(inout uint seed, out float4 cell) {
  float2 u = random2(seed);
  int y = envBin(u.y, -1);
  int x = envBin(u.x, y);
  float2 jitter = random2(seed);
  float phi = ((x + jitter.x) / ENV_WIDTH - 0.5) * (2 * PI_F);
  float mu = lerp(cos(PI_F * y / ENV_HEIGHT), cos(PI_F * (y+1) / ENV_HEIGHT), jitter.y);
  float r = sqrt(saturate(1.0 - mu*mu));
  float3 wi = float3(r*cos(phi), mu, r*sin(phi));
  cell = envCell(x, y);
  return wi;
}
#endif

float3 sampleEnvironment(float3 origin, float3 n, float3 wo, Mat m, float specProb,
                         float time, uint seed, bool continuation,
                         SlAtmosphere a, float3 sunDir, int sunIdx) {
#ifdef PRODUCT_CANDIDATES
  ProductSample r=(ProductSample)0;
  uint rng=hash(seed ^ 0x1b7651efu);
  float spread=1;
#ifdef ENV_PRODUCT_SPREAD
  spread=.7+.3*sqrt(sqrt(ENV_PRODUCT_SPREAD));
#endif
  uint count=productBudget(m,2,spread);
#if defined(WAVE_PROPOSALS) && defined(ENV_WIDTH)
  float4 localCell;
  float3 localWi=mapProposal(seed,localCell);
#ifdef WAVE_PROPOSAL_COUNTS
  proposalWork.x++;
#endif
#endif
  [loop] for (int k=0;k<count;++k) {
#endif
#ifdef ENV_WIDTH
#ifdef WAVE_PROPOSALS
  float4 cell=localCell;
  float3 wi=localWi;
  if (k!=0) {
    bool available;
    uint src=productDonor(k,available);
    cell=WaveReadLaneAt(localCell,src);
    wi=WaveReadLaneAt(localWi,src);
    [branch] if (!available) wi=mapProposal(seed,cell);
  }
#else
  float4 cell;
  float3 wi = mapProposal(seed,cell);
#endif
  float pdf = cell.w;
#else
  float2 u = random2(seed);
  float3 axis = sunDir;
  float3 t = normalize(cross(axis, abs(axis.z) < 0.99 ? float3(0,0,1) : float3(0,1,0)));
  float phi = u.y * 2 * PI_F;
  float z = u.x < 0.5 ? u.x * 0.04 : (u.x - 0.5) * 4;
  float3 wi = axis * (1-z) + sqrt(z * (2-z)) * (t*cos(phi) + cross(axis,t)*sin(phi));
  float pdf = environmentPdf(wi, sunDir);
#endif
  float cosine = dot(n, wi);
#ifdef PRODUCT_CANDIDATES
  if (cosine <= 0 || pdf <= 0) continue;
#else
  if (cosine <= 0 || pdf <= 0) return 0;
  Hit blocker = traceScene(origin, wi, time, false);
  if (blocker.object >= 0) return 0;
#endif
#ifdef ENV_WIDTH
  float3 Le = cell.rgb;
#else
  float3 Le = envRadiance(origin, wi, a, sunDir, false, sunIdx);
#endif
  float weight = continuation ? powerWeight(pdf, bsdfPdf(n, m, wo, wi, specProb)) : 1;
  float3 value=Le * evalBSDFFull(n, m, wo, wi) *
               (cosine * fogTransmittance(origin, wi, VOLUME_FAR) * weight / pdf);
#ifdef PRODUCT_CANDIDATES
  offerProduct(r,wi,value,-1,rng,k);
  }
  productObserve(2,r.firstWeight);
  if (r.selected<=0) return 0;
#ifdef WAVE_SHADOWS
  if (wfOffer(origin,r.wi,time,-1,productEstimate(r,count))) return 0;
#endif
  Hit visible=traceScene(origin,r.wi,time,false);
  if (visible.object>=0) return 0;
  return productEstimate(r,count);
#else
  return value;
#endif
}
#endif
