// Included in the FLIP translation unit. Coordinates in coarse cell units.
// Positive in fluid. A 2.125 cm lattice spans -0.85 to +1.53 m.
constexpr int SX=641,SY=481,SP=SX*SY,SZ=113,SN=SP*SZ;
__global__ void carveSolid(const float* h,unsigned char* solid){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=SN)return;
    int j=i%SP,x=j%SX,y=j/SX;
    float z=(i/SP-40)*(.125f*dx);
    bool rock=z<h[j];
    // Erode only the exposed side of a high ledge in the tidal band.
    // A roof and a floor can coexist above one horizontal position.
    if(rock&&x>25&&x<SX-26&&y>25&&y<SY-26&&z>-.34f&&z<.16f){
        float r=(z+.09f)/.25f;
        int reach=int(16*sqrtf(fmaxf(0.f,1-r*r)));
        for(int a=0;a<8&&rock;a++){
            int n=a<4?reach:int(.7071f*reach);
            int off=a==0?1:a==1?-1:a==2?SX:a==3?-SX:a==4?SX+1:a==5?SX-1:a==6?1-SX:-SX-1;
            if(h[j+n*off]<z-.015f&&fmaxf(h[j],h[j-12*off])>.24f)rock=false;
        }
    }
    solid[i]=rock;
}
// Squared distance to the opposite phase, truncated at six voxels.
// Two channels give inside/outside transforms without a separate edge pass.
__global__ void distanceAxis(const unsigned char* solid,const uchar2* in,uchar2* out,int step,int length){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=SN)return;
    int at=i/step%length,a=36,b=36;
    for(int k=max(-5,-at);k<=min(5,length-1-at);k++){
        int j=i+step*k;
        uchar2 q=in?in[j]:(solid[j]?make_uchar2(0,36):make_uchar2(36,0));
        a=min(a,int(q.x)+k*k);b=min(b,int(q.y)+k*k);
    }
    out[i]=make_uchar2(a,b);
}
__global__ void signedBand(const uchar2* d,signed char* sdf){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i<SN){
        float a=d[i].x?sqrtf(float(d[i].x))-.5f:.5f-sqrtf(float(d[i].y));
        sdf[i]=static_cast<signed char>(__float2int_rn(16*a));
    }
}
__device__ float phi(const signed char* sdf,float x,float y,float z){
    float u=fminf(SX-1.001f,fmaxf(0.f,(x-41.25f)*8));
    float v=fminf(SY-1.001f,fmaxf(0.f,(y-31.25f)*8));
    float w=fminf(SZ-1.001f,fmaxf(0.f,(z-sea)*8+40));
    int i=int(u)+SX*int(v)+SP*int(w);u-=int(u);v-=int(v);w-=int(w);
    float result=0;
    for(int k=0;k<2;k++)for(int j=0;j<2;j++){
        int a=i+j*SX+k*SP;
        result+=(k?w:1-w)*(j?v:1-v)*((1-u)*sdf[a]+u*sdf[a+1]);
    }
    return result/128.f;
}
__device__ bool inBand(float x,float y,float z){
    return x>42&&x<120.5f&&y>32&&y<90.5f&&z>15.15f&&z<28.85f;
}
__global__ void makeWall(unsigned char* wall,const signed char* sdf,const int* bottom,bool local){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=count)return;
    float x=i%X+.5f,y=i/X%Y+.5f,z=i/plane+.5f;
    bool blocked=z<bottom[i%plane]||i/plane==Z-1;
    if(local){x=(x+81)*.5f;y=(y+61)*.5f;z=(z+26)*.5f;}
    if(i%X&&i%X<X-1&&i/X%Y&&i/X%Y<Y-1&&i>=plane&&i<count-plane&&inBand(x,y,z))
        blocked=phi(sdf,x,y,z)<0;
    wall[i]=blocked;
}
__device__ float3 bandNormal(const signed char* s,float x,float y,float z){
    constexpr float h=.0625f;
    float a=phi(s,x+h,y,z)-phi(s,x-h,y,z);
    float b=phi(s,x,y+h,z)-phi(s,x,y-h,z);
    float c=phi(s,x,y,z+h)-phi(s,x,y,z-h);
    float inv=rsqrtf(fmaxf(1.e-15f,a*a+b*b+c*c));
    return make_float3(a*inv,b*inv,c*inv);
}
__device__ void moveBand(Particle& p,const signed char* sdf,float* impacts,int* error){
    float x=p.x[0],y=p.x[1],z=p.x[2],u=p.v[0],v=p.v[1],w=p.v[2];
    int n=max(1,int(ceilf(16*sqrtf(u*u+v*v+w*w)*dt/dx)));
    float step=dt/(dx*n);
    for(int j=0;j<n;j++){
        float a=x+step*u,b=y+step*v,c=z+step*w;
        float d=phi(sdf,a,b,c);
        if(d<.0125f){
            float3 g=bandNormal(sdf,a,b,c);
            float hit=fminf(0.f,u*g.x+v*g.y+w*g.z);
            if(impacts&&hit<-.3f){
                int k=int(2*x-2)+width*int(2*y-2);
                atomicMax(reinterpret_cast<unsigned*>(impacts+k),__float_as_uint(hit*hit));
            }
            u-=hit*g.x;v-=hit*g.y;w-=hit*g.z;
            for(int it=0;it<4&&d<.0125f;it++){
                float push=.013f-d;
                a+=push*g.x;b+=push*g.y;c+=push*g.z;
                d=phi(sdf,a,b,c);
                if(d<.0125f)g=bandNormal(sdf,a,b,c);
            }
            if(d<0){a=x;b=y;c=z;}
        }
        x=a;y=b;z=c;
    }
    if(!isfinite(x+y+z+u+v+w)||phi(sdf,x,y,z)<-.002f)atomicExch(error,2);
    p={{x,y,z},{u,v,w}};
}

// Catch transitions from the exterior height proxy into the signed band.
// Do not allow an embedded seed to contaminate the next particle scatter.
__global__ void resolveEntry(Particle* ps,int n,const signed char* sdf,int* error){
    int i=blockIdx.x*blockDim.x+threadIdx.x;
    if(i>=n)return;
    Particle p=ps[i];
    float& x=p.x[0];float& y=p.x[1];float& z=p.x[2];
    if(!inBand(x,y,z))return;
    float d=phi(sdf,x,y,z);
    if(d>=0)return;
    for(int t=0;t<6&&d<0;t++){
        float3 g=bandNormal(sdf,x,y,z);
        float v=fminf(0.f,g.x*p.v[0]+g.y*p.v[1]+g.z*p.v[2]);
        p.v[0]-=v*g.x;p.v[1]-=v*g.y;p.v[2]-=v*g.z;
        x+=g.x*(.014f-d);y+=g.y*(.014f-d);z+=g.z*(.014f-d);
        d=phi(sdf,x,y,z);
    }
    if(d<0)atomicExch(error,2);
    ps[i]=p;
}
