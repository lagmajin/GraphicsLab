// Offline DXR 1.1 inline ray queries. One frame in flight; the same BLAS
// is shared by the solar photon and camera dispatches.
#define NOMINMAX
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_6.h>
#include <wrl/client.h>
#include <fstream>
#include <cstdlib>
#include <iostream>
#include <stdexcept>
#include "headland_mesh.h"
#include "../liquid/headland_flip.h"
#include "headland_film.h"
#include "pngsave.h"
using Microsoft::WRL::ComPtr;
using namespace coast;
using Buf=ComPtr<ID3D12Resource>;
using PSO=ComPtr<ID3D12PipelineState>;
constexpr unsigned pixelBytes=1280*720*4;
void ok(HRESULT h){if(FAILED(h)){std::cerr<<"HRESULT "<<std::hex<<h<<std::endl;throw std::runtime_error("D3D12 failure");}}
// Bits in priority order: glints, bubbles, spray, phase, caustics,
 // stop refinement, optical falloff, marine layer. Zero reproduces the baseline.
unsigned marineMask(){
 const char* arg=std::getenv("HEADLAND_MARINE_MASK");
 if(!arg)return 255;
 size_t end=0;
 auto mask=std::stoul(arg,&end);
 if(arg[end] || mask>255)throw std::runtime_error("Expected HEADLAND_MARINE_MASK 0..255");
 return unsigned(mask);
}
unsigned waterMode(){
 const char* value=std::getenv("HEADLAND_WATER");
 if(!value || !*value || std::string(value)=="rgb")return 0;
 if(std::string(value)=="mean")return 1;
 if(std::string(value)=="six")return 2;
 if(std::string(value)=="coastal")return 3;
 if(std::string(value)=="meanCoastal")return 4;
 throw std::runtime_error("HEADLAND_WATER expects rgb, mean, six, coastal or meanCoastal");
}
struct Renderer{
 struct Tip { V p,velocity;float radius; };
 std::vector<Tip> tips;
 // Replay prior flux once on a random seek, then reuse the state. Store
 // sub-frame release times so six-frame chunks match sequential playback.
 std::vector<float> reservoir,releaseClock;
 int integrated=-1;
 static float packetVolume(int a){
  return .000005f+.000004f*((unsigned(a)*2654435761u)>>24)/255.f;
 }
 void integrateLip(int frame){
  constexpr int A=320*240;
  if(integrated<0||frame<=integrated){
   reservoir.assign(A,0);
   releaseClock.assign(16*A,-100);
   integrated=-1;
  }
  std::vector<float> row(A);
  discharge.seekg(std::streamoff(integrated+1)*4*A);
  while(integrated<frame){
   int f=++integrated;
   if(!discharge.read((char*)row.data(),4*A))throw std::runtime_error("short lip history");
   for(int a=0;a<A;a++){
    float& slot=releaseClock[(f%16)*A+a];
    slot=advanceDrip(reservoir[a],row[a],packetVolume(a),f);
   }
  }
 }
 // The arrival time at a cross section selects the launch sample.
 // Detach the trailing end only when outward flow actually subsides.
 void ligaments(Mesh& m,int frame){
  tips.clear();
  integrateLip(frame);
  constexpr int W=320,A=W*240;
  auto bed=[&](int k){return m.fields[12*k];};
  for(int y=Mesh::B+4;y<Mesh::T-4;y++)for(int x=Mesh::L+4;x<Mesh::R-4;x++){
   int a=x+W*y;
   if(bed(a)<.12f)continue;
   float gx=bed(a-1)-bed(a+1),gy=bed(a-W)-bed(a+W);
   float len=std::hypot(gx,gy);
   if(len<.14f)continue;
   gx/=len;gy/=len;
   int step=std::abs(gx)>std::abs(gy)?(gx>0?1:-1):(gy>0?W:-W);
   float cliff=bed(a)-bed(a+step);
   if(cliff<.124f||cliff<bed(a-step)-bed(a))continue;
   int across=std::abs(step)==1?W:1;
   float h=m.elevation(4*x,4*y,bed(a));
   float peak=0;
   for(int i=0;i<16;i++)peak=std::max(peak,history[a+i*A]);
   if(peak<.00003f)continue;
   auto flux=[&](int i){return i<=frame?history[a+i*A]:0.f;};
   float v=.61f+.27f*std::clamp(cliff,0.f,1.f);
   auto center=[&](float t,float q){
    float launch=.001f+.018f*q/(.006f+q);
    return V{(x-160)*.085f+gx*t*v,(y-120)*.085f+gy*t*v,h+launch-t*(.4f+4.905f*t)};
   };
   // The same reservoir that triggers release forms a hanging bead.
   // Its centre moves out from the contact line as the neck fills.
   float held=reservoir[a];
   if(held>1e-8f && flux(0)>=history[a-across] && flux(0)>history[a+across]){
    float fill=held/packetVolume(a);
    float r=std::cbrt(.2387324f*held);
    V bead=center(0,flux(0));
    bead.x+=gx*r*(.38f+.68f*fill);
    bead.y+=gy*r*(.38f+.68f*fill);
    bead.z+=r*(.36f-.84f*fill);
    tips.push_back({bead,{},r});
   }
   // Use the displaced rock itself to terminate the stream. A future
   // change of the water level on the ledge cannot erase the lower end.
   Vertex prev[5];float last=0;
   for(int i=0;i<=42;i++){
    int age=i/3;
    float u=(i%3)/3.f,t=i/90.f;
    float q=(1-u)*flux(age)+u*flux(age+1);
    float vz=.4f+9.81f*t;
    V p=center(t,q);
    if(p.z<-.46f)break;
    int ix=int(std::round(p.x/.02125f))+640,iy=int(std::round(p.y/.02125f))+480;
    if(i>2 && p.z<m.elevation(ix,iy,-1.f)-.012f)break;
    // The section thins with falling speed. Use the same threshold for
    // the surface and its detached end, including fractional launch times.
    float cutoff=flights.is_open()?.00105f+.00017f*std::min(3.f,vz):.0016f;
    float neck=std::clamp((q-cutoff)/.0028f,0.f,1.f);
    if(flights.is_open())neck=neck*neck*(3-2*neck);
    if(i%3==0 && age<=frame){
     int k=a+age*A;
     float start=releaseClock[((frame-age)%16)*A+a];
     if(start>=0 && q>=history[k-across] && q>history[k+across]){
      float flight=(frame-start)/30;
      V tip=center(flight,q);
      float rad=std::cbrt(.2387324f*packetVolume(a));
      tip.x+=gx*rad*1.06f;tip.y+=gy*rad*1.06f;tip.z-=rad*.48f;
      int col=std::clamp(int(std::round(tip.x/.085f))+160,0,319);
      int row=std::clamp(int(std::round(tip.y/.085f))+120,0,239);
      if(tip.z>m.fields[12*(col+W*row)+1]-.012f)
       tips.push_back({tip,{gx*v,gy*v,-.4f-9.81f*flight},rad});
     }
    }
    float radius=std::sqrt(.085f*q/(3.141593f*std::hypot(v,vz)));
    float width=std::min(.040f,1.75f*radius)*neck;
    if(i%3==0 && age>0 && age<=frame && flux(age-1)<cutoff && q>=cutoff){
     // Retain one rounded end per receding local stream, not a row of beads.
     int k=a+age*A;
     if(q>=history[k-across] && q>history[k+across]){
      float fraction=(q-cutoff)/(q-flux(age-1));
      float tail=t-fraction/30;
      float r=std::clamp(std::cbrt(.085f*q*.012f*.2387324f),.006f,.019f);
      V tip=center(tail,cutoff);
      if(tail>.012f && tip.z>m.fields[12*(a+step)+1]-.045f)
       tips.push_back({tip,{gx*v,gy*v,-.4f-9.81f*tail},r});
     }
    }
    Vertex cur[5];
    for(int k=0;k<5;k++){
     float side=.5f*k-1,reach=.36f*width*(1-side*side);
     V pos={p.x+gx*reach-gy*width*side,p.y+gy*reach+gx*width*side,p.z-.18f*width*side*side};
     cur[k]={pos,{gx*vz-side*gy*.64f,gy*vz+side*gx*.64f,v},5};
     if(i&&k&&last>.00015f&&width>.00015f)m.quad(prev[k-1],prev[k],cur[k],cur[k-1]);
    }
    std::copy(cur,cur+5,prev);last=width;
   }
  }
 }
 unsigned water=waterMode();
 float elevation=0;
 unsigned marine=marineMask();
 std::vector<float> opticalGrid,ebb,mixing;
 std::ifstream shoreCache;
 void readShore(int frame){
  if(!shoreCache.is_open())return;
  mixing.resize(8*320*240);
  shoreCache.seekg(std::streamoff(frame)*mixing.size()*4);
  if(!shoreCache.read((char*)mixing.data(),mixing.size()*4))throw std::runtime_error("short shore data");
 }
 int ebbMode=0;
 bool localFlow=false;
 std::ifstream flights,flightWeights;
 std::vector<float> history;
 void reconstruct(Mesh& m,int frame){
  // Variable length records. Seek over samples preceding the requested frame.
  flights.seekg(0);
  std::streamoff weightOffset=0;
  int n=0;
  for(int f=0;f<=frame;f++){
   if(!flights.read((char*)&n,4)||n<0||n>4000000)throw std::runtime_error("flight header");
   if(f<frame)weightOffset+=n;
   if(f<frame)flights.seekg(std::streamoff(n)*sizeof(FlightSample),std::ios::cur);
  }
  std::vector<FlightSample> particles(n);
  if(n&&!flights.read((char*)particles.data(),n*sizeof(FlightSample)))throw std::runtime_error("flight data");
  std::vector<unsigned char> mass(n,2);
  if(flightWeights.is_open()&&n){
   flightWeights.seekg(weightOffset);
   if(!flightWeights.read((char*)mass.data(),n))throw std::runtime_error("short flight weights");
  }
  m.falling.assign(N,0.f);
  for(auto& p:particles){
   auto v=p.v;
   float speed=std::sqrt(.000001f+v[0]*v[0]+v[1]*v[1]+v[2]*v[2]);
   float stretch=std::min(1.85f,1+.32f*speed);
   // Correct sub-voxel phase dependence after truncation. Scatter the same
   // integrated weight for a complete stencil at any fractional position.
   int cells[343],used=0;
   float weights[343],total=0;
   bool clipped=false;
   // Axial scale s and transverse scales 1/sqrt(s) preserve kernel volume.
   for(int k=int(p.x[2])-3;k<=int(p.x[2])+3;k++)
    for(int j=int(p.x[1])-3;j<=int(p.x[1])+3;j++)
     for(int i=int(p.x[0])-3;i<=int(p.x[0])+3;i++){
      float x=i-p.x[0],y=j-p.x[1],z=k-p.x[2];
      float d=(x*v[0]+y*v[1]+z*v[2])/speed;
      float r=stretch*std::max(0.f,x*x+y*y+z*z-d*d)+d*d/(stretch*stretch);
      if(r>=3.1f)continue;
      if(i<2||i>=X-2||j<2||j>=Y-2||k<2||k>=Z-2){clipped=true;continue;}
      cells[used]=i+j*X+k*P;
      weights[used]=std::exp(-1.32f*r);
      total+=weights[used++];
     }
   float gain=.5f*mass[&p-particles.data()]*(clipped?.85f:3.f/std::max(.001f,total));
   for(int i=0;i<used;i++)m.falling[cells[i]]+=gain*weights[i];
  }
 }
 // Build a separate free surface for runoff; match the bed triangulation
 // so the film cannot cut through a slanted rock along the opposite diagonal.
 // Reconstruct the thick part of the spill as a density field, so adjacent
 // streams and the receiving pool meet at one continuous isosurface.
 void cascade(Mesh& m,std::vector<unsigned char>& tile,std::ifstream& input,int frame){
  constexpr int W=320,H=240,area=W*H;
  history.resize(16*area);
  std::vector<float> prev(4*area);
  for(int age=0;age<16;age++){
   if(!discharge.is_open()){
    input.seekg(std::max(0,frame-age)*std::streamoff(4*area*sizeof(float)));
   if(!input.read(reinterpret_cast<char*>(prev.data()),4*area*sizeof(float)))
    throw std::runtime_error("truncated drainage history");
   for(int j=0;j<area;j++)history[age*area+j]=prev[4*j+1];
   }else{
    discharge.seekg(std::streamoff(std::max(0,frame-age))*area*4);
    if(!discharge.read((char*)(history.data()+age*area),area*4))throw std::runtime_error("missing discharge");
   }
  }
  std::vector<float> plume(N);
  auto bed=[&](int k){return m.fields[k*12];};
  for(int y=66;y<174;y++)for(int x=86;x<234;x++){
   int a=x+y*W;
   if(bed(a)<.16f)continue;
   float gx=bed(a-1)-bed(a+1),gy=bed(a-W)-bed(a+W);
   float slope=std::hypot(gx,gy);
   if(slope<.16f)continue;
   gx/=slope;gy/=slope;
   int dir=std::abs(gx)>std::abs(gy)?(gx>0?1:-1):(gy>0?W:-W);
   if(bed(a)-bed(a+dir)<.085f)continue;
   for(int tick=0;tick<=30;tick++){
    float t=tick/60.f;
    float flux=.5f*(history[(tick/2)*area+a]+history[((tick+1)/2)*area+a]);
    if(discharge.is_open()){
     float prior=history[std::min(15,tick/2+2)*area+a];
     // Release the passing crest. Reduce steady attached flow on lips.
     flux=.24f*std::max(0.f,flux-.010f)+.84f*std::max(0.f,flux-prior);
    }
    if(flux<.0002f)continue;
    float speed=detailed?.29f+.67f*flux/(.006f+flux):.28f+.52f*flux/(.003f+flux);
    float z=bed(a)+(discharge.is_open()?-.018f:.045f)-t*(.34f+4.905f*t);
    if(z<-.52f)break;
    float px=x-79+gx*speed*t/.085f,py=y-59+gy*speed*t/.085f,pz=13.5f+z/.085f;
    float size=std::hypot(speed,.34f+9.81f*t);
    float amplitude=flux/(flux+.002f)*std::min(1.f,size*.53f);
    if(detailed){
     // Detach at convex lips; concave channels retain a bound film.
     if(discharge.is_open())amplitude*=std::min(1.f,t*6.f);
     float turn=2*bed(a)-bed(a-dir)-bed(a+dir);
     amplitude*=std::clamp(.24f+4.3f*turn,.03f,1.23f);
    }
    for(int k=int(pz)-2;k<=int(pz)+2;k++)for(int j=int(py)-2;j<=int(py)+2;j++)
     for(int i=int(px)-2;i<=int(px)+2;i++){
      if(i<2||j<2||k<2||i>=X-2||j>=Y-2||k>=Z-2)continue;
      float r=(i-px)*(i-px)+(j-py)*(j-py)+(k-pz)*(k-pz);
      if(r<4)plume[i+j*X+k*P]+=amplitude*std::exp(-(detailed?1.39f:1.06f)*r);
     }
   }
  }
  if(detailed){
   if(flights.is_open()){
    reconstruct(m,frame);
    for(int i=0;i<N;i++)plume[i]*=1.f/(1+4*m.falling[i]);
   }
   m.spill.swap(plume);return;
  }
  for(int i=0;i<N;i++)if(plume[i]>0)
   tile[i]=static_cast<unsigned char>(255-(255-tile[i])*std::exp(-1.18f*plume[i]));
 }
 void rockWater(Mesh& m,int frame){
  constexpr int W=320,H=240;
  if(detailed && runoff.is_open()){
   sheet.resize(m.relief.size());
   if(airFile.is_open()){
    filmAir.resize(sheet.size());
    airFile.seekg(std::streamoff(frame)*sheet.size()*2);
    if(!airFile.read((char*)filmAir.data(),sheet.size()*2))throw std::runtime_error("short film aeration");
   }
   runoff.seekg(std::streamoff(frame)*sheet.size()*2);
   if(!runoff.read((char*)sheet.data(),sheet.size()*2))throw std::runtime_error("short runoff file");
  }
  std::vector<float> lift(W*H,-.002f);
  for(int j=1;j<H-1;j++)for(int i=1;i<W-1;i++){
   int k=i+j*W;
   auto f=&m.fields[12*k];
   float depth=std::max(0.f,f[1]-f[0]);
   float drain=ebb[4*k+1];
   float shelf=std::clamp((f[0]+.22f)*5.f,0.f,1.f);
   // Bridge shallow flows below the 17 cm liquid reconstruction scale.
   float shallow=std::min(.08f,depth)*std::clamp((.19f-depth)/.095f,0.f,1.f);
   if((ebbMode&64) && depth>.095f && f[0]>-.22f){
    // The volumetric surface may recede from a stair-stepped cliff
    // even while a column of water still runs down it. Continue the
    // attached sheet behind the free surface through this overlap.
    float sx=m.fields[12*(k-1)]-m.fields[12*(k+1)];
    float sy=m.fields[12*(k-W)]-m.fields[12*(k+W)];
    float ledge=std::clamp((std::hypot(sx,sy)-.06f)*6.f,0.f,1.f);
    shallow=std::max(shallow,.063f*ledge*std::clamp((.92f-depth)/.32f,0.f,1.f));
   }
   float fall=.052f*drain/(.005f+drain);
   if(localFlow){
    float hold=.52f*drain+.29f*history[W*H+k]+.19f*history[2*W*H+k];
    float connected=hold/(.003f+hold);
    fall=.083f*connected;
    shallow*=.31f+.69f*connected;
    // Blend out the thin proxy before it can protrude into the pool.
    shelf*=std::clamp((f[0]+.08f)*4.f,0.f,1.f);
   }
   lift[k]=shelf*std::max(shallow,fall)-.002f;
  }
  // Close isolated sub-cell gaps without flooding a dry rock crest.
  const auto raw=lift;
  for(int j=2;j<H-2;j++)for(int i=2;i<W-2;i++){
   int k=j*W+i;
   float total=0;
   for(int n:{k-1,k+1,k-W,k+W})
    if(m.fields[12*n]+raw[n]>=m.fields[12*k]-.025f)total+=std::max(0.f,raw[n]);
   lift[k]=std::max(raw[k],.14f*total-.002f);
  }
  bool delayed=localFlow&&!filmAir.empty()&&discharge.is_open()&&!history.empty();
  if(delayed)ligaments(m,frame);
  auto height=[&](int i){return m.fields[12*i]+lift[i];};
  auto top=[&](int i)->Vertex{
   // The z component of the unnormalized difference is constant (2*dx).
   // Carry thickness there for barycentric interpolation; restore it in shoot.
   V n={height(i-1)-height(i+1),height(i-W)-height(i+W),lift[i]};
   return {{(i%W-160)*.085f,(i/W-120)*.085f,height(i)},n,4};
  };
  // A positive cubic B-spline reconstructs thickness, never the solid.
  // Each child remains on its parent's rock plane. Adjacent cells evaluate
  // the same global stencil and the same phase on shared edges.
  auto smoothLift=[&](int x,int y){
   auto weights=[](float t,float* w){
    float v=1-t;
    w[0]=v*v*v/6; w[1]=(4-6*t*t+3*t*t*t)/6;
    w[2]=(4-6*v*v+3*v*v*v)/6; w[3]=t*t*t/6;
   };
   float wx[4],wy[4],s=0;
   weights((x%4)*.25f,wx);weights((y%4)*.25f,wy);
   for(int j=0;j<4;j++)for(int i=0;i<4;i++)
    s+=wx[i]*wy[j]*lift[std::clamp(x/4+i-1,0,W-1)+W*std::clamp(y/4+j-1,0,H-1)];
   return s;
  };
  auto refined=[&](int i,int j,bool ac){
   int a=i+j*W,b=a+1,c=b+W,d=a+W;
   auto A=top(a),B=top(b),C=top(c),D=top(d);
   Vertex v[5][5];
   for(int y=0;y<=4;y++)for(int x=0;x<=4;x++){
    float u=x*.25f,t=y*.25f;
    float wc=ac?std::min(u,t):std::max(0.f,u+t-1);
    float wa=1-u-t+wc,wb=u-wc,wd=t-wc;
    float z=wa*m.fields[12*a]+wb*m.fields[12*b]+wc*m.fields[12*c]+wd*m.fields[12*d];
    z=m.elevation(4*i+x,4*j+y,z);
    V n=A.n*wa+B.n*wb+C.n*wc+D.n*wd;
    float px=(4*i+x-640)*.02125f,py=(4*j+y-480)*.02125f;
    float h=smoothLift(4*i+x,4*j+y);
    if(!sheet.empty()){
     int u=4*i+x-4*Mesh::L,vv=4*j+y-4*Mesh::B;
     int border=std::min({u,vv,Mesh::S-1-u,4*(Mesh::T-Mesh::B)-vv});
     if(border>0){
      int k=u+vv*Mesh::S;
      auto film=[&](int l){return sheet[l]*.000002f+(filmAir.empty()?0.f:.0005f*(filmAir[l]>>8));};
      float amount=.54f*film(k)+.115f*(film(k-1)+film(k+1)+film(k-Mesh::S)+film(k+Mesh::S));
      float wet=std::clamp((amount-.0007f)*83.f,0.f,1.f);
      // A constant free surface must stay level across a sloping pool.
      float target=filmAir.empty()?.074f*amount/(.020f+amount)+.28f*wet*std::max(h,0.f)-.0038f:
        .84f*film(k)+.16f*amount-.00065f;
      float weight=std::min(1.f,border/12.f);
      h+=weight*(target-h);
      // The renderer expects a 17 cm wide height difference. Recover
      // the actual free-surface slope over two 2.125 cm intervals.
      auto surface=[&](int l){
       float depth=film(l);
       return m.relief[l]+(filmAir.empty()?.074f*depth/(.020f+depth):depth);
      };
      float blend=weight*wet*(filmAir.empty()?.78f:1.f);
      n.x+=blend*(4*(surface(k-1)-surface(k+1))-n.x);
      n.y+=blend*(4*(surface(k-Mesh::S)-surface(k+Mesh::S))-n.y);
     }
    }
    // Higher frequencies only modulate existing runoff. Dry corners stay dry.
    float sec=frame/30.f;
    float phase=39*px-23*py+1.4f*std::sin(14*py+8*z+6*sec);
    float pulse=22*z+12*py+25*sec+1.2f*std::sin(17*px);
    float ridge=std::sin(phase)*std::sin(pulse);
    float amp=std::clamp(.36f*h,0.f,.009f);
    if(!history.empty()&&detailed){
     float flux=history[a]*wa+history[b]*wb+history[c]*wc+history[d]*wd;
     amp*=.24f*std::clamp((flux-.0007f)*150.f,0.f,1.f);
    }
    if(!filmAir.empty())amp=0;
    float thickness=h+amp*ridge;
    n.x-=.17f*amp*39*std::cos(phase)*std::sin(pulse);
    n.y+=.17f*amp*23*std::cos(phase)*std::sin(pulse);
    n.z=thickness;
    if(localFlow && filmAir.empty() && thickness>0){
     // A vertical lift alone leaves steep rock faces bare. Offset along
     // the local surface normal, retaining the same shared-edge samples.
     float inv=1/std::sqrt(.17f*.17f+n.x*n.x+n.y*n.y);
     float reach=.038f*thickness/(.038f+thickness);
     if(detailed){
      // Keep neighbouring columns ordered even when rock normals oppose.
      // Let changing film depth and the arriving pulse lift the lateral edge.
      reach=.009f*thickness/(.024f+thickness);
     }
     px+=n.x*inv*reach;py+=n.y*inv*reach;
    }
    v[y][x]={{px,py,z+thickness},n,4};
   }
   for(int y=0;y<4;y++)for(int x=0;x<4;x++){
    auto p=v[y][x],q=v[y][x+1],r=v[y+1][x+1],s=v[y+1][x];
    if(std::max({p.n.z,q.n.z,r.n.z,s.n.z})<=0)continue;
    bool split=ac;
    if(detailed && i>=Mesh::L && i<Mesh::R && j>=Mesh::B && j<Mesh::T){
     int u=4*i+x,t=4*j+y;
     split=std::abs(m.elevation(u,t,0)-m.elevation(u+1,t+1,0))<=
           std::abs(m.elevation(u+1,t,0)-m.elevation(u,t+1,0));
    }
    if(split)m.quad(p,q,r,s);else m.quad(q,r,s,p);
   }
  };
  for(int j=1;j<H-2;j++)for(int i=1;i<W-2;i++){
   int a=j*W+i,b=a+1,c=b+W,d=a+W;
   if(std::max({lift[a],lift[b],lift[c],lift[d]})<=0.f){
    if(!(ebbMode&64))continue;
    bool nearby=false;
    for(int y=-1;y<=2;y++)for(int x=-1;x<=2;x++)nearby|=lift[a+x+y*W]>0;
    if(!nearby && !sheet.empty() && i>=Mesh::L && i<Mesh::R && j>=Mesh::B && j<Mesh::T){
     int k=4*(i-Mesh::L)+4*Mesh::S*(j-Mesh::B);
     for(int y=0;y<=4;y++)for(int x=0;x<=4;x++)nearby|=sheet[k+x+y*Mesh::S]>360;
    }
    if(!nearby)continue;
   }
   auto bed=[&](int k){return m.fields[12*k];};
   bool ac=std::abs(bed(a)-bed(c))<=std::abs(bed(b)-bed(d));
   if(ebbMode&64)refined(i,j,ac);
   else if(ac)m.quad(top(a),top(b),top(c),top(d));
   else m.quad(top(b),top(c),top(d),top(a));
   if(delayed)continue;
   // Launch short ruled strips only where an exposed lip falls away
   // faster than the departing stream. Downstream sections narrow as
   // gravity accelerates the free sheet. Opaque rock clips re-entry.
   if(i<3||i>=W-3||j<3||j>=H-3||lift[a]<.004f||bed(a)<.12f)continue;
   float gx=bed(a-1)-bed(a+1),gy=bed(a-W)-bed(a+W);
   float norm=std::hypot(gx,gy);
   if(norm<.14f)continue;
   gx/=norm;gy/=norm;
   int down=std::abs(gx)>std::abs(gy)?(gx>0?1:-1):(gy>0?W:-W);
   float cliff=bed(a)-bed(a+down);
   if(cliff<.124f || cliff<bed(a-down)-bed(a))continue;
   float feed=std::clamp((lift[a]-.004f)*39.f,0.f,1.f);
   float speed=.43f+.41f*feed;
   float drop=.98f;
   // Taper off before the end of a strand, or terminate below the pool.
   for(int probe=1;probe<=4;probe++){
    int k=a+probe*down;
    if(k<0||k>=W*H||std::abs(k%W-i)>4)break;
    float limit=height(a)-m.fields[12*k+1]+.09f;
    if(limit<.06f){drop=0;break;}
    if(speed*std::sqrt(2*limit/9.81f)<=probe*.085f){drop=std::min(drop,limit);break;}
   }
   if(drop<.085f)continue;
   float duration=(std::sqrt(.16f+19.62f*drop)-.4f)/9.81f;
   V source=top(a).p;
   if(localFlow){
    // Strong streams are already in the continuous density field.
    // Use narrow ribbons only to bridge sub-voxel strands.
    float supply=history[a];
    if(!discharge.is_open())feed*=std::clamp(supply*1600.f,0.f,1.f)*std::clamp(1-supply*145.f,0.f,1.f);
    else feed*=std::clamp(supply*145.f,0.f,1.f);
    if(feed<.05f)continue;
    // Each cross section samples the flux when it left the ledge.
    // A reduction in supply travels down the sheet at the fall speed.
    int across=std::abs(down)==W?1:W;
    constexpr int segments=18;
    Vertex prev[5];
    bool connected=false;
    for(int j=0;j<=segments;j++){
     float t=duration*j/segments,age=t*30;
     int q=std::min(14,int(age));
     float frac=age-q;
     auto past=[&](int k){
      return (1-frac)*history[q*W*H+k]+frac*history[(q+1)*W*H+k];
     };
     float flux=.25f*(past(a-across)+2*past(a)+past(a+across));
     float drift=std::tanh((past(a+across)-past(a-across))*170);
     float v=.5f+std::min(.58f,flux*55);
     float vz=.4f+9.81f*t;
     float taper=1.f-.94f*std::pow(float(j)/segments,4.f);
     float width=feed*(discharge.is_open()?(.004f+.043f*flux/(flux+.012f)):(.014f+.033f*flux/(flux+.0025f)))*std::sqrt(v/std::hypot(v,vz))*taper;
     // A depleted section must not stitch the two surviving lobes.
     if(flights.is_open()){
      float neck=std::clamp((flux-.00020f)/(.0012f+.00032f*vz),0.f,1.f);
      width*=std::sqrt(neck);
      if(width<.00065f){connected=false;continue;}
     }
     float lateral=.27f*t*drift;
     Vertex cur[5];
     for(int k=0;k<5;k++){
      float side=.5f*k-1;
      float reach=t*v+.42f*width*(1-side*side);
      float off=lateral+width*side;
      V p={source.x+gx*reach-gy*off,source.y+gy*reach+gx*off,
           source.z-t*(.4f+4.905f*t)-.24f*width*side*side};
      cur[k]={p,{gx*vz-side*gy*.55f,gy*vz+side*gx*.55f,v},5};
      if(connected&&k)m.quad(prev[k-1],prev[k],cur[k],cur[k-1]);
     }
     connected=true;
     std::copy(cur,cur+5,prev);
    }
    continue;
   }
   auto section=[&](int k,float side)->Vertex{
    float t=duration*k/9.f;
    float vz=.4f+9.81f*t;
    float width=.033f*feed*std::sqrt(speed/std::hypot(speed,vz))*(1-.98f*std::pow(k/9.f,3.f));
    V p={source.x+t*speed*gx-side*gy*width,source.y+t*speed*gy+side*gx*width,
         source.z-t*(.4f+4.905f*t)};
    return {p,{gx*vz-side*gy*.22f,gy*vz+side*gx*.22f,speed},5};
   };
   for(int k=0;k<9;k++)m.quad(section(k,-1),section(k,1),section(k+1,1),section(k+1,-1));
  }
 }
 void secondary(Mesh& m,std::ifstream& input,int frame){
  if(!ebbMode)return;
  ebb.resize(320*240*4);
  input.seekg(frame*std::streamoff(ebb.size()*sizeof(float)));
  if(!input.read(reinterpret_cast<char*>(ebb.data()),ebb.size()*sizeof(float)))
   throw std::runtime_error("Incomplete ebb cache");
  if((ebbMode&16)&&samples)rockWater(m,frame);
  if(!(ebbMode&9))return;
  auto displacement=[&](const Vertex& vertex){
   auto p=vertex.p;
   float x=std::clamp(p.x/.085f+160,0.f,318.999f);
   float y=std::clamp(p.y/.085f+120,0.f,238.999f);
   int k=int(x)+320*int(y);
   float fx=x-int(x),fy=y-int(y);
   auto sample=[&](const std::vector<float>& grid,int step,int offset){
    auto g=&grid[k*step+offset];
    return (g[0]*(1-fx)+g[step]*fx)*(1-fy)+(g[320*step]*(1-fx)+g[321*step]*fx)*fy;
   };
   float z=sample(m.fields,12,1),bed=sample(m.fields,12,0);
   float fade=std::clamp(1-std::abs(p.z-z)/.34f,0.f,1.f)*std::clamp((p.z-bed)/.14f,0.f,1.f);
   float above=vertex.n.z/std::sqrt(.00001f+vertex.n.x*vertex.n.x+
                  vertex.n.y*vertex.n.y+vertex.n.z*vertex.n.z);
   float foam=(ebbMode&8)?sample(ebb,4,2)*std::clamp(above*2.f,0.f,1.f):0;
   return fade*(foam+((ebbMode&1)?sample(ebb,4,0):0.f));
  };
  // Always base the decision to split a shared edge on its endpoints
  // and midpoint. A neighbouring triangle must make the same decision.
  std::vector<Vertex> refined;
  size_t initial=m.vertices.size();
  for(size_t i=0;i<initial;i+=3){
   auto tri=m.vertices.data()+i;
   if(tri[0].kind!=1)continue;
   Vertex ring[6],mid[3];
   int size=0;
   float dz[3]={displacement(tri[0]),displacement(tri[1]),displacement(tri[2])};
   for(int j=0;j<3;j++){
    int k=(j+1)%3;
    ring[size]=tri[j];ring[size++].p.z+=dz[j];
    if(!(ebbMode&8))continue;
    mid[j]={(tri[j].p+tri[k].p)*.5f,(tri[j].n+tri[k].n)*.5f,1};
    float lift=displacement(mid[j]);
    if(std::abs(lift-.5f*(dz[j]+dz[k]))<.0035f)continue;
    ring[size]=mid[j];ring[size++].p.z+=lift;
   }
   if(size==3){std::copy(ring,ring+3,tri);continue;}
   Vertex center={(tri[0].p+tri[1].p+tri[2].p)*(1.f/3),
                  (tri[0].n+tri[1].n+tri[2].n)*(1.f/3),1};
   center.p.z+=displacement(center);
   tri[0]=center;tri[1]=ring[0];tri[2]=ring[1];
   for(int j=1;j<size;j++)refined.insert(refined.end(),{center,ring[j],ring[(j+1)%size]});
  }
  m.vertices.insert(m.vertices.end(),refined.begin(),refined.end());
 }
 // Replay a short causal window so random access and chunked renders agree.
 // Store optical weight and its height moment separately from ballistic drops.
 std::ifstream impacts;
 std::vector<float> plume;
 void liftMist(const Mesh& m,int frame){
  if(!impacts.is_open())return;
  constexpr int W=320,A=W*240;
  plume.assign(2*A,0);
  std::vector<float> peak(A);
  int first=std::max(0,frame-17);
  impacts.seekg(4LL*A*first);
  for(int f=first;f<=frame;f++){
   if(!impacts.read((char*)peak.data(),4*A))throw std::runtime_error("truncated impact cache");
   float t=(frame-f+.5f)/30.f;
   float radius=1.04f+4.5f*t;
   int extent=int(3*radius);
   for(int k=0;k<A;k++){
    if(!(peak[k]>1.44f))continue;
    float amount=std::min(1.f,(peak[k]-1.44f)/10.f);
    auto bed=[&](int i){return m.fields[12*i];};
    int x=k%W,y=k/W;
    if(x<12||x>=W-12||y<12||y>=228)continue;
    float gx=bed(k-1)-bed(k+1),gy=bed(k-W)-bed(k+W);
    float drift=4*t/std::sqrt(gx*gx+gy*gy+.029f);
    float cx=x+gx*drift+3.4f*t,cy=y+gy*drift;
    float z=bed(k)+.055f+(.25f+.42f*amount)*(1-std::exp(-5*t));
    float strength=amount*(1-t/.6f)*(1-t/.6f)/(radius*radius);
    for(int j=y-extent;j<=y+extent;j++)for(int i=x-extent;i<=x+extent;i++){
     int q=i+W*j;
     if(bed(q)>z+.12f)continue;
     float d2=(i-cx)*(i-cx)+(j-cy)*(j-cy);
     float weight=strength*std::exp(-.5f*d2/(radius*radius));
     plume[2*q]+=weight;plume[2*q+1]+=weight*z;
    }
   }
  }
 }
 void uploadSea(const Mesh& m){
  if(!(marine&4)&&!ebbMode&&!detailed){upload(grid,m.fields.data(),m.fields.size()*4);return;}
  // Two moments of a missing fine mist population, inferred from airborne
  // drops. Do not modify the cache layout or count resolved drop radii as fog.
  opticalGrid=m.fields;
  opticalGrid.resize(m.fields.size()+320*240*2,0);
  auto mist=opticalGrid.data()+m.fields.size();
  if((marine&4)||detailed)for(const auto& drop:m.drops){
   V p=drop.p;
   float x=p.x/.085f+160,y=p.y/.085f+120;
   if(!(x>=0 && x<320 && y>=0 && y<240))continue;
   int k=int(x)+320*int(y);
   float above=p.z-std::max(m.fields[12*k],m.fields[12*k+1]);
   float amount=std::clamp((above-.025f)*4.f,0.f,1.f);
   if(amount<=0)continue;
   for(int j=std::max(0,int(y)-4);j<=std::min(239,int(y)+4);++j)
    for(int i=std::max(0,int(x)-4);i<=std::min(319,int(x)+4);++i){
     float w=amount*std::exp(-.28f*((x-i)*(x-i)+(y-j)*(y-j)));
     int q=2*(i+j*320);
     mist[q]+=w;mist[q+1]+=p.z*w;
    }
  }
  if(ebbMode)opticalGrid.insert(opticalGrid.end(),ebb.begin(),ebb.end());
  if(detailed&&!history.empty())
   opticalGrid.insert(opticalGrid.end(),history.begin(),history.begin()+320*240);
  if(!plume.empty()){
   opticalGrid.resize(19*320*240);
   opticalGrid.insert(opticalGrid.end(),plume.begin(),plume.end());
  }
  if(!filmAir.empty()){
   opticalGrid.resize(21*320*240);
   for(auto a:filmAir)opticalGrid.push_back((a&255)/255.f);
  }
  if(!mixing.empty()){
   opticalGrid.resize(21*320*240+641*481);
   opticalGrid.insert(opticalGrid.end(),mixing.begin(),mixing.end());
  }
  upload(grid,opticalGrid.data(),opticalGrid.size()*4);
 }
 ComPtr<ID3D12Device5> dev;
 ComPtr<ID3D12CommandQueue> queue;
 ComPtr<ID3D12CommandAllocator> allocator;
 ComPtr<ID3D12GraphicsCommandList4> cmd;
 ComPtr<ID3D12RootSignature> root;
 ComPtr<ID3D12Fence> fence;
 UINT64 tick=0;
 PSO clear,solar,view;
 Buf grid,verts,scratch,blas,tlas,instances,image,flux,download;
 Buf buffer(UINT64 bytes,D3D12_HEAP_TYPE type,D3D12_RESOURCE_STATES state){
  D3D12_HEAP_PROPERTIES hp{};hp.Type=type;hp.CreationNodeMask=hp.VisibleNodeMask=1;
  D3D12_RESOURCE_DESC d{};
  d.Dimension=D3D12_RESOURCE_DIMENSION_BUFFER;d.Width=bytes;d.Height=1;
  d.DepthOrArraySize=d.MipLevels=d.SampleDesc.Count=1;d.Layout=D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
  if(type==D3D12_HEAP_TYPE_DEFAULT)d.Flags=D3D12_RESOURCE_FLAG_ALLOW_UNORDERED_ACCESS;
  Buf b;ok(dev->CreateCommittedResource(&hp,D3D12_HEAP_FLAG_NONE,&d,state,nullptr,IID_PPV_ARGS(&b)));
  return b;
 }
 void upload(Buf& b,const void* data,size_t bytes){
  if(!b||b->GetDesc().Width<bytes)b=buffer(bytes+bytes/8,D3D12_HEAP_TYPE_UPLOAD,D3D12_RESOURCE_STATE_GENERIC_READ);
  void* dest;ok(b->Map(0,nullptr,&dest));memcpy(dest,data,bytes);b->Unmap(0,nullptr);
 }
 PSO pipeline(const char* path){
  std::ifstream s(path,std::ios::binary);
  std::vector<char> code((std::istreambuf_iterator<char>(s)),{});
  if(code.empty())throw std::runtime_error(path);
  D3D12_COMPUTE_PIPELINE_STATE_DESC d{};d.pRootSignature=root.Get();d.CS={code.data(),code.size()};
  PSO result;ok(dev->CreateComputePipelineState(&d,IID_PPV_ARGS(&result)));return result;
 }
 Buf shells,features,shellBlas,cliff;
 std::vector<unsigned char> material;
 bool detailed=false;
 std::ifstream runoff,discharge,airFile,spritz;
 std::vector<unsigned short> filmAir;
 std::vector<unsigned short> sheet;
 PSO resolve,probePass;
 bool probes;
 ComPtr<ID3D12QueryHeap> times;
 Buf stamps;
 UINT64 frequency=0;
 double traceMs=0,filterMs=0,solarMs=0;
 int variant=0;
 float camera[9]{};
 ~Renderer(){
  if(frequency && tick)std::cout<<"GPU ms/frame ("<<tick<<") "<<(samples?"path ":"probe ")<<traceMs/tick<<(samples?" resolve ":" view ")<<filterMs/tick<<" solar "<<solarMs/tick<<" total "<<(solarMs+traceMs+filterMs)/tick<<std::endl;
 }
 int samples;
 int lighting=0;
 Renderer(int spp,bool cached,bool lens):probes(cached),samples(spp){
  ComPtr<IDXGIFactory6> factory;ok(CreateDXGIFactory2(0,IID_PPV_ARGS(&factory)));
  for(UINT i=0;;i++){
   ComPtr<IDXGIAdapter1> gpu;
   if(FAILED(factory->EnumAdapterByGpuPreference(i,DXGI_GPU_PREFERENCE_HIGH_PERFORMANCE,IID_PPV_ARGS(&gpu))))break;
   if(FAILED(D3D12CreateDevice(gpu.Get(),D3D_FEATURE_LEVEL_12_0,IID_PPV_ARGS(&dev))))continue;
   D3D12_FEATURE_DATA_D3D12_OPTIONS5 caps{};
   if(SUCCEEDED(dev->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5,&caps,sizeof(caps)))&&
      caps.RaytracingTier>=D3D12_RAYTRACING_TIER_1_1){
    DXGI_ADAPTER_DESC1 a{};gpu->GetDesc1(&a);std::wcerr<<a.Description<<L" DXR 1.1\n";break;
   }
   dev.Reset();
  }
  if(!dev)throw std::runtime_error("Requires DXR tier 1.1");
  D3D12_COMMAND_QUEUE_DESC q{};ok(dev->CreateCommandQueue(&q,IID_PPV_ARGS(&queue)));
  ok(dev->CreateFence(0,D3D12_FENCE_FLAG_NONE,IID_PPV_ARGS(&fence)));
  ok(dev->CreateCommandAllocator(q.Type,IID_PPV_ARGS(&allocator)));
  ok(dev->CreateCommandList(0,q.Type,allocator.Get(),nullptr,IID_PPV_ARGS(&cmd)));ok(cmd->Close());
  D3D12_ROOT_PARAMETER params[9]{};
  params[0].ParameterType=D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;params[0].Constants={0,0,24};
  for(int i=1;i<=5;i++){
   params[i].ParameterType=i<=3?D3D12_ROOT_PARAMETER_TYPE_SRV:D3D12_ROOT_PARAMETER_TYPE_UAV;
   params[i].Descriptor.ShaderRegister=i<=3?i-1:i-4;
  }
  params[6].ParameterType=D3D12_ROOT_PARAMETER_TYPE_SRV;
  params[6].Descriptor.ShaderRegister=4;
  params[7].ParameterType=D3D12_ROOT_PARAMETER_TYPE_UAV;
  params[7].Descriptor.ShaderRegister=2;
  params[8].ParameterType=D3D12_ROOT_PARAMETER_TYPE_SRV;
  params[8].Descriptor.ShaderRegister=5;
  D3D12_ROOT_SIGNATURE_DESC desc{9,params};
  if(const char* mode=std::getenv("HEADLAND_CLIFF");samples && mode && mode[0]!='0'){
   detailed=mode[0]=='2';
   material.resize(512*512*8);
   std::ifstream asset("assets/headland/rock_face_03.rgba2",std::ios::binary);
   if(!asset.read((char*)material.data(),material.size()))throw std::runtime_error("missing cliff maps");
   upload(cliff,material.data(),material.size());
  }
  ComPtr<ID3DBlob> blob,error;
  ok(D3D12SerializeRootSignature(&desc,D3D_ROOT_SIGNATURE_VERSION_1,&blob,&error));
  ok(dev->CreateRootSignature(0,blob->GetBufferPointer(),blob->GetBufferSize(),IID_PPV_ARGS(&root)));
  if(!samples){
   clear=pipeline("build/dxr27/reset.dxil");
   solar=pipeline("build/dxr27/solar.dxil");
  }
  const char* inspect=std::getenv("HEADLAND_INSPECT");
  view=pipeline(lens&&inspect&&inspect[0]=='1'?"build/dxr27/inspect.dxil":lens?"build/dxr27/lens.dxil":samples?"build/dxr27/path.dxil":probes?"build/dxr27/probeview.dxil":"build/dxr27/view.dxil");
  if(probes){
   probePass=pipeline("build/dxr27/probe.dxil");
   features=buffer(160*120*32,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  }
  {
   D3D12_QUERY_HEAP_DESC descTime{D3D12_QUERY_HEAP_TYPE_TIMESTAMP,4,0};
   ok(dev->CreateQueryHeap(&descTime,IID_PPV_ARGS(&times)));
   stamps=buffer(32,D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);
   ok(queue->GetTimestampFrequency(&frequency));
  }
  if(samples){
   resolve=pipeline("build/dxr27/resolve.dxil");
   features=buffer(1280*720*60,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  }
  image=buffer(pixelBytes,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  flux=buffer(640*480*4,D3D12_HEAP_TYPE_DEFAULT,D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  download=buffer(pixelBytes,D3D12_HEAP_TYPE_READBACK,D3D12_RESOURCE_STATE_COPY_DEST);
 }
 void barrier(){
  D3D12_RESOURCE_BARRIER b{};b.Type=D3D12_RESOURCE_BARRIER_TYPE_UAV;
  cmd->ResourceBarrier(1,&b);
 }
 void render(Mesh& m,int frame,const std::string& prefix){
  uploadSea(m);
  upload(verts,m.vertices.data(),m.vertices.size()*sizeof(Vertex));
  ok(allocator->Reset());ok(cmd->Reset(allocator.Get(),nullptr));
  D3D12_RAYTRACING_GEOMETRY_DESC geom[2]{};
  auto& g=geom[0];
  if(!m.shells.empty()){
   upload(shells,m.shells.data(),m.shells.size()*sizeof(Ellipsoid));
   geom[1].Type=D3D12_RAYTRACING_GEOMETRY_TYPE_PROCEDURAL_PRIMITIVE_AABBS;
   geom[1].AABBs.AABBCount=m.shells.size();
   geom[1].AABBs.AABBs={shells->GetGPUVirtualAddress(),sizeof(Ellipsoid)};
  }
  g.Flags=D3D12_RAYTRACING_GEOMETRY_FLAG_OPAQUE;
  g.Triangles.VertexBuffer={verts->GetGPUVirtualAddress(),sizeof(Vertex)};
  g.Triangles.VertexCount=UINT(m.vertices.size());g.Triangles.VertexFormat=DXGI_FORMAT_R32G32B32_FLOAT;
  D3D12_BUILD_RAYTRACING_ACCELERATION_STRUCTURE_DESC bottom{},top{};
  bottom.Inputs.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_BOTTOM_LEVEL;
  bottom.Inputs.NumDescs=1;bottom.Inputs.pGeometryDescs=geom;
  bottom.Inputs.Flags=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_BUILD_FLAG_PREFER_FAST_BUILD;
  top.Inputs.Type=D3D12_RAYTRACING_ACCELERATION_STRUCTURE_TYPE_TOP_LEVEL;top.Inputs.NumDescs=1;
  auto curved=bottom;
  curved.Inputs.pGeometryDescs=geom+1;
  if(!m.shells.empty())top.Inputs.NumDescs=2;
  D3D12_RAYTRACING_ACCELERATION_STRUCTURE_PREBUILD_INFO a{},b{},c{};
  if(!m.shells.empty())dev->GetRaytracingAccelerationStructurePrebuildInfo(&curved.Inputs,&c);
  dev->GetRaytracingAccelerationStructurePrebuildInfo(&bottom.Inputs,&a);
  dev->GetRaytracingAccelerationStructurePrebuildInfo(&top.Inputs,&b);
  auto reserve=[&](Buf& buf,UINT64 size,D3D12_RESOURCE_STATES state){
   if(!buf||buf->GetDesc().Width<size)buf=buffer((size+size/8+255)&~255ull,D3D12_HEAP_TYPE_DEFAULT,state);
  };
  reserve(scratch,std::max({a.ScratchDataSizeInBytes,b.ScratchDataSizeInBytes,c.ScratchDataSizeInBytes}),D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
  reserve(blas,a.ResultDataMaxSizeInBytes,D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE);
  reserve(tlas,b.ResultDataMaxSizeInBytes,D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE);
  bottom.ScratchAccelerationStructureData=top.ScratchAccelerationStructureData=scratch->GetGPUVirtualAddress();
  bottom.DestAccelerationStructureData=blas->GetGPUVirtualAddress();
  top.DestAccelerationStructureData=tlas->GetGPUVirtualAddress();
  D3D12_RAYTRACING_INSTANCE_DESC inst{};
  inst.Transform[0][0]=inst.Transform[1][1]=inst.Transform[2][2]=1;
  inst.InstanceMask=255;inst.AccelerationStructure=bottom.DestAccelerationStructureData;
  D3D12_RAYTRACING_INSTANCE_DESC objects[2]={inst,inst};
  if(!m.shells.empty()){
   reserve(shellBlas,c.ResultDataMaxSizeInBytes,D3D12_RESOURCE_STATE_RAYTRACING_ACCELERATION_STRUCTURE);
   curved.ScratchAccelerationStructureData=bottom.ScratchAccelerationStructureData;
   curved.DestAccelerationStructureData=objects[1].AccelerationStructure=shellBlas->GetGPUVirtualAddress();
   cmd->BuildRaytracingAccelerationStructure(&curved,0,nullptr);barrier();
  }
  upload(instances,objects,sizeof(inst)*top.Inputs.NumDescs);top.Inputs.InstanceDescs=instances->GetGPUVirtualAddress();
  cmd->BuildRaytracingAccelerationStructure(&bottom,0,nullptr);barrier();
  cmd->BuildRaytracingAccelerationStructure(&top,0,nullptr);barrier();
  cmd->SetComputeRootSignature(root.Get());
  float constants[24]={frame/30.f,float(samples),float(lighting),float(variant),1280,720};
  memcpy(constants+8,camera,sizeof(camera));
  constants[17]=float(marine);
  constants[18]=float(water);
  constants[19]=elevation;
  constants[20]=float(ebbMode|(localFlow && ebbMode?128:0)|(cliff?256:0)|(detailed?512:0)|(detailed&&!history.empty()?1024:0)|(!plume.empty()?2048:0)|(!filmAir.empty()?4096:0)|(!mixing.empty()?8192:0));
  cmd->SetComputeRoot32BitConstants(0,24,constants,0);
  cmd->SetComputeRootShaderResourceView(8,(cliff?cliff:grid)->GetGPUVirtualAddress());
  cmd->SetComputeRootShaderResourceView(1,tlas->GetGPUVirtualAddress());
  cmd->SetComputeRootShaderResourceView(2,grid->GetGPUVirtualAddress());
  cmd->SetComputeRootShaderResourceView(3,verts->GetGPUVirtualAddress());
  cmd->SetComputeRootShaderResourceView(6,(shells?shells:verts)->GetGPUVirtualAddress());
  cmd->SetComputeRootUnorderedAccessView(4,image->GetGPUVirtualAddress());
  cmd->SetComputeRootUnorderedAccessView(5,flux->GetGPUVirtualAddress());
  if(samples||probes)cmd->SetComputeRootUnorderedAccessView(7,features->GetGPUVirtualAddress());
  cmd->EndQuery(times.Get(),D3D12_QUERY_TYPE_TIMESTAMP,3);
  if(!samples && variant!=5){
   cmd->SetPipelineState(clear.Get());cmd->Dispatch(80,60,1);barrier();
   cmd->SetPipelineState(solar.Get());
   if(variant==6)cmd->Dispatch(80,60,1);
   else cmd->Dispatch(160,120,1);
   barrier();
  }
  cmd->EndQuery(times.Get(),D3D12_QUERY_TYPE_TIMESTAMP,0);
  if(probes){
   cmd->SetPipelineState(probePass.Get());cmd->Dispatch(20,15,1);barrier();
  }
  if(!samples)cmd->EndQuery(times.Get(),D3D12_QUERY_TYPE_TIMESTAMP,1);
  cmd->SetPipelineState(view.Get());cmd->Dispatch(160,90,1);
  if(samples){
   barrier();cmd->EndQuery(times.Get(),D3D12_QUERY_TYPE_TIMESTAMP,1);
   cmd->SetPipelineState(resolve.Get());cmd->Dispatch(160,90,1);
  }
  barrier();cmd->EndQuery(times.Get(),D3D12_QUERY_TYPE_TIMESTAMP,2);
  cmd->ResolveQueryData(times.Get(),D3D12_QUERY_TYPE_TIMESTAMP,0,4,stamps.Get(),0);
  D3D12_RESOURCE_BARRIER tr{};tr.Transition.pResource=image.Get();
  tr.Transition.StateBefore=D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
  tr.Transition.StateAfter=D3D12_RESOURCE_STATE_COPY_SOURCE;
  cmd->ResourceBarrier(1,&tr);cmd->CopyResource(download.Get(),image.Get());
  std::swap(tr.Transition.StateBefore,tr.Transition.StateAfter);cmd->ResourceBarrier(1,&tr);
  ok(cmd->Close());ID3D12CommandList* list[]={cmd.Get()};queue->ExecuteCommandLists(1,list);
  ok(queue->Signal(fence.Get(),++tick));ok(fence->SetEventOnCompletion(tick,nullptr));
  ok(dev->GetDeviceRemovedReason());
  {
   void* ptr;ok(stamps->Map(0,nullptr,&ptr));
   auto t=static_cast<const UINT64*>(ptr);
   if(!samples && variant!=5)solarMs+=1000.*(t[0]-t[3])/frequency;
   traceMs+=1000.*(t[1]-t[0])/frequency;
   filterMs+=1000.*(t[2]-t[1])/frequency;
   stamps->Unmap(0,nullptr);
  }
  char file[32];sprintf_s(file,"_%06d.png",frame);
  void* data;ok(download->Map(0,nullptr,&data));
  bool saved=savePNGFromRGBA(prefix+file,static_cast<uint8_t*>(data),1280,720);
  download->Unmap(0,nullptr);if(!saved)throw std::runtime_error("image write failed");
 }
};
int main(int argc,char** argv)try{
 if(argc<6||(argc>9&&argc!=18&&argc!=19))throw std::runtime_error("headland_dxr cache volume prefix first frames [path samples|probe] [lighting 0..4] [transport mode] [focus fstop blades rotation targetX targetY targetZ distance widthMM [endFocus]]");
 bool probes=argc>=7&&std::string(argv[6])=="probe";
 int spp=argc>=7&&!probes?std::stoi(argv[6]):0;
 if(spp<0||spp>64)throw std::runtime_error("invalid sample count");
 int start=std::stoi(argv[4]),frames=std::stoi(argv[5]);
 if(start<0||frames<1||start>1800||frames>1800)throw std::runtime_error("frame range");
 int lighting=argc>=8?std::stoi(argv[7]):0;
 if(lighting<0||lighting>4||(lighting&&spp))throw std::runtime_error("Lighting stages require DXR view");
 const std::string mode=argc>=9?argv[8]:"default";
 const char* modes[]={"default","straight","single","legacy","multi","unlit","sparse","oneGI","oldPT","earlyGI","fullPT"};
 int variant=0;
 while(variant<11 && mode!=modes[variant])++variant;
 if(variant==11 || (variant && (variant>=7)!=(spp>0)))throw std::runtime_error("Incompatible transport mode");
 Renderer renderer(spp,probes,argc>=18);
 renderer.variant=variant;
 float focus=0,endFocus=0;
 if(argc>=18){
  if(const char* angle=std::getenv("HEADLAND_ELEVATION")){
   renderer.elevation=std::stof(angle);
   if(!std::isfinite(renderer.elevation)||renderer.elevation<20||renderer.elevation>85)
    throw std::runtime_error("HEADLAND_ELEVATION must be 20..85 degrees");
  }
  auto c=renderer.camera;
  for(int j=0;j<9;j++){
   c[j]=std::stof(argv[9+j]);
   if(!std::isfinite(c[j]))throw std::runtime_error("nonfinite lens parameter");
  }
  focus=c[0];endFocus=argc==19?std::stof(argv[18]):focus;
  if(!std::isfinite(endFocus)||endFocus<.3f||!spp||c[0]<.3f||c[1]<2||c[1]>32||c[2]<3||c[2]>16||c[2]!=std::floor(c[2])||
     c[7]<.3f||c[7]>40||std::abs(c[8])<1||std::abs(c[8])>36)throw std::runtime_error("invalid triplet camera");
 }
 renderer.lighting=lighting;
 std::ifstream cache(argv[1],std::ios::binary),volume(argv[2],std::ios::binary);
 std::ifstream ebbInput;
 if(const char* path=std::getenv("HEADLAND_EBB")){
  ebbInput.open(path,std::ios::binary);
  if(!ebbInput)throw std::runtime_error("Cannot open HEADLAND_EBB");
  const char* flags=std::getenv("HEADLAND_EBB_MODE");
  renderer.ebbMode=flags?std::stoi(flags):15;
  if(renderer.ebbMode<0||renderer.ebbMode>127)throw std::runtime_error("ebb mode must be 0..127");
 }
 if(const char* file=std::getenv("HEADLAND_RUNOFF");renderer.detailed&&file&&*file){
  renderer.runoff.open(file,std::ios::binary);
  if(!std::getenv("HEADLAND_NO_SPRITZ"))renderer.spritz.open(std::string(file)+".spritz",std::ios::binary);
  renderer.airFile.open(std::string(file)+".foam",std::ios::binary);
  renderer.discharge.open(std::string(file)+".flux",std::ios::binary);
  if(!renderer.discharge || !renderer.runoff || !(renderer.ebbMode&64))throw std::runtime_error("runoff requires fine film and cache");
 }
 Mesh m;
 if(renderer.detailed)m.readRock(std::string(argv[2])+".sdf");
 std::ifstream patch,surface;
 std::vector<unsigned char> tile;
 if(const char* mode=std::getenv("HEADLAND_LOCAL_FLIP");mode && mode[0]=='1'){
  patch.open(std::string(argv[2])+".local",std::ios::binary);
  if(!patch)throw std::runtime_error("missing local FLIP density");
  tile.resize(N);renderer.localFlow=true;
  if(!m.rockSdf.empty()){
   surface.open(std::string(argv[2])+".surface",std::ios::binary);
   if(surface)m.detail.resize(8*N);
  }
  if(renderer.detailed)renderer.flightWeights.open(std::string(argv[2])+".weights",std::ios::binary);
  if(renderer.detailed)renderer.flights.open(std::string(argv[2])+".flight",std::ios::binary);
  if(renderer.detailed)renderer.shoreCache.open(std::string(argv[2])+".shore",std::ios::binary);
  if(renderer.detailed && (renderer.marine&4) && !std::getenv("HEADLAND_NO_PLUME"))
   renderer.impacts.open(std::string(argv[2])+".impact",std::ios::binary);
 }
 struct PackedDrop { Spray drop; Lip lip; };
 static_assert(sizeof(PackedDrop)==36);
 std::vector<PackedDrop> packed;
 // Pace only completed frames; keep global frame indices and focus ramps.
 const char* pauseText=std::getenv("HEADLAND_DXR_PAUSE_MS");
 int pauseMs=pauseText?std::stoi(pauseText):0;
 if(pauseMs<0||pauseMs>60000)throw std::runtime_error("DXR pause must be 0..60000 ms");
 for(int f=0;f<start+frames;f++){
  unsigned n=0;
  if(f<start)volume.seekg(N,std::ios::cur);else volume.read((char*)m.density.data(),N);
  volume.read((char*)&n,sizeof(n));
  bool extended=(n&0x80000000u)!=0;n&=0x7fffffffu;
  if(!volume||n>300000)throw std::runtime_error("volume size");
  if(f<start){
   volume.seekg(n*(extended?sizeof(PackedDrop):sizeof(Spray)),std::ios::cur);
   continue;
  }
  m.drops.resize(n);m.lips.resize(extended?n:0);
  if(extended){
   packed.resize(n);
   volume.read((char*)packed.data(),n*sizeof(PackedDrop));
   for(unsigned j=0;j<n;j++){
    m.drops[j]=packed[j].drop;
    m.lips[j]=packed[j].lip;
   }
  }else volume.read((char*)m.drops.data(),sizeof(Spray)*n);
  if(!volume)throw std::runtime_error("truncated volume");

  cache.seekg(7372800ll*f);cache.read((char*)m.fields.data(),m.fields.size()*4);
  if(!cache)throw std::runtime_error("cache read");
  if((renderer.ebbMode&16)&&spp)m.softenShore((renderer.ebbMode&64)!=0);
  m.vertices.clear();
  if(renderer.detailed)m.carved(renderer.material);else m.stone();
  if(!tile.empty()){
   patch.seekg(std::streamoff(f)*N);
   if(!patch.read(reinterpret_cast<char*>(tile.data()),N))throw std::runtime_error("truncated local FLIP density");
   if((renderer.ebbMode&16)&&spp)renderer.cascade(m,tile,ebbInput,f);
   if(!m.detail.empty()){
    surface.seekg(std::streamoff(f)*m.detail.size());
    if(!surface.read((char*)m.detail.data(),m.detail.size()))throw std::runtime_error("short 3D surface");
   }
   m.localWater(tile,(renderer.ebbMode&8)!=0);
  }else m.water((renderer.ebbMode&8)!=0);
  renderer.readShore(f);
  renderer.liftMist(m,f);
  renderer.secondary(m,ebbInput,f);m.aerosols(spp>0);
  for(auto tip:renderer.tips){
   float r=tip.radius;
   m.shell(tip.p,{r,r*.84f,r/.84f},std::atan2(tip.velocity.y,tip.velocity.x),2,0,tip.velocity);
  }
  if(!renderer.tips.empty())std::cout<<"frame "<<f<<" trailing drops "<<renderer.tips.size()<<std::endl;
  if(spp>0&&renderer.spritz.is_open()){
   MicroDrop micro[microLimit];
   renderer.spritz.seekg(std::streamoff(f)*sizeof(micro));
   if(!renderer.spritz.read((char*)micro,sizeof(micro)))throw std::runtime_error("short micro cache");
   for(auto p:micro)if(p.r>0){
    float r=p.r;
    m.shell({p.x,p.y,p.z},{r,.9f*r,r/.9f},std::atan2(p.v,p.u),2,0,{p.u,p.v,p.w});
   }
  }
  if(f%30==0||f==start)std::cout<<"frame "<<f<<" triangles "<<m.vertices.size()/3<<" ellipsoids "<<m.shells.size()<<std::endl;
  if(focus!=endFocus){
   float x=float(f-start)/std::max(1,frames-1);
   float t=x*x*(3-2*x);
   renderer.camera[0]=1/((1-t)/focus+t/endFocus);
  }
  renderer.render(m,f,argv[3]);
  if(pauseMs && f+1<start+frames)Sleep(static_cast<DWORD>(pauseMs));
 }
 return 0;
}catch(const std::exception& e){std::cerr<<e.what()<<std::endl;return 1;}
