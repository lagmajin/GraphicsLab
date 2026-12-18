#pragma once
#include <algorithm>
#include <cmath>
#include <vector>
#include <fstream>
#include <stdexcept>
#include <string>

namespace coast {
constexpr int X=162,Y=122,Z=42,P=X*Y,N=P*Z;
struct V {
 float x,y,z;
 V operator+(V b)const{return {x+b.x,y+b.y,z+b.z};}
 V operator-(V b)const{return {x-b.x,y-b.y,z-b.z};}
 V operator*(float s)const{return {s*x,s*y,s*z};}
};
struct Vertex{V p,n;float kind;};
struct Spray{V p;float size;};
struct Lip{float angle,phase;V velocity;};
static_assert(sizeof(Lip)==20);
// DXR reads the first six floats as the world-space AABB. Local X follows
// tangential flow; the three semiaxes preserve the nominal bubble volume.
struct Ellipsoid { V lo,hi,p,r; float cosine,sine,kind,phase; V travel;float pad=0; };
static_assert(sizeof(Ellipsoid)==80);
struct Mesh {
 std::vector<Vertex> vertices,center;
 std::vector<unsigned char> density;
 std::vector<Spray> drops;
 std::vector<Lip> lips;
 std::vector<Ellipsoid> shells;
 std::vector<float> fields;
 Mesh():center(N),density(N),fields(320*240*12){vertices.reserve(1800000);}
 void quad(Vertex a,Vertex b,Vertex c,Vertex d){
  vertices.insert(vertices.end(),{a,b,c,a,c,d});
 }
 // Fixed shelf region, shared between rock and attached water. The outer
 // edge is linear and its coarse neighbours use matching boundary fans.
 static constexpr int L=80,R=240,B=60,T=180,S=(R-L)*4+1;
 std::vector<float> relief,spill,falling;
 std::vector<Vertex> rockCache;
 float elevation(int x,int y,float fallback)const{
  if(relief.empty()||x<4*L||x>4*R||y<4*B||y>4*T)return fallback;
  return relief[(y-4*B)*S+x-4*L];
 }
 #include "headland_solid.inl"
 void carved(const std::vector<unsigned char>& maps){
  if(!rockCache.empty()){vertices.insert(vertices.end(),rockCache.begin(),rockCache.end());return;}
  relief.resize(S*(4*(T-B)+1));
  auto h=[&](int x,int y){return fields[12*(x+y*320)];};
  auto cubic=[](float a,float b,float c,float d,float t){
   return b+.5f*t*(c-a+t*(2*a-5*b+4*c-d+t*(3*(b-c)+d-a)));
  };
  auto heightMap=[&](float u,float v){
   float x=u*160,y=-v*160; // 512 texels / 3.2 metres
   int i=int(std::floor(x)),j=int(std::floor(y));
   auto z=[&](int a,int b){return maps[8*((a&511)+512*(b&511))+7]/255.f;};
   float s=x-i,t=y-j;
   return (1-t)*((1-s)*z(i,j)+s*z(i+1,j))+t*((1-s)*z(i,j+1)+s*z(i+1,j+1));
  };
  for(int y=B*4;y<=T*4;y++)for(int x=L*4;x<=R*4;x++){
   int i=x/4,j=y/4;
   float u=(x%4)*.25f,v=(y%4)*.25f;
   auto row=[&](int k){return cubic(h(i-1,k),h(i,k),h(i+1,k),h(i+2,k),u);};
   float z=cubic(row(j-1),row(j),row(j+1),row(j+2),v);
   float a=h(i,j),b=h(i+1,j),c=h(i+1,j+1),d=h(i,j+1);
   float f=std::abs(a-c)<=std::abs(b-d)?std::min(u,v):std::max(0.f,u+v-1);
   float base=(1-u-v+f)*a+(u-f)*b+f*c+(v-f)*d;
   float px=(x-640)*.02125f,py=(y-480)*.02125f;
   float gx=(1-v)*(b-a)+v*(c-d),gy=(1-u)*(d-a)+u*(c-b);
   gx*=gx;gy*=gy;
   float wz=.085f*.085f;gx*=gx;gy*=gy;wz*=wz;
   float disp=(gx*heightMap(py,z)+gy*heightMap(px,z)+wz*heightMap(px,py))/(gx+gy+wz)-.575f;
   float fade=std::min(1.f,.125f*std::min({x-4*L,4*R-x,y-4*B,4*T-y}));
   relief[(y-B*4)*S+x-L*4]=base+fade*(std::clamp(z-base,-.043f,.043f)+.062f*disp);
  }
  auto point=[&](int x,int y){
   float z=elevation(x,y,h(x/4,y/4));
   V n={elevation(x-1,y,z)-elevation(x+1,y,z),elevation(x,y-1,z)-elevation(x,y+1,z),.0425f};
   return Vertex{{(x-640)*.02125f,(y-480)*.02125f,z},n,0};
  };
  for(int j=0;j<239;j++)for(int i=0;i<319;i++){
   bool inside=i>=L&&i<R&&j>=B&&j<T;
   if(inside&&!rockSdf.empty())continue;
   int step=inside?1:4;
   for(int y=j*4;y<j*4+4;y+=step)for(int x=i*4;x<i*4+4;x+=step){
    Vertex q[]={point(x,y),point(x+step,y),point(x+step,y+step),point(x,y+step)};
    int edge=i>=L&&i<R&&j==B-1?2:i>=L&&i<R&&j==T?0:
             j>=B&&j<T&&i==L-1?1:j>=B&&j<T&&i==R?3:-1;
    if(edge>=0){
     auto anchor=q[(edge+2)%4];
     int dx[]={1,0,-1,0},dy[]={0,1,0,-1};
     int sx=x+4*(edge==1||edge==2),sy=y+4*(edge>=2);
     for(int k=0;k<4;k++)vertices.insert(vertices.end(),{anchor,point(sx+k*dx[edge],sy+k*dy[edge]),point(sx+(k+1)*dx[edge],sy+(k+1)*dy[edge])});
     vertices.insert(vertices.end(),{anchor,q[(edge+3)%4],q[edge]});
    }else if(std::abs(q[0].p.z-q[2].p.z)<=std::abs(q[1].p.z-q[3].p.z))quad(q[0],q[1],q[2],q[3]);
    else quad(q[1],q[2],q[3],q[0]);
   }
  }
  if(!rockSdf.empty())solidSurface();
  rockCache=vertices;
 }
 void stone(){
  auto corner=[&](int i)->Vertex{
   return {{(i%320-160)*.085f,(i/320-120)*.085f,fields[i*12]},{0,0,1},0};
  };
  for(int y=0;y<239;y++)for(int x=0;x<319;x++){
   int i=y*320+x;
   // A fixed diagonal across every cell cuts a visible sawtooth along
   // narrow outcrops. Connect the pair with less height change instead.
   auto a=corner(i),b=corner(i+1),c=corner(i+321),d=corner(i+320);
   if(std::abs(a.p.z-c.p.z)<=std::abs(b.p.z-d.p.z))quad(a,b,c,d);
   else quad(b,c,d,a);
  }
 }
 // Surface nets: one vertex per mixed cell, one quad per crossed edge.
 // Retain both sides of sheets and disconnected components.
 void softenShore(bool fineFilm=false){
  // Suppress the imprint of stair-stepped FLIP walls on the reconstructed
  // liquid. Keep airborne features and offshore surfaces at full resolution.
  std::vector<unsigned char> input=density;
  for(int z=2;z<Z-2;z++)for(int y=2;y<Y-2;y++)for(int x=2;x<X-2;x++){
   int j=(2*x-2)+(2*y-2)*320;
   float bed=fields[12*j],altitude=.17f*(z-19.5f);
   float proximity=std::clamp(1-std::abs(altitude-bed)/.65f,0.f,1.f);
   if(bed<-.55f || proximity<=0)continue;
   int index=x+y*X+z*P;
   int sum=0;
   for(int k=-1;k<=1;k++)for(int b=-1;b<=1;b++)for(int a=-1;a<=1;a++){
    sum+=input[index+a+b*X+k*P]*(a?1:2)*(b?1:2)*(k?1:2);
   }
   float rho=input[index]*(1-proximity)+sum*(proximity/64);
   if(fineFilm && bed>.40f){
    // Hand thin, steeply attached columns to the film before meshing.
    float rise=std::hypot(fields[12*(j-1)]-fields[12*(j+1)],
                          fields[12*(j-320)]-fields[12*(j+320)]);
    float cliff=std::clamp((rise-.085f)*6.f,0.f,1.f);
    float thin=std::clamp((.55f-(fields[12*j+1]-bed))/.26f,0.f,1.f);
    rho*=1-.76f*cliff*thin*proximity*std::clamp((bed-.40f)/.2f,0.f,1.f);
   }
   density[index]=static_cast<unsigned char>(.5f+rho);
  }
 }
 // Extract a single isosurface across the interface. Outside the patch
 // the finer samples interpolate the coarse field; no extra solver there.
 #include "headland_surface.inl"
 void localWater(const std::vector<unsigned char>& tile,bool relax){
  std::vector<unsigned char> blend(8*N);
  for(int z=0;z<2*Z;z++)for(int y=0;y<2*Y;y++)for(int x=0;x<2*X;x++){
   int i=x/2+X*(y/2)+P*(z/2);
   int a=x==0||x==2*X-1?0:(x%2?1:-1);
   int b=y==0||y==2*Y-1?0:(y%2?X:-X);
   int c=z==0||z==2*Z-1?0:(z%2?P:-P);
   auto row=[&](int j){return 3*density[j]+density[j+a];};
   float rho=(9*row(i)+3*row(i+b)+3*row(i+c)+row(i+b+c))/64.f;
   int u=x-81,v=y-61,w=z-26;
   int border=std::min({u,v,w,X-1-u,Y-1-v,Z-1-w});
   if(border>2){
    int j=u+v*X+w*P;
    // A separable tent compensates for one parcel per fine cell.
    auto r=[&](int k){return tile[k-1]+2*tile[k]+tile[k+1];};
    auto s=[&](int k){return r(k-X)+2*r(k)+r(k+X);};
    float fine=(s(j-P)+2*s(j)+s(j+P))/64.f;
    float t=std::min(1.f,(border-2)*.125f);
    // Keep the coarser liquid as low-frequency support where particles
    // thin out. Reject isolated islands above a draining rock shelf.
    int k=(x-2)+(y-2)*320;
    float bed=fields[12*k],altitude=(z-39.5f)*.085f;
    float gap=altitude-bed;
    float steep=std::hypot(fields[12*(k+1)]-fields[12*(k-1)],
                           fields[12*(k+320)]-fields[12*(k-320)]);
    float shelf=std::clamp((bed-.06f)*3.f,0.f,1.f)*std::clamp((steep-.04f)*7.f,0.f,1.f);
    float attached=std::clamp((.52f-gap)*3.f,0.f,1.f);
    float wet=std::clamp((fields[12*k+1]-bed)/.36f,0.f,1.f);
    float local=.75f*fine+.25f*rho;
    // Preserve connected moving collars on side walls. A shallow column
    // above a steep bed can still be fed laterally at this elevation.
    float collar=0;
    if(!relief.empty() && steep>.045f && gap>-.12f && gap<.55f){
     float support=std::max(std::min(s(j-X),s(j+X)),std::min(s(j-1),s(j+1)))/16.f;
     float speed=std::hypot(fields[12*k+2],fields[12*k+3]);
     collar=std::clamp((support-42.f)/82.f,0.f,1.f)*std::clamp(speed*1.8f,0.f,1.f)
           *std::clamp((steep-.045f)*9.f,0.f,1.f);
     local+=collar*(.18f*(fine-rho)+.22f*(tile[j]-fine));
    }
    local*=1-.86f*shelf*attached*(1-.66f*wet)*(1-.74f*collar);
    if(!spill.empty()){
     float stream=.58f*spill[j]+.07f*(spill[j-1]+spill[j+1]+spill[j-X]+spill[j+X]+spill[j-P]+spill[j+P]);
     // Merge into a supported pool. Without any liquid neighbour a
     // splat crossing the iso threshold would form a stationary bead.
     float support=std::clamp((local-18.f)/74.f,0.f,1.f);
     local+=std::min(87.f+168.f*support-local,255.f-local)*
            (1-std::exp(-1.15f*stream));
     if(!falling.empty()){
      float rho=falling[j];
      // Isolated samples stay below the surface threshold. Clusters join the pool.
      local=std::max(local,std::min(255.f,113.f*rho+std::min(60.f,local)*std::min(1.f,2*rho)));
     }
    }
    rho+=t*t*(3-2*t)*(local-rho);
   }
   blend[x+y*2*X+z*4*P]=static_cast<unsigned char>(rho+.5f);
  }
  if(!detail.empty()){refinedWater(blend,relax);return;}
  if(!relief.empty()&&rockSdf.empty()){
   // A wall is not air. Extend supported fluid into a narrow solid band
   // before extracting the surface, so the edge meets the rock instead
   // of curling back into a disconnected vertical face.
   const auto old=blend;
   constexpr int stride=2*X,layer=4*P;
   for(int y=B+4;y<T-4;y++)for(int x=L+4;x<R-4;x++){
    float h=elevation(x*4,y*4,0);
    if(h<-.75f||h>.85f)continue;
    int top=std::clamp(int(h/.085f+39.5f),3,2*Z-4);
    int k=x+2+(y+2)*stride;
    float gx=elevation(x*4-2,y*4,h)-elevation(x*4+2,y*4,h);
    float gy=elevation(x*4,y*4-2,h)-elevation(x*4,y*4+2,h);
    float length=std::sqrt(gx*gx+gy*gy+.085f*.085f);
    int off=int(std::round(gx/length))+stride*int(std::round(gy/length))+layer*int(std::round(.085f/length));
    for(int z=top-2;z<=top+1;z++){
     int j=k+z*layer;
     float ghost=.68f*old[j+off]+.32f*old[j+2*off];
     float w=std::clamp((h-(z-39.5f)*.085f+.052f)/.095f,0.f,1.f);
     blend[j]=static_cast<unsigned char>(old[j]+w*std::max(0.f,ghost-old[j]));
    }
   }
  }
  density.swap(blend);
  water(relax,true);
  density.swap(blend);
 }
 void water(bool relax=false,bool fine=false){
  int scale=fine?2:1;
  const int X=coast::X*scale,Y=coast::Y*scale,Z=coast::Z*scale,P=X*Y,N=P*Z;
  center.resize(N);
  const int step[3]={1,X,P};
  constexpr int iso=102;
  const int off[8]={0,1,X,X+1,P,P+1,P+X,P+X+1};
  constexpr V axis[3]={{1,0,0},{0,1,0},{0,0,1}};
  std::vector<int> active;
  for(int z=0;z<Z-1;z++)for(int y=0;y<Y-1;y++)for(int x=0;x<X-1;x++){
   int i=x+y*X+z*P;
   int mask=0;
   for(int j=0;j<8;j++)if(density[i+off[j]]>iso)mask|=1<<j;
   if(!mask||mask==255)continue;
   V pos={},normal={};int edges=0;
   for(int a=0;a<3;a++)for(int k=0;k<8;k++){
    if(k&(1<<a))continue;
    int j=i+off[k];
    float f=density[j],g=density[j+step[a]];
    normal=normal+axis[a]*(f-g);
    if((f>iso)==(g>iso))continue;
    pos=pos+V{float(k&1),float((k>>1)&1),float(k>>2)}+axis[a]*((iso+.5f-f)/(g-f));
    edges++;
   }
   V origin=fine?V{x-162.f,y-122.f,z-39.5f}:V{x-80.75f,y-60.75f,z-19.5f};
   center[i]={(origin+pos*(1.f/edges))*(.17f/scale),normal,1};
   active.push_back(i);
  }
  // Relax along actual surface edges only. Nearby but disconnected
  // waterfalls must not be welded across a pocket of air.
  if(relax){
   struct Sum {V pos;float degree;};
   std::vector<Sum> acc(N);
   for(int pass=0;pass<(fine?3:2);pass++){
    for(int i:active)acc[i]={};
    for(int i:active){
     if(!(i%X)||!(i/X%Y)||i<P)continue;
     for(int a=0;a<3;a++){
      if((density[i]>iso)==(density[i+step[a]]>iso))continue;
      int b=step[(a+1)%3],c=step[(a+2)%3];
      int ring[]={i,i-b,i-b-c,i-c,i};
      for(int j=0;j<4;j++){
       int u=ring[j],v=ring[j+1];
       acc[u].pos=acc[u].pos+center[v].p;acc[u].degree++;
       acc[v].pos=acc[v].pos+center[u].p;acc[v].degree++;
      }
     }
    }
    for(int i:active)if(acc[i].degree>0){
     V delta=acc[i].pos*(1/acc[i].degree)-center[i].p;
     center[i].p=center[i].p+delta*(pass?.24f:.44f);
    }
   }
  }
  for(int i:active){
   if(!(i%X)||!(i/X%Y)||i<P)continue;
   for(int a=0;a<3;a++){
    if((density[i]>iso)==(density[i+step[a]]>iso))continue;
    int b=step[(a+1)%3],c=step[(a+2)%3];
    quad(center[i],center[i-b],center[i-b-c],center[i-c]);
   }
  }
 }
 void bead(V p,float r,float kind){
  constexpr V around[]={{1,0,0},{0,1,0},{-1,0,0},{0,-1,0},{1,0,0}};
  for(int j=0;j<4;j++){
   V a=around[j],b=around[j+1],up={0,0,1};
   float h=kind==2?1.48f:1.f;
   quad({p+a*r,a,kind},{p+up*(r*h),up,kind},{p+b*r,b,kind},{p-up*(r*h),up*(-1),kind});
  }
 }
 void shell(V p,V r,float angle,float kind,float phase=0,V velocity={}){
  float c=std::cos(angle),s=std::sin(angle);
  float reach=r.x*(1+phase);
  V extent={std::hypot(c*r.x,s*r.y)+std::abs(c)*(reach-r.x),
            std::hypot(s*r.x,c*r.y)+std::abs(s)*(reach-r.x),r.z*(kind==3?1.25f:1.f)};
  // A unit-determinant shear bends the launch axis toward the flow.
  float lean=kind==2?.72f*std::tanh(velocity.z)*std::tanh(velocity.x*c+velocity.y*s):0;
  extent.z+=std::abs(lean)*reach;
  V travel=velocity*(1.f/120.f); // half of the 1/60 s exposure
  extent=extent+V{std::abs(travel.x),std::abs(travel.y),std::abs(travel.z)};
  shells.push_back({p-extent,p+extent,p,r,c,s,kind,phase,travel,lean});
 }
 void aerosols(bool curved=false){
  shells.clear();
  for(size_t j=0;j<drops.size();++j){
   auto d=drops[j];
   float r=.014f*d.size;
   if(curved && !lips.empty() && lips[j].phase>0){
    float t=lips[j].phase;
    // Three overlapping lobes separate continuously until necks vanish.
    float phase=.46f+1.54f*t*t;
    float scale=r/std::cbrt(1+1.5f*phase-.125f*phase*phase*phase);
    float width=1.27f+1.18f*(1-t);
    float lateral=.59f+.41f*t;
    float yaw=lips[j].angle+.32f*std::sin(2.7f*d.size+1.4f*lips[j].angle)*(1-t);
    shell(d.p,{scale*width,scale*lateral,scale/(width*lateral)},yaw,2,phase,lips[j].velocity);
   }else if(curved && !lips.empty()){
    V velocity=lips[j].velocity;
    float stretch=1+.16f*std::min(4.f,std::abs(velocity.z));
    float thin=r/std::sqrt(stretch);
    shell(d.p,{thin,thin,r*stretch},std::atan2(velocity.y,velocity.x),2,0,velocity);
   }else if(curved)shell(d.p,{r,r,r*(1.12f+.34f*d.size)},0,2);
   else bead(d.p,r,2);
  }
  // Stable, stratified samples in aerated near-surface water.
  for(int i=0;i<320*240;i++){
   auto f=&fields[12*i];
   unsigned h=unsigned(i)*2654435761u;h^=h>>16;h*=2246822519u;
   if(f[1]-f[0]<.085f||f[5]<.08f||(h&255)>90*f[5])continue;
   V p={(i%320-160)*.085f+(.0003f*((h>>8)&255)-.038f),
        (i/320-120)*.085f+(.0003f*((h>>16)&255)-.038f),
        f[1]-.035f-.00015f*(h>>24)};
   if(!curved){bead(p,.005f+.006f*f[5],3);continue;}
   float size=((h>>10)&1023)/1023.f;
   float r=.003f+.009f*size*size;
   float strain=std::min(1.f,std::hypot(f[2],f[3])*.34f);
   float stretch=1+.42f*strain*size,wide=1+.13f*size;
   shell(p,{r*stretch,r*wide,r/(stretch*wide)},std::atan2(f[3],f[2]),3);
  }
 }
};
}
