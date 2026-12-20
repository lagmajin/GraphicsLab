// Direction-space shooting for a sampled solar direction. The finite
// differences include all intermediate Snell constraints and curvature.
struct SolarPath {
  float3 direction, value;
  uint chain;
};
SolarPath solarWalk(float3 p,float3 w,float time) {
  SolarPath r=(SolarPath)0;
  float3 beta=1, extinction=0;
  uint chain=1;
  bool inside=false;
  [loop] for(int k=0;k<=4;k++) {
    Hit hit=traceScene(p,w,time,false);
    if(hit.object<0) {
      if(inside) return r;
      r.chain=chain; r.direction=w; r.value=beta;
      return r;
    }
    if(k==4) return r;
    Mat m=getMaterial(hit.material);
    if(m.transmission<=.01) return r;
    bool entry=dot(w,hit.n)<0;
    if((entry && inside) || (!entry && !inside && k>0)) return r;
    float3 n=entry ? hit.n : -hit.n;
    float eta=entry ? rcp(m.ior) : m.ior;
    float3 wt=refract(w,n,eta);
    if(dot(wt,wt)<.5) return r;
    if(!entry && k==0) extinction=m.absorption+m.scatter;
    beta*=exp(-extinction*hit.t)*(1-fresnelDielectric(saturate(-dot(w,n)),eta));
    // Radiance transport, including the receiver starting below the surface.
    beta*=eta*eta;
    inside=entry;
    extinction=entry ? m.absorption+m.scatter : 0;
    chain=hash(chain^uint(2*hit.object+int(entry)+7))|2u;
    w=normalize(wt);
    p=hit.p+w*MESH_RAY_EPS;
  }
  return r;
}
float3 manifoldSun(float3 p,float3 n,inout float3 L,float radius,float time) {
  float3 origin=p+n*.002;
  float3 axis=L, w=axis;
  float3 x=normalize(cross(axis,abs(axis.z)<.9 ? float3(0,0,1) : float3(1,0,0)));
  float3 y=cross(axis,x);
  const float eps=.0005;
  uint chain=0;
  [loop] for(int step=0;step<6;step++) {
    SolarPath center=solarWalk(origin,w,time);
    if(step==0) chain=center.chain;
    if(!chain || chain!=center.chain) return 0;
    if(chain==1) return 1;
    float3 u=normalize(cross(y,w)), v=cross(w,u);
    SolarPath a=solarWalk(origin,normalize(w+eps*u),time);
    SolarPath b=solarWalk(origin,normalize(w+eps*v),time);
    if(a.chain!=chain || b.chain!=chain) return 0;
    float3 da=(a.direction-center.direction)/eps, db=(b.direction-center.direction)/eps;
    float2 A=float2(dot(x,da),dot(y,da)), B=float2(dot(x,db),dot(y,db));
    float det=A.x*B.y-B.x*A.y;
    if(!isfinite(det) || abs(det)<1e-5) return 0;
    float2 e=float2(dot(x,center.direction),dot(y,center.direction));
    if(dot(axis,center.direction)<=0) return 0;
    if(length(e)<max(2e-5,.05*radius)) {
      L=w;
      return center.value*min(12.0,rcp(abs(det)));
    }
    float2 d=float2(B.y*e.x-B.x*e.y,A.x*e.y-A.y*e.x)/det;
    d*=min(1,.25/max(length(d),1e-7));
    w=normalize(w-u*d.x-v*d.y);
    if(dot(w,n)<=0 || dot(w,axis)<.25) return 0;
  }
  return 0;
}
