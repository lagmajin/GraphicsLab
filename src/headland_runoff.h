#pragma once
#include <string>
#include "headland_mesh.h"
#include "headland_film.h"
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <cstdint>
namespace coast {
// The same thin layer is used by the cache converter and the live FLIP loop.
// It estimates discharge. Only the parcel ledger owns liquid mass.
struct Runoff {
 std::ofstream out,discharge,micro,foamFile;
 explicit Runoff(const std::string& file){
  for(auto suffix:{"",".flux",".spritz",".foam"})
   if(std::ifstream(file+suffix))throw std::runtime_error("runoff output exists");
  out.open(file,std::ios::binary);
  discharge.open(file+".flux",std::ios::binary);
  micro.open(file+".spritz",std::ios::binary);
  foamFile.open(file+".foam",std::ios::binary);
  if(!out||!micro||!discharge||!foamFile)throw std::runtime_error("runoff output");
 }
 std::vector<LipTransit> transit=std::vector<LipTransit>(320*240);
 double rimInput=0,rimOutput=0;
 std::vector<float> released=std::vector<float>(320*240);
 static constexpr int W=Mesh::S,H=(Mesh::T-Mesh::B)*4+1,M=W*H;
 static constexpr float dx=filmDx;
 std::vector<float> film=std::vector<float>(M);
 std::vector<float> old=std::vector<float>(M);
 std::vector<float> u=std::vector<float>(M);
 std::vector<float> v=std::vector<float>(M);
 std::vector<float> change=std::vector<float>(M);
 std::vector<float> feed=std::vector<float>(M);
 std::vector<float> vx=std::vector<float>(M);
 std::vector<float> vy=std::vector<float>(M);
 std::vector<float> water=std::vector<float>(320*240*4);
 std::vector<uint16_t> packed=std::vector<uint16_t>(M);
 std::vector<uint16_t> aeration=std::vector<uint16_t>(M);
 std::vector<float> foam=std::vector<float>(M);
 std::vector<float> deltaFoam=std::vector<float>(M);
 // Subcell storage on sheltered shelves. Only mobile water crosses faces.
 std::vector<float> shelterMap=std::vector<float>(M);
 std::vector<float> pool=std::vector<float>(M),trapped=std::vector<float>(M);
 double captured=0,drained=0,residence=0;
 double maxError=0,maxFoamError=0,source=0,sink=0,volume=0;
 int clipped=0,totalBorn=0;
 MicroDrop cloud[microLimit]={};
 std::vector<float> tension=std::vector<float>(M);
 std::vector<float> wetMemory=std::vector<float>(M);
 std::vector<float> flowX=std::vector<float>(M);
 std::vector<float> flowY=std::vector<float>(M);
 std::vector<int> last=std::vector<int>(M,-20);
 std::vector<unsigned char> tile=std::vector<unsigned char>(N);
 Mesh m;
 float peak=0;
 void advance(int f,bool hasTile){
  auto& z=m.relief;
  double start=0,foamStart=0;
  for(int j=1;j<H-1;j++)for(int i=1;i<W-1;i++){
   int k=i+j*W,a=Mesh::L+i/4+320*(Mesh::B+j/4);
   float x=(i%4)*.25f,y=(j%4)*.25f;
   auto sample=[&](const float* g,int stride){
    auto s=g+stride*a;
    return (1-y)*((1-x)*s[0]+x*s[stride])+y*((1-x)*s[320*stride]+x*s[321*stride]);
   };
   float depth=std::max(0.f,sample(m.fields.data()+1,12)-sample(m.fields.data(),12));
   float contact=1;
   if(hasTile){
    float q=std::clamp(14.5f+z[k]/dx*.25f,1.f,float(Z-2));
    int b=i/4+1+X*(j/4+1)+int(q)*P;
    auto planeAt=[&](int t){return (1-y)*((1-x)*tile[t]+x*tile[t+1])+y*((1-x)*tile[t+X]+x*tile[t+X+1]);};
    float rho=planeAt(b)+(q-int(q))*(planeAt(b+P)-planeAt(b));
    contact=std::clamp((rho-16)/156,0.f,1.f);
    depth*=contact;
   }
   float supply=sample(water.data()+1,4);
   float active=std::clamp((z[k]+.16f)*4.f,0.f,1.f);
   float release=std::min(.01f,.16f*std::max(0.f,old[k]-depth));
   // A wet stain cannot continuously supply liquid to a disconnected pool.
   float prior=film[k];
   float h=prior*.987f+release+.095f*std::min(.024f,supply)*contact;
   // Replenish submerged cells and leave residual water after exposure.
   float sub=std::clamp((depth-.014f)*7.f,0.f,1.f);
   h+=sub*(.012f+.017f*contact-h);
   // Keep ponded water above the old per-frame 52 mm clamp.
   film[k]=active*std::max(0.f,h);
   source+=std::max(0.f,film[k]-prior);
   sink+=std::max(0.f,prior-film[k]);
   float added=std::max(0.f,film[k]-prior);
   float bubbles=std::clamp(sample(m.fields.data()+4,12)+.45f*sample(m.fields.data()+5,12),0.f,1.f);
   float fresh=std::max(added,sub*film[k]);
   float keep=prior>0?std::min(1.f,(film[k]-fresh)/prior):0;
   foam[k]=foam[k]*keep*.937f+fresh*bubbles;
   start+=film[k]+pool[k];foamStart+=foam[k]+trapped[k];
   if(z[k]>.04f){
    if(f==0){
     float rim=.25f*(z[k-1]+z[k+1]+z[k-W]+z[k+W])-z[k];
     float slope=std::hypot(z[k-1]-z[k+1],z[k-W]-z[k+W]);
     shelterMap[k]=std::clamp((.056f-slope)*18.f+rim*27.f,0.f,1.f);
    }
    auto [take,leak]=exchangePocket(shelterMap[k],sub,contact,film[k],foam[k],pool[k],trapped[k]);
    captured+=take;drained+=leak;residence+=pool[k];
   }
   // Carry incident momentum into newly supplied water. The stream
   // can cross the slope and reverse while the bulk flow withdraws.
   feed[k]=contact*std::clamp(sub*.48f+release/(.009f+film[k]),0.f,.64f);
   vx[k]=sample(m.fields.data()+2,12);
   vy[k]=sample(m.fields.data()+3,12);
   old[k]=depth;
  }
  for(int it=0;it<6;it++){
   for(int i=W+1;i<M-W-1;i++){
    tension[i]=0;
    wetMemory[i]=std::max(wetMemory[i]*.996f,std::min(1.f,film[i]*600));
    if(film[i]<.00005f)continue;
    float h=z[i]+film[i];
    auto at=[&](int n){return film[n]>.00005f?z[n]+film[n]:h;};
    tension[i]=tensionHead(h,at(i-1),at(i+1),at(i-W),at(i+W));
   }
   std::fill(deltaFoam.begin(),deltaFoam.end(),0.f);
   std::fill(change.begin(),change.end(),0.f);
   for(int y=1;y<H-1;y++)for(int x=1;x<W-1;x++){
    int k=x+y*W;
    auto flux=[&](int n,float& speed){
     auto& velocity=n==k+1?vx:vy;
     float amount=coast::filmTransfer(z[k],z[n],film[k],film[n],speed,
        it==0?feed[k]:0,it==0?feed[n]:0,velocity[k],velocity[n],
        tension[k]-tension[n],wetMemory[k],wetMemory[n],true);
     if(it==5)(n==k+1?flowX:flowY)[k]=amount;
     float air=foamTransfer(amount,film[k],film[n],foam[k],foam[n]);
     deltaFoam[k]-=air;deltaFoam[n]+=air;
     change[k]-=amount;change[n]+=amount;
    };
    if(x<W-2)flux(k+1,u[k]);
    if(y<H-2)flux(k+W,v[k]);
   }
   for(int i=0;i<M;i++){film[i]+=change[i];foam[i]+=deltaFoam[i];}
  }
  // Cosmetic micro-splash, independent of the rock impact cache.
  int live=0;
  for(auto p:cloud)if(p.r>0){
   p.x+=p.u/30;p.y+=p.v/30;p.z+=(p.w-9.81f/60)/30;p.w-=9.81f/30;
   int x=int(std::round(p.x/dx))+W/2,y=int(std::round(p.y/dx))+H/2;
   if(x<1||x>=W-1||y<1||y>=H-1)continue;
   int k=x+y*W;
   if(p.z>z[k]+film[k] && p.w>-1.4f)cloud[live++]=p;
  }
  int born=0;
  for(int k=2*W;k<M-2*W&&born<6&&live<microLimit;k++){
   if(k%W<2||k%W>=W-2||film[k]<.003f||z[k]<.08f||f-last[k]<6)continue;
   float collX=meetingFlux(flowX[k-1],flowX[k]);
   float collY=meetingFlux(flowY[k-W],flowY[k]);
   float q=std::max(collX,collY);
   if(q<.00016f)continue;
   unsigned h=unsigned(k)*2654435761u+unsigned(f)*2246822519u;
   h^=h>>16;h*=0x85ebca6bu;h^=h>>13;
   if((h&65535)>65535*std::min(.035f,1.8f*q))continue;
   float t=((h>>16)&255)/255.f,angle=(h>>24)*.02454369f;
   float lift=.54f+.29f*t+std::min(.19f,125*q);
   float radius=.0035f+.003f*t;
   cloud[live++]={(k%W-W/2)*dx,(k/W-H/2)*dx,z[k]+film[k]+radius,radius,
                  .23f*std::cos(angle)+.21f*(u[k]+u[k-1]),
                  .23f*std::sin(angle)+.21f*(v[k]+v[k-W]),lift};
   for(int j=-1;j<=1;j++)for(int i=-1;i<=1;i++)last[k+i+j*W]=f;
   born++;totalBorn++;
  }
  std::fill(cloud+live,cloud+microLimit,MicroDrop{});
  if(!micro.write((char*)cloud,sizeof(cloud)))throw std::runtime_error("micro write");
  double end=0,foamEnd=0;
  for(int i=0;i<M;i++){
   if(!(foam[i]>=-1e-6f&&foam[i]<=film[i]+1e-6f))throw std::runtime_error("invalid foam");
   end+=film[i]+pool[i];foamEnd+=foam[i]+trapped[i];
   float visible=film[i]+pool[i];
   aeration[i]=uint8_t(255*std::clamp((foam[i]+trapped[i])/std::max(.001f,visible),0.f,1.f)+.5f);
   // Low byte: foam. Upper byte: 0.5 mm overflow above legacy depth range.
   float extra=std::max(0.f,visible-.13107f);
   if(extra>.1275f)throw std::runtime_error("depth extension overflow");
   aeration[i]|=uint16_t(extra*2000+.5f)<<8;
   clipped+=extra>0;
   if(!(film[i]>=0 && std::isfinite(film[i])))throw std::runtime_error("unstable runoff");
   peak=std::max(peak,visible);
   packed[i]=uint16_t(std::min(65535.f,visible*500000+.5f));
  }
  volume=end;
  maxError=std::max(maxError,std::abs(end-start));
  maxFoamError=std::max(maxFoamError,std::abs(foamEnd-foamStart));
  if(!foamFile.write((char*)aeration.data(),2*M))throw std::runtime_error("foam write");
  // Average the outward flux of a 4 x 4 footprint across its downstream
  // faces. A wet pocket with no flow over the rim emits no free sheet.
  for(int y=4;y<H-4;y+=4)for(int x=4;x<W-4;x+=4){
   int k=y*W+x;
   float ax=z[k-4]-z[k+4],ay=z[k-4*W]-z[k+4*W];
   float norm=std::hypot(ax,ay);
   float speed=0;
   if(norm>.06f){
    ax/=norm;ay/=norm;
    for(int l=-2;l<2;l++){
     int a=k+(ax>0?1:-2)+l*W,b=k+(ay>0?1:-2)*W+l;
     auto available=[&](int i,int step,float dir){
      int from=dir>0?i:i+step,to=dir>0?i+step:i;
      return mobileDepth(z[from],z[to],film[from]);
     };
     speed+=std::max(0.f,ax*u[a])*available(a,1,ax);
     speed+=std::max(0.f,ay*v[b])*available(b,W,ay);
    }
   }
   int cell=(Mesh::B+y/4)*320+Mesh::L+x/4;
   float input=.25f*speed;
   if(norm>.06f && z[k]>.04f){
    // Sample upstream as the steepest point has zero retention itself.
    int upstream=k-int(std::round(3*ax))-W*int(std::round(3*ay));
    float shelter=.5f*(shelterMap[k]+shelterMap[upstream]);
    float fall=std::clamp((norm-.06f)*2.8f,0.f,1.f);
    released[cell]=transit[cell].advance(input,shelter,fall);
    rimInput+=input/30.;rimOutput+=released[cell]/30.;
   }else released[cell]=input;
  }
  if(!discharge.write((char*)released.data(),released.size()*4))throw std::runtime_error("flux write");
  if(!out.write((char*)packed.data(),2*M))throw std::runtime_error("write");
 }
 void finish(int frames){
 constexpr double area=double(dx)*dx;
 double pending=0;
 for(auto r:transit)pending+=double(r.attached)+r.pendant;
 double residual=std::abs(rimInput-rimOutput-pending)/std::max(1.e-12,rimInput);
 std::cout<<"lip signal relative residual "<<residual<<" pending fraction "<<pending/std::max(1.e-12,rimInput)<<std::endl;
 if(!(residual<1e-6))throw std::runtime_error("lip transit imbalance");
 std::cout<<"shelf m3 captured "<<captured*area<<" returned "<<drained*area<<" held "<<(captured-drained)*area
          <<" inventory seconds per input "<<residence/(30*std::max(1e-12,captured))<<std::endl;
 std::cout<<"micro drops "<<totalBorn<<std::endl;
 std::cout<<"film m3 net additions "<<source*area<<" net removals "<<sink*area<<" remaining "<<volume*area
          <<" balance "<<(source-sink-volume)*area<<" max transfer errors "<<maxError*area<<" "<<maxFoamError*area<< " extended "<<clipped<<std::endl;
 if(maxError*area>1e-6||maxFoamError*area>1e-6)throw std::runtime_error("film balance");
 std::cout<<frames<<" frames, peak film (m) "<<peak<<std::endl;
 }
};
}
