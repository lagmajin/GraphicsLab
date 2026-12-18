// Units are half a nominal parcel. Zero slots never contribute to either grid.
struct AdaptStats {int available,requested,merged,split,half,units;unsigned momentumError;};
__global__ void classify(Particle* ps,int n,const unsigned char* mass,const int* flight,const Node* grid,
                         int* first,int* second,int* freeSlots,AdaptStats* stats){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n)return;
    if(!mass[i]){freeSlots[atomicAdd(&stats->available,1)]=i;return;}
    if(mass[i]!=1||(flight&&flight[i]!=0))return;
    Particle q=ps[i];
    if(localize(q)<=0)return;
    int j=int(q.x[0])+X*int(q.x[1])+plane*int(q.x[2]);
    if(grid[j].density<.83f&&grid[j+plane].density<.5f)return;
    if(atomicCAS(first+j,-1,i)!=-1)atomicCAS(second+j,-1,i);
}
// Disjoint pairs. A separate launch after splitting avoids reusing just-merged
// slots or reading a partner concurrently with a position change.
__global__ void mergePairs(Particle* ps,unsigned char* mass,Affine* matrix,const signed char* sdf,
                           const int* first,const int* second,AdaptStats* stats){
    int j=blockIdx.x*blockDim.x+threadIdx.x;
    if(j>=count||second[j]<0)return;
    int a=first[j],b=second[j];
    Particle p=ps[a],q=ps[b],m={};
    float d=0,v=0;
    for(int k=0;k<3;k++){
        float x=p.x[k]-q.x[k],u=p.v[k]-q.v[k];
        d+=x*x;v+=u*u;m.x[k]=.5f*(p.x[k]+q.x[k]);m.v[k]=.5f*(p.v[k]+q.v[k]);
    }
    if(d>.38f*.38f||v>.5f*.5f||!inBand(m.x[0],m.x[1],m.x[2])||
       phi(sdf,m.x[0],m.x[1],m.x[2])<.035f)return;
    for(int k=0;k<3;k++){
        float err=fabsf((m.v[k]-p.v[k])+(m.v[k]-q.v[k]));
        atomicMax(&stats->momentumError,__float_as_uint(err));
        for(int l=0;l<3;l++)matrix[a].c[k][l]=.5f*(matrix[a].c[k][l]+matrix[b].c[k][l]);
    }
    ps[a]=m;ps[b]={};mass[a]=2;mass[b]=0;atomicAdd(&stats->merged,1);
}
__global__ void candidates(const Particle* ps,int n,const unsigned char* mass,const int* flight,
                           const Node* grid,const signed char* sdf,int* queue,AdaptStats* stats){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n||mass[i]!=2||(flight&&flight[i]!=0))return;
    Particle p=ps[i],q=p;
    if(localize(q)<.6f||!inBand(p.x[0],p.x[1],p.x[2]))return;
    int j=int(q.x[0])+X*int(q.x[1])+plane*int(q.x[2]);
    if(grid[j].density<.23f||grid[j].density>.76f||grid[j+plane].density>.24f)return;
    float h=phi(sdf,p.x[0],p.x[1],p.x[2]);
    if(h<.035f||h>.45f)return;
    queue[atomicAdd(&stats->requested,1)]=i;
}
__global__ void splitPairs(Particle* ps,unsigned char* mass,Affine* matrix,const signed char* sdf,
                           const int* queue,const int* freeSlots,AdaptStats* stats){
    int j=blockIdx.x*blockDim.x+threadIdx.x;
    if(j>=stats->requested||j>=stats->available)return;
    int i=queue[j],child=freeSlots[j];
    Particle p=ps[i],q=p;
    float3 normal=bandNormal(sdf,p.x[0],p.x[1],p.x[2]);
    // Split along the wall tangent with greatest tangential flow.
    float dot=normal.x*p.v[0]+normal.y*p.v[1]+normal.z*p.v[2];
    float t[]={p.v[0]-normal.x*dot,p.v[1]-normal.y*dot,p.v[2]-normal.z*dot};
    float sq=t[0]*t[0]+t[1]*t[1]+t[2]*t[2];
    if(sq<.01f)return;
    float scale=.108f*rsqrtf(sq);
    for(int k=0;k<3;k++){
        p.x[k]+=t[k]*scale;q.x[k]-=t[k]*scale;
        float dv=0;
        for(int l=0;l<3;l++)dv+=matrix[i].c[k][l]*t[l]*(2*scale);
        dv=fminf(.12f,fmaxf(-.12f,dv));
        float old=p.v[k];p.v[k]+=dv;q.v[k]-=dv;
        atomicMax(&stats->momentumError,__float_as_uint(fabsf((p.v[k]-old)+(q.v[k]-old))));
    }
    if(phi(sdf,p.x[0],p.x[1],p.x[2])<.02f||phi(sdf,q.x[0],q.x[1],q.x[2])<.02f)return;
    ps[i]=p;ps[child]=q;mass[i]=mass[child]=1;matrix[child]=matrix[i];atomicAdd(&stats->split,1);
}
__global__ void auditMass(const unsigned char* mass,int n,AdaptStats* stats){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    int m=i<n?mass[i]:0;
    for(int d=16;d;d/=2)m+=__shfl_down_sync(0xffffffff,m,d);
    if(!(i&31))atomicAdd(&stats->units,m);
    unsigned halfMask=__ballot_sync(0xffffffff,i<n&&mass[i]==1);
    if(!(i&31))atomicAdd(&stats->half,__popc(halfMask));
}

