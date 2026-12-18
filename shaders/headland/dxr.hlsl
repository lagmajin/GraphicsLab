#define HEADLAND_RT 1
#ifndef HEADLAND_PATH
#define HEADLAND_INLINE_LIGHT 1
float ambientAccess(float3 p,float3 n);
float3 filmReturn(float3 p,float3 d);
#endif
#include "../examples/27_headland.hlsl"

struct Vertex { float3 p,n;float kind; };
RaytracingAccelerationStructure world:register(t0);
StructuredBuffer<Vertex> geometry:register(t2);
RWStructuredBuffer<uint> imageOut:register(u0);
RWStructuredBuffer<uint> photons:register(u1);
struct Hit { float3 p,n;float d;int kind;float thickness;float dropSpeed; };
#ifdef HEADLAND_PATH
struct Ellipsoid {float3 lo,hi,p,r;float c,s,kind,phase;float3 travel;float pad;};
static float shutterPT=0;
StructuredBuffer<Ellipsoid> shells:register(t4);
float3 localVector(Ellipsoid e,float3 v){
 return float3(e.c*v.x+e.s*v.y,e.c*v.y-e.s*v.x,v.z);
}
#endif

Hit shoot(float3 p,float3 d,float limit,bool anyHit=false){
 RayDesc ray={p,.002,d,limit};
#ifdef HEADLAND_PATH
 ray.TMin=.00035;
 RayQuery<RAY_FLAG_NONE> query;
 query.TraceRayInline(world,anyHit?RAY_FLAG_ACCEPT_FIRST_HIT_AND_END_SEARCH:RAY_FLAG_NONE,255,ray);
 while(query.Proceed()){
  if(query.CandidateType()!=CANDIDATE_PROCEDURAL_PRIMITIVE)continue;
  Ellipsoid e=shells[query.CandidatePrimitiveIndex()];
  e.p+=shutterPT*e.travel;
  // Join overlapping chord intervals before choosing the exit. This
  // avoids spurious internal air interfaces in a connected crest.
  float enter=1e20,leave=-1e20;
  float3 ro=localVector(e,p-e.p),rd=localVector(e,d);
  ro.z-=e.pad*ro.x;rd.z-=e.pad*rd.x;
  int count=e.phase>0?3:(e.kind==3?2:1);
  [loop]for(int k=0;k<count;k++){
   float3 r=e.r;
   float signZ=(k==0?1:-1)*(rd.z>0?-1:1);
   if(e.kind==3)r.z*=signZ>0?1.25:.75;
   float3 v=rd/r,q=ro/r;
   q.x-=(k-1)*(rd.x<0?-1:1)*e.phase;
   float a=dot(v,v),tc=-dot(v,q)/a;
   float3 closest=q+tc*v;
   float delta=1-dot(closest,closest);
   if(delta<=0)continue;
   float span=sqrt(delta/a);
   float lo=tc-span,hi=tc+span;
   if(e.kind==3){
    // Fuller upper cap and flatter underside meet at a common equator.

    if(rd.z*signZ>0)lo=max(lo,-ro.z/rd.z);
    else if(rd.z*signZ<0)hi=min(hi,-ro.z/rd.z);
    else if(ro.z*signZ<0)continue;
    if(lo>hi)continue;
   }
   if(hi<=ray.TMin)continue;
   if(leave>0 && lo>leave+1e-6)break;
   leave=max(leave,hi);
   enter=min(enter,lo);
  }
  float t=enter>ray.TMin?enter:leave;
  if(t>ray.TMin && t<limit && (query.CommittedStatus()==COMMITTED_NOTHING || t<query.CommittedRayT()))
   query.CommitProceduralPrimitiveHit(t);
 }
#else
 RayQuery<RAY_FLAG_FORCE_OPAQUE> query;
 query.TraceRayInline(world,RAY_FLAG_NONE,255,ray);
 while(query.Proceed()){}
#endif
 Hit h=(Hit)0;h.kind=-1;
 if(anyHit){h.kind=query.CommittedStatus()==COMMITTED_NOTHING?-1:0;return h;}
#ifdef HEADLAND_PATH
 if(query.CommittedStatus()==COMMITTED_PROCEDURAL_PRIMITIVE_HIT){
  Ellipsoid e=shells[query.CommittedPrimitiveIndex()];
  e.p+=shutterPT*e.travel;
  h.dropSpeed=120*length(e.travel);
  h.kind=int(e.kind);h.d=query.CommittedRayT();h.p=p+h.d*d;
  float3 local=localVector(e,h.p-e.p);
  local.z-=e.pad*local.x;
  if(e.phase>0)local.x-=clamp(round(local.x/(e.phase*e.r.x)),-1,1)*e.phase*e.r.x;
  if(e.kind==3)e.r.z*=local.z>0?1.25:.75;
  float3 g=local/(e.r*e.r);
  g.x-=e.pad*g.z;
  h.n=normalize(float3(e.c*g.x-e.s*g.y,e.s*g.x+e.c*g.y,g.z));
  if(dot(h.n,d)>0)h.n=-h.n;
 }
#endif
 if(query.CommittedStatus()==COMMITTED_TRIANGLE_HIT){
  uint i=3*query.CommittedPrimitiveIndex();
  float2 b=query.CommittedTriangleBarycentrics();
  h.kind=int(geometry[i].kind);
  h.d=query.CommittedRayT();h.p=p+h.d*d;
  float3 m=geometry[i].n*(1-b.x-b.y)+geometry[i+1].n*b.x+geometry[i+2].n*b.y;
  if(h.kind==4){h.thickness=m.z;m.z=.17;}
  if(h.kind==0){
   // Only use the geometric plane for ray offsets and visibility. The
   // material retains a continuous shading normal across triangle edges.
   m=cross(geometry[i+1].p-geometry[i].p,geometry[i+2].p-geometry[i].p);
  }
  h.n=dot(m,m)>1e-8?normalize(m):-d;
  if(dot(h.n,d)>0)h.n=-h.n;
 }
 return h;
}
bool marineOn(uint flag){return (uint(iTweakB.y)&flag)!=0;}
float2 sprayMoment(uint k){
 uint i=921600+2*k;
 return asfloat(uint2(SandGrid[i],SandGrid[i+1]));
}
float sprayDensity(float3 p){
 if(any(abs(p.xy)>float2(13.5,10.1)))return 0;
 float2 q=gridAt(p.xy),a=frac(q);
 uint k=uint(q.x)+320*uint(q.y);
 float2 m=lerp(lerp(sprayMoment(k),sprayMoment(k+1),a.x),
               lerp(sprayMoment(k+320),sprayMoment(k+321),a.x),a.y);
 float z=p.z-m.y/max(m.x,1e-6);
 return m.x/(2+m.x)*exp(-12*z*z);
}
// Camera segment only. RGB is in-scattering, alpha is transmittance.
// Use the actual first surface as the far limit, including occluding rocks.
float4 marineAir(float3 hit,float3 viewDir,float distance){
 float mist=0;
 if(marineOn(4)){
  float stepSize=min(distance,1.8)/6;
  [loop]for(int j=0;j<6;j++)mist+=sprayDensity(hit+viewDir*((j+.5)*stepSize));
  mist*=stepSize*.29;
 }
 float layer=0;
 if(marineOn(128)){
  // Exponential density above mean sea level; constant continuation below it.
  float dz=viewDir.z*distance;
  float fraction=saturate(-hit.z/max(.0001,dz));
  float u=dz*(1-fraction)/2.8;
  float mean=abs(u)<.001?1-.5*u:(1-exp(-u))/u;
  layer=.00085*distance*(fraction+(1-fraction)*exp(-max(0,hit.z)/2.8)*mean);
 }
 float forward=pow(saturate(dot(-viewDir,normalize(sunVector))),12);
 float tm=exp(-mist),tl=exp(-layer);
 float3 haze=float3(.33,.46,.59)*(1-tl);
 return float4(haze+tl*(1-tm)*float3(.57,.65,.72)*(.68+2.4*forward),tl*tm);
}
bool ebbOn(uint bit){return (uint(iSandGrid.x)&bit)!=0;}
float4 returnField(float2 p){
 float2 q=gridAt(p),f=frac(q);
 uint i=1075200+4*(uint(q.x)+320*uint(q.y));
 return lerp(lerp(values(i),values(i+4),f.x),lerp(values(i+1280),values(i+1284),f.x),f.y);
}
float exposureTime(float2 velocity){
#ifdef HEADLAND_PATH
 if(ebbOn(4))return shutterPT/120.*smoothstep(.45,1.6,length(velocity));
#endif
 return 0;
}
float3 normalDetail(Hit hit){
 float2 p=hit.p.xy;
 float4 flow=sampleField(p,8);
 float dt=0;
#ifdef HEADLAND_PATH
 if(ebbOn(4)){
  float2 velocity=sampleField(p,0).zw;
  dt=exposureTime(velocity);
  p-=dt*velocity;
 }
#endif
 float t=iTime.x+dt,w=.5-.5*cos(6.283185*t/.8);
 float2 detail=lerp(ripples(p-flow.zw,t),ripples(p-flow.xy,t),w);
 float2 variation=offshoreSlope(p,t)+1.45*detail;
#ifdef HEADLAND_PATH
 // Change the unresolved normal detail before adding geometric slopes.
 if(ebbOn(32)){
  float4 pool=sampleField(p,0);
  float shelter=(1-smoothstep(.65,2.5,pool.y-pool.x))*smoothstep(.48,.94,hit.n.z);
  if(shelter>0){
   float2 q=p*4.5+float2(.69,-.43)*t;
   float2 warp=float2(noise(q),noise(.83*q.yx+17))-.5;
   float2 a=p+warp*.105;
   float2 crossSea=ripples(float2(a.y,-a.x)+14.3,t*.91);
   float2 wind=ripples(a+float2(5.3,3.7),t);
   float2 fine=p*26+warp*1.65;
   float2 r=float2(noise(fine+float2(-3.6,1.9)*t),noise(fine.yx+float2(2.8,3.5)*t+11))-.5;
   float2 s=float2(noise(2.23*fine+float2(3,4)*t),noise(2.37*fine.yx-float2(4,2)*t))-.5;
   float2 tilt=wind+float2(-crossSea.y,crossSea.x)+.54*r+.34*s+.18*warp;
   if(ebbOn(128)){
    // Preserve large-scale slope contrast through the clearer troughs.
    float2 v=pool.zw/(.8+length(pool.zw));
    float curl=noise(p*3.4-.64*v+.45*t);
    float aerated=saturate(sampleField(p,4).x);
    tilt=tilt*(.41+.36*aerated)+.09*v*(curl-.5);
    variation*=.63;
   }
   variation=lerp(variation,tilt,.89*shelter);
  }
 }
#endif
 if(marineOn(1)){
  // Band limit two capillary-gravity slopes using the projected pixel width.
  float footprint=dims.x/iResolution.x;
#ifdef HEADLAND_PATH
  if(iTweakB.x!=0)footprint=abs(iTweakB.x)*iTweakA.w/(52.08*iResolution.x);
#endif
  [unroll]for(int j=0;j<2;j++){
   float k=101+44*j;
   float2 axis=j==0?float2(.8,.6):float2(-.28,.96);
   float phase=k*dot(p,axis)-sqrt(9.81*k+.000071*k*k*k)*t;
   variation+=axis*(.018*(1-smoothstep(1.45,3.14,k*footprint))*cos(phase));
  }
 }
 if(ebbOn(8)){
  float2 e=float2(.052,0);
  float2 rise=float2(returnField(p+e).z-returnField(p-e).z,
                      returnField(p+e.yx).z-returnField(p-e.yx).z)/.104;
  float crest=saturate(1-abs(hit.p.z-heightAt(p,1))/.34);
  variation+=rise*crest*abs(hit.n.z);
 }
 if(ebbOn(1)){
  float2 e=float2(.085,0);
  float2 slope=float2(returnField(p+e).x-returnField(p-e).x,
                      returnField(p+e.yx).x-returnField(p-e.yx).x)/.17;
  variation+=slope*saturate(1-abs(hit.p.z-heightAt(p,1))/.34)*abs(hit.n.z);
 }
 return normalize(hit.n-float3(variation,0));
}
// The smoothed density contour can end just short of the solid boundary.
// Bridge only sub-cell gaps that actually terminate at an immersed rock.
Hit immersed(float3 p,float3 dir,float limit){
 Hit h=shoot(p,dir,limit);
 if(h.kind==1 && h.d+.004<limit){
  float4 b=sampleField(h.p.xy,0);
  if(h.p.z<b.y-.055 && h.p.z<b.x+.17){
   Hit rock=shoot(h.p,dir,min(.19,limit-h.d));
   if(rock.kind==0){rock.d+=h.d;return rock;}
  }
 }
 return h;
}
[numthreads(8,8,1)]
void reset(uint3 id:SV_DispatchThreadID){photons[id.x+640*id.y]=0;}

