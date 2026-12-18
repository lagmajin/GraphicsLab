#include "headland_flip.h"
#include <cuda_runtime.h>
#include <algorithm>
#include <cstdlib>
#include <cmath>
#include <cstdio>
#include <stdexcept>
#include <vector>
#include <fstream>
#include <cstring>

namespace {
constexpr int X=162,Y=122,Z=42, plane=X*Y, count=plane*Z;
constexpr int width=320,height=240, threads=256;
constexpr float dx=.17f, dt=1.f/90, sea=20.f;
__device__ constexpr int stride(int a){return a==0?1:a==1?X:plane;}
void check(cudaError_t e){if(e!=cudaSuccess) throw std::runtime_error(cudaGetErrorString(e));}
template<class T> struct Array {
    T* p=nullptr;
    void alloc(size_t n){check(cudaMalloc(&p,n*sizeof(T)));}
    ~Array(){cudaFree(p);}
};
struct Particle {float x[3],v[3];};
#include "headland_sdf.cuh"
struct Node {float m[3],w[3],density; int wet;};
struct Face {float old[3],u[3];};
struct Affine {float c[3][3];}; // velocity increment per local cell
struct Stencil {
    int base=0;
    float f[3];
    __device__ Stencil(const Particle& p,int axis){
        for(int a=0;a<3;a++){
            float x=p.x[a]-(axis==a?0:.5f);
            base+=int(x)*stride(a);
            f[a]=x-int(x);
        }
    }
    __device__ float derivative(int k,int axis)const{
        float d=(k&(1<<axis))?1.f:-1.f;
        for(int b=0;b<3;b++)if(b!=axis)d*=(k&(1<<b))?f[b]:1-f[b];
        return d;
    }
    __device__ float affine(int k,const float* row)const{
        float r=0;
        for(int b=0;b<3;b++)r+=row[b]*(((k>>b)&1)-f[b]);
        return r;
    }
    __device__ int corner(int k,float& w)const{
        w=(k&1?f[0]:1-f[0])*(k&2?f[1]:1-f[1])*(k&4?f[2]:1-f[2]);
        return base+(k&1)+X*((k>>1)&1)+plane*(k>>2);
    }
};
// Convert a fraction of the incident normal speed into wall run-up before
// pressure projection. A voxel still blocks penetration in gather().
__device__ void turnAtShore(Particle& p,const int* bottom,const float* bed,float* impacts){
    int x=int(p.x[0]),y=int(p.x[1]),j=x+y*X;
    if(x<3||x>=X-3||y<3||y>=Y-3||p.x[2]<sea-6)return;
    float u=p.v[0],v=p.v[1],w=p.v[2];
    int sx=u>=0?1:-1,sy=v>=0?1:-1;
    float ax=p.x[0]-x,ay=p.x[1]-y;
    float gapX=u>=0?1-ax:ax,gapY=v>=0?1-ay:ay;
    bool wallX=bottom[j+sx]>p.x[2] && gapX<.32f+fabsf(u)*dt/dx;
    bool wallY=bottom[j+sy*X]>p.x[2] && gapY<.32f+fabsf(v)*dt/dx;
    if(!wallX&&!wallY)return;
    // Use the continuous rock slope at the approaching face, rather than
    // an axis normal. The two flanks of a headland turn in opposite ways.
    int col=int(2*(p.x[0]-1))+(wallX?sx:0);
    int row=int(2*(p.x[1]-1))+(wallY?sy:0);
    int k=col+width*row;
    float nx=bed[k-2]-bed[k+2],ny=bed[k-2*width]-bed[k+2*width],nz=2*dx;
    float inv=rsqrtf(nx*nx+ny*ny+nz*nz);
    nx*=inv;ny*=inv;nz*=inv;
    float approach=-(nx*u+ny*v);
    float vn=approach-nz*w;
    if(approach<.3f||vn<=0||nz>.92f)return;
    // Record the peak before deflection and projection remove normal speed.
    if(impacts&&bed[k]>-.51f&&col>=80&&col<240&&row>=60&&row<180)
        atomicMax(reinterpret_cast<unsigned*>(impacts+k),__float_as_uint(vn*vn));
    float tx=u+vn*nx,ty=v+vn*ny,tz=w+vn*nz;
    // Divide the incident energy between along-wall and uphill motion.
    // Keep the sign of existing side flow; at normal incidence split the
    // footprint about the face centre. This is a subgrid closure, not a
    // second pressure impulse. Tangents are orthogonal to each other and n.
    float r=rsqrtf(nx*nx+ny*ny);
    float lx=-ny*r,ly=nx*r;
    float side=tx*lx+ty*ly, up=tz*r;
    float offset=(ax-.5f)*lx+(ay-.5f)*ly;
    float sign=side+.65f*offset>=0?1.f:-1.f;
    side=sign*sqrtf(side*side+.44f*vn*vn);
    up=copysignf(sqrtf(up*up+.31f*vn*vn),up);
    float a=__saturatef((approach-.3f)*1.4f);
    p.v[0]+=a*(side*lx-up*nz*ly+.18f*vn*nx-u);
    p.v[1]+=a*(side*ly+up*nz*lx+.18f*vn*ny-v);
    p.v[2]+=a*(up/r+.18f*vn*nz-w);
}
// A 2:1 MAC patch shares the global particles. Preserve the same
// cell-centre convention as the 320 x 240 terrain grid.
__device__ float localize(Particle& p){
    p.x[0]=2*p.x[0]-81; p.x[1]=2*p.x[1]-61; p.x[2]=2*p.x[2]-26;
    float margin=fminf(fminf(p.x[0],X-p.x[0]),fminf(p.x[1],Y-p.x[1]));
    margin=fminf(margin,fminf(p.x[2],Z-p.x[2]));
    return __saturatef((margin-2)*.16f);
}
__global__ void scatter(Particle* ps,int n,Node* grid,const int* bottom,const float* bed,bool local=false,float* impacts=nullptr,const int* flight=nullptr,const signed char* sdf=nullptr,const Affine* affine=nullptr,const unsigned char* mass=nullptr){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n)return;
    if(mass&&!mass[i])return;
    Particle p=ps[i];
    if(flight&&flight[i]>0)return;
    if(local && localize(p)<=0)return;
    if(bed&&!(sdf&&inBand(p.x[0],p.x[1],p.x[2]))){turnAtShore(p,bottom,bed,impacts);ps[i]=p;}
    atomicAdd(&grid[int(p.x[0])+X*int(p.x[1])+plane*int(p.x[2])].wet,1);
    for(int a=0;a<4;a++){
        Stencil stencil(p,a);
        for(int j=0;j<8;j++){
            float w;
            Node& c=grid[stencil.corner(j,w)];
            if(mass)w*=.5f*mass[i];
            if(a==3)atomicAdd(&c.density,w);
            else {
                float velocity=p.v[a];
                if(affine&&(!flight||flight[i]>=0))
                    velocity+=.55f*stencil.affine(j,affine[i].c[a]);
                atomicAdd(&c.m[a],velocity*w);
                atomicAdd(&c.w[a],w);
            }
        }
    }
}
__global__ void normalizeFaces(const Node* grid,Face* faces,const int* floorZ,
                              unsigned* mask,float t,float drive,bool crossing,bool local=false,const unsigned char* wall=nullptr){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count)return;
    int x=i%X,y=i/X%Y,z=i/plane;
    bool solid=wall?wall[i]:z<floorZ[i%plane]||z==Z-1;
    unsigned bits=0;
    Face f={};
    for(int a=0;a<3;a++){
        int s=stride(a);
        float v=grid[i].w[a]>1e-5f?grid[i].m[a]/grid[i].w[a]:0;
        f.old[a]=v;
        if(solid)continue;
        bool lo=wall?!wall[i-s]:a==2?z>floorZ[i%plane]:z>=floorZ[i%plane-s];
        bool hi=wall?!wall[i+s]:a==2?z<Z-2:z>=floorZ[i%plane+s];
        bits|=(unsigned(lo)+2*unsigned(hi))<<(2*a);
        if(!lo)continue;
        if(local){f.u[a]=v;continue;}
        if(a==2)v-=9.81f*dt;
        // Oscillating paddle region and a dissipative strip at the back.
        if(drive && x<22 && (a==0 || (crossing && a==1))){
            float phase=1.94f*t-.15f*(y-Y/2)*dx;
            float target=1.65f*sinf(phase)+.52f*sinf(3.21f*t+.39f*y*dx)
                         +.29f*sinf(4.1f*t-.65f*y*dx);
            if(crossing){
                // Oblique paddle components have the same nominal summed
                // squared amplitudes. Evaluate the two staggered face positions.
                float lateral=(y-Y/2+(a==0?.5f:0.f))*dx;
                float major=1.65f*sinf(1.94f*t-.15f*lateral);
                float cross=.52f*sinf(3.21f*t+.73f*(lateral+Y*dx*.5f));
                float shortWave=.29f*sinf(4.1f*t-1.05f*(lateral+Y*dx*.5f));
                target=a==0?.96f*major+.8f*cross+.8f*shortWave:
                            .28f*major-.6f*cross+.6f*shortWave;
                if(a==1)target*=__saturatef(min(y-1,Y-1-y)*.16f);
            }
            v+=dt*6*(1-x/22.f)*(drive*target-v);
        }
        f.u[a]=v*(1-dt*(.04f+3*__saturatef((x-X+19)/17.f)));
    }
    faces[i]=f;
    mask[i]=(local?grid[i].density>.40f:grid[i].wet>0)?bits:0;
}
// A disjoint horizontal face pair per checkerboard colour. Redirect a
// fraction of closing energy into the exposed upper face before projection.
// MAC weights are the same particle masses used in scatter.
__global__ void crossLift(const Node* grid,Face* faces,const unsigned* mask,int colour){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count-plane||!mask[i]||mask[i+plane]||!(mask[i]&32))return;
    int x=i%X,y=i/X%Y;
    if(x<6||x>=X-6||y<6||y>=Y-6||((x+y)&1)!=colour)return;
    float mz=grid[i+plane].w[2];
    if(mz<.12f)return;
    float energy=0;
    for(int a=0;a<2;a++){
        int j=i+stride(a);
        if(((mask[i]>>(2*a))&3)!=3)continue;
        float u=faces[i].u[a],v=faces[j].u[a],m=grid[i].w[a],n=grid[j].w[a];
        if(u<.10f||v>-.10f||m<.15f||n<.15f)continue;
        float impulse=.16f*fminf(m*u,-n*v);
        faces[i].u[a]-=impulse/m;faces[j].u[a]+=impulse/n;
        energy+=impulse*(2*(u-v)-impulse*(1/m+1/n));
    }
    if(energy>0){
        float& w=faces[i+plane].u[2];
        float k=fmaxf(0,w);
        w+=fminf(.24f,sqrtf(k*k+.64f*energy/mz)-k);
    }
}
// Local staggered circulation. A nonzero edge requires all four incident
// cells and all four faces to carry liquid. No loops across air or rock.
struct Spin {float value[3];};
__device__ float circulation(const Face* f,int i,int a,int b){
    return (f[i].u[b]-f[i-stride(a)].u[b])-(f[i].u[a]-f[i-stride(b)].u[a]);
}
__global__ void edgeSpin(const Face* f,const unsigned* mask,const Node* grid,Spin* spin){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count)return;
    Spin out={};
    int x=i%X,y=i/X%Y,z=i/plane;
    if(mask[i]&&x>4&&x<X-4&&y>4&&y<Y-4&&z>2&&z<Z-3){
        for(int c=0;c<3;c++){
            int a=(c+1)%3,b=(c+2)%3,A=stride(a),B=stride(b),C=stride(c);
            if(!mask[i-A]||!mask[i-B]||!mask[i-A-B])continue;
            float mass=fminf(fminf(grid[i].w[a],grid[i-B].w[a]),fminf(grid[i].w[b],grid[i-A].w[b]));
            if(mass<.15f)continue;
            float w=circulation(f,i,a,b);
            // Require an aligned neighbour along the vortex axis. Reject
            // isolated particle noise and alternating signs instead of amplifying them.
            float same=0;
            for(int j=i-C;j<=i+C;j+=2*C){
                if(!mask[j]||!mask[j-A]||!mask[j-B]||!mask[j-A-B])continue;
                float v=circulation(f,j,a,b);
                if(w*v>0)same=fmaxf(same,fabsf(v));
            }
            float limited=fminf(.64f,fminf(fabsf(w),same));
            out.value[c]=copysignf(.044f*limited*__saturatef(2*mass-.3f),w);
        }
    }
    spin[i]=out;
}
// Adjoint of the edge difference above. Each edge sends equal and opposite
// increments to parallel faces, giving zero net cell divergence before rounding.
__global__ void addSpin(Face* f,const Spin* spin){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count-plane||i%X==X-1||i/X%Y==Y-1)return;
    for(int a=0;a<3;a++){
        int b=(a+1)%3,c=(a+2)%3;
        f[i].u[a]+=(spin[i+stride(b)].value[c]-spin[i].value[c])
                  -(spin[i+stride(c)].value[b]-spin[i].value[b]);
    }
}
__global__ void packVelocity(const Face* f,const unsigned* mask,short* xyz){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count)return;
    for(int a=0;a<3;a++)xyz[3*i+a]=mask[i]?short(__float2int_rn(fminf(32767.f,fmaxf(-32767.f,1000*f[i].u[a])))):-32768;
}
// Air inventory is transported between wet neighbours in all three axes.
// The donor limiter bounds total outgoing inventory even during a fast impact.
__device__ float airRate(const Face* f,int i,int a){
    return (f[i].u[a]+(a==2?.16f:0.f))*(dt/.085f);
}
__global__ void limitAir(const Face* f,const unsigned* wet,const float* air,float* donor){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count)return;
    donor[i]=0;
    if(!wet[i])return;
    float out=0;
    for(int a=0;a<3;a++){
        int s=stride(a);
        if(wet[i-s])out+=fmaxf(0,-airRate(f,i,a));
        if(wet[i+s])out+=fmaxf(0,airRate(f,i+s,a));
    }
    donor[i]=air[i]/fmaxf(1.f,out);
}
__global__ void moveAir(const Face* f,const unsigned* wet,const float* air,const float* donor,
                        float* next,const ShoreState* shore){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count)return;
    if(!wet[i]){next[i]=0;return;}
    float value=air[i];
    for(int a=0;a<3;a++){
        int s=stride(a);
        float lo=airRate(f,i,a),hi=airRate(f,i+s,a);
        if(wet[i-s])value+=lo*(lo>0?donor[i-s]:donor[i]);
        if(wet[i+s])value-=hi*(hi>0?donor[i]:donor[i+s]);
    }
    if(shore){
        value*=.996f;
        if(!wet[i+plane]&&(wet[i]&32)){
            int k=i%X+79+width*(i/X%Y+59);
            float entry=__saturatef(-f[i].u[2]-.22f);
            value=.94f*value+.12f*entry*shore[k].air+.08f*__saturatef(shore[k].landing);
        }
    }
    next[i]=fminf(2.f,fmaxf(0.f,value));
}
__global__ void packAir(const float* air,unsigned char* bytes){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<count)bytes[i]=static_cast<unsigned char>(255*__saturatef(air[i])+.5f);
}
__device__ float flux(int i,const Face* faces,const Node* grid,float rest=8){
    float d=-.18f*__saturatef(grid[i].density/rest-1.03f);
    for(int a=0;a<3;a++)d+=faces[i+stride(a)].u[a]-faces[i].u[a];
    return d;
}
// Red/black SOR on MAC faces. Air has zero pressure, solid flux stays zero.
__global__ void project(Face* faces,const unsigned* mask,const Node* grid,int parity,float* pressure,float rest=8){
    int i=2*(blockIdx.x*blockDim.x+threadIdx.x);
    if(i>=count)return;
    i+=(i/X%Y+i/plane+parity)&1;
    unsigned bits=mask[i];
    if(!bits)return;
    float dp=1.55f*flux(i,faces,grid,rest)/__popc(bits);
    if(pressure)pressure[i]+=dp;
    for(int a=0;a<3;a++){
        if(bits&(1u<<(2*a)))faces[i].u[a]+=dp;
        if(bits&(2u<<(2*a)))faces[i+stride(a)].u[a]-=dp;
    }
}
// Positive compressive projection pressure at lateral solid faces. Ignore tank walls.
__global__ void wallPeaks(const unsigned* mask,const float* pressure,float* columns){
    int j=blockIdx.x*blockDim.x+threadIdx.x;
    if(j>=plane)return;
    float peak=0;
    if(j%X>1 && j%X<X-2 && j/X>1 && j/X<Y-2){
        for(int i=j;i<count;i+=plane){
            unsigned bits=mask[i];
            if(bits && (bits&15)!=15)peak=fmaxf(peak,-pressure[i]);
        }
    }
    columns[j]=peak*(1025.f*dx/dt);
}
__global__ void measure(const Face* f,const unsigned* mask,const Node* grid,float* norm){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<count&&mask[i]){float d=flux(i,f,grid);atomicAdd(norm,d*d);}
}