// A unit parcel represents eight 4.25 cm voxels. Separable cubic B-spline
// weights sum to one along each axis at any sub-cell offset.
__device__ float spline(float x){
    x=fabsf(x);
    if(x>=2)return 0;
    if(x>=1){float d=2-x;return d*d*d/6;}
    return 2.f/3-x*x*(1-.5f*x);
}
__global__ void rebuild(const Particle* ps,int n,const unsigned char* mass,const int* flight,float* rho){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n||mass[i]==0||(flight&&flight[i]>0))return;
    Particle p=ps[i];
    if(localize(p)<=0)return;
    float x=2*p.x[0]-1,y=2*p.x[1]-1,z=2*p.x[2]-1;
    // Bandwidth in fine samples, narrower for a half-mass child.
    float scale=mass[i]==1?1.f:1.25f;
    float wx[5],wy[5],wz[5],sumX=0,sumY=0,sumZ=0;
    int a=int(x+.5f)-2,b=int(y+.5f)-2,c=int(z+.5f)-2;
    for(int j=0;j<5;j++){
        sumX+=wx[j]=spline((a+j-x)/scale);
        sumY+=wy[j]=spline((b+j-y)/scale);
        sumZ+=wz[j]=spline((c+j-z)/scale);
    }
    float m=4.f*mass[i]/(sumX*sumY*sumZ);
    for(int k=0;k<5;k++)for(int j=0;j<5;j++)for(int l=0;l<5;l++){
        float w=m*wx[l]*wy[j]*wz[k];
        if(w>0)atomicAdd(rho+a+l+2*X*(b+j)+4*plane*(c+k),w);
    }
}
__global__ void packFineSurface(const float* rho,const signed char* sdf,unsigned char* out){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=8*count)return;
    int x=i%(2*X),y=i/(2*X)%(2*Y),z=i/(4*plane);
    // A thin ghost band permits contact; do not let kernels join through a roof.
    float u=41.25f+.25f*(x-2),v=31.25f+.25f*(y-2),w=sea+.25f*(z-27);
    float d=inBand(u,v,w)?phi(sdf,u,v,w):1.f;
    out[i]=d<-.18f?0:static_cast<unsigned char>(255*__saturatef(rho[i])+.5f);
}