// Parallel solar paths on the horizontal reference plane. Deposit refracted
// energy at the actual bed hit, with absorption and the interface loss.
[numthreads(8,8,1)]
void solar(uint3 id:SV_DispatchThreadID){
 float3 l=normalize(sunVector);
 float density=iTime.w==6?.5:1;
 float2 xy=((id.xy+.5)/(float2(1280,960)*density)-.5)*float2(27.2,20.4);
 Hit a=shoot(float3(xy,0)+l*5,-l,11);
 if(a.kind!=1)return;
 float3 n=normalDetail(a);
 float3 dir=refract(-l,n,1/1.333);
 Hit b=immersed(a.p,dir,4);
 if(b.kind!=0)return;
 float energy=(1-dielectric(dot(n,l)))*exp(-.72*b.d);
 float2 target=b.p.xy/.0425+float2(319.5,239.5);
 int2 start=int2(floor(target));
 float2 f=frac(target);
 [unroll]for(int k=0;k<4;k++){
  int2 ij=start+int2(k&1,k>>1);
  if(all(ij>=0)&&all(ij<int2(640,480))){
   float w=(k&1?f.x:1-f.x)*(k&2?f.y:1-f.y);
   InterlockedAdd(photons[ij.x+640*ij.y],uint((1024/(density*density))*w*energy+.5));
  }
 }
}
float caustic(float2 p){
#ifdef HEADLAND_NO_CAUSTICS
 return 0;
#else
 if(iTime.w==5)return 0;
 if(marineOn(16)){
  // Continuous tent reconstruction. Blend adjacent filtered cells with a
  // single separable 4x4 gather rather than four overlapping 3x3 gathers.
  float2 q=clamp(p/.0425+float2(319.5,239.5),1.,float2(637.999,477.999));
  int2 base=int2(q);
  float2 f=frac(q);
  float4 wx=float4(1-f.x,2-f.x,1+f.x,f.x);
  float4 wy=float4(1-f.y,2-f.y,1+f.y,f.y);
  float energy=0;
  [unroll]for(int y=0;y<4;y++)[unroll]for(int x=0;x<4;x++)
   energy+=wx[x]*wy[y]*photons[base.x+x-1+(base.y+y-1)*640];
  return min(4,energy/(4096*16));
 }
 int2 c=clamp(int2(p/.0425+float2(320,240)),1,int2(638,478));
 float value=0;
 [unroll]for(int j=-1;j<=1;j++)[unroll]for(int i=-1;i<=1;i++)
  value+=photons[c.x+i+(c.y+j)*640]*(2-abs(i))*(2-abs(j));
 return min(4,value/(4096*16));
#endif
}

