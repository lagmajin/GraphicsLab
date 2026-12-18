#define HEADLAND_PATH 1
#include "dxr.hlsl"
#include "cliff_map.hlsli"

// Separate paths per pixel; keep the projected-area factors in the sampling PDFs.
static const float piPT=3.14159265;
static const float3 solarIrr=float3(3.7,3.32,2.91);
float uniform01(inout uint seed){
 seed=seed*747796405u+2891336453u;
 uint word=((seed>>((seed>>28)+4))^seed)*277803737u;
 return float((word^(word>>22))>>8)*(1./16777216);
}
float3 around(float3 n,float mu,float phi){
 float3 u=normalize(cross(n,abs(n.z)<.9?float3(0,0,1):float3(1,0,0)));
 return n*mu+sqrt(saturate(1-mu*mu))*(u*cos(phi)+cross(n,u)*sin(phi));
}
float3 cosineSample(float3 n,inout uint seed){
 float mu=sqrt(uniform01(seed));
 return around(n,mu,2*piPT*uniform01(seed));
}
float3 sampleHG(float3 d,float g,inout uint seed){
 if(abs(g)<.001){float z=2*uniform01(seed)-1;return around(d,z,2*piPT*uniform01(seed));}
 float t=(1-g*g)/(1-g+2*g*uniform01(seed));
 float mu=clamp((1+g*g-t*t)/(2*g),-1,1);
 return around(d,mu,2*piPT*uniform01(seed));
}
float3 dome(float3 d){
 return lerp(float3(.02,.06,.075),min(float3(2,2,2),skylight(d))*.55,
             smoothstep(-.04,.12,d.z));
}
float2 plumeMoment(uint k){
 uint i=19*76800+2*k;
 return asfloat(uint2(SandGrid[i],SandGrid[i+1]));
}
float impactFog(float3 p){
 if(any(abs(p.xy)>float2(8,6)))return 0;
 float2 q=gridAt(p.xy),a=frac(q);
 uint k=uint(q.x)+320*uint(q.y);
 float2 m=lerp(lerp(plumeMoment(k),plumeMoment(k+1),a.x),
               lerp(plumeMoment(k+320),plumeMoment(k+321),a.x),a.y);
 float dz=p.z-m.y/max(.00001,m.x);
 return m.x/(.53+m.x)*exp(-17*dz*dz);
}
float carriedFoam(float2 p){
 float2 q=p/.02125+float2(320,240);
 if(any(q<0)||any(q>=float2(640,480)))return 0;
 uint k=21*76800+uint(q.x)+641*uint(q.y);
 float2 a=frac(q);
 return lerp(lerp(asfloat(SandGrid[k]),asfloat(SandGrid[k+1]),a.x),
             lerp(asfloat(SandGrid[k+641]),asfloat(SandGrid[k+642]),a.x),a.y);
}
float filmMotion(float2 p){
 if(!ebbOn(1024))return 1;
 float2 q=gridAt(p),a=frac(q);
 uint k=1075200+320*240*4+uint(q.x)+320*uint(q.y);
 float flux=lerp(lerp(asfloat(SandGrid[k]),asfloat(SandGrid[k+1]),a.x),
                 lerp(asfloat(SandGrid[k+320]),asfloat(SandGrid[k+321]),a.x),a.y);
 return smoothstep(.0007,.007,flux);
}
// Turbulence, gas and sand share the same column layout as ShoreState.
float shoreField(float2 p,uint channel){
 float2 q=gridAt(p),a=frac(q);
 uint k=21*76800+641*481+8*(uint(q.x)+320*uint(q.y))+channel;
 return lerp(lerp(asfloat(SandGrid[k]),asfloat(SandGrid[k+8]),a.x),
             lerp(asfloat(SandGrid[k+2560]),asfloat(SandGrid[k+2568]),a.x),a.y);
}
float2 foamAt(Hit h,float3 n){
 float2 p=h.p.xy;
 float4 state=sampleField(p,4),flow=sampleField(p,8),field=sampleField(p,0);
 if(state.x+state.w<.01)return 0;
 float w=.5-.5*cos(6.283185*iTime.x/.8);
 p-=field.zw*exposureTime(field.zw);
 float2 u=p-flow.xy,v=p-flow.zw;
 float2 film=lerp(web(v),web(u),w);
 if(ebbOn(32)){
  // Interrupt the closed cellular seams with stretched, advected wisps.
  float2 shear=lerp(float2(noise(v*3),noise(v*5+15)),float2(noise(u*3),noise(u*5+15)),w)-.5;
  float2 a=u+.16*shear,b=v+.16*shear;
  float f=lerp(fb(b*6+4),fb(a*6+4),w);
  float fold=lerp(noise(b*11+3),noise(a*11+3),w);
  float rise=returnField(p).x;
  float crest=smoothstep(-.018,.045,rise);
  float lace=1-smoothstep(.012,.12,abs(f-.51+.095*(fold-.5)));
  film.y=film.y*(.16+.66*smoothstep(.32,.73,fold))+.49*lace*smoothstep(.32,.7,film.x+.19*crest);
  film.x=lerp(film.x,f,.32)+.14*(crest-.52)+.11*(fold-.5);
  if(ebbOn(128)){
   float2 ex=float2(.106,0);
   float2 slope=float2(returnField(p+ex).x-returnField(p-ex).x,
                        returnField(p+ex.yx).x-returnField(p-ex.yx).x)/.212;
   float2 current=field.zw/(.5+length(field.zw));
   float leading=saturate(.47-1.6*dot(slope,current));
   float breaking=crest*leading*smoothstep(.025,.24,length(slope));
   film.y*=.46+.48*fold;
   film.x+=.21*breaking-.034*(1-crest);
   state.w=saturate(state.w+.51*breaking*state.x);
  }
 }
 float depth=max(.003,h.p.z-field.x);
 float2 mat=foamMaterial(field.zw,u,v,w,film,-h.n.xy/max(.2,abs(h.n.z)),state,
                         depth,n,normalize(sunVector));
 if(ebbOn(128)){
  // White seams survive after compression stops. The inventory and UVs
  // follow the water; neither the camera nor previous pixel colour is used.
  float inventory=smoothstep(.09,.82,state.x);
  float mature=1-smoothstep(.14,.69,state.w+.26*state.y);
  float lace=smoothstep(.28,.85,.72*film.x+.68*film.y);
  float veil=inventory*mature*smoothstep(.014,.095,depth)*(.09+.52*lace);
  mat.x+=veil*(1-mat.x);
  mat.y=lerp(mat.y,max(.79,mat.y),saturate(1.8*veil));
 }
 if(ebbOn(8192)){
  // Stretched foam patches retain holes of multiple sizes. Keep the
  // two advection phases separate until after texture evaluation.
  float2 dv=float2(.085,0);
  float2 x=sampleField(p+dv,0).zw-sampleField(p-dv,0).zw;
  float2 y=sampleField(p+dv.yx,0).zw-sampleField(p-dv.yx,0).zw;
  float squeeze=saturate(-2*(x.x+y.y));
  float stretch=saturate(1.6*length(float2(x.x-y.y,x.y+y.x)));
  float bubbles=shoreField(p,4),landing=shoreField(p,7);
  float a=lerp(noise(v*13),noise(u*13),w);
  float b=lerp(noise(v*41+8),noise(u*41+8),w);
  float pores=smoothstep(.63,.84,a+.19*(b-.5));
  float density=smoothstep(.16,.88,state.x)*smoothstep(.008,.08,depth);
  float webbing=smoothstep(.19,.72,film.y+.14*stretch);
  float collect=density*saturate(.18*squeeze+.15*bubbles+.24*webbing*stretch+.42*landing);
  mat.x+=collect*(1-mat.x);
  mat.x*=1-density*(.56*pores+.13*smoothstep(.70,.91,b));
  // Narrow quiet, old foam into threads while preserving fresh impact cores.
  float quiet=1-saturate(.65*squeeze+.84*landing+.48*state.w);
  float thin=quiet*(1-.76*webbing)*smoothstep(.008,.06,depth);
  // Thin the interior first. Avoid applying the full loss again to a
  // receding edge already losing coverage through the transported field.
  mat.x*=1-thin*(.21+.18*pores)*smoothstep(.08,.58,state.x);
  mat.y=lerp(mat.y,.86,.26*collect);
 }
 return mat;
}
// A finite soft source behind cloud. Integrate the same cone in the
// environment and on diffuse connections, never counting a path twice.
#ifdef HEADLAND_OVERCAST
static const float solarPower=6;
#else
// Narrow the daylight lobe without changing its integrated energy.
// The same exponent must be used for both sampling and visible radiance.
static const float solarPower=72;
#endif
float3 sunRadiance(float3 d){
 return solarIrr*((solarPower+1)/(2*piPT))*pow(saturate(dot(d,normalize(sunVector))),solarPower);
}
float3 environmentPT(float3 d,bool connect){
 return dome(d)+(connect?sunRadiance(d):0);
}
float3 diffuseSun(float3 p,float3 n,inout uint seed){
 float mu=pow(uniform01(seed),1/(solarPower+1));
 float3 l=around(normalize(sunVector),mu,2*piPT*uniform01(seed));
 float projected=saturate(dot(n,l));
 if(projected<=0)return 0;
 return shoot(p,l,45,true).kind<0?solarIrr*(projected/piPT):0;
}
// Sample a visible GGX normal in stretched view space. The sampling
// density cancels D and G1(V), leaving Fresnel times G2/G1(V).
float rockGloss(float3 n,float3 v,float rough,inout uint seed,out float3 reflected){
 float3 x=normalize(cross(n,abs(n.z)<.9?float3(0,0,1):float3(1,0,0)));
 float3 y=cross(n,x);
 float nv=max(1e-5,dot(n,v)),a=rough*rough;
 float3 vh=normalize(float3(a*dot(v,x),a*dot(v,y),nv));
 float3 t=vh.z<.99999?normalize(float3(-vh.y,vh.x,0)):float3(1,0,0);
 float r=sqrt(uniform01(seed)),phi=2*piPT*uniform01(seed);
 float u=r*cos(phi),w=lerp(sqrt(saturate(1-u*u)),r*sin(phi),.5+.5*vh.z);
 float3 m=u*t+w*cross(vh,t)+sqrt(saturate(1-u*u-w*w))*vh;
 float3 h=normalize(a*(x*m.x+y*m.y)+n*max(0,m.z));
 reflected=reflect(-v,h);
 float nl=saturate(dot(n,reflected));
 float pv=sqrt(nv*nv*(1-a*a)+a*a),pl=sqrt(nl*nl*(1-a*a)+a*a);
 return filmFresnel(dot(v,h))*nl*(nv+pv)/max(1e-7,nl*pv+nv*pl);
}
// Shared geometric paths, two bands per display channel. Equal response
// within each pair is illustrative, not a calibrated sensor or spectral BSDF.
float3 waterTransmission(float lengthM,float sediment,inout float3 share){
 // Pure-water absorption in 1/m at (610,520,440) and (660,560,480) nm.
 // NASA Ocean Optics Protocols, revision 4, volume IV. Other terms below
 // are tunable coastal proxies, not measurements of these waters.
 float3 a=float3(.2876,.0474,.0083)+float3(.12,.13,.24);
 float3 b=float3(.4212,.0715,.0157)+float3(.10,.11,.12);
 a+=sediment*float3(.055,.18,.44);
 b+=sediment*float3(.045,.11,.29);
 if(iTweakB.z==1 || iTweakB.z==4)return exp(-.5*(a+b)*lengthM);
 float3 left=share*exp(-a*lengthM);
 float3 trans=left+(1-share)*exp(-b*lengthM);
 // Carry the surviving band proportions across scattering and refraction.
 // Resetting them to 50/50 per segment changes color as bounce count varies.
 share=saturate(left/max(trans,1e-30));
 return trans;
}
float suspensionAt(float3 p){
 float4 field=sampleField(p.xy,0);
 float4 state=sampleField(p.xy,4);
 float bedGap=max(0,p.z-field.x);
 float depth=max(0,field.y-field.x);
 float lift=saturate(.24*length(field.zw)+.7*state.w+.45*state.y);
 return lift*exp(-1.45*bedGap)*(1-smoothstep(.45,2.6,depth));
}
float3 pathWalk(Hit h,float3 d,bool inWater,inout uint seed,out float3 direct,out float scale,out float3 indirectSun){
 indirectSun=0;
 bool filterSun=h.kind==1 || h.kind==0;
 direct=0;scale=1;
 float3 result=0,throughput=1,bandShare=.5;
 bool connect=true;
 uint diffuseEvents=0;
 float3 origin=h.p;
 // The passed hit is the camera intersection. Subsequent segments sample
 // a scattering distance in water and explicitly integrate RGB absorption.
 [loop]for(uint bounce=0;;bounce++){
  if(bounce>0){
   // Compare a single diffuse/medium event with repeated scattering.
   // Specular reflections and transmissions do not count as diffuse.
   if(iTime.w==7 && diffuseEvents>1)break;
   if(iTime.w==9 && diffuseEvents>0 && bounce<4){
    float survive=clamp(max(throughput.x,max(throughput.y,throughput.z)),.4,1.);
    if(uniform01(seed)>=survive)break;
    throughput/=survive;
   }
   if(bounce>=4){
    float keep=clamp(max(throughput.x,max(throughput.y,throughput.z)),.1,.95);
    if(uniform01(seed)>=keep)break;
    throughput/=keep;
   }
   if(inWater){
    float air=saturate(sampleField(origin.xy,4).y);
    if(marineOn(2)){
     float depth=max(0,heightAt(origin.xy,1)-origin.z);
     air=sqrt(air)*exp(-depth*3.5);
    }
    float sediment=iTweakB.z>=3?suspensionAt(origin):0;
    if(ebbOn(8192)){
     float depth=max(0,heightAt(origin.xy,1)-origin.z);
     sediment=max(sediment,shoreField(origin.xy,5)*exp(-1.6*max(0,origin.z-heightAt(origin.xy,0))));
     air=saturate(air+.25*shoreField(origin.xy,3)*exp(-depth*3));
    }
    if(ebbOn(128)){
     float2 delta=float2(.135,0);
     float mixed=(sampleField(origin.xy+delta,4).y+sampleField(origin.xy-delta,4).y+
                  sampleField(origin.xy+delta.yx,4).y+sampleField(origin.xy-delta.yx,4).y)*.25;
     air=lerp(air,saturate(mixed),.42);
    }
    float sigma=.37+(marineOn(2)?2.6:1.35)*air+.55*sediment;
    float3 absorb=float3(1.38,.42,.48);
    float s=-log(max(1e-7,1-uniform01(seed)))/sigma;
    // No surface behind the next volume event can affect this segment.
    // Retain the full search beyond the open-volume miss distance.
    float reach=((iTime.w==10 || iTime.w==0) && s<10)?max(.00036,s):45;
    h=shoot(origin,d,reach);
    float distanceToHit=h.kind<0?10:h.d;
    float lengthM=min(s,distanceToHit);
    if(iTweakB.z==0)throughput*=exp(-(absorb+sediment*float3(.055,.18,.44))*lengthM);
    else throughput*=waterTransmission(lengthM,sediment,bandShare);
    if(s<distanceToHit){
     origin+=s*d;
     float g=marineOn(8)?lerp(.68,.16,air):.32*(1-air);
     connect=true;
     diffuseEvents++;d=sampleHG(d,g,seed);
     continue;
    }
    if(h.kind<0)break;
   }else{
    h=shoot(origin,d,45);
    if(h.kind<0){
     // The unoccluded first reflection is already in direct. Separate
     // only the high-variance sun reached after further transport.
     if(filterSun && connect){
      indirectSun=throughput*sunRadiance(d);
      result+=throughput*dome(d);
     }else result+=throughput*environmentPT(d,connect);
     break;
    }
   }
  }
  connect=true;
  float3 n=h.n;
  origin=h.p;
  if(h.kind==4 || h.kind==5){
   // A thin open sheet has no closed dielectric interior. Resolve its
   // transmitted branch locally against the first opaque bed intersection.
   if(inWater){origin+=d*.001;continue;}
   float3 l=normalize(sunVector);
   float2 grad=slopeAt(h.p.xy,0);
   float slope=length(grad);
   float2 downhill=-grad/max(.25,slope);
   float4 layer=returnField(h.p.xy);
   float4 water=sampleField(h.p.xy,0);
   float depth=max(0,water.y-water.x);
   bool falling=h.kind==5;
   float edge=falling?1:smoothstep(.0003,.019,h.thickness);
   float strength=falling?1:edge*smoothstep(.0,1.,layer.y*175+depth*12);

   if(ebbOn(512)&&!falling){
    edge=smoothstep(.0008,.023,h.thickness);
    strength=edge*smoothstep(.0005,.032,h.thickness+layer.y);
   }
   float activity=falling?1:filmMotion(h.p.xy);
   float t=iTime.x+exposureTime(downhill*1.7);
   float2 q=h.p.xy+float2(.08,-.03)*h.p.z;
   float speed=falling?2.3:1.3;
   float braid=noise(float2(9*q.x-6*q.y,3*h.p.z+3.6*t));
   q+=activity*float2(.018,-.011)*(braid-.5);
   float streak=noise(q*28+.36*noise(q*11));
   float fall=noise(float2(17*q.x-7*q.y,4.8*(h.p.z+speed*t)));
   float tiny=noise(float2(48*q.x+9*q.y,13*h.p.z+16*t));
   fall=lerp(.5,fall,activity);
   tiny=lerp(.5,tiny,activity);
   float3 ripple=float3(streak-.5,fall-.5,tiny-.5);
   float filament=smoothstep(.43,.83,noise(q*43+float2(0,.7*fall)));
   ripple+=.29*(float3(tiny,streak,fall)-.5);
   float rippleScale=falling?1:lerp(.16,.72,activity);
   float3 coat=normalize(h.n+rippleScale*(.09+.25*strength)*ripple);
   if(dot(coat,-d)<.05 || dot(reflect(d,coat),h.n)<.01)coat=h.n;
   float3 through=refract(d,coat,1/1.333);
   Hit floorHit=shoot(h.p,through,.26);
   float3 bedPos=floorHit.kind==0?floorHit.p:float3(h.p.xy,water.x);
   float3 stone,rockN;float hollow,joints,mineral,grain;
   stoneMaterial(bedPos,grad,stone,rockN,hollow,joints,mineral,grain);
   if(ebbOn(256)){
    Cliff rock=cliffAt(bedPos,normalize(float3(-grad,1)));
    rockN=normalize(rockN+.8*rock.bump);
    stone*=lerp(1,rock.tint,.54)*(1-.43*rock.cavity);
   }
   float len=floorHit.kind==0?floorHit.d:min(.1,depth+layer.y);
   float vis=shoot(h.p+h.n*.001,l,45,true).kind<0?1:0;
   float3 transmittedRock=stone*.32*exp(-float3(1.38,.42,.48)*len)*
      (float3(.32,.39,.5)+vis*solarIrr*saturate(dot(rockN,l))/piPT);
   float froth=strength*smoothstep(.48,.89,.43*streak+.35*fall+.22*tiny)
      *(.1+.63*saturate(slope))*(.36+.64*saturate(layer.y*500+depth*7));
   if(falling){
    froth=.036+.59*smoothstep(.48,.87,.49*streak+.22*fall+.29*tiny);
    transmittedRock=lerp(transmittedRock,float3(.07,.105,.125),.37);
   }else{
    float flux=smoothstep(.00012,.003,layer.y);
    float cascade=smoothstep(.08,.91,slope)*max(flux,strength*(.38+.62*saturate(length(water.zw))));
    float vein=noise(q*float2(65,51)+.47*fall);
    float lace=smoothstep(.48,.78,.47*vein+.32*streak+.21*tiny);
    froth+=cascade*(.07+.61*lace)*(.3+.7*fall);
    float stream=smoothstep(.36,.79,.54*streak+.28*fall+.18*tiny);
    froth=froth*.85+cascade*(.024+.53*stream)*(.32+.68*filament);
    froth+=strength*saturate(slope)*filament*(.024+.24*smoothstep(.37,.84,fall+.18*tiny));
   }
   // Falling water carries small bright ridges down the rock face.
   float2 strand=float2(76*q.x+27*q.y,28*h.p.z+32*t);
   float laceFine=noise(strand+.7*fall);
   laceFine=lerp(.5,laceFine,activity);
   float strandCore=1-smoothstep(.012,.136,abs(laceFine+.26*tiny-.63));
   froth*=edge*(.44+.66*laceFine+.91*strandCore);
   if(ebbOn(64) && !falling){
    // At the foot of a cascade, carry the pool's aeration up the film.
    float4 air=sampleField(h.p.xy,4);
    float toe=1-smoothstep(.21,.76,h.p.z+.15*(streak-.5));
    float wash=toe*smoothstep(.035,.18,depth)*saturate(air.x+.55*air.y);
    froth=lerp(froth,.4+.53*laceFine,wash*edge*(.31+.61*fall));
   }
   if(ebbOn(512)&&!falling){
    float vein=noise(float2(29*q.x+9*q.y,7*h.p.z+10*t));
    froth*=.31+.95*vein;
    froth+=.13*strength*strandCore*saturate(slope);
   }
   froth*=.13+.87*activity;
   if(ebbOn(4096)&&!falling){
    float bubbles=carriedFoam(h.p.xy);
    float wetEdge=smoothstep(.0001,.005,h.thickness);
    float foamPatch=smoothstep(.16,.85,bubbles);
    float filaments=smoothstep(.36,.82,.46*fall+.28*tiny+.26*streak);
    float coverage=foamPatch*(.009+.18*activity*filaments*filaments);
    froth=wetEdge*(.61*froth+coverage);
    strength=smoothstep(.0003,.011,h.thickness);
   }
   float3 dampRock=stone*.31*(float3(.41,.48,.61)+vis*solarIrr*saturate(dot(rockN,l))/piPT);
   transmittedRock=lerp(dampRock,transmittedRock,strength);
   float3 surface=lerp(transmittedRock,float3(.55,.64,.73)*(.47+vis*saturate(dot(coat,l))),saturate(froth));
   float F=dielectric(-dot(coat,d))*(1-saturate(froth))*lerp(.09,1,strength);
   if(falling){
    // Thin falling threads transmit the background. Keep their glints
    // local rather than turning each open strip into a solid rectangle.
    float3 glint=environmentPT(reflect(d,coat),vis>0);
    float opacity=.046+.47*smoothstep(.25,.85,streak)*(.3+.7*tiny);
    if(ebbOn(128))opacity=.055+.49*smoothstep(.22,.8,.47*fall+.3*tiny+.23*streak);
    result+=throughput*(opacity*surface+min(F,.13)*glint);
    throughput*=(1-opacity)*(1-min(F,.13));
    if(!bounce)direct=result;
    origin+=d*.0005;continue;
   }
   result+=throughput*surface*(1-F);
   if(!bounce){direct=result;scale=.18;}
   d=reflect(d,coat);origin+=h.n*.001;throughput*=F;
   if(!bounce && shoot(origin,d,45,true).kind<0){
    result+=throughput*environmentPT(d,true);direct=result;break;
   }
   continue;
  }
  if(h.kind==0){
   float3 base,normal;float hollow,joints,mineral,grain;
   float2 gradient=slopeAt(h.p.xy,0);
   stoneMaterial(h.p,gradient,base,normal,hollow,joints,mineral,grain);
   float pores=0,roughMap=.5;
   if(ebbOn(256)){
    float3 face=normalize(float3(-gradient,1));
    Cliff mat=cliffAt(h.p,face);
    // Retain facet relief from actual displaced geometry at medium scales.
    float3 facetN=normalize(lerp(normal,h.n,.50));
    normal=normalize(facetN+1.14*mat.bump);
    pores=mat.cavity;roughMap=mat.rough;
    float ridge=saturate(.5+2.8*(h.n.z-face.z));
    float weather=smoothstep(.19,.78,.69*mineral+.31*grain);
    float3 mineralTone=lerp(float3(.85,.94,1.02),float3(1.15,1.025,.88),weather);
    base*=lerp(1,mat.tint,.81)*(1-.51*pores)*mineralTone*lerp(.91,1.17,ridge);
    base*=lerp(1.34,1.04,pores);
    hollow=saturate(hollow+.44*pores);
   }
   if(dot(normal,-d)>.04 && dot(normal,h.n)>.15)n=normal;
   float wet=sampleField(h.p.xy,4).z;
   float damp=inWater?1:tidalFilm(wet,h.p,mineral,joints,hollow);
   float runoff=0,froth=0;
   if(!inWater && ebbOn(2)){
    float4 film=returnField(h.p.xy);
    float2 along=-gradient/max(.3,length(gradient));
    // A receding stain cannot drive an oscillating specular normal.
    // Keep mineral texture anchored. Only active runoff carries ripples.
    float clock=iTime.x+exposureTime(1.45*along);
    // The stored direction may turn sharply on a ridge: keep the
    // fine texture anchored in world space and advect downhill.
    float2 q=h.p.xy+float2(.12,-.08)*h.p.z;
    float streak=noise(q*26);
    float thread=smoothstep(.33,.78,noise(q*37+.26*streak));
    float moving=filmMotion(h.p.xy)*smoothstep(.001,.006,film.y)*smoothstep(.05,.62,length(sampleField(h.p.xy,0).zw));
    float pulse=lerp(.5,noise(float2(14*q.x+4*q.y,5*h.p.z+6.5*clock)),moving);
    runoff=smoothstep(.00008,.0014,film.y*(.46+streak));
    froth=runoff*(.016+.44*thread*smoothstep(.31,.91,.64*pulse+.36*streak))
          *smoothstep(.00008,.0026,film.y)*(.12+.88*saturate(length(gradient)));
    if(ebbOn(16))froth*=.16;
    damp=lerp(damp,1,runoff);
    n=normalize(n+moving*runoff*.23*float3(along*(pulse-.5),streak-.5));
   }
   float3 albedo=lerp(base*lerp(.91,inWater?.32:.29,damp),float3(.56,.65,.69),froth);
   float3 glossy=reflect(d,n);
   float f=0;
   if(!inWater){
    uint glossSeed=seed^0x62a9d9edu;
    float glossDamp=damp;
    float rough=filmRoughness(damp,grain)*lerp(1,.8,damp)*(1-.18*runoff);
    float polish=0;
    float3 beadNormal=0;
    if(ebbOn(16)){
     // Diffuse darkening outlasts the continuous specular film. Break
     // the latter at exposed grains, holding it longer in channels.
     float2 facet=h.p.xy+float2(.37,-.51)*h.p.z;
     float patch=noise(facet*5.3+.62*noise(facet*12));
     float trickle=noise(float2(22*facet.x-9*facet.y,4*h.p.z+3*facet.y));
     float hold=.38*patch+.26*trickle+.18*grain+.17*joints+.16*hollow;
     // Residual splash mottling fades above the tidal band.
     float mist=(1-smoothstep(1.01,2.14,h.p.z))*smoothstep(.22,.62,hold);
     float coverWet=max(damp,mist);
     float coverage=smoothstep(.24,.66,hold+.21*wet+.11*coverWet);
     float fleck=noise(facet*57+3);
     float beads=smoothstep(.55,.74,.41*trickle+.27*grain+.32*fleck+.09*joints);
     beadNormal=normalize(float3(.09+.33*(grain-.5),.18*(patch-.5),1));
     beadNormal*=beads*smoothstep(.32,.75,h.n.z);
     polish=max(runoff,coverWet*coverage);
     glossDamp=lerp(.24*damp,1,polish);
     rough=lerp(.44-.12*damp,.144+.048*(1-grain),polish);
     albedo*=1-.21*polish;
    }
    float3 bedN=normalize(float3(-gradient,1));
    if(ebbOn(512))bedN=normalize(lerp(bedN,h.n,.42));
    float3 coatNormal=normalize(lerp(n,bedN,ebbOn(16)?.67*polish:.44*damp));
    if(ebbOn(256)){
     rough=clamp(rough+(.27-.16*polish)*(roughMap-.5),.115,.62);
     // The water fills small pits before covering the raised grains.
     float fill=saturate(polish*(.63+.48*pores+.26*(1-roughMap)));
     coatNormal=normalize(lerp(coatNormal,bedN,.48*fill));
    }
    // Small pools settle toward horizontal on a subset of wet facets.
    float pool=smoothstep(.12,.72,polish)*length(beadNormal);
    if(pool>0)coatNormal=normalize(lerp(coatNormal,normalize(beadNormal),.74*pool));
    if(dot(coatNormal,-d)<.04)coatNormal=n;
    f=rockGloss(coatNormal,-d,rough,glossSeed,glossy)*(.22+.78*glossDamp);
    if(ebbOn(16))f=min(.96,f*(1+.26*polish));
    if(dot(glossy,h.n)<=0)f=0;
   }
   float3 lighting=inWater?0:diffuseSun(h.p+h.n*.001,n,seed);
   result+=throughput*lighting*albedo*(1-f);
   if(!bounce){direct=result;scale=albedo.g+f;}
   // Split off the directly visible dome at the first glossy interface.
   // The remaining diffuse path retains its exact mixture weight.
   if(!bounce && f>0 && shoot(h.p+h.n*.001,glossy,45,true).kind<0){
    result+=throughput*f*environmentPT(glossy,true);
    direct=result;
    throughput*=albedo*(1-f);
    diffuseEvents++;d=cosineSample(n,seed);connect=inWater;
   }else if(uniform01(seed)<f){
    d=glossy;
   }else{
    throughput*=albedo;
    diffuseEvents++;d=cosineSample(n,seed);connect=inWater;
   }
   // Rays below the geometric plane must not transport light through
   // the opaque bed, even when the shading normal tilts across the edge.
   if(dot(d,h.n)<=0)break;
   origin+=h.n*.001;
   continue;
  }
  if(h.kind==1){
   float3 micro=normalDetail(h);
   if(dot(micro,-d)>.05)n=micro;
   if(!inWater){
    float2 foam=foamAt(h,n);
    if(ebbOn(16)){
     float gap=h.p.z-heightAt(h.p.xy,0);
     foam.x*=lerp(.06,1,smoothstep(.005,.14,gap));
    }
    if(ebbOn(8)){
     float2 cap=returnField(h.p.xy).zw;
     float crest=saturate(1-abs(h.p.z-heightAt(h.p.xy,1))/.34);
     float bulk=crest*(1-exp(-cap.x*35));
     foam.x+=bulk*bulk*.44*(1-foam.x);
     foam.y=lerp(foam.y,.81,bulk*.32);
     foam.y*=1-.41*crest*saturate((cap.y-cap.x)*46);
    }
    if(ebbOn(128)){
     float4 f=sampleField(h.p.xy,0);
     float run=returnField(h.p.xy).y;
     float cliff=smoothstep(.46,1.55,length(slopeAt(h.p.xy,0)));
     float pool=smoothstep(-.34,.23,h.p.z)*smoothstep(-.82,.08,f.x);
     float broken=noise(h.p.xy*34+float2(6,4)*(h.p.z+iTime.x*1.75));
     float cascade=pool*cliff*saturate(.53+run*145)*(.25+.64*broken);
     float crest=smoothstep(.17,.61,h.p.z)*smoothstep(.21,.65,cliff);
     cascade=max(cascade,crest*(.28+.5*broken));
     if(ebbOn(512)){
      // Aerated flow over the lip stretches vertically during the fall.
      float2 flowUV=float2(32*h.p.x-19*h.p.y,6*h.p.z+12*iTime.x);
      float strand=noise(flowUV+.37*broken);
      float curtain=pool*cliff*(1-smoothstep(.28,.92,h.n.z));
      cascade=lerp(cascade,.14+.65*strand,curtain);
      n=normalize(n+curtain*.16*float3(strand-.5,broken-.5,0));
     }
     foam.x=lerp(foam.x,.8,cascade);
     foam.y=lerp(foam.y,.82,cascade);
    }
    // Sample the entire diffuse lobe for foam. The first interface is
    // integrated separately below so its fine structure survives at low spp.
    float3 albedo=min(.96,foam.y)*float3(.91,.96,1.);
    if(bounce==0){
     // Keep the random stream aligned when there is no diffuse lobe.
     if(foam.x>0 || iTime.w==8 || iTime.w==9)
      result+=throughput*foam.x*albedo*diffuseSun(h.p,n,seed);
     else {uniform01(seed);uniform01(seed);}
     direct=result;
     scale=lerp(.28,albedo.g,foam.x);
     float chance=clamp(foam.x,.04,.96);
     if(foam.x>0 && uniform01(seed)<chance){
      throughput*=albedo*foam.x/chance;
      diffuseEvents++;d=cosineSample(n,seed);connect=inWater;
      continue;
     }
     if(foam.x>0)throughput*=(1-foam.x)/(1-chance);
    }else if(uniform01(seed)<foam.x){
     result+=throughput*albedo*diffuseSun(h.p,n,seed);
     throughput*=albedo;
     diffuseEvents++;d=cosineSample(n,seed);connect=inWater;
     continue;
    }
   }
  }
  if(ebbOn(512)&&h.kind==2&&!inWater){
   // Optical mixture for an unresolved aerated spray packet. Isolated
   // slow drops and all subsurface bubbles retain the dielectric path.
   float fast=smoothstep(1.65,3.85,h.dropSpeed);
   if(fast>0){
    float cloud=sprayDensity(h.p);
    float cover=fast*(.09+.61*smoothstep(.05,.64,cloud));
    float3 sky=float3(.43,.51,.57);
    float3 white=float3(.82,.89,.94)*(sky+.66*diffuseSun(h.p+h.n*.001,n,seed));
    result+=throughput*cover*white;
    throughput*=1-cover;
    if(!bounce)direct=result;
   }
  }
  // Air bubbles and airborne drops are closed curved dielectric interfaces.
  float eta=inWater?1.333:1/1.333;
  float3 transmitted=refract(d,n,eta);
  bool tir=dot(transmitted,transmitted)<.5;
  float F=tir?1:dielectric(inWater?-dot(n,transmitted):-dot(n,d));
  if(!bounce && !tir && shoot(h.p,reflect(d,n),45,true).kind<0){
   result+=throughput*F*environmentPT(reflect(d,n),true);
   direct=result;
   throughput*=(1-F)*eta*eta;
   d=transmitted;
   inWater=!inWater;
  }else if(tir||uniform01(seed)<F){
   d=reflect(d,n);
  }else{
   throughput*=eta*eta;
   d=transmitted;
   inWater=!inWater;
  }
 }
 return result;
}