__device__ float contact(float x,float y,const int* floorZ,const int* fineBed){
    float coarse=floorZ[int(x)+X*int(y)];
    if(!fineBed)return coarse;
    float u=2*x-81,v=2*y-61;
    float w=__saturatef((fminf(fminf(u,X-u),fminf(v,Y-v))-3)*.16f);
    if(w<=0||coarse<=14)return coarse;
    float fine=13+.5f*fineBed[int(u)+X*int(v)];
    return coarse+w*(fine-coarse);
}
// Local collision surface in coarse cell units. Use the same diagonal as
// Mesh::carved; the particle grid origin is offset from the terrain vertices.
struct BedHit {float h,gx,gy;};
__device__ BedHit shelfAt(float x,float y,const float* shelf){
    float u=fminf(639.999f,fmaxf(0.f,(x-41.25f)*8));
    float v=fminf(479.999f,fmaxf(0.f,(y-31.25f)*8));
    int k=int(u)+641*int(v);u-=int(u);v-=int(v);
    float a=shelf[k],b=shelf[k+1],c=shelf[k+642],d=shelf[k+641];
    float gx,gy,h;
    if(fabsf(a-c)<=fabsf(b-d)){
        gx=u>=v?b-a:c-d;gy=u>=v?c-b:d-a;
        h=a+gx*u+gy*v;
    }else if(u+v<=1){
        gx=b-a;gy=d-a;h=a+gx*u+gy*v;
    }else{
        gx=c-d;gy=c-b;h=c+gx*(u-1)+gy*(v-1);
    }
    return {sea+h/dx,gx*8/dx,gy*8/dx};
}
// Bin only the near-wall layer. Both endpoints use the same pre-gather
// velocity and support radius, so each pair contributes opposing impulses.
__global__ void binShelf(const Particle* ps,int n,const float* shelf,int* heads,int* links){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n)return;
    Particle q=ps[i];
    links[i]=-2;
    if(localize(q)<=0)return;
    float h=shelfAt(ps[i].x[0],ps[i].x[1],shelf).h;
    if(h<sea-5 || ps[i].x[2]>h+2.2f)return;
    int cell=int(q.x[0])+X*int(q.x[1])+plane*int(q.x[2]);
    links[i]=atomicExch(heads+cell,i);
}
// Coarse-grained liquid bridge. Separation competes with the capillary
// velocity scale. Both endpoints see the same tensile force and rupture.
__device__ float bridge(float r,float separating,float exposure){
    constexpr float sigma=.072f,rho=1000.f;
    float neck=__saturatef((.78f-r)/.28f);
    float radius=.003f+.012f*neck;
    float weber=rho*radius*separating*separating/sigma;
    if(r<=.42f||neck<=0||(separating>0&&weber>=4))return 0;
    float capillary=2*3.14159265f*radius*sigma;
    float parcelMass=rho*.085f*.085f*.085f;
    return exposure*neck*__saturatef((r-.42f)*12)*capillary*dt/parcelMass;
}
__global__ void shelfPairs(const Particle* ps,int n,const float* shelf,const int* heads,const int* links,float3* kick,const int* flight,const signed char* sdf,float3* shift,const Node* fine,bool tension,const unsigned char* mass){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n||links[i]==-2||(flight&&flight[i]>0))return;
    Particle p=ps[i],q=p;
    localize(q);
    int cell=int(q.x[0])+X*int(q.x[1])+plane*int(q.x[2]);
    float3 sum={},move={};
    float freeLayer=shift?__saturatef(1.2f-fine[cell+plane].density):0;
    int span=tension?2:1;
    for(int z=-span;z<=span;z++)for(int y=-span;y<=span;y++)for(int x=-span;x<=span;x++){
        for(int j=heads[cell+x+X*y+plane*z];j>=0;j=links[j]){
            if(flight&&flight[j]>0)continue;
            Particle b=ps[j];
            float a=p.x[0]-b.x[0],d=p.x[1]-b.x[1],c=p.x[2]-b.x[2];
            float r2=a*a+d*d+c*c;
            if(r2>=(tension?.78f*.78f:.25f)||r2<1e-10f)continue;
            if(sdf&&inBand(p.x[0],p.x[1],p.x[2])){
                if(phi(sdf,p.x[0]-.5f*a,p.x[1]-.5f*d,p.x[2]-.5f*c)<0)continue;
            }else if(shelfAt(.5f*(p.x[0]+b.x[0]),.5f*(p.x[1]+b.x[1]),shelf).h>.5f*(p.x[2]+b.x[2]))continue;
            float r=sqrtf(r2),w=fmaxf(0,1-2*r);
            if(shift&&freeLayer>0&&r<.46f){
                // Redistribute crowded samples towards sparse parts of an
                // exposed layer. Never change the number or mass of parcels.
                float ds=freeLayer*(.46f-r)*.037f/r;
                move.x+=a*ds;move.y+=d*ds;move.z+=c*ds;
            }
            float closing=((b.v[0]-p.v[0])*a+(b.v[1]-p.v[1])*d+(b.v[2]-p.v[2])*c)/r;
            float impulse=w*(.14f*fmaxf(0.f,closing)+.12f*fmaxf(0.f,w-.25f))/r;
            if(tension){
                int neighbor=cell+x+X*y+plane*z;
                float other=__saturatef(1.2f-fine[neighbor+plane].density);
                impulse-=bridge(r,-closing,fminf(other,freeLayer))/r;
            }
            if(mass)impulse*=.5f*mass[j];
            sum.x+=impulse*a;sum.y+=impulse*d;sum.z+=impulse*c;
        }
    }
    kick[i]=sum;
    if(shift){
        if(inBand(p.x[0],p.x[1],p.x[2])&&phi(sdf,p.x[0],p.x[1],p.x[2])<.5f){
            float3 n=bandNormal(sdf,p.x[0],p.x[1],p.x[2]);
            float normal=n.x*move.x+n.y*move.y+n.z*move.z;
            move.x-=n.x*normal;move.y-=n.y*normal;move.z-=n.z*normal;
        }else move.z=0;
        float scale=rsqrtf(fmaxf(1.f,10000*(move.x*move.x+move.y*move.y+move.z*move.z)));
        shift[i]=make_float3(move.x*scale,move.y*scale,move.z*scale);
    }
}
__device__ bool shelfStep(Particle& p,const float* shelf,int* error,float* impacts,const signed char* sdf){
    float x=p.x[0],y=p.x[1],z=p.x[2];
    if(x<42||x>120.5f||y<32||y>90.5f)return false;
    if(sdf&&inBand(x,y,z)){
        if(phi(sdf,x,y,z)<-.001f){
            // Initial lattice is seeded against the coarse floor. Find the
            // first free sample above an embedded seed, not the highest roof.
            for(int k=0;k<112&&phi(sdf,x,y,z)<0&&z<28.85f;k++)z+=.0625f;
            p.x[2]=z;
            if(z>=28.85f)p.x[2]=fmaxf(z,shelfAt(x,y,shelf).h+.002f);
        }
        if(inBand(x,y,p.x[2])){moveBand(p,sdf,impacts,error);return true;}
        z=p.x[2];
    }
    constexpr float skin=.002f;
    auto ground=shelfAt(x,y,shelf);
    z=fmaxf(z,ground.h+skin);
    float u=p.v[0],v=p.v[1],w=p.v[2];
    // Progress at most half a fine cell along a substep. Locate the
    // first contact, then keep the tangential component on the next step.
    float speed=sqrtf(u*u+v*v+w*w);
    int steps=max(1,int(ceilf(16*speed*dt/dx)));
    float step=dt/(dx*steps);
    for(int j=0;j<steps;j++){
        float a=x+step*u,b=y+step*v,c=z+step*w;
        auto hit=shelfAt(a,b,shelf);
        if(c<hit.h+skin){
            float lo=0,hi=1;
            for(int k=0;k<5;k++){
                float t=.5f*(lo+hi);
                auto q=shelfAt(x+t*step*u,y+t*step*v,shelf);
                if(z+t*step*w>=q.h+skin)lo=t;else{hi=t;hit=q;}
            }
            float impulse=fmaxf(0,hit.gx*u+hit.gy*v-w)/(1+hit.gx*hit.gx+hit.gy*hit.gy);
            float vn2=impulse*impulse*(1+hit.gx*hit.gx+hit.gy*hit.gy);
            if(impacts && vn2>.09f && hit.h>sea-3){
                int ix=int(2*(x+lo*step*u)-2),iy=int(2*(y+lo*step*v)-2);
                if(unsigned(ix)<width&&unsigned(iy)<height)atomicMax(reinterpret_cast<unsigned*>(impacts+ix+width*iy),__float_as_uint(vn2));
            }
            x+=lo*step*u;y+=lo*step*v;z+=lo*step*w;
            u-=impulse*hit.gx;v-=impulse*hit.gy;w+=impulse;
            a=x+(1-lo)*step*u;b=y+(1-lo)*step*v;c=z+(1-lo)*step*w;
            auto next=shelfAt(a,b,shelf);
            if(next.h+skin>c+.006f){a=x;b=y;c=z;}
            else c=fmaxf(c,next.h+skin);
        }
        x=a;y=b;z=c;
    }
    if(z>Z-1.001f){z=Z-1.001f;w=0;}
    if(!isfinite(x+y+z+u+v+w)||z<shelfAt(x,y,shelf).h-.0001f){
        atomicExch(error,2);return true;
    }
    p={{x,y,z},{u,v,w}};
    return true;
}
// The thin layer meters departure. Each ticket transfers a real FLIP
// parcel, not a second copy of the water already represented on the grid.
constexpr float parcelM3=dx*dx*dx/8;
__global__ void meter(const float* q,float* held,int* tickets,const float* bed){
    int k=blockIdx.x*blockDim.x+threadIdx.x;
    if(k>=width*height)return;
    tickets[k]=0;
    if(k%width<87||k%width>233||k/width<67||k/width>173||bed[k]<.075f||q[k]<.00025f){
        held[k]=0;return;
    }
    float fall=fmaxf(fmaxf(bed[k]-bed[k-1],bed[k]-bed[k+1]),
                     fmaxf(bed[k]-bed[k-width],bed[k]-bed[k+width]));
    if(fall<.075f)return;
    held[k]=fminf(1.25f,held[k]+q[k]*.085f/(30*parcelM3));
    tickets[k]=int(2*held[k]);
}
__global__ void depart(Particle* ps,int n,const float* shelf,const Node* fine,
                       int* flight,int* tickets,float* held,ReturnStats* totals,const unsigned char* mass){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n||flight[i]!=0||(mass&&!mass[i]))return;
    Particle p=ps[i],q=p;
    if(localize(q)<.5f)return;
    int k=int(2*p.x[0]-1.5f)+width*int(2*p.x[1]-1.5f);
    int cost=mass?int(mass[i]):2;
    if(atomicAdd(tickets+k,0)<cost)return;
    auto g=shelfAt(p.x[0],p.x[1],shelf);
    float gap=p.x[2]-g.h;
    if(gap<-.01f||gap>1.05f||p.v[2]>.48f)return;
    int j=int(q.x[0])+X*int(q.x[1])+plane*int(q.x[2]);
    if(fine[j+plane].density>.55f)return;
    float nx=shelfAt(p.x[0]-.5f,p.x[1],shelf).h-shelfAt(p.x[0]+.5f,p.x[1],shelf).h;
    float ny=shelfAt(p.x[0],p.x[1]-.5f,shelf).h-shelfAt(p.x[0],p.x[1]+.5f,shelf).h;
    float slope=hypotf(nx,ny);
    if(slope<.32f)return;
    nx/=slope;ny/=slope;
    float outward=p.v[0]*nx+p.v[1]*ny;
    if(outward<-.12f)return;
    int old=atomicAdd(tickets+k,0);
    while(old>=cost){
        int prior=atomicCAS(tickets+k,old,old-cost);
        if(prior==old)break;
        old=prior;
    }
    if(old<cost)return;
    atomicAdd(held+k,-.5f*cost);
    // Convert available downhill potential gradually through gravity.
    // Do not prescribe an extra kick at detachment.
    flight[i]=1;
    atomicAdd(&totals->launched,1);
}
// Only detached parcels are integrated here. They are absent from both
// pressure grids until contact; their unchanged indices own their mass.
__global__ void fallStep(Particle* ps,int n,int* flight,const Node* fine,const float* shelf,
                         ReturnCell* hits,ReturnStats* totals,int* error,const signed char* sdf,const unsigned char* mass){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n||flight[i]<=0)return;
    int age=flight[i]++;
    Particle p=ps[i];
    p.v[2]-=9.81f*dt;

    if(!shelfStep(p,shelf,error,nullptr,sdf)){flight[i]=-3;atomicAdd(&totals->expired,1);return;}
    ps[i]=p;
    Particle q=p;
    if(localize(q)<.2f||age>=60){flight[i]=-3;atomicAdd(&totals->expired,1);return;}
    int j=int(q.x[0])+X*int(q.x[1])+plane*int(q.x[2]);
    float gap=p.x[2]-shelfAt(p.x[0],p.x[1],shelf).h;
    bool wet=fine[j].density>.34f||fine[j-plane].density>.48f;
    if(age>=3&&wet&&p.v[2]<-.30f&&gap>.16f){
        // Re-entry is resolved by the next common P2G and pressure solve.
        int k=int(2*p.x[0]-1.5f)+width*int(2*p.x[1]-1.5f);
        float down=-p.v[2],weight=mass?.5f*mass[i]:1.f;
        atomicAdd(&hits[k].down,down*weight);
        atomicAdd(&hits[k].count,weight);
        atomicAdd(&hits[k].energy,.5f*down*down*weight);
        atomicAdd(&totals->entrySpeed,down);
        atomicAdd(&totals->landed,1);
        flight[i]=-9;
    }else if(age>=9&&gap<.015f&&hypotf(p.v[0],p.v[1])<.16f){
        flight[i]=-3;atomicAdd(&totals->rock,1);
    }
}
__global__ void countFlight(int n,const int* flight,ReturnStats* totals,const Particle* ps,FlightSample* samples,const unsigned char* mass,unsigned char* weights){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<n&&flight[i]>0){
        int j=atomicAdd(&totals->flying,1);
        if(samples){
            if(weights)weights[j]=mass[i];
            Particle q=ps[i];localize(q);
            for(int a=0;a<3;a++){samples[j].x[a]=q.x[a]-.5f;samples[j].v[a]=q.v[a];}
        }
    }
}
__global__ void gather(Particle* ps,int n,const Face* faces,const int* floorZ,int* error,const Face* patch,const int* fineBed,const float* shelf,const int* links,const float3* kick,float* impacts,const Node* fine,int* flight,const ShoreState* shore,const signed char* sdf,Affine* affine,const float3* shift,const unsigned char* mass){
    if(mass){int id=blockIdx.x*blockDim.x+threadIdx.x;if(id>=n||!mass[id])return;}
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n)return;
    if(flight&&flight[i]>0)return;
    if(flight&&flight[i]<0)++flight[i];
    Particle p=ps[i];
    for(int a=0;a<3;a++){
        Stencil stencil(p,a);
        float pic=0,delta=0;
        for(int k=0;k<8;k++){
            float w;
            const Face& f=faces[stencil.corner(k,w)];
            pic+=w*f.u[a];
            delta+=w*(f.u[a]-f.old[a]);
        }
        float blend=.04f;
        if(shore&&links[i]!=-2){
            int k=int(2*p.x[0]-1.5f)+width*int(2*p.x[1]-1.5f);
            // PIC damps unresolved shear. Extra damping is limited to
            // a near-bottom band; landing parcels share more momentum.
            auto g=shelfAt(p.x[0],p.x[1],shelf);
            float contact=__saturatef(1-(p.x[2]-g.h)/.85f);
            blend+=fminf(.16f,shore[k].eddy*dt/(.085f*.085f));
            if(a<2)p.v[a]/=1+dt*contact*shore[k].drag;
        }
        if(flight&&flight[i]==-8)blend=.48f;
        float v=(1-blend)*(p.v[a]+delta)+blend*pic;
        if(!isfinite(v)){atomicExch(error,1);return;}
        p.v[a]=fminf(7.f,fmaxf(-7.f,v));
    }
    if(patch){
        Particle q=p;
        float mix=localize(q);
        if(affine&&mix==0)affine[i]={};
        if(mix>0){
            for(int a=0;a<3;a++){
                Stencil st(q,a);
                float delta=0,pic=0,grad[3]={};
                for(int k=0;k<8;k++){
                    float w;
                    const Face& f=patch[st.corner(k,w)];
                    delta+=w*(f.u[a]-f.old[a]);
                    if(affine){
                        pic+=w*f.u[a];
                        for(int b=0;b<3;b++)grad[b]+=st.derivative(k,b)*f.u[a];
                    }
                }
                if(!isfinite(delta)){atomicExch(error,1);return;}
                p.v[a]+=mix*.52f*fminf(1.6f,fmaxf(-1.6f,delta));
                if(affine){
                    // Limited local APIC/FLIP blend. Retain the global gravity step.
                    float sq=grad[0]*grad[0]+grad[1]*grad[1]+grad[2]*grad[2];
                    float limit=mix*rsqrtf(fmaxf(1.f,sq*4));
                    for(int b=0;b<3;b++)affine[i].c[a][b]=limit*grad[b];
                    p.v[a]+=.055f*mix*(pic-(a==2?9.81f*dt:0.f)-p.v[a]);
                }
                p.v[a]=fminf(7.f,fmaxf(-7.f,p.v[a]));
            }
        }
    }
    if(shelf&&links[i]!=-2){
        // In a shallow, exposed wall film both voxel projections can
        // remove sliding velocity. Blend only tangent loss toward a free
        // gravity step; leave the projected normal and deep pools alone.
        Particle q=ps[i];
        auto g=shelfAt(q.x[0],q.x[1],shelf);
        float slope=g.gx*g.gx+g.gy*g.gy;
        if(sdf&&inBand(q.x[0],q.x[1],q.x[2]))slope=0;
        float nearWall=__saturatef(1-(q.x[2]-g.h)/(.8f*sqrtf(1+slope)));
        float mix=localize(q);
        int above=int(q.x[0])+X*int(q.x[1])+plane*(1+int(q.x[2]));
        float exposed=__saturatef((.72f-fine[above].density)*1.65f);
        float blend=.68f*nearWall*exposed*mix*__saturatef((slope-.09f)*2.f);
        float a=q.v[0]-p.v[0],b=q.v[1]-p.v[1],c=q.v[2]-9.81f*dt-p.v[2];
        float d=(c-g.gx*a-g.gy*b)/(1+slope);
        a+=g.gx*d;b+=g.gy*d;c-=d;
        blend*=rsqrtf(fmaxf(1.f,16*(a*a+b*b+c*c)));
        p.v[0]+=blend*a;p.v[1]+=blend*b;p.v[2]+=blend*c;
        float3 k=kick[i];
        float gain=rsqrtf(fmaxf(1.f,4*(k.x*k.x+k.y*k.y+k.z*k.z)));
        p.v[0]+=gain*k.x;p.v[1]+=gain*k.y;p.v[2]+=gain*k.z;
    }
    if(shift&&links[i]!=-2&&inBand(p.x[0],p.x[1],p.x[2])){
        float3 d=shift[i];
        float x=p.x[0]+d.x,y=p.x[1]+d.y,z=p.x[2]+d.z;
        if(phi(sdf,x,y,z)>.0125f){p.x[0]=x;p.x[1]=y;p.x[2]=z;}
    }
    if(shelf&&shelfStep(p,shelf,error,impacts,sdf)){ps[i]=p;return;}
    // Axis-split collision with voxel walls. Never push a particle up
    // through a cliff when it approaches a vertical step from the sea.
    for(int a=0;a<3;a++){
        float x=p.x[a]+dt/dx*p.v[a];
        float limit=(a==0?X:a==1?Y:Z)-1.001f;
        if(a==2){
            float bottom=contact(p.x[0],p.x[1],floorZ,fineBed);
            p.x[a]=fmaxf(bottom+.001f,fminf(limit,x));
            if(x!=p.x[a])p.v[a]=0;
        }else{
            float next=fminf(limit,fmaxf(1.001f,x));
            if(contact(a==0?next:p.x[0],a==1?next:p.x[1],floorZ,fineBed)>p.x[2])p.v[a]=0;
            else {p.x[a]=next;if(x!=next)p.v[a]=0;}
        }
    }
    ps[i]=p;
}
// Extract the connected bulk surface; isolated spray does not lift an entire column.
__global__ void columns(const Node* grid,const Face* f,const int* floorZ,FlipSurface* out){
    int j=blockIdx.x*blockDim.x+threadIdx.x;
    if(j>=plane)return;
    FlipSurface s={-10,0,0,0};
    for(int z=Z-2;z>=floorZ[j];--z){
        int i=j+plane*z;
        float m=grid[i].density;
        if(m<3.2f)continue;
        if(z>floorZ[j]&&grid[i-plane].density<2)continue;
        float next=grid[i+plane].density;
        float h=z+.5f+__saturatef((m-3.2f)/fmaxf(.001f,m-next));
        s={(h-sea)*dx,f[i].u[0],f[i].u[1],f[i].u[2]};
        break;
    }
    // Recover a partial bottom cell only when supported by actual parcels.
    // A single isolated particle cannot generate a sheet on a dry cliff.
    if(s.z<-9 && floorZ[j]<Z-1){
        int i=j+plane*floorZ[j];
        if(grid[i].wet>=2){
            s.film=dx*.125f*fminf(4.f,grid[i].density);
            s.u=f[i].u[0];s.v=f[i].u[1];s.vertical=f[i].u[2];
        }
    }
    out[j]=s;
}
__global__ void probeColumns(const Node* grid,const int* floorZ,const FlipSurface* in,FlipProbe* out){
    int j=blockIdx.x*blockDim.x+threadIdx.x;
    if(j>=plane)return;
    FlipProbe p={(floorZ[j]-sea)*dx,0,0,in[j].z,0};
    p.film=in[j].film;
    bool gap=false;
    for(int i=j+plane*floorZ[j];i<count;i+=plane){
        if(grid[i].density<1)gap=true;
        if(gap&&grid[i].density>=2&&grid[i].wet>=2)p.detached=(i/plane+.5f-sea)*dx-p.bed;
        p.particles+=grid[i].wet;
        p.density=fmaxf(p.density,grid[i].density);
        p.momentum+=grid[i].m[0];
    }
    out[j]=p;
}
__global__ void display(const FlipSurface* in,FlipSurface* out,const int* floorZ,const float* bed){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=width*height)return;
    float x=1+(i%width-.5f)*.5f,y=1+(i/width-.5f)*.5f;
    float sum=0;
    FlipSurface s={},thin={};
    for(int j=int(y);j<=int(y)+1;j++)for(int k=int(x);k<=int(x)+1;k++){
        FlipSurface v=in[j*X+k];
        float w=(1-fabsf(x-k))*(1-fabsf(y-j));
        if(v.film>0){
            float bottom=(floorZ[j*X+k]-sea)*dx;
            // Fade at the voxel boundary instead of draping water up a wall.
            float support=__saturatef(1.f-fabsf(bottom-bed[i])/dx);
            thin.film+=w*support*v.film;thin.u+=w*support*v.u;thin.v+=w*support*v.v;
        }
        if(v.z<-9)continue;
        sum+=w;s.z+=w*v.z;s.u+=w*v.u;s.v+=w*v.v;s.vertical+=w*v.vertical;
    }
    if(sum>.1f)out[i]={s.z/sum,s.u/sum,s.v/sum,s.vertical/sum};
    else out[i]={-10,thin.u,thin.v,0,thin.film};
}
// Resolve the display columns directly from the local projection. Average
// neighbouring parcels only on the same side of a cliff, to avoid carrying
// the water level of a higher shelf across a dry slot.
__global__ void fineColumns(const Node* grid,const Face* f,const int* floorZ,
                            const float* bed,FlipSurface* out){
    int j=blockIdx.x*blockDim.x+threadIdx.x;
    if(j>=plane)return;
    int x=j%X,y=j/X;
    int margin=min(min(x,X-1-x),min(y,Y-1-y));
    if(margin<=4)return;
    int k=x+79+(y+59)*width;
    float blend=__saturatef((margin-4)/9.f);
    FlipSurface old=out[k];
    if(old.z>1.86f)return;
    float top=-10;
    FlipSurface v={};
    for(int z=Z-3;z>=floorZ[j];--z){
        int i=j+z*plane;
        float mass=0,below=0,above=0,total=0;
        for(int s=-1;s<=1;s++)for(int t=-1;t<=1;t++){
            int q=s+t*X;
            if(abs(floorZ[j+q]-floorZ[j])>1)continue;
            float w=(s?1.f:2.f)*(t?1.f:2.f);
            total+=w;mass+=w*grid[i+q].density;
            below+=w*grid[i+q-plane].density;
            above+=w*grid[i+q+plane].density;
        }
        if(mass<.38f*total || (z>floorZ[j] && below<.24f*total))continue;
        top=(z+.5f+__saturatef((mass-.38f*total)/fmaxf(.001f,mass-above))-14)*.085f;
        v={top,f[i].u[0],f[i].u[1],f[i].u[2],0};
        break;
    }
    if(top<-9 && floorZ[j]>2){
        int i=j+plane*floorZ[j];
        v.film=.0425f*__saturatef(grid[i].density*1.75f);
    }
    float h0=fmaxf(old.film,old.z-bed[k]);
    float h1=fmaxf(v.film,top-bed[k]);
    float depth=h0+blend*(h1-h0);
    out[k]={bed[k]+depth,old.u+blend*(v.u-old.u),old.v+blend*(v.v-old.v),
            old.vertical+blend*(v.vertical-old.vertical),0};
}
#include "headland_adapt.cuh"
int blocks(int n){return (n+threads-1)/threads;}
} // namespace

