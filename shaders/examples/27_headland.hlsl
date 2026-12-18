#include "../common.hlsl"
#include "../coast/beach.hlsli"
static const float3 sunVector=float3(.49,-.87,.86);
#include "coast_optics.hlsli"
#include "../headland/wet_rock.hlsli"

// View from +y. Project the same orthographic rays as the spray rasterizer.
static const float2 dims=float2(21.6,16.26);
static const float3 eye=float3(0,.664816,.747);
float2 gridAt(float2 p){return clamp(p/.085+float2(160,120),0,float2(318.999,238.999));}
float4 values(uint i){
 return asfloat(uint4(SandGrid[i],SandGrid[i+1],SandGrid[i+2],SandGrid[i+3]));
}
float4 sampleField(float2 p,uint lane){
 float2 q=gridAt(p),f=frac(q);
 uint i=12*(uint(q.x)+320*uint(q.y))+lane;
 return lerp(lerp(values(i),values(i+12),f.x),lerp(values(i+3840),values(i+3852),f.x),f.y);
}
float heightAt(float2 p,uint layer){
 float2 q=gridAt(p),f=frac(q);
 uint i=12*(uint(q.x)+320*uint(q.y))+layer;
 return lerp(lerp(asfloat(SandGrid[i]),asfloat(SandGrid[i+12]),f.x),
             lerp(asfloat(SandGrid[i+3840]),asfloat(SandGrid[i+3852]),f.x),f.y);
}
float2 slopeAt(float2 p,uint layer){
 float2 d=float2(.048,0);
 return float2(heightAt(p+d,layer)-heightAt(p-d,layer),
               heightAt(p+d.yx,layer)-heightAt(p-d.yx,layer))/.096;
}
float intersectSea(float2 screen){
 float z=3.25,prev=z;
 [loop]for(int i=0;i<56;i++){
  float delta=z-heightAt(screen+float2(0,.89*z),1);
  if(delta<=0)break;
  prev=z;z-=clamp(.47*delta,.022,.135);
 }
 [unroll]for(int k=0;k<5;k++){
  float mid=.5*(z+prev);
  if(mid>heightAt(screen+float2(0,.89*mid),1))prev=mid;else z=mid;
 }
 return .5*(prev+z);
}
float shade(float3 p,float3 l){
 float visibility=1;
 float t=.06;
 [loop]for(int i=0;i<14;i++){
  float3 q=p+t*l;
  float gap=q.z-heightAt(q.xy,1);
  visibility=min(visibility,saturate(.62+gap/(.028+.092*t)));
  t=t*1.29+.046;
 }
 return visibility;
}
#ifdef HEADLAND_RT
#include "../headland/trace.hlsli"
#endif
// Distance to a deformed joint network. Used for rock fissures and foam edges.
float seamGradient(float2 p,out float2 slope){
 float2 va=0,vb=0;
 float2 cell=floor(p),f=frac(p);
 float a=4,b=4;
 [unroll]for(int i=0;i<9;i++){
  float2 d=float2(i%3-1,i/3-1);
  float2 v=d+.13+.74*float2(hash(cell+d),hash(cell+d+31))-f;
  float r=dot(v,v);
  if(r<a){vb=va;b=a;va=v;a=r;}
  else if(r<b){vb=v;b=r;}
 }
 slope=va*rsqrt(max(a,1e-8))-vb*rsqrt(max(b,1e-8));
 return sqrt(b)-sqrt(a);
}
float seam(float2 p){float2 slope;return seamGradient(p,slope);}
// Fault coordinates shared with rock() in liquid/headland.cpp. Use the
// same slanted strike, offsets and terminations for the cut and its rind.
float2 faultCoordinates(float2 p){
 return float2(dot(p,float2(.81,.39)),dot(p,float2(-.32,.89)));
}
float faultDistance(float2 uv){
 float U=uv.x,V=uv.y;
 float k=U+.075*sin(2.4*V+.7*U)+.035*sin(6.3*V-1.9*U);
 float h=V+.16*U+.09*sin(3.4*U+.6*V);
 float d=V-.53*U+.09*sin(2.7*U+V);
 float a=min(min(abs(k+1.46),abs(k+.33)),min(abs(k-1.61),abs(k-2.38)));
 a=min(a,min(abs(k-4.65),min(abs(k-5.94),abs(k-8.72))));
 float b=min(min(abs(h+4.3),abs(h+2.08)),min(abs(h-.7),abs(h-3.96)));
 float c=min(abs(d+1.32),abs(d-2.36));
 a+=.12*saturate(.25-.65*sin(1.22*V+.8*U));
 b+=.11*saturate(.55-.8*cos(2.1*U-V));
 c+=.12*saturate(.19+.42*sin(3.2*U+V));
 return min(a,min(b,c));
}
float tidalFilm(float wet,float3 p,float mineral,float joints,float hollow){
 float2 q=p.xy+float2(.26,-.17)*p.z;
 float streak=noise(float2(dot(q,float2(9,4)),p.z*1.4+q.y));
 float reach=.44+.36*noise(q*1.34)+.24*streak+.22*joints+.10*hollow;
 float damp=1-smoothstep(reach-.29,reach+.23,p.z);
 return saturate(max(rockFilm(wet,p.z,mineral,joints,hollow),damp*(.68+.32*streak)));
}
void stoneMaterial(float3 p,float2 grad,out float3 base,out float3 n,out float hollow,
                   out float joints,out float mineral,out float grain){
 float2 uv=faultCoordinates(p.xy);
 float3 face=normalize(float3(-grad,1));
 // Two oblique charts retain texture along steep faces. Tilt the bedding
 // through the stone rather than painting repeated stripes on the cap.
 float2 q=uv+float2(.43,-.67)*p.z;
 float2 r=float2(uv.x-.35*uv.y,p.z+.32*uv.y+.13*uv.x);
 float chip=noise(q*19+4);
 grain=.54*chip+.46*noise(r*24+13);
 float w=fb(q*1.15);
 // At oblique angles the side chart keeps the aggregate from running
 // vertically down the wall. Fade subpixel grains in the wide view.
 float close=0;
#ifdef HEADLAND_PATH
 if(iTweakB.x!=0)close=1-smoothstep(.004,.012,abs(iTweakB.x)*iTweakA.w/(52.08*iResolution.x));
#endif
 float2 side=float2(uv.x-.28*uv.y+.48*p.z,uv.y-.67*p.z);
 float speck=noise(side*34+9);
 float crystal=noise(side*51+3);
 if(close>0){
  crystal=lerp(crystal,noise(side*176+21),close*.67);
  grain=lerp(grain,noise(r*89+14),close*.4);
 }
 float bed=r.y+.044*(w-.5)+.032*(noise(q*8)-.5)+.012*(speck-.5);
 float2 strata=float2(r.x+.31*uv.y,bed);
 float lam=noise(strata*float2(2.2,13));
 float grit=noise(strata*float2(7,39));
 float band=noise(strata*float2(.69,4)+11);
 float islands=smoothstep(.28,.74,noise(uv*3.2+p.z)+.23*(chip-.5));
 mineral=saturate(.49*w+.24*noise(q*3+2)+.18*band+.095*lam+.055*islands);
 float distance=faultDistance(uv+.022*(grain-.5));
 float root=1-smoothstep(.006,.047,distance);
 float2 crackSlope;
 float fracture=seamGradient(float2(uv.y+.23*uv.x,uv.x*.64+.46*p.z)*1.26+.075*(lam-.5)+.023*(speck-.5),crackSlope);
 float3 edgeDir=crackSlope.x*float3(-.1337,.9797,0)+crackSlope.y*float3(.5184,.2496,.46);
 float hair=(1-smoothstep(.004,.031,fracture))*smoothstep(.37,.66,w+.23*(chip-.5));
 joints=saturate(root+.76*hair);
 float2 e=float2(.19,0);
 float4 ridge=float4(heightAt(p.xy+e,0),heightAt(p.xy-e,0),
                     heightAt(p.xy+e.yx,0),heightAt(p.xy-e.yx,0))-p.z;
 hollow=dot(saturate(ridge*3.4),float4(.25,.25,.25,.25));
 float convex=saturate(-dot(ridge,float4(1,1,1,1))*2.5);
 float pale=smoothstep(.78,.92,grit+.17*lam)*smoothstep(.43,.68,band)*islands;
 float iron=smoothstep(.52,.83,w+.18*lam)*smoothstep(.2,.76,face.z);
 base=lerp(float3(.065,.071,.083),float3(.19,.166,.143),smoothstep(.15,.88,mineral));
 base*=lerp(float3(1,1,1),float3(1.10,.96,.83),iron);
 base*=.35+.48*grain+.26*speck+.13*grit+.065*lam+.29*crystal;

 float flakes=smoothstep(.69,.91,crystal+.12*grain)*smoothstep(.22,.78,speck);
 base+=float3(.105,.102,.093)*flakes;

 base*=1-.38*smoothstep(.73,.93,noise(q*26+49)+.16*grit);
 base+=float3(.104,.10,.088)*(pale+.25*convex*(.35+chip));
 base*=max(.22,1-.55*root-.38*hair-.24*hollow);
 // A ledge normal and a fine tangent relief. Keep the face orientation
 // independent of the camera and avoid rounding the cap into the wall.
 float3 plate=normalize(float3(ridge.yw-ridge.xz,.38));
 float3 broad=normalize(lerp(face,plate,.32*smoothstep(.4,.89,dot(plate,face))));
 float3 relief=float3(chip,noise(q*16+19),grit)-.5;
 float3 ledge=float3(.23,-.4,1)*(lam-.5);
 float3 bump=.36*relief+.16*float3(crystal-.5,speck-.5,chip-.5)+.12*ledge+.16*(float3(noise(q*5),noise(q*6+7),band)-.5);
 // The two nearest cells exchange places across the split. Their
 // distance gradient turns the normal inward on both sides of its lip.
 float lip=smoothstep(.002,.012,fracture)*(1-smoothstep(.017,.055,fracture));
 bump-=edgeDir*(.28*lip*smoothstep(.3,.58,w));
 n=normalize(broad+bump-broad*dot(bump,broad));
}
float3 basalt(float3 p,float wet,float depth,float vis,float3 l,float2 grad){
 float3 base,n;
 float hollow,joints,mineral,grain;
 stoneMaterial(p,grad,base,n,hollow,joints,mineral,grain);
 float damp=tidalFilm(wet,p,mineral,joints,hollow);
 float cover=damp*(1-smoothstep(.001,.025,depth));
 float3 coatNormal=normalize(lerp(n,normalize(float3(-grad,1)),.52*cover));
 float nl=saturate(dot(n,l)),nv=saturate(dot(coatNormal,eye));
 float coatNL=saturate(dot(coatNormal,l));
 float ao=saturate(.68+.32*n.z-.23*joints-.72*hollow);
#ifdef HEADLAND_RT
#ifdef HEADLAND_INLINE_LIGHT
 ao*=.34+.78*ambientAccess(p,normalize(float3(-grad,1)));
#else
 ao*=.34+.78*rockSky(p);
#endif
#endif
 float3 sky=float3(.32,.40,.56)*ao*(.9+.22*dot(n,l));
 float3 sun=float3(1.38,1.14,.94)*vis*nl;
 float3 halfVec=normalize(l+eye);
 float rough=filmRoughness(damp,grain);
 float h=saturate(dot(coatNormal,halfVec));
 float a=rough*rough,a2=a*a;
 float denom=(1-h*h)+h*h*a2;
 float D=a2/(3.14159265*denom*denom);
 float G=.5/max(.0001,coatNL*sqrt(nv*nv*(1-a2)+a2)+nv*sqrt(coatNL*coatNL*(1-a2)+a2));
 float spec=D*G*filmFresnel(dot(halfVec,eye))*smoothstep(0,.09,nv);
 float3 diffuse=base*(.65-.36*damp)*(sky*(1-cover*filmFresnel(nv))+sun*filmTransmission(cover,nv,coatNL));
 float3 highlight=float3(1.38,1.14,.94)*vis*coatNL*spec*(.22+.78*cover)*(1-smoothstep(.001,.025,depth));
 // A grazing facet on the far wall often reflects the pool or another
 // rock. Only the upper hemisphere can contribute direct skylight.
 float3 reflected=reflect(-eye,coatNormal);
#ifdef HEADLAND_RT
 float filmWeight=cover;
 float3 indirect=float3(.035,.05,.06);
 if(filmWeight>.01){
  float3 o=p+.032*normalize(float3(-grad,1));
#ifdef HEADLAND_INLINE_LIGHT
  if(iTime.z>=4)indirect=filmReturn(o,reflected);
  else
#endif
  {
  float distanceRT=traceSurface(o,reflected,1,4.8,.045);
  if(distanceRT>0){
   float3 hit=o+distanceRT*reflected;
   float4 field=sampleField(hit.xy,0);
   float4 state=sampleField(hit.xy,4);
   indirect=field.y-field.x>.025 ? lerp(float3(.026,.085,.082),float3(.52,.62,.66),state.x)
                                : bounceRock(hit,l,state.z);
  }else{
   indirect=lerp(indirect,float3(.42,.51,.64),smoothstep(.02,.40,reflected.z));
  }
 }
 }
 return diffuse + filmWeight*ao*filmFresnel(nv)*indirect + highlight;
#else
 float skyView=smoothstep(0,.24,reflected.z)*(1-smoothstep(.001,.025,depth));
 [branch]if(cover*skyView>.001 && reflected.z<.94){
  float dRay=.085;
  [loop]for(int i=0;i<7;i++){
   float3 q=p+dRay*reflected;
   skyView*=smoothstep(-.025,.025,q.z-heightAt(q.xy,0));
   dRay*=1.78;
  }
 }
 return diffuse+cover*ao*filmFresnel(nv)*skyView*float3(.34,.54,.90)+highlight;
#endif
}
// Continuous offshore normals, independent of the resetting flow maps.
float2 offshoreSlope(float2 p,float t){
 float2 slope=0;
 [unroll]for(int j=0;j<6;j++){
  float k=2.1+.91*j;
  float angle=.41*sin(2.41*j+.5);
  float2 dir=float2(cos(angle),sin(angle));
  slope+=dir*(.052-.004*j)*cos(k*dot(dir,p)-sqrt(9.81*k)*t+2.73*j);
 }
 return slope;
}
float2 ripples(float2 p,float t){
 float2 slope=0;
 [unroll]for(int j=0;j<12;j++){
  float k=4.7*exp2(.38*j);
  float angle=1.27*sin(3.67*j+.64*j*j);
  float2 dir=float2(cos(angle),sin(angle));
  float a=.035-.0017*j;
  slope+=dir*(a*cos(dot(p,dir)*k-sqrt(9.81*k+.000071*k*k*k)*t+4.23*j)
                *(1-smoothstep(1.4,3.14,k*dims.x/iResolution.x)));
 }
 return slope;
}
float2 web(float2 p){
 float2 q=p+.85*(float2(fb(1.76*p),fb(1.94*p+24))-.5);
 float lace=exp(-seam(q*1.83)*10);
 float small=exp(-seam(q*3.8)*9);
 return float2(fb(q*3.6),lace+.44*small);
}
float2 foamMaterial(float2 vel,float2 u,float2 v,float weight,float2 film,
                    float2 big,float4 s,float depth,float3 n,float3 l){
  float speed=length(vel);
  // Resolve clusters, not individual bubbles. Avoid subpixel octaves
  // and transport both scales with the same flow as the foam sheet.
  float pores=lerp(noise(v*9),noise(u*9),weight);
  // Integrate fast-moving grain over a half-frame shutter at 30 Hz.
  float2 blur=vel*(21./240.);
  float grain=lerp(noise(v*21+17-blur),noise(u*21+17-blur),weight);
  grain=.5*(grain+lerp(noise(v*21+17+blur),noise(u*21+17+blur),weight));
  float flecks=.5+(grain-.5)*.62+(pores-.5)*.24;
  float streak=saturate(.68*length(big)+.31*speed);
  float network=film.y*(.31+.9*streak)+.28*flecks;
  // Impact packs the film. As entrained air clears, retain the
  // advected seams longer than the interiors of the foam patches.
  float fresh=smoothstep(.08,.64,s.w+.26*s.y);
  float presence=smoothstep(.035,.35,s.x+.08*s.y);
  float sheet=s.x*max(0,3.3*film.x-1.39+.52*fresh);
  float strands=presence*smoothstep(.16,.79,network+.23*(flecks-.5));
  float breakup=smoothstep(.45,1.6,length(big)+.25*speed)*(1-fresh);
  float coverage=smoothstep(.10,.94,sheet+.62*strands+.53*fresh-.36*breakup*pores);
  float tau=coverage*(.18+1.54*film.x+2.3*network+.42*flecks+.6*fresh);
  float voids=smoothstep(.63,.92,pores+.17*(grain-.5));
  float rim=4*voids*(1-voids);
  tau*=1-.52*voids+.22*rim;
  // Keep clear water visible between seams in deep, ageing foam.
  float oldSea=smoothstep(.36,1.25,depth)*(1-fresh);
  tau*=1-.53*oldSea*(1-.55*strands);
  tau*=lerp(.26,1,smoothstep(.006,.09,depth));
  float tint=(.13+.55*film.x+.42*flecks+.11*network)*(1-.27*voids+rim*(.06+.19*saturate(dot(n,l))));
  return float2(1-exp(-tau),tint);
}
float3 whitewater(float3 energy,float2 p,float2 vel,float2 u,float2 v,float weight,float2 film,
                  float2 big,float4 s,float depth,float3 n,float vis,float3 pos,float3 l,float openSky){
  float2 mat=foamMaterial(vel,u,v,weight,film,big,s,depth,n,l);
  float3 light=float3(.37,.50,.76)*(.53+.37*n.z)+vis*float3(1.11,.95,.76)*(.36+.58*saturate(dot(n,l)));
#ifdef HEADLAND_RT
  // Diffuse whitewater receives less skylight inside rock crevices.
  float3 foamSky=float3(.34,.45,.62)*(.48+.43*n.z)*(.22+.78*openSky);
  float sunAccess=vis;
#ifdef HEADLAND_INLINE_LIGHT
  if(iTime.z<3)
#endif
  if(vis>.01 && traceSurface(pos+float3(0,0,.034),l,0,4,.07)>0)sunAccess=0;
  light=foamSky+sunAccess*float3(1.13,1.01,.85)*(.31+.65*saturate(dot(n,l)));
#endif
  return lerp(max(0,energy),light*mat.y,mat.x);
}
float3 scene(float2 st){
 float t=iTime.x;
 float2 screen=(st-.5)*dims;
 float z=intersectSea(screen);
 float2 p=screen+float2(0,.89*z);
 float4 h=sampleField(p,0),s=sampleField(p,4);
 float depth=max(0,h.y-h.x);
 float3 pos=float3(p,z),l=normalize(sunVector);
 float vis=shade(pos,l);
 float3 rock=0;
 if(depth<.64)rock=basalt(float3(p,h.x),s.z,depth,vis,l,slopeAt(p,0));
 float3 col=rock;
 if(depth>.001){
  float4 flow=sampleField(p,8);
  // Match the 24-frame tracer cycle. Reset only the invisible map.
  float weight=.5-.5*cos(6.283185*t/.8);
  float2 u=p-flow.xy,v=p-flow.zw;
  float2 film=float2(.5,0);
  [branch]if(s.x+s.w>.015)film=lerp(web(v),web(u),weight);
  // Reuse surface taps for curvature and the reflection normal.
  float2 offset=float2(.048,0);
  float4 taps=float4(heightAt(p+offset,1),heightAt(p-offset,1),
                     heightAt(p+offset.yx,1),heightAt(p-offset.yx,1));
  float2 big=(taps.xz-taps.yw)/.096;
  float2 fine=lerp(ripples(v,t),ripples(u,t),weight);
  float2 vel=h.zw;
  float speed=length(vel);
  float rough=saturate(s.x+.25*speed+.64*s.w);
  float offshore=smoothstep(.32,1.45,depth)*(1-smoothstep(.06,.70,s.w+.68*s.x));
  float2 detail=offshore*offshoreSlope(p,t)+fine*lerp(1.67+rough,1.24,offshore);
  float3 n=normalize(float3(-big-detail,1));
  float3 r=reflect(-eye,n);
  float3 ray=refract(-eye,n,1/1.333);
  float path=depth/max(.2,-ray.z);
#ifdef HEADLAND_RT
  float bedHit=traceSurface(pos,ray,0,1.85,.004);
  path=bedHit>0?bedHit:1.85;
  if(path<1.85){
   float3 floorPoint=pos+path*ray;
   float3 bottom=bounceRock(floorPoint,l,1);
   float curve=4*h.y-dot(taps,float4(1,1,1,1));
   float focus=saturate(18*curve*path)*(1-smoothstep(.05,.45,s.x));
   bottom*=1+.75*vis*focus;
   rock=lerp(rock,bottom,smoothstep(.012,.085,depth));
  }
#endif
  float3 body=lerp(float3(.009,.041,.039),float3(.024,.126,.102),saturate(.5+.32*vis+.32*n.y-.39*path));
  body*=.52+.69*vis;
  // Keep the troughs dark and let the raised, sun-facing facets show green.
  float crest=smoothstep(-.17,.34,h.y)*saturate(.45+1.8*dot(n.xy,l.xy));
  body=lerp(body,body*float3(.57,.68,.88)+crest*float3(.009,.068,.056),offshore);
  // Approximate focusing from the convergence of neighbouring rays.
#ifdef HEADLAND_RT
  float3 through=exp(-float3(2.15,1.12,.82)*path)*(1-smoothstep(1.15,1.85,path));
  body=lerp(body,rock,through);
#else
  if(path<.64){
   float curve=4*h.y-dot(taps,float4(1,1,1,1));
   float focus=saturate(20*curve*path)*(1-smoothstep(.05,.45,s.x));
   float3 trans=exp(-float3(2.4,1.16,.85)*path)*(1-smoothstep(.26,.64,path));
   body=lerp(body,rock*(1+.65*vis*focus),trans);
  }
#endif
  body=lerp(body,float3(.18,.39,.39),1-exp(-1.3*s.y*min(path*3,1)));
  float3 sky,sun;
  float2 wind=normalize(float2(.88,.54)+.19*vel);
  float2 variance=float2(.0013,.00086)+rough*.0021;
  float3 water=seaLight(sqrt(max(body,0)),n,eye,variance,vis,wind,true,t,sky,sun);
  float3 energy=water*water;
#ifdef HEADLAND_RT
  float openSky=rockSky(pos);
  energy=sky+sun+max(0,energy-sky-sun)*lerp(float3(.32,.41,.53),float3(1,1,1),openSky);
#endif
  // March against the same world-space bed as the primary ray.
#ifdef HEADLAND_RT
  float3 origin=pos+.024*normalize(float3(-big,1));
  float dist=traceSurface(origin,r,1,5.4,.06);
  if(dist>0){
   float3 hit=origin+dist*r;
   float4 field=sampleField(hit.xy,0),state=sampleField(hit.xy,4);
   float3 reflectedColor=field.y-field.x>.025?
      lerp(float3(.019,.067,.068),float3(.54,.64,.69),state.x):
      bounceRock(hit,l,state.z);
   float mask=1-smoothstep(4.3,5.4,dist);
   energy=lerp(energy,max(0,energy-sky-sun)+reflectedColor*dielectric(dot(n,eye)),mask);
  }
#else
  float occluded=0;
  if(r.z<.94){
   float d=.07;
   [loop]for(int i=0;i<13;i++){
    float3 probe=pos+r*d;
    float gap=heightAt(probe.xy,0)-probe.z;
    occluded=max(occluded,smoothstep(-.08,.06,gap)*(1-smoothstep(2.7,6,d)));
    d=1.33*d+.037;
   }
  }
  energy+=occluded*(.043*dielectric(dot(n,eye))-sky);
#endif
  float3 layer=whitewater(energy,p,vel,u,v,weight,film,big,s,depth,n,vis,pos,l,
#ifdef HEADLAND_RT
                           openSky
#else
                           1
#endif
                           );
  col=lerp(rock,layer,smoothstep(.001,.021,depth));
 }
 int2 pixel=clamp(int2(st*float2(1280,720)),0,int2(1279,719));
 uint spray=SandGrid[921600+pixel.x+pixel.y*1280];
 float amount=float(spray&65535)/65535*smoothstep(-.015,.04,float(spray>>16)/4096-4-z);
 col=lerp(col,float3(.74,.84,1.02)*(.54+vis),amount);
 // A single shoulder for reflected light, wet stone and whitewater.
 float peak=max(col.x,max(col.y,col.z));
 float ex=max(0.,peak-.55);
 col*=1-ex/max(.001,peak)*(1-1/(1+ex/.53));
 return sqrt(max(col,0))*(1-.28*dot(st-.5,st-.5));
}
float4 PSMain(float4 pos:SV_POSITION):SV_TARGET{
 if(iSandGrid.w!=28)return float4(0,0,0,1);
#ifdef HEADLAND_TEMPORAL
 // Four rotated subpixel positions with zero mean over four frames.
 int frame=int(round(iTime.x*30))&3;
 float2 jitter=frame==0?float2(-.375,-.125):frame==1?float2(.125,-.375):
               frame==2?float2(.375,.125):float2(-.125,.375);
 pos.xy+=jitter;
#endif
 return float4(scene(pos.xy/iResolution.xy),1);
}