#ifdef HEADLAND_LENS
#include "triplet.hlsli"
#endif
struct Feature {float3 direct; float scale; float3 indirect; float depth;float3 normal;float kind;float3 indirectSun;};
RWStructuredBuffer<Feature> features:register(u2);
[numthreads(8,8,1)]
void path(uint3 id:SV_DispatchThreadID){
 uint pixel=id.x+1280*id.y;
 uint frame=uint(round(iTime.x*30));
 uint seed=(pixel+1)*2654435761u^(frame+7)*2246822519u;
 uint spp=max(1u,uint(iTime.y));
 Feature f=(Feature)0;
 // Keep the optical sample locations independent of frame time. Moving
 // geometry still changes coverage and diffuse water paths retain new seeds.
 uint cameraSeed=(pixel+1)*2654435761u^0x47b6137bu;
 float rotation=uniform01(cameraSeed);
#ifdef HEADLAND_LENS
 float shiftX=uniform01(cameraSeed),shiftY=uniform01(cameraSeed);
#endif
 [loop]for(uint sampleIndex=0;sampleIndex<spp;sampleIndex++){
  // All segments of this path see the same instant, including shadows.
  shutterPT=2*((sampleIndex+uniform01(cameraSeed))/spp)-1;
  float2 jitter;
  jitter.x=frac((sampleIndex+uniform01(cameraSeed))/spp+rotation);jitter.y=uniform01(cameraSeed);
#ifdef HEADLAND_INSPECT
  jitter=.5;shutterPT=0;
#endif
  float2 st=(id.xy+jitter)/iResolution.xy;
#ifdef HEADLAND_CREST_DETAIL
  st=float2(.393,.356)+(st-.5)*.31;
#endif
  float3 origin=float3((st-.5)*dims,0)+eye*6;
  float3 direction=-eye;
  float illumination=1;
#ifdef HEADLAND_LENS
  float2 pupil=frac(float2(shiftX,shiftY)+sampleIndex*float2(.754877666,.569840291));
#ifdef HEADLAND_INSPECT
  pupil=float2(0,0);
#endif
  if(!tripletRay(st,pupil,origin,direction,illumination))continue;
  Hit h=shoot(origin,direction,60);
#else
  Hit h=shoot(origin,direction,16);
#endif
#ifdef HEADLAND_INSPECT
  // A deterministic primary hit. RGB stores the class; intensity records
  // the smooth normal, without history, indirect filtering or motion blur.
  float3 key=h.kind==0?float3(.47,.41,.35):h.kind==1?float3(.08,.53,1):
             h.kind==4?float3(1,.49,.06):h.kind==5?float3(.1,1,.38):float3(.9,.27,.89);
  key*=.54+.46*saturate(dot(h.n,normalize(float3(-.4,.27,.93))));
  float2 screen=(id.xy+.5)/iResolution.xy-.5;
  float vig=iTweakB.x>0 && marineOn(64)?1:1-.28*dot(screen,screen);
  f.direct=pow(.68*key/vig,2); f.normal=h.n;f.depth=h.d;f.kind=h.kind;
  features[pixel]=f;return;
#endif
  float3 direct=0,indirectSun=0;float scale=1;
  float3 c=environmentPT(direction,true);
  if(h.kind>=0){
   uint pathSeed=(h.kind==0 || h.kind==4)?(cameraSeed^((sampleIndex+3)*2246822519u)):seed;
   c=pathWalk(h,direction,false,pathSeed,direct,scale,indirectSun);
   seed=seed*747796405u+2891336453u;
  }
  float4 atmosphere=float4(0,0,0,1);
  if(h.kind>=0)atmosphere=marineAir(h.p,-direction,h.d);
  if(ebbOn(2048)&&h.kind>=0){
   float ds=min(2.7,h.d)/9,depth=0;
   [loop]for(int j=0;j<9;j++)depth+=impactFog(h.p-direction*((j+.5)*ds));
   float tr=exp(-.68*ds*depth);
   float sun=pow(saturate(dot(direction,normalize(sunVector))),8);
   atmosphere.rgb+=atmosphere.a*(1-tr)*float3(.67,.73,.78)*(.78+1.35*sun);
   atmosphere.a*=tr;
  }
  float weight=illumination*atmosphere.a;
  f.indirectSun+=indirectSun*weight;
  f.direct+=direct*weight+illumination*atmosphere.rgb;
  f.indirect+=max(0,c-direct)*weight;
  f.scale+=scale*weight;
  if(f.depth==0){f.kind=h.kind;f.normal=h.n;f.depth=h.d;}
 }
 f.indirect/=max(1e-8,f.scale);
 f.indirectSun/=max(1e-8,f.scale);
 f.direct/=spp;f.scale/=spp;
 features[pixel]=f;
}
// Denoise only the demodulated indirect radiance. Keep direct wet glints
// and contact shadows at their original spatial resolution.
[numthreads(8,8,1)]
void resolve(uint3 id:SV_DispatchThreadID){
 uint pixel=id.x+1280*id.y;
 Feature f=features[pixel];
 float3 sum=0;float total=0;
 float radius=iTime.y>8?2.5:8.;
 float3 solarSum=0;float solarWeight=0;
#ifdef HEADLAND_FAST
 const int stride=2;
#else
 const int stride=1;
#endif
 [loop]for(int j=-8;j<=8;j+=stride)[loop]for(int i=-8;i<=8;i+=stride){
  int2 q=clamp(int2(id.xy)+int2(i,j),0,int2(1279,719));
  Feature v=features[q.x+1280*q.y];
  if(v.kind!=f.kind)continue;
  float edge=-9*abs(f.depth-v.depth)-3*(1-saturate(dot(f.normal,v.normal)))-3*abs(v.scale-f.scale);
  float w=exp(-2.7*(i*i+j*j)/(radius*radius)+edge);
  if(f.kind==1 || f.kind==0){
   float ws=exp(-2.7*(i*i+j*j)/64.+edge);
   solarSum+=ws*v.indirectSun;
   solarWeight+=ws;
  }
  // Bound the leverage of rare bright paths only in the preview filter.
  float peakSample=max(v.indirect.x,max(v.indirect.y,v.indirect.z));
  sum+=w*v.indirect*min(1,(iTime.y>8?8.:1.8)/max(.001,peakSample));
  total+=w;
 }
 float3 solar=(f.kind==1 || f.kind==0)?solarSum/max(.0001,solarWeight):f.indirectSun;
 float3 col=f.direct+f.scale*(sum/max(.0001,total)+solar);
#ifdef HEADLAND_RAW
 col=f.direct+f.scale*(f.indirect+f.indirectSun);
#endif
 float peak=max(col.x,max(col.y,col.z)),ex=max(0,peak-.55);
 col*=1-ex/max(.001,peak)*(1-1/(1+ex/.53));
 float2 xy=(id.xy+.5)/iResolution.xy-.5;
 float falloff=iTweakB.x>0 && marineOn(64)?1:1-.28*dot(xy,xy);
 uint3 rgb=uint3(255*saturate(sqrt(max(col,0))*falloff)+.5);
 imageOut[pixel]=rgb.x|(rgb.y<<8)|(rgb.z<<16)|0xff000000;
}