struct HeadlandFlip::State{
    Array<Particle> ps;
    Array<Affine> affine;
    Array<unsigned char> mass;
    Array<int> queue,freeSlots,second;
    Array<AdaptStats> stats;
    Array<float> surfaceMass;
    Array<unsigned char> surfaceBytes;
    int original=0;
    Array<Node> grid,fine;
    Array<Face> patch;
    Array<Spin> spin;
    Array<float> air,donor,nextAir;
    Array<unsigned char> packedAir;
    int mode=0;
    Array<signed char> sdf;
    Array<unsigned char> coarseWall,fineWall;
    Array<int> below;
    Array<short> velocity;
    Array<int> fineBed,heads,links;
    Array<float3> kick,shift;
    Array<float> impacts,discharge,held;
    Array<FlightSample> samples;
    Array<unsigned char> weights;
    Array<int> flight,tickets;
    Array<ReturnCell> hits;
    Array<ShoreState> shore;
    Array<ReturnStats> totals;
    Array<unsigned> fineMask;
    Array<Face> faces;
    Array<unsigned> mask;
    Array<int> floorZ,error;
    Array<FlipSurface> surface,output;
    Array<float> norms,bed,pressure,wall,shelf;
    Array<unsigned char> volume;
    Array<FlipProbe> probes;
    int exchange=0;
    bool deflect=true,crossing=true;
    float gain;
    int n;
};
HeadlandFlip::~HeadlandFlip()=default;
namespace {
__global__ void packDensity(const Node* grid,unsigned char* dst,float scale){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<count)dst[i]=static_cast<unsigned char>(fminf(255.f,scale*grid[i].density+.5f));
}
}
void HeadlandFlip::density(unsigned char* voxels,bool local){
    auto& s=*state;
    if(!s.volume.p)s.volume.alloc(count);
    packDensity<<<blocks(count),threads>>>(local?s.fine.p:s.grid.p,s.volume.p,local?255.f:32.f);
    check(cudaMemcpy(voxels,s.volume.p,count,cudaMemcpyDeviceToHost));
}
HeadlandFlip::HeadlandFlip(const float* bed,float gain,int tideLayers,const float* shelf):state(new State){
    auto& s=*state;
    s.gain=gain;
    if(shelf){
        const char* stage=std::getenv("HEADLAND_EXCHANGE");
        s.exchange=stage?std::atoi(stage):3;
        if(s.exchange<0||s.exchange>3)throw std::runtime_error("exchange stage");
        s.shelf.alloc(641*481);
        check(cudaMemcpy(s.shelf.p,shelf,641*481*sizeof(float),cudaMemcpyHostToDevice));
        std::printf("Particle collisions: 641 x 481 displaced shelf, 0.02125 m\n");
    }
    if(const char* mode=std::getenv("HEADLAND_LOCAL_FLIP");mode && mode[0]=='1'){
        std::vector<int> fine(plane,Z);
        for(int y=1;y<Y-1;y++)for(int x=1;x<X-1;x++){
            float h=bed[x+79+width*(y+59)];
            fine[x+y*X]=std::clamp(int(std::round(14+h/.085f)),1,Z-2);
        }
        const char* spin=std::getenv("HEADLAND_SPIN");
        if(shelf&&s.exchange>=3&&(!spin||spin[0]!='0'))s.spin.alloc(count);
        s.fine.alloc(count);s.patch.alloc(count);s.fineMask.alloc(count);s.fineBed.alloc(plane);
        check(cudaMemcpy(s.fineBed.p,fine.data(),plane*sizeof(int),cudaMemcpyHostToDevice));
        std::printf("Local FLIP 8.5 cm, %d MAC cells, 16 projection sweeps\n",count);
    }
    if(shelf&&s.patch.p)if(const char* flag=std::getenv("HEADLAND_3D")){
        s.mode=std::atoi(flag);
        if(s.mode<0||s.mode>7)throw std::runtime_error("HEADLAND_3D stage");
    }
    if(const char* flag=std::getenv("HEADLAND_DEFLECT"))s.deflect=flag[0]!='0';
    if(const char* flag=std::getenv("HEADLAND_CROSSING"))s.crossing=flag[0]!='0';
    s.bed.alloc(width*height);
    check(cudaMemcpy(s.bed.p,bed,width*height*sizeof(float),cudaMemcpyHostToDevice));
    std::vector<int> floorZ(plane,Z);
    std::vector<Particle> ps;
    for(int y=1;y<Y-1;y++)for(int x=1;x<X-1;x++){
        int i=2*(x-1)+2*(y-1)*width;
        float h=.25f*(bed[i]+bed[i+1]+bed[i+width]+bed[i+width+1]);
        int bottom=std::clamp(int(std::round(sea+h/dx)),1,Z-2);
        floorZ[x+y*X]=bottom;
        for(int z=bottom;z<int(sea)+tideLayers;z++)for(int k=0;k<8;k++)
            ps.push_back({{x+.25f+.5f*(k&1),y+.25f+.25f*(k&2),z+.25f+.125f*(k&4)},{}});
    }
    s.n=int(ps.size());
    if(!s.n)throw std::runtime_error("empty FLIP domain");
    std::printf("3D FLIP: %d particles, %d MAC cells\n",s.n,count);
    if(s.mode>=6){
        s.original=s.n;s.n+=32768;ps.resize(s.n);
        s.mass.alloc(s.n);s.queue.alloc(s.n);s.freeSlots.alloc(s.n);
        s.second.alloc(count);s.stats.alloc(1);
        check(cudaMemset(s.mass.p,2,s.original));check(cudaMemset(s.mass.p+s.original,0,s.n-s.original));
    }
    if(shelf){s.heads.alloc(count);s.links.alloc(s.n);s.kick.alloc(s.n);s.impacts.alloc(width*height);}
    s.ps.alloc(s.n);s.grid.alloc(count);s.faces.alloc(count);s.mask.alloc(count);
    s.floorZ.alloc(plane);s.surface.alloc(plane);s.output.alloc(width*height);
    s.error.alloc(1);s.norms.alloc(2);
    check(cudaMemset(s.error.p,0,sizeof(int)));
    check(cudaMemcpy(s.floorZ.p,floorZ.data(),plane*sizeof(int),cudaMemcpyHostToDevice));
    if(s.mode>=4){
        s.air.alloc(count);s.nextAir.alloc(count);s.donor.alloc(count);s.packedAir.alloc(count);
        check(cudaMemset(s.air.p,0,count*sizeof(float)));
    }
    if(s.mode>=3)s.shift.alloc(s.n);
    if(s.mode>=2){
        s.affine.alloc(s.n);check(cudaMemset(s.affine.p,0,s.n*sizeof(Affine)));
    }
    if(s.mode){
        s.below.alloc(2);
        Array<unsigned char> solid;Array<uchar2> a,b;
        solid.alloc(SN);a.alloc(SN);b.alloc(SN);s.sdf.alloc(SN);
        carveSolid<<<blocks(SN),threads>>>(s.shelf.p,solid.p);
        distanceAxis<<<blocks(SN),threads>>>(solid.p,nullptr,a.p,1,SX);
        distanceAxis<<<blocks(SN),threads>>>(solid.p,a.p,b.p,SX,SY);
        distanceAxis<<<blocks(SN),threads>>>(solid.p,b.p,a.p,SP,SZ);
        signedBand<<<blocks(SN),threads>>>(a.p,s.sdf.p);
        s.coarseWall.alloc(count);s.fineWall.alloc(count);
        makeWall<<<blocks(count),threads>>>(s.coarseWall.p,s.sdf.p,s.floorZ.p,false);
        makeWall<<<blocks(count),threads>>>(s.fineWall.p,s.sdf.p,s.fineBed.p,true);
        check(cudaGetLastError());
    }
    check(cudaMemcpy(s.ps.p,ps.data(),s.n*sizeof(Particle),cudaMemcpyHostToDevice));
}
ReturnStats HeadlandFlip::exchange(const float* discharge,ReturnCell* result,const ShoreState* shore){
    auto& s=*state;
    constexpr int cells=width*height;
    ReturnStats stats{};
    if(!s.shelf.p)return stats;
    if(!s.flight.p){
        s.flight.alloc(s.n);s.tickets.alloc(cells);s.held.alloc(cells);s.discharge.alloc(cells);
        s.shore.alloc(cells);check(cudaMemset(s.shore.p,0,cells*sizeof(ShoreState)));
        s.hits.alloc(cells);s.totals.alloc(1);
        check(cudaMemset(s.flight.p,0,sizeof(int)*s.n));
        check(cudaMemset(s.held.p,0,sizeof(float)*cells));
        check(cudaMemset(s.hits.p,0,sizeof(ReturnCell)*cells));
        check(cudaMemset(s.totals.p,0,sizeof(ReturnStats)));
    }
    if(shore)check(cudaMemcpy(s.shore.p,shore,cells*sizeof(ShoreState),cudaMemcpyHostToDevice));
    if(discharge){
        check(cudaMemcpy(s.discharge.p,discharge,cells*sizeof(float),cudaMemcpyHostToDevice));
        meter<<<blocks(cells),threads>>>(s.discharge.p,s.held.p,s.tickets.p,s.bed.p);
        depart<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.shelf.p,s.fine.p,s.flight.p,s.tickets.p,s.held.p,s.totals.p,s.mass.p);
    }
    check(cudaMemset(&s.totals.p->flying,0,sizeof(int)));
    if(discharge&&!s.samples.p){s.samples.alloc(s.n);if(s.mass.p)s.weights.alloc(s.n); }
    countFlight<<<blocks(s.n),threads>>>(s.n,s.flight.p,s.totals.p,s.ps.p,s.samples.p,s.mass.p,s.weights.p);
    check(cudaMemcpy(&stats,s.totals.p,sizeof(stats),cudaMemcpyDeviceToHost));
    if(stats.launched!=stats.flying+stats.rock+stats.landed+stats.expired)throw std::runtime_error("parcel balance");
    if(result){
        check(cudaMemcpy(result,s.hits.p,cells*sizeof(ReturnCell),cudaMemcpyDeviceToHost));
        check(cudaMemset(s.hits.p,0,cells*sizeof(ReturnCell)));
    }
    return stats;
}
void HeadlandFlip::step(float seconds,FlipSurface* output,bool verify,FlipProbe* probes,float* wallPressure,float* impacts){
    auto& s=*state;
    if(impacts)check(cudaMemset(s.impacts.p,0,width*height*sizeof(float)));
    if(wallPressure&&!s.wall.p){s.pressure.alloc(count);s.wall.alloc(3*plane);}
    for(int k=0;k<3;k++){
        check(cudaMemset(s.grid.p,0,count*sizeof(Node)));
        scatter<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.grid.p,s.floorZ.p,s.deflect?s.bed.p:nullptr,false,impacts?s.impacts.p:nullptr,s.flight.p,s.sdf.p,nullptr,s.mass.p);
        normalizeFaces<<<blocks(count),threads>>>(s.grid.p,s.faces.p,s.floorZ.p,s.mask.p,seconds+k*dt,verify?0.f:s.gain,s.crossing,false,s.coarseWall.p);
        if(verify){
            check(cudaMemset(s.norms.p,0,2*sizeof(float)));
            measure<<<blocks(count),threads>>>(s.faces.p,s.mask.p,s.grid.p,s.norms.p);
        }
        if(wallPressure)check(cudaMemset(s.pressure.p,0,count*sizeof(float)));
        for(int it=0;it<64;it++)for(int parity=0;parity<2;parity++)
            project<<<blocks(count/2),threads>>>(s.faces.p,s.mask.p,s.grid.p,parity,wallPressure?s.pressure.p:nullptr);
        if(wallPressure)wallPeaks<<<blocks(plane),threads>>>(s.mask.p,s.pressure.p,s.wall.p+k*plane);
        if(verify){
            measure<<<blocks(count),threads>>>(s.faces.p,s.mask.p,s.grid.p,s.norms.p+1);
            float r[2];
            check(cudaMemcpy(r,s.norms.p,sizeof(r),cudaMemcpyDeviceToHost));
            std::printf("squared flux residual %.6g -> %.6g\n",r[0],r[1]);
            if(!(r[1]<r[0]))throw std::runtime_error("projection residual");
        }
        if(s.patch.p){
            check(cudaMemset(s.fine.p,0,count*sizeof(Node)));
            scatter<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.fine.p,s.fineBed.p,nullptr,true,nullptr,s.flight.p,nullptr,s.affine.p,s.mass.p);
            normalizeFaces<<<blocks(count),threads>>>(s.fine.p,s.patch.p,s.fineBed.p,s.fineMask.p,0,0,false,true,s.fineWall.p);
            if(s.exchange>=1)for(int c=0;c<2;c++)
                crossLift<<<blocks(count),threads>>>(s.fine.p,s.patch.p,s.fineMask.p,c^(k&1));
            if(s.spin.p){
                edgeSpin<<<blocks(count),threads>>>(s.patch.p,s.fineMask.p,s.fine.p,s.spin.p);
                addSpin<<<blocks(count),threads>>>(s.patch.p,s.spin.p);
            }
            for(int it=0;it<16;it++)for(int parity=0;parity<2;parity++)
                project<<<blocks(count/2),threads>>>(s.patch.p,s.fineMask.p,s.fine.p,parity,nullptr,s.shelf.p?1.f:8.f);
            if(s.air.p&&s.shore.p){
                limitAir<<<blocks(count),threads>>>(s.patch.p,s.fineMask.p,s.air.p,s.donor.p);
                moveAir<<<blocks(count),threads>>>(s.patch.p,s.fineMask.p,s.air.p,s.donor.p,s.nextAir.p,s.shore.p);
                std::swap(s.air.p,s.nextAir.p);
            }
        }
        if(s.shelf.p){
            check(cudaMemset(s.heads.p,0xff,count*sizeof(int)));
            binShelf<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.shelf.p,s.heads.p,s.links.p);
            shelfPairs<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.shelf.p,s.heads.p,s.links.p,s.kick.p,s.flight.p,s.sdf.p,s.shift.p,s.fine.p,s.mode>=5,s.mass.p);
        }
        gather<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.faces.p,s.floorZ.p,s.error.p,s.patch.p,s.fineBed.p,s.shelf.p,s.links.p,s.kick.p,impacts?s.impacts.p:nullptr,s.fine.p,s.flight.p,s.shore.p,s.sdf.p,s.affine.p,s.shift.p,s.mass.p);
        if(s.flight.p)fallStep<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.flight.p,s.fine.p,s.shelf.p,s.hits.p,s.totals.p,s.error.p,s.sdf.p,s.mass.p);
        if(s.sdf.p)resolveEntry<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.sdf.p,s.error.p);
    }
    if(s.mass.p&&seconds>=0){
        check(cudaMemset(s.stats.p,0,sizeof(AdaptStats)));
        check(cudaMemset(s.heads.p,0xff,count*sizeof(int)));
        check(cudaMemset(s.second.p,0xff,count*sizeof(int)));
        classify<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.mass.p,s.flight.p,s.fine.p,s.heads.p,s.second.p,s.freeSlots.p,s.stats.p);
        candidates<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.mass.p,s.flight.p,s.fine.p,s.sdf.p,s.queue.p,s.stats.p);
        splitPairs<<<blocks(s.n),threads>>>(s.ps.p,s.mass.p,s.affine.p,s.sdf.p,s.queue.p,s.freeSlots.p,s.stats.p);
        mergePairs<<<blocks(count),threads>>>(s.ps.p,s.mass.p,s.affine.p,s.sdf.p,s.heads.p,s.second.p,s.stats.p);
        auditMass<<<blocks(s.n),threads>>>(s.mass.p,s.n,s.stats.p);
        AdaptStats report;
        check(cudaMemcpy(&report,s.stats.p,sizeof(report),cudaMemcpyDeviceToHost));
        float error;std::memcpy(&error,&report.momentumError,sizeof(float));
        if(report.units!=2*s.original||error>2.e-6f)throw std::runtime_error("adaptive parcel balance");
        std::printf("adapt split %d merge %d half %d units %d residual %.8g\n",report.split,report.merged,report.half,report.units,error);
    }
    columns<<<blocks(plane),threads>>>(s.grid.p,s.faces.p,s.floorZ.p,s.surface.p);
    if(probes){
        if(!s.probes.p)s.probes.alloc(plane);
        probeColumns<<<blocks(plane),threads>>>(s.grid.p,s.floorZ.p,s.surface.p,s.probes.p);
        check(cudaMemcpy(probes,s.probes.p,plane*sizeof(FlipProbe),cudaMemcpyDeviceToHost));
    }
    display<<<blocks(width*height),threads>>>(s.surface.p,s.output.p,s.floorZ.p,s.bed.p);
    if(s.patch.p)fineColumns<<<blocks(plane),threads>>>(s.fine.p,s.patch.p,s.fineBed.p,s.bed.p,s.output.p);
    check(cudaGetLastError());
    int invalid;
    check(cudaMemcpy(&invalid,s.error.p,sizeof(int),cudaMemcpyDeviceToHost));
    if(invalid==2)throw std::runtime_error("invalid shelf contact");
    if(invalid)throw std::runtime_error("nonfinite FLIP velocity");
    check(cudaMemcpy(output,s.output.p,width*height*sizeof(FlipSurface),cudaMemcpyDeviceToHost));
    if(impacts)check(cudaMemcpy(impacts,s.impacts.p,width*height*sizeof(float),cudaMemcpyDeviceToHost));
    if(wallPressure)check(cudaMemcpy(wallPressure,s.wall.p,3*plane*sizeof(float),cudaMemcpyDeviceToHost));
}


