// Air outside closed, properly nested volumes. Reflection never crosses a boundary.
struct LayerMedia {
  int ids[MAX_BOUNCES+1];
  int depth;
};

float layerEta(LayerMedia stack, bool entering, float ior) {
  int parent=stack.depth-(entering ? 1 : 2);
  float outside=parent<0 ? 1 : getMaterial(stack.ids[max(parent,0)]).ior;
  return entering ? outside/ior : ior/outside;
}

void layerCross(inout LayerMedia stack, bool entering, int id) {
  if (entering) {
    stack.ids[stack.depth]=id;
    ++stack.depth;
  } else stack.depth=max(0,stack.depth-1);
}

float3 layerExtinction(LayerMedia stack) {
  if (stack.depth==0) return 0;
  Mat m=getMaterial(stack.ids[stack.depth-1]);
  return m.absorption+m.scatter;
}

#ifdef WALK_COAT
#include "coat_walk_table.hlsli"
#ifdef COAT_AZIMUTH
#include "coat_phase.hlsli"
// Poisson kernel centered on opposite tangents. Every cosine mode
// factorizes across directions. Cancel the polar sines before division.
float coatPhaseScale(float rough, float2 mu) {
  float r=clamp(rough*16-1,0,15);
  uint i=min(uint(r),14u);
  float2 ab=lerp(coatPhase[i],coatPhase[i+1],r-i);
  float2 d=1-ab.y*mu*mu;
  return ab.x*rsqrt(d.x*d.y);
}
float coatAzimuth(float rough, float2 mu, float tangentDot) {
  float k=coatPhaseScale(rough,mu);
  float2 s2=1-mu*mu;
  float q2=k*k*s2.x*s2.y;
  float signedMoment=k*clamp(tangentDot,-1,1);
  return (1-q2)/max(1+q2+2*signedMoment,1e-4);
}
#endif
float4 walkEnergy(float rough, float mu) {
  float2 uv=float2(32*sqrt(saturate(mu)),clamp(rough*16-1,0,15));
  uint2 cell=min(uint2(uv),uint2(31,14));
  float2 w=uv-cell;
  uint i=33*cell.y+cell.x;
  return lerp(lerp(walkTable[i],walkTable[i+1],w.x),
              lerp(walkTable[i+33],walkTable[i+34],w.x),w.y);
}
#endif

#ifdef ROUGH_PLASTIC
#include "coat_energy_table.hlsli"
float4 coatEnergy(float rough, float mu) {
  float2 uv=float2(sqrt(saturate(mu)),saturate(rough))*32;
  uint2 cell=min(uint2(uv),31u);
  float2 w=uv-cell;
  uint i=33*cell.y+cell.x;
  return lerp(lerp(coatTable[i],coatTable[i+1],w.x),
              lerp(coatTable[i+33],coatTable[i+34],w.x),w.y);
}
#endif