float3 skylight(float3 d){
 float3 molecular;
 return reflectedSky(d,saturate(dot(d,normalize(sunVector))),float2(.002,.002),iTime.x,molecular);
}
float3 simpleHit(Hit h,float3 d){
 if(h.kind<0)return skylight(d);
 if(h.kind==0)return bounceRock(h.p,normalize(sunVector),sampleField(h.p.xy,4).z);
 if(h.kind>1)return float3(.55,.65,.73);
 return lerp(float3(.015,.063,.061),float3(.56,.63,.68),sampleField(h.p.xy,4).x);
}
#ifdef HEADLAND_INLINE_LIGHT
#include "local_light.hlsli"
#endif
// Cosine-weighted diffuse bounce. Sky irradiance is already in the material.
float3 diffuseRays(Hit a,int count,float rotation){
 float3 n=a.n;
 float3 u=normalize(cross(n,abs(n.z)<.8?float3(0,0,1):float3(1,0,0)));
 float3 sum=0;
 [loop]for(int i=0;i<count;i++){
  float phi=2.399963*i+rotation;
  float r=(i+.5)/count;
  float3 d=n*sqrt(1-r)+(cos(phi)*u+sin(phi)*cross(n,u))*sqrt(r);
  Hit b=shoot(a.p+n*.012,d,2.6);
  if(b.kind>=0)sum+=simpleHit(b,d)*saturate(1-b.d/2.6);
 }
 return sum/count;
}
#ifdef HEADLAND_PROBES
#include "surface_probes.hlsli"
#endif
float3 indirect(Hit h){
#ifdef HEADLAND_PROBES
 return interpolateBounce(h);
#elif defined(HEADLAND_REFERENCE)
 return diffuseRays(h,64,.4);
#else
 return diffuseRays(h,4,.4);
#endif
}

