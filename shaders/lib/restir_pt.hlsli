// One-generation random replay in primary sample space. Keep the camera
// sample local. Store only fresh reservoirs to avoid recursive correlations.
struct PtState {
  uint3 key;
  float mass, target;
  float3 p, n;
  int objectId;
  float3 fresh, reused, transmittance;
  uint accepted;
};
uint ptAddress(uint2 pixel, uint bank) {
  uint pixels = uint(iResolution.x)*uint(iResolution.y);
  return pgBase() - (6-3*bank)*pixels + 3*(pixel.x+pixel.y*uint(iResolution.x));
}
void ptOffer(inout PtState r, uint3 key, float3 value, inout uint rng) {
  float peak = max(value.x,max(value.y,value.z));
  // Positive support even for paths that were black at the source.
  float t = 1 + peak/(.1+peak);
  r.mass += t;
  if (uniform01(rng)*r.mass<t) { r.key=key; r.target=t; }
  r.fresh += value;
}
void ptStore(PtState r, uint2 pixel, int count) {
  uint a = ptAddress(pixel,uint(iTime.z)&1);
  g_photonGrid[a] = uint4(r.key,asuint(r.mass/(count*r.target)));
  g_photonGrid[a+1] = uint4(asuint(r.p),asuint(r.objectId));
  g_photonGrid[a+2] = asuint(float4(r.n,0));
}
bool ptLoad(PtState r, SlCamera prev, int tap, uint rotation, out uint3 key, out float weight) {
  key=0; weight=0;
  float2 uv;
  if (r.objectId<0 || !slWorldToPixel(prev,r.p,iResolution.xy,uv)) return false;
  int2 q = int2(floor(uv));
  if (tap>0) {
    uint k = (rotation+tap)&3;
    int d = k<2 ? 1 : -1;
    q += (k&1) ? int2(d,0) : int2(0,d);
  }
  if (any(q<0) || any(q>=int2(iResolution.xy))) return false;
  uint a = ptAddress(uint2(q),1-(uint(iTime.z)&1));
  uint4 hit = g_photonGrid[a+1];
  if (asint(hit.w)!=r.objectId || dot(r.n,asfloat(g_photonGrid[a+2].xyz))<.95) return false;
  float radius = length(r.p-prev.position)*4/iResolution.y;
  if (length(asfloat(hit.xyz)-r.p)>radius) return false;
  uint4 sampleData = g_photonGrid[a];
  key=sampleData.xyz;
  weight=asfloat(sampleData.w);
  return weight>0 && isfinite(weight);
}
