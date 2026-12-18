// One world-space sample on every second bed vertex. Only diffuse return
// is shared. Sky, specular, visibility and solar caustics stay per hit.
struct SurfaceProbe { float3 bounce; float z; float3 n; float water; };
RWStructuredBuffer<SurfaceProbe> surfaceGI : register(u2);

[numthreads(8,8,1)]
void probe(uint3 id:SV_DispatchThreadID){
 float2 xy=(float2(id.xy)-float2(80,60))*.17;
 float4 field=sampleField(xy,0);
 Hit h=(Hit)0;
 h.p=float3(xy,field.x);
 h.n=normalize(float3(-slopeAt(xy,0),1));
 SurfaceProbe q;
 q.n=h.n;q.z=h.p.z;q.water=smoothstep(.002,.065,field.y-field.x);
 // Static rotation decorrelates neighbouring directions without temporal jitter.
 float angle=6.283185*frac(id.x*.754877666+id.y*.56984029);
 q.bounce=diffuseRays(h,16,angle);
 surfaceGI[id.x+160*id.y]=q;
}

float3 interpolateBounce(Hit h){
 float2 grid=h.p.xy/.17+float2(80,60);
 int2 cell=int2(floor(grid));
 float2 f=frac(grid);
 float water=smoothstep(.002,.065,heightAt(h.p.xy,1)-h.p.z);
 float3 sum=0;float total=0,second=0;
 [unroll]for(int k=0;k<4;k++){
  int2 offset=int2(k&1,k>>1);
  int2 ij=clamp(cell+offset,0,int2(159,119));
  SurfaceProbe q=surfaceGI[ij.x+ij.y*160];
  float2 w=lerp(1-f,f,float2(offset));
  float3 delta=float3((float2(ij)-grid)*.17,q.z-h.p.z);
  float gap=max(abs(dot(delta,h.n)),abs(dot(delta,q.n)));
  float match=smoothstep(.55,.98,dot(h.n,q.n))*(1-smoothstep(.012,.085,gap));
  float weight=w.x*w.y*match*(1-abs(water-q.water));
  sum+=weight*q.bounce;total+=weight;
  second+=weight*q.bounce.g*q.bounce.g;
 }
 // Strong disagreement usually means a foam edge crosses the footprint.
 float3 mean=sum/max(total,1e-6);
 float variance=max(0,second/max(total,1e-6)-mean.g*mean.g);
#ifdef HEADLAND_PROBE_QUALITY
 float confidence=smoothstep(.12,.38,total)*(1-smoothstep(.0006,.003,variance));
 [branch]if(confidence<1)return lerp(diffuseRays(h,8,.4),mean,confidence);
#else
 [branch]if(total<.18 || variance>.0016)return diffuseRays(h,4,.4);
#endif
 return mean;
}