namespace {
// A slab with water on both sides catches height-field regressions.
__global__ void slab(signed char* sdf){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<SN)sdf[i]=static_cast<signed char>(min(88,16*(abs(i/SP-40)-2)));
}
__global__ void probe3D(const signed char* sdf,int* error){
    Particle top={{81,61,20.36f},{.5f,0,-3}},bottom={{81,61,19.64f},{.5f,0,3}};
    for(int it=0;it<6;it++){
        moveBand(top,sdf,nullptr,error);
        moveBand(bottom,sdf,nullptr,error);
    }
    if(top.x[2]<20.25f||bottom.x[2]>19.75f||top.x[0]<81.15f||bottom.x[0]<81.15f)
        atomicExch(error,3);
    Particle q={{41.3f,17.2f,12.9f},{}};
    float row[]={.1f,-.17f,.09f};
    for(int a=0;a<3;a++){
        Stencil st(q,a);
        float grad[3]={},mean=0;
        for(int k=0;k<8;k++){
            float w;st.corner(k,w);
            float value=.4f+st.affine(k,row);mean+=w*value;
            for(int b=0;b<3;b++)grad[b]+=st.derivative(k,b)*value;
        }
        for(int b=0;b<3;b++)if(fabsf(grad[b]-row[b])>1.e-5f||fabsf(mean-.4f)>1.e-5f)
            atomicExch(error,4);
    }
    if(!(bridge(.53f,.02f,1)>0)||bridge(.53f,1.f,1)!=0||bridge(.8f,0,1)!=0)
        atomicExch(error,5);
}
void testVolume(){
    Array<signed char> sdf;sdf.alloc(SN);
    Array<int> error;error.alloc(1);check(cudaMemset(error.p,0,sizeof(int)));
    slab<<<blocks(SN),threads>>>(sdf.p);
    probe3D<<<1,1>>>(sdf.p,error.p);
    int result;
    check(cudaMemcpy(&result,error.p,sizeof(result),cudaMemcpyDeviceToHost));
    if(result)throw std::runtime_error("3D slab, affine transfer or capillary bridge");
    Array<Face> f;Array<unsigned> mask;Array<float> air,donor,next;
    f.alloc(count);mask.alloc(count);air.alloc(count);donor.alloc(count);next.alloc(count);
    std::vector<unsigned> wet(count);
    std::vector<float> q(count);
    const int i=81+X*61+plane*16;
    wet[i]=wet[i+plane]=63;q[i]=1;
    check(cudaMemset(f.p,0,count*sizeof(Face)));
    check(cudaMemcpy(air.p,q.data(),count*sizeof(float),cudaMemcpyHostToDevice));
    check(cudaMemcpy(mask.p,wet.data(),count*sizeof(unsigned),cudaMemcpyHostToDevice));
    limitAir<<<blocks(count),threads>>>(f.p,mask.p,air.p,donor.p);
    moveAir<<<blocks(count),threads>>>(f.p,mask.p,air.p,donor.p,next.p,nullptr);
    check(cudaMemcpy(q.data(),next.p,count*sizeof(float),cudaMemcpyDeviceToHost));
    double sum=0;for(float a:q)sum+=a;
    if(!(std::abs(sum-1)<1.e-6&&std::abs(q[i+plane]-.16f*dt/.085f)<1.e-6))
        throw std::runtime_error("bubble transport");
    std::printf("slab, affine and bridge tests passed, air sum %.9g rise %.8g\n",sum,q[i+plane]);
}
void testSpin(){
    Array<Face> f;Array<Node> nodes;Array<unsigned> mask;Array<Spin> spin;
    f.alloc(count);nodes.alloc(count);mask.alloc(count);spin.alloc(count);
    std::vector<Node> water(count);
    std::vector<unsigned> active(count);
    std::vector<Face> before(count),after(count);
    for(int z=11;z<=25;z++)for(int y=52;y<=68;y++)for(int x=72;x<=88;x++){
        int i=x+X*y+plane*z;
        if(x==86&&y<=60)continue; // an internal dry barrier
        active[i]=63;
        for(int a=0;a<3;a++)water[i].w[a]=1;
    }
    check(cudaMemcpy(nodes.p,water.data(),count*sizeof(Node),cudaMemcpyHostToDevice));
    check(cudaMemcpy(mask.p,active.data(),count*sizeof(unsigned),cudaMemcpyHostToDevice));
    int offset[]={1,X,plane};
    for(int axis=-1;axis<3;axis++){
        int a=(axis+1)%3,b=(axis+2)%3;
        for(int i=0;i<count;i++){
            float q[]={float(i%X-80),float(i/X%Y-60),float(i/plane-18)};
            for(int j=0;j<3;j++)before[i].u[j]=.125f;
            if(axis<0)continue;
            float r=q[a]*q[a]+q[b]*q[b];
            float scale=.18f*std::exp(-r*.08f);
            before[i].u[a]-=scale*q[b];
            before[i].u[b]+=scale*q[a];
        }
        check(cudaMemcpy(f.p,before.data(),count*sizeof(Face),cudaMemcpyHostToDevice));
        edgeSpin<<<blocks(count),threads>>>(f.p,mask.p,nodes.p,spin.p);
        addSpin<<<blocks(count),threads>>>(f.p,spin.p);
        check(cudaMemcpy(after.data(),f.p,count*sizeof(Face),cudaMemcpyDeviceToHost));
        double div=0,power=0;
        for(int i=plane;i<count-plane;i++){
            double d=0;
            for(int j=0;j<3;j++){
                int k=i+offset[j];
                float dv=after[i].u[j]-before[i].u[j];
                if(dv!=0&&(!active[i]||!active[i-offset[j]]))throw std::runtime_error("spin crossed dry boundary");
                d+=double(after[k].u[j])-before[k].u[j]-dv;
                power+=dv*dv;
            }
            div=std::max(div,std::abs(d));
        }
        std::printf("spin axis %d delta2 %.7g max flux change %.7g\n",axis,power,div);
        if(!(div<1.e-6 && (axis<0?power==0:power>1.e-5)))throw std::runtime_error("spin invariant");
    }
}
}