float3 bedColor(Hit h,float wetDepth){
 float3 l=normalize(sunVector);
 float wet=sampleField(h.p.xy,4).z;
 float2 grad=slopeAt(h.p.xy,0);
#ifdef HEADLAND_INLINE_LIGHT
 float v=directAccess(h.p,h.n,l);
#else
 float v=shade(h.p,l);
#endif
 float3 base=basalt(h.p,wet,wetDepth,v,l,grad);
 return base+.105*indirect(h);
}

// Split the first water interface, follow internal reflection on subsequent
// interfaces and accumulate the escaping branch, capped at four intersections.
float3 transport(float3 origin,float3 d,bool water){
 float3 sum=0,weight=1;
 bool singleInterface=iTime.w==1 || iTime.w==2;
 [loop]for(int i=0;i<4;i++){
  Hit h;
  if(water)h=immersed(origin,d,22);else h=shoot(origin,d,22);
  if(!water){
   if(singleInterface || h.kind!=1){sum+=weight*simpleHit(h,d);break;}
   float fr=dielectric(-dot(h.n,d));
   float3 reflected=reflect(d,h.n);
   sum+=weight*fr*simpleHit(shoot(h.p,reflected,12),reflected);
   weight*=1-fr;
   d=refract(d,h.n,1/1.333);origin=h.p;water=true;
   continue;
  }
  float travel=h.kind<0?6:h.d;
  float4 foamState=sampleField(origin.xy,4);
  float bubbles=marineOn(2)?saturate(foamState.y)*exp(-max(0,heightAt(origin.xy,1)-origin.z)*4):0;
  float3 tr=exp(-(float3(2.04,1.12,.89)+1.5*bubbles)*travel);
  float3 body=lerp(float3(.008,.078,.070),float3(.15,.31,.33),.62*foamState.y);
  body=lerp(body,float3(.35,.46,.46),bubbles*.75);
  body*=.64+.36*shade(origin,normalize(sunVector));
  sum+=weight*(1-tr)*body;weight*=tr;
  if(h.kind<0)break;
  if(iTime.w!=3 && max(weight.x,max(weight.y,weight.z))<.002)break;
  if(h.kind==0){
   float3 base=bounceRock(h.p,normalize(sunVector),1);
   sum+=weight*(base*(.52+1.6*caustic(h.p.xy))+.05*indirect(h));
   break;
  }
  if(singleInterface){sum+=weight*simpleHit(h,d);break;}
  if(h.kind>1){
   sum+=weight*.36*float3(.62,.79,.84);weight*=.64;
   origin=h.p+d*.032;
   continue;
  }
  float3 outDir=refract(d,h.n,1.333);
  if(dot(outDir,outDir)>.5){
   float f=dielectric(dot(outDir,-h.n));
   Hit outHit=shoot(h.p,outDir,14);
   sum+=weight*(1-f)*simpleHit(outHit,outDir);
   weight*=f;
  }
  if(max(weight.x,max(weight.y,weight.z))<.005)break;
  d=reflect(d,h.n);origin=h.p;
 }
 return sum;
}