// Air / clear resin (IOR 1.5) / pigment. Treat the internally reflected
// diffuse field as isotropic. By reciprocity, the escape fraction is the
// hemispherical external transmittance divided by eta^2.
float3 paintLayer(Mat m, float3 n, float3 wo, float3 wi, float3 h) {
  float nv=saturate(dot(n,wo)), nl=saturate(dot(n,wi));
  float a=m.coatRough;
#ifdef WALK_COAT
  // Match the height-correlated Smith walk's first bounce exactly.
  float4 v=walkEnergy(a,nv), l=walkEnergy(a,nl);
  float2 mu=float2(nv,nl);
  float a2=a*a*a*a;
  float2 root=sqrt(a2+(1-a2)*mu*mu);
  float spec=dielectric15(saturate(dot(wo,h)))*D_GGX(n,h,a)*
             (.5/max(dot(mu,root.yx),1e-12));
  // Project the multi-hit part onto a reciprocal separable lobe.
  float multi=v.y*l.y/(PI_F*max(v.z,1e-10));
#ifdef COAT_AZIMUTH
  multi*=coatAzimuth(a,mu,dot(wo,wi)-nv*nl);
#endif
  spec+=multi;
  float tv=v.x, tl=l.x, internalR=v.w;
#else
  float spec=dielectric15(saturate(dot(wo,h)))*D_GGX(n,h,a)*
             (.25*smithOverCos(nv,a)*smithOverCos(nl,a));
#ifdef ROUGH_PLASTIC
  float4 v=coatEnergy(a,nv), l=coatEnergy(a,nl);
  float tv=v.y, tl=l.y, internalR=v.z;
#ifdef COAT_SCATTER
  // Reciprocal two-sided completion. The internal projected measure is
  // eta^2 times the external measure. Both sides share one normalization.
  float dv=max(0,1-v.x-v.y), dl=max(0,1-l.x-l.y);
  float outsideLoss=max(0,1-ggxEnergy(a,nv).w-v.w);
  float insideLoss=max(0,1-internalR-v.w/2.25);
  float norm=max(1e-7,outsideLoss+2.25*insideLoss);
  float insideFraction=2.25*insideLoss/norm;
  spec+=dv*dl/(PI_F*norm);
  tv+=dv*insideFraction;
  tl+=dl*insideFraction;
  internalR+=insideLoss*insideFraction;
#endif
#else
  float4 v=ggxEnergy(a,nv), l=ggxEnergy(a,nl);
  float gain=scatterGain(.091778.xxx,1-v.z).x;
  float rv=v.y+gain*(1-v.x), rl=l.y+gain*(1-l.x);
  float tv=1-rv, tl=1-rl, internalR=1-(1-v.w-gain*v.z)/2.25;
  spec+=gain*(1-v.x)*(1-l.x)/(PI_F*max(v.z,1e-10));
#endif
#endif
  float3 base=saturate(m.albedo);
  float3 pigment=base/(PI_F*max(1-base*internalR,1e-6));
  // For metal flakes keep a directional first encounter. Approximate later
  // returns by the same isotropic field, using the substrate F0 as its tint.
  if (m.metal>0) {
    float3 vo=-refract(-wo,n,1.0/1.5), li=-refract(-wi,n,1.0/1.5);
    float3 hh=normalize(vo+li);
    Mat inner=m;
    inner.metal=1;
    float3 flake=energyBase(inner,saturate(dot(n,vo)),saturate(dot(n,li)),
                            saturate(dot(vo,hh)),D_GGX(n,hh,m.rough));
    pigment+=m.metal*(flake-base/PI_F);
  }
  return spec+tv*tl*pigment/2.25;
}

// Visible GGX normals in the stretched view frame. Fresnel sampling cancels
// the branch probability. The remaining Smith factor is G1 on the exit side.
float3 glassNormal(float3 n, float3 view, float rough, float2 u) {
  float a=max(rough*rough,1e-4);
  float3 t=normalize(abs(n.z)<.999 ? cross(n,float3(0,0,1)) : cross(n,float3(1,0,0)));
  float3 b=cross(n,t);
  float3 v=normalize(float3(a*dot(t,view),a*dot(b,view),max(dot(n,view),1e-6)));
  float3 x=v.z<.99999 ? normalize(float3(-v.y,v.x,0)) : float3(1,0,0);
  float3 y=cross(v,x);
  float2 disk=sqrt(u.x)*float2(cos(2*PI_F*u.y),sin(2*PI_F*u.y));
  disk.y=lerp(sqrt(saturate(1-disk.x*disk.x)),disk.y,.5*(1+v.z));
  float3 h=x*disk.x+y*disk.y+v*sqrt(saturate(1-dot(disk,disk)));
  return normalize(a*(t*h.x+b*h.y)+n*max(0,h.z));
}

float glassMask(float3 n, float3 wi, float rough, bool reflected) {
  float mu=dot(n,wi)*(reflected ? 1 : -1);
  if (mu<=0) return 0;
  return rough<=.001 ? 1 : mu*smithOverCos(saturate(mu),rough);
}