void HeadlandFlip::testLanding(){
    testVolume();
    testSpin();
    std::vector<float> bed(width*height,-.68f),shelf(641*481,-.68f);
    auto run=[&](float speed){
        HeadlandFlip sim(bed.data(),0,0,shelf.data());
        auto& s=*sim.state;
        if(!s.patch.p)throw std::runtime_error("landing test requires HEADLAND_LOCAL_FLIP=1");
        sim.exchange(nullptr,nullptr,nullptr);
        std::vector<Particle> ps(s.n);
        check(cudaMemcpy(ps.data(),s.ps.p,sizeof(Particle)*s.n,cudaMemcpyDeviceToHost));
        int id=0;
        while(id<s.n && !(ps[id].x[0]==81.25f && ps[id].x[1]==61.25f && ps[id].x[2]==19.75f))++id;
        if(id==s.n)throw std::runtime_error("missing test particle");
        ps[id].x[2]=20.08f;ps[id].v[2]=-speed;
        int age=3,one=1;
        check(cudaMemcpy(s.ps.p+id,&ps[id],sizeof(Particle),cudaMemcpyHostToDevice));
        check(cudaMemcpy(s.flight.p+id,&age,sizeof(int),cudaMemcpyHostToDevice));
        check(cudaMemcpy(&s.totals.p->launched,&one,sizeof(int),cudaMemcpyHostToDevice));
        std::vector<FlipSurface> out(width*height);
        sim.step(0,out.data());
        auto stats=sim.exchange(nullptr,nullptr,nullptr);
        if(stats.landed!=1 || stats.flying)throw std::runtime_error("expected wet landing");
        std::vector<Particle> end(s.n);
        check(cudaMemcpy(end.data(),s.ps.p,sizeof(Particle)*s.n,cudaMemcpyDeviceToHost));
        double sum=0;
        for(int i=0;i<s.n;i++){
            if(i==id || std::abs(ps[i].x[0]-81.25f)>1 || std::abs(ps[i].x[1]-61.25f)>1)continue;
            sum+=end[i].v[0]*end[i].v[0]+end[i].v[1]*end[i].v[1];
        }
        return sum;
    };
    double slow=run(.35f),fast=run(1.8f);
    std::printf("Landing neighbor sum horizontal speed squared %.8g -> %.8g\n",slow,fast);
    if(!(fast>slow+1.e-6))throw std::runtime_error("missing neighboring response");
}