float3 cameraRay(float2 st,out float4 atmosphere){
 atmosphere=float4(0,0,0,1);
 float2 screen=(st-.5)*dims;
 float3 start=float3(screen,0)+eye*6;
 Hit h=shoot(start,-eye,16);
 if(h.kind<0)return float3(.012,.05,.047);
 atmosphere=marineAir(h.p,eye,h.d);
 float3 l=normalize(sunVector);
 if(h.kind==0)return bedColor(h,0);
 if(h.kind>1){
  float fres=dielectric(dot(h.n,eye));
  return float3(.7,.84,.96)*(.34+.6*saturate(dot(h.n,l))+.25*fres);
 }
 float2 p=h.p.xy;
 float4 state=sampleField(p,4),flow=sampleField(p,8),field=sampleField(p,0);
 float depth=max(.003,h.p.z-field.x);
 float3 n=normalDetail(h);
 if(dot(n,eye)<.03)n=h.n;
 // A perturbed normal can send a reflected ray back into the water.
 // Use the interface normal for both branches in that case.
 float3 r=reflect(-eye,n);
 float3 d=refract(-eye,n,1/1.333);
 if(iTime.w!=3 && (dot(r,h.n)<=0 || dot(d,h.n)>=0)){
  n=h.n;r=reflect(-eye,n);d=refract(-eye,n,1/1.333);
 }
 float3 transmit=transport(h.p,iTime.w==1?-eye:d,true);
 float3 refl=transport(h.p,r,false);
 float3 sky,sun;
#ifdef HEADLAND_INLINE_LIGHT
 float vis=directAccess(h.p,h.n,l);
 float openSky=(iTime.z<1 || state.x+state.w>.01)?ambientAccess(h.p,float3(0,0,1)):1;
#else
 float vis=shade(h.p,l);
 float openSky=rockSky(h.p);
#endif
 float2 variance=float2(.0014,.0009)+.002*state.x;
 seaLight(float3(0,0,0),n,eye,variance,vis,normalize(float2(.88,.54)+.19*field.zw),true,iTime.x,sky,sun);
 float3 energy=lerp(transmit,refl,dielectric(dot(n,eye)))+sun;
 // Foam diffuses some of the return from clear gaps in the sheet.
 energy+=float3(.038,.054,.059)*state.y;
 float weight=.5-.5*cos(6.283185*iTime.x/.8);
 float2 u=p-flow.xy,v=p-flow.zw;
 float2 film=lerp(web(v),web(u),weight);
 return whitewater(energy,p,field.zw,u,v,weight,film,-h.n.xy/max(.2,abs(h.n.z)),
                   state,depth,n,vis,h.p,l,openSky);
}
[numthreads(8,8,1)]
void view(uint3 id:SV_DispatchThreadID){
 int f=int(round(iTime.x*30))&3;
 float2 jitter=f==0?float2(-.375,-.125):f==1?float2(.125,-.375):
               f==2?float2(.375,.125):float2(-.125,.375);
 float2 st=(id.xy+.5+jitter)/iResolution.xy;
 float4 atmosphere;
 float3 col=cameraRay(st,atmosphere);
 col=col*atmosphere.a+atmosphere.rgb;
 float peak=max(col.x,max(col.y,col.z)),ex=max(0,peak-.55);
 col*=1-ex/max(.001,peak)*(1-1/(1+ex/.53));
 uint3 rgb=uint3(255*saturate(sqrt(max(col,0))*(1-.28*dot(st-.5,st-.5)))+.5);
 imageOut[id.x+1280*id.y]=rgb.x|(rgb.y<<8)|(rgb.z<<16)|0xff000000;
}
