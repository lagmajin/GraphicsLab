// Moving shoreline with hydrostatic reconstruction, two transported tracers
// and ballistic droplets. x is shoreward, y points toward the camera.
#include <algorithm>
#include <chrono>
#include <thread>
#include <cstdlib>
#include <array>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <random>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>
#ifdef HEADLAND_FLIP
#include "headland_flip.h"
#include "../src/headland_mesh.h"
#include "../src/headland_runoff.h"
#endif
using namespace std;
namespace {
constexpr int W=320,H=240,N=W*H;
constexpr float dx=.085f,g=9.81f;
float sat(float x){return clamp(x,0.f,1.f);}
float mixf(float a,float b,float t){return a+(b-a)*t;}
float rnd(int x,int y){
 uint32_t n=uint32_t(x)*0x9e3779b9u+uint32_t(y)*0x85ebca6bu;
 n=(n^(n>>16))*0x7feb352du; n=(n^(n>>15))*0x846ca68bu;
 return float(n^(n>>16))*2.3283064e-10f;
}
float noise(float x,float y){
 int i=floor(x),j=floor(y);
 float a=x-i,b=y-j; a*=a*(3-2*a);b*=b*(3-2*b);
 return mixf(mixf(rnd(i,j),rnd(i+1,j),a),mixf(rnd(i,j+1),rnd(i+1,j+1),a),b);
}
// Intersect slanted joint planes with a tilted, eroded cap.
struct Block{float x,y,a,b,angle,top,sx,sy;};
float rock(float x,float y){
 static const Block blocks[]={
 {1,-1.5,3.75,1.95,-.26,.43,-.04,-.16},{-.92,-2,1.53,1.23,-.19,1.04,.27,-.12},
 {1.3,-2.24,1.66,1.43,-.42,1.67,.18,-.08},{3.65,-2.55,1.32,1.84,.48,1.21,-.25,.18},
 {5.04,-2.35,1.23,1.35,.52,.86,-.14,-.23},{-.81,-.3,1.08,.73,.07,.29,.1,-.25},
 {1.04,.55,1.86,1.15,-.24,.22,.09,-.09},{2.78,.3,.72,1.07,.45,.51,.26,-.1},
 {4.39,.75,1.13,.77,.21,.66,-.22,-.24},{-3.43,.72,.85,.57,-.24,.28,.14,.08},
 {-2.97,1.48,.46,.38,.72,.08,.2,-.16},{-1.6,2.4,1.28,.94,.33,-.12,.09,.16},
 {6.97,3.97,2.61,1.35,.69,1.49,.05,.29},{5.48,3.19,1.78,1.15,-.23,1.13,.3,.06},
 {4.23,4.38,.93,1.08,-.32,.49,.24,.21},{7.85,1.03,1.72,1.34,.39,.88,.22,-.16},
 {9.5,-1.61,2.82,1.67,.46,1.69,.19,-.22},{9.77,5.97,2.38,3.9,-.2,1.73,.14,.29},
 {6.85,-7.25,3.64,2.8,.22,2.2,.27,-.03},{2.74,-6.98,2.19,1.47,-.5,.63,.22,-.3},
 {-5.31,-5,1.34,1.11,.44,-.39,.06,.05},{-.62,6.12,2.1,1.17,-.21,-.36,.12,.13},
 {3.16,3.84,.57,.44,-.6,.42,-.22,.31},{2.55,4.24,.33,.46,.4,.21,.4,-.21},
 {4.86,2.04,.52,.31,.11,.29,.22,.36},{-.87,-3.58,.52,.67,.7,.43,.12,-.24}};
 float z=-2.05f+.088f*(x+10)+.24f*(noise(x*.5f,y*.5f)-.5f);
 // Bedding breaks into offset plates. Keep this coordinate in sync with
 // faultCoordinates in the material. Vary spacing and terminate short faults.
 float U=.81f*x+.39f*y,V=.89f*y-.32f*x;
 float k=U+.075f*sin(2.4f*V+.7f*U)+.035f*sin(6.3f*V-1.9f*U);
 float h=V+.16f*U+.09f*sin(3.4f*U+.6f*V);
 float fracture=min({abs(k+1.46f),abs(k+.33f),abs(k-1.61f),abs(k-2.38f),
                     abs(k-4.65f),abs(k-5.94f),abs(k-8.72f)});
 float crossCut=min({abs(h+4.3f),abs(h+2.08f),abs(h-.7f),abs(h-3.96f)});
 float split=sat(1-fracture/.145f)*sat(.75f+.65f*sin(1.22f*V+.8f*U));
 float chips=sat(1-crossCut/.12f)*sat(.45f+.8f*cos(2.1f*U-V));
 float diagonal=V-.53f*U+.09f*sin(2.7f*U+V);
 float shear=min(abs(diagonal+1.32f),abs(diagonal-2.36f));
 float notch=sat(1-shear/.18f)*sat(.81f-.42f*sin(3.2f*U));
 float wear=.44f*split+.28f*chips+.34f*notch+.14f*(noise(3*U,2*V)-.5f);
 wear+=.13f*sat((.33f-noise(5*U,3*V))*4.f);
 float X=x+.19f*(noise(U*1.1f,V*.95f)-.5f),Y=y+.23f*(noise(U*1.3f-7,V*1.2f)-.5f);
 float fault=.17f*sat((k+.33f)*7)+.13f*sat((h+2.08f)*6)-.20f*sat((k-1.61f)*6)-.05f;
 fault+=.21f*sat((diagonal+1.32f)*8)-.19f*sat((h+.93f)*9);
 for(auto r:blocks){
  float u=X-r.x,v=Y-r.y,c=cos(r.angle),s=sin(r.angle);
  float a=(c*u+s*v)/r.a,b=(c*v-s*u)/r.b;
  float d=max({abs(a),abs(b),.72f*abs(a+b),.66f*abs(a-b)});
  // Intersect a tilted slab with bevels of unequal pitch. Recess one
  // corner instead of rounding all four faces with the same parabola.
  float bevel=max({0.f,.75f*(a-.53f),.54f*(-a-.74f),.86f*(b-.48f),.56f*(-b-.66f)});
  float cap=r.top+r.sx*u+r.sy*v-.085f-bevel+fault-wear-.13f*abs(a+.3f*b);
  float wall=r.top+(1-d)*min(r.a,r.b)*3.65f-.49f+.68f*fault-.73f*wear;
  float skirt=r.top-1.21f+(1-d)*min(r.a,r.b)*2.55f-.19f*abs(a+b)-.5f*wear;
  z=max(z,min(cap,max(wall,skirt)));
 }
 // Low, broken slabs at the foot of the exposed faces.
 for(auto r:array<Block,5>{{
   {-1.96f,-.86f,.48f,.34f,-.38f,.36f,-.22f,.11f},
   {-.19f,-.61f,.68f,.44f,.18f,.51f,.27f,-.21f},
   {1.68f,-.42f,.51f,.37f,-.43f,.38f,.18f,-.25f},
   {3.46f,-.31f,.39f,.59f,-.26f,.31f,-.14f,.36f},
   {5.63f,.46f,.72f,.51f,.49f,.42f,-.27f,-.21f}}}){
  float u=X-r.x,v=Y-r.y;
  float a=(cos(r.angle)*u+sin(r.angle)*v)/r.a,b=(cos(r.angle)*v-sin(r.angle)*u)/r.b;
  float d=max({abs(a),abs(b),.71f*abs(a+b),.6f*abs(a-b)});
  z=max(z,r.top+r.sx*u+r.sy*v-1.13f*max(0.f,d-.62f)-.64f*wear);
 }
 return z+.09f*(noise(1.7f*x-3,1.7f*y)-.5f)+.044f*(noise(5*x,5*y)-.5f);
}
struct Cell{float h,x,y;}; // water thickness and depth-integrated momentum
struct Tracer{float foam,air,ax,ay,bx,by,age;};
struct Drop{float x,y,z,u,v,w,size,age; bool sheet=false; float life=0; bool bounced=false;};
// Short-range 3D parcel solver in the dense part of a breaking sheet.
// Equal and opposite impulses, free ballistic motion outside support.
void couple(vector<Drop>& drops,float dt){
 constexpr float radius=.064f;
 unordered_map<int,int> heads;
 vector<int> next(drops.size());
 for(int k=0;k<int(drops.size());++k){
  auto& p=drops[k];
  if(!p.sheet && p.life<=0)continue;
  if(p.age>max(.2f,p.life))continue;
  int key=int(floor(p.x/radius))+1024*int(floor(p.y/radius))+1048576*int(floor(p.z/radius));
  for(int z=-1;z<=1;z++)for(int y=-1;y<=1;y++)for(int x=-1;x<=1;x++){
   auto it=heads.find(key+x+y*1024+z*1048576);
   if(it==heads.end())continue;
   for(int j=it->second;j>=0;j=next[j]){
    auto& b=drops[j];
    float X=p.x-b.x,Y=p.y-b.y,Z=p.z-b.z;
    float r2=X*X+Y*Y+Z*Z;
    if(r2>=radius*radius||r2<1e-10f)continue;
    float r=sqrt(r2),w=1-r/radius;
    float mp=p.size*p.size*p.size,mb=b.size*b.size*b.size;
    float invMass=2/max(1e-9f,mp+mb);
    float push=dt*6*w*(w-.34f)/r;
    auto exchange=[&](float& a,float& b,float d){
     float delta=push*d+dt*2*w*(b-a);
     a+=delta*mb*invMass;b-=delta*mp*invMass;
    };
    exchange(p.u,b.u,X);exchange(p.v,b.v,Y);exchange(p.w,b.w,Z);
   }
  }
  auto entry=heads.emplace(key,-1).first;
  next[k]=entry->second;entry->second=k;
 }
}
// Dissipative impact. Preserve most of the sliding component on a graze.
bool rebound(Drop& p,float sx,float sy){
 float inv=1/sqrt(1+sx*sx+sy*sy);
 float nx=-sx*inv,ny=-sy*inv,nz=inv;
 float normal=-(p.u*nx+p.v*ny+p.w*nz);
 if(normal<.72f||p.bounced)return false;
 float incidence=normal/sqrt(p.u*p.u+p.v*p.v+p.w*p.w);
 float slide=.86f-.33f*incidence, kick=(slide+.23f+.26f*incidence)*normal;
 p.u=slide*p.u+kick*nx;p.v=slide*p.v+kick*ny;p.w=slide*p.w+kick*nz;
 p.bounced=true;
 return true;
}
void pinchOff(Drop p,vector<Drop>& secondary){
 // The central lobe retains most water. Subtract the mass-weighted
 // offsets so breakup conserves centre of mass and linear momentum.
 float angle=atan2(p.v,p.u)+1.5707963f;
 float skew=.095f*sin(39*p.life+2*angle);
 float mass[3]={.205f-skew,.59f,.205f+skew};
 p.life=0;
 for(int k=-1;k<=1;k++){
  Drop child=p;
  child.size*=cbrt(mass[k+1]);
  float lateral=k-2*skew;
  child.x+=lateral*.0247f*p.size*cos(angle);child.y+=lateral*.0247f*p.size*sin(angle);
  child.u+=lateral*.38f*cos(angle);child.v+=lateral*.38f*sin(angle);
  child.w+=.47f*(.41f-k*k);
  secondary.push_back(child);
 }
}
// Split a rising impact lip along the local shoreline. The unresolved
// lateral spread is paid for by reducing vertical speed (mass ~ radius^3).
void fanLip(Drop p,float sx,float sy,float speed,vector<Drop>& out){
 float inv=1/max(.0001f,hypot(sx,sy));
 float tx=-sy*inv,ty=sx*inv;
 float spread=min(.82f*p.w,speed);
 p.w=sqrt(max(0.f,p.w*p.w-.42f*spread*spread));
 for(int k=-1;k<=1;++k){
  auto child=p;
  child.size*=cbrt(k?.21f:.58f);
  child.u+=k*spread*tx;
  child.v+=k*spread*ty;
  if(k)child.life*=.72f;
  out.push_back(child);
 }
}
struct Sea{
 int exchange=0;
#ifdef HEADLAND_FLIP
 vector<ShoreState> shore=vector<ShoreState>(N),nextShore=vector<ShoreState>(N);
 vector<ReturnCell> returns=vector<ReturnCell>(N);
 vector<float> airDepth;
 void integrateAir(const vector<unsigned char>& volume){
  if(airDepth.empty())airDepth.resize(N);
  for(int j=1;j<121;j++)for(int i=1;i<161;i++){
   int sum=0;
   for(int z=1;z<41;z++)sum+=volume[i+162*(j+122*z)];
   airDepth[i+79+W*(j+59)]=1-exp(-sum*(.33f/255));
  }
 }
 // Surface-column mixing length closure. Air, bubble count and sand
 // are bounded visual proxies, not calibrated concentrations.
 void mixShore(){
  constexpr float dt=1.f/30;
  for(int i=W+1;i<N-W-1;i++){
   int x=i%W,y=i/W;
   if(!x||x==W-1)continue;
   float h=q[i].h;
   auto& r=nextShore[i];r={};
   float e=.42f*returns[i].energy+.145f*(returns[i-1].energy+returns[i+1].energy+
      returns[i-W].energy+returns[i+W].energy);
   r.landing=e;
   if(h<.003f)continue;
   float X=clamp(x-u[i]*dt/dx,0.f,W-1.001f),Y=clamp(y-v[i]*dt/dx,0.f,H-1.001f);
   int j=int(X)+int(Y)*W;
   auto advect=[&](float ShoreState::*v){
    return mixf(mixf(shore[j].*v,shore[j+1].*v,X-int(X)),
                mixf(shore[j+W].*v,shore[j+W+1].*v,X-int(X)),Y-int(Y));
   };
   float du=(u[i+1]-u[i-1])/(2*dx),dv=(v[i+W]-v[i-W])/(2*dx);
   float shear=(u[i+W]-u[i-W]+v[i+1]-v[i-1])/(2*dx);
   float strain2=min(225.f,2*(du*du+dv*dv)+shear*shear);
   float length=clamp(.26f*h,.012f,.105f);
   float k=advect(&ShoreState::k);
   float production=.024f*length*length*strain2*sqrt(strain2);
   float mixing=.000614125f/(dx*dx*max(.085f,h));
   r.k=min(2.f,(k+dt*production+.46f*mixing*e)/(1+dt*.72f*sqrt(k)/length));
   r.epsilon=.72f*r.k*sqrt(r.k)/length;
   r.eddy=.13f*length*sqrt(r.k);
   float rough=sat(hypot(bed[i+1]-bed[i-1],bed[i+W]-bed[i-W])/.32f);
   float speed=hypot(u[i],v[i]);
   r.drag=min(2.f,(.015f+.069f*rough)*speed/max(.05f,h));
   float entrain=sat(.34f*e+.014f*r.epsilon+.03f*max(0.f,-du-dv-.75f));
   r.air=sat(advect(&ShoreState::air)*.944f+entrain);
   r.bubbles=sat(advect(&ShoreState::bubbles)*.978f+.064f*r.air);
   if(!airDepth.empty())r.bubbles+=.18f*airDepth[i]*(1-r.bubbles);
   r.sand=sat(advect(&ShoreState::sand)*.967f+.045f*(1-rough)*sat((.32f-bed[i])*4)*
       sat((r.drag*speed+.14f*r.epsilon-.06f)*3)*sat(1.3f-h));
  }
  shore.swap(nextShore);
 }
#endif
 vector<float> inventory=vector<float>(N),increment=vector<float>(N);
 double foamResidual=0;
 // Conservative areal transport of bubble inventory. Keep excess under
 // compression; alpha saturates independently from stored inventory.
 void transportFoam(){
  double before=0;
  for(int i=0;i<N;i++){
   inventory[i]=a[i].foam+max(0.f,inventory[i]-1);
   before+=inventory[i];
  }
  for(int pass=0;pass<3;pass++){
   fill(increment.begin(),increment.end(),0.f);
   for(int y=1;y<H-1;y++)for(int x=1;x<W-1;x++){
    int i=x+y*W;
    if(q[i].h<.004f)continue;
    auto face=[&](int j,float velocity){
     if(q[j].h<.004f)return;
     // Four simultaneous outflows cannot consume more than one cell.
     float f=clamp(velocity/(90*dx),-.245f,.245f);
     float moved=f*(f>0?inventory[i]:inventory[j]);
     increment[i]-=moved;increment[j]+=moved;
    };
    if(x<W-2)face(i+1,.5f*(u[i]+u[i+1]));
    if(y<H-2)face(i+W,.5f*(v[i]+v[i+W]));
   }
   for(int i=0;i<N;i++)inventory[i]+=increment[i];
  }
  double after=0;
  for(float f:inventory){
   if(!isfinite(f)||f<0)throw runtime_error("invalid foam transport");
   after+=f;
  }
  foamResidual=max(foamResidual,abs(after-before)/max(1.,before));
  if(foamResidual>1e-5)throw runtime_error("foam transport budget");
 }
 bool cohesive=false;
 bool fan=!getenv("HEADLAND_FAN") || getenv("HEADLAND_FAN")[0]!='0';
 float* impactPeak=nullptr;
 vector<float> rise=vector<float>(N);
 int reflected=0,split=0;
 vector<Cell> q,dq;
 vector<float> bed,u,v,curl,wet,hit;
 vector<Tracer> a,b;
 vector<Drop> drops,secondary;
 mt19937 rng{391};
 int impacts=0,landed=0;
 double random(){return double(rng())/4294967296.;}
 Sea(bool lake=false):q(N),dq(N),bed(N),u(N),v(N),curl(N),wet(N),hit(N),a(N),b(N){
  for(int i=0;i<N;i++){
   float x=(i%W-W/2)*dx,y=(i/W-H/2)*dx;
   bed[i]=rock(x,y);
   q[i].h=max(0.f,-bed[i]);
   wet[i]=sat(1-2*bed[i]);
   if(!lake && bed[i]<-.3f)a[i].foam=.08f*noise(x,y);
  }
 }
 void face(int i,int j,bool horizontal,float k){
  // Local Lax-Friedrichs flux. Subtract the reconstructed pressure
  // on each side: equal free surfaces then give zero residual.
  float z=max(bed[i],bed[j]);
  float l=max(0.f,q[i].h+(bed[i]-z)),r=max(0.f,q[j].h+(bed[j]-z));
  if(l+r==0)return;
  float s=horizontal?u[i]:v[i],t=horizontal?u[j]:v[j];
  float speed=max(abs(s)+sqrt(g*l),abs(t)+sqrt(g*r));
  float f=.5f*k*(l*s+r*t+speed*(l-r));
  float fx=.5f*k*((s+speed)*l*u[i]+(t-speed)*r*u[j]);
  float fy=.5f*k*((s+speed)*l*v[i]+(t-speed)*r*v[j]);
  float p=.25f*k*g*(l*l-r*r);
  dq[i].h-=f;dq[j].h+=f;
  dq[i].x-=fx;dq[j].x+=fx;dq[i].y-=fy;dq[j].y+=fy;
  if(horizontal){dq[i].x+=p;dq[j].x+=p;}else{dq[i].y+=p;dq[j].y+=p;}
 }
 float advance(float t,float limit,bool drive){
  float speed=1;
  for(int i=0;i<N;i++){
   float h=q[i].h,s=h>.002f?1/h:0;
   u[i]=q[i].x*s;v[i]=q[i].y*s;
   speed=max(speed,max(abs(u[i]),abs(v[i]))+sqrt(g*h));
  }
  float dt=min(limit,.43f*dx/speed);
  fill(dq.begin(),dq.end(),Cell{});
  for(int i=0;i<N;i++){
   if(i%W<W-1)face(i,i+1,true,dt/dx);
   if(i<N-W)face(i,i+W,false,dt/dx);
  }
  for(int i=0;i<N;i++){
   auto &c=q[i]; int x=i%W,y=i/W;
   c.h+=dq[i].h;
   if(!isfinite(c.h)||c.h<-.00001f)throw runtime_error("invalid depth");
   c.h=max(0.f,c.h);
   float drag=1/(1+dt*(.085f+.021f*hypot(u[i],v[i])/max(.018f,c.h)));
   c.x=(c.x+dq[i].x)*drag;c.y=(c.y+dq[i].y)*drag;
   if(drive){
    float rim=sat(max({(x-W+23)/22.f,(17-y)/17.f,(y-H+18)/17.f}));
    float fade=1-min(1.f,dt*5*rim*rim);
    c.h=mixf(max(0.f,-bed[i]),c.h,fade);c.x*=fade;c.y*=fade;
    if(x<30){
     float X=x*dx,Y=(y-H/2)*dx;
     float ph=.53f*X+.15f*Y-1.94f*t+.36f*sin(.91f*Y-.6f*t);
     float z=.53f*cos(ph)+.14f*cos(2*ph)+.19f*cos(.84f*X-.39f*Y-3.21f*t)
             +.09f*sin(1.34f*X+.65f*Y-4.1f*t);
     float w=min(1.f,dt*17*sat((30-x)/17.f));
     c.h=mixf(c.h,max(0.f,z-bed[i]),w);
     c.x=mixf(c.x,c.h*(2.28f*z+.12f),w);
     c.y=mixf(c.y,c.h*.32f*sin(ph+.7f),w);
    }
   }
   if(c.h<.002f)c.x=c.y=0;
   if(x==W-1||x==0)c.x=0;
   if(!y||y==H-1)c.y=0;
  }
  return dt;
 }
 void tracers(int frame);
 void write(ostream& out);
};
Tracer blend(Tracer a,Tracer b,float r){
 return {mixf(a.foam,b.foam,r),mixf(a.air,b.air,r),mixf(a.ax,b.ax,r),
         mixf(a.ay,b.ay,r),mixf(a.bx,b.bx,r),mixf(a.by,b.by,r),mixf(a.age,b.age,r)};
}
void Sea::tracers(int frame){
 constexpr float dt=1.f/30;
 for(int i=0;i<N;i++){
  float inv=q[i].h>.002f?1/q[i].h:0;
  u[i]=q[i].x*inv;v[i]=q[i].y*inv;
 }
#ifdef HEADLAND_FLIP
 if(exchange>=3)mixShore();
#endif
 if(exchange>=2)transportFoam();
 for(int i=W;i<N-W;i++)
  curl[i]=(v[i+1]-v[i-1]-u[i+W]+u[i-W])/(2*dx);
 for(int i=0;i<N;i++){
  int X=i%W,Y=i/W;
  if(!X||!Y||X==W-1||Y==H-1)continue;
  float h=q[i].h,spd=hypot(u[i],v[i]);
  wet[i]=max(sat(h/.012f),wet[i]*(.996f-.004f*sat(bed[i])));
  float gx=abs(curl[i+1])-abs(curl[i-1]),gy=abs(curl[i+W])-abs(curl[i-W]);
  float spin=.19f*dx*clamp(curl[i],-10.f,10.f)/(hypot(gx,gy)+.01f);
  float vx=u[i]+spin*gy,vy=v[i]-spin*gx;
  float x=clamp(X-vx*dt/dx,0.f,W-1.001f),y=clamp(Y-vy*dt/dx,0.f,H-1.001f);
  int j=int(x)+int(y)*W;
  auto s=blend(blend(a[j],a[j+1],x-int(x)),blend(a[j+W],a[j+W+1],x-int(x)),y-int(y));
  float div=(u[i+1]-u[i-1]+v[i+W]-v[i-W])/(2*dx);
  float steep=(u[i]*(bed[i+1]-bed[i-1])+v[i]*(bed[i+W]-bed[i-W]))/(2*dx);
  float impact=sat((-div-1.5f)*.16f+.22f*max(0.f,steep))*sat((spd-.29f)*.95f)*sat(h*17);
  float turbulence=sat(.1f*abs(curl[i])+.09f*max(0.f,-div))*sat(spd)*sat(h*12);
  if(cohesive && fan && rise[i]>.4f){
   // A fast climbing sheet can have almost no remaining horizontal speed.
   float slope=hypot(bed[i+1]-bed[i-1],bed[i+W]-bed[i-W])/(2*dx);
   float runup=sat((rise[i]-.4f)*.53f)*sat(slope-.4f)*sat(h*13)*sat((.92f-h)*2);
   impact=max(impact,runup);
  }
#ifdef HEADLAND_FLIP
  if(exchange>=3){
   auto& r=shore[i];
   impact=max(impact,sat(.64f*r.landing)*sat(h*20));
   s.air=sat(s.air+.025f*r.air+.045f*r.bubbles);
  }
#endif
  hit[i]=impact;
  float source=impact*.38f+.082f*turbulence;
  // Intermittent entrainment in short converging waves offshore.
  float crest=sat((q[i].h+bed[i]-.12f)*3)*sat((-div-.11f)*1.7f);
  source+=.036f*crest*sat((h-.45f)*2);
  s.air=sat(.956f*s.air+source);
  float supply=.027f*s.air+source*.58f;
  float shear=(u[i+W]-u[i-W]+v[i+1]-v[i-1])/(2*dx);
  float strain=sat((abs(shear)+abs(div)-2)*.12f);
  float decay=.42f+.44f*sat(s.age*.55f)+.72f*strain+.32f*clamp(div,-1.f,3.f);
  if(exchange>=2){
   // Area change is already in the flux divergence. Shear opens seams
   // but should not instantly destroy bubbles on either side.
   decay=.38f+.44f*sat(s.age*.55f)+.34f*strain;
   // In quiet patches the older bubbles drain first. Preserve fresh arrivals.
   if(exchange>=3)decay+=.22f*sat((s.age-.24f)*1.7f)*(1-sat(impact*2+source*4))
      *sat((inventory[i]-.08f)*2.6f); // Let sparse streaks fade more slowly.
   s.foam=inventory[i];
  }
  float old=s.foam*exp(-dt*decay);
  s.age=min(6.f,(s.age+dt)*old/(old+supply+1e-6f));
  if(exchange>=2)inventory[i]=h<.004f?0.f:min(2.5f,old+supply);
  s.foam=sat(old+supply);
  if(h<.004f)s.air=s.foam=s.age=0;
  // Back-traced displacements. Alternate resets when the other phase dominates.
  s.ax+=vx*dt;s.ay+=vy*dt;s.bx+=vx*dt;s.by+=vy*dt;
  if(frame%24==0||h<.004f)s.ax=s.ay=0;
  if((frame+12)%24==0||h<.004f)s.bx=s.by=0;
  b[i]=s;
  if(impact>.13f&&random()<impact*(cohesive?.18f:.84f)){
   ++impacts;
   // Three adjacent parcels start as a short sheet across the flow.
   float inv=1/max(.1f,spd),jet=1.1f+impact*3.8f;
   if(cohesive){
    // A broad lip leaves the crest before thinning and pinching off.
    float r=float(random());
    Drop p={(X-W/2)*dx,(Y-H/2)*dx,bed[i]+h,
      .56f*vx,.56f*vy,jet*(.55f+.29f*r),1.08f+impact*(.60f+2.1f*r*r),0};
    p.life=.105f+.18f*r;
    float sx=(bed[i+1]-bed[i-1])/(2*dx),sy=(bed[i+W]-bed[i-W])/(2*dx);
    // Evaluate the incoming velocity before lifting the detached water.
    Drop incoming=p;incoming.w=0;
    if(h<.35f && rebound(incoming,sx,sy)){
     p.u=incoming.u;p.v=incoming.v;p.w+=incoming.w*.6f;
     ++reflected;
    }
    float slope=hypot(sx,sy);
    float shore=sat((slope-.38f)*1.6f)*sat((.95f-h)*2.f);
    if(fan && shore>.1f && rise[i]>.12f){
     // Couple the rendered lip to the vertical MAC velocity, not just
     // the horizontal convergence tracer. This spray has no FLIP mass.
     p.w=min(5.8f,p.w+shore*min(2.2f,1.12f*rise[i]));
     fanLip(p,sx,sy,shore*(1.1f+.52f*spd+.6f*rise[i]),drops);
    }else drops.push_back(p);
   }else for(int n=-1;n<=1;n++){
    float across=.028f*n;
    drops.push_back({(X-W/2)*dx-across*v[i]*inv,(Y-H/2)*dx+across*u[i]*inv,bed[i]+h,
       .38f*vx-.24f*n*v[i]*inv,.38f*vy+.24f*n*u[i]*inv,jet*(.79f-.05f*n*n),.88f,0,true});
   }
   for(int n=0;n<(cohesive?1:2);n++){
    float angle=6.283185f*random(),r=random(),launch=1.1f+impact*3.8f;
    float spread=launch*(.12f+.45f*r);
    float z=bed[i]+h;
    drops.push_back({(X-W/2+float(random())-.5f)*dx,(Y-H/2+float(random())-.5f)*dx,z,
       .38f*vx+spread*cos(angle),.38f*vy+spread*sin(angle),
       launch*(.28f+.85f*float(random())),.32f+.76f*r*r,0});
   }
  }
 }
 a.swap(b);
 secondary.clear();
 couple(drops,dt);
 size_t active=0;
 for(auto p:drops){
  p.age+=dt;p.x+=dt*p.u;p.y+=dt*p.v;p.z+=dt*(p.w-.5f*g*dt);p.w-=dt*g;
  p.u+=dt*(.65f-p.u)*.6f/p.size;p.v*=1-.32f*dt/p.size;
  int x=round(p.x/dx)+W/2,y=round(p.y/dx)+H/2;
  if(x<0||x>=W||y<0||y>=H||p.age>2)continue;
  int i=x+W*y;
  if(p.z<=bed[i]+q[i].h){
   wet[i]=1;
   // Returning spray can strike dry rock faster than the projected fluid.
   if(impactPeak && q[i].h<.06f && x>80&&x<240&&y>60&&y<180){
    float sx=(bed[i+1]-bed[i-1])/(2*dx),sy=(bed[i+W]-bed[i-W])/(2*dx);
    float vn=max(0.f,p.u*sx+p.v*sy-p.w);
    impactPeak[i]=max(impactPeak[i],vn*vn/(1+sx*sx+sy*sy)*min(1.f,p.size*p.size));
   }
   if(cohesive && q[i].h<.025f && x>0 && x<W-1 && y>0 && y<H-1 &&
      rebound(p,(bed[i+1]-bed[i-1])/(2*dx),(bed[i+W]-bed[i-W])/(2*dx))){
    p.z=bed[i]+q[i].h+.018f;
    drops[active++]=p;++reflected;continue;
   }
   if(q[i].h>.002f){
    float power=sat(-p.w*.31f)*min(1.1f,p.size);
    a[i].air=sat(a[i].air+.015f+.075f*power);
    a[i].foam=sat(a[i].foam+.035f*power);++landed;
    if(power>.54f&&p.size>.55f&&random()<.44f){
     secondary.push_back({p.x,p.y,bed[i]+q[i].h+.014f,.24f*p.u,.24f*p.v,
                          .58f+.77f*power,.37f,0});
    }
   }
  }else if(p.life>0 && p.age>=p.life){
   pinchOff(p,secondary);
   ++split;
  }else drops[active++]=p;
 }
 drops.resize(active);
 drops.insert(drops.end(),secondary.begin(),secondary.end());
}
void Sea::write(ostream& out){
 vector<array<float,12>> field(N);
 for(int i=0;i<N;i++){
  auto s=a[i];
  field[i]={bed[i],bed[i]+q[i].h,u[i],v[i],s.foam,s.air,wet[i],hit[i],s.ax,s.ay,s.bx,s.by};
 }
 out.write(reinterpret_cast<char*>(field.data()),N*48);
 // Store nearest spray height and integrated droplet opacity. The shader
 // tests this against the camera ray hit, including foreground cliffs.
 vector<uint32_t> mask(1280*720);
 for(auto p:drops){
  float x=640+p.x*1280/21.6f,y=360+(p.y-.89f*p.z)*720/16.26f;
  if(cohesive){
   // Project the connected lip into the ordinary shader's existing mask.
   float t=p.life>0?sat(p.age/p.life):0;
   float phase=t>0?.46f+1.54f*t*t:0;
   float width=t>0?1.27f+1.18f*(1-t):1;
   float scale=.014f*p.size/cbrt(1+1.5f*phase-.125f*phase*phase*phase);
   float angle=atan2(p.v,p.u)+1.5707963f,c=cos(angle),s=sin(angle);
   float rx=scale*width,ry=scale*(t>0?.72f:1);
   float vx=p.u/120,vy=(p.v-.89f*p.w)/120;
   float radius=rx*(1+phase)+scale;
   int bx=int(2+60*(radius+abs(vx))),by=int(2+45*(radius+abs(vy)));
   for(int j=max(0,int(y)-by);j<=min(719,int(y)+by);j++)
    for(int i=max(0,int(x)-bx);i<=min(1279,int(x)+bx);i++){
     float coverage=0;
     for(float shutter:{-.75f,-.25f,.25f,.75f}){
      float a=(i+.5f-x)*21.6f/1280-vx*shutter,b=(j+.5f-y)*16.26f/720-vy*shutter;
      float u=(c*a+s*b)/rx,v=(c*b-s*a)/ry;
      if(phase>0)u-=clamp(round(u/phase),-1.f,1.f)*phase;
      float r=sqrt(u*u+v*v);
      coverage+=.25f*sat(.5f+(1-r)*ry*50)*(.28f+.37f*sat(r));
     }
     if(coverage<=0)continue;
     auto& m=mask[i+j*1280];
     uint32_t z=uint32_t(clamp((p.z+4)*4096,0.f,65535.f));
     m=(max(z,m>>16)<<16)|uint32_t(65535-(65535-(m&65535))*(1-coverage));
    }
   continue;
  }
  float film=p.sheet?sat(1-p.age/.18f):0;
  float len=min(2.f,.22f*abs(p.w)),alpha=sat(.16f+.45f*p.size-.32f*p.age);
  for(int j=int(y)-3;j<=int(y)+3;j++)for(int i=int(x)-2;i<=int(x)+2;i++){
   if(i<0||i>=1280||j<0||j>=720)continue;
   float coverage=alpha*sat(p.size+.38f+.94f*film-hypot(i+.5f-x,(j+.5f-y)/(1+len)));
   if(coverage<=0)continue;
   auto& m=mask[i+j*1280];
   uint32_t z=uint32_t(clamp((p.z+4)*4096,0.f,65535.f));
   m=(max(z,m>>16)<<16)|uint32_t(65535-(65535-(m&65535))*(1-coverage));
  }
 }
 out.write(reinterpret_cast<char*>(mask.data()),mask.size()*4);
}
void check(){
#ifdef HEADLAND_FLIP
 Sea test(true);
 if(const char* mode=std::getenv("HEADLAND_LOCAL_FLIP");mode&&mode[0]=='1')HeadlandFlip::testLanding();
 {
  Sea foam(true);
  int c=W*H/2+W/2;
  for(auto& cell:foam.a)cell.foam=0;
  for(int j=c-1;j<=c+1;j++)foam.q[j].h=.1f;
  foam.u[c-1]=1;foam.u[c+1]=-1;
  foam.a[c-1].foam=foam.a[c+1].foam=.7f;
  foam.transportFoam();
  if(!(foam.inventory[c]>.1f))throw runtime_error("missing foam convergence");
 }
 HeadlandFlip fluid(test.bed.data());
 vector<FlipSurface> field(N);
 fluid.step(0,field.data(),true);
 for(auto s:field)if(!isfinite(s.z)||!isfinite(s.u)||!isfinite(s.v))throw runtime_error("invalid surface");
#endif
 vector<Drop> pair={{0,0,0,0,0,0,1,0,true},{0,0,.02f,0,0,0,1,0,true}};
 couple(pair,1.f/30);
 if(!(pair[0].w<0&&pair[0].w==-pair[1].w))throw runtime_error("sheet impulse");
 pair[0].age=.3f;pair[0].w=pair[1].w=0;
 couple(pair,1.f/30);
 if(pair[0].w!=0)throw runtime_error("sheet breakup");
 pair={{0,0,0,0,0,.2f,2,0,false,.15f},{0,0,.02f,0,0,-.4f,1,0,false,.15f}};
 couple(pair,1.f/30);
 if(pair[0].w>=.2f||abs(8*pair[0].w+pair[1].w-1.2f)>1e-6f)
  throw runtime_error("unequal lip momentum");
 Drop parent={-.25f,.5f,.3f,1.2f,-.4f,3.2f,2.1f,.2f,false,.2f};
 vector<Drop> children;
 pinchOff(parent,children);
 float total=0,mx=0,my=0,mu=0,mv=0,mw=0;
 for(auto child:children){
  float r=child.size/parent.size,m=r*r*r;
  total+=m;mx+=m*child.x;my+=m*child.y;
  mu+=m*child.u;mv+=m*child.v;mw+=m*child.w;
 }
 if(children.size()!=3||abs(total-1)+abs(mx-parent.x)+abs(my-parent.y)+
    abs(mu-parent.u)+abs(mv-parent.v)+abs(mw-parent.w)>1e-5f)
  throw runtime_error("breakup mass, centre or momentum");
 children.clear();
 fanLip(parent,2,-3,1.7f,children);
 float energy=0;
 total=mu=mv=0;
 for(auto c:children){
  float r=c.size/parent.size,m=r*r*r;
  total+=m;mu+=m*c.u;mv+=m*c.v;energy+=m*(c.u*c.u+c.v*c.v+c.w*c.w);
 }
 if(children.size()!=3||abs(total-1)+abs(mu-parent.u)+abs(mv-parent.v)+
    abs(energy-parent.u*parent.u-parent.v*parent.v-parent.w*parent.w)>2e-5f)
  throw runtime_error("fan mass, horizontal momentum or kinetic energy");
 Drop wall={0,0,0,3,1,0,1,0};
 if(!rebound(wall,5,0)||wall.u>=0||wall.v<=0||rebound(wall,5,0))throw runtime_error("wall reflection");
 Drop graze={0,0,0,4,0,-1,1,0};
 if(!rebound(graze,0,0)||graze.u<3||graze.w<=0)throw runtime_error("grazing reflection");
 Sea sea(true);
 for(int i=0;i<100;i++)sea.advance(0,.004f,false);
 for(int i=0;i<N;i++)if(abs(sea.q[i].h-max(0.f,-sea.bed[i]))>1e-5f)
  throw runtime_error("lake at rest");
 auto volume=[&](){double s=0;for(auto c:sea.q)s+=c.h;return s*dx*dx;};
 sea.q[W*120+48].h+=.65f;
 double initial=volume();
 for(int i=0;i<300;i++)sea.advance(0,.004f,false);
 double error=volume()-initial;
 cout<<"closed volume drift m3 "<<error<<'\n';
 if(abs(error)>1e-4)throw runtime_error("closed volume");
}
}
int main(int argc,char**argv) try {
 if(argc==2&&string(argv[1])=="--test"){check();return 0;}
#ifdef HEADLAND_FLIP
 if(argc<2||argc>9||(argc==9&&string(argv[8])!="--cohesive"))return 2;
 float gain=argc>=4?stof(argv[3]):1.2f;
 int tide=argc>=5?stoi(argv[4]):1;
 if(tide<0||tide>2)return 2;
 if(!(gain>0&&gain<=3))return 2;
 vector<FlipProbe> probes;
 ofstream logFile;
 vector<float> pressure;
 ofstream audio;
 vector<unsigned char> voxels;
 ofstream volume,patch;
 const char* local=getenv("HEADLAND_LOCAL_FLIP");
 if(argc>=8 && local && local[0]=='1'){
  patch.open(string(argv[7])+".local",ios::binary);
  if(!patch)return 1;
 }
 if(argc>=8){
  if(string(argv[7])==argv[1]||string(argv[7])==argv[5]||string(argv[7])==argv[6])return 2;
  volume.open(argv[7],ios::binary);
  if(!volume)return 1;
  voxels.resize(162*122*42);
 }
 if(argc>=7&&string(argv[6])!="-"){
  if(string(argv[6])==argv[1]||string(argv[6])==argv[5])return 2;
  pressure.resize(3*162*122);
  audio.open(argv[6],ios::binary);
  if(!audio)return 1;
 }
 if(argc>=6&&string(argv[5])!="-"){
  if(string(argv[1])==argv[5])return 2;
  probes.resize(162*122);
  logFile.open(argv[5],ios::binary);
  if(!logFile)return 1;
 }
#else
 if(argc<2||argc>3)return 2;
#endif
 int frames=argc>=3?stoi(argv[2]):240;
 ofstream out(argv[1],ios::binary);
 if(!out||frames<1)return 1;
 Sea sea;
#ifndef HEADLAND_FLIP
 sea.cohesive=true;
#endif
#ifdef HEADLAND_FLIP
 sea.cohesive=argc==9;
 vector<float> shelf;
 if(const char* flag=getenv("HEADLAND_CONTACT");flag&&flag[0]=='1'){
  if(!local || local[0]!='1')throw runtime_error("fine contact requires local FLIP");
  sea.exchange=getenv("HEADLAND_EXCHANGE")?atoi(getenv("HEADLAND_EXCHANGE")):3;
  coast::Mesh terrain;
  for(int k=0;k<N;k++)terrain.fields[k*12]=sea.bed[k];
  vector<unsigned char> maps(512*512*8);
  ifstream material("assets/headland/rock_face_03.rgba2",ios::binary);
  if(!material.read((char*)maps.data(),maps.size()))throw runtime_error("cliff maps");
  terrain.carved(maps);
  shelf.swap(terrain.relief);
 }
 ofstream aerosol;
 vector<float> energy;
 if(!shelf.empty()&&volume.is_open()){
  aerosol.open(string(argv[7])+".impact",ios::binary);
  if(!aerosol)throw runtime_error("impact output");
  energy.resize(N);
 }
 unique_ptr<coast::Runoff> live;
 ofstream shoreFile,ledger,streamFile;
 ReturnStats stats{};
 bool feedback=!getenv("HEADLAND_PASSIVE");
 if(!shelf.empty()&&volume.is_open()&&sea.exchange>=3){
  live=make_unique<coast::Runoff>(string(argv[7])+".coat");
  live->m.relief=shelf;
  shoreFile.open(string(argv[7])+".shore",ios::binary);
  streamFile.open(string(argv[7])+".flight",ios::binary);
  ledger.open(string(argv[7])+".ledger");
  if(!ledger||!shoreFile)throw runtime_error("shore output");
 }
 HeadlandFlip fluid(sea.bed.data(),gain,tide,shelf.empty()?nullptr:shelf.data());
 if(live)fluid.saveRock((string(argv[7])+".sdf").c_str());
 ofstream spinProbe,airFile,surfaceFile,weightsFile;
 vector<unsigned char> refined;
 vector<short> xyz;
 if(const char* file=getenv("HEADLAND_VELOCITY");file&&*file){
  if(ifstream(file))throw runtime_error("velocity probe exists");
  spinProbe.open(file,ios::binary);
  if(!spinProbe)throw runtime_error("velocity probe output");
  xyz.resize(162*122*42*3);
 }
 vector<FlipSurface> field(N);
#endif
 const char* pause=getenv("HEADLAND_FLIP_PAUSE_MS");
 int pauseMs=pause?clamp(atoi(pause),0,1000):0;
 for(int f=-150;f<frames;f++){
  if(pauseMs)std::this_thread::sleep_for(std::chrono::milliseconds(pauseMs));
#ifdef HEADLAND_FLIP
  fluid.step((f-1)/30.f,field.data(),false,f<0||probes.empty()?nullptr:probes.data(),
             f<0||pressure.empty()?nullptr:pressure.data(),f<0||energy.empty()?nullptr:energy.data());
  if(f>=0&&!xyz.empty()&&f%3==0){
   fluid.velocity(xyz.data());
   if(!spinProbe.write((char*)xyz.data(),xyz.size()*sizeof(short)))throw runtime_error("velocity probe write");
  }
  if(live&&f>=0){
   stats=fluid.exchange(nullptr,sea.returns.data(),nullptr);
   if(fluid.bubbles(voxels.data())){
    sea.integrateAir(voxels);
    if(!airFile.is_open())airFile.open(string(argv[7])+".bubbles",ios::binary);
    if(!airFile.write((char*)voxels.data(),voxels.size()))throw runtime_error("bubble volume write");
   }
  }
  sea.impactPeak=f>=0&&!energy.empty()?energy.data():nullptr;
  if(f>=0&&!pressure.empty()){
   audio.write(reinterpret_cast<const char*>(pressure.data()),pressure.size()*sizeof(float));
   if(!audio)return 1;
  }
  if(f>=0&&!probes.empty()){
   logFile.write(reinterpret_cast<const char*>(probes.data()),probes.size()*sizeof(FlipProbe));
   if(!logFile)return 1;
  }
  for(int i=0;i<N;i++){
   auto s=field[i];
   float h=max(s.film>.002f?s.film:0.f,s.z-sea.bed[i]);
   sea.q[i]={h,h*s.u,h*s.v};
   sea.rise[i]=s.vertical;
   if(h>.015f)sea.a[i].air=sat(sea.a[i].air+.08f*sat((-s.vertical-1.2f)*.6f));
  }
#else
  float t=(f-1)/30.f,end=f/30.f;
  while(t<end)t+=sea.advance(t,end-t,true);
#endif
  sea.tracers(f);
#ifdef HEADLAND_FLIP
  if(f>=0&&!energy.empty()){
   aerosol.write(reinterpret_cast<char*>(energy.data()),N*sizeof(float));
   if(!aerosol)throw runtime_error("impact write");
  }
#endif
  if(f<0)continue;
  sea.write(out);
#ifdef HEADLAND_FLIP
  if(!voxels.empty()){
   if(patch.is_open()){
    fluid.density(voxels.data(),true);
    if(live){
     auto& film=*live;
     for(int i=0;i<N;i++){
      auto g=&film.m.fields[i*12];
      g[0]=sea.bed[i];g[1]=g[0]+sea.q[i].h;g[2]=sea.u[i];g[3]=sea.v[i];
      g[4]=sea.a[i].foam;g[5]=sea.a[i].air;
      film.water[4*i+1]=min(.024f,sea.q[i].h)*sat(hypot(sea.u[i],sea.v[i]));
     }
     copy(voxels.begin(),voxels.end(),film.tile.begin());
     film.advance(f,true);
     if(f+1<frames)stats=fluid.exchange(feedback?film.released.data():nullptr,nullptr,sea.shore.data());
     if(const char* mode=getenv("HEADLAND_3D");mode&&atoi(mode)==7){
      refined.resize(8*voxels.size());
      if(!fluid.fineSurface(refined.data()))throw runtime_error("missing fine surface");
      if(!surfaceFile.is_open())surfaceFile.open(string(argv[7])+".surface",ios::binary);
      if(!surfaceFile.write((char*)refined.data(),refined.size()))throw runtime_error("surface write");
     }
     vector<FlightSample> samples(stats.flying);
     fluid.snapshot(samples.data(),stats.flying);
     if(const char* mode=getenv("HEADLAND_3D");mode&&atoi(mode)>=6){
      if(!weightsFile.is_open())weightsFile.open(string(argv[7])+".weights",ios::binary);
      vector<unsigned char> weights(stats.flying);
      fluid.flightWeights(weights.data(),stats.flying);
      if(stats.flying)weightsFile.write((char*)weights.data(),weights.size());
      if(!weightsFile)throw runtime_error("flight weight write");
     }
     streamFile.write((char*)&stats.flying,4);
     if(stats.flying)streamFile.write((char*)samples.data(),sizeof(FlightSample)*stats.flying);
     if(!streamFile)throw runtime_error("flight write");
     shoreFile.write((char*)sea.shore.data(),N*sizeof(ShoreState));
     ledger<<f<<' '<<stats.launched<<' '<<stats.landed<<' '<<stats.rock<<' '<<stats.expired<<' '<<stats.flying<<' '<<stats.entrySpeed<<endl;
     if(!shoreFile||!ledger)throw runtime_error("shore write");
    }
    patch.write(reinterpret_cast<const char*>(voxels.data()),voxels.size());
    if(!patch)return 1;
   }
   fluid.density(voxels.data());
   volume.write(reinterpret_cast<const char*>(voxels.data()),voxels.size());
   uint32_t count=uint32_t(sea.drops.size())|(sea.cohesive?0x80000000u:0u);
   volume.write(reinterpret_cast<const char*>(&count),4);
   for(auto& p:sea.drops){
    float sphere[]={p.x,p.y,p.z,p.size};
    volume.write(reinterpret_cast<const char*>(sphere),sizeof(sphere));
    if(sea.cohesive){
     float shape[]={atan2(p.v,p.u)+1.5707963f,p.life>0?p.age/p.life:0.f,p.u,p.v,p.w};
     volume.write(reinterpret_cast<const char*>(shape),sizeof(shape));
    }
   }
   if(!volume)return 1;
  }
#endif
  if(!out)return 1;
  if(f%15==0)cout<<f<<" droplets "<<sea.drops.size()<<" hits "<<sea.impacts<<" returned "<<sea.landed<<" reflected "<<sea.reflected<<" split "<<sea.split<<endl;
 }
 out.close();
#ifdef HEADLAND_FLIP
 if(!probes.empty()){logFile.close();if(!logFile)return 1;}
 if(live)live->finish(frames);
 if(sea.exchange>=2)cout<<"foam transport max relative residual "<<sea.foamResidual<<endl;
 if(!pressure.empty()){audio.close();if(!audio)return 1;}
 if(!voxels.empty()){volume.close();if(!volume)return 1;}
#endif
 return out?0:1;
}catch(const exception& e){
 cerr<<"headland: "<<e.what()<<endl;
 return 1;
}