void HeadlandFlip::snapshot(FlightSample* result,int n){
    if(n<0||n>state->n)throw std::runtime_error("flight count");
    if(n)check(cudaMemcpy(result,state->samples.p,n*sizeof(FlightSample),cudaMemcpyDeviceToHost));
}

namespace {
__global__ void countUnder(const Particle* ps,int n,const float* shelf,const signed char* sdf,int* out){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n)return;
    Particle p=ps[i];
    float x=p.x[0],y=p.x[1],z=p.x[2];
    if(!inBand(x,y,z))return;
    if(phi(sdf,x,y,z)<-.002f)atomicAdd(out+1,1);
    if(shelfAt(x,y,shelf).h<=z+.5f)return;
    for(int j=1;j<=24;j++)if(phi(sdf,x,y,z+j*.125f)<0){
        atomicAdd(out,1);break;
    }
}
}
void HeadlandFlip::velocity(short* xyz){
    auto& s=*state;
    if(!s.patch.p)throw std::runtime_error("velocity probe requires local FLIP");
    if(s.sdf.p){
        check(cudaMemset(s.below.p,0,2*sizeof(int)));
        countUnder<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.shelf.p,s.sdf.p,s.below.p);
        int values[2];check(cudaMemcpy(values,s.below.p,sizeof(values),cudaMemcpyDeviceToHost));
        std::printf("under roof %d embedded %d\n",values[0],values[1]);
    }
    if(!s.velocity.p)s.velocity.alloc(count*3);
    packVelocity<<<blocks(count),threads>>>(s.patch.p,s.fineMask.p,s.velocity.p);
    check(cudaMemcpy(xyz,s.velocity.p,3*count*sizeof(short),cudaMemcpyDeviceToHost));
}

bool HeadlandFlip::bubbles(unsigned char* volume){
    auto& s=*state;
    if(!s.air.p)return false;
    packAir<<<blocks(count),threads>>>(s.air.p,s.packedAir.p);
    check(cudaMemcpy(volume,s.packedAir.p,count,cudaMemcpyDeviceToHost));
    return true;
}

void HeadlandFlip::saveRock(const char* path) const{
    if(!state->sdf.p)return;
    std::vector<signed char> samples(SN);
    check(cudaMemcpy(samples.data(),state->sdf.p,SN,cudaMemcpyDeviceToHost));
    std::ofstream f(path,std::ios::binary);
    if(!f.write("SDF641v1",8)||!f.write((const char*)samples.data(),SN))
        throw std::runtime_error("rock SDF write");
}

bool HeadlandFlip::fineSurface(unsigned char* out){
    auto& s=*state;
    if(s.mode<7)return false;
    if(!s.surfaceMass.p){s.surfaceMass.alloc(8*count);s.surfaceBytes.alloc(8*count);}
    check(cudaMemset(s.surfaceMass.p,0,8*count*sizeof(float)));
    rebuild<<<blocks(s.n),threads>>>(s.ps.p,s.n,s.mass.p,s.flight.p,s.surfaceMass.p);
    packFineSurface<<<blocks(8*count),threads>>>(s.surfaceMass.p,s.sdf.p,s.surfaceBytes.p);
    check(cudaMemcpy(out,s.surfaceBytes.p,8*count,cudaMemcpyDeviceToHost));
    return true;
}

void HeadlandFlip::flightWeights(unsigned char* weights,int n){
    if(n<0||n>state->n||!state->mass.p)throw std::runtime_error("flight weights");
    if(n)check(cudaMemcpy(weights,state->weights.p,n,cudaMemcpyDeviceToHost));
}
